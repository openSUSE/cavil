# SPDX-FileCopyrightText: SUSE LLC
# SPDX-License-Identifier: GPL-2.0-or-later

use Mojo::Base -strict;

use Test::More;
use Mojo::File qw(path);
use Mojo::JSON qw(from_json);
use Cavil::ReportUtil (
  qw(estimated_risk hard_incompatibilities incompatibility_location is_attribution_filename is_license_filename),
  qw(is_vendored_path),
  qw(license_classification license_compatibility license_document_candidates license_obligations),
  qw(license_obligation_ids minimal_snippet),
  qw(new_license_names new_unresolved_files overlapping_licenses peripheral_scope peripheral_scope_label),
  qw(ranked_incompatibilities),
  qw(report_checksum report_risk report_shortname),
  qw(should_clear_boilerplate should_cover_snippet should_fold_snippet should_overlap_clear smart_edit_snippet),
  qw(spdx_edit_snippet summary_delta summary_delta_risk summary_delta_score unexplained_line_numbers),
  qw(unexplained_lines),
  qw(license_terms_kind)
);

# A small injectable OSADL-style matrix (outbound -> inbound), so the compatibility tests do not depend
# on the bundled data. Only non-compatible cells are present; a missing cell means "compatible".
my $TEST_MATRIX = {
  'Apache-2.0'   => {'GPL-2.0-only' => {compatibility => 'No', explanation => 'apache<-gpl2'}},
  'GPL-2.0-only' => {
    'Apache-2.0'    => {compatibility => 'No',               explanation => 'gpl2<-apache'},
    'GPL-3.0-only'  => {compatibility => 'No',               explanation => 'gpl2<-gpl3'},
    'LGPL-2.1-only' => {compatibility => 'Check dependency', explanation => 'gpl2<-lgpl link only'}
  },
  'GPL-3.0-only' => {'GPL-2.0-only' => {compatibility => 'No',      explanation => 'gpl3<-gpl2'}},
  'MIT'          => {'GPL-2.0-only' => {compatibility => 'No',      explanation => 'mit<-gpl2'}},
  'Zlib'         => {'libpng-2.0'   => {compatibility => 'Unknown', explanation => 'zlib<-libpng unknown'}}
};
use Cavil::Util qw(SNIPPET_SCORE_VERSION extract_spdx_identifiers);

subtest 'is_vendored_path' => sub {
  ok is_vendored_path($_), "$_ is vendored" for qw(
    vendor/foo.c third_party/foo.c 3rdparty/foo.c node_modules/pkg/index.js src/vendor/foo.c
    gomodcache/x.go a/b/vendored/c.rb
  );
  ok is_vendored_path('vendor.obscpio._/curl/http.c'), 'an OBS vendored cpio segment is vendored';
  ok is_vendored_path('build-gomodcache._12/github.com/aws/aws-sdk-go/@v/LICENSE.txt'),
    'an unpacked Go module cache is vendored';
  ok is_vendored_path('vendor/zlib/configure'), 'build files of a vendored dependency are still its code';

  # The package's own code - source, tests, docs - is not vendored, so its declared license applies.
  ok !is_vendored_path($_), "$_ is not vendored" for qw(
    src/main.c lib/Mojo/DOM.pm README.md t/basic.t test/foo.c docs/guide.md examples/demo.c COPYING configure
  );
};

subtest 'estimated_risk' => sub {
  subtest 'Risk 0' => sub {
    is estimated_risk(0, 0.10), 8, 'high risk';
    is estimated_risk(0, 0.20), 7, 'high risk';
    is estimated_risk(0, 0.30), 6, 'high risk';
    is estimated_risk(0, 0.40), 5, 'medium risk';
    is estimated_risk(0, 0.50), 5, 'medium risk';
    is estimated_risk(0, 0.60), 5, 'medium risk';
    is estimated_risk(0, 0.70), 5, 'medium risk';
    is estimated_risk(0, 0.80), 5, 'medium risk';
    is estimated_risk(0, 0.89), 5, 'medium risk';
    is estimated_risk(0, 0.90), 1, 'low risk';
    is estimated_risk(0, 0.94), 1, 'low risk';
    is estimated_risk(0, 0.95), 0, 'low risk';
    is estimated_risk(0, 0.99), 0, 'low risk';
  };

  subtest 'Risk 1' => sub {
    is estimated_risk(1, 0.10), 8, 'high risk';
    is estimated_risk(1, 0.20), 7, 'high risk';
    is estimated_risk(1, 0.30), 7, 'high risk';
    is estimated_risk(1, 0.40), 6, 'high risk';
    is estimated_risk(1, 0.50), 5, 'high risk';
    is estimated_risk(1, 0.60), 5, 'high risk';
    is estimated_risk(1, 0.70), 5, 'high risk';
    is estimated_risk(1, 0.80), 5, 'medium risk';
    is estimated_risk(1, 0.89), 5, 'medium risk';
    is estimated_risk(1, 0.90), 2, 'low risk';
    is estimated_risk(1, 0.93), 2, 'low risk';
    is estimated_risk(1, 0.94), 1, 'low risk';
    is estimated_risk(1, 0.99), 1, 'low risk';
  };

  subtest 'Risk 2' => sub {
    is estimated_risk(2, 0.10), 8, 'high risk';
    is estimated_risk(2, 0.20), 8, 'high risk';
    is estimated_risk(2, 0.30), 7, 'high risk';
    is estimated_risk(2, 0.40), 6, 'high risk';
    is estimated_risk(2, 0.50), 6, 'high risk';
    is estimated_risk(2, 0.60), 5, 'high risk';
    is estimated_risk(2, 0.70), 5, 'high risk';
    is estimated_risk(2, 0.80), 5, 'medium risk';
    is estimated_risk(2, 0.89), 5, 'medium risk';
    is estimated_risk(2, 0.90), 3, 'low risk';
    is estimated_risk(2, 0.92), 3, 'low risk';
    is estimated_risk(2, 0.93), 2, 'low risk';
    is estimated_risk(2, 0.99), 2, 'low risk';
  };

  subtest 'Risk 3' => sub {
    is estimated_risk(3, 0.10), 8, 'high risk';
    is estimated_risk(3, 0.20), 8, 'high risk';
    is estimated_risk(3, 0.30), 7, 'high risk';
    is estimated_risk(3, 0.40), 7, 'high risk';
    is estimated_risk(3, 0.50), 6, 'high risk';
    is estimated_risk(3, 0.60), 5, 'medium risk';
    is estimated_risk(3, 0.70), 5, 'medium risk';
    is estimated_risk(3, 0.80), 5, 'medium risk';
    is estimated_risk(3, 0.90), 4, 'low risk';
    is estimated_risk(3, 0.91), 4, 'low risk';
    is estimated_risk(3, 0.92), 3, 'low risk';
    is estimated_risk(3, 0.99), 3, 'low risk';
  };

  subtest 'Risk 4' => sub {
    is estimated_risk(4, 0.10), 9, 'high risk';
    is estimated_risk(4, 0.20), 8, 'high risk';
    is estimated_risk(4, 0.30), 8, 'high risk';
    is estimated_risk(4, 0.40), 7, 'high risk';
    is estimated_risk(4, 0.50), 7, 'high risk';
    is estimated_risk(4, 0.60), 6, 'high risk';
    is estimated_risk(4, 0.70), 6, 'high risk';
    is estimated_risk(4, 0.80), 5, 'medium risk';
    is estimated_risk(4, 0.90), 5, 'medium risk';
    is estimated_risk(4, 0.91), 4, 'low risk';
    is estimated_risk(4, 0.99), 4, 'low risk';
  };

  subtest 'Risk 5' => sub {
    is estimated_risk(5, 0.10), 9, 'high risk';
    is estimated_risk(5, 0.20), 8, 'high risk';
    is estimated_risk(5, 0.30), 8, 'high risk';
    is estimated_risk(5, 0.40), 7, 'high risk';
    is estimated_risk(5, 0.50), 7, 'high risk';
    is estimated_risk(5, 0.60), 7, 'high risk';
    is estimated_risk(5, 0.70), 6, 'high risk';
    is estimated_risk(5, 0.80), 6, 'high risk';
    is estimated_risk(5, 0.87), 6, 'high risk';
    is estimated_risk(5, 0.88), 5, 'high risk';
    is estimated_risk(5, 0.90), 5, 'medium risk';
    is estimated_risk(5, 0.99), 5, 'medium risk';
  };

  subtest 'Risk 6' => sub {
    is estimated_risk(6, 0.10), 9, 'high risk';
    is estimated_risk(6, 0.20), 8, 'high risk';
    is estimated_risk(6, 0.30), 8, 'high risk';
    is estimated_risk(6, 0.40), 8, 'high risk';
    is estimated_risk(6, 0.50), 8, 'high risk';
    is estimated_risk(6, 0.60), 7, 'high risk';
    is estimated_risk(6, 0.70), 7, 'high risk';
    is estimated_risk(6, 0.80), 7, 'high risk';
    is estimated_risk(6, 0.83), 7, 'high risk';
    is estimated_risk(6, 0.84), 6, 'high risk';
    is estimated_risk(6, 0.90), 6, 'high risk';
    is estimated_risk(6, 0.99), 6, 'high risk';
  };
};

subtest 'license_compatibility' => sub {
  subtest 'No present licenses' => sub {
    is_deeply license_compatibility({}, $TEST_MATRIX), {licenses => [], matrix => {}, proximity => {}},
      'nothing present';
    is_deeply license_compatibility({licenses => {}}, $TEST_MATRIX), {licenses => [], matrix => {}, proximity => {}},
      'no spdx';
  };

  subtest 'Directional sub-matrix among present licenses' => sub {
    my $report = {licenses => {map { $_ => {spdx => $_} } qw(Apache-2.0 GPL-2.0-only MIT)}};
    my $compat = license_compatibility($report, $TEST_MATRIX);
    is_deeply $compat->{licenses}, ['Apache-2.0', 'GPL-2.0-only', 'MIT'], 'participating licenses';

    # OSADL's directional truth is preserved verbatim: MIT <- GPL-2.0-only is "No" but the reverse is
    # compatible (absent), so it is shown one way only.
    is $compat->{matrix}{'Apache-2.0'}{'GPL-2.0-only'}{compatibility}, 'No', 'Apache <- GPL No';
    is $compat->{matrix}{'GPL-2.0-only'}{'Apache-2.0'}{compatibility}, 'No', 'GPL <- Apache No';
    is $compat->{matrix}{'MIT'}{'GPL-2.0-only'}{compatibility},        'No', 'MIT <- GPL No (one way)';
    ok !exists $compat->{matrix}{'GPL-2.0-only'}{'MIT'}, 'GPL <- MIT is compatible (absent)';
    is $compat->{matrix}{'Apache-2.0'}{'GPL-2.0-only'}{explanation}, 'apache<-gpl2', 'explanation verbatim';
  };

  subtest 'Check dependency participates, Unknown-only does not' => sub {
    my $report = {licenses => {map { $_ => {spdx => $_} } qw(GPL-2.0-only LGPL-2.1-only)}};
    my $compat = license_compatibility($report, $TEST_MATRIX);
    is_deeply $compat->{licenses}, ['GPL-2.0-only', 'LGPL-2.1-only'], 'check-dependency licenses participate';
    is $compat->{matrix}{'GPL-2.0-only'}{'LGPL-2.1-only'}{compatibility}, 'Check dependency', 'check cell kept';

    # A pair whose only relationship is "Unknown" does not put the licenses on the axes.
    my $unknown = license_compatibility({licenses => {map { $_ => {spdx => $_} } qw(Zlib libpng-2.0)}}, $TEST_MATRIX);
    is_deeply $unknown, {licenses => [], matrix => {}, proximity => {}}, 'Unknown-only relationship is not surfaced';
  };

  subtest 'Compound expressions, keyword matches and the Classpath exception' => sub {

    # "MIT AND GPL-2.0-only" contributes both identifiers.
    my $report = {licenses => {'Combo' => {spdx => 'MIT AND GPL-2.0-only'}}};
    my $compat = license_compatibility($report, $TEST_MATRIX);
    is $compat->{matrix}{'MIT'}{'GPL-2.0-only'}{compatibility}, 'No', 'compound expression split into identifiers';

    # Keyword-matched files contribute their guessed spdx (missed_files element [3]) so a reviewer sees the
    # possible incompatibility; proximity carries the low confidence, the matrix never hides the pair.
    $report = {
      licenses     => {'Apache-2.0' => {spdx => 'Apache-2.0'}},
      missed_files => {9            => [7, '0.5', 'GPL-2.0', 'GPL-2.0-only']}
    };
    $compat = license_compatibility($report, $TEST_MATRIX);
    is $compat->{matrix}{'Apache-2.0'}{'GPL-2.0-only'}{compatibility}, 'No', 'keyword match contributes a license';

    # "... WITH Classpath-exception-2.0" is stripped, so the GPL side is not counted.
    $report
      = {licenses =>
        {'Excepted' => {spdx => 'GPL-2.0-only WITH Classpath-exception-2.0'}, 'Apache' => {spdx => 'Apache-2.0'}}
      };
    is_deeply license_compatibility($report, $TEST_MATRIX), {licenses => [], matrix => {}, proximity => {}},
      'Classpath exception permits combining GPL with Apache-2.0';

    # ... but a plain GPL-2.0-only elsewhere in the same expression is still counted.
    $report = {
      licenses => {
        'Mixed'  => {spdx => '(GPL-2.0-only WITH Classpath-exception-2.0) AND GPL-2.0-only'},
        'Apache' => {spdx => 'Apache-2.0'}
      }
    };
    $compat = license_compatibility($report, $TEST_MATRIX);
    is $compat->{matrix}{'Apache-2.0'}{'GPL-2.0-only'}{compatibility}, 'No',
      'plain GPL alongside an excepted variant still counts';
  };

  subtest 'Bundled matrix is used by default' => sub {
    my $report = {licenses => {map { $_ => {spdx => $_} } qw(Apache-2.0 GPL-2.0-only)}};
    my $compat = license_compatibility($report);
    is $compat->{matrix}{'Apache-2.0'}{'GPL-2.0-only'}{compatibility}, 'No', 'Apache/GPL-2.0-only flagged from bundle';
    like $compat->{matrix}{'Apache-2.0'}{'GPL-2.0-only'}{explanation}, qr/\S/, 'has a verbatim OSADL explanation';
  };
};

