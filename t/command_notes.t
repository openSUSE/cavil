# SPDX-FileCopyrightText: SUSE LLC
# SPDX-License-Identifier: GPL-2.0-or-later

use Mojo::Base -strict;

use FindBin;
use lib "$FindBin::Bin/lib";

use Test::More;
use Test::Mojo;
use Cavil::Test;

plan skip_all => 'set TEST_ONLINE to enable this test' unless $ENV{TEST_ONLINE};

my $cavil_test = Cavil::Test->new(online => $ENV{TEST_ONLINE}, schema => 'command_notes_test');
my $t          = Test::Mojo->new(Cavil => $cavil_test->default_config);
my $app        = $t->app;
$cavil_test->mojo_fixtures($app);

my $notes_cmd = sub {
  my $buffer = '';
  {
    open my $handle, '>', \$buffer;
    local *STDOUT = $handle;
    $app->start('notes', @_);
  }
  return $buffer;
};

my $db    = $app->pg->db;
my $notes = $app->notes;
my $bot   = $app->users->find_or_create(login => 'agent_bot', email => 'bot@example.com', roles => ['agent'])->{id};
my $human = $app->users->find(login => 'test_bot')->{id};
my $pkg3  = $app->packages->add(
  name            => 'perl-Mojolicious',
  checkout_dir    => 'e7cfdab0e71b0bebfdf8b2dc3badfecd',
  api_url         => 'https://api.opensuse.org',
  requesting_user => 1,
  project         => 'devel:languages:perl',
  package         => 'perl-Mojolicious',
  srcmd5          => 'e7cfdab0e71b0bebfdf8b2dc3badfecd',
  priority        => 5
);
$db->query("UPDATE bot_packages SET checksum = 'A' WHERE id = 1");
$db->query("UPDATE bot_packages SET checksum = 'B', obsolete = true WHERE id = 2");
$db->query("UPDATE bot_packages SET checksum = 'C' WHERE id = ?", $pkg3);
my $ephemeral = $app->packages->add(
  name            => 'perl-Mojolicious',
  checkout_dir    => 'f7cfdab0e71b0bebfdf8b2dc3badfecd',
  api_url         => 'https://api.opensuse.org',
  requesting_user => 1,
  project         => 'home:tester',
  package         => 'perl-Mojolicious',
  srcmd5          => 'f7cfdab0e71b0bebfdf8b2dc3badfecd',
  priority        => 5
);
$db->query("UPDATE bot_packages SET checksum = 'D', ephemeral = true WHERE id = ?", $ephemeral);

my $review = sub {
  my ($pkg, $author, $verdict, %opts) = @_;
  $notes->add(
    $pkg,    $opts{name} // 'perl-Mojolicious',
    $author, "Note $verdict",
    $opts{lawyer_only},
    $opts{ai} // 1,
    ['review', "verdict:$verdict"],
    $opts{limitation}
  )->{id};
};
my $old_trusted = $review->(1, $bot,   'accept');
my $trusted     = $review->(1, $bot,   'accept');
my $untrusted   = $review->(1, $human, 'reject');
my $obsolete    = $review->(2, $bot,   'accept');
my $pinned      = $review->(2, $bot,   'accept');
$notes->set_pinned($pinned, 1);
my $human_note  = $review->(2,     $human, 'accept', ai          => 0);
my $limitation  = $review->(2,     $bot,   'accept', limitation  => 1);
my $lawyer_only = $review->(2,     $bot,   'accept', lawyer_only => 1);
my $merged      = $review->(undef, $bot,   'reject', name        => 'perl-mojolicious');

my $recs  = $notes->ai_recommendations([1, $pkg3]);
my $guard = $notes->relevant_tagged_note('perl-Mojolicious', 1, 'A', 'review');

subtest 'Stats' => sub {
  my $out = $notes_cmd->();
  like $out, qr/Notes:\s+9\n/,                      'all notes';
  like $out, qr/AI review notes:\s+8\n/,            'AI review notes, including pinned, limitation and lawyer-only';
  like $out, qr/Superseded AI review notes:\s+3\n/, 'superseded';
  like $out, qr/Open reviews:\s+2\n\s+With review note:\s+2\n\s+Without review note yet:\s+0\n/,
    'pinned notes and limitations apply to every review';
  like $out, qr/Recommended accept:\s+1\n.*Without recommendation:\s+1\n/s, 'recommendations';
  like $out, qr/Decided reviews \(not obsolete\):\s+0\n/,                   'nothing decided';

  $db->query('UPDATE package_notes SET pinned = false, limitation = false WHERE id IN (?, ?)', $pinned, $limitation);
  like $notes_cmd->(), qr/Open reviews:\s+2\n\s+With review note:\s+1\n\s+Without review note yet:\s+1\n/,
    'review without a note';
  $db->query('UPDATE package_notes SET pinned = true WHERE id = ?',     $pinned);
  $db->query('UPDATE package_notes SET limitation = true WHERE id = ?', $limitation);
};

subtest 'Check superseded' => sub {
  my $out = $notes_cmd->('--check-superseded');
  like $out, qr/perl-mojolicious\s+perl-Mojolicious\s+2\n/, 'old and obsolete';
  like $out, qr/perl-mojolicious\s+perl-mojolicious\s+1\n/, 'merged name';
  is_deeply [sort { $a <=> $b } map { $_->{id} } @{$notes->superseded_review_notes}],
    [$old_trusted, $obsolete, $merged], 'superseded notes';
};

subtest 'Remove superseded' => sub {
  like $notes_cmd->('--remove-superseded'), qr/Removed 3 superseded review notes/, 'removed';
  my $left = $db->query('SELECT id FROM package_notes ORDER BY id')->arrays->flatten->to_array;
  is_deeply $left, [$trusted, $untrusted, $pinned, $human_note, $limitation, $lawyer_only], 'kept';
  is $recs->{1}{id}, $trusted, 'trusted recommendation';
  is_deeply $notes->ai_recommendations([1, $pkg3]), $recs, 'same recommendations';
  is $notes->relevant_tagged_note('perl-Mojolicious', 1, 'A', 'review'), $guard, 'same idempotency guard';
  like $notes_cmd->('--remove-superseded'), qr/Removed 0 superseded review notes/, 'nothing left';
};

subtest 'Remove oldest' => sub {
  like $notes_cmd->('--remove-oldest', 0), qr/Removed 0 superseded and 0 oldest review notes/, 'nothing';
  like $notes_cmd->('--remove-oldest', 1), qr/Removed 0 superseded and 1 oldest review notes/, 'oldest';
  is $notes->relevant_tagged_note('perl-Mojolicious', 1, 'A', 'review'), $untrusted, 'younger note still applies';
  is_deeply $notes->ai_recommendations([1]), {}, 'no recommendation';

  $review->(1, $bot, 'accept');
  like $notes_cmd->('--remove-oldest', 1), qr/Removed 1 superseded and 1 oldest review notes/, 'superseded first';
  is $notes->relevant_tagged_note('perl-Mojolicious', 1, 'A', 'review'), undef, 'review needs a new note';
  my $left = $db->query('SELECT id FROM package_notes ORDER BY id')->arrays->flatten->to_array;
  is_deeply $left, [$pinned, $human_note, $limitation, $lawyer_only], 'never removed as oldest';
};

done_testing;
