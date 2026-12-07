# SPDX-FileCopyrightText: SUSE LLC
# SPDX-License-Identifier: GPL-2.0-or-later

use Mojo::Base -strict, -signatures;

use FindBin;
use lib "$FindBin::Bin/lib";

use Test::More;
use Test::Mojo;
use Cavil::Test;
use Cavil::Util qw(md5_file);
use Mojo::File  qw(path tempdir);
use Mojo::Date;
use Mojo::JSON qw(true false);

plan skip_all => 'set TEST_ONLINE to enable this test' unless $ENV{TEST_ONLINE};

my $cavil_test = Cavil::Test->new(online => $ENV{TEST_ONLINE}, schema => 'user_api_test');
my $t          = Test::Mojo->new(Cavil => $cavil_test->default_config);
$cavil_test->mojo_fixtures($t->app);

$t->app->patterns->create(pattern => 'SPDX-License-Identifier: Apache-2.0',   license => 'Apache-2.0');
$t->app->patterns->create(pattern => 'SPDX-License-Identifier: GPL-2.0-only', license => 'GPL-2.0-only');
$t->app->pg->db->query('UPDATE license_patterns SET spdx = $1 WHERE license = $1', $_) for qw(Apache-2.0 GPL-2.0-only);

$t->app->patterns->create(pattern => 'SPDX-License-Identifier: LGPL-2.1-or-later', license => 'LGPL-2.1-or-later');
$t->app->patterns->create(pattern => 'SPDX-License-Identifier: MPL-2.0-only',      license => 'MPL-2.0-only');
$t->app->patterns->create(pattern => 'SPDX-License-Identifier: MPL-2.0-or-later',  license => 'MPL-2.0-or-later');
$t->app->patterns->create(
  pattern => 'SPDX-License-Identifier: MIT AND LGPL-2.1-or-later',
  license => 'MIT AND LGPL-2.1-or-later'
);
$t->app->patterns->create(
  pattern => 'SPDX-License-Identifier: MIT AND MPL-2.0-only',
  license => 'MIT AND MPL-2.0-only'
);
$t->app->patterns->create(
  pattern => 'SPDX-License-Identifier: MIT AND MPL-2.0-or-later',
  license => 'MIT AND MPL-2.0-or-later'
);
$t->app->patterns->create(
  pattern => 'SPDX-License-Identifier: GPL-2.0-only WITH Classpath-exception-2.0',
  license => 'GPL-2.0-only WITH Classpath-exception-2.0'
);

my $pkg = $t->app->packages->find(1);
my $dir = path($cavil_test->checkout_dir, $pkg->{name}, $pkg->{checkout_dir});
$dir->child('apache_file.txt')->spurt("# SPDX-License-Identifier: Apache-2.0\n\nThis is a test file.\n");
$dir->child('gpl2_file.txt')->spurt("# SPDX-License-Identifier: GPL-2.0-only\n\nThis is another test file.\n");

$t->app->minion->enqueue(unpack => [1]);
$t->app->minion->perform_jobs;

