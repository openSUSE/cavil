# SPDX-FileCopyrightText: SUSE LLC
# SPDX-License-Identifier: GPL-2.0-or-later

package Cavil::PatternEngine;
use Mojo::Base -strict, -signatures;

use Cavil::Matcher;

# Bound generated one-line content here; the matcher reads files separately.
use constant MAX_LINE_SIZE => 8000;

sub read_lines ($path, $lines) {
  my $rows = Cavil::Matcher::read_lines($path, $lines);

  # Preserve physical line numbers while truncating content.
  for my $row (@$rows) {
    $row->[2] = substr $row->[2], 0, MAX_LINE_SIZE if length $row->[2] > MAX_LINE_SIZE;
  }

  return $rows;
}

1;
