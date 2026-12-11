# SPDX-FileCopyrightText: SUSE LLC
# SPDX-License-Identifier: GPL-2.0-or-later

use Mojo::Base -strict, -signatures;

use FindBin;
use lib "$FindBin::Bin/lib";

use Test::More;
use Test::Mojo;
use Cavil::Test;

plan skip_all => 'set TEST_ONLINE to enable this test' unless $ENV{TEST_ONLINE};

my $cavil_test = Cavil::Test->new(online => $ENV{TEST_ONLINE}, schema => 'review_filters_test');
my $t          = Test::Mojo->new(Cavil => $cavil_test->default_config);
$cavil_test->no_fixtures($t->app);
my $pkgs = $t->app->packages;
my $uid  = $t->app->users->find_or_create(login => 'tester')->{id};

my %common = (
  api_url         => 'https://api.opensuse.org',
  requesting_user => $uid,
  project         => 'just:a:test',
  srcmd5          => 'abc1c36647a5d356883d490da2140def',
  priority        => 5
);
my $cve_id
  = $pkgs->add(%common, name => 'cve-pkg', checkout_dir => 'aaa1c36647a5d356883d490da2140def', package => 'cve-pkg');
my $plain = $pkgs->add(%common, name => 'plain-pkg', checkout_dir => 'bbb1c36647a5d356883d490da2140def',
  package => 'plain-pkg');
$pkgs->add_tags($cve_id, ['CVE']);

my $names = sub {
  my $search = shift;
  my $page   = $pkgs->paginate_open_reviews(
    {
      search        => $search,
      priority      => 0,
      in_progress   => 'false',
      not_embargoed => 'false',
      notes         => 'any',
      limit         => 100,
      offset        => 0
    }
  )->{page};
  return [sort map { $_->{name} } @$page];
};
my $recent_names = sub {
  my $search = shift;

  # Mark both reviewed so they appear in the recent listing, then filter
  $t->app->pg->db->query('UPDATE bot_packages SET reviewed = NOW() WHERE id = ANY(?)', [$cve_id, $plain]);
  my $page = $pkgs->paginate_recent_reviews(
    {
      search             => $search,
      by_user            => 'false',
      ai_assisted        => 'false',
      unresolved_matches => 'false',
      limit              => 100,
      offset             => 0
    }
  )->{page};
  return [sort map { $_->{name} } @$page];
};

subtest 'open reviews tag filter' => sub {
  is_deeply $names->(''),              ['cve-pkg', 'plain-pkg'], 'no filter returns both';
  is_deeply $names->('tag:CVE'),       ['cve-pkg'],              'tag:CVE narrows to the tagged package';
  is_deeply $names->('tag=CVE'),       ['cve-pkg'],              'tag=CVE works too';
  is_deeply $names->('tag:cve'),       ['cve-pkg'],              'tag match is case insensitive';
  is_deeply $names->('tag:CVE cve'),   ['cve-pkg'],              'residual text still applies (matches name)';
  is_deeply $names->('tag:CVE plain'), [],                       'residual text excludes the tagged package';
  is_deeply $names->('foo:bar'),       [],                       'unknown field folds into a substring search';
  is_deeply $names->('plain'),         ['plain-pkg'],            'plain text search is unchanged';
};

