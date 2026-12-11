# SPDX-FileCopyrightText: SUSE LLC
# SPDX-License-Identifier: GPL-2.0-or-later

use Mojo::Base -strict, -signatures;

use FindBin;
use lib "$FindBin::Bin/lib";

use Test::More;
use Test::Mojo;
use Cavil::Test;
use Cavil::Model::Notes qw(REVIEW_ISSUES);

my %desc = map { $_->[0] => $_->[3] } @{REVIEW_ISSUES()};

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

subtest 'open reviews verdict and issue filter' => sub {
  my $notes  = $t->app->notes;
  my $lawyer = $t->app->users->find_or_create(login => 'issue_lawyer', roles => ['lawyer'])->{id};
  my $rec    = sub ($id, $name, $verdict, @tags) {
    $notes->add($id, $name, $lawyer, "Issues for legal reviewer:\n- Checked.\n",
      0, 1, ['review', "verdict:$verdict", @tags]);
  };
  my @notes = (
    $rec->($cve_id, 'cve-pkg',   'needs-human-review', 'issue:pkg-fix'),
    $rec->($plain,  'plain-pkg', 'reject', 'issue:pkg-fix', 'issue:non-free')
  );

  is_deeply $names->('issue:non-free'),   ['plain-pkg'],              'issue name';
  is_deeply $names->('issue=Non-Free'),   ['plain-pkg'],              'case insensitive';
  is_deeply $names->('issue:pkg-fix'),    ['cve-pkg', 'plain-pkg'],   'any issue of a note matches, not just the worst';
  is_deeply $names->('issue:packager'),   ['cve-pkg', 'plain-pkg'],   'packager owner';
  is_deeply $names->('issue:lawyer'),     ['plain-pkg'],              'lawyer owner';
  is_deeply $names->('issue:lawyer cve'), [],                         'combined with free text';
  is_deeply $names->('issue:made-up'),    [],                         'unknown value matches nothing';
  is_deeply $names->('verdict:reject'),   ['plain-pkg'],              'verdict';
  is_deeply $names->('verdict:Reject issue:packager'), ['plain-pkg'], 'verdict and issue combined';
  is_deeply $names->('verdict:none'),                  [],            'every review has a recommendation';

  push @notes, $notes->add($plain, 'plain-pkg', $lawyer, "Looks fine\n", 0, 1, ['review']);
  is_deeply $names->('verdict:reject'), ['plain-pkg'], 'a review note without a verdict is no recommendation';

  push @notes, $rec->($plain, 'plain-pkg', 'needs-human-review');
  is_deeply $names->('issue:lawyer'),   [], 'the newest recommendation decides';
  is_deeply $names->('verdict:accept'), [], 'no AI acceptance yet';

  push @notes, $rec->($plain, 'plain-pkg', 'accept', 'issue:pkg-fix');
  is_deeply $names->('verdict:accept'),            ['plain-pkg'], 'AI acceptance';
  is_deeply $names->('issue:none'),                ['plain-pkg'], 'the old issue:none still finds acceptances';
  is_deeply $names->('verdict:reject issue:none'), [],            'but not combined with another verdict';
  is_deeply $names->('issue:pkg-fix'),             ['cve-pkg'],   'tags on an acceptance are ignored';

  $notes->remove($_->{id}) for splice @notes, 1;
  $notes->remove($notes[0]{id});
  is_deeply $names->('verdict:none'), ['cve-pkg', 'plain-pkg'], 'no recommendation applies';
};