subtest 'license_compatibility proximity ranking' => sub {

  # A raw dig report (pre-sanitize): files keyed by id, licensed matches in risks{risk}{name}{pid} =>
  # [file ids] with the SPDX string on licenses{name}, keyword matches in missed_files{filename}[3].
  subtest 'Deepest common directory per flagged pair' => sub {
    my $report = {
      files    => {1 => 'src/net/tls.c', 2 => 'src/net/http.c', 3 => 'docs/readme.txt'},
      licenses => {'Apache-2.0' => {spdx => 'Apache-2.0'}, 'GPL-2.0-only' => {spdx => 'GPL-2.0-only'}},
      risks    => {
        5 => {
          'Apache-2.0'   => {100 => [1]},      # src/net/tls.c
          'GPL-2.0-only' => {101 => [2, 3]}    # src/net/http.c and docs/readme.txt
        }
      }
    };
    my $prox = license_compatibility($report, $TEST_MATRIX)->{proximity};

    # Closest Apache/GPL files share src/net (depth 2), not the shallower shared root.
    is $prox->{'Apache-2.0'}{'GPL-2.0-only'}{lca_depth}, 2, 'ranked by the deepest shared directory';
    is $prox->{'Apache-2.0'}{'GPL-2.0-only'}{same_file}, 0, 'not a same-file co-occurrence';
    is $prox->{'Apache-2.0'}{'GPL-2.0-only'}{tier},      0, 'src co-location is shipped source';
    is_deeply $prox->{'Apache-2.0'}{'GPL-2.0-only'}{files}, ['src/net/tls.c', 'src/net/http.c'],
      'representative closest file pair';
  };

  subtest 'Distant licenses meet only at the package root' => sub {
    my $report = {
      files    => {1 => 'vendor/apache/a.c', 2 => 'core/gpl/b.c'},
      licenses => {'Apache-2.0' => {spdx => 'Apache-2.0'}, 'GPL-2.0-only' => {spdx => 'GPL-2.0-only'}},
      risks    => {5 => {'Apache-2.0' => {100 => [1]}, 'GPL-2.0-only' => {101 => [2]}}}
    };
    my $prox = license_compatibility($report, $TEST_MATRIX)->{proximity};
    is $prox->{'Apache-2.0'}{'GPL-2.0-only'}{lca_depth}, 0, 'only co-located at the root (least interesting)';
  };

  subtest 'Same file carrying both licenses is the strongest signal' => sub {
    my $report = {
      files    => {1       => 'lib/mix.c'},
      licenses => {'Combo' => {spdx    => 'Apache-2.0 AND GPL-2.0-only'}},
      risks    => {5       => {'Combo' => {100 => [1]}}}
    };
    my $prox = license_compatibility($report, $TEST_MATRIX)->{proximity};
    is $prox->{'Apache-2.0'}{'GPL-2.0-only'}{same_file}, 1, 'same-file co-occurrence flagged';
    is $prox->{'Apache-2.0'}{'GPL-2.0-only'}{lca_depth}, 1, 'depth is that of the file directory';
    is_deeply $prox->{'Apache-2.0'}{'GPL-2.0-only'}{files}, ['lib/mix.c', 'lib/mix.c'], 'both sides are the one file';
  };

  subtest 'Same-file overrides a shallower directory-level co-location' => sub {
    my $report = {
      files    => {1 => 'a/only_apache.c', 2 => 'b/mix.c'},
      licenses => {'Apache-2.0' => {spdx => 'Apache-2.0'}, 'Combo' => {spdx => 'Apache-2.0 AND GPL-2.0-only'}},
      risks    => {5 => {'Apache-2.0' => {100 => [1]}, 'Combo' => {101 => [2]}}}
    };
    my $prox = license_compatibility($report, $TEST_MATRIX)->{proximity};
    is $prox->{'Apache-2.0'}{'GPL-2.0-only'}{same_file}, 1, 'the same-file hit wins over the root-level pair';
  };

  subtest 'Vendored and peripheral files are ranked below source' => sub {

    # The pair meets deep inside src (depth 2) and also in a test fixture: the source co-location wins.
    my $report = {
      files    => {1 => 'src/net/tls.c', 2 => 'src/net/http.c', 3 => 'tests/fixtures/both_licenses.c'},
      licenses => {'Apache-2.0' => {spdx => 'Apache-2.0'}, 'GPL-2.0-only' => {spdx => 'GPL-2.0-only'}},
      risks    => {5 => {'Apache-2.0' => {100 => [1]}, 'GPL-2.0-only' => {101 => [2]}, 'Combo' => {102 => [3]}}}
    };

    # A file that carries both, but only under tests/, must not outrank the real source pair.
    $report->{licenses}{'Combo'} = {spdx => 'Apache-2.0 AND GPL-2.0-only'};
    my $prox = license_compatibility($report, $TEST_MATRIX)->{proximity};
    is $prox->{'Apache-2.0'}{'GPL-2.0-only'}{tier},      0, 'source co-location preferred over a peripheral same-file';
    is $prox->{'Apache-2.0'}{'GPL-2.0-only'}{same_file}, 0, 'the peripheral same-file does not win';
    is $prox->{'Apache-2.0'}{'GPL-2.0-only'}{lca_depth}, 2, 'keeps the real src/net depth';

    # With only the vendored evidence, the pair is surfaced in the vendored tier: that code can still be
    # linked into the build, so it is not as dismissible as a test fixture.
    my $only = {
      files    => {1       => 'third_party/foo/mix.c'},
      licenses => {'Combo' => {spdx    => 'Apache-2.0 AND GPL-2.0-only'}},
      risks    => {5       => {'Combo' => {100 => [1]}}}
    };
    my $pp = license_compatibility($only, $TEST_MATRIX)->{proximity};
    is $pp->{'Apache-2.0'}{'GPL-2.0-only'}{tier},      1, 'vendored-only evidence is the vendored tier';
    is $pp->{'Apache-2.0'}{'GPL-2.0-only'}{same_file}, 1, 'still reports it as a same-file co-occurrence';

    # A vendored dependency's own tests are as ignorable as the package's own, so they lose to vendored code
    # even though the test file is the stronger (same-file) evidence.
    my $mixed = {
      files    => {1 => 'vendor/foo/lib.c', 2 => 'vendor/foo/a.c', 3 => 'vendor/bar/test/mix.c'},
      licenses => {
        'Apache-2.0'   => {spdx => 'Apache-2.0'},
        'GPL-2.0-only' => {spdx => 'GPL-2.0-only'},
        'Combo'        => {spdx => 'Apache-2.0 AND GPL-2.0-only'}
      },
      risks => {5 => {'Apache-2.0' => {100 => [1]}, 'GPL-2.0-only' => {101 => [2]}, 'Combo' => {102 => [3]}}}
    };
    my $mp = license_compatibility($mixed, $TEST_MATRIX)->{proximity};
    is $mp->{'Apache-2.0'}{'GPL-2.0-only'}{tier},      1, 'vendored code beats a test tree inside a vendored one';
    is $mp->{'Apache-2.0'}{'GPL-2.0-only'}{same_file}, 0, 'so the vendored test fixture does not win';
    is_deeply $mp->{'Apache-2.0'}{'GPL-2.0-only'}{files}, ['vendor/foo/lib.c', 'vendor/foo/a.c'],
      'and it points at the vendored code';
  };

  subtest 'Confidence-first selection prefers real files over folds' => sub {

    # Apache-2.0 and GPL-2.0-only both have real matches co-located in top/ (confidence 3), and also meet
    # in one folded file deep/x/y/mix.c (confidence 2, same-file). The stronger real co-location must win,
    # so the reviewer is sent to the real files - not the folded snippet - even though the fold is closer.
    my $report = {
      files           => {1 => 'top/a.c', 2 => 'top/b.c', 3 => 'deep/x/y/mix.c'},
      licenses        => {'Apache-2.0' => {spdx => 'Apache-2.0'}, 'GPL-2.0-only' => {spdx => 'GPL-2.0-only'}},
      risks           => {4 => {'Apache-2.0' => {10 => [1, 3]}, 'GPL-2.0-only' => {11 => [2, 3]}}},
      file_confidence =>
        {1 => {'Apache-2.0' => 3}, 2 => {'GPL-2.0-only' => 3}, 3 => {'Apache-2.0' => 3, 'GPL-2.0-only' => 2}}
    };
    my $p = license_compatibility($report, $TEST_MATRIX)->{proximity}{'Apache-2.0'}{'GPL-2.0-only'};
    is $p->{confidence}, 3, 'chosen co-location is the real-match one';
    is $p->{same_file},  0, 'the fold same-file is not chosen despite being closer';
    is_deeply [sort @{$p->{files}}], ['top/a.c', 'top/b.c'], 'representative files are the real ones';
  };

  subtest 'Unresolved (missed) guesses co-locate same-file only, at low confidence' => sub {

    # File 1 has a real Apache-2.0 match and an unresolved snippet the scorer guessed is GPL-2.0-only
    # (missed_files, same file id). That same-file co-occurrence is surfaced at the lowest confidence - the
    # kernel's ldcw.h case. An unresolved guess in a *sibling* file is deliberately NOT walked (too many
    # unresolved matches in a big package to trace directories for), so only same-file guesses co-locate.
    my $report = {
      files        => {1            => 'src/app.c'},
      licenses     => {'Apache-2.0' => {spdx         => 'Apache-2.0'}},
      risks        => {5            => {'Apache-2.0' => {100 => [1]}}},
      missed_files => {1            => [7, '0.5', 'GPL-2.0', 'GPL-2.0-only']}
    };
    my $compat = license_compatibility($report, $TEST_MATRIX);
    is $compat->{matrix}{'Apache-2.0'}{'GPL-2.0-only'}{compatibility}, 'No', 'guessed license still on the matrix axes';
    my $p = $compat->{proximity}{'Apache-2.0'}{'GPL-2.0-only'};
    is $p->{same_file},  1, 'a real match and an unresolved guess in the one file';
    is $p->{confidence}, 1, 'the weaker side is an unresolved guess, so confidence is lowest';
  };

  subtest 'Core evidence beats a higher-signal peripheral co-location' => sub {

    # Both licenses' real texts sit adjacent in a license catalog (peripheral, same directory), while their
    # real code matches are far apart (they meet only at the package root). The core root co-location must be
    # chosen for research over the tidy peripheral catalog adjacency - the LICENSES/dual case.
    my $report = {
      files =>
        {1 => 'LICENSES/dual/Apache-2.0', 2 => 'LICENSES/dual/GPL-2.0-only', 3 => 'drivers/a/x.c', 4 => 'net/b/y.c'},
      licenses => {'Apache-2.0' => {spdx => 'Apache-2.0'}, 'GPL-2.0-only' => {spdx => 'GPL-2.0-only'}},
      risks    => {5 => {'Apache-2.0' => {100 => [1, 3]}, 'GPL-2.0-only' => {101 => [2, 4]}}}
    };
    my $p = license_compatibility($report, $TEST_MATRIX)->{proximity}{'Apache-2.0'}{'GPL-2.0-only'};
    is $p->{tier},      0, 'the core co-location is chosen over the peripheral license catalog';
    is $p->{lca_depth}, 0, 'the real code meets only at the package root';
  };

  subtest 'A license catalog file is the lowest tier' => sub {
    my $report = {
      files    => {1            => 'linux-firmware-1/WHENCE.processed'},
      licenses => {'Apache-2.0' => {spdx => 'Apache-2.0'}, 'GPL-2.0-only' => {spdx => 'GPL-2.0-only'}},
      risks    => {5            => {'Apache-2.0' => {100 => [1]}, 'GPL-2.0-only' => {101 => [1]}}}
    };
    my $p = license_compatibility($report, $TEST_MATRIX)->{proximity}{'Apache-2.0'}{'GPL-2.0-only'};
    is $p->{same_file}, 1, 'both licenses in WHENCE';
    is $p->{tier},      2, 'but WHENCE only lists licenses, it does not combine them';
  };

  subtest 'No file evidence yields no proximity' => sub {
    my $report = {licenses => {map { $_ => {spdx => $_} } qw(Apache-2.0 GPL-2.0-only)}};
    my $compat = license_compatibility($report, $TEST_MATRIX);
    is_deeply $compat->{licenses}, ['Apache-2.0', 'GPL-2.0-only'], 'still on the axes';
    is_deeply $compat->{proximity}, {}, 'but nothing to rank without per-file data';
  };

  subtest 'An unresolved-only license is flagged and links to its unresolved match' => sub {

    # GPL-3.0-only appears only as an unresolved-snippet guess (docs/notes.txt) and never shares a file with
    # GPL-2.0-only. It still lands on the matrix axes and the pair is flagged, but there is no co-location -
    # so proximity marks it no_colocation and points at the unresolved match's file so the reviewer can open
    # and judge it. This is the linux GPL-3.0-only x Apache-2.0 case.
    my $report = {
      files        => {1              => 'src/app.c', 2 => 'docs/notes.txt'},
      licenses     => {'GPL-2.0-only' => {spdx           => 'GPL-2.0-only'}},
      risks        => {5              => {'GPL-2.0-only' => {100 => [1]}}},
      missed_files => {2              => [9, '0.2', 'GPL-3.0', 'GPL-3.0-only']}
    };
    my $compat = license_compatibility($report, $TEST_MATRIX);
    ok + (grep { $_ eq 'GPL-3.0-only' } @{$compat->{licenses}}), 'unresolved-only license is on the axes';
    ok $compat->{matrix}{'GPL-2.0-only'}{'GPL-3.0-only'},        'and the pair is flagged';
    my $p = $compat->{proximity}{'GPL-2.0-only'}{'GPL-3.0-only'};
    ok $p->{no_colocation}, 'marked not co-located';
    is_deeply $p->{files}, ['docs/notes.txt'], 'links to the unresolved match file, not the resolved side';
  };

  subtest 'Peripheral directory classification' => sub {

    # A single file carrying both licenses is a same-file co-location whose tier is exactly the directory
    # classification, so this pins the full test/docs/examples/vendored/license-catalog policy (and its
    # non-matches) through the public API: 0 shipped source, 1 vendored code, 2 tests/docs/examples. Segments
    # match at any depth and case-insensitively; a mere substring of a segment (testicular) or a
    # license-named source file must NOT be demoted.
    #
    # OBS packs vendored trees into cpio archives, so a "node_modules"/"vendor" directory arrives decorated
    # with the app name and the ".obscpio._" unpack marker (portal_node_modules.obscpio._); those must still
    # be demoted. But the decoration alone is NOT enough: a package whose *primary* source is shipped as
    # <name>.obscpio (obs_scm cpio mode) must stay core, or its real incompatibilities would be hidden - so
    # only a decorated segment whose base is a known vendored marker is demoted.
    my %expect = (
      'src/app.c'                                                                       => 0,
      'lib/net/x.c'                                                                     => 0,
      'gpl.c'                                                                           => 0,
      'src/testicular/x.c'                                                              => 0,
      'test/x.c'                                                                        => 2,
      'tests/x.c'                                                                       => 2,
      'a/testing/b/x.c'                                                                 => 2,
      'doc/x.c'                                                                         => 2,
      'docs/x.c'                                                                        => 2,
      'documentation/x.c'                                                               => 2,
      'examples/x.c'                                                                    => 2,
      'sample/x.c'                                                                      => 2,
      'vendor/x.c'                                                                      => 1,
      'src/pip/_vendor/chardet/x.py'                                                    => 1,
      'third_party/x.c'                                                                 => 1,
      'third-party/x.c'                                                                 => 1,
      '3rdparty/x.c'                                                                    => 1,
      'contrib/x.c'                                                                     => 1,
      'app/node_modules/foo/x.js'                                                       => 1,
      'gomodcache/cache/download/golang.org/toolchain/@v/src/internal/profile/graph.go' => 1,
      'build-gomodcache/cloud.google.com/go/compute/metadata/@v/LICENSE'                => 1,
      'LICENSES/x'                                                                      => 2,
      'agent/THIRD_PARTY_LICENSES/github.com/pkg/errors/LICENSE'                        => 2,
      'cudnn-frontend-1.19.1/include/cudnn_frontend/thirdparty/nlohmann/LICENSE.MIT'    => 1,
      'web/deps/amqp_client/LICENSE-MPL-RabbitMQ'                                       => 1,
      'mariadb-11.8.9/storage/duckdb/third_parties/duckdb/LICENSE'                      => 1,

      # Tests, docs and examples stay ignorable inside a vendored tree, whichever segment comes first.
      'app/node_modules/foo/test/x.js' => 2,
      'vendor/foo/docs/x.md'           => 2,
      'examples/vendor/foo/x.c'        => 2,

      # OBS cpio-decorated vendored trees: demoted.
      'portal_node_modules.obscpio._/package._1132/README.md' => 1,
      'node_modules.obscpio._/foo/x.js'                       => 1,
      'vendor.obscpio._/github.com/pkg/errors/x.go'           => 1,
      'app_vendor.obscpio._/x.c'                              => 1,
      'THIRD_PARTY.obscpio._/x.c'                             => 1,

      # Decoration without a vendored marker base stays core: a main source packed as <name>.obscpio, and a
      # dotted directory the gate must not over-match.
      'linux.obscpio._/kernel/sched.c' => 0,
      'mypackage.obscpio._/src/core.c' => 0,
      'config.d/settings.c'            => 0,
      'src/my_vendored_helpers/x.c'    => 0,

      # Fixture directories whose names are language conventions rather than the bare word "test"
      'harbor-2.15.1/src/pkg/chart/testdata/harbor-schema1/LICENSE' => 2,
      'src/parser/test-data/sample.c'                               => 2,
      'src/parser/test_data/sample.c'                               => 2,
      'app/__tests__/helper.js'                                     => 2,
      'lib/fixtures/payload.json'                                   => 2,

      # The generic Go module cache path (pkg/mod) is deliberately NOT matched: "pkg" is a legitimate
      # source directory in most Go projects, so demoting it would hide real code. Neither is "spec",
      # which is a test directory in Ruby but a specification in plenty of other trees, nor Perl's "t".
      'src/pkg/mod/golang.org/x/y.go' => 0,
      'src/spec/parser.rb'            => 0,
      't/basic.t'                     => 0,

      # Build machinery by the names GNU Autotools and its companions give it, also inside a vendored tree
      'm4/ax_pthread.m4'                  => 2,
      'build-aux/install-sh'              => 2,
      'configure.processed'               => 2,
      'bfd/Makefile.processed.in'         => 2,
      'configure._/_15040.processed.bin'  => 2,
      'configure._/configure._.processed' => 2,
      'bfd/ax_tls.m4'                     => 2,
      'vendor/zlib/configure'             => 2,
      'po/Makefile.in.in'                 => 2,
      'tests/Makefile.in'                 => 2,
      'Makefile'                          => 0,
      'CMakeLists.txt'                    => 0,
      'meson.build'                       => 0,
      'cmake/FindFoo.cmake'               => 0,
      'setup.py'                          => 0,
      'Makefile.PL'                       => 0,
      'policy/modules/corenetwork.te.m4'  => 0,
      'src/configure.c'                   => 0,
      'build._/modules/ROOT/index.adoc'   => 0,
      'vendor/zlib/Makefile'              => 1
    );
    for my $path (sort keys %expect) {
      my $report = {
        files    => {1       => $path},
        licenses => {'Combo' => {spdx    => 'Apache-2.0 AND GPL-2.0-only'}},
        risks    => {5       => {'Combo' => {100 => [1]}}}
      };
      my $p = license_compatibility($report, $TEST_MATRIX)->{proximity}{'Apache-2.0'}{'GPL-2.0-only'};
      is $p->{tier}, $expect{$path}, "$path -> tier $expect{$path}";
    }
  };

  subtest 'Build tools ship their build files' => sub {
    my $report = {
      files    => {1       => 'm4/libtool.m4'},
      licenses => {'Combo' => {spdx    => 'Apache-2.0 AND GPL-2.0-only'}},
      risks    => {5       => {'Combo' => {100 => [1]}}}
    };
    is license_compatibility($report, $TEST_MATRIX)->{proximity}{'Apache-2.0'}{'GPL-2.0-only'}{tier}, 2, 'build file';
    $report->{ships_build_files} = 1;
    is license_compatibility($report, $TEST_MATRIX)->{proximity}{'Apache-2.0'}{'GPL-2.0-only'}{tier}, 0,
      'shipped source of a build tool';
  };
};

