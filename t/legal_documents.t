# SPDX-FileCopyrightText: SUSE LLC
# SPDX-License-Identifier: GPL-2.0-or-later

use Mojo::Base -strict;

use FindBin;
use lib "$FindBin::Bin/lib";

use Test::More;
use Test::Mojo;
use Cavil::Test;
use Mojo::File qw(path);

plan skip_all => 'set TEST_ONLINE to enable this test' unless $ENV{TEST_ONLINE};

my $cavil_test = Cavil::Test->new(online => $ENV{TEST_ONLINE}, schema => 'legal_documents_test');
my $t          = Test::Mojo->new(Cavil => $cavil_test->default_config);
$cavil_test->mojo_fixtures($t->app);

$t->app->pg->db->query('DELETE FROM license_patterns');
$t->app->patterns->create(pattern => "SPDX-License-Identifier: $_", license => $_) for qw(Artistic-2.0 Apache-2.0);
$t->app->pg->db->query('UPDATE license_patterns SET spdx = $1 WHERE license = $1', $_) for qw(Artistic-2.0 Apache-2.0);

# Catch-all patterns count as recognition; bare keywords do not.
$t->app->patterns->create(pattern => 'All rights reserved by the authors', license => 'Any copyright');
$t->app->patterns->create(pattern => 'redistribution of this document');

my $pkg = $t->app->packages->find(1);
my $dir = path($cavil_test->checkout_dir, $pkg->{name}, $pkg->{checkout_dir});

# Partial recognition exercises coverage outside snippet resolution.
$dir->child('LICENSE')->spurt(<<'EOF');
SPDX-License-Identifier: Artistic-2.0
All rights reserved by the authors

You may not use this software for evil.
You may not use this software commercially without a separate agreement.
Contact sales@example.com for enterprise terms.
There is a redistribution of this document clause hiding on this line.
EOF

# Nothing left over, so the row states its size and stops
$dir->child('COPYING')->spurt("SPDX-License-Identifier: Apache-2.0\n");

# Bundled components with their licenses quoted, which the package has to pass on but is not licensed under
$dir->child('THIRD_PARTY.md')->spurt("# Bundled\n\nSPDX-License-Identifier: Apache-2.0\nfrom github.com/foo/bar\n");

# Vendored licenses must not bury the package's own document.
$dir->child('vendor', 'foo')->make_path->child('LICENSE')
  ->spurt("# SPDX-License-Identifier: Apache-2.0\n\nBundled dependency terms.\n");
$dir->child('vendor', 'foo', 'NOTICE')->spurt("SPDX-License-Identifier: Apache-2.0\nBundled dependency notice.\n");

$dir->child('src')->make_path->child('license.go')->spurt("# SPDX-License-Identifier: Artistic-2.0\n\npackage main\n");

