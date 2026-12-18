# SPDX-FileCopyrightText: SUSE LLC
# SPDX-License-Identifier: GPL-2.0-or-later

package Cavil::Command::notes;
use Mojo::Base 'Mojolicious::Command', -signatures;

use Mojo::Util qw(getopt tablify);

has description => 'Review note management';
has usage       => sub ($self) { $self->extract_usage };

sub run ($self, @args) {
  getopt \@args, 'check-superseded' => \my $check, 'remove-superseded' => \my $remove, 'remove-oldest=i' => \my $oldest;
  my $notes = $self->app->notes;

  if (defined $oldest) {
    my $removed = $notes->remove_oldest_review_notes($oldest);
    return say "Removed $removed->{superseded} superseded and $removed->{oldest} oldest review notes";
  }

  return say 'Removed ' . $notes->remove_superseded_review_notes . ' superseded review notes' if $remove;

  if ($check) {
    my %count;
    $count{"$_->{family}\0$_->{package_name}"}++ for @{$notes->superseded_review_notes};
    return print tablify([map { [split("\0", $_), $count{$_}] } sort keys %count]);
  }

  my $stats = $notes->stats;
  my ($n, $open, $decided, $v) = @$stats{qw(notes open decided verdicts)};
  print tablify(
    [
      ['Notes:',                          $n->{total}],
      ['  AI review notes:',              $n->{ai_review}],
      ['  Superseded AI review notes:',   $n->{superseded}],
      ['  Pinned:',                       $n->{pinned}],
      ['  Limitations:',                  $n->{limitations}],
      ['Open reviews:',                   $open->{total}],
      ['  With review note:',             $open->{noted}],
      ['  Without review note yet:',      $open->{total} - $open->{noted}],
      ['  Recommended accept:',           $v->{accept}               // 0],
      ['  Recommended human review:',     $v->{'needs-human-review'} // 0],
      ['  Recommended reject:',           $v->{reject}               // 0],
      ['  Without recommendation:',       $v->{none}                 // 0],
      ['Decided reviews (not obsolete):', $decided->{total}],
      ['  With review note:',             $decided->{noted}],
      ['  Without review note yet:',      $decided->{total} - $decided->{noted}]
    ]
  );
}

1;

=encoding utf8

=head1 NAME

Cavil::Command::notes - Cavil notes command

=head1 SYNOPSIS

  Usage: APPLICATION notes [OPTIONS]

    script/cavil notes
    script/cavil notes --check-superseded
    script/cavil notes --remove-superseded
    script/cavil notes --remove-oldest 100

  Options:
        --check-superseded    List AI review notes no live review relies on
                              anymore, per family and package name
    -h, --help                Show this summary of available options
        --remove-oldest <n>   Remove superseded AI review notes and the <n>
                              oldest remaining ones, so the next batch run
                              writes them again with the current skill
        --remove-superseded   Remove AI review notes no live review relies on
                              anymore

=cut