subtest 'incompatibility_location' => sub {
  is incompatibility_location({same_file => 1, files => ['a/b/x.c', 'a/b/x.c']}), 'same file `a/b/x.c`', 'same file';
  is incompatibility_location({files => ['a/b/x.c', 'a/b/x.c']}), 'same file `a/b/x.c`',
    'identical paths read as same file';
  is incompatibility_location({files => ['a/b/x.c', 'a/b/y.c']}), 'same directory `a/b`: `a/b/x.c`, `a/b/y.c`',
    'same directory names both files';
  is incompatibility_location({files => ['a/x.c', 'b/y.c']}), undef, 'different directories are not a location';
  is incompatibility_location({files => ['x.c',   'y.c']}),   undef, 'meeting only at the root is not a location';
  is incompatibility_location({files => []}), undef, 'no files';
};

subtest 'hard_incompatibilities' => sub {
  is_deeply hard_incompatibilities({}),                             [], 'empty';
  is_deeply hard_incompatibilities({licenses => [], matrix => {}}), [], 'nothing present';

  my $report = {licenses => {map { $_ => {spdx => $_} } qw(Apache-2.0 GPL-2.0-only GPL-3.0-only MIT)}};
  my $compat = license_compatibility($report, $TEST_MATRIX);

  # Mutual "No" only: Apache <-> GPL-2.0-only and GPL-2.0-only <-> GPL-3.0-only. MIT <- GPL is one-way,
  # so it is NOT a hard incompatibility.
  is_deeply hard_incompatibilities($compat), [['Apache-2.0', 'GPL-2.0-only'], ['GPL-2.0-only', 'GPL-3.0-only']],
    'mutual No pairs only, sorted; one-directional No excluded';
};

subtest 'ranked_incompatibilities' => sub {
  my $compat = {
    licenses => ['A', 'B', 'C', 'D'],
    matrix   => {
      'A' => {'B' => {compatibility => 'No'}},
      'B' =>
        {'A' => {compatibility => 'No'}, 'C' => {compatibility => 'No'}, 'D' => {compatibility => 'Check dependency'}},
      'C' => {'B' => {compatibility => 'No'}}
    },
    proximity => {
      'A' => {'B' => {confidence => 3, same_file => 0, lca_depth => 0, tier => 0, files => ['x.c', 'y.c']}},
      'B' => {
        'C' => {confidence => 2, same_file => 1, lca_depth => 2, tier => 0, files => ['s/m.c',      's/m.c']},
        'D' => {confidence => 1, same_file => 0, lca_depth => 4, tier => 2, files => ['t/deep/a.c', 't/deep/b.c']}
      }
    }
  };

  subtest 'Confidence leads, then proximity' => sub {
    my $ranked = ranked_incompatibilities($compat);
    is scalar @$ranked, 3, 'one row per flagged pair (A-B, B-C mutual; B-D one-way check)';

    # A-B is a real-match co-location (confidence 3), so it leads despite being root-only; B-C is a folded
    # same-file (2); B-D is an unresolved guess (1). Confidence dominates proximity.
    is_deeply [map {"$_->{a}-$_->{b}"} @$ranked], ['A-B', 'B-C', 'B-D'],
      'real match first even at the root, fold next, unresolved last';

    is_deeply $ranked->[0],
      {
      a             => 'A',
      b             => 'B',
      mutual        => 1,
      no_colocation => 0,
      confidence    => 3,
      same_file     => 0,
      lca_depth     => 0,
      tier          => 0,
      files         => ['x.c', 'y.c']
      },
      'row carries the pair, severity and proximity annotations';
    is $ranked->[2]{mutual}, 0, 'B-D is one-directional (Check dependency), not mutual';
    is $ranked->[2]{tier},   2, 'B-D evidence is a test tree';
  };

  is_deeply ranked_incompatibilities({}), [], 'no compatibility data';
};

subtest 'peripheral_scope' => sub {
  is_deeply peripheral_scope(['a/vendor/x/LICENSE', 'a/node_modules/y/LICENSE']), ['vendored'],
    'every file in a vendored tree';
  is_deeply peripheral_scope(['a/testdata/x/LICENSE']),      ['test'],                  'Go fixture data';
  is_deeply peripheral_scope(['a/doc/x', 'a/tests/y']),      ['documentation', 'test'], 'more than one kind, sorted';
  is_deeply peripheral_scope(['vendor.obscpio._/pkg/x.go']), ['vendored'],              'an OBS-packed vendored tree';
  is_deeply peripheral_scope(['a/vendor/foo/test/x.c']),     ['test'], 'a dependency test reads as a test';
  is_deeply peripheral_scope(['a/licenses/GPL-2.0', 'a/LICENSES/MIT']), ['license catalog'],
    'a license text collection';
  is_deeply peripheral_scope(['fw-1/WHENCE.processed', 'debian/copyright']), ['license catalog'], 'license indexes';

  # One file in shipped code is enough to say nothing: the marker exists to let a reader skip a license,
  # so it must never appear while any of its matches could be the package's own code.
  is peripheral_scope(['a/vendor/x/LICENSE', 'a/src/main.c']), undef, 'a single core file withholds it';
  is peripheral_scope(['src/main.c']),                         undef, 'plain shipped code';
  is peripheral_scope([]),                                     undef, 'no files at all is not vacuously peripheral';
  is_deeply peripheral_scope(['m4/ax_pthread.m4',     'configure._/_1.processed.bin']), ['build'], 'build files';
  is_deeply peripheral_scope(['build-aux/install-sh', 'doc/x']), ['build', 'documentation'],       'build and docs';
  is peripheral_scope(['m4/ax_pthread.m4', 'configure'], 0), undef, 'not for a package that ships build files';
};

subtest 'peripheral_scope_label' => sub {
  is peripheral_scope_label(['a/LICENSES/LicenseRef-Qt-Commercial.txt']), 'license catalog files', 'one kind';
  is peripheral_scope_label(['a/doc/x', 'a/tests/y']), 'documentation and test files', 'two kinds';
  is peripheral_scope_label(['a/doc/x', 'a/tests/y', 'a/vendor/z']), 'documentation, test and vendored files',
    'three kinds';
  is peripheral_scope_label(['a/vendor/x', 'src/main.c']), undef, 'nothing to say while shipped code is involved';
  is peripheral_scope_label(['aclocal.m4', 'Makefile.processed.in']), 'build files', 'build files';
  is peripheral_scope_label(['aclocal.m4'], 0), undef, 'nothing to say for a build tool';
};

subtest 'license_terms_kind' => sub {
  is license_terms_kind('fw/LICENSES/LICENSE.dell'),         undef,             'vendor terms in LICENSES ship';
  is license_terms_kind('kde/LICENSES/LicenseRef-Qt.txt'),   undef,             'custom terms in LICENSES ship';
  is license_terms_kind('linux/LICENSES/preferred/GPL-2.0'), 'license catalog', 'SPDX-named catalog text';
  is license_terms_kind('linux/LICENSES/GPL-2.0'),           'license catalog', 'not license-named';
  is license_terms_kind('vendor/x/LICENSES/LICENSE.foo'),    'vendored',        'vendored terms stay vendored';
  is license_terms_kind('docs/licenses/LICENSE.bar'),        'documentation',   'docs stay docs';
  is license_terms_kind('src/main.c'),                       undef,             'plain source';
  is license_terms_kind('build-aux/COPYING'),                'build',           'terms of the build helpers';
  is license_terms_kind('build-aux/COPYING', 0), undef,             'unless the package ships its build files';
  is license_terms_kind('debian/copyright'),     'license catalog', 'Debian copyright';
  is license_terms_kind('tools/debian/copyright.template'), 'license catalog', 'Debian copyright template';
  is license_terms_kind('fw-1/WHENCE'),                     'license catalog', 'linux-firmware WHENCE';
  is license_terms_kind('fw-1/vendor/x/WHENCE.processed'),  'license catalog', 'processed, and wins over vendored';
  is license_terms_kind('COPYRIGHT'),                       undef,             'a package COPYRIGHT file';
  is license_terms_kind('src/whence.c'),                    undef,             'source named after it';
  is license_terms_kind('fw-1/WHENCEFORTH'),                undef,             'nor a longer name';
  is license_terms_kind('zsh-1/Functions/whence'),          undef,             'nor a lowercase one';
  is license_terms_kind('NOTICE'),                          'attribution',     'a NOTICE';
  is license_terms_kind('ecs-init/THIRD_PARTY.md'),         'attribution',     'a THIRD_PARTY listing';
  is license_terms_kind('licenses/NOTICE'),                 'attribution',     'also beside license texts';
  is license_terms_kind('vendor/x/NOTICE.txt.processed'),   'vendored',        'part of a vendored dependency';
  is license_terms_kind('docs/NOTICE'),                     'documentation',   'docs stay docs';
  is license_terms_kind('tests/fixtures/NOTICE'),           'test',            'test data stays test data';
  is license_terms_kind('src/notice.c'),                    undef,             'source named after it';
  ok is_attribution_filename('vendor/x/THIRD-PARTY-LICENSES.txt'), 'attribution by name';
  ok !is_attribution_filename('LICENSE'),                          'a license is no attribution';
  is_deeply peripheral_scope(['NOTICE']), ['attribution'], 'peripheral like a catalog';
};

subtest 'unexplained_line_numbers' => sub {
  is_deeply unexplained_line_numbers([[2, 2]], ['a', 'b', '', 'c']), [1, 4], 'uncovered non-blank lines';
  is unexplained_lines([[2, 2]], ['a', 'b', '', 'c']), 2, 'counted the same way';
};

