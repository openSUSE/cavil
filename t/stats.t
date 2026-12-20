# SPDX-FileCopyrightText: SUSE LLC
# SPDX-License-Identifier: GPL-2.0-or-later

use Mojo::Base -strict;

use FindBin;
use lib "$FindBin::Bin/lib";

use Test::More;
use Test::Mojo;
use Cavil::Test;

plan skip_all => 'set TEST_ONLINE to enable this test' unless $ENV{TEST_ONLINE};

my $cavil_test = Cavil::Test->new(online => $ENV{TEST_ONLINE}, schema => 'stats_test');
my $t          = Test::Mojo->new(Cavil => $cavil_test->default_config);
$cavil_test->mojo_fixtures($t->app);

subtest 'Statistics' => sub {
  my $app = $t->app;
  my $bot = $app->users->find_or_create(login => 'agent_bot', email => 'bot@example.com', roles => ['agent'])->{id};
  $app->products->update($app->products->find_or_create('openSUSE:Factory')->{id}, [1]);
  $app->notes->add(1, 'perl-Mojolicious', $bot, 'Looks fine', 0, 1, ['review', 'verdict:accept']);

  $t->get_ok('/login')->status_is(302)->header_is(Location => '/');

  $t->get_ok('/stats')->status_is(200)->content_like(qr/id="statistics"/);
  $t->get_ok('/stats/meta')
    ->status_is(200)
    ->json_is('/active_packages',    2)
    ->json_is('/embargoed_packages', 0)
    ->json_is('/open_reviews'         => 2)
    ->json_is('/rejected_packages'    => 0)
    ->json_is('/packages_in_products' => 1)
    ->json_is('/manual_reviews'       => 0)
    ->json_has('/unresolved_matches')
    ->json_has('/performed_reviews')
    ->json_has('/automated_reviews')
    ->json_has('/monthly_performed_reviews')
    ->json_has('/monthly_manual_reviews')
    ->json_has('/monthly_automated_reviews')
    ->json_has('/package_components')
    ->json_has('/imported_activity')
    ->json_has('/imported_activity/0/bucket')
    ->json_has('/imported_activity/0/label')
    ->json_has('/imported_activity/0/count')
    ->json_has('/imported_activity/23/count')
    ->json_has('/weekly_imported_activity')
    ->json_has('/weekly_imported_activity/0/bucket')
    ->json_has('/weekly_imported_activity/0/label')
    ->json_has('/weekly_imported_activity/0/count')
    ->json_has('/weekly_imported_activity/6/count')
    ->json_has('/total_snippets')
    ->json_has('/total_license_patterns')
    ->json_is('/ai_review_coverage/open'     => {total  => 2, noted => 1})
    ->json_is('/ai_review_coverage/decided'  => {total  => 0, noted => 0})
    ->json_is('/ai_review_coverage/verdicts' => {accept => 1, none  => 1});

  $t->get_ok('/logout')->status_is(302)->header_is(Location => '/');
};

done_testing;
