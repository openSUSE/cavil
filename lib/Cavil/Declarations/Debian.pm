# SPDX-FileCopyrightText: SUSE LLC
# SPDX-License-Identifier: GPL-2.0-or-later

package Cavil::Declarations::Debian;
use Mojo::Base -base, -signatures;

use Exporter 'import';
use Cavil::Licenses 'lic';
use Cavil::Util qw(@SPDX_EXCEPTIONS @SPDX_LICENSES);
use List::Util  qw(uniq);
use Mojo::Util  qw(trim);

# The DEP-5 short names that are not just an SPDX identifier in other case or version spelling
my %DEP5
  = (cc0 => 'CC0-1.0', expat => 'MIT', perl => '(Artistic-1.0-Perl OR GPL-1.0-or-later)', python => 'Python-2.0');
my %LICENSES = map { lc($_) => $_ } @SPDX_LICENSES;

our @EXPORT_OK = qw(dep5_blocks dep5_expression dep5_terms);

# The copyright file is the license evidence, the rest comes from its siblings
sub changelog ($self, $rel) { $rel =~ s{copyright$}{changelog}r }
sub file      ($self)       {qr{(?:^|/)debian/copyright$}}
sub format    ($self)       {'debian'}
sub recipe    ($self, $rel) { $rel =~ s{copyright$}{rules}r }

sub parse ($self, $file) {
  my $info       = {};
  my @paragraphs = map { $_->[0] } dep5_blocks($file->slurp);
  if (defined(my $license = _claim(@paragraphs))) {
    $info->{license} = $license;
    my %texts = _texts(@paragraphs);
    my %used  = map { $_ => $texts{$_} } grep { defined $texts{$_} } $license =~ /(LicenseRef-[A-Za-z0-9.-]+)/g;
    $info->{license_texts} = \%used if %used;
  }

  my $control = $file->sibling('control');
  if (-f $control) {
    my $content = $control->slurp;
    ($info->{name})    = $content =~ /^Source:\s*(.+)$/m;
    ($info->{url})     = $content =~ /^Homepage:\s*(.+)$/m;
    ($info->{summary}) = $content =~ /^Description:\s*(.+)$/m;
  }

  my $changelog = $file->sibling('changelog');
  ($info->{version}) = $changelog->slurp =~ /\A\S+\s+\(([^)]+)\)/ if -f $changelog;

  return $info;
}

# Only the machine-readable format makes a claim. The header License describes the whole package, like an RPM
# License tag, without it every Files paragraph counts except the packaging's own (debian/*).
sub _claim (@paragraphs) {
  return undef unless @paragraphs && grep { exists $paragraphs[0]{$_} } qw(format format-specification);
  my $header = shift @paragraphs;
  my @claims = length _synopsis($header->{license}) ? $header : grep {
    grep { !m{^debian/} } split ' ', $_->{files} // ''
  } @paragraphs;
  return undef unless my @synopses = grep {length} map { _synopsis($_->{license}) } @claims;

  my @spdx = map { _expression($_) } @synopses;
  return join ' and ', @synopses if grep { !defined } @spdx;
  my $lic = lic(join ' AND ', map {"($_)"} @spdx);
  return $lic->is_valid ? _normal($lic) : join ' and ', @synopses;
}