subtest 'license_document_candidates' => sub {
  my $report = sub {
    my %files;
    my $id = 1;
    $files{$id++} = $_ for @_;
    return {files => \%files};
  };

  subtest 'Picks the package license files and nothing else' => sub {
    my $found = license_document_candidates(
      $report->('LICENSE', 'src/engine.c', 'COPYING.LESSER', 'legal/NOTICE', 'README.md'));
    is_deeply [map { $_->{path} } @{$found->{documents}}], ['COPYING.LESSER', 'LICENSE', 'legal/NOTICE'],
      'shallowest first, then alphabetical';
    is_deeply [map { $_->{kind} } @{$found->{documents}}], ['license', 'license', 'attribution'],
      'an attribution is named as one';
    is $found->{dropped}, 0, 'nothing dropped';
  };

  subtest 'Vendored trees and license-list reference data are left out' => sub {
    my $found = license_document_candidates(
      $report->('LICENSE', 'node_modules/foo/LICENSE', 'vendor/bar/COPYING', 'licenses/OGDL-Taiwan-1.0'));
    is_deeply [map { $_->{path} } @{$found->{documents}}], ['LICENSE'], 'only the package own license file survives';
  };

  subtest 'A LICENSES directory counts when it holds license-named terms' => sub {
    my $found = license_document_candidates(
      $report->(
        'fw/LICENSES/LICENSE.dell',             'fw/LICENSES/LICENCE.HP',
        'linux/LICENSES/preferred/GPL-2.0',     'linux/LICENSES/LICENSE.oddity',
        'cockpit/LICENSES/GPL-3.0.txt',         'vendor/x/LICENSES/LICENSE.foo',
        'docs/licenses/LICENSE.bar',            'kde/LICENSES/LicenseRef-Qt-Commercial.txt',
        'vendor/x/LICENSES/LicenseRef-Foo.txt', 'agent/THIRD_PARTY_LICENSES/golang.org/x/net/LICENSE'
      )
    );
    is_deeply [map { $_->{path} } @{$found->{documents}}],
      [
      'fw/LICENSES/LICENCE.HP',                    'fw/LICENSES/LICENSE.dell',
      'kde/LICENSES/LicenseRef-Qt-Commercial.txt', 'linux/LICENSES/LICENSE.oddity'
      ],
      'vendor terms are kept, SPDX-named catalog texts and peripheral trees are not';
  };

  subtest 'Debian copyright catalogs are not the package terms' => sub {
    my $found = license_document_candidates(
      $report->('LICENSE', 'debian/copyright', 'tools/debian/copyright.template', 'COPYRIGHT'));
    is_deeply [map { $_->{path} } @{$found->{documents}}], ['COPYRIGHT', 'LICENSE'], 'only real terms remain';
  };

  # The peripheral classifier is shared with the incompatibility proximity ranking, where docs are
  # correctly uninteresting. It costs a license file that a project chose to keep under doc/, which is
  # the deliberate trade for having one classifier rather than two that can disagree.
  subtest 'Documentation directories are peripheral' => sub {
    my $found = license_document_candidates($report->('LICENSE', 'doc/legal/COPYRIGHT', 'docs/LICENSE'));
    is_deeply [map { $_->{path} } @{$found->{documents}}], ['LICENSE'], 'doc and docs are excluded with the rest';
  };

  subtest 'A big aggregation reports what it left out' => sub {
    my $found = license_document_candidates($report->(map {"d$_/LICENSE"} 1 .. 30), 25);
    is scalar @{$found->{documents}}, 25, 'capped';
    is $found->{dropped},             5,  'and says how many were not listed';
  };
};

subtest 'unexplained_lines' => sub {
  my $lines = ['SPDX-License-Identifier: MIT', '', 'No evil.', 'No commercial use.', '   '];

  is unexplained_lines([[1, 1]], $lines), 2, 'blank and whitespace-only lines never count';
  is unexplained_lines([[1, 4]], $lines), 0, 'a match covering the text explains all of it';
  is unexplained_lines([],       $lines), 3, 'nothing matched, every line of text is unexplained';
  is unexplained_lines(undef,    $lines), 3, 'no spans at all behaves the same';
  is unexplained_lines([[1, 1]], []),     0, 'an empty file has nothing to explain';

  is unexplained_lines([[1, 3], [2, 4]],  $lines), 0, 'overlapping matches do not double count';
  is unexplained_lines([[0, 1], [4, 99]], $lines), 1, 'spans reaching outside the file are clamped';
};

subtest 'license_obligation_ids' => sub {
  is_deeply license_obligation_ids('Apache-2.0'), ['Apache-2.0'], 'plain identifier';
  is_deeply license_obligation_ids('MIT OR BSD-3-Clause'), ['MIT', 'BSD-3-Clause'],
    'expression decomposes to constituents in order';
  is_deeply license_obligation_ids('Apache-2.0 AND Apache-2.0'), ['Apache-2.0'], 'de-duplicated';

  # Exceptions are NOT stripped for obligations (unlike the compatibility matrix): the base license is
  # kept so its obligations are shown, and the exception is flagged separately in the UI.
  is_deeply license_obligation_ids('GPL-2.0-or-later WITH Classpath-exception-2.0'), ['GPL-2.0-or-later'],
    'WITH exception keeps the base license (GPL + Classpath)';
  is_deeply license_obligation_ids('Apache-2.0 WITH LLVM-exception'), ['Apache-2.0'],
    'WITH exception keeps the base license (Apache + LLVM)';

  is_deeply license_obligation_ids('LicenseRef-not-in-osadl'), [], 'unknown identifiers dropped';
  is_deeply license_obligation_ids(undef),                     [], 'undef is safe';
};

subtest 'license_obligations' => sub {
  my $obl = license_obligations('MIT OR BSD-3-Clause');
  is scalar(@$obl),      2,              'one entry per constituent';
  is $obl->[0]{license}, 'MIT',          'first entry is MIT';
  is $obl->[1]{license}, 'BSD-3-Clause', 'second entry is BSD-3-Clause';
  ok exists $obl->[0]{use_cases}, 'entry carries the verbatim use-case tree';

  my $apache = license_obligations('Apache-2.0');
  is scalar(@$apache),           1,     'single identifier -> single entry';
  is $apache->[0]{patent_hints}, 'Yes', 'Apache-2.0 patent hints carried verbatim';

  is_deeply license_obligations('LicenseRef-not-in-osadl'), [], 'no data -> empty (panel omitted)';
};

subtest 'license_classification' => sub {
  my $apache = license_classification('Apache-2.0');
  is scalar(@$apache),           1,            'single identifier -> single entry';
  is $apache->[0]{license},      'Apache-2.0', 'entry names the identifier';
  is $apache->[0]{patent_hints}, 'Yes',        'OSADL classification carried verbatim';
  ok exists $apache->[0]{use_cases}, 'OSADL checklist carried (panel says "Obligations")';
  ok $apache->[0]{osi},              'SPDX OSI flag folded in';
  ok $apache->[0]{fsf},              'SPDX FSF flag folded in';

  # SPDX covers many more licenses than OSADL publishes checklists for. Those still get an entry - the
  # flags are all there is to show, and the panel labels itself "Details" rather than "Obligations".
  my $cc = license_classification('CC-BY-4.0');
  is scalar(@$cc), 1, 'SPDX-only identifier still yields an entry';
  ok !$cc->[0]{osi},              'CC-BY-4.0 is not OSI approved';
  ok $cc->[0]{fsf},               'CC-BY-4.0 is FSF libre';
  ok !exists $cc->[0]{use_cases}, 'no OSADL checklist for it';

  # The FSF has not ruled on most licenses, and an absent ruling must stay absent rather than being
  # flattened into "not free" - the UI omits the row entirely when the key is missing.
  my $mpl = license_classification('MPL-1.0');
  ok $mpl->[0]{osi},         'MPL-1.0 is OSI approved';
  ok !exists $mpl->[0]{fsf}, 'no FSF ruling -> no fsf key (never rendered as a third state)';

  my $expr = license_classification('MIT OR BSD-3-Clause');
  is scalar(@$expr), 2, 'one entry per constituent';
  is_deeply [map { $_->{license} } @$expr], ['MIT', 'BSD-3-Clause'], 'in expression order';
  is scalar(@{license_classification('MIT AND MIT')}), 1, 'de-duplicated';

  # Same identifier extraction as obligations: exceptions are kept, so the base license is classified.
  my $with = license_classification('GPL-2.0-or-later WITH Classpath-exception-2.0');
  is_deeply [map { $_->{license} } @$with], ['GPL-2.0-or-later'], 'WITH exception keeps the base license';

  is_deeply license_classification('LicenseRef-unknown-to-everyone'), [], 'no source knows it -> empty (panel omitted)';
  is_deeply license_classification(undef),                            [], 'undef is safe';
};

subtest 'minimal_snippet' => sub {
  subtest 'Minimal snippets' => sub {
    is_deeply minimal_snippet({text => 'foo'}), {'text' => 'foo', start_line => 1}, 'minimal snippet';
    is_deeply minimal_snippet({text => "foo\nbar\nbaz\n", sline => 23}),
      {'text' => "foo\nbar\nbaz\n", start_line => 23}, 'minimal snippet';
    is_deeply minimal_snippet({text => "foo\nbar\nbaz\n", keywords => {}}),
      {'text' => "foo\nbar\nbaz\n", start_line => 1}, 'minimal snippet';
    is_deeply minimal_snippet({text => "foo\nbar\nbaz\n", keywords => {}, matches => {}}),
      {'text' => "foo\nbar\nbaz\n", start_line => 1}, 'minimal snippet';
    is_deeply minimal_snippet({text => "foo\nbar\nbaz\n", keywords => {1 => 1}, matches => {}}),
      {'text' => "foo\nbar\nbaz\n", start_line => 1}, 'minimal snippet';
    is_deeply minimal_snippet({text => "foo", keywords => {0 => 1}, matches => {}}),
      {'text' => 'foo', start_line => 1}, 'minimal snippet';
    is_deeply minimal_snippet({text => "foo", keywords => {0 => 1}, matches => {0 => 1}}),
      {'text' => 'foo', start_line => 1}, 'minimal snippet';
  };

  subtest 'Overlapping license at beginning' => sub {
    is_deeply minimal_snippet({text => "foo\nbar\nbaz\n", keywords => {1 => 24}, matches => {0 => 23}}),
      {'text' => "bar\nbaz\n", start_line => 2}, 'minimal snippet';

    my $snippet = {
      "keywords" => {"30" => 22897},
      "matches"  => {
        "0"  => 28495,
        "1"  => 28495,
        "10" => 28495,
        "11" => 28495,
        "12" => 28495,
        "13" => 28495,
        "14" => 28495,
        "15" => 28495,
        "16" => 28495,
        "17" => 28495,
        "18" => 28495,
        "19" => 28495,
        "2"  => 28495,
        "20" => 28495,
        "21" => 28495,
        "22" => 28495,
        "23" => 28495,
        "3"  => 28495,
        "4"  => 28495,
        "5"  => 28495,
        "6"  => 28495,
        "7"  => 28495,
        "8"  => 28495,
        "9"  => 28495
      },
      "package" => {
        "filename" => "rustc-1.88.0-src/vendor/encoding_rs-0.8.35/src/lib.processed.rs",
        "id"       => 467294,
        "name"     => "rust-1.88"
      },
      "sline" => 16,
      "text"  => "// Redistribution and use in source and binary forms, with or without\n// modification,"
        . " are permitted provided that the following conditions are met:\n//\n// 1. Redistributions"
        . " of source code must retain the above copyright notice, this\n//    list of conditions and"
        . " the following disclaimer.\n//\n// 2. Redistributions in binary form must reproduce the"
        . " above copyright notice,\n//    this list of conditions and the following disclaimer in the"
        . " documentation\n//    and/or other materials provided with the distribution.\n//\n// 3."
        . " Neither the name of the copyright holder nor the names of its\n//    contributors may be"
        . " used to endorse or promote products derived from\n//    this software without specific prior"
        . " written permission.\n//\n// THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND"
        . " CONTRIBUTORS \"AS IS\"\n// AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED"
        . " TO, THE\n// IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE"
        . " ARE\n// DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT HOLDER OR CONTRIBUTORS BE LIABLE\n//"
        . "FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL\n// DAMAGES"
        . " (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR\n// SERVICES; LOSS OF"
        . " USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER\n// CAUSED AND ON ANY THEORY OF"
        . " LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY,\n// OR TORT (INCLUDING NEGLIGENCE OR"
        . " OTHERWISE) ARISING IN ANY WAY OUT OF THE USE\n// OF THIS SOFTWARE, EVEN IF ADVISED OF THE"
        . " POSSIBILITY OF SUCH DAMAGE.\n\n#![cfg_attr(\n    feature = \"cargo-clippy\",\n    "
        . "allow(doc_markdown, inline_always, new_ret_no_self)\n)]\n\n//! encoding_rs is a Gecko-oriented"
        . " Free Software / Open Source implementation\n//! of the"
        . " [Encoding Standard](https://encoding.spec.whatwg.org/) in Rust.\n"
    };
    my $expected_text
      = "\n#![cfg_attr(\n    feature = \"cargo-clippy\",\n    allow(doc_markdown, inline_always, "
      . "new_ret_no_self)\n)]\n\n//! encoding_rs is a Gecko-oriented Free Software / Open Source"
      . " implementation\n//! of the [Encoding Standard](https://encoding.spec.whatwg.org/) in Rust.\n";
    is_deeply minimal_snippet($snippet), {text => $expected_text, start_line => 40},
      'overlapping license at beginning removed';
  };

  subtest 'Multiple overlapping licenses at beginning' => sub {
    my $snippet = {
      text     => "one\ntwo\nthree\nfour\nfive\nsix\nseven\n",
      keywords => {5 => 24},
      matches  => {0 => 23, 2 => 27, 3 => 34}
    };
    is minimal_snippet($snippet)->{text}, "five\nsix\nseven\n", 'minimal snippet';
  };

  subtest 'Overlapping license at end' => sub {
    is minimal_snippet({text => "foo\nbar\nbaz\n", keywords => {1 => 24}, matches => {2 => 23}})->{text}, "foo\nbar",
      'minimal snippet';
  };

  subtest 'Multiple overlapping licenses at end' => sub {
    my $snippet
      = {text => "one\ntwo\nthree\nfour\nfive\nsix\nseven\n", keywords => {2 => 24}, matches => {6 => 23, 4 => 27}};
    is minimal_snippet($snippet)->{text}, "one\ntwo\nthree\nfour", 'minimal snippet';
  };
};