subtest 'product reviews AI filters and summary' => sub {
  my $products = $t->app->products;
  my $product  = $products->find_or_create('just:a:test')->{id};
  $products->update($product, [$cve_id, $plain]);
  my $product_names = sub ($search) {
    my %off  = map { $_ => 'false' } qw(attention unresolved_matches patent trademark export_restricted cla eula);
    my $page = $pkgs->paginate_product_reviews('just:a:test',
      {%off, search => $search, notes => 'any', limit => 100, offset => 0})->{page};
    return [sort map { $_->{name} } @$page];
  };
  my $verdicts = sub ($summary) {
    return {map { my $v = $_; ($v->{verdict} => [@$v{qw(total new accepted rejected)}]) } @{$summary->{verdicts}}};
  };
  my $issues = sub ($summary) {
    return {map { ($_->{name} => [@$_{qw(needs-human-review reject)}]) } @{$summary->{issues}}};
  };

  my $empty = $pkgs->product_ai_summary('just:a:test');
  is $empty->{packages}, 2, 'two packages';
  is_deeply $verdicts->($empty)->{none}, [2, 2, 0, 0], 'without AI reviews every package is in the none count';
  is_deeply [map { $_->{name} } @{$empty->{issues}}],
    ['license-change', 'non-free', 'license-policy', 'compatibility', 'pkg-fix'], 'issues in severity order';
  my $unknown = $pkgs->product_ai_summary('unknown:product');
  is $unknown->{packages}, 0, 'unknown product has no packages';
  is_deeply $verdicts->($unknown)->{none}, [0, 0, 0, 0], 'and nothing to count';

  my $notes  = $t->app->notes;
  my $lawyer = $t->app->users->find_or_create(login => 'issue_lawyer', roles => ['lawyer'])->{id};
  my @notes  = (
    $notes->add(
      $cve_id, 'cve-pkg', $lawyer, "Checked\n", 0, 1,
      ['review', 'verdict:reject', 'issue:pkg-fix', 'issue:license-change']
    ),
    $notes->add($plain, 'plain-pkg', $lawyer, "Checked\n", 0, 1, ['review', 'verdict:accept'])
  );
  $t->app->pg->db->update('bot_packages', {state => 'acceptable'}, {id => $cve_id});

  is_deeply $product_names->(''),                    ['cve-pkg', 'plain-pkg'], 'no filter returns both';
  is_deeply $product_names->('issue:packager'),      ['cve-pkg'],              'decided reviews keep their issue';
  is_deeply $product_names->('verdict:accept'),      ['plain-pkg'],            'AI acceptance';
  is_deeply $product_names->('issue:made-up'),       [],                       'unknown value matches nothing';
  is_deeply $product_names->('issue:pkg-fix cve'),   ['cve-pkg'],              'combined with free text';
  is_deeply $product_names->('issue:pkg-fix plain'), [],                       'free text still narrows';
  is_deeply $product_names->('verdict:reject state:accepted'), ['cve-pkg'],    'AI disagrees with an accepted review';
  is_deeply $product_names->('verdict:accept state:new'),      ['plain-pkg'],  'clean but still open';
  is_deeply $product_names->('state:rejected'),                [],             'state group';
  is_deeply $product_names->('state:acceptable'),              ['cve-pkg'],    'raw state';

  my $summary = $pkgs->product_ai_summary('just:a:test');
  is $summary->{packages}, 2, 'two packages';
  is_deeply $verdicts->($summary),
    {accept => [1, 1, 0, 0], 'needs-human-review' => [0, 0, 0, 0], reject => [1, 0, 1, 0], none => [0, 0, 0, 0]},
    'verdicts by state';
  is_deeply $issues->($summary),
    {
    'license-change' => [0, 1],
    'non-free'       => [0, 0],
    'license-policy' => [0, 0],
    compatibility    => [0, 0],
    'pkg-fix'        => [0, 1]
    },
    'every issue of a note counts';
  is_deeply $summary->{issues}[0],
    {
    name                 => 'license-change',
    label                => 'license change',
    owner                => 'lawyer',
    description          => $desc{'license-change'},
    'needs-human-review' => 0,
    reject               => 1
    },
    'issues carry label and owner';

  my $stream = $products->find_or_create('just:a:test:Update')->{id};
  $products->update($stream, [$cve_id]);
  $products->set_annotation($_, 'Just A Test') for 'just:a:test', 'just:a:test:Update';
  is $pkgs->product_ai_summary('Just A Test')->{packages}, 2, 'a package shared by two codestreams counts once';

  $t->app->pg->db->update('bot_packages', {obsolete => 1}, {id => $plain});
  is $verdicts->($pkgs->product_ai_summary('just:a:test'))->{accept}[0], scalar @{$product_names->('verdict:accept')},
    'counts what the filtered listing shows, obsolete included';
  $t->app->pg->db->update('bot_packages', {obsolete => 0}, {id => $plain});

  $products->set_annotation($_, '') for 'just:a:test', 'just:a:test:Update';
  $products->remove('just:a:test:Update');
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
