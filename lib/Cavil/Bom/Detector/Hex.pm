# SPDX-FileCopyrightText: SUSE LLC
# SPDX-License-Identifier: GPL-2.0-or-later

package Cavil::Bom::Detector::Hex;
use Mojo::Base -base, -signatures;

sub files ($self) { return (qr{(?:^|/)hex_metadata\.config$}) }

# The file is a sequence of Erlang terms, only top-level terms start at column 0. That anchor matters, the
# older format repeats {<<"name">>, ...} for every dependency nested inside "requirements", and key order
# varies between writers.
sub parse ($self, $path, $content) {
  my ($name)    = $$content =~ /^\{<<"name">>,\s*<<"([^"]*)">>\}\./m;
  my ($version) = $$content =~ /^\{<<"version">>,\s*<<"([^"]*)">>\}\./m;
  return [] unless defined $name && length $name && defined $version && length $version;

  my ($list) = $$content =~ /^\{<<"licenses">>,\s*\[(.*?)\]\}\./ms;
  my @ids = defined $list ? $list =~ /<<"([^"]+)">>/g : ();

  return [
    {
      type    => 'hex',
      name    => $name,
      version => $version,
      purl    => 'pkg:hex/' . lc($name) . "\@$version",
      license => @ids ? join(' OR ', @ids) : undef,
      source  => $path
    }
  ];
}

1;