subtest 'smart_edit_snippet' => sub {
  subtest 'No keywords is a no-op' => sub {
    is_deeply smart_edit_snippet({text => "foo\nbar\nbaz\n", sline => 5}),
      {text => "foo\nbar\nbaz\n", start_line => 5, changed => 0}, 'no keywords, no change';
    is_deeply smart_edit_snippet({text => "foo\nbar\nbaz\n", sline => 5, keywords => {}, matches => {}}),
      {text => "foo\nbar\nbaz\n", start_line => 5, changed => 0}, 'empty keywords, no change';
  };

  subtest 'Keywords in the middle, both sides trimmed' => sub {
    my $snippet = {
      text =>
        "line one\nline two\nline three\nKEYWORD HERE\nafter one\nafter two\nafter three\nafter four\nafter five\nafter six\nafter seven\n",
      keywords => {3 => 42},
      sline    => 1
    };
    my $result = smart_edit_snippet($snippet);
    is $result->{text}, "one\nline two\nline three\nKEYWORD HERE\nafter one\nafter two\nafter",
      'trimmed to keyword core with PAD_WORDS padding';
    is $result->{start_line}, 1, 'start line unchanged (still on line 1)';
    is $result->{changed},    1, 'snippet was trimmed';
  };

  subtest 'Padding shorter than PAD_WORDS keeps everything' => sub {
    my $snippet = {text => "ab cd\nKEYWORD\nef gh\n", keywords => {1 => 1}, sline => 1};
    is_deeply smart_edit_snippet($snippet), {text => "ab cd\nKEYWORD\nef gh\n", start_line => 1, changed => 0},
      'short padding kept as-is';
  };

  subtest 'Keyword at the start: only trailing side trimmed' => sub {
    my $snippet = {text => "KEYWORD\none\ntwo three four five six\n", keywords => {0 => 1}, sline => 7};
    my $result  = smart_edit_snippet($snippet);
    is $result->{text},       "KEYWORD\none\ntwo three four five", 'tail trimmed to 5 tokens';
    is $result->{start_line}, 7,                                   'start line preserved';
    is $result->{changed},    1,                                   'snippet was trimmed';
  };

  subtest 'Keyword at the end: only leading side trimmed' => sub {
    my $snippet = {text => "ab cd ef gh ij kl\nmn\nKEYWORD\n", keywords => {2 => 1}, sline => 1};
    my $result  = smart_edit_snippet($snippet);
    is $result->{text},       "ef gh ij kl\nmn\nKEYWORD\n", 'leading trimmed to 5 tokens';
    is $result->{start_line}, 1,                            'start line still 1 (trimmed within first line)';
    is $result->{changed},    1,                            'snippet was trimmed';
  };

  subtest 'Dropping entire leading lines bumps start_line' => sub {
    my $snippet = {
      text     => "alpha\nbeta\ngamma\ndelta\nepsilon\nzeta eta theta iota kappa\nKEYWORD\nlambda mu nu xi omicron\n",
      keywords => {6 => 1},
      sline    => 1
    };
    my $result = smart_edit_snippet($snippet);
    is $result->{text}, "zeta eta theta iota kappa\nKEYWORD\nlambda mu nu xi omicron\n", 'leading whole lines dropped';
    is $result->{start_line}, 6, 'start line bumped by 5 dropped lines';
    is $result->{changed},    1, 'snippet was trimmed';
  };

  subtest 'Delegates overlapping license boundary trim to minimal_snippet' => sub {
    my $snippet = {
      text     => "MATCH ONE\nMATCH TWO\nKEYWORD\ntrail one two three four five six seven\n",
      keywords => {2 => 24},
      matches  => {0 => 23, 1 => 23},
      sline    => 10
    };
    my $result = smart_edit_snippet($snippet);
    is $result->{text}, "KEYWORD\ntrail one two three four",
      'minimal_snippet strips leading match lines, then trailing pad trimmed';
    is $result->{start_line}, 12, 'start line follows minimal_snippet offset';
    is $result->{changed},    1,  'snippet was trimmed';
  };

  subtest 'Collapses copyright lines to $SKIP10' => sub {
    my @cases = (
      ['Copyright (c) 2018 Foo Bar',                               'Copyright (c) $SKIP10'],
      ['Copyright (C) 2024 SUSE LLC',                              'Copyright (C) $SKIP10'],
      ['Copyright © 2019 John Doe',                                'Copyright © $SKIP10'],
      ['Copyright 2016, 2018-2019 Joe Anybody',                    'Copyright $SKIP10'],
      ['Copyright (c) 2003-2018 Foo',                              'Copyright (c) $SKIP10'],
      ['Copyright (c) 2003, 2005, 2018 Foo',                       'Copyright (c) $SKIP10'],
      ['Copyright (c) 2018 Jane Doe <jane@example.org>',           'Copyright (c) $SKIP10'],
      ['Copyright (c) Alice, some rights reserved',                'Copyright (c) $SKIP10'],
      ['Copyright 2018-present Foo Project',                       'Copyright $SKIP10'],
      ['(c) 2018 Foo',                                             '(c) $SKIP10'],
      ['(C) Copyright 2018 Foo',                                   '(C) Copyright $SKIP10'],
      ['© 2019 Example Corporation <https://corp.example.com>',    '© $SKIP10'],
      ['SPDX-FileCopyrightText: 2019 Jane Doe <jane@example.com>', 'SPDX-FileCopyrightText: $SKIP10'],
      ['SPDX-FileCopyrightText: Contributors to Example Project',  'SPDX-FileCopyrightText: $SKIP10'],
      ['SPDX-SnippetCopyrightText: (C) Example Cooperative',       'SPDX-SnippetCopyrightText: $SKIP10'],
    );
    for my $case (@cases) {
      my ($input, $expected) = @$case;
      my $snippet = {text => $input, keywords => {0 => 1}, sline => 1};
      is smart_edit_snippet($snippet)->{text}, $expected, "collapsed: $input";
    }
  };

  subtest 'Preserves comment-marker prefixes on copyright lines' => sub {
    my @cases = (
      ['# Copyright (C) 2024 SUSE LLC', '# Copyright (C) $SKIP10'],
      ['// Copyright (c) 2018 Foo',     '// Copyright (c) $SKIP10'],
      [' * Copyright (c) 2018 Foo',     ' * Copyright (c) $SKIP10'],
      ['## Copyright 2018 Foo',         '## Copyright $SKIP10'],
      ['; Copyright (c) 2018 Foo',      '; Copyright (c) $SKIP10'],
    );
    for my $case (@cases) {
      my ($input, $expected) = @$case;
      my $snippet = {text => $input, keywords => {0 => 1}, sline => 1};
      is smart_edit_snippet($snippet)->{text}, $expected, "preserved prefix on: $input";
    }
  };

  subtest 'Does not collapse non-copyright text' => sub {
    my @cases = (
      'Copyright',                              # bare anchor with nothing after
      'The Copyright Office should be sent',    # anchor not at line start
      'Licensed under the Apache License',      # no copyright anchor at all
      'see Copyright notice above',             # anchor mid-sentence
    );
    for my $line (@cases) {
      my $snippet = {text => $line, keywords => {0 => 1}, sline => 1};
      is smart_edit_snippet($snippet)->{text}, $line, "not collapsed: $line";
    }
  };

  subtest 'Collapses each line of a multi-line copyright stack independently' => sub {
    my $snippet = {
      text     => "Copyright (c) 2018 Foo\nCopyright (c) 2019 Bar\nCopyright (c) 2020 Baz <baz\@x>\n",
      keywords => {0 => 1, 1 => 1, 2 => 1},
      sline    => 1
    };
    is smart_edit_snippet($snippet)->{text}, "Copyright (c) \$SKIP10\nCopyright (c) \$SKIP10\nCopyright (c) \$SKIP10\n",
      'each line collapsed, line count preserved';
  };

  subtest 'Mixed copyright and non-copyright lines' => sub {
    my $snippet = {
      text     => "Copyright (c) 2018 Foo\nLicensed under MIT\nSee Copyright notice\n",
      keywords => {1 => 1},
      sline    => 1
    };
    is smart_edit_snippet($snippet)->{text}, "Copyright (c) \$SKIP10\nLicensed under MIT\nSee Copyright notice\n",
      'only the copyright line is collapsed';
  };

  subtest 'Collapse applies even when nothing else is trimmed' => sub {
    my $snippet = {text => "Copyright (c) 2018 Foo\n", keywords => {0 => 1}, sline => 1};
    my $result  = smart_edit_snippet($snippet);
    is $result->{text},    "Copyright (c) \$SKIP10\n", 'short text still gets copyright collapsed';
    is $result->{changed}, 1,                          'reported as changed';
  };

  subtest 'No-op when text has no copyright lines and no trimming applies' => sub {
    my $snippet = {text => "ab cd\nKEYWORD\nef gh\n", keywords => {1 => 1}, sline => 1};
    my $result  = smart_edit_snippet($snippet);
    is $result->{text},    "ab cd\nKEYWORD\nef gh\n", 'unchanged';
    is $result->{changed}, 0,                         'no change reported';
  };

  subtest 'Combines trimming with copyright collapse' => sub {
    my $snippet = {
      text     => "noise one two three four five\nCopyright (c) 2018 Foo Bar\nKEYWORD\ntrail one two three four five\n",
      keywords => {2 => 1},
      sline    => 1
    };
    my $result = smart_edit_snippet($snippet);
    is $result->{text}, "Copyright (c) \$SKIP10\nKEYWORD\ntrail one two three four",
      'trimmed leading noise and collapsed copyright';
    is $result->{changed}, 1, 'reported as changed';
  };
};

subtest 'spdx_edit_snippet' => sub {
  subtest 'extract_spdx_identifiers finds known identifiers in text order' => sub {
    is_deeply extract_spdx_identifiers('SPDX-License-Identifier: MIT'), ['MIT'],               'simple SPDX line';
    is_deeply extract_spdx_identifiers('first Apache-2.0, then MIT'),   ['Apache-2.0', 'MIT'], 'multiple identifiers';
    is_deeply extract_spdx_identifiers('/* (GPL-2.0-or-later) */'),     ['GPL-2.0-or-later'],  'punctuation boundary';
    is_deeply extract_spdx_identifiers('license=mit;'),                 ['MIT'], 'canonicalizes identifier casing';
  };

  subtest 'extract_spdx_identifiers ignores identifier substrings' => sub {
    is_deeply extract_spdx_identifiers('Mitch'), [], 'MIT is not matched inside Mitch';
    is_deeply extract_spdx_identifiers('XMIT'),  [], 'MIT is not matched with a leading identifier character';
    is_deeply extract_spdx_identifiers('MITch'), [], 'MIT is not matched with a trailing identifier character';
    is_deeply extract_spdx_identifiers('Apache-2.0-only'), [], 'Apache-2.0 is not matched inside a longer SPDX token';
  };

  subtest 'replaces snippet with first SPDX identifier' => sub {
    my $result = spdx_edit_snippet({text => "Copyright\nLicensed under Apache-2.0 or MIT\n", sline => 42});
    is_deeply $result, {text => 'SPDX-License-Identifier: Apache-2.0', start_line => 42, changed => 1},
      'first text-order identifier used';
  };

  subtest 'leaves identifier empty when none is found' => sub {
    my $result = spdx_edit_snippet({text => 'Copyright Mitch', sline => 7});
    is_deeply $result, {text => 'SPDX-License-Identifier: ', start_line => 7, changed => 1}, 'empty identifier tail';
  };

  subtest 'reports unchanged for an exact SPDX replacement' => sub {
    my $result = spdx_edit_snippet({text => 'SPDX-License-Identifier: MIT', sline => 3});
    is_deeply $result, {text => 'SPDX-License-Identifier: MIT', start_line => 3, changed => 0}, 'unchanged';
  };
};

subtest 'report_checksum' => sub {
  subtest 'Specfile license' => sub {
    is report_checksum({}, {}), '1709a28fde41022c01762131a1711875', 'empty report';
    is report_checksum({declarations => [{license => 'MIT'}]}, {}), '2d5198bd51f0617d05bf585eb3dc4758',
      'declared license only';
    is report_checksum({declarations => [{license => 'GPL-2.0+'}]}, {}), '10371a26faed4e5fe9bac58c3b7b2c25',
      'canonicalize license';
    is report_checksum({declarations => [{license => 'GPL-2.0-or-later'}]}, {}), '10371a26faed4e5fe9bac58c3b7b2c25',
      'already caninicallized license';
  };

  subtest 'Dig licenses' => sub {
    is report_checksum({declarations => [{license => 'MIT'}]}, {licenses => {'Apache-2.0' => {risk => 2}}}),
      'e91c43850ffd197cee057b93e1f00e0a', 'declared and dig licenses';
    is report_checksum({declarations => [{license => 'MIT'}]},
      {licenses => {'Apache-2.0' => {risk => 2}, 'Foo' => {risk => 0}}}),
      'e91c43850ffd197cee057b93e1f00e0a', 'ignore risk 0 licenses';
    is report_checksum({declarations => [{license => 'MIT'}]},
      {licenses => {'Apache-2.0' => {risk => 2}, 'BSD-3-Clause' => {risk => 1}}}),
      '9c6028aac6ea076c135afa22bb1af168', 'two dig licenses';
  };

  subtest 'Flags' => sub {
    is report_checksum({declarations => [{license => 'MIT'}]},
      {licenses => {'Apache-2.0' => {risk => 2, flags => ['patent']}}}),
      '44145ca2199684606c72e444d16c10b5', 'one license flag';
    is report_checksum({declarations => [{license => 'MIT'}]},
      {licenses => {'Apache-2.0' => {risk => 2, flags => ['patent', 'trademark']}}}),
      '4bbcf593950c619f3beb693643925559', 'two license flags';
  };

  subtest 'Snippets' => sub {
    is report_checksum(
      {declarations => [{license => 'MIT'}]},
      {
        licenses        => {'Apache-2.0' => {risk => 2}, 'BSD-3-Clause' => {risk => 1}},
        missed_snippets => {2            => [[10, 20, 4, '6d5198bd51f0617d05bf585rb3dc475f']]}
      }
      ),
      'e53a9998d69ce6a27f198c415abaf363', 'one snippet present';
    is report_checksum(
      {declarations => [{license => 'MIT'}]},
      {
        licenses        => {'Apache-2.0' => {risk => 2}, 'BSD-3-Clause' => {risk => 1}},
        missed_snippets => {
          2 => [[10, 20, 4, '6d5198bd51f0617d05bf585rb3dc475f'], [30, 40, 2, '9d5198bd51f0a17d05af585rb3dc475e']],
          3 => [[10, 20, 1, '1f5198bd51fb617d05bf585rb3dc47ae']]
        }
      }
      ),
      '1715f865453e0ab679688cf0c219fbe4', 'multiple snippets present';
    is report_checksum(
      {declarations => [{license => 'MIT'}]},
      {
        licenses        => {'Apache-2.0' => {risk => 2}, 'BSD-3-Clause' => {risk => 1}},
        missed_snippets => {
          2 => [[10, 20, 4, '6d5198bd51f0617d05bf585rb3dc475f'], [30, 40, 2, '9d5198bd51f0a17d05af585rb3dc475e']],
          3 => [[10, 20, 1, '1f5198bd51fb617d05bf585rb3dc47ae'], [30, 40, 4, '6d5198bd51f0617d05bf585rb3dc475f']]
        }
      }
      ),
      '1715f865453e0ab679688cf0c219fbe4', 'duplicate snippet hashes deduped';
  };

  subtest 'License compatibility does not affect the checksum' => sub {
    my $licenses
      = {'Apache-2.0' => {risk => 2, spdx => 'Apache-2.0'}, 'GPL-2.0-only' => {risk => 1, spdx => 'GPL-2.0-only'}};

    # The compatibility matrix is informational and derived from the (already hashed) license set, so
    # it deliberately does not change the report checksum - incompatibilities must not drive re-reviews.
    my $without = report_checksum({declarations => [{license => 'MIT'}]}, {licenses => $licenses});
    my $with    = report_checksum(
      {declarations => [{license => 'MIT'}]},
      {
        licenses              => $licenses,
        license_compatibility => {
          licenses => ['Apache-2.0', 'GPL-2.0-only'],
          matrix   => {
            'Apache-2.0'   => {'GPL-2.0-only' => {compatibility => 'No'}},
            'GPL-2.0-only' => {'Apache-2.0'   => {compatibility => 'No'}}
          }
        }
      }
    );
    is $with, $without, 'the compatibility matrix is not part of the checksum';
  };
};