subtest 'open reviews issue filter' => sub {
  my $notes  = $t->app->notes;
  my $lawyer = $t->app->users->find_or_create(login => 'issue_lawyer', roles => ['lawyer'])->{id};
  my $rec    = sub ($id, $name, @tags) {
    $notes->add($id, $name, $lawyer, "AI-assisted review recommendation: NEEDS HUMAN REVIEW\n", 0, 1,
      ['review', @tags]);
  };
  my @notes = ($rec->($cve_id, 'cve-pkg', 'issue:pkg-fix'), $rec->($plain, 'plain-pkg', 'issue:license-policy'));

  is_deeply $names->('issue:pkg-fix'),        ['cve-pkg'],   'issue name';
  is_deeply $names->('issue=License-Policy'), ['plain-pkg'], 'case insensitive';
  is_deeply $names->('issue:packager'),       ['cve-pkg'],   'packager owner';
  is_deeply $names->('issue:lawyer'),         ['plain-pkg'], 'lawyer owner';
  is_deeply $names->('issue:lawyer cve'),     [],            'combined with free text';
  is_deeply $names->('issue:made-up'),        [],            'unknown value matches nothing';

  push @notes, $rec->($plain, 'plain-pkg');
  is_deeply $names->('issue:lawyer'), [], 'the newest recommendation decides';
  is_deeply $names->('issue:none'),   [], 'no AI acceptance yet';

  push @notes,
    $notes->add($plain, 'plain-pkg', $lawyer, "AI-assisted review recommendation: ACCEPT\n",
    0, 1, ['review', 'issue:pkg-fix']);
  is_deeply $names->('issue:none'),    ['plain-pkg'], 'AI acceptance means no issues';
  is_deeply $names->('issue:pkg-fix'), ['cve-pkg'],   'tags on an acceptance are ignored';

  $notes->remove($_->{id}) for @notes;
};

subtest 'product reviews issue filter' => sub {
  my $products = $t->app->products;
  my $product  = $products->find_or_create('just:a:test')->{id};
  $products->update($product, [$cve_id, $plain]);
  my $product_names = sub ($search) {
    my %off  = map { $_ => 'false' } qw(attention unresolved_matches patent trademark export_restricted cla eula);
    my $page = $pkgs->paginate_product_reviews('just:a:test',
      {%off, search => $search, notes => 'any', limit => 100, offset => 0})->{page};
    return [sort map { $_->{name} } @$page];
  };

  my $notes  = $t->app->notes;
  my $lawyer = $t->app->users->find_or_create(login => 'issue_lawyer', roles => ['lawyer'])->{id};
  my @notes  = (
    $notes->add(
      $cve_id, 'cve-pkg', $lawyer, "AI-assisted review recommendation: NEEDS HUMAN REVIEW\n",
      0, 1, ['review', 'issue:pkg-fix']
    ),
    $notes->add($plain, 'plain-pkg', $lawyer, "AI-assisted review recommendation: ACCEPT\n", 0, 1, ['review'])
  );
  $t->app->pg->db->update('bot_packages', {state => 'acceptable'}, {id => $cve_id});

  is_deeply $product_names->(''),                    ['cve-pkg', 'plain-pkg'], 'no filter returns both';
  is_deeply $product_names->('issue:packager'),      ['cve-pkg'],              'decided reviews keep their issue';
  is_deeply $product_names->('issue:none'),          ['plain-pkg'],            'AI acceptance means no issues';
  is_deeply $product_names->('issue:made-up'),       [],                       'unknown value matches nothing';
  is_deeply $product_names->('issue:pkg-fix cve'),   ['cve-pkg'],              'combined with free text';
  is_deeply $product_names->('issue:pkg-fix plain'), [],                       'free text still narrows';

  $t->app->pg->db->update('bot_packages', {state => 'new'}, {id => $cve_id});
  $notes->remove($_->{id}) for @notes;
};

subtest 'recent reviews tag filter' => sub {
  is_deeply $recent_names->('tag:CVE'), ['cve-pkg'],              'tag:CVE narrows recent reviews';
  is_deeply $recent_names->(''),        ['cve-pkg', 'plain-pkg'], 'no filter returns both recent';
};

subtest 'open reviews sort CVE packages first within a priority' => sub {
  my $id = $pkgs->add(
    %common,
    name         => 'zzz-cve-pkg',
    checkout_dir => 'ccc1c36647a5d356883d490da2140def',
    package      => 'zzz-cve-pkg'
  );
  $pkgs->add_tags($id, ['CVE']);
  my $page = $pkgs->paginate_open_reviews(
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
  is_deeply [map { $_->{name} } @$page], ['cve-pkg', 'zzz-cve-pkg', 'plain-pkg'], 'CVE packages come first';
};

done_testing;