# The inverse of the claim, checked by reading it back, so a draft never says something Cavil would read differently
sub dep5_expression ($spdx) {
  my $lic = lic($spdx);
  return undef unless $lic->is_valid && length "$lic";
  my (@and, @or);
  for my $term (uniq @{$lic->canonicalize->terms}) {
    my $tree = lic($term)->tree;
    if ($tree->{op}) { push @or, _dep5_tree($tree) // return undef }
    else             { push @and, _dep5_term($tree->{license}) }
  }
  my $dep5 = join ', and ', @or, @and ? join(' and ', @and) : ();
  my $back = _claim({format => 1, license => $dep5});
  return defined $back && $back eq _normal($lic) ? $dep5 : undef;
}

sub _dep5_term ($leaf) {
  my ($license, $exception) = split / WITH /, $leaf;
  if    ($license eq 'MIT')               { $license = 'Expat' }
  elsif ($license eq 'CC0-1.0')           { $license = 'CC0' }
  elsif ($license =~ /^BSD-(\d)-Clause$/) { $license = "BSD-$1-clause" }
  elsif ($license =~ /^ZPL-([\d.]+)$/)    { $license = "Zope-$1" }
  elsif ($license =~ /^([AL]?GPL|GFDL)-(\d+)\.(\d+)(-no-invariants)?-(only|or-later)$/) {
    $license = $1 . ($4 ? '-NIV' : '') . "-$2" . ($3 ? ".$3" : '') . ($5 eq 'or-later' ? '+' : '');
  }
  return $license unless defined $exception;
  my ($keyword) = $exception =~ /^(.+?)-exception(?:-[\d.]+)?$/i;
  $keyword = $exception unless defined $keyword && (_exception($keyword, $license) // '') eq $exception;
  return "$license with $keyword exception";
}

# DEP-5 can only say "A or B and C" and "A or B, and C", so an "and" nested inside an "or" has to be plain
sub _dep5_tree ($tree, $or = 1) {
  return _dep5_term($tree->{license}) unless my $op = $tree->{op};
  return undef if $op eq 'or' && !$or;
  my @sides = map { _dep5_tree($tree->{$_}, $op eq 'or') // return undef } qw(left right);
  return join " $op ", @sides;
}

sub _exception ($keyword, $name) {
  return $_ for grep { lc eq lc $keyword } @SPDX_EXCEPTIONS;
  my @ids = grep {/^\Q$keyword\E-exception(?:-[\d.]+)?$/i} @SPDX_EXCEPTIONS;
  return $ids[0] if @ids == 1;
  my ($major)   = $name =~ /-(\d+)/;
  my @versioned = defined $major ? grep {/-\Q$major\E\.[\d.]+$/} @ids : ();
  return @versioned == 1 ? $versioned[0] : undef;
}

# A comma ends the precedence of "and" over "or": "A or B, and C" is "(A or B) and C"
sub _expression ($synopsis) {
  my ($first, @groups) = split /\s*,\s*/, $synopsis;
  return undef unless defined(my $expression = _group($first));
  for my $group (@groups) {
    my ($op, $rest) = $group =~ /^(and|or)\s+(.+)$/i;
    my $next = defined $rest ? _group($rest) : undef;
    return undef unless defined $next;
    $expression = "($expression) " . uc($op) . " ($next)";
  }
  return $expression;
}

sub _group ($group) {
  my @parts = split /\s+(and|or)\s+/i, $group;
  my @terms = map { $_ % 2 ? uc $parts[$_] : _term($parts[$_]) } 0 .. $#parts;
  return grep({ !defined } @terms) ? undef : join ' ', @terms;
}

sub _license ($name) {
  my $lc = lc $name;
  return $DEP5{$lc} // $LICENSES{$lc} if $DEP5{$lc} || $LICENSES{$lc};

  if (my ($family, $version, $plus) = $lc =~ /^(.+?)-(\d+(?:\.\d+)*)(\+?)$/) {
    if ($family =~ /^(?:[al]?gpl|gfdl(?:-niv)?)$/) {
      $version .= '.0' unless $version =~ /\./;
      my $niv = $family =~ s/-niv$// ? '-no-invariants' : '';
      return $_ for grep {defined} $LICENSES{"$family-$version$niv-" . ($plus ? 'or-later' : 'only')};
    }
    else {
      $family = 'zpl' if $family eq 'zope';
      return "$_$plus" for grep {defined} map { $LICENSES{"$family-$_"} } $version, "$version.0";
    }
  }

  return _ref($name);
}

sub _normal ($lic) { lic(join ' AND ', sort +uniq @{$lic->canonicalize->terms})->to_string }

# Each paragraph as its fields and its text, for copying a paragraph verbatim
sub dep5_blocks ($text) {
  my @blocks;
  for my $block (split /\n\s*\n/, $text =~ s/\r\n/\n/gr) {
    my ($fields, $name) = ({});
    for my $line (split /\n/, $block) {
      if    ($line =~ /^([^\s:#][^:]*):[ \t]*(.*)$/) { $fields->{$name = lc $1} = $2 }
      elsif (defined $name && $line =~ /^\s/)        { $fields->{$name} .= "\n$line" }
    }
    push @blocks, [$fields, "$block\n"] if %$fields;
  }
  return @blocks;
}

sub dep5_terms ($synopsis) { split /\s*,\s*(?:and|or)\s+|\s+(?:and|or)\s+/i, $synopsis }

sub _ref ($name) {
  return $name if $name =~ /^LicenseRef-[A-Za-z0-9.-]+$/;
  (my $ref = lc $name)  =~ s/\+/-or-later/g;
  $ref                  =~ s/[^a-z0-9.-]+/-/g;
  return "LicenseRef-$ref";
}

# An SPDX document has to define every LicenseRef, by the text the file gives that name or else the name itself
sub _texts (@paragraphs) {
  my %texts;
  for my $value (grep {defined} map { $_->{license} } @paragraphs) {
    my (undef, @lines) = split /\n/, $value;
    my $synopsis = _synopsis($value);
    my $text     = join "\n", map { my $line = s/^\s//r; $line eq '.' ? '' : $line } @lines;
    $texts{_ref($synopsis)} = $text if length trim($text) && $synopsis !~ /,|\s(?:and|or)\s/i;
    for my $term (dep5_terms($synopsis)) {
      $texts{_ref($_)} //= $_ for $term, $term =~ /^(\S+)/;
    }
  }
  return %texts;
}

sub _synopsis ($value) { trim((split /\n/, $value // '')[0] // '') }

sub _term ($term) {
  return undef unless my ($name, $keyword) = $term =~ /^([A-Za-z0-9][\w.+-]*)(?:\s+with\s+([\w.+-]+)\s+exception)?$/i;
  my $license = _license($name);
  return $license unless defined $keyword;
  my $exception = _exception($keyword, $name);
  return defined $exception && $license !~ /\s/ ? "$license WITH $exception" : _ref($term);
}

1;