subtest 'summary_delta_risk' => sub {
  my $old
    = {id => 1, declared => 'MIT', missed_snippets => {'a.c' => ['h1']}, licenses => {'MIT' => 2, 'SSPL-1.0' => 6}};
  my $new = sub { return {%$old, id => 2, @_} };

  is summary_delta_risk($old, $new->()), 0, 'no changes';
  is summary_delta_risk($old, $new->(licenses => {'MIT:Patent' => 2})), 0, 'new flags and removed licenses';
  is summary_delta_risk($old, $new->(licenses => {%{$old->{licenses}}, 'GPL-2.0-only' => 4, 'ISC' => 2})), 4,
    'riskiest new license';
  is summary_delta_risk($old, $new->(declared => 'Apache-2.0')), undef, 'declared license changed';
  is summary_delta_risk($old, $new->(missed_snippets => {'a.c' => ['h1'], 'b.c' => ['h2']})), undef,
    'new unresolved match';
  is summary_delta_risk($old, $new->(missed_snippets => {})), 0, 'resolved matches';
};

subtest 'summary_delta_score' => sub {
  subtest 'Specfile' => sub {
    is summary_delta_score(
      {id => 1, declared => 'MIT', missed_snippets => {}, licenses => {}},
      {id => 2, declared => 'MIT', missed_snippets => {}, licenses => {}}
      ),
      0, 'same declared license';
    is summary_delta_score(
      {id => 1, declared => 'MIT',      missed_snippets => {}, licenses => {}},
      {id => 2, declared => 'GPL-2.0+', missed_snippets => {}, licenses => {}}
      ),
      1000, 'different declared license';
  };

  subtest 'Snippets' => sub {
    subtest 'Not noteworthy' => sub {
      is summary_delta_score(
        {
          id              => 1,
          declared        => 'MIT',
          missed_snippets => {
            'Mojolicious-7.25/lib/Mojolicious.pm' => ['541e8cc6ac467ffcbb5b2c27088def98'],
            'Mojolicious-7.25/LICENSE' => ['641e8cc6ac467ffcbb5b2c27088def99', '741e8cc6ac467ffcbb5b2c27088def9a']
          },
          licenses => {}
        },
        {
          id              => 2,
          declared        => 'MIT',
          missed_snippets => {
            'Mojolicious-7.25/lib/Mojolicious.pm' => ['541e8cc6ac467ffcbb5b2c27088def98'],
            'Mojolicious-7.25/LICENSE' => ['641e8cc6ac467ffcbb5b2c27088def99', '741e8cc6ac467ffcbb5b2c27088def9a']
          },
          licenses => {}
        }
        ),
        0, 'same snippets';
      is summary_delta_score(
        {
          id              => 1,
          declared        => 'MIT',
          missed_snippets => {
            'Mojolicious-7.25/lib/Mojolicious.pm' => ['541e8cc6ac467ffcbb5b2c27088def98'],
            'Mojolicious-7.25/LICENSE' => ['641e8cc6ac467ffcbb5b2c27088def99', '741e8cc6ac467ffcbb5b2c27088def9a']
          },
          licenses => {}
        },
        {
          id              => 2,
          declared        => 'MIT',
          missed_snippets => {
            'Mojolicious-7.25/lib/Mojolicious.pm' => ['541e8cc6ac467ffcbb5b2c27088def98'],
            'Mojolicious-7.25/LICENSE'            => ['741e8cc6ac467ffcbb5b2c27088def9a']
          },
          licenses => {}
        }
        ),
        0, 'removed snippet';
      is summary_delta_score(
        {
          id              => 1,
          declared        => 'MIT',
          missed_snippets => {
            'Mojolicious-7.25/lib/Mojolicious.pm' => ['541e8cc6ac467ffcbb5b2c27088def98'],
            'Mojolicious-7.25/LICENSE'            => ['641e8cc6ac467ffcbb5b2c27088def99']
          },
          licenses => {}
        },
        {
          id              => 2,
          declared        => 'MIT',
          missed_snippets => {'Mojolicious-7.25/LICENSE' => ['641e8cc6ac467ffcbb5b2c27088def99']},
          licenses        => {}
        }
        ),
        0, 'removed file';
      is summary_delta_score(
        {
          id              => 1,
          declared        => 'MIT',
          missed_snippets => {
            'Mojolicious-7.25/lib/Mojolicious.pm' => ['541e8cc6ac467ffcbb5b2c27088def98'],
            'Mojolicious-7.25/Changes'            => ['641e8cc6ac467ffcbb5b2c27088def99']
          },
          licenses => {}
        },
        {
          id              => 2,
          declared        => 'MIT',
          missed_snippets => {
            'Mojolicious-7.25/lib/Mojolicious.pm' => ['541e8cc6ac467ffcbb5b2c27088def98'],
            'Mojolicious-7.25/LICENSE'            => ['641e8cc6ac467ffcbb5b2c27088def99']
          },
          licenses => {}
        }
        ),
        0, 'different file with same snippets';
    };

    subtest 'Noteworthy' => sub {
      is summary_delta_score(
        {
          id              => 1,
          declared        => 'MIT',
          missed_snippets => {'Mojolicious-7.25/lib/Mojolicious.pm' => ['541e8cc6ac467ffcbb5b2c27088def98']},
          licenses        => {}
        },
        {
          id              => 2,
          declared        => 'MIT',
          missed_snippets => {
            'Mojolicious-7.25/lib/Mojolicious.pm' => ['541e8cc6ac467ffcbb5b2c27088def98'],
            'Mojolicious-7.25/LICENSE'            => ['641e8cc6ac467ffcbb5b2c27088def99']
          },
          licenses => {}
        }
        ),
        10, 'new file with snippets';
      is summary_delta_score(
        {
          id              => 1,
          declared        => 'MIT',
          missed_snippets => {'Mojolicious-7.25/lib/Mojolicious.pm' => ['541e8cc6ac467ffcbb5b2c27088def98']},
          licenses        => {}
        },
        {
          id              => 2,
          declared        => 'MIT',
          missed_snippets => {
            'Mojolicious-7.25/lib/Mojolicious.pm' => ['541e8cc6ac467ffcbb5b2c27088def98'],
            'Mojolicious-7.25/LICENSE'            => ['641e8cc6ac467ffcbb5b2c27088def99'],
            'Mojolicious-7.25/README'             => ['441e8cc6ac467ffcbb5b2c27088def9a']
          },
          licenses => {}
        }
        ),
        20, 'new file with snippets';
      is summary_delta_score(
        {
          id              => 1,
          declared        => 'MIT',
          missed_snippets => {
            'Mojolicious-7.25/lib/Mojolicious.pm' => ['541e8cc6ac467ffcbb5b2c27088def98'],
            'Mojolicious-7.25/LICENSE'            => ['641e8cc6ac467ffcbb5b2c27088def99']
          },
          licenses => {}
        },
        {
          id              => 2,
          declared        => 'MIT',
          missed_snippets => {
            'Mojolicious-7.25/lib/Mojolicious.pm' => ['541e8cc6ac467ffcbb5b2c27088def98'],
            'Mojolicious-7.25/LICENSE'            => ['741e8cc6ac467ffcbb5b2c27088def9a']
          },
          licenses => {}
        }
        ),
        10, 'different snippets in same files';
      is summary_delta_score(
        {
          id              => 1,
          declared        => 'MIT',
          missed_snippets => {
            'Mojolicious-7.25/lib/Mojolicious.pm' => ['541e8cc6ac467ffcbb5b2c27088def98'],
            'Mojolicious-7.25/LICENSE'            => ['641e8cc6ac467ffcbb5b2c27088def99']
          },
          licenses => {}
        },
        {
          id              => 2,
          declared        => 'MIT',
          missed_snippets => {
            'Mojolicious-7.25/lib/Mojolicious.pm' => ['541e8cc6ac467ffcbb5b2c27088def98'],
            'Mojolicious-7.25/LICENSE'            => [
              '641e8cc6ac467ffcbb5b2c27088def99', '741e8cc6ac467ffcbb5b2c27088def9a',
              'f41e8cc6ac467ffcbb5b2c27088def9f'
            ]
          },
          licenses => {}
        }
        ),
        20, 'additional snippets in same files';
    };
  };

  subtest 'Licenses' => sub {
    subtest 'Not noteworthy' => sub {
      is summary_delta_score(
        {id => 1, declared => 'MIT', missed_snippets => {}, licenses => {'Apache-2.0' => 5}},
        {id => 2, declared => 'MIT', missed_snippets => {}, licenses => {'Apache-2.0' => 5}}
        ),
        0, 'same licenses';
      is summary_delta_score(
        {id => 1, declared => 'MIT', missed_snippets => {}, licenses => {'MIT' => 3, 'Apache-2.0' => 5}},
        {id => 2, declared => 'MIT', missed_snippets => {}, licenses => {'MIT' => 3}}
        ),
        0, 'License removed';
      is summary_delta_score(
        {id => 1, declared => 'MIT', missed_snippets => {}, licenses => {'Apache-2.0' => 5}},
        {id => 2, declared => 'MIT', missed_snippets => {}, licenses => {'Apache-2.0' => 4}}
        ),
        0, 'different risk';
    };

    subtest 'Noteworthy' => sub {
      is summary_delta_score(
        {id => 1, declared => 'MIT', missed_snippets => {}, licenses => {'Apache-2.0' => 5}},
        {id => 2, declared => 'MIT', missed_snippets => {}, licenses => {'Apache-2.0' => 5, 'MIT' => 3}}
        ),
        30, 'new license';
      is summary_delta_score(
        {id => 1, declared => 'MIT', missed_snippets => {}, licenses => {'Apache-2.0' => 5}},
        {
          id              => 2,
          declared        => 'MIT',
          missed_snippets => {},
          licenses        => {'Apache-2.0' => 5, 'MIT' => 3, 'GPL-2.0+' => 1}
        }
        ),
        40, 'new licenses';
      is summary_delta_score(
        {id => 1, declared => 'MIT', missed_snippets => {}, licenses => {}},
        {id => 2, declared => 'MIT', missed_snippets => {}, licenses => {'Apache-2.0' => 5, 'MIT' => 3}}
        ),
        80, 'more new licenses';
    };
  };
};

