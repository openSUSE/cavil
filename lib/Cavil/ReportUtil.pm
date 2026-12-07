# SPDX-FileCopyrightText: SUSE LLC
# SPDX-License-Identifier: GPL-2.0-or-later

package Cavil::ReportUtil;
use Mojo::Base -strict, -signatures;

use Exporter 'import';
use List::Util qw(max uniq);
use Mojo::File qw(path);
use Mojo::JSON qw(decode_json from_json);
use Mojo::Util;
use Cavil::Licenses 'lic';
use Cavil::Util
  qw(SNIPPET_SCORE_VERSION decode_name extract_spdx_identifiers original_filename $COPYRIGHT_LEADER $COPYRIGHT_TOKEN),
  qw(license_text spdx_identifiers spdx_only_expression @LICENSE_FLAGS);

our @EXPORT_OK = (
  qw(estimated_risk hard_incompatibilities incompatibility_location is_license_filename license_classification),
  qw(license_compatibility license_document_candidates license_obligations license_obligation_ids minimal_snippet),
  qw(is_attribution_filename is_vendored_path license_terms_kind peripheral_scope peripheral_scope_label),
  qw(file_findings file_license_rows license_terms unexplained_line_numbers $LEGAL_SNIPPET_SQL),
  qw(new_license_names new_unresolved_files overlapping_licenses ranked_incompatibilities report_checksum report_risk),
  qw(report_shortname should_clear_boilerplate should_cover_snippet should_fold_snippet should_overlap_clear),
  qw(smart_edit_snippet spdx_edit_snippet summary_delta summary_delta_risk summary_delta_score unexplained_lines)
);

use constant PAD_WORDS => 5;

# OSADL's directed compatibility matrix (CC-BY-4.0); missing cells are compatible.
sub _compatibility_matrix () {
  state $matrix = from_json(path(__FILE__)->dirname->child('resources', 'license_compatibility.json')->slurp)->{matrix};
  return $matrix;
}

# decode_json preserves the non-ASCII text in OSADL's CC-BY-4.0 obligation data.
sub _obligations_data () {
  state $data = decode_json(path(__FILE__)->dirname->child('resources', 'license_obligations.json')->slurp);
  return $data;
}

# A missing FSF flag means "no ruling", not "not free".
sub _license_flags_data () {
  state $data = decode_json(path(__FILE__)->dirname->child('resources', 'license_flags.json')->slurp);
  return $data;
}

# The Classpath exception permits otherwise incompatible combinations, so its GPL
# identifier must not create a false compatibility warning.
sub _strip_classpath_exception ($string) {
  $string =~ s/\b(?:A|L)?GPL-[\d.]+(?:-only|-or-later|\+)?\s+WITH\s+Classpath-exception-2\.0\b//gi;
  return $string;
}

# Exceptions relax rather than remove base-license obligations.
sub license_obligation_ids ($name, $data = undef) {
  $data //= _obligations_data();
  return [] unless defined $name;
  my $licenses = $data->{licenses} // {};
  return [uniq grep { $licenses->{$_} } @{extract_spdx_identifiers($name)}];
}

sub license_obligations ($name, $data = undef) {
  $data //= _obligations_data();
  my $licenses = $data->{licenses} // {};
  return [map { {license => $_, %{$licenses->{$_}}} } @{license_obligation_ids($name, $data)}];
}

