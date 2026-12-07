# SPDX-FileCopyrightText: SUSE LLC
# SPDX-License-Identifier: GPL-2.0-or-later

package Cavil::Declarations::Debian;
use Mojo::Base -base, -signatures;

use Cavil::Licenses 'lic';
use Cavil::Util qw(@SPDX_EXCEPTIONS @SPDX_LICENSES);
use List::Util  qw(uniq);
use Mojo::Util  qw(trim);

# The DEP-5 short names that are not just an SPDX identifier in other case or version spelling
my %DEP5
  = (cc0 => 'CC0-1.0', expat => 'MIT', perl => '(Artistic-1.0-Perl OR GPL-1.0-or-later)', python => 'Python-2.0');
my %LICENSES = map { lc($_) => $_ } @SPDX_LICENSES;

# The copyright file is the license evidence, the rest comes from its siblings
sub file   ($self) {qr{(?:^|/)debian/copyright$}}
sub format ($self) {'debian'}

sub parse ($self, $file) {
  my $info       = {};
  my @paragraphs = _paragraphs($file->slurp);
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
  return join ' and ', @synopses unless $lic->is_valid;
  return lic(join ' AND ', sort +uniq @{$lic->canonicalize->terms})->to_string;
}

sub _exception ($keyword, $name) {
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

sub _paragraphs ($text) {
  my @paragraphs;
  for my $block (split /\n\s*\n/, $text) {
    my ($fields, $name) = ({});
    for my $line (split /\r?\n/, $block) {
      if    ($line =~ /^([^\s:#][^:]*):[ \t]*(.*)$/) { $fields->{$name = lc $1} = $2 }
      elsif (defined $name && $line =~ /^\s/)        { $fields->{$name} .= "\n$line" }
    }
    push @paragraphs, $fields if %$fields;
  }
  return @paragraphs;
}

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
    for my $term (split /\s*,\s*(?:and|or)\s+|\s+(?:and|or)\s+/i, $synopsis) {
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