subtest 'summary_delta' => sub {
  subtest 'Specfile' => sub {
    is summary_delta(
      {id => 1, declared => 'MIT', missed_snippets => {}, licenses => {}},
      {id => 2, declared => 'MIT', missed_snippets => {}, licenses => {}}
      ),
      '', 'same declared license';
    is summary_delta(
      {id => 1, declared => 'MIT',      missed_snippets => {}, licenses => {}},
      {id => 2, declared => 'GPL-2.0+', missed_snippets => {}, licenses => {}}
      ),
      "Diff to closest match 1\n\n  Declared license  MIT -> GPL-2.0+\n", 'different declared license';
    is summary_delta(
      {id => 1, name => 'python314', declared => 'MIT',      missed_snippets => {}, licenses => {}},
      {id => 2, name => 'python315', declared => 'GPL-2.0+', missed_snippets => {}, licenses => {}}
      ),
      "Diff to closest match 1 in python314\n\n  Declared license  MIT -> GPL-2.0+\n",
      'names a closest match of another name';

    my $delta = sub {
      my ($old, $new) = @_;
      summary_delta(
        {id => 1, declared => $old, missed_snippets => {}, licenses => {}},
        {id => 2, declared => $new, missed_snippets => {}, licenses => {}}
      );
    };
    my $notice = sub { "Diff to closest match 1\n\n" . join("\n", '  Declared license', @_) . "\n" };
    is $delta->('Unknown', 'MIT'), "Diff to closest match 1\n\n  Declared license  Unknown -> MIT\n",
      'one-for-one swap with Unknown';
    is $delta->('MIT AND MIT', 'MIT'), "Diff to closest match 1\n\n  Declared license  MIT AND MIT -> MIT\n",
      'duplicate term dropped';
    is $delta->('BSD-3-Clause AND MIT', 'BSD-3-Clause AND ISC AND MIT AND Zlib'),
      $notice->('    added    ISC', '    added    Zlib'), 'terms added';
    is $delta->('Apache-2.0 AND CC0-1.0 AND MIT AND Zlib', 'Apache-2.0 AND MIT'),
      $notice->('    removed  CC0-1.0', '    removed  Zlib'), 'terms removed';
    is $delta->('Apache-2.0 AND CC0-1.0', 'Apache-2.0 AND GPL-3.0-only'),
      $notice->('    removed  CC0-1.0', '    added    GPL-3.0-only'), 'terms added and removed, removed first';
    is $delta->('BSD-3-Clause AND MIT', 'Apache-2.0 AND ISC'),
      $notice->('    removed  BSD-3-Clause', '    removed  MIT', '    added    Apache-2.0', '    added    ISC'),
      'nothing in common';
    is $delta->('Apache-2.0 OR MIT', 'Apache-2.0 AND MIT'),
      $notice->('    removed  (Apache-2.0 OR MIT)', '    added    Apache-2.0', '    added    MIT'), 'OR became AND';
    is $delta->('(ISC OR MIT) AND Zlib', '(Apache-2.0 OR MIT) AND Zlib'),
      $notice->('    removed  (ISC OR MIT)', '    added    (Apache-2.0 OR MIT)'), 'choice inside a group changed';
    is $delta->('Unknown', 'BSD-3-Clause AND MIT'),
      $notice->('    removed  Unknown', '    added    BSD-3-Clause', '    added    MIT'),
      'Unknown replaced by several terms';
  };

  subtest 'License incompatibilities are not part of the diff' => sub {

    # Even when a new mutually-incompatible license appears, the diff only reports the new license
    # itself - incompatibilities are informational context and never show up here.
    is summary_delta(
      {id => 1, declared => 'MIT', missed_snippets => {}, licenses => {'Apache-2.0' => 2}},
      {id => 2, declared => 'MIT', missed_snippets => {}, licenses => {'Apache-2.0' => 2, 'GPL-2.0-only' => 1}}
      ),
      "Diff to closest match 1\n\n  New licenses (by risk)\n    1  GPL-2.0-only\n",
      'new license shown, no incompatibility block';
  };

  subtest 'Snippets' => sub {
    subtest 'Not noteworthy' => sub {
      is summary_delta(
        {
          id              => 1,
          declared        => 'MIT',
          missed_snippets => {
            'Mojolicious-7.25/lib/Mojolicious.pm' => ['541e8cc6ac467ffcbb5b2c27088def98'],
            'Mojolicious-7.25/LICENSE' => ['641e8cc6ac467ffcbb5b2c27088def99', '741e8cc6ac467ffcbb5b2c27088def9a']
          },
          licenses => {}
        },
        {
          id              => 2,
          declared        => 'MIT',
          missed_snippets => {
            'Mojolicious-7.25/lib/Mojolicious.pm' => ['541e8cc6ac467ffcbb5b2c27088def98'],
            'Mojolicious-7.25/LICENSE' => ['641e8cc6ac467ffcbb5b2c27088def99', '741e8cc6ac467ffcbb5b2c27088def9a']
          },
          licenses => {}
        }
        ),
        '', 'same snippets';
      is summary_delta(
        {
          id              => 1,
          declared        => 'MIT',
          missed_snippets => {
            'Mojolicious-7.25/lib/Mojolicious.pm' => ['541e8cc6ac467ffcbb5b2c27088def98'],
            'Mojolicious-7.25/LICENSE' => ['641e8cc6ac467ffcbb5b2c27088def99', '741e8cc6ac467ffcbb5b2c27088def9a']
          },
          licenses => {}
        },
        {
          id              => 2,
          declared        => 'MIT',
          missed_snippets => {
            'Mojolicious-7.25/lib/Mojolicious.pm' => ['541e8cc6ac467ffcbb5b2c27088def98'],
            'Mojolicious-7.25/LICENSE'            => ['741e8cc6ac467ffcbb5b2c27088def9a']
          },
          licenses => {}
        }
        ),
        '', 'removed snippet';
      is summary_delta(
        {
          id              => 1,
          declared        => 'MIT',
          missed_snippets => {
            'Mojolicious-7.25/lib/Mojolicious.pm' => ['541e8cc6ac467ffcbb5b2c27088def98'],
            'Mojolicious-7.25/LICENSE'            => ['641e8cc6ac467ffcbb5b2c27088def99']
          },
          licenses => {}
        },
        {
          id              => 2,
          declared        => 'MIT',
          missed_snippets => {'Mojolicious-7.25/LICENSE' => ['641e8cc6ac467ffcbb5b2c27088def99']},
          licenses        => {}
        }
        ),
        '', 'removed file';
    };

    subtest 'Noteworthy' => sub {

      # The individual files are surfaced as structured data (new_unresolved_files)
      # and badged in the report UI, so summary_delta only reports the count.
      is summary_delta(
        {
          id              => 1,
          declared        => 'MIT',
          missed_snippets => {'Mojolicious-7.25/lib/Mojolicious.pm' => ['541e8cc6ac467ffcbb5b2c27088def98']},
          licenses        => {}
        },
        {
          id              => 2,
          declared        => 'MIT',
          missed_snippets => {
            'Mojolicious-7.25/lib/Mojolicious.pm' => ['541e8cc6ac467ffcbb5b2c27088def98'],
            'Mojolicious-7.25/LICENSE'            => ['641e8cc6ac467ffcbb5b2c27088def99']
          },
          licenses => {}
        }
        ),
        "Diff to closest match 1\n\n  New unresolved matches\n", 'single new file';

      my %many = ('Mojolicious-7.25/lib/Mojolicious.pm' => ['541e8cc6ac467ffcbb5b2c27088def98']);
      $many{sprintf 'Mojolicious-7.25/FILE-%02d', $_} = [sprintf '%040d', $_] for 1 .. 6;
      is summary_delta(
        {
          id              => 1,
          declared        => 'MIT',
          missed_snippets => {'Mojolicious-7.25/lib/Mojolicious.pm' => ['541e8cc6ac467ffcbb5b2c27088def98']},
          licenses        => {}
        },
        {id => 2, declared => 'MIT', missed_snippets => \%many, licenses => {}}
        ),
        "Diff to closest match 1\n\n  New unresolved matches in 6 files\n", 'multiple new files (count only)';
    };
  };

  subtest 'Licenses' => sub {
    subtest 'Not noteworthy' => sub {
      is summary_delta(
        {id => 1, declared => 'MIT', missed_snippets => {}, licenses => {'Apache-2.0' => 5}},
        {id => 2, declared => 'MIT', missed_snippets => {}, licenses => {'Apache-2.0' => 5}}
        ),
        '', 'same licenses';
      is summary_delta(
        {id => 1, declared => 'MIT', missed_snippets => {}, licenses => {'MIT' => 3, 'Apache-2.0' => 5}},
        {id => 2, declared => 'MIT', missed_snippets => {}, licenses => {'MIT' => 3}}
        ),
        '', 'License removed';
      is summary_delta(
        {id => 1, declared => 'MIT', missed_snippets => {}, licenses => {'Apache-2.0' => 5}},
        {id => 2, declared => 'MIT', missed_snippets => {}, licenses => {'Apache-2.0' => 4}}
        ),
        '', 'different risk';
    };

    subtest 'Noteworthy' => sub {
      is summary_delta(
        {id => 1, declared => 'MIT', missed_snippets => {}, licenses => {'Apache-2.0' => 5}},
        {id => 2, declared => 'MIT', missed_snippets => {}, licenses => {'Apache-2.0' => 5, 'MIT' => 3}}
        ),
        "Diff to closest match 1\n\n  New licenses (by risk)\n    3  MIT\n", 'new license';
      is summary_delta(
        {id => 1, declared => 'MIT', missed_snippets => {}, licenses => {'Apache-2.0' => 5}},
        {
          id              => 2,
          declared        => 'MIT',
          missed_snippets => {},
          licenses        => {'Apache-2.0' => 5, 'MIT' => 3, 'GPL-2.0+' => 1}
        }
        ),
        "Diff to closest match 1\n\n  New licenses (by risk)\n    3  MIT\n    1  GPL-2.0+\n", 'new licenses';
      is summary_delta(
        {id => 1, declared => 'MIT', missed_snippets => {}, licenses => {}},
        {id => 2, declared => 'MIT', missed_snippets => {}, licenses => {'Apache-2.0' => 5, 'MIT' => 3}}
        ),
        "Diff to closest match 1\n\n  New licenses (by risk)\n    5  Apache-2.0\n    3  MIT\n", 'more new licenses';
    };

    subtest 'Name-based (flags ignored)' => sub {

      # Detection is by license name; a license that only gains a flag between
      # versions is the same UI row and is not reported as new.
      is summary_delta(
        {id => 1, declared => 'MIT', missed_snippets => {}, licenses => {'MIT'        => 3}},
        {id => 2, declared => 'MIT', missed_snippets => {}, licenses => {'MIT:patent' => 3}}
        ),
        '', 'existing license gaining a flag is not new';
      is summary_delta(
        {id => 1, declared => 'MIT', missed_snippets => {}, licenses => {'MIT'        => 3}},
        {id => 2, declared => 'MIT', missed_snippets => {}, licenses => {'MIT:patent' => 3, 'Apache-2.0' => 5}}
        ),
        "Diff to closest match 1\n\n  New licenses (by risk)\n    5  Apache-2.0\n",
        'only the genuinely new name is reported';
    };
  };
};

subtest 'new_unresolved_files' => sub {

  # Keyed by filename only (no id): matched_files ids are regenerated on every
  # reindex, so the diff report joins back to the live report by name.
  is_deeply new_unresolved_files(
    {id => 1, missed_snippets => {'Mojolicious-7.25/lib/Mojolicious.pm' => ['541e8cc6ac467ffcbb5b2c27088def98']}},
    {
      id              => 2,
      missed_snippets => {
        'Mojolicious-7.25/lib/Mojolicious.pm' => ['541e8cc6ac467ffcbb5b2c27088def98'],
        'Mojolicious-7.25/LICENSE'            => ['641e8cc6ac467ffcbb5b2c27088def99']
      }
    }
    ),
    [{name => 'Mojolicious-7.25/LICENSE'}], 'single new file';

  is_deeply new_unresolved_files(
    {id => 1, missed_snippets => {'Mojolicious-7.25/lib/Mojolicious.pm' => ['541e8cc6ac467ffcbb5b2c27088def98']}},
    {
      id              => 2,
      missed_snippets => {
        'Mojolicious-7.25/lib/Mojolicious.pm' => ['541e8cc6ac467ffcbb5b2c27088def98'],
        'Mojolicious-7.25/LICENSE'            => ['641e8cc6ac467ffcbb5b2c27088def99'],
        'Mojolicious-7.25/COPYING'            => ['741e8cc6ac467ffcbb5b2c27088def9a']
      }
    }
    ),
    [{name => 'Mojolicious-7.25/COPYING'}, {name => 'Mojolicious-7.25/LICENSE'}],
    'all new files, sorted by name (no cap)';

  is_deeply new_unresolved_files({id => 1, missed_snippets => {}}, {id => 2, missed_snippets => {}}), [],
    'no new files';
};

subtest 'new_license_names' => sub {
  is_deeply new_license_names({id => 1, licenses => {'Apache-2.0' => 5}},
    {id => 2, licenses => {'Apache-2.0' => 5, 'MIT' => 3, 'GPL-2.0-only' => 5}}),
    ['GPL-2.0-only', 'MIT'], 'new license names, sorted';

  is_deeply new_license_names({id => 1, licenses => {'MIT' => 3}}, {id => 2, licenses => {'MIT:patent' => 3}}), [],
    'a license that only gains a flag is not new';

  is_deeply new_license_names({id => 1, licenses => {'MIT' => 3}},
    {id => 2, licenses => {'MIT:patent' => 3, 'Apache-2.0' => 5}}),
    ['Apache-2.0'], 'flags ignored, only the new name reported';

  is_deeply new_license_names({id => 1, licenses => {'MIT' => 3}}, {id => 2, licenses => {'MIT' => 3}}), [],
    'no new licenses';
};

subtest 'report_shortname' => sub {
  is report_shortname('jemn9u', {}, {}), 'Unknown-0:jemn9u', 'minimal shortname';
  is report_shortname('jemn8u', {declarations => [{license => 'Artistic-2.0'}]}, {}), 'Artistic-2.0-0:jemn8u',
    'same license';
  is report_shortname('jemn7u', {declarations => [{license => 'MIT OR BSD-2-Clause'}]}, {}), 'BSD-2-Clause-0:jemn7u',
    'multiple licenses';
  is report_shortname(
    'jemn6u',
    {declarations => [{license => 'MIT OR BSD-2-Clause'}]},
    {risks        => {5 => {'Apache-2.0' => {1 => [13, 13], 2 => [12, 13, 13]}, 'SUSE-NotALicense' => {4 => [10, 11]}}}}
    ),
    'BSD-2-Clause-5:jemn6u', 'license risk';
  is report_shortname(
    'jemn5u',
    {declarations => [{license => 'MIT OR BSD-2-Clause'}]},
    {
      risks => {5 => {'Apache-2.0' => {1 => [13, 13], 2 => [12, 13, 13]}, 'SUSE-NotALicense' => {4 => [10, 11]}}},
      missed_files => {12 => [9, 0, undef], 14 => [9, 0, undef], 8 => [9, 0, undef], 9 => [9, 0, undef]}
    }
    ),
    'BSD-2-Clause-9:jemn5u', 'snippet risk';

  # License incompatibilities are informational and do NOT elevate the risk any more: the shortname
  # reflects the actual license/snippet risk (here risk 3), not 9.
  is report_shortname(
    'jemn5u',
    {declarations => [{license => 'MIT OR BSD-2-Clause'}]},
    {
      risks => {3 => {'Apache-2.0' => {1 => [13, 13], 2 => [12, 13, 13]}, 'GPL-2.0-only' => {3 => [10, 11]}}},
      license_compatibility => {
        licenses => ['Apache-2.0', 'GPL-2.0-only'],
        matrix   => {
          'Apache-2.0'   => {'GPL-2.0-only' => {compatibility => 'No'}},
          'GPL-2.0-only' => {'Apache-2.0'   => {compatibility => 'No'}}
        }
      }
    }
    ),
    'BSD-2-Clause-3:jemn5u', 'incompatibilities no longer elevate the risk';
};

subtest 'report_risk' => sub {
  is report_risk('Artistic-2.0-3:xK1e'),   3, 'risk parsed from the checksum shortname';
  is report_risk('Unknown-0:abcd'),        0, 'a zero risk is preserved, not treated as missing';
  is report_risk('BSD-2-Clause-9:jemn5u'), 9, 'a risk-9 checksum';

  is report_risk('MIT-2:abcd', 0), 2, 'no unresolved matches leaves the parsed risk alone';
  is report_risk('MIT-2:abcd', 5), 9, 'unresolved matches force the risk to 9';

  is report_risk(undef),    undef, 'no checksum (never analyzed) is undef';
  is report_risk(''),       undef, 'an empty checksum is undef';
  is report_risk(undef, 3), 9,     'unresolved matches force 9 even before a checksum exists';
};

subtest 'should_fold_snippet' => sub {
  my $cfg = {enabled => 1, threshold => 0.9, min_margin => 0.15, max_risk => 5};

  # A confident, classified, current-version snippet whose closest pattern is a low-risk license
  my %snippet = (license => 1, likelyness => 0.97, second_match => 0.4, score_version => SNIPPET_SCORE_VERSION);
  my $pattern = {license => 'MIT', risk => 4};

  ok should_fold_snippet($cfg, \%snippet, $pattern), 'confident, low-risk, current-version snippet folds';

  subtest 'configuration gating' => sub {
    ok !should_fold_snippet({%$cfg, enabled => 0}, \%snippet, $pattern), 'never folds when disabled';
    ok !should_fold_snippet(undef,                 \%snippet, $pattern), 'never folds without config';
  };

  subtest 'snippet gating' => sub {
    ok !should_fold_snippet($cfg, {%snippet, license       => 0},   $pattern), 'needs the legal-text classifier flag';
    ok !should_fold_snippet($cfg, {%snippet, score_version => 0},   $pattern), 'needs the current score version';
    ok !should_fold_snippet($cfg, {%snippet, likelyness    => 0.8}, $pattern), 'needs to clear the threshold';
    ok !should_fold_snippet($cfg, {%snippet, second_match  => 0.9}, $pattern), 'needs a margin over the runner-up';
  };

  subtest 'pattern gating' => sub {
    ok !should_fold_snippet($cfg, \%snippet, undef), 'needs a closest pattern';
    ok !should_fold_snippet($cfg, \%snippet, {license => '', risk => 4}), 'ignores empty-license (keyword) patterns';
    ok !should_fold_snippet($cfg, \%snippet, {license => 'GPL-3.0-or-later', risk => 6}),
      'never folds a license above max_risk';
    ok should_fold_snippet($cfg, \%snippet, {license => 'GPL-2.0-or-later', risk => 5}), 'folds at exactly max_risk';
  };
};