# Keep SPDX-only entries because SPDX classifies more licenses than OSADL covers.
sub license_classification ($name, $obligations = undef, $flags = undef) {
  $obligations //= _obligations_data()->{licenses}   // {};
  $flags       //= _license_flags_data()->{licenses} // {};

  my @entries;
  for my $id (uniq @{extract_spdx_identifiers($name)}) {
    my $osadl = $obligations->{$id};
    my $spdx  = $flags->{$id};
    next unless $osadl || $spdx;
    push @entries, {license => $id, %{$spdx // {}}, %{$osadl // {}}};
  }

  return \@entries;
}

sub estimated_risk ($risk, $match) {
  my $estimated = int(($risk * $match + 9 * (1 - $match)) + 0.5);
  return $match < 0.9 && $estimated <= 4 ? 5 : $estimated;
}

# Keep folding precision-first because it asserts a specific license.
sub should_fold_snippet ($cfg, $snippet, $pattern) {
  return 0 unless $cfg && $cfg->{enabled};
  return 0 unless $snippet->{license};                                                    # legal text
  return 0 unless ($snippet->{score_version} // 0) == SNIPPET_SCORE_VERSION;              # scored by current model
  return 0 unless $pattern && defined $pattern->{license} && $pattern->{license} ne '';

  my $match = $snippet->{likelyness} // 0;
  return 0 unless $match >= ($cfg->{threshold} // 1);
  return 0 unless ($match - ($snippet->{second_match} // 0)) >= ($cfg->{min_margin} // 0);
  return 0 if defined $cfg->{max_risk} && $pattern->{risk} > $cfg->{max_risk};

  return 1;
}

# Clearing shared boilerplate asserts no license, so it needs no fold margin or risk gate.
sub should_clear_boilerplate ($cfg, $snippet, $pattern) {
  return 0 unless $cfg && $cfg->{enabled};
  return 0 unless my $threshold = $cfg->{clear_threshold};                                # 0/undef disables clearing
  return 0 unless $snippet->{license};                                                    # legal text
  return 0 unless ($snippet->{score_version} // 0) == SNIPPET_SCORE_VERSION;              # scored by current model
  return 0 unless $pattern && defined $pattern->{license} && $pattern->{license} ne '';

  return ($snippet->{likelyness} // 0) >= $threshold ? 1 : 0;
}

# FileIndexer expansion can swallow resolved matches into unresolved snippets.
sub overlapping_licenses ($sline, $eline, $spans) {
  my %licenses;
  for my $span (@{$spans || []}) {
    my ($ss, $se, $license) = @$span;
    next unless defined $license && $license ne '';
    next if $se < $sline || $ss > $eline;    # no overlap
    $licenses{$license} = 1;
  }
  return [sort keys %licenses];
}

# A curated overlap is authoritative, but a strong match to another license needs review.
sub should_overlap_clear ($cfg, $snippet, $overlap_licenses) {
  return 0 unless $cfg && $cfg->{enabled} && $cfg->{overlap_clear};
  return 0 unless $snippet->{license};                                # legal text
  return 0 unless $overlap_licenses && @$overlap_licenses;            # overlaps a licensed match

  my $like = $snippet->{plicense};
  if (defined $like && $like ne '' && ($snippet->{likelyness} // 0) >= ($cfg->{overlap_guard} // 0.9)) {
    my %overlap = map { $_ => 1 } @$overlap_licenses;
    return 0 unless $overlap{$like};    # resembles a *different* license -> keep for review
  }

  return 1;
}

# Coverage may clear only snippets no riskier than a concrete license already in scope.
# Catch-all risk is unreliable, so weak matches in license files remain reviewable.
sub should_cover_snippet ($cfg, $snippet, $cover_risk) {
  return 0 unless $cfg && $cfg->{enabled} && (($cfg->{cover_scope} // 'off') ne 'off');
  return 0 unless $snippet->{license};                                                    # legal text
  return 0 unless ($snippet->{score_version} // 0) == SNIPPET_SCORE_VERSION;              # trust the risk read
  return 0 unless defined $cover_risk;    # a concrete license covers this scope

  return 0
    if $snippet->{is_license_file}
    && $snippet->{pcatch_all}
    && ($snippet->{likelyness} // 0) < ($cfg->{cover_guard} // 0.9);

  my $snippet_risk = (defined $snippet->{plicense} && $snippet->{plicense} ne '') ? ($snippet->{prisk} // 0) : 0;
  return $snippet_risk <= $cover_risk ? 1 : 0;
}

# A blocklist avoids misclassifying open-ended names such as LICENSE.docs.
# Keep it testable as data rather than embedding it in the regex.
our @NON_DOCUMENT_EXTENSIONS = qw(
  asm awk bash c cc cjs cpp cs cxx dart el go gradle groovy h hh hpp java jl js jsx kt lua mjs mm
  php pl pm py rb rs scala sh sql swift tcl ts tsx vim
  csv json toml yaml yml
);
my $NON_DOCUMENT_EXTENSIONS = join '|', @NON_DOCUMENT_EXTENSIONS;
my $LICENSE_NAMES           = 'LICEN[CS]E|LICENSEREF|COPYING|COPYRIGHT|NOTICE|EULA|LEGAL|UNLICENSE|THIRD[_-]?PARTY';

# The classifier misjudges unusual licenses written in plain language, so in a license file only a human verdict
# (approved, which includes ignores) can mark a snippet as not legal text. Needs the aliases s and mf.
our $LEGAL_SNIPPET_SQL
  = "(s.license OR NOT s.classified OR (NOT s.approved AND mf.filename ~* '(^|/)($LICENSE_NAMES)([.-][^/]*)?\$'"
  . " AND mf.filename !~* '[.]($NON_DOCUMENT_EXTENSIONS)\$'))";

# NOTICE and THIRD_PARTY files attribute bundled components and quote their licenses. Unlike a catalog they are legal
# documents to read, but they do not license the files around them.
sub is_attribution_filename ($path) {
  return is_license_filename($path) && $path =~ m{(?:^|/)(?:NOTICE|THIRD[_-]?PARTY)[^/]*$}i ? 1 : 0;
}

# Match the basename so license-named directories do not classify every child as legal text.
sub is_license_filename ($path) {
  my ($basename) = $path =~ m{([^/]*)$};
  return 0 if $basename =~ m{[.](?:$NON_DOCUMENT_EXTENSIONS)$}i;
  return $basename =~ m{^(?:$LICENSE_NAMES)(?:[.\-]|$)}i ? 1 : 0;
}

# Include unresolved guesses so compatibility review errs toward visibility; proximity conveys confidence.
sub _present_licenses ($dig_report) {
  my @spdx;
  push @spdx, map { $_->{spdx} } grep { $_->{spdx} } values %{$dig_report->{licenses}  || {}};
  push @spdx, map { $_->[3] } grep    { $_->[3] } values %{$dig_report->{missed_files} || {}};
  @spdx = map { _strip_classpath_exception($_) } @spdx;

  my %present;
  $present{$_}++ for map { @{extract_spdx_identifiers($_)} } @spdx;
  return \%present;
}

# Preserve OSADL's direction and wording; omit compatible cells and Unknown-only axes.
sub license_compatibility ($dig_report, $matrix = undef) {
  $matrix //= _compatibility_matrix();
  my $present = _present_licenses($dig_report);

  my (%cells, %participates);
  for my $outbound (sort keys %$present) {
    my $row = $matrix->{$outbound} or next;
    for my $inbound (sort keys %$row) {
      next unless $present->{$inbound};
      my $cell = $row->{$inbound};
      $cells{$outbound}{$inbound} = {compatibility => $cell->{compatibility}, explanation => $cell->{explanation}};
      if ($cell->{compatibility} eq 'No' || $cell->{compatibility} eq 'Check dependency') {
        $participates{$outbound}++;
        $participates{$inbound}++;
      }
    }
  }

  my @licenses = sort keys %participates;
  my %keep     = map { $_ => 1 } @licenses;
  my %kept_matrix;
  for my $outbound (@licenses) {
    for my $inbound (sort keys %{$cells{$outbound} || {}}) {
      next unless $keep{$inbound};
      $kept_matrix{$outbound}{$inbound} = $cells{$outbound}{$inbound};
    }
  }

  my $result = {licenses => \@licenses, matrix => \%kept_matrix};

  # Co-location ranks likely combinations without hiding matrix entries.
  $result->{proximity} = _pair_proximity($dig_report, \@licenses, \%kept_matrix);

  return $result;
}

# Confidence ranks real matches (3), folds (2), and unresolved guesses (1).
sub _file_license_ids ($dig_report) {
  my $files = $dig_report->{files}           || {};
  my $lics  = $dig_report->{licenses}        || {};
  my $conf  = $dig_report->{file_confidence} || {};
  my %file_ids;

  my $bump = sub ($path, $ids, $rank) {
    for my $id (@$ids) { $file_ids{$path}{$id} = $rank if $rank > ($file_ids{$path}{$id} // 0) }
  };

  for my $by_name (values %{$dig_report->{risks} || {}}) {
    for my $name (keys %$by_name) {
      my $spdx = $lics->{$name}{spdx};
      next unless defined $spdx && $spdx ne '';
      my $ids = extract_spdx_identifiers(_strip_classpath_exception($spdx));
      next unless @$ids;
      for my $fids (values %{$by_name->{$name}}) {
        for my $fid (@$fids) {
          my $path = $files->{$fid} // next;

          # Synthetic reports predate file_confidence and represent real matches.
          $bump->($path, $ids, $conf->{$fid}{$name} // 3);
        }
      }
    }
  }

  my $missed = $dig_report->{missed_files} || {};
  for my $fid (keys %$missed) {
    my $path = $files->{$fid} // next;
    my $spdx = $missed->{$fid}[3];
    next unless defined $spdx && $spdx ne '';
    $bump->($path, extract_spdx_identifiers(_strip_classpath_exception($spdx)), 1);
  }

  return \%file_ids;
}

sub _ancestor_dirs ($path) {
  my @segs = split m{/}, $path;
  pop @segs;
  my @dirs = ('');
  my $acc  = '';
  for my $seg (@segs) {
    $acc = $acc eq '' ? $seg : "$acc/$seg";
    push @dirs, $acc;
  }
  return @dirs;
}

sub _dir_depth ($dir) { return $dir eq '' ? 0 : (($dir =~ tr{/}{}) + 1) }

# Peripheral co-location is weaker evidence than co-location in shipped source.
my %PERIPHERAL_SEGMENT = (
  (map { $_ => 'documentation' } qw(doc docs documentation)),
  (map { $_ => 'test' } qw(test tests testing testdata test-data test_data __tests__ fixtures)),
  (map { $_ => 'example' } qw(example examples sample samples)),
  (
    map { $_ => 'vendored' }
      qw(vendor vendored _vendor third_party third-party thirdparty third_parties third-parties 3rdparty),
    qw(contrib deps node_modules gomodcache)
  ),
  (map { $_ => 'license catalog' } qw(licenses third_party_licenses third-party-licenses)),
  (map { $_ => 'build' } qw(m4 build-aux))
);

# OBS cpio paths decorate vendored segments, for example vendor.obscpio._ or build-gomodcache._1. Only the
# distinctive gomodcache may also end a segment undotted (build-gomodcache), my_vendored_helpers is core code.
my $OBS_VENDORED_SEGMENT
  = qr/(?:^|[_-])(?:node_modules|vendor|vendored|third_party|3rdparty|gomodcache)\.|[_-]gomodcache$/;

# Names GNU Autotools, gnulib, gettext and libtool give their own files, which end up in a binary package only
# when a -devel package installs an autoconf macro for its users, under a license written for that. Hand-written
# Makefiles, CMake and Meson files stay out on purpose: they can declare the licenses of what they compile, and
# -devel packages install CMake files under the library's own license.
my %BUILD_FILE = map { $_ => 1 } qw(configure configure.ac configure.in aclocal.m4 acinclude.m4 Makefile.am
  Makefile.in Makefile.in.in config.guess config.sub config.rpath install-sh missing compile depcomp ar-lib
  mkinstalldirs ylwrap test-driver tap-driver.sh py-compile mdate-sh ltmain.sh texinfo.tex move-if-change
  symlink-tree config-ml.in mkdep gendocs.sh gitlog-to-changelog git-version-gen gnupload bootstrap autogen.sh
  maint.mk Rules-quot insert-header.sin remove-potcdate.sin quot.sed boldquot.sed Makevars);

# One dot only, corenetwork.te.m4 is SELinux policy source
sub _is_build_name ($name) { return $BUILD_FILE{$name} || $name =~ /^[^.]+\.m4$/ }

# Debian copyright files and linux-firmware's WHENCE list every component's license and state no terms of their own
my $CATALOG_FILE = qr{(?:^|/)(?:(?i:debian/copyright|[^/]*copyright\.template)|WHENCE)$};

# A test, doc or example segment anywhere in the path beats a vendored one, because a vendored dependency's own
# tests are as ignorable as the package's own, and so are its build files. Basenames only decide build files, a
# self-extracting script unpacks into "configure._/" with its payload beside it. Packages that ship their build
# files as their product, such as libtool, pass $build false. An attribution is one only where nothing else applies,
# a vendored dependency's NOTICE is part of that dependency.
sub _path_peripheral_kind ($path, $build = 1) {
  my $original = original_filename($path);
  return 'license catalog' if $original =~ $CATALOG_FILE;
  my @segs = split m{/}, $path;
  my $name = original_filename(pop @segs) =~ s/\._\d*$//r;
  my %found;
  for my $seg (@segs) {
    my $lc   = lc $seg;
    my $kind = $PERIPHERAL_SEGMENT{$lc};
    $kind = 'vendored' if !$kind && $lc =~ $OBS_VENDORED_SEGMENT;
    next         unless $kind;
    return $kind unless $kind eq 'vendored' || $kind eq 'build';
    $found{$kind} = 1;
  }
  return 'build'
    if $build
    && ($found{build} || _is_build_name($name) || (@segs && $segs[-1] =~ /^(.+)\._\d*$/ && _is_build_name($1)));
  return 'vendored'    if $found{vendored};
  return 'attribution' if is_attribution_filename($original);
  return undef;
}

# True when a path is bundled third-party code (vendor/, node_modules/, third_party/, an OBS vendored cpio
# segment, ...). The package's declared license does not describe such code, so a caller can decide whether the
# declared license applies to a file: it does for the package's own source, tests and docs, but not for what it
# vendors in. Tests/docs are the package's own, so they are deliberately not "vendored" here, but a vendored
# dependency's build files are still its code, whether the package ships them or not.
sub is_vendored_path ($path) { return (_path_peripheral_kind($path, 0) // '') eq 'vendored' ? 1 : 0 }

# 0 shipped source, 1 vendored dependency code, 2 tests/docs/examples/build files/license catalogs/attributions.
# Vendored code sits between the two because it can still be linked into the build, so it needs a look; the tier 2
# kinds are ignorable wherever they sit, including inside a vendored tree.
sub _path_tier ($path, $build = 1) {
  my $kind = _path_peripheral_kind($path, $build) // return 0;
  return $kind eq 'vendored' ? 1 : 2;
}

# Report peripheral location without prescribing action; the classification is heuristic.
sub peripheral_scope ($paths, $build = 1) {
  return undef unless @$paths;

  my %kinds;
  for my $path (@$paths) {
    my $kind = _path_peripheral_kind($path, $build) // return undef;
    $kinds{$kind} = 1;
  }

  return [sort keys %kinds];
}

# The wording of the web report's scope label, for the text reports
sub peripheral_scope_label ($paths, $build = 1) {
  my $kinds = peripheral_scope($paths, $build) // return undef;
  my $last  = pop @$kinds;
  return (@$kinds ? join(', ', @$kinds) . " and $last" : $last) . ' files';
}

# Rank by tier (shipped source, then vendored, then tests/docs), then confidence, same-file evidence, depth.
# Unresolved guesses contribute only to same-file evidence to bound tree-walk cost.
sub _pair_proximity ($dig_report, $licenses, $matrix) {
  return {} unless @$licenses;

  my %bit;
  my $i = 0;
  $bit{$_} = $i++ for @$licenses;
  my @flagged_pairs;
  for my $a (@$licenses) {
    for my $b (@$licenses) {
      next if $a ge $b;
      next unless $matrix->{$a}{$b} || $matrix->{$b}{$a};
      push @flagged_pairs, [$a, $b, $bit{$a}, $bit{$b}];
    }
  }
  return {} unless @flagged_pairs;

  my $file_ids = _file_license_ids($dig_report);
  my $build    = !$dig_report->{ships_build_files};

  my (@dir_mask, @dir_conf, @dir_rep, @same_file, %lic_rep, %lic_resolved);
  for my $path (keys %$file_ids) {
    my $ids = $file_ids->{$path};
    my %bconf;    # resolved (confidence >= 2) bit => confidence, for the directory machinery
    my $amask = 0;
    for my $id (keys %$ids) {
      next unless exists $bit{$id};
      my $c = $ids->{$id};
      my $b = $bit{$id};
      $amask |= (1 << $b);
      $bconf{$b} = $c if $c >= 2;

      $lic_rep{$b} //= $path;
      $lic_resolved{$b} = 1 if $c >= 2;
    }

    my $tier = _path_tier($path, $build);
    push @same_file, [$path, $amask, ($path =~ tr{/}{}), $tier] if $amask & ($amask - 1);
    next unless %bconf;

    my $rmask = 0;
    $rmask |= (1 << $_) for keys %bconf;
    for my $dir (_ancestor_dirs($path)) {

      # Each tier's masks include everything above it, so tier 1 means "core or vendored code".
      for my $t ($tier .. 2) {
        $dir_mask[$t]{$dir} |= $rmask;
        for my $b (keys %bconf) {
          next unless $bconf{$b} > ($dir_conf[$t]{$dir}{$b} // 0);
          $dir_conf[$t]{$dir}{$b} = $bconf{$b};
          $dir_rep[$t]{$dir}{$b}  = $path;
        }
      }
    }
  }

  # The weights enforce the documented lexicographic ranking.
  my %best;
  my $consider = sub ($la, $lb, $cand) {
    $cand->{_score} = (2 - $cand->{tier}) * 1_000_000;
    $cand->{_score} += $cand->{confidence} * 10_000 + $cand->{same_file} * 100 + $cand->{lca_depth};
    my $cur = $best{$la}{$lb};
    $best{$la}{$lb} = $cand if !$cur || $cand->{_score} > $cur->{_score};
  };

  for my $dir (keys %{$dir_mask[2] // {}}) {
    my $am = $dir_mask[2]{$dir};
    next unless $am & ($am - 1);
    my $depth = _dir_depth($dir);
    for my $fp (@flagged_pairs) {
      my ($la, $lb, $ba, $bb) = @$fp;
      my ($mba, $mbb) = (1 << $ba, 1 << $bb);
      next unless ($am & $mba) && ($am & $mbb);

      # The tier outweighs every other signal, so the lowest one carrying both licenses wins outright.
      for my $t (0 .. 2) {
        my $m = $dir_mask[$t]{$dir} // 0;
        next unless ($m & $mba) && ($m & $mbb);
        my ($ca, $cb) = ($dir_conf[$t]{$dir}{$ba}, $dir_conf[$t]{$dir}{$bb});
        $consider->(
          $la, $lb,
          {
            confidence => ($ca < $cb ? $ca : $cb),
            same_file  => 0,
            lca_depth  => $depth,
            tier       => $t,
            files      => [$dir_rep[$t]{$dir}{$ba}, $dir_rep[$t]{$dir}{$bb}]
          }
        );
        last;
      }
    }
  }

  for my $sf (@same_file) {
    my ($path, $mask, $depth, $tier) = @$sf;
    for my $fp (@flagged_pairs) {
      my ($la, $lb, $ba, $bb) = @$fp;
      next unless ($mask & (1 << $ba)) && ($mask & (1 << $bb));
      my ($ca, $cb) = ($file_ids->{$path}{$la}, $file_ids->{$path}{$lb});
      $consider->(
        $la, $lb,
        {
          confidence => ($ca < $cb ? $ca : $cb),
          same_file  => 1,
          lca_depth  => $depth,
          tier       => $tier,
          files      => [$path, $path]
        }
      );
    }
  }

  # Weak unmatched evidence still needs a reviewable file target.
  for my $fp (@flagged_pairs) {
    my ($la, $lb, $ba, $bb) = @$fp;
    next if $best{$la} && $best{$la}{$lb};    # guarded to avoid autovivifying an empty {la => {}}
    my @weak = grep { !$lic_resolved{$_} && defined $lic_rep{$_} } ($ba, $bb);
    next unless @weak;                        # no file evidence at all - nothing to point at
    $best{$la}{$lb} = {
      no_colocation =>  1,
      confidence    =>  1,
      same_file     =>  0,
      lca_depth     => -1,
      tier          =>  0,
      files         => [map { $lic_rep{$_} } @weak]
    };
  }

  delete $_->{_score} for map { values %$_ } values %best;
  return \%best;
}

# Only mutual "No" pairs are hard incompatibilities.
sub hard_incompatibilities ($compat) {
  my $matrix = $compat->{matrix} // {};
  my %seen;
  my @pairs;
  for my $a (@{$compat->{licenses} // []}) {
    for my $b (@{$compat->{licenses} // []}) {
      next if $a ge $b;
      next unless ($matrix->{$a}{$b} && $matrix->{$a}{$b}{compatibility} eq 'No');
      next unless ($matrix->{$b}{$a} && $matrix->{$b}{$a}{compatibility} eq 'No');
      push @pairs, [$a, $b];
    }
  }
  return \@pairs;
}

# Centralize ordering so web, text, and MCP reports cannot diverge.
sub ranked_incompatibilities ($compat) {
  my $matrix = $compat->{matrix}    // {};
  my $prox   = $compat->{proximity} // {};
  my %hard   = map { ; "$_->[0]\x00$_->[1]" => 1 } @{hard_incompatibilities($compat)};

  my @rows;
  my $licenses = $compat->{licenses} // [];
  for my $a (@$licenses) {
    for my $b (@$licenses) {
      next if $a ge $b;
      next unless $matrix->{$a}{$b} || $matrix->{$b}{$a};
      my $p = $prox->{$a}{$b}
        // {no_colocation => 1, confidence => 0, same_file => 0, lca_depth => -1, tier => 0, files => []};
      push @rows,
        {
        a             => $a,
        b             => $b,
        mutual        => $hard{"$a\x00$b"}   ? 1 : 0,
        no_colocation => $p->{no_colocation} ? 1 : 0,
        confidence    => $p->{confidence} // 0,
        same_file     => $p->{same_file},
        lca_depth     => $p->{lca_depth},
        tier          => $p->{tier},
        files         => $p->{files} // []
        };
    }
  }

  return [
    sort {
      $a->{no_colocation}   <=> $b->{no_colocation}    # co-located pairs first, not-co-located last
        || $a->{tier}       <=> $b->{tier}
        || $b->{confidence} <=> $a->{confidence}
        || $b->{same_file}  <=> $a->{same_file}
        || $b->{lca_depth}  <=> $a->{lca_depth}
        || $b->{mutual}     <=> $a->{mutual}
        || $a->{a}          cmp $b->{a}
        || $a->{b}          cmp $b->{b}
    } @rows
  ];
}

# Describe only same-file or same-directory evidence worth opening.
sub incompatibility_location ($row) {
  my ($fa, $fb) = map { decode_name($_) } @{$row->{files} || []};
  return undef unless defined $fa;
  return "same file `$fa`" if $row->{same_file} || (defined $fb && $fa eq $fb);
  return undef unless defined $fb;

  my $da = $fa =~ m{^(.*)/[^/]*$} ? $1 : '';
  my $db = $fb =~ m{^(.*)/[^/]*$} ? $1 : '';
  return "same directory `$da`: `$fa`, `$fb`" if $da ne '' && $da eq $db;
  return undef;
}

# Indexed files are more reliable than package metadata for finding legal documents.
# Exclude peripheral paths so dependency licenses do not bury package-level terms.
#
# The cap only bounds analysis cost and stored annotation size for a hostile package with thousands of
# license files; the UI previews the head. The sort puts the shallowest paths first, so what the cap drops
# is the deep vendored terms rather than the package's own.
sub license_document_candidates ($dig_report, $limit = 100) {
  my $files = $dig_report->{files} || {};
  my $build = !$dig_report->{ships_build_files};

  my @found;
  for my $id (keys %$files) {
    my $path = $files->{$id};
    next unless defined $path && is_license_filename($path);
    my $kind = license_terms_kind($path, $build) // 'license';
    push @found, {id => $id, path => $path, kind => $kind} if $kind eq 'license' || $kind eq 'attribution';
  }

  # Prefer package-level documents and keep output deterministic.
  @found = sort { ($a->{path} =~ tr{/}{}) <=> ($b->{path} =~ tr{/}{}) || $a->{path} cmp $b->{path} } @found;

  my $dropped = @found > $limit ? @found - $limit : 0;
  splice @found, $limit if $dropped;
  return {documents => \@found, dropped => $dropped};
}

# Where a license file sits, like the peripheral classification. A REUSE LICENSES/ directory holds texts named by
# SPDX id, which is_license_filename already rejects, but linux-firmware keeps its real terms there as
# LICENSE.<vendor>, so for a license-named file that directory alone is not peripheral.
sub license_terms_kind ($path, $build = 1) {
  return _path_peripheral_kind(is_license_filename($path) ? $path =~ s{(?:^|/)licenses/(?=[^/]+$)}{/}ir : $path,
    $build);
}

# Use only real matches; snippet resolution can suppress an unrecognized clause.
sub unexplained_lines ($spans, $lines) { return scalar @{unexplained_line_numbers($spans, $lines)} }

sub unexplained_line_numbers ($spans, $lines) {
  return [] unless $lines && @$lines;

  my %covered;
  for my $span (@{$spans || []}) {
    my ($start, $end) = @$span;
    $start       = 1       if $start < 1;
    $end         = @$lines if $end > @$lines;
    $covered{$_} = 1 for $start .. $end;
  }

  return [grep { !$covered{$_} && $lines->[$_ - 1] =~ /\S/ } 1 .. @$lines];
}

sub minimal_snippet ($snippet) {
  my $start_line = $snippet->{sline}    // 1;
  my $keywords   = $snippet->{keywords} // {};
  my $matches    = $snippet->{matches}  // {};
  return {text => $snippet->{text}, start_line => $start_line} unless keys %$keywords;
  return {text => $snippet->{text}, start_line => $start_line} unless keys %$matches;

  my $lines = [split("\n", $snippet->{text}, -1)];

  my $start = 0;
  for (my $i = 0; $i < @$lines; $i++) {
    last            if $keywords->{$i};
    $start = $i + 1 if $matches->{$i};
  }

  my $end = $#$lines;
  for (my $i = $#$lines; $i >= 0; $i--) {
    last          if $keywords->{$i};
    $end = $i - 1 if $matches->{$i};
  }

  return {text => join("\n", @$lines[$start .. $end]), start_line => $start_line + $start};
}

my $COPYRIGHT_ANCHOR = qr{
  ^
  ($COPYRIGHT_LEADER $COPYRIGHT_TOKEN)                    # $1: prefix to preserve
  \s+ \S .* $                                             # at least one word follows
}x;

sub _collapse_copyright_line ($line) {
  return $line unless $line =~ $COPYRIGHT_ANCHOR;
  return "$1 \$SKIP10";
}

# Preserve line count for frontend decorations and use $SKIP10 so edited text
# still matches the original.
sub smart_edit_snippet ($snippet) {
  my $original_text  = $snippet->{text}     // '';
  my $original_sline = $snippet->{sline}    // 1;
  my $keywords       = $snippet->{keywords} // {};

  my $minimal       = minimal_snippet($snippet);
  my $text          = $minimal->{text};
  my $minimal_sline = $minimal->{start_line};

  my $finalize = sub ($result_text, $start_line) {
    my $collapsed = join "\n", map { _collapse_copyright_line($_) } split /\n/, $result_text, -1;
    return {text => $collapsed, start_line => $start_line, changed => $collapsed eq $original_text ? 0 : 1};
  };

  return $finalize->($text, $minimal_sline) unless keys %$keywords;

  my $offset   = $minimal_sline - $original_sline;
  my @kw_lines = sort { $a <=> $b } grep { $_ >= 0 } map { $_ - $offset } keys %$keywords;
  return $finalize->($text, $minimal_sline) unless @kw_lines;

  my @lines    = split /\n/, $text, -1;
  my $first_kw = $kw_lines[0];
  my $last_kw  = $kw_lines[-1];
  return $finalize->($text, $minimal_sline) if $last_kw >= @lines;

  my $span_start = 0;
  $span_start += length($lines[$_]) + 1 for 0 .. $first_kw - 1;
  my $span_end = $span_start;
  $span_end += length($lines[$_]) + 1 for $first_kw .. $last_kw - 1;
  $span_end += length($lines[$last_kw]);

  my $new_start = 0;
  if ($span_start > 0) {
    my $prefix = substr($text, 0, $span_start);
    my @starts;
    while ($prefix =~ /\S+/g) { push @starts, $-[0] }
    if (@starts > PAD_WORDS) { $new_start = $starts[-PAD_WORDS] }
  }

  my $new_end = length($text);
  if ($span_end < $new_end) {
    my $suffix = substr($text, $span_end);
    my @ends;
    while ($suffix =~ /\S+/g) { push @ends, $+[0] }
    if (@ends > PAD_WORDS) { $new_end = $span_end + $ends[PAD_WORDS - 1] }
  }

  my $trimmed = substr($text, $new_start, $new_end - $new_start);

  my $dropped_lines = (substr($text, 0, $new_start) =~ tr/\n//);

  return $finalize->($trimmed, $minimal_sline + $dropped_lines);
}

sub spdx_edit_snippet ($snippet) {
  my $original_text = $snippet->{text} // '';
  my $identifiers   = extract_spdx_identifiers($original_text);
  my $identifier    = $identifiers->[0] // '';
  my $text          = "SPDX-License-Identifier: $identifier";

  return {text => $text, start_line => $snippet->{sline} // 1, changed => $text eq $original_text ? 0 : 1};
}

sub report_checksum ($declarations, $dig_report) {

  my $canon_license = lic(($declarations->{declarations}[0] // {})->{license})->canonicalize->to_string;
  $canon_license ||= "Unknown";
  my $text = "RPM-License $canon_license\n";

  for my $license (sort { $a cmp $b } keys %{$dig_report->{licenses}}) {
    next if $dig_report->{licenses}{$license}{risk} == 0;
    $text .= "LIC:$license";
    for my $flag (@{$dig_report->{licenses}{$license}{flags}}) {
      $text .= ":$flag";
    }
    $text .= "\n";
  }

  # Hash the complete set deterministically.
  if (my $snippets = $dig_report->{missed_snippets}) {
    my @all;
    for my $file (keys %$snippets) {
      push @all, $_->[3] for @{$snippets->{$file}};
    }
    $text .= "SNIPPET:$_\n" for sort +uniq @all;
  }

  # Compatibility is derived context and must not trigger re-review.

  return Mojo::Util::md5_sum $text;
}

sub report_shortname ($chksum, $declarations, $dig_report) {
  my $max_risk = 0;
  for my $risk (keys %{$dig_report->{risks}}) {
    $max_risk = $risk if $risk > $max_risk;
  }
  for my $file (keys %{$dig_report->{missed_files}}) {
    my $risk = $dig_report->{missed_files}{$file}[0];
    $max_risk = $risk if $risk > $max_risk;
  }

  # Common vendored incompatibilities must not flood the review queue.

  my $l = lic(($declarations->{declarations}[0] // {})->{license})->example;
  $l ||= 'Unknown';

  return "$l-$max_risk:$chksum";
}

# Max risk for a package, parsed from its report checksum ("<license>-<risk>:<hash>"); unresolved keyword
# matches are risk-9 findings, so they raise it to 9. Shared by the web header and the API so they cannot diverge.
sub report_risk ($checksum, $unresolved = 0) {
  my ($risk) = ($checksum // '') =~ /-(\d+):\w+$/;
  $risk = 9 if ($unresolved || 0) > 0;
  return $risk;
}

sub summary_delta ($old, $new) {
  my @blocks;

  if ($new->{declared} ne $old->{declared}) {
    push @blocks, _declared_delta($old->{declared}, $new->{declared});
  }

  my $new_snippets = _new_snippets($old, $new);
  if (my $num = uniq values %$new_snippets) {
    push @blocks, $num == 1 ? '  New unresolved matches' : "  New unresolved matches in $num files";
  }

  my $new_licenses = _new_licenses($old, $new);
  if (my @lics = keys %$new_licenses) {
    my @sorted = sort { $new_licenses->{$b} <=> $new_licenses->{$a} || $a cmp $b } @lics;
    my @lines  = ('  New licenses (by risk)');
    push @lines,  map {"    $new_licenses->{$_}  $_"} @sorted;
    push @blocks, join("\n", @lines);
  }

  # Derived compatibility context must not affect review priority.

  return '' unless @blocks;
  my $of = ($old->{name} // '') eq ($new->{name} // '') ? '' : " in $old->{name}";
  return "Diff to closest match $old->{id}$of\n\n" . join("\n\n", @blocks) . "\n";
}

sub summary_delta_score ($old, $new) {
  my $score = 0;

  $score += 1000 if $new->{declared} ne $old->{declared};

  my $new_snippets = _new_snippets($old, $new);
  $score += 10 * keys %$new_snippets;

  my $new_licenses = _new_licenses($old, $new);
  $score += 10 * $new_licenses->{$_} for keys %$new_licenses;

  return $score;
}

# Highest risk among the licenses that are new compared with the old report (0 when nothing changed), undef when the
# change is not a matter of license risk at all (declared license changed or new unresolved matches)
sub summary_delta_risk ($old, $new) {
  return undef if $new->{declared} ne $old->{declared} || %{_new_snippets($old, $new)};
  return max(0, values %{_new_licenses($old, $new)});
}

# A one-for-one swap reads as a sentence, anything bigger as a column of changed terms like the other blocks.
# Unparsable declarations are already "Unknown" and count as a term of their own.
sub _declared_delta ($old, $new) {
  my $old_terms = lic($old)->terms // [$old];
  my $new_terms = lic($new)->terms // [$new];
  my %old       = map             { $_ => 1 } @$old_terms;
  my %new       = map             { $_ => 1 } @$new_terms;
  my @removed   = sort +uniq grep { !$new{$_} } @$old_terms;
  my @added     = sort +uniq grep { !$old{$_} } @$new_terms;
  return "  Declared license  $old -> $new" if (@$old_terms == 1 && @$new_terms == 1) || !(@removed || @added);

  return join "\n", '  Declared license', (map {"    removed  $_"} @removed), (map {"    added    $_"} @added);
}

# Flags label a license row, so novelty is determined by bare name.
sub _new_licenses ($old, $new) {
  my %old_licenses = map { (split /:/, $_)[0] => 1 } keys %{$old->{licenses} || {}};

  my %new_licenses;
  for my $lic (keys %{$new->{licenses}}) {
    my $name = (split /:/, $lic)[0];
    $new_licenses{$name} //= $new->{licenses}{$lic} unless $old_licenses{$name};
  }
  return \%new_licenses;
}

sub new_license_names ($old, $new) {
  return [sort keys %{_new_licenses($old, $new)}];
}

sub _new_snippets ($old, $new) {
  my $new_snippets = $new->{missed_snippets};
  my %old_snippets = map { $_ => 1 } map { @{$_} } values %{$old->{missed_snippets} || {}};

  my %files_with_new_snippets;
  for my $file (sort keys %$new_snippets) {
    for my $snippet (@{$new_snippets->{$file}}) {
      $files_with_new_snippets{$snippet} ||= $file unless $old_snippets{$snippet};
    }
  }
  return \%files_with_new_snippets;
}

# File IDs change on reindex, so persisted diffs join live reports by name.
sub new_unresolved_files ($old, $new) {
  my $new_snippets = _new_snippets($old, $new);
  return [map { {name => $_} } sort +uniq values %$new_snippets];
}

# Collect license findings for a single file from its pre-fetched snippet and match rows (fetched in
# batches by the caller, see file_license_rows), reusing the same snippet/keyword resolution the
# report uses. Each finding carries the resolved license identifier, Cavil's risk and legal flags, and
# the line range it was found on (for snippet evidence).
sub file_findings ($snippet_rows, $match_rows, $resolve_license) {
  my (@findings, @folded, %matched_lines, %ignored_lines);

  for my $snippet (@$snippet_rows) {
    my $resolution = $snippet->{resolution} // '';
    _matched_lines(\%ignored_lines, $snippet->{sline}, $snippet->{eline}, 1) unless $snippet->{license};
    if    ($resolution eq 'fold') { push @folded, $snippet }
    elsif ($resolution eq 'clear' || $resolution eq 'overlap' || $resolution eq 'covered') {
      _matched_lines(\%ignored_lines, $snippet->{sline}, $snippet->{eline}, 1);
    }
  }

  for my $match (@$match_rows) {
    if ($match->{license} eq '') {
      next if $ignored_lines{$match->{sline}} && $ignored_lines{$match->{eline}};
      next if $matched_lines{$match->{sline}};
    }
    _matched_lines(\%matched_lines, $match->{sline}, $match->{eline}, 1);

    next unless my $license = $resolve_license->($match->{spdx}, $match->{license}, $match->{catch_all});
    push @findings,
      {
      license => $license,
      risk    => $match->{risk},
      flags   => _flags($match, ''),
      sline   => $match->{sline},
      eline   => $match->{eline}
      };
  }

  # Folded snippets contribute their inferred license, just like a real match would
  for my $snippet (@folded) {
    next unless my $license = $resolve_license->($snippet->{pspdx}, $snippet->{plicense}, $snippet->{pcatch_all});
    push @findings,
      {
      license => $license,
      risk    => $snippet->{prisk},
      flags   => _flags($snippet, 'p'),
      sline   => $snippet->{sline},
      eline   => $snippet->{eline}
      };
  }

  return \@findings;
}

# Fetch the classified snippet rows and non-ignored pattern-match rows for a batch of matched_files ids,
# grouped by file id. Batching (WHERE file = ANY) turns the two queries-per-file into two queries per
# chunk, which is the dominant cost of report generation on large packages.
sub file_license_rows ($db, $file_ids) {
  my (%snippets, %matches);
  return (\%snippets, \%matches) unless @$file_ids;

  my $snippet_sql = qq{
    SELECT f.file, f.sline, f.eline, f.resolution, $LEGAL_SNIPPET_SQL AS license, s.like_pattern, s.likelyness,
           p.spdx AS pspdx, p.license AS plicense, p.risk AS prisk, p.catch_all AS pcatch_all,
           p.trademark AS ptrademark, p.patent AS ppatent, p.export_restricted AS pexport_restricted,
           p.cla AS pcla, p.eula AS peula
    FROM file_snippets f JOIN snippets s ON f.snippet = s.id JOIN matched_files mf ON mf.id = f.file
      LEFT JOIN license_patterns p ON s.like_pattern = p.id
    WHERE f.file = ANY(?) AND s.classified = true
  };
  push @{$snippets{$_->{file}}}, $_ for $db->query($snippet_sql, $file_ids)->hashes->each;

  my $match_sql = qq{
    SELECT m.*, p.spdx, p.license, p.risk, p.catch_all, p.trademark, p.patent, p.export_restricted, p.cla, p.eula
    FROM pattern_matches m LEFT JOIN license_patterns p ON m.pattern = p.id
    WHERE m.file = ANY(?) AND ignored = false ORDER BY p.license, p.id DESC
  };
  push @{$matches{$_->{file}}}, $_ for $db->query($match_sql, $file_ids)->hashes->each;

  return (\%snippets, \%matches);
}

# Extract the set flags from a match/snippet row (the fold path uses "p"-prefixed column aliases)
sub _flags ($row, $prefix) {
  return [grep { $row->{"$prefix$_"} } @LICENSE_FLAGS];
}

sub _matched_lines ($matched_lines, $start, $end, $value) {
  for (my $i = $start; $i <= $end; $i++) {
    $matched_lines->{$i} ||= $value;
  }
}

# Verbatim or not at all: what a match happened to cover is evidence, and printing it here would count a
# fragment as a resolved license
sub license_terms ($patterns, $licenses) {
  my $curated = $patterns->full_license_texts($licenses);

  my %terms;
  for my $license (@$licenses) {
    my @parts;

    # An expression needs every identifier it names, exceptions included
    my $atoms = spdx_identifiers($license);
    for my $atom (@$atoms) {
      next unless defined(my $text = license_text($atom));
      push @parts, [$atom, $text];
    }

    # The identifiers have to be the whole expression: printing MIT alone for "MIT AND Vendor-Thing-1.0"
    # leaves half the terms out
    my $complete = @$atoms && @parts == @$atoms && spdx_only_expression($license);

    # A text curated against the whole expression is authoritative where the identifiers fall short
    if (!$complete && defined $curated->{$license}) {
      @parts    = ([$license, $curated->{$license}]);
      $complete = 1;
    }

    my $gap
      = @parts  ? 'only part of the expression could be resolved'
      : @$atoms ? 'no bundled text for the identifier'
      :           'no SPDX identifier, no full text curated';
    $terms{$license} = {parts => \@parts, complete => $complete, gap => $gap};
  }

  return \%terms;
}

1;
