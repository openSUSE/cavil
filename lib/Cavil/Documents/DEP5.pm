# SPDX-FileCopyrightText: SUSE LLC
# SPDX-License-Identifier: GPL-2.0-or-later

package Cavil::Documents::DEP5;
use Mojo::Base -base, -signatures;

use Cavil::Checkout;
use Cavil::Declarations::Debian qw(dep5_blocks dep5_expression dep5_terms);
use Cavil::Licenses 'lic';
use Cavil::ReportUtil qw(file_findings file_license_rows is_license_filename license_terms license_terms_kind);
use Cavil::Util       qw(decode_name document_writer original_filename);
use List::Util        qw(uniq);
use Mojo::Util        qw(encode trim);

use constant FORMAT => 'https://www.debian.org/doc/packaging-manuals/copyright-format/1.0/';

# Debian policy 12.5: these are in /usr/share/common-licenses and are referenced rather than copied
my %COMMON = (
  'Apache-2.0'        => 'Apache-2.0',
  'Artistic-1.0-Perl' => 'Artistic',
  'CC0-1.0'           => 'CC0-1.0',
  'MPL-1.1'           => 'MPL-1.1',
  'MPL-2.0'           => 'MPL-2.0',
  (map { ("GFDL-$_-only",               "GFDL-$_", "GFDL-$_-or-later",               "GFDL-$_") } qw(1.2 1.3)),
  (map { ("GFDL-$_-no-invariants-only", "GFDL-$_", "GFDL-$_-no-invariants-or-later", "GFDL-$_") } qw(1.2 1.3)),
  (map { my $v = $_ =~ s/\.0$//r; ("GPL-$_-only",  "GPL-$v",  "GPL-$_-or-later",  "GPL-$v") } qw(1.0 2.0 3.0)),
  (map { my $v = $_ =~ s/\.0$//r; ("LGPL-$_-only", "LGPL-$v", "LGPL-$_-or-later", "LGPL-$v") } qw(2.0 2.1 3.0))
);

# License-named files that list the licenses of bundled components rather than state the terms of their directory
my $INVENTORY = qr/^(?:NOTICE|THIRD[_-]?PARTY)/i;

has 'app';

sub generate_to_file ($self, $id, $file, $stamp = undef) {
  my $app     = $self->app;
  my $reports = $app->reports;
  my $db      = $app->pg->db;
  my $dir     = $app->packages->pkg_checkout_dir($id);
  my $pkg     = $db->select('bot_packages', ['checkout_dir'], {id => $id})->hash;
  my $primary = $reports->declarations($id)->{declarations}[0] // {};

  # The upstream tree is the one directory an archive unpacked into, a directory the checkout already has (a git
  # checkout, debian/) is not one. Files beside it (spec file, tarballs) are packaging, not upstream.
  my @unpacked = map  { $_->[0] } @{Cavil::Checkout->new($dir)->unpacked_files};
  my @roots    = grep { $_ ne 'debian' && !-d $dir->child($_) } uniq map {m{^([^/]+)/}} @unpacked;
  my $raw_root = @roots == 1       ? $roots[0]              : undef;
  my $root     = defined $raw_root ? decode_name($raw_root) : undef;
  my $rel      = sub ($path) {
    $path = original_filename(decode_name($path)) =~ s{\._\d*/.*$}{}r;
    return undef if defined $root && $path !~ s{^\Q$root\E/}{};
    return $path =~ m{^debian/} ? undef : $path;
  };

  my (%findings, %claim_terms, %claim_files, %evidence);
  my $resolve = sub ($spdx, $name, $catch_all = 0) {
    return undef if $catch_all;
    return length($spdx // '') ? $spdx : length($name // '') ? $name : undef;
  };
  my @matched
    = $db->query('SELECT id, filename FROM matched_files WHERE package = ? AND generation = 0', $id)->hashes->each;
  while (my @chunk = splice @matched, 0, 1000) {
    my ($snippets, $matches) = file_license_rows($db, [map { $_->{id} } @chunk]);
    for my $row (@chunk) {
      next unless defined(my $path = $rel->($row->{filename}));
      my $found = file_findings($snippets->{$row->{id}} // [], $matches->{$row->{id}} // [], $resolve);
      next unless @$found;
      $evidence{$path} = 1;

      # Catalogs and documentation name the licenses of other files, a license file states those of its directory
      my $kind = license_terms_kind($path) // '';
      next if $kind eq 'license catalog' || $kind eq 'documentation';
      my ($parent, $name) = $path =~ m{^(?:(.*)/)?([^/]+)$};
      if    (!is_license_filename($path)) { $findings{$path}{$_->{license}} = 1 for @$found }
      elsif ($name !~ $INVENTORY) {
        $claim_terms{$parent // ''}{$_->{license}} = 1 for @$found;
        push @{$claim_files{$parent // ''}}, $path;
      }
    }
  }

  my (%names, %count);
  my %key   = map { $_ => _dep5([keys %{$findings{$_}}],    \%names) } sort keys %findings;
  my %claim = map { $_ => _dep5([keys %{$claim_terms{$_}}], \%names) } sort keys %claim_terms;
  $count{$_}++ for values %key;
  my $star = $claim{''} // (sort { $count{$b} <=> $count{$a} || $a cmp $b } keys %count)[0];

  my $tree = {};
  for my $path (keys %key, grep {length} keys %claim) {
    my @segs = split m{/}, $path;
    my $name = defined $key{$path} ? pop @segs : undef;
    my $node = $tree;
    $node = $node->{dirs}{$_} //= {} for @segs;
    $node->{files}{$name} = $key{$path} if defined $name;
  }
  _summarize($tree, '', \%claim);
  my (%globs, %cover);
  _compress($tree, '', $star // '', 0, \%claim, \%globs, \%cover);

  # The paragraph of the most specific glob wins, as the last matching one does in the format
  my $stanza_of = sub ($path) {
    my @segs = split m{/}, $path;
    for (; @segs; pop @segs) {
      return $_ for grep {defined} $cover{join '/', @segs};
    }
    return defined $star ? "-1\t$star" : undef;
  };
  my %notices;
  for my $row (@{$reports->copyrights($id)}) {
    next unless length(my $notice = $row->{copyright} =~ s/^(?:copyright\b|\(c\)|©|[\s:])+//ir);
    for my $path (grep {defined} map { $rel->($_) } @{$row->{files}}) {
      next unless defined(my $stanza = $stanza_of->($path));
      $notices{$stanza}{$notice} = 1;
    }
  }

  # Paragraphs nested in a directory with its own license file come after it, the rest are disjoint
  my @stanzas = sort { ($a =~ /^(-?\d+)/)[0] <=> ($b =~ /^(-?\d+)/)[0] || $a cmp $b } keys %globs;
  unshift @stanzas, "-1\t$star" if defined $star;
  my (@paragraphs, @silent);
  for my $stanza (@stanzas) {
    my $license = (split /\t/, $stanza)[1];
    my @lines   = _field('Files', $stanza =~ /^-1\t/ ? ['*'] : [sort @{$globs{$stanza}}]);
    if ($notices{$stanza}) { push @lines, _field('Copyright', [sort keys %{$notices{$stanza}}]) }
    else                   { push @silent, $license }
    push @paragraphs, join '', @lines, "License: $license\n";
  }

  my ($existing)
    = grep { -f $_ } map { $dir->child('.unpacked', @$_, 'debian', 'copyright') } defined $raw_root ? [$raw_root] : (),
    [];
  my ($excluded, $kept, $standalone) = _existing($existing);
  push @paragraphs, @$kept;

  # Missing text stays missing, lintian reports an absent paragraph where it would pass a placeholder
  my (%used, %defined, @unresolved);
  $used{$_} = 1 for map { dep5_terms($_) } uniq map { (split /\t/)[1] } @stanzas;
  my $source = $names{source};
  my $terms  = license_terms($app->patterns, [uniq sort map { $source->{$_} } keys %used]);
  for my $term (sort keys %used) {
    if (defined(my $text = _text($terms->{$source->{$term}}))) {
      push @paragraphs, "License: $term\n" . _continuation($text);
      $defined{lc $term} = 1;
    }
    else { push @unresolved, $term }
  }

  # The packaging paragraph may name a license only its own standalone paragraph defines
  for my $block (@$kept) {
    next unless my ($license) = $block =~ /^License:[ \t]*([^\n]*)\n(?![ \t])/mi;
    push @paragraphs, grep {defined} map { $defined{lc $_}++ ? undef : $standalone->{lc $_} } dep5_terms(trim $license);
  }

  my @comment = ("Draft generated by Cavil from source checkout $pkg->{checkout_dir}, review it before use.");
  push @comment, 'Cavil found no license evidence in this package.' unless defined $star;
  for my $parent (sort grep { @{$claim_files{$_}} > 1 } keys %claim_files) {
    my @names = sort @{$claim_files{$parent}};
    my $last  = pop @names;
    push @comment,
        'The licenses of '
      . join(', ', @names)
      . " and $last are combined with \"and\", if they are"
      . ' alternatives it has to be "or".';
  }
  my $bare = grep { !$evidence{$_} } uniq grep {defined} map { $rel->($_) } @unpacked;
  push @comment, "Files without license evidence of their own, licensed like the paragraph covering them: $bare."
    if $bare && defined $star;
  push @comment, 'No copyright notice was found for files licensed ' . join('; ', uniq sort @silent) . '.' if @silent;
  push @comment, 'No license text could be resolved for ' . join(', ', @unresolved) . '.' if @unresolved;
  push @comment, 'Add a "Files: debian/*" paragraph for the packaging.' unless @$kept;

  my $header = "Format: @{[FORMAT]}\n";
  $header .= "Upstream-Name: $primary->{name}\n" if length($primary->{name} // '');
  $header .= "Source: $primary->{url}\n"         if length($primary->{url}  // '');
  $header .= $excluded;
  $header .= "Comment: " . shift(@comment) . "\n" . join '', map {" .\n $_\n"} @comment;

  my ($handle, $tmp) = document_writer($file, $stamp);
  $handle->print(encode('UTF-8', join "\n", $header, @paragraphs));
  $handle->close;
  $tmp->move_to($file);
}

# A directory with its own license file gets "dir/*" for that license, and so does one whose files (at least two)
# share a license that differs from the one around them. Exceptions inside the first kind are one level deeper.
sub _compress ($node, $dir, $enclosing, $level, $claim, $globs, $cover) {
  my $prefix = length $dir ? "$dir/" : '';
  for my $name (sort keys %{$node->{dirs} // {}}) {
    my $child = $node->{dirs}{$name};
    my $path  = "$prefix$name";
    my @keys  = keys %{$child->{keys}};

    if (defined(my $own = $claim->{$path})) {
      _glob_for($globs, $cover, $level, $own, $path, '/*') if $own ne $enclosing;
      _compress($child, $path, $own, $own eq $enclosing ? $level : $level + 1, $claim, $globs, $cover);
    }
    elsif (@keys == 1 && $keys[0] eq $enclosing) {next}
    elsif (@keys == 1 && $child->{count} >= 2)   { _glob_for($globs, $cover, $level, $keys[0], $path, '/*') }
    else { _compress($child, $path, $enclosing, $level, $claim, $globs, $cover) }
  }

  for my $name (sort keys %{$node->{files} // {}}) {
    my $key = $node->{files}{$name};
    _glob_for($globs, $cover, $level, $key, "$prefix$name", '') unless $key eq $enclosing;
  }
}

sub _continuation ($text) {
  my @lines = split /\n/, $text =~ s/^\s*\n|\s+$//gr;
  return join('', map { length trim($_) ? " $_\n" : " .\n" } @lines) =~ s/(?: \.\n)+/ .\n/gr;
}

# One DEP-5 expression per file, from the distinct findings. A license without an SPDX identifier becomes a
# LicenseRef, which can never be read back as an SPDX license, made unique because short names ignore case.
sub _dep5 ($findings, $names) {
  my (@complex, @simple);
  for my $finding (sort +uniq @$findings) {
    my $dep5 = $names->{short}{$finding} //= _short($finding, $names);
    if   ($dep5 =~ /\s(?:and|or)\s/) { push @complex, $dep5 }
    else                             { push @simple,  $dep5 }
  }
  return join ', and ', @complex, @simple ? join(' and ', @simple) : ();
}

sub _short ($finding, $names) {
  my $source = $names->{source} //= {};
  if (defined(my $dep5 = dep5_expression($finding))) {
    for my $leaf (_leaves(lic($finding)->canonicalize->tree)) {
      my $term = dep5_expression($leaf);
      $source->{$term} = $leaf;
      $names->{taken}{lc $term} = 1;
    }
    return $dep5;
  }

  my $base = 'LicenseRef-' . ($finding =~ s/[^A-Za-z0-9.]+/-/gr =~ s/^-+|-+$//gr || 'unnamed');
  my ($dep5, $n) = ($base, 1);
  $dep5                     = "$base-" . ++$n while $names->{taken}{lc $dep5};
  $names->{taken}{lc $dep5} = 1;
  $source->{$dep5}          = $finding;
  return $dep5;
}

# The packager's own decisions about debian/* and excluded files, which no scan of the source can derive
sub _existing ($file) {
  return ('', [], {}) unless $file;
  my ($header, @blocks) = dep5_blocks($file->slurp);
  return ('', [], {}) unless $header && grep { exists $header->[0]{$_} } qw(format format-specification);

  my $excluded = join '', map {"$_\n"} $header->[1] =~ /^(Files-Excluded[\w-]*:[^\n]*(?:\n[ \t][^\n]*)*)/mig;
  my (@kept, %standalone);
  for my $block (@blocks) {
    my ($fields, $text) = @$block;
    if (defined $fields->{files}) {
      my @globs = split ' ', $fields->{files};
      push @kept, $text if @globs && !grep { !m{^debian/} } @globs;
    }
    elsif (defined $fields->{license}) { $standalone{lc trim((split /\n/, $fields->{license})[0] // '')} = $text }
  }
  return ($excluded, \@kept, \%standalone);
}

sub _field ($name, $values) {
  return () unless @$values;
  return "$name: $values->[0]\n" . join '', map {" $_\n"} @$values[1 .. $#$values];
}

sub _glob_for ($globs, $cover, $level, $key, $path, $suffix) {
  my $stanza = "$level\t$key";
  push @{$globs->{$stanza}}, ($path =~ s/([\\*?])/\\$1/gr =~ s/\s/?/gr) . $suffix;
  $cover->{$path} = $stanza;
}

sub _leaves ($tree) { $tree->{op} ? (_leaves($tree->{left}), _leaves($tree->{right})) : $tree->{license} }

# Every license below a directory, its own license files included, and how many files carry evidence
sub _summarize ($node, $dir, $claim) {
  my $prefix = length $dir ? "$dir/" : '';
  my %keys   = map { $_ => 1 } values %{$node->{files} // {}};
  my $count  = keys %{$node->{files} // {}};
  for my $name (keys %{$node->{dirs} // {}}) {
    my $child = $node->{dirs}{$name};
    _summarize($child, "$prefix$name", $claim);
    $keys{$_} = 1 for keys %{$child->{keys}};
    $count += $child->{count};
  }
  $keys{$claim->{$dir}} = 1 if length $dir && defined $claim->{$dir};
  @$node{qw(keys count)} = (\%keys, $count);
}

# The "Copyright <year> <owner>" line opening a license template is a placeholder, holders go in Copyright fields.
# Later ones are part of the license's own instructions, such as the GPL appendix, and stay.
sub _text ($terms) {
  return undef unless $terms && $terms->{complete};
  return join "\n\n", map {
    my ($atom, $text) = @$_;
    $COMMON{$atom}
      ? "On Debian systems, the complete text of this license can be found in /usr/share/common-licenses/$COMMON{$atom}."
      : $text =~ s/\A((?:[^\n]*\n){0,3}?)[ \t]*Copyright\b[^\n]*<(?:year|owner|copyright holders)>[^\n]*\n/$1/ir
  } @{$terms->{parts}};
}

1;