subtest 'should_clear_boilerplate' => sub {
  my $cfg = {enabled => 1, clear_threshold => 0.97};

  # Recognized license boilerplate: high containment, ANY margin, any risk - we assert nothing
  my %snippet = (license => 1, likelyness => 0.98, second_match => 0.97, score_version => SNIPPET_SCORE_VERSION);
  my $pattern = {license => 'GPL-2.0-or-later', risk => 6};

  ok should_clear_boilerplate($cfg, \%snippet, $pattern),
    'high-containment legal text clears regardless of margin/risk';

  subtest 'configuration gating' => sub {
    ok !should_clear_boilerplate({enabled => 1, clear_threshold => 0},    \%snippet, $pattern), 'threshold 0 disables';
    ok !should_clear_boilerplate({enabled => 0, clear_threshold => 0.97}, \%snippet, $pattern), 'disabled feature';
    ok !should_clear_boilerplate(undef, \%snippet, $pattern), 'no config';
  };

  subtest 'snippet/pattern gating' => sub {
    ok !should_clear_boilerplate($cfg, {%snippet, license       => 0},    $pattern), 'needs the legal-text flag';
    ok !should_clear_boilerplate($cfg, {%snippet, score_version => 0},    $pattern), 'needs the current score version';
    ok !should_clear_boilerplate($cfg, {%snippet, likelyness    => 0.96}, $pattern),
      'below clear_threshold does not clear';
    ok !should_clear_boilerplate($cfg, \%snippet, undef),                      'needs a recognized pattern';
    ok !should_clear_boilerplate($cfg, \%snippet, {license => '', risk => 2}), 'ignores empty-license patterns';
  };

  subtest 'unlike folding, margin and risk are irrelevant' => sub {
    ok should_clear_boilerplate($cfg, {%snippet, second_match => 0.98}, $pattern), 'zero margin still clears';
    ok should_clear_boilerplate($cfg, \%snippet, {license => 'GPL-3.0-or-later', risk => 9}), 'high risk still clears';
  };
};

subtest 'overlapping_licenses' => sub {
  my $spans = [[2, 2, 'GPL-2.0-or-later'], [40, 60, 'MIT'], [70, 70, '']];    # last is a keyword (no license)
  is_deeply overlapping_licenses(2,  8,   $spans), ['GPL-2.0-or-later'], 'overlap at the start of the snippet';
  is_deeply overlapping_licenses(50, 55,  $spans), ['MIT'],              'overlap in the middle of the snippet';
  is_deeply overlapping_licenses(1,  100, [@$spans]), ['GPL-2.0-or-later', 'MIT'],
    'multiple licensed overlaps, deduped+sorted';
  is_deeply overlapping_licenses(65, 100, $spans), [], 'only an empty-license keyword match overlaps -> none';
  is_deeply overlapping_licenses(9,  39,  $spans), [], 'no overlap';
};

subtest 'should_overlap_clear' => sub {
  my $cfg   = {enabled => 1, overlap_clear => 1, overlap_guard => 0.9};
  my $legal = {license => 1, likelyness    => 0, plicense      => undef};

  ok should_overlap_clear($cfg, $legal, ['GPL-2.0-or-later']),
    'legal snippet over a licensed match clears (noise residual)';
  ok !should_overlap_clear($cfg, $legal,                        []),      'no licensed overlap -> no clear';
  ok !should_overlap_clear($cfg, {%$legal, license => 0},       ['MIT']), 'non-legal snippet -> no clear';
  ok !should_overlap_clear({%$cfg, overlap_clear => 0}, $legal, ['MIT']), 'disabled toggle -> no clear';
  ok !should_overlap_clear({%$cfg, enabled => 0},       $legal, ['MIT']), 'feature disabled -> no clear';

  # Guard: a snippet that itself strongly resembles a license outside the overlap set is kept
  ok !should_overlap_clear($cfg, {license => 1, likelyness => 0.97, plicense => 'Apache-2.0'}, ['GPL-2.0-or-later']),
    'resembles a different license at >= guard -> kept for review';
  ok should_overlap_clear($cfg, {license => 1, likelyness => 0.97, plicense => 'GPL-2.0-or-later'},
    ['GPL-2.0-or-later']), 'resembles a license it already overlaps -> still clears';
  ok should_overlap_clear($cfg, {license => 1, likelyness => 0.5, plicense => 'Apache-2.0'}, ['GPL-2.0-or-later']),
    'only weakly resembles a different license (< guard) -> clears';
};

subtest 'should_cover_snippet' => sub {
  my $cfg = {enabled => 1, cover_scope => 'file'};

  # Legal-text snippet whose closest license (risk 2) is already covered by a concrete license at >= risk
  my %snippet = (license => 1, score_version => SNIPPET_SCORE_VERSION, plicense => 'MIT', prisk => 2);

  ok should_cover_snippet($cfg, \%snippet, 3), 'lower-risk concrete coverage clears the fragment';
  ok should_cover_snippet($cfg, \%snippet, 2), 'coverage at exactly the fragment risk clears';

  subtest 'configuration gating' => sub {
    ok !should_cover_snippet({%$cfg, cover_scope => 'off'},         \%snippet, 3), 'cover_scope off -> no clear';
    ok !should_cover_snippet({enabled => 0, cover_scope => 'file'}, \%snippet, 3), 'feature disabled -> no clear';
    ok !should_cover_snippet(undef,                                 \%snippet, 3), 'no config -> no clear';
  };

  subtest 'snippet gating' => sub {
    ok !should_cover_snippet($cfg, {%snippet, license       => 0}, 3), 'needs the legal-text flag';
    ok !should_cover_snippet($cfg, {%snippet, score_version => 0}, 3), 'needs the current score version';
  };

  subtest 'coverage gating' => sub {
    ok !should_cover_snippet($cfg, \%snippet, undef), 'no concrete coverage in scope -> kept';
    ok !should_cover_snippet($cfg, \%snippet, 1),     'coverage riskier-than? no: fragment risk 2 > cover 1 -> kept';
  };

  subtest 'risk-monotonic guard' => sub {
    my %high = (%snippet, plicense => 'GPL-3.0-or-later', prisk => 5);
    ok !should_cover_snippet($cfg, \%high, 2), 'fragment resembling a higher-risk license than coverage -> kept';
    ok should_cover_snippet($cfg,  \%high, 5), 'same higher risk on both sides -> clears';
  };

  subtest 'no closest license means pure keyword noise (risk 0)' => sub {
    my %keyword = (license => 1, score_version => SNIPPET_SCORE_VERSION, plicense => '', prisk => undef);
    ok should_cover_snippet($cfg, \%keyword, 1), 'legal-text keyword noise in a licensed scope clears';
  };

  subtest 'catch_all closest license in a license file needs high similarity to clear' => sub {

    # In a license file, a grab-bag closest match (e.g. "Any CLA") has an unreliable risk read (the
    # bucket spans many risks), so risk-monotonicity is not trusted: the fragment clears only when its
    # similarity is high enough that it genuinely IS that boilerplate. A weak, ambiguous match is kept -
    # the open-webui LICENSE case, novel terms scoring 0.63 against "Any CLA".
    my %weak = (
      license         => 1,
      score_version   => SNIPPET_SCORE_VERSION,
      plicense        => 'Any CLA',
      prisk           => 1,
      pcatch_all      => 1,
      likelyness      => 0.63,
      is_license_file => 1
    );
    ok !should_cover_snippet($cfg, \%weak, 5), 'low-similarity grab-bag match in a license file is kept';

    my %strong = (%weak, likelyness => 0.95);
    ok should_cover_snippet($cfg,  \%strong, 5), 'high-similarity grab-bag boilerplate still clears';
    ok !should_cover_snippet($cfg, \%strong, 0), 'risk-monotonicity still applies once past the guard (risk 1 > 0)';

    ok should_cover_snippet({%$cfg, cover_guard => 0.6}, \%weak, 5), 'cover_guard is configurable';

    my %concrete = (%weak, pcatch_all => 0);
    ok should_cover_snippet($cfg, \%concrete, 5), 'a concrete closest license clears regardless of similarity';

    # Outside a license file the same weak grab-bag match is stray notice text and is still cleared
    ok should_cover_snippet($cfg, {%weak, is_license_file => 0}, 5),
      'the same weak grab-bag match in a non-license file still clears';
  };
};

subtest 'is_license_filename' => sub {

  # Every keyword alternative, at both the '^' and '/' anchors
  ok is_license_filename('LICENSE'),       'bare LICENSE at start of path (^ anchor)';
  ok is_license_filename('pkg/LICENSE'),   'LICENSE after a slash';
  ok is_license_filename('pkg/LICENCE'),   'LICENCE (British spelling, the [CS] branch)';
  ok is_license_filename('pkg/COPYING'),   'COPYING';
  ok is_license_filename('pkg/COPYRIGHT'), 'COPYRIGHT';
  ok is_license_filename('pkg/NOTICE'),    'NOTICE';
  ok is_license_filename('pkg/EULA'),      'EULA';
  ok is_license_filename('pkg/LEGAL'),     'LEGAL';
  ok is_license_filename('pkg/UNLICENSE'), 'UNLICENSE';

  # Trailing separators the regex allows after the keyword: '.', '-', or end of string
  ok is_license_filename('redis-8.0.6/LICENSE.txt'), 'LICENSE.txt (dot separator)';
  ok is_license_filename('foo/COPYING.LESSER'),      'COPYING.LESSER';
  ok is_license_filename('foo/LICENSE-2.0.txt'),     'LICENSE-2.0.txt (dash separator)';
  ok is_license_filename('foo/EULA.md'),             'EULA.md';
  ok is_license_filename('foo/license.processed'),   'case-insensitive + Cavil processed variant';

  # REUSE keeps custom terms as LicenseRef-<id> texts, SPDX-named texts are only a catalog
  ok is_license_filename('pkg/LICENSES/LicenseRef-Qt-Commercial.txt'), 'custom license text';
  ok !is_license_filename('pkg/LICENSES/GPL-3.0-or-later.txt'),        'SPDX-named license text';

  # Boundaries: the keyword must sit at a path boundary and end at one
  ok !is_license_filename('spdx-0.13.4/src/text/licenses/OGDL-Taiwan-1.0'),
    'license-list reference data named after a license id is not a license file';
  ok !is_license_filename('src/main.rs'),      'ordinary source file';
  ok !is_license_filename('doc/RELICENSE.md'), 'keyword not at a path boundary (prefixed)';
  ok !is_license_filename('foo/LICENSEE.txt'), 'keyword not at a word boundary (suffixed: "licensee")';
  ok !is_license_filename('foo/MIT-LICENSE.txt'),
    'not start-anchored: MIT-LICENSE is deliberately excluded (matches the corpus estimate)';
  ok !is_license_filename('foo/NOTICE_TO_USERS'), 'NOTICE followed by "_" is not a boundary';
  ok !is_license_filename('rustc-1.100.0-src/license-metadata.json'),
    'machine-readable license metadata is not a document';
  ok is_license_filename('foo/LICENSE-MIT'), 'but a dash-suffixed license text is';

  # Only the basename counts. Anchoring on the whole path used to match any segment, so a package or
  # directory that merely happens to be named after a license word turned every file under it into a
  # license file - which put ordinary source into the report's legal-document list.
  ok !is_license_filename('license-decl-1.0/src/engine.c'), 'a license-named package directory is not a license file';
  ok !is_license_filename('notice-board/app.js'),           'nor a notice-named directory';
  ok !is_license_filename('legal-tools/main.c'),            'nor a legal-named one';
  ok !is_license_filename('copyright-2024/x.c'),            'nor a copyright-named one';
  ok is_license_filename('license-decl-1.0/LICENSE'), 'the real license file inside such a directory still counts';

  # Source files really are named this way (amazon-ecs-agent ships two license.go), and listing them as
  # legal documents puts an "unexplained" count on what is only code.
  ok !is_license_filename('agent/utils/license.go'), 'a Go source file named license.go is not a document';
  ok !is_license_filename('pkg/license.py'),         'nor a Python one';
  ok !is_license_filename('src/licence.rb'),         'nor a Ruby one, British spelling included';
};

# The non-document extension blocklist is hand-maintained, so it is walked rather than sampled: a typo in one
# entry, a stray space, or a duplicate would otherwise sit in the middle of the alternation unnoticed.
subtest 'is_license_filename non-document extension blocklist' => sub {
  my @extensions = @Cavil::ReportUtil::NON_DOCUMENT_EXTENSIONS;
  ok @extensions > 20, 'the list is populated';

  subtest 'the list itself stays clean' => sub {
    my %seen;
    my @duplicates = grep { $seen{$_}++ } @extensions;
    is_deeply \@duplicates, [], 'no duplicates';

    my @malformed = grep { !/^[a-z0-9]+$/ } @extensions;
    is_deeply \@malformed, [], 'every entry is lowercase alphanumeric, so none can be read as a pattern';
  };

  subtest 'every entry is actually rejected' => sub {
    for my $extension (@extensions) {
      ok !is_license_filename("pkg/LICENSE.$extension"),   "LICENSE.$extension is code or data, not a document";
      ok !is_license_filename("pkg/license.\U$extension"), "and case does not smuggle it back in (.\U$extension)";
    }
  };

  subtest 'document extensions are untouched by it' => sub {
    ok is_license_filename("pkg/LICENSE.$_"), "LICENSE.$_ is still a document"
      for qw(txt md rst html docs processed LESSER GPL);
    ok is_license_filename('pkg/LICENSE'),         'no extension at all';
    ok is_license_filename('pkg/LICENSE-2.0.txt'), 'a versioned document name';
  };

  subtest 'only the final extension decides' => sub {
    ok is_license_filename('pkg/license.go.txt'),  'a document that mentions a language in the middle';
    ok !is_license_filename('pkg/license.txt.go'), 'source that mentions a document type in the middle';
  };

  # The blocklist must not become a way for a non-license name to sneak in the other direction
  ok !is_license_filename('pkg/main.txt'), 'a document extension does not make an unrelated name a license file';
};

done_testing;
