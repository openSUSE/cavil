# SPDX-FileCopyrightText: SUSE LLC
# SPDX-License-Identifier: GPL-2.0-or-later

package Cavil::Declarations::Debian;
use Mojo::Base -base, -signatures;

use Cavil::Licenses 'lic';

# The copyright file is the license evidence, the rest comes from its siblings
sub file   ($self) {qr{(?:^|/)debian/copyright$}}
sub format ($self) {'debian'}

sub parse ($self, $file) {
  my $info      = {};
  my $copyright = $file->slurp;

  # Only the machine-readable DEP-5 format has a License field, free-form files mention it in prose
  if ($copyright =~ /^Format:/m && (my ($license) = $copyright =~ /^License:[ \t]*(\S.*)$/m)) {

    # DEP-5 short names are mostly SPDX aliases, the BSD ones only differ in case
    (my $spdx = $license) =~ s/\bBSD-(\d)-clause\b/BSD-$1-Clause/g;
    my $lic = lic($spdx);
    $info->{license} = $lic->is_valid ? $lic->canonicalize->to_string : $license;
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

1;