subtest 'API keys' => sub {
  my $key           = '';
  my $expires_epoch = time + 36000;
  my $expires       = Mojo::Date->new($expires_epoch)->to_datetime =~ s/:\d{2}Z$//r;

  subtest 'Create API key' => sub {
    $t->get_ok('/login')->status_is(302)->header_is(Location => '/');

    $t->post_ok('/api_keys' => form => {expires => $expires, type => 'read-only', description => 'Test key'})
      ->status_is(200)
      ->json_is('/created' => 1);
    $t->get_ok('/api_keys/meta')
      ->status_is(200)
      ->json_is('/keys/0/id'    => 1)
      ->json_is('/keys/0/owner' => 2)
      ->json_like('/keys/0/api_key' => qr/^[a-f0-9\-]{20,}$/i)
      ->json_is('/keys/0/description'          => 'Test key')
      ->json_is('/keys/0/write_access'         => 0)
      ->json_is('/keys/0/can_finalize_reviews' => 0)
      ->json_has('/keys/0/expires_epoch');
    $key = $t->tx->res->json('/keys/0/api_key');

    $t->get_ok('/logout')->status_is(302)->header_is(Location => '/');
  };

  subtest 'can_finalize_reviews flag respects type and explicit opt-in' => sub {
    $t->get_ok('/login')->status_is(302);

    # Read-only key with the flag asserted true: flag must be coerced off.
    $t->post_ok('/api_keys' => form =>
        {expires => $expires, type => 'read-only', description => 'RO with flag attempt', can_finalize_reviews => '1'})
      ->status_is(200);

    # Read-write key without the flag: default off.
    $t->post_ok('/api_keys' => form => {expires => $expires, type => 'read-write', description => 'RW default'})
      ->status_is(200);

    # Read-write key with the explicit opt-in: flag on.
    $t->post_ok('/api_keys' => form =>
        {expires => $expires, type => 'read-write', description => 'RW with finalize', can_finalize_reviews => '1'})
      ->status_is(200);

    $t->get_ok('/api_keys/meta')->status_is(200);
    my $keys    = $t->tx->res->json('/keys');
    my %by_desc = map { $_->{description} => $_ } @$keys;
    is $by_desc{'RO with flag attempt'}{can_finalize_reviews}, 0, 'read-only ignores opt-in';
    is $by_desc{'RO with flag attempt'}{write_access},         0, 'still read-only';
    is $by_desc{'RW default'}{can_finalize_reviews},           0, 'read-write defaults off';
    is $by_desc{'RW default'}{write_access},                   1, 'is read-write';
    is $by_desc{'RW with finalize'}{can_finalize_reviews},     1, 'opt-in respected';

    # Cleanup so other subtests still see a known key set.
    for my $k (@$keys) {
      next if $k->{description} eq 'Test key';
      $t->delete_ok("/api_keys/$k->{id}")->status_is(200);
    }

    $t->get_ok('/logout')->status_is(302);
  };

  subtest 'Access API without key' => sub {
    $t->get_ok('/api/v1/whoami')
      ->status_is(401)
      ->json_is('/error' => 'It appears you have insufficient permissions for accessing this resource');
    $t->get_ok('/api/v1/reports')
      ->status_is(401)
      ->json_is('/error' => 'It appears you have insufficient permissions for accessing this resource');
    $t->get_ok('/api/v1/report/1.json')
      ->status_is(401)
      ->json_is('/error' => 'It appears you have insufficient permissions for accessing this resource');
    $t->get_ok('/api/v1/report/1.txt')
      ->status_is(401)
      ->json_is('/error' => 'It appears you have insufficient permissions for accessing this resource');
    $t->get_ok('/api/v1/report/1.mcp')
      ->status_is(401)
      ->json_is('/error' => 'It appears you have insufficient permissions for accessing this resource');
    $t->get_ok('/api/v1/documents/1/spdx')
      ->status_is(401)
      ->json_is('/error' => 'It appears you have insufficient permissions for accessing this resource');
    $t->get_ok('/api/v1/documents/1/notice')
      ->status_is(401)
      ->json_is('/error' => 'It appears you have insufficient permissions for accessing this resource');
  };

  subtest 'Access API with key' => sub {
    $t->get_ok('/api/v1/whoami' => {Authorization => "Bearer $key"})
      ->status_is(200)
      ->json_is('/id', 2)
      ->json_is('/user'         => 'tester')
      ->json_is('/roles'        => ['admin', 'classifier', 'manager'])
      ->json_is('/write_access' => false);
  };

  subtest 'Access reports with API key' => sub {
    $t->get_ok('/api/v1/report/1.json' => {Authorization => "Bearer $key"})
      ->status_is(200)
      ->json_is('/package/id'                      => 1)
      ->json_is('/package/checkout_dir'            => 'c7cfdab0e71b0bebfdf8b2dc3badfecd')
      ->json_is('/report/licenses/Apache-2.0/spdx' => 'Apache-2.0');

    $t->get_ok('/api/v1/report/1.txt' => {Authorization => "Bearer $key"})
      ->status_is(200)
      ->content_like(qr/Package:.+perl-Mojolicious/)
      ->content_like(qr/Checkout:.+c7cfdab0e71b0bebfdf8b2dc3badfecd/)
      ->content_like(qr/Unpacked:.+files/)
      ->content_like(qr/Apache-2.0:.+3 files/);

    $t->get_ok('/api/v1/report/1.mcp' => {Authorization => "Bearer $key"})
      ->status_is(200)
      ->content_like(qr/Package:.+perl-Mojolicious/)
      ->content_like(qr/Checkout:.+c7cfdab0e71b0bebfdf8b2dc3badfecd/)
      ->content_like(qr/Apache-2.0:.+3 files/)
      ->content_like(qr/## Unmatched Snippets/)
      ->content_like(qr/^\* \d+x snippet \d+ /m)
      ->content_like(qr/cavil_search_snippets\(package_id=1\)/);

    # The mcp format exists to be handed to AI, which an embargo forbids, the plain text report is for people
    $t->app->pg->db->update('bot_packages', {embargoed => 1}, {id => 1});
    $t->get_ok('/api/v1/report/1.mcp' => {Authorization => "Bearer $key"})
      ->status_is(403)
      ->content_is('Package is embargoed and may not be processed with AI');
    $t->get_ok('/api/v1/report/1.txt' => {Authorization => "Bearer $key"})->status_is(200);
    $t->app->pg->db->update('bot_packages', {embargoed => 0}, {id => 1});
  };

  subtest 'Access derived documents with API key' => sub {
    $t->get_ok('/api/v1/documents/1/spdx' => {Authorization => "Bearer $key"})
      ->status_is(408)
      ->content_is('being generated');
    $t->get_ok('/api/v1/documents/1/spdx' => {Authorization => "Bearer $key"})
      ->status_is(408)
      ->content_is('being generated');
    $t->app->minion->perform_jobs;
    $t->get_ok('/api/v1/documents/1/spdx' => {Authorization => "Bearer $key"})
      ->status_is(200)
      ->content_type_is('application/json')
      ->json_is('/@context' => 'https://spdx.org/rdf/3.0.1/spdx-context.jsonld');

    # Each document is built on its own, so asking for the SBOM built nothing else
    ok !-e $t->app->packages->document_path(1, 'notice'), 'the NOTICE was not built along with it';
    is $t->app->minion->jobs({tasks => ['documents']})->total, 1, 'one job, for the SBOM alone';
    $t->get_ok('/api/v1/documents/1/notice' => {Authorization => "Bearer $key"})
      ->status_is(408)
      ->content_is('being generated');
    $t->app->minion->perform_jobs;
    ok !-e $t->app->packages->document_path(1, 'dossier'), 'nor the dossier with the NOTICE';
    $t->get_ok('/api/v1/documents/1/notice' => {Authorization => "Bearer $key"})
      ->status_is(200)
      ->content_type_is('text/plain')
      ->header_is('Content-Disposition' => 'attachment; filename="1.NOTICE.txt"')
      ->content_like(qr/^NOTICE for perl-Mojolicious/)
      ->content_like(qr/^Completeness$/m)
      ->content_like(qr/^Copyright \(C\) 2008-2017, Sebastian Riedel and others\.$/m);

    $t->get_ok('/api/v1/documents/1/dep5' => {Authorization => "Bearer $key"})
      ->status_is(408)
      ->content_is('being generated');
    $t->app->minion->perform_jobs;
    $t->get_ok('/api/v1/documents/1/dep5' => {Authorization => "Bearer $key"})
      ->status_is(200)
      ->content_type_is('text/plain')
      ->header_is('Content-Disposition' => 'attachment; filename="1.copyright"')
      ->content_like(qr{^Format: https://www\.debian\.org/doc/packaging-manuals/copyright-format/1\.0/$}m)
      ->content_like(qr/^License: Apache-2\.0$/m);

    # And the SBOM is reachable under the generic route too
    $t->get_ok('/api/v1/documents/1/spdx' => {Authorization => "Bearer $key"})
      ->status_is(200)
      ->json_is('/@context' => 'https://spdx.org/rdf/3.0.1/spdx-context.jsonld');

    $t->get_ok('/api/v1/documents/1/cyclonedx' => {Authorization => "Bearer $key"})->status_is(404);
  };

  subtest 'List reports by external link' => sub {
    subtest 'Find by open request link' => sub {
      $t->post_ok(
        '/requests' => {Authorization => 'Token test_token'} => form => {external_link => 'obs#123', package => 2})
        ->status_is(200)
        ->json_is('/created', 'obs#123');
      $t->post_ok(
        '/requests' => {Authorization => 'Token test_token'} => form => {external_link => 'obs#123', package => 1})
        ->status_is(200)
        ->json_is('/created', 'obs#123');
      $t->get_ok('/api/v1/reports' => {Authorization => "Bearer $key"} => form => {external_link => 'obs#123'})
        ->status_is(200)
        ->json_is('/reports/0/id', 1)
        ->json_is('/reports/1/id', 2)
        ->json_hasnt('/reports/2');
      $t->delete_ok('/requests' => {Authorization => 'Token test_token'} => form => {external_link => 'obs#123'})
        ->status_is(200);
    };

    subtest 'Find by package link' => sub {
      subtest 'Not obsolete' => sub {
        $t->app->pg->db->query('UPDATE bot_packages SET obsolete = false WHERE id = 1');
        $t->get_ok('/api/v1/reports' => {Authorization => "Bearer $key"} => form => {external_link => 'mojo#1'})
          ->status_is(200)
          ->json_is('/reports/0/id', 1)
          ->json_hasnt('/reports/1');
      };

      subtest 'Obsolete' => sub {
        $t->app->pg->db->query('UPDATE bot_packages SET obsolete = true WHERE id = 1');
        $t->get_ok('/api/v1/reports' => {Authorization => "Bearer $key"} => form => {external_link => 'mojo#1'})
          ->status_is(200)
          ->json_hasnt('/reports/0');
        $t->app->pg->db->query('UPDATE bot_packages SET obsolete = false WHERE id = 1');
      };
    };

    subtest 'Look up any cited id' => sub {
      my $bot = {Authorization => 'Token test_token'};
      $t->post_ok('/requests' => $bot => form => {external_link => 'ibs#1',             package => 2})->status_is(200);
      $t->post_ok('/requests' => $bot => form => {external_link => 'soo#pool/other!12', package => 2})->status_is(200);
      $t->post_ok('/requests' => $bot => form => {external_link => 'soo#pool/somethin!12', package => 1})
        ->status_is(200);
      $t->delete_ok('/requests' => $bot => form => {external_link => 'soo#pool/somethin!12'})->status_is(200);
      my $lookup = sub ($q) {
        $t->get_ok('/api/v1/reports' => {Authorization => "Bearer $key"} => form => {q => $q})->status_is(200);
        return [map { $_->{id} } @{$t->tx->res->json('/reports')}];
      };

      is_deeply $lookup->('1'),        [2, 1], 'Cavil id 1 and the request ibs#1 of another review';
      is_deeply $lookup->('ibs#1'),    [2],    'link prefix narrows';
      is_deeply $lookup->('cavil 1'),  [1],    'Cavil narrows';
      is_deeply $lookup->('SR #1'),    [2, 1], 'unknown words are ignored';
      is_deeply $lookup->('other!12'), [2],    'repository narrows Gitea PRs';
      is_deeply $lookup->('https://src.opensuse.org/pool/other/pulls/12'), [2],    'Gitea URL';
      is_deeply $lookup->('12'),                                           [2, 1], 'active before closed';

      $t->get_ok('/api/v1/reports' => {Authorization => "Bearer $key"} => form => {q => 'ibs#1'})
        ->json_is('/reports/0/name',     'perl-Mojolicious')
        ->json_is('/reports/0/obsolete', false)
        ->json_has('/reports/0/state')
        ->json_has('/reports/0/created')
        ->json_is('/reports/0/links/0/text',   'mojo#2')
        ->json_is('/reports/0/links/0/active', true)
        ->json_is('/reports/0/links/2/text',   'ibs#1')
        ->json_is('/reports/0/links/2/active', true)
        ->json_is('/reports/1',                undef);

      # A pasted report URL wins over a request with the same number from a host with similar words
      my $base = $t->ua->server->url->path('')->to_string =~ s{/$}{}r;
      local $t->app->config->{external_link_sources}
        = [{pattern => '^ibs#(\d+)$', url => "$base/request/show/\$1", title => 'Build service request'}];
      is_deeply $lookup->("$base/reviews/details/1"), [1], 'Cavil report URL';
      is_deeply $lookup->("$base/request/show/1"),    [2], 'request URL';

      # The REST API never exposes embargoed reviews
      $t->app->pg->db->query('UPDATE bot_packages SET embargoed = true WHERE id = 2');
      is_deeply $lookup->('1'), [1], 'embargoed review not found by its request';
      $t->get_ok('/api/v1/reports' => {Authorization => "Bearer $key"} => form => {external_link => 'ibs#1'})
        ->status_is(200)
        ->json_is('/reports', []);
      $t->app->pg->db->query('UPDATE bot_packages SET embargoed = false WHERE id = 2');

      # Ephemeral reviews stay out of every search, they are only reachable through the report endpoints
      $t->app->pg->db->query('UPDATE bot_packages SET ephemeral = true WHERE id = 2');
      is_deeply $lookup->('1'), [1], 'ephemeral review not found by its request';
      is_deeply $lookup->('2'), [],  'ephemeral review not found by its id';
      $t->get_ok('/pagination/search/2')->status_is(200)->json_is('/total', 0);
      $t->app->pg->db->query('UPDATE bot_packages SET ephemeral = false WHERE id = 2');

      # Obsolete reviews are never hidden from a cited id
      $t->app->pg->db->query('UPDATE bot_packages SET obsolete = true WHERE id = 1');
      $t->get_ok('/pagination/search/1?notObsolete=true')
        ->status_is(200)
        ->json_is('/lookup',          '1')
        ->json_is('/page/0/id',       2)
        ->json_is('/page/1/id',       1)
        ->json_is('/page/1/obsolete', 1);
      $t->get_ok('/pagination/search/perl-Mojolicious?notObsolete=true')
        ->json_is('/lookup', undef)
        ->json_is('/total',  1);
      $t->app->pg->db->query('UPDATE bot_packages SET obsolete = false WHERE id = 1');

      # Misses are logged on page load and in the API, not on every refresh of the results page
      my @logged;
      my $level = $t->app->log->level;
      my $cb    = $t->app->log->level('info')->on(message => sub ($log, $level, @lines) { push @logged, "@lines" });
      is_deeply $lookup->('999999'), [], 'no match';
      $t->get_ok('/pagination/search/999998')->status_is(200);
      $t->get_ok('/search?q=999997')->status_is(200);
      $t->app->log->level($level)->unsubscribe(message => $cb);
      ok grep({/Lookup without match: 999999/} @logged), 'API miss logged';
      ok !grep({/999998/} @logged),                      'refresh not logged';
      ok grep({/Lookup without match: 999997/} @logged), 'page load miss logged';

      # The query reaches the page as a JavaScript string, not as HTML
      $t->get_ok('/search?q=' . Mojo::Util::url_escape(q{a&b'</script>}))
        ->status_is(200)
        ->content_like(qr/setupReviewSearch\("a&b'<\\\/script>"\)/);

      $t->get_ok('/api/v1/reports' => {Authorization => "Bearer $key"})
        ->status_is(400)
        ->json_is('/error', 'Either q or external_link is required');

      $t->delete_ok('/requests' => $bot => form => {external_link => $_})->status_is(200)
        for 'ibs#1', 'soo#pool/other!12';
    };

    subtest 'Find by mixed links' => sub {
      $t->post_ok(
        '/requests' => {Authorization => 'Token test_token'} => form => {external_link => 'mojo#1', package => 1})
        ->status_is(200)
        ->json_is('/created', 'mojo#1');
      $t->get_ok('/api/v1/reports' => {Authorization => "Bearer $key"} => form => {external_link => 'mojo#1'})
        ->status_is(200)
        ->json_is('/reports/0/id', 1)
        ->json_hasnt('/reports/1');
      $t->delete_ok('/requests' => {Authorization => 'Token test_token'} => form => {external_link => 'mojo#1'})
        ->status_is(200);
    };
  };

  subtest 'API keys from multiple users' => sub {
    my $key = $t->app->api_keys->create(owner => 1, description => 'Other user key', type => 'read-write',
      expires => $expires);

    $t->get_ok('/login')->status_is(302)->header_is(Location => '/');
    $t->get_ok('/api_keys/meta')
      ->status_is(200)
      ->json_is('/keys/0/id'    => 1)
      ->json_is('/keys/0/owner' => 2)
      ->json_hasnt('/keys/1');
    $t->get_ok('/logout')->status_is(302)->header_is(Location => '/');

    $t->get_ok('/api/v1/whoami' => {Authorization => "Bearer $key->{api_key}"})
      ->status_is(200)
      ->json_is('/id', 1)
      ->json_is('/user'         => 'test_bot')
      ->json_is('/roles'        => ['user'])
      ->json_is('/write_access' => true);
  };

  subtest 'Expired API key' => sub {
    $t->app->pg->db->query("UPDATE api_keys SET expires = NOW() - INTERVAL '1 hour' WHERE api_key = ?", $key);
    $t->get_ok('/api/v1/whoami' => {Authorization => "Bearer $key"})
      ->status_is(401)
      ->json_is('/error' => 'It appears you have insufficient permissions for accessing this resource');

    $t->app->pg->db->query("UPDATE api_keys SET expires = NOW() + INTERVAL '10 hours' WHERE api_key = ?", $key);
    $t->get_ok('/api/v1/whoami' => {Authorization => "Bearer $key"})
      ->status_is(200)
      ->json_is('/id', 2)
      ->json_is('/user' => 'tester');
  };

  subtest 'Remove API key' => sub {
    $t->get_ok('/login')->status_is(302)->header_is(Location => '/');

    $t->delete_ok('/api_keys/1')->status_is(200)->json_is('/removed' => 1);
    $t->get_ok('/api/v1/whoami' => {Authorization => "Bearer $key"})
      ->status_is(401)
      ->json_is('/error' => 'It appears you have insufficient permissions for accessing this resource');

    $t->get_ok('/logout')->status_is(302)->header_is(Location => '/');
  };

  subtest 'Removing another users keys is not allowed' => sub {
    $t->get_ok('/login')->status_is(302)->header_is(Location => '/');
    $t->delete_ok('/api_keys/2')->status_is(200)->json_is('/removed' => 0);
    $t->get_ok('/logout')->status_is(302)->header_is(Location => '/');
  }
};

subtest 'Upload API' => sub {
  my $expires = Mojo::Date->new(time + 36000)->to_datetime;

  # tester (id 2) is an admin, so has the infra capability; test_bot (id 1) is only a plain user
  my $admin_rw
    = $t->app->api_keys->create(owner => 2, type => 'read-write', description => 'a-rw', expires => $expires);
  my $admin_ro = $t->app->api_keys->create(owner => 2, type => 'read-only', description => 'a-ro', expires => $expires);
  my $user_rw = $t->app->api_keys->create(owner => 1, type => 'read-write', description => 'u-rw', expires => $expires);

  my $tmp = tempdir;
  my $src = $tmp->child('proj')->make_path;
  $src->child('main.c')->spew("// SPDX-License-Identifier: Apache-2.0\nint main() { return 0; }\n");
  my $archive = $tmp->child('proj.tar.gz');
  is system('tar', '-czf', $archive->to_string, '-C', $src->to_string, '.'), 0, 'archive created';
  my $sum = md5_file($archive->to_string);

  # A fresh form each call: Mojo::UserAgent consumes the file asset while building the request, so a shared
  # hashref would upload empty bytes on the second post.
  my $form = sub {
    my %extra = @_;
    return {name => 'cli-proj', priority => '5', checksum => $sum, tarball => {file => $archive->to_string}, %extra};
  };

  subtest 'Rejected without the infra capability or a write scope' => sub {
    $t->post_ok('/api/v1/packages/upload' => form => $form->())->status_is(401);
    $t->post_ok('/api/v1/packages/upload' => {Authorization => "Bearer $admin_ro->{api_key}"} => form => $form->())
      ->status_is(403);
    $t->post_ok('/api/v1/packages/upload' => {Authorization => "Bearer $user_rw->{api_key}"} => form => $form->())
      ->status_is(403);
  };

  my $id;
  subtest 'Admin write key uploads and attributes to the key user' => sub {
    $t->post_ok('/api/v1/packages/upload' => {Authorization => "Bearer $admin_rw->{api_key}"} => form => $form->())
      ->status_is(200)
      ->json_is('/duplicate'  => false)
      ->json_is('/saved/name' => 'cli-proj');
    $id = $t->tx->res->json('/saved/id');
    ok $id, 'package id returned';
    is $t->app->packages->find($id)->{requesting_user}, 2, 'attributed to the key user, not the bot';
  };

  subtest 'Checksum mismatch is rejected' => sub {
    $t->post_ok('/api/v1/packages/upload' => {Authorization => "Bearer $admin_rw->{api_key}"} => form =>
        $form->(checksum => 'a' x 32))->status_is(400)->json_is('/error' => 'Checksum mismatch');
  };

  subtest 'Re-upload of the same archive is idempotent' => sub {
    $t->post_ok('/api/v1/packages/upload' => {Authorization => "Bearer $admin_rw->{api_key}"} => form => $form->())
      ->status_is(200)
      ->json_is('/duplicate' => true)
      ->json_is('/saved/id'  => $id);
  };

  subtest 'Report is pending with a stage while the review runs' => sub {
    $t->get_ok("/api/v1/report/$id.json" => {Authorization => "Bearer $admin_rw->{api_key}"})
      ->status_is(408)
      ->json_is('/stage' => 'queued');
  };

  subtest 'Report carries the risk verdict' => sub {
    $t->app->minion->perform_jobs;
    $t->get_ok("/api/v1/report/$id.json" => {Authorization => "Bearer $admin_rw->{api_key}"})
      ->status_is(200)
      ->json_is('/package/id'      => $id)
      ->json_is('/acceptable_risk' => 4);
    ok defined $t->tx->res->json('/risk'), 'max risk surfaced for gating';
  };

  subtest 'Ephemeral upload is reviewed but stays out of every listing and is purged' => sub {
    my $esrc = $tmp->child('eph')->make_path;
    $esrc->child('main.c')->spew("// SPDX-License-Identifier: Apache-2.0\nint eph() { return 1; }\n");
    my $earchive = $tmp->child('eph.tar.gz');
    is system('tar', '-czf', $earchive->to_string, '-C', $esrc->to_string, '.'), 0, 'ephemeral archive created';
    my $esum = md5_file($earchive->to_string);

    $t->post_ok(
      '/api/v1/packages/upload' => {Authorization => "Bearer $admin_rw->{api_key}"} => form => {
        name      => 'eph-proj',
        priority  => '5',
        checksum  => $esum,
        ephemeral => 1,
        tarball   => {file => $earchive->to_string}
      }
    )->status_is(200)->json_is('/duplicate' => false)->json_is('/saved/ephemeral' => 1);
    my $eid = $t->tx->res->json('/saved/id');
    ok $eid, 'ephemeral package id returned';

    $t->app->minion->perform_jobs;

    # Reachable directly by id, exactly like a normal report
    $t->get_ok("/api/v1/report/$eid.json" => {Authorization => "Bearer $admin_rw->{api_key}"})
      ->status_is(200)
      ->json_is('/package/id' => $eid);

    # ... but absent from every backlog/search listing, while the normal package is present
    my $pkgs = $t->app->packages;
    my $has  = sub {
      my ($rows, $r) = @_;
      grep { $_->{id} == $r } @$rows;
    };
    my $open = $pkgs->paginate_open_reviews(
      {
        search        => '',
        priority      => 0,
        in_progress   => 'false',
        not_embargoed => 'false',
        notes         => 'any',
        limit         => 100,
        offset        => 0
      }
    )->{page};
    my $search = $pkgs->paginate_review_search(undef,
      {search => '', not_obsolete => 'false', not_embargoed => 'false', limit => 100, offset => 0})->{page};
    my $recent = $pkgs->paginate_recent_reviews(
      {
        search             => '',
        by_user            => 'false',
        ai_assisted        => 'false',
        unresolved_matches => 'false',
        limit              => 100,
        offset             => 0
      }
    )->{page};
    ok $has->($search,  $id),  'normal package is in review search';
    ok !$has->($search, $eid), 'ephemeral package is hidden from review search';
    ok $has->($open,    $id),  'normal package is in the open review backlog';
    ok !$has->($open,   $eid), 'ephemeral package is hidden from the open review backlog';
    ok !$has->($recent, $eid), 'ephemeral package is hidden from recent reviews';

    # Fully purged by the hourly ephemeral cleanup task, leaving no trace
    my $dir = $pkgs->pkg_checkout_dir($eid);
    ok -d $dir, 'ephemeral checkout exists before purge';
    my $src_id = $t->app->pg->db->select('bot_packages', 'source', {id => $eid})->hash->{source};
    $t->app->settings->update('test_bot', {hours_to_keep_ephemeral_packages => 2});
    $t->app->pg->db->query(q{UPDATE bot_packages SET created = NOW() - INTERVAL '1 hour' WHERE id = ?}, $eid);
    $t->app->minion->enqueue('cleanup_ephemeral');
    $t->app->minion->perform_jobs;
    ok defined($pkgs->find($eid)), 'ephemeral package is kept within the retention window';

    $t->app->pg->db->query(q{UPDATE bot_packages SET created = NOW() - INTERVAL '3 hours' WHERE id = ?}, $eid);
    $t->app->minion->enqueue('cleanup_ephemeral');
    $t->app->minion->perform_jobs;

    ok !defined($pkgs->find($eid)),                                          'ephemeral package row is gone';
    ok !$t->app->pg->db->select('bot_sources', 'id', {id => $src_id})->hash, 'ephemeral source row is gone';
    ok !-d $dir,                                                             'ephemeral checkout is removed';
    ok defined($pkgs->find($id)), 'normal package is untouched by the ephemeral purge';
  };

  subtest 'Uploader key can only submit ephemeral reviews' => sub {
    my $uploader = $t->app->users->find_or_create(login => 'api_uploader', roles => ['uploader'])->{id};
    my $up_rw    = $t->app->api_keys->create(owner => $uploader, type => 'read-write', description => 'up-rw',
      expires => $expires);
    my $up_ro
      = $t->app->api_keys->create(owner => $uploader, type => 'read-only', description => 'up-ro', expires => $expires);

    $t->post_ok(
      '/api/v1/packages/upload' => {Authorization => "Bearer $up_ro->{api_key}"} => form => $form->(name => 'up-proj'))
      ->status_is(403);

    $t->post_ok(
      '/api/v1/packages/upload' => {Authorization => "Bearer $up_rw->{api_key}"} => form => $form->(name => 'up-proj'))
      ->status_is(200)
      ->json_is('/saved/ephemeral' => 1);
    ok $t->app->packages->find($t->tx->res->json('/saved/id'))->{ephemeral}, 'forced ephemeral without the flag';

    $t->post_ok('/api/v1/packages/upload' => {Authorization => "Bearer $up_rw->{api_key}"} => form =>
        $form->(name => 'up-proj2', ephemeral => 0))->status_is(200)->json_is('/saved/ephemeral' => 1);
    ok $t->app->packages->find($t->tx->res->json('/saved/id'))->{ephemeral}, 'forced ephemeral despite ephemeral=0';
  };
};

subtest 'License prediction' => sub {
  subtest 'Exact matches' => sub {
    my $exact = $t->app->patterns->closest_licenses('GPL-2.0-only');
    is $exact->{exact}{license}, 'GPL-2.0-only', 'exact identifier match returns -only license';

    $exact = $t->app->patterns->closest_licenses('LGPL-2.1-or-later');
    is $exact->{exact}{license}, 'LGPL-2.1-or-later', 'exact identifier match returns -or-later license';

    $exact = $t->app->patterns->closest_licenses('MPL-2.0+');
    is $exact->{exact}{license}, 'MPL-2.0-or-later', '"+" is treated as the SPDX "-or-later" suffix';

    $exact = $t->app->patterns->closest_licenses('  mit AND   mpl-2.0-only ');
    is $exact->{exact}{license}, 'MIT AND MPL-2.0-only', 'case and whitespace differences still match exactly';
  };

  subtest 'Close matches' => sub {
    my $matches = $t->app->patterns->closest_licenses('MIT LGPL-2.1');
    is_deeply [map { $_->{license} } @{$matches->{closest}}], ['MIT AND LGPL-2.1-or-later', 'LGPL-2.1-or-later'],
      'ranks the compound expression above the bare identifier';

    $matches = $t->app->patterns->closest_licenses('mit lgpl-2.1-or-later');
    is_deeply [map { $_->{license} } @{$matches->{closest}}],
      ['MIT AND LGPL-2.1-or-later', 'LGPL-2.1-or-later', 'MIT AND MPL-2.0-or-later', 'MPL-2.0-or-later'],
      'case-insensitive ranking by trigram similarity';

    $matches = $t->app->patterns->closest_licenses('GPL-2.0 Classpath-exception-2.0');
    is_deeply [map { $_->{license} } @{$matches->{closest}}], ['GPL-2.0-only WITH Classpath-exception-2.0'],
      'ranks the matching WITH-exception license first';

    $matches = $t->app->patterns->closest_licenses('MPL-2.0');
    is_deeply [map { $_->{license} } @{$matches->{closest}}],
      ['MPL-2.0-only', 'MPL-2.0-or-later', 'MIT AND MPL-2.0-only', 'MIT AND MPL-2.0-or-later', 'GPL-2.0-only'],
      'closest standalone identifier ranks ahead of compound expressions';

    $matches = $t->app->patterns->closest_licenses('LicenseRef-MPL-2');
    is_deeply [map { $_->{license} } @{$matches->{closest}}],
      ['MPL-2.0-only', 'MPL-2.0-or-later', 'MIT AND MPL-2.0-only'], 'LicenseRef- prefix is stripped before ranking';

    $matches = $t->app->patterns->closest_licenses('MPL-2-or-later');
    is_deeply [map { $_->{license} } @{$matches->{closest}}],
      ['MPL-2.0-or-later', 'MIT AND MPL-2.0-or-later', 'LGPL-2.1-or-later', 'MIT AND LGPL-2.1-or-later',
      'MPL-2.0-only'], 'ranks the matching -or-later identifier first';

    $matches = $t->app->patterns->closest_licenses('MPL-2+');
    is_deeply [map { $_->{license} } @{$matches->{closest}}],
      ['MPL-2.0-or-later', 'MIT AND MPL-2.0-or-later', 'LGPL-2.1-or-later', 'MIT AND LGPL-2.1-or-later',
      'MPL-2.0-only'], '"+" normalizes to "-or-later" and ranks identically to MPL-2-or-later';

    $matches = $t->app->patterns->closest_licenses('MPL-2-only');
    is_deeply [map { $_->{license} } @{$matches->{closest}}],
      ['MPL-2.0-only', 'MIT AND MPL-2.0-only', 'GPL-2.0-only', 'MPL-2.0-or-later'],
      'ranks the matching -only identifier first';

    $matches = $t->app->patterns->closest_licenses('mpl');
    is_deeply [map { $_->{license} } @{$matches->{closest}}], ['MPL-2.0-only'],
      'a short fragment only matches the closest identifier above threshold';

    $matches = $t->app->patterns->closest_licenses('MIT OR MPL-2.0');
    is_deeply [map { $_->{license} } @{$matches->{closest}}],
      [
      'MIT AND MPL-2.0-or-later',
      'MPL-2.0-or-later',
      'MIT AND MPL-2.0-only',
      'MPL-2.0-only',
      'MIT AND LGPL-2.1-or-later'
      ],
      'suggests the closest known expressions for an unknown OR expression';

    $matches = $t->app->patterns->closest_licenses('MIT AND MPL-2.0');
    is_deeply [map { $_->{license} } @{$matches->{closest}}],
      [
      'MIT AND MPL-2.0-only',
      'MIT AND MPL-2.0-or-later',
      'MPL-2.0-only',
      'MIT AND LGPL-2.1-or-later',
      'MPL-2.0-or-later'
      ],
      'suggests the closest known expressions for an unknown AND expression';
  };

  subtest 'No matches' => sub {
    my $matches = $t->app->patterns->closest_licenses('BSD-2-Clause');
    ok !$matches->{exact}, 'unknown expression has no exact match';
    is_deeply $matches->{closest}, [], 'unknown expression has no close matches';
  };
};

subtest 'Package search API' => sub {
  my $db  = $t->app->pg->db;
  my $usr = $db->select('bot_users', 'id', undef, {limit => 1})->hash->{id};

  my $ro = $t->app->api_keys->create(
    owner       => $usr,
    type        => 'read-only',
    description => 'component search',
    expires     => Mojo::Date->new(time + 36000)->to_datetime
  );
  my $auth = {Authorization => "Bearer $ro->{api_key}"};

  # Two packages that both ship the same vulnerable component; one is embargoed and must stay hidden
  my %common = (api_url => 'https://api.opensuse.org', requesting_user => $usr, project => 'devel:test', priority => 5);
  my $clean  = $t->app->packages->add(
    %common,
    name         => 'security-clean',
    package      => 'security-clean',
    checkout_dir => 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
    srcmd5       => 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa'
  );

  # A second visible package (no component) so pagination has a deterministic set to page through,
  # independent of the fixture packages that earlier subtests legitimately obsolete
  my $clean2 = $t->app->packages->add(
    %common,
    name         => 'security-clean-2',
    package      => 'security-clean-2',
    checkout_dir => 'dddddddddddddddddddddddddddddddd',
    srcmd5       => 'dddddddddddddddddddddddddddddddd'
  );

  my $emb = $t->app->packages->add(
    %common,
    name         => 'security-embargoed',
    package      => 'security-embargoed',
    checkout_dir => 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb',
    srcmd5       => 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb'
  );
  $db->update('bot_packages', {embargoed => 1}, {id => $emb});

  # A third package that also ships the component but is obsolete (superseded) - must also stay hidden
  my $obs = $t->app->packages->add(
    %common,
    name         => 'security-obsolete',
    package      => 'security-obsolete',
    checkout_dir => 'cccccccccccccccccccccccccccccccc',
    srcmd5       => 'cccccccccccccccccccccccccccccccc'
  );
  $db->update('bot_packages', {obsolete => 1}, {id => $obs});

  for my $pid ($clean, $emb, $obs) {
    $db->insert(
      'package_components',
      {
        package => $pid,
        purl    => 'pkg:npm/lodash@4.17.19',
        type    => 'npm',
        name    => 'lodash',
        version => '4.17.19',
        license => 'MIT'
      }
    );
  }

  # A second, non-matching component on the clean package, to prove only matches are attached
  $db->insert(
    'package_components',
    {
      package => $clean,
      purl    => 'pkg:npm/react@18.2.0',
      type    => 'npm',
      name    => 'react',
      version => '18.2.0',
      license => 'MIT'
    }
  );

  subtest 'Requires authentication' => sub {
    $t->get_ok('/api/v1/search' => form => {component => 'lodash'})->status_is(401);
  };

  subtest 'Finds packages by component name, embargoed and obsolete hidden' => sub {
    $t->get_ok('/api/v1/search' => $auth => form => {component => 'lodash'})->status_is(200);
    my $json  = $t->tx->res->json;
    my %by_id = map { $_->{id} => $_ } @{$json->{packages}};
    ok $by_id{$clean}, 'clean package is returned';
    ok !$by_id{$emb},  'embargoed package is not returned even though its component matches';
    ok !$by_id{$obs},  'obsolete package is not returned even though its component matches';
    is_deeply [map { $_->{purl} } @{$by_id{$clean}{components}}], ['pkg:npm/lodash@4.17.19'],
      'only the matching component is attached, with its exact version';
    is $by_id{$clean}{name}, 'security-clean', 'package name in the result';
    ok exists $by_id{$clean}{state},    'state field present';
    ok exists $by_id{$clean}{checksum}, 'checksum field present';
  };

  subtest 'Finds packages by exact purl' => sub {
    $t->get_ok('/api/v1/search' => $auth => form => {component => 'pkg:npm/lodash@4.17.19'})->status_is(200);
    my %by_id = map { $_->{id} => 1 } @{$t->tx->res->json->{packages}};
    ok $by_id{$clean}, 'exact purl finds the package';
  };

  subtest 'Absent component' => sub {
    $t->get_ok('/api/v1/search' => $auth => form => {component => 'no-such-component'})
      ->status_is(200)
      ->json_is('/total'    => 0)
      ->json_is('/packages' => []);
  };

  subtest 'Baseline package search by name (no component)' => sub {
    $t->get_ok('/api/v1/search' => $auth => form => {name => 'security-clean'})->status_is(200);
    my %by_id = map { $_->{id} => $_ } @{$t->tx->res->json->{packages}};
    ok $by_id{$clean}, 'exact package name finds the package';
    is_deeply $by_id{$clean}{components}, [], 'no component query means no components attached';
  };

  subtest 'Embargoed is hidden from a plain name search too' => sub {
    $t->get_ok('/api/v1/search' => $auth => form => {name => 'security-embargoed'})
      ->status_is(200)
      ->json_is('/packages' => []);
  };

  subtest 'No parameters returns a paginated package listing' => sub {
    $t->get_ok('/api/v1/search' => $auth => form => {limit => 5})->status_is(200);
    my $json = $t->tx->res->json;
    ok $json->{total} >= 1,       'returns the package set';
    ok @{$json->{packages}} <= 5, 'respects the limit';
  };

  subtest 'Combining name and component (AND)' => sub {

    # security-clean ships both lodash and react; narrowing by component changes which are attached
    $t->get_ok('/api/v1/search' => $auth => form => {name => 'security-clean', component => 'react'})->status_is(200);
    my $json = $t->tx->res->json;
    is scalar(@{$json->{packages}}), 1,      'name and component both match the clean package';
    is $json->{packages}[0]{id},     $clean, 'the clean package';
    is_deeply [map { $_->{purl} } @{$json->{packages}[0]{components}}], ['pkg:npm/react@18.2.0'],
      'attaches only the queried component';

    # Name matches but the component does not: AND semantics yield nothing
    $t->get_ok('/api/v1/search' => $auth => form => {name => 'security-clean', component => 'no-such'})
      ->status_is(200)
      ->json_is('/total' => 0);
  };

  subtest 'Pagination with limit and offset' => sub {
    my $all = $t->get_ok('/api/v1/search' => $auth => form => {limit => 100})->status_is(200)->tx->res->json;
    ok $all->{total} >= 2, 'at least two visible packages to page through';

    my $p1 = $t->get_ok('/api/v1/search' => $auth => form => {limit => 1, offset => 0})->status_is(200)->tx->res->json;
    my $p2 = $t->get_ok('/api/v1/search' => $auth => form => {limit => 1, offset => 1})->status_is(200)->tx->res->json;
    is scalar(@{$p1->{packages}}), 1,                      'first page holds one package';
    is scalar(@{$p2->{packages}}), 1,                      'second page holds one package';
    isnt $p1->{packages}[0]{id},   $p2->{packages}[0]{id}, 'consecutive pages do not overlap';
    is $p1->{total},               $all->{total},          'total is the full count regardless of the page size';
  };

  subtest 'Invalid parameters are rejected' => sub {
    $t->get_ok('/api/v1/search' => $auth => form => {limit  => 'lots'})->status_is(400);
    $t->get_ok('/api/v1/search' => $auth => form => {offset => 'x'})->status_is(400);
  };
};

done_testing;
