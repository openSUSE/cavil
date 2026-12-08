# SPDX-FileCopyrightText: SUSE LLC
# SPDX-License-Identifier: GPL-2.0-or-later

package Cavil::Bom::Detector::PypiVendor;
use Mojo::Base 'Cavil::Bom::Detector::Pypi', -signatures;

# Projects vendored with pypa's "vendoring" tool (pip) strip the dist-info directories and record the
# vendored distributions only in "_vendor/vendor.txt" (older setuptools used "vendored.txt")
sub files ($self) { return (qr{(?:^|/)_vendor/vendor(?:ed)?\.txt$}) }

# A listing of other distributions, like Go's vendor/modules.txt, never the package's own manifest
sub lists_dependencies ($self) {1}

sub parse ($self, $path, $content) {
  my @components;
  for my $line (split /\n/, $$content) {
    $line =~ s/#.*//;
    next unless $line =~ /^\s*([A-Za-z0-9][A-Za-z0-9._-]*)(?:\[[^\]]*\])?\s*==\s*([^\s;]+)/;
    push @components, $self->_component($1, $2, undef, $path);
  }
  return \@components;
}

1;