# A spec that copies no license text into the package
my $spec = $dir->child('perl-Mojolicious.spec');
$spec->spurt($spec->slurp =~ s/^%license .*\n//mr);

$t->app->minion->enqueue(unpack => [1]);
$t->app->minion->perform_jobs;

subtest 'Legal documents and what Cavil can explain of them' => sub {
  ok my $documents = $t->app->reports->annotations(1)->{legal_documents}, 'documents stored with the report';
  is $documents->{dropped}, 0, 'nothing was left out by the limit';

  my ($license) = grep { $_->{path} eq 'LICENSE' } @{$documents->{documents}};
  ok $license, 'the top-level LICENSE is listed';
  is $license->{kind},  'license', 'kind is carried on every row';
  is $license->{lines}, 6,         'blank lines do not count towards the total';

  is $license->{unexplained}, 4, 'catch_all markers count as recognised, bare keyword matches do not';

  my ($copying) = grep { $_->{path} eq 'COPYING' } @{$documents->{documents}};
  is $copying->{lines},       1, 'a document that is nothing but a tag is one line';
  is $copying->{unexplained}, 0, 'and has nothing left over';

  my ($attribution) = grep { $_->{path} eq 'THIRD_PARTY.md' } @{$documents->{documents}};
  is $attribution->{kind},        'attribution', 'an attribution is listed as one';
  is $attribution->{unexplained}, 2,             'and measured like any other document';

  my @paths = map { $_->{path} } @{$documents->{documents}};
  is_deeply \@paths, ['COPYING', 'LICENSE', 'THIRD_PARTY.md'],
    'a vendored license, a vendored attribution and a Go file named license.go are left out';
};

subtest 'Report metadata carries the documents with file browser links' => sub {
  $t->get_ok('/login')->status_is(302);

  $t->get_ok('/reviews/meta/1')
    ->status_is(200)
    ->json_is('/legal_documents/documents/1/path',        'LICENSE')
    ->json_is('/legal_documents/documents/1/lines',       6)
    ->json_is('/legal_documents/documents/1/unexplained', 4)
    ->json_is('/legal_documents/documents/1/kind',        'license')
    ->json_like('/legal_documents/documents/1/url', qr!/reviews/file_view/1/LICENSE!)
    ->json_is('/legal_documents/dropped', 0);
};

# Every package in production starts out like this, because the documents are only written when a
# package is analyzed. Package 2 of the standard fixtures is imported but never indexed, so it is the
# real thing rather than a doctored row.
subtest 'A package that has not been analyzed yet simply has no documents' => sub {
  is $t->app->reports->annotations(2), undef, 'nothing stored';

  $t->get_ok('/reviews/meta/2')
    ->status_is(200)
    ->json_is('/legal_documents', undef, 'the metadata says so explicitly, so the UI renders nothing');
};

# Both reports mark file paths with backticks; kept in a single-quoted variable so the pattern itself
# stays free of them.
my $DOCUMENT_LINE = '`LICENSE`: 6 lines, 4 unknown';
my $COVERED_LINE  = '`COPYING`: 1 line';
my $MCP_DOCUMENT  = '`LICENSE`: Artistic-2.0, 6 lines, 4 unknown';
my $MCP_COVERED   = '`COPYING`: Apache-2.0, 1 line';
my $ATTRIBUTION   = '`THIRD_PARTY.md`: attribution, 3 lines, 2 unknown';
my $MCP_ATTRIBUTE = '`THIRD_PARTY.md`: attribution, Apache-2.0, 3 lines, 2 unknown';

subtest 'Text report lists the documents' => sub {
  $t->get_ok('/reviews/report/1.txt')->status_is(200);
  ok my $text = $t->tx->res->text, 'text response';

  like $text, qr/## Legal Documents/,  'documents get a section';
  like $text, qr/\Q$DOCUMENT_LINE\E/,  'with the unknown remainder';
  like $text, qr/\Q$COVERED_LINE\E\n/, 'and a fully matched document stating only its size';
  like $text, qr/\Q$ATTRIBUTION\E\n/,  'an attribution is named as one';

  unlike $text, qr/## Declared License/, 'and nothing grades the declared license';

  like $text, qr/## Copied Files\n\nNo license text is copied into the package, the spec has no `%license` line\./,
    'a spec without a license text says so';
};

subtest 'MCP report lists the documents' => sub {
  my $mcp = $t->app->build_controller->mcp_report(1);

  like $mcp, qr/## Legal Documents/,   'documents reach the AI too';
  like $mcp, qr/\Q$MCP_DOCUMENT\E/,    'naming the license, so it can check the obligations';
  like $mcp, qr/\Q$MCP_COVERED\E\n/,   'and can skip the one there is nothing to read in';
  like $mcp, qr/\Q$MCP_ATTRIBUTE\E\n/, 'and knows an attribution does not license the package';

  like $mcp, qr/^Declared-License: Artistic-2\.0 \(from perl-Mojolicious\.spec\)$/m,
    'the declared value is still in the header';
  unlike $mcp, qr/^Declaration:/m, 'but nothing grades it';
};

done_testing;
