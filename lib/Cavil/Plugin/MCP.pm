# SPDX-FileCopyrightText: SUSE LLC
# SPDX-License-Identifier: GPL-2.0-or-later

package Cavil::Plugin::MCP;
use Mojo::Base 'Mojolicious::Plugin', -signatures;

use MCP::Server;
use Cavil::Checkout;
use Cavil::Util
  qw(checkout_path decode_name file_glob in_package_tree name_spellings pattern_matches pattern_contains_redundant_skip read_lines),
  qw(validate_tags @LICENSE_FLAGS);
use Cavil::Model::Notes qw(NOTE_BODY_MAX_LENGTH REVIEW_ISSUES REVIEW_TAG REVIEW_VERDICTS validate_note_tags);
use Cavil::Role         qw(capabilities_for);
use List::Util          qw(max);

my $WRITE_TOOL_CAPABILITIES = {
  cavil_accept_review           => 'review',
  cavil_reject_review           => 'curate',
  cavil_propose_ignore_snippet  => 'propose',
  cavil_propose_license_pattern => 'propose',
  cavil_propose_ignore_glob     => 'propose',
  cavil_create_snippet          => 'propose',
  cavil_report_missing_license  => 'propose'
};
my $WRITE_ACCESS_TOOLS = {cavil_create_note => 1};

my $FINALIZE_REVIEW_TOOLS = {cavil_accept_review => 1, cavil_reject_review => 1};

use constant BROAD_PATTERN_PACKAGES => 20;
use constant SNIPPET_SEARCH_TIMEOUT => 10;

# Proposal reasons are shown to the reviewing lawyer rendered as Markdown
my $PROPOSAL_REASON = {
  type        => 'string',
  description => 'Rendered as Markdown for the reviewing lawyer: lead with a bold verdict line, then short bullets'
    . ' with the deciding evidence'
};

sub register ($self, $app, $config) {
  my $mcp = MCP::Server->new;
  $mcp->name('Cavil');
  $mcp->version('1.0.0');

  $mcp->on(tools => \&_filter_tools);

  $mcp->tool(
    name        => 'cavil_get_open_reviews',
    description => 'Get a paginated list of highest priority open reviews, use "search" to limit results. Every '
      . 'review reports whether a "review" tagged note already applies to its report, so a sweep does not have to '
      . 'ask per package; without_review_note=true returns only those that have none yet. Reviews also list their '
      . 'tags, including a CVE tag for updates that fix a security issue.',
    input_schema => {
      type       => 'object',
      properties => {
        search =>
          {type => 'string', description => 'Filter results by package name, checksum, external link or product name'},
        limit               => {type => 'integer', minimum => 1, maximum => 100, default => 20},
        offset              => {type => 'integer', minimum => 0, default => 0},
        min_priority        => {type => 'integer', minimum => 1, maximum => 10, default => 1},
        without_review_note =>
          {type => 'boolean', default => \0, description => 'Only reviews without a relevant "review" tagged note'}
      },
      required => []
    },
    code => \&tool_cavil_get_open_reviews
  );
  $mcp->tool(
    name        => 'cavil_search_packages',
    description =>
      'Search all packages regardless of review state, by name, by any cited id or by a vendored component they'
      . ' ship. A name finds its whole package family, other versions of the same software (python314 for python315,'
      . ' curl.12345 for curl) included. "id" takes an id as people cite it (a Cavil package id, a request like'
      . ' "SR#1234567", "ibs#331002" or "pool/foo!12", or a request or report URL) and lists every package it may'
      . ' refer to, including obsolete ones, with all their request links (closed ones marked). Unlike'
      . ' cavil_get_open_reviews (which only returns the open review queue), this searches the whole package set,'
      . ' including already reviewed packages. Use "component" for security and supply-chain triage, e.g. to find'
      . ' every package that bundles a vulnerable dependency; it is a case-insensitive substring matched against a'
      . ' component name and its purl, so "lodash" matches all versions and "pkg:npm/lodash@4.17.20" pins one. When'
      . ' searching by component, each result lists the matching components so you see the exact version shipped.'
      . ' "product" lists every package a product or codestream currently ships, in any review state, and with'
      . ' without_review_note=true only those no "review" tagged note applies to yet. Embargoed packages are always'
      . ' excluded, obsolete ones unless searching by id',
    input_schema => {
      type       => 'object',
      properties => {
        name      => {type => 'string', description => 'Package name, matches its package family'},
        id        => {type => 'string', description => 'Any cited id or URL of a package review or request'},
        component => {type => 'string', description => 'Vendored component name or purl (case-insensitive substring)'},
        product   => {type => 'string', description => 'Product or codestream name, overrides the other filters'},
        without_review_note =>
          {type => 'boolean', default => \0, description => 'Only packages without a relevant "review" tagged note'},
        limit  => {type => 'integer', minimum => 1, maximum => 100, default => 25},
        offset => {type => 'integer', minimum => 0, default => 0}
      },
      required => []
    },
    code => \&tool_cavil_search_packages
  );
  $mcp->tool(
    name        => 'cavil_get_report',
    description =>
      'Get legal report for a specific package. Unresolved snippets are summarised as a top-by-impact rollup; use'
      . ' cavil_search_snippets(package_id=...) for the full list, with group=none and snippet_id for one snippet\'s'
      . ' verbatim text and detail. url_limit/email_limit cap'
      . ' those occurrence-ordered lists (default 10, 0 = omit the section). Past components_limit (default 50, 0 ='
      . ' omit) vendored components are summarised as a license tally plus the ones that are not plainly permissive',
    input_schema => {
      type       => 'object',
      properties => {
        package_id       => {type => 'integer', minimum => 1},
        url_limit        => {type => 'integer', minimum => 0, default => 10},
        email_limit      => {type => 'integer', minimum => 0, default => 10},
        components_limit => {type => 'integer', minimum => 0, default => 50}
      },
      required => ['package_id']
    },
    code => \&tool_cavil_get_report
  );
  $mcp->tool(
    name        => 'cavil_get_file',
    description =>
      'Get the content of a specific file in the package, no more than 1000 lines can be retrieved at once. Each'
      . ' line is prefixed with its absolute line number for reference (e.g. when calling cavil_create_snippet);'
      . ' these prefixes are display-only and must never be included in license patterns or snippet text',
    input_schema => {
      type       => 'object',
      properties => {
        package_id => {type => 'integer', minimum => 1},
        file_path  => {type => 'string'},
        start_line => {type => 'integer', minimum => 1, default => 1},
        end_line   => {type => 'integer', minimum => 1, default => 100}
      },
      required => ['package_id', 'file_path']
    },
    code => \&tool_cavil_get_file
  );
  $mcp->tool(
    name        => 'cavil_list_files',
    description => 'List files in the package (optionally filtered by glob), the first 1000 and a total when there'
      . ' are more',
    input_schema => {
      type       => 'object',
      properties => {package_id => {type => 'integer', minimum => 1}, file_glob => {type => 'string', default => '*'}},
      required   => ['package_id']
    },
    code => \&tool_cavil_list_files
  );
  $mcp->tool(
    name        => 'cavil_create_note',
    description => 'Create a public AI-assisted note for a specific package. A review recommendation passes '
      . 'verdict, plus every issue that applies unless the verdict is accept; Cavil shows them on the report and '
      . 'counts them in its statistics, the body is for the human reader. Pass skip_if_existing_tag to make the '
      . 'call idempotent: if a note carrying that tag already applies to this report (it was written on this '
      . 'report, or on another review with an identical license report), no note is created and the existing one '
      . 'is reported instead.',
    input_schema => {
      type       => 'object',
      properties => {
        package_id => {type => 'integer', minimum => 1},
        body       => {type => 'string'},
        verdict    => {
          type        => 'string',
          enum        => REVIEW_VERDICTS,
          description => 'The review recommendation, adds the "review" tag: accept (no open issues), '
            . 'needs-human-review (a lawyer or packager has to look first), reject (a blocking finding)'
        },
        issues => {
          type        => 'array',
          items       => {type => 'string', enum => [map { $_->[0] } @{REVIEW_ISSUES()}]},
          default     => [],
          description => 'Every open issue that applies: ' . join('; ', map {"$_->[0] = $_->[3]"} @{REVIEW_ISSUES()})
        },
        tags                 => {type => 'array', items => {type => 'string'}, default => []},
        skip_if_existing_tag => {type => 'string'}
      },
      required => ['package_id', 'body']
    },
    code => \&tool_cavil_create_note
  );
  $mcp->tool(
    name        => 'cavil_get_notes',
    description => 'Get a paginated list of notes for a specific package, optionally filtered by tags. Each note is '
      . 'marked by relevance to this package report: [this report] (written on it), [same report] (from another '
      . 'review with an identical license report), or [other report] (different licensing). Pass relevant_only=true '
      . 'to return only the first two. Notes marked [pinned] were singled out by a reviewer as standing context for '
      . 'every review of this package, so they sort first and are always returned regardless of relevant_only. Notes '
      . 'marked [limitation] are limitations a lawyer set for every version of this package, they sort first as well. '
      . 'Without package_id it lists the most recent notes across all packages instead, newest first, each naming the '
      . 'package it was written on and its review state, so notes can be spot checked against their reports (filter '
      . 'with tags such as ["review", "model:..."]).',
    input_schema => {
      type       => 'object',
      properties => {
        package_id    => {type => 'integer', minimum => 1},
        tags          => {type => 'array',   items   => {type => 'string'}, default => []},
        relevant_only => {type => 'boolean', default => \0},
        limit         => {type => 'integer', minimum => 1, maximum => 100, default => 20},
        offset        => {type => 'integer', minimum => 0, default => 0}
      }
    },
    code => \&tool_cavil_get_notes
  );
  $mcp->tool(
    name        => 'cavil_accept_review',
    description =>
      'Accept a legal review for a specific package, only give a reason if there are special circumstances.'
      . ' Packages with limitations always need a human review and are refused',
    input_schema => {
      type       => 'object',
      properties =>
        {package_id => {type => 'integer', minimum => 1}, reason => {type => 'string', default => 'Reviewed ok'}},
      required => ['package_id']
    },
    code => \&tool_cavil_accept_review
  );
  $mcp->tool(
    name        => 'cavil_reject_review',
    description => 'Reject a legal review for a specific package.'
      . ' Packages with limitations always need a human review and are refused',
    input_schema => {
      type       => 'object',
      properties => {package_id => {type => 'integer', minimum => 1}, reason => {type => 'string'}},
      required   => ['package_id', 'reason']
    },
    code => \&tool_cavil_reject_review
  );
  $mcp->tool(
    name         => 'cavil_propose_ignore_snippet',
    description  => 'Propose to ignore a specific snippet in the legal review',
    input_schema => {
      type       => 'object',
      properties => {
        package_id => {type => 'integer', minimum => 1},
        snippet_id => {type => 'integer', minimum => 1},
        reason     => $PROPOSAL_REASON
      },
      required => ['package_id', 'snippet_id', 'reason']
    },
    code => \&tool_cavil_propose_ignore_snippet
  );
  $mcp->tool(
    name        => 'cavil_propose_license_pattern',
    description =>
      'Propose a license pattern. If the license already exists in Cavil, the pattern is added to it and the '
      . 'proposal lands on the admin Change Proposals page with risk/flags inherited from the license; when the '
      . 'license\'s patterns span several risk levels (common for "Any ..." catch-alls) you must pick one of them '
      . 'with "risk", and the error lists them with examples. If the '
      . 'license is unknown, this is a request to INTRODUCE a new license: pass an integer "risk" (1-8, 8 = Unrated '
      . 'when you cannot place it on the scale) and it '
      . 'lands on the lawyers\' Missing Licenses page for ratification. Optional patent/trademark/'
      . 'export_restricted/cla/eula flags describe a new license. Cavil attaches the precedent, impact and '
      . '$SKIP alignment to the proposal for the reviewer, and refuses a license/risk that contradicts curated '
      . 'patterns already classifying the same wording (check first with cavil_search_patterns) and a pattern '
      . 'matching more than '
      . BROAD_PATTERN_PACKAGES
      . ' other packages (or whose dry run was capped or timed out) unless broad_ok is set',
    input_schema => {
      type       => 'object',
      properties => {
        package_id => {type => 'integer', minimum     => 1},
        snippet_id => {type => 'integer', minimum     => 1},
        pattern    => {type => 'string',  description => 'keep the line breaks of the snippet'},
        license    => {type => 'string'},
        reason     => $PROPOSAL_REASON,
        risk       => {
          type        => 'integer',
          minimum     => 0,
          maximum     => 9,
          description => 'existing license: required when its patterns span several risk levels, and must be one of'
            . ' them; new (unknown) license: required, the researched risk level (1-7), or 8 (Unrated) when unsure'
        },
        patent            => {type => 'boolean', description => 'new-license flag (optional)'},
        trademark         => {type => 'boolean', description => 'new-license flag (optional)'},
        export_restricted => {type => 'boolean', description => 'new-license flag (optional)'},
        cla               => {type => 'boolean', description => 'new-license flag (optional)'},
        eula              => {type => 'boolean', description => 'new-license flag (optional)'},
        broad_ok          => {
          type        => 'boolean',
          description => 'the pattern is meant to match widely (explain why in the reason); see cavil_test_pattern'
        },
        family => {
          type        => 'string',
          description => 'same short label on every proposal about one legal text (e.g. "Khronos spec notice"), so'
            . ' the reviewer decides them together'
        }
      },
      required => ['package_id', 'snippet_id', 'pattern', 'license', 'reason']
    },
    code => \&tool_cavil_propose_license_pattern
  );
  $mcp->tool(
    name        => 'cavil_propose_ignore_glob',
    description =>
      'Propose a file path glob to ignore during license scanning system-wide. Use this instead of proposing'
      . ' individual snippet ignores when an entire file or directory is obviously test fixtures, license-detection'
      . ' reference data or captured sample output (e.g. "pkgname-*/path/to/testdata/*.log"). Use a leading'
      . ' "pkgname-*/" prefix to match the versioned top-level directory and "*" for the version segment',
    input_schema => {
      type       => 'object',
      properties =>
        {package_id => {type => 'integer', minimum => 1}, glob => {type => 'string'}, reason => $PROPOSAL_REASON},
      required => ['package_id', 'glob', 'reason']
    },
    code => \&tool_cavil_propose_ignore_glob
  );
  $mcp->tool(
    name        => 'cavil_create_snippet',
    description =>
      'Create a new snippet from a line range in a matched file. Use this to capture a larger region than an existing'
      . ' snippet covers, e.g. when an unresolved match is only a fragment in the middle of a full license text. Use'
      . ' cavil_get_file to locate the exact start and end line numbers first. Returns the snippet id, which can then'
      . ' be used with cavil_propose_license_pattern. Identical text is one snippet fleet-wide, so the snippet may'
      . ' already exist with occurrences in other packages',
    input_schema => {
      type       => 'object',
      properties => {
        package_id => {type => 'integer', minimum => 1},
        file_path  => {type => 'string'},
        start_line => {type => 'integer', minimum => 1},
        end_line   => {type => 'integer', minimum => 1}
      },
      required => ['package_id', 'file_path', 'start_line', 'end_line']
    },
    code => \&tool_cavil_create_snippet
  );
  $mcp->tool(
    name        => 'cavil_report_missing_license',
    description =>
      'Report a snippet as a missing license: text that is clearly license-relevant but that you cannot confidently'
      . ' turn into a license pattern yourself, so that a human lawyer can author the real pattern. Use this instead'
      . ' of guessing a pattern when the license cannot be cleanly isolated (e.g. non-standard custom prose, or text'
      . ' whose identity stays unclear even with file context). The snippet is added to the Missing Licenses review'
      . ' queue. The "reason" (Markdown) should clearly explain why this needs human judgement and,'
      . ' whenever possible, recommend the SPDX license identifier you believe applies (e.g. "Looks like a custom'
      . ' variant of BSD-3-Clause; recommend a lawyer confirm BSD-3-Clause"). Do not use this for text that is'
      . ' definitely not a license (use cavil_propose_ignore_snippet) or for clear declarations you can pattern'
      . ' (use cavil_propose_license_pattern)',
    input_schema => {
      type       => 'object',
      properties => {
        package_id => {type => 'integer', minimum => 1},
        snippet_id => {type => 'integer', minimum => 1},
        reason     => $PROPOSAL_REASON
      },
      required => ['package_id', 'snippet_id', 'reason']
    },
    code => \&tool_cavil_report_missing_license
  );
  $mcp->tool(
    name        => 'cavil_search_snippets',
    description =>
      'Query the snippet backlog (the text regions keyword-flagged as possibly license-relevant). Filter by '
      . 'resolution (unresolved = still needs review; reported = already has a missing-license report filed; '
      . 'fold/clear/overlap/covered = auto-resolved; any), optional '
      . 'package_id scope (omit for fleet-wide), closest license, and full-text search. Two shapes via "group": '
      . '"text" (default) aggregates identical snippets and ranks by impact (occurrences / distinct packages) so one '
      . 'pattern or glob clears many - use it to triage the highest-value work; "none" lists individual occurrences '
      . 'with file+line, the verbatim body and the decision context the report trims away: overlaps (curated '
      . 'license matches on/adjacent to the lines, with position), the literal keywords that tripped it, and '
      . 'covered-by (concrete licenses already established in the file/directory); add snippet_id to see one '
      . 'snippet\'s occurrences. Returns snippet_id + package for the '
      . 'cavil_propose_* tools. Read-only; embargoed packages are excluded',
    input_schema => {
      type       => 'object',
      properties => {
        resolution => {
          type        => 'string',
          description =>
            'unresolved (default) | reported (has an open missing-license report, whatever its resolution - reporting an auto-resolved snippet is a valid correction) | fold | clear | overlap | covered | any'
        },
        group => {
          type        => 'string',
          description => 'text (default, impact-ranked distinct snippets) | none (occurrences + detail)'
        },
        order => {type => 'string', description => 'occurrences (default) | packages | risk | recent (group=text)'},
        package_id => {type => 'integer', minimum     => 1, description => 'scope to one package (omit = fleet-wide)'},
        snippet_id => {type => 'integer', minimum     => 1, description => 'only this snippet'},
        license    => {type => 'string',  description => 'filter by the snippet\'s closest license name'},
        search     => {
          type        => 'string',
          description => 'full-text search over snippet bodies only, not the surrounding file text: every word must'
            . ' appear, "quoted phrase" for exact wording'
        },
        limit  => {type => 'integer', minimum => 1, maximum => 100, default => 20},
        offset => {type => 'integer', minimum => 0, default => 0}
      },
      required => []
    },
    code => \&tool_cavil_search_snippets
  );
  $mcp->tool(
    name        => 'cavil_search_patterns',
    description =>
      'Query the curated license patterns - precedent research and pattern maintenance. Give a subject to ask '
      . '"what does Cavil already say about this text?": snippet_id (+ package_id) or text returns the patterns '
      . 'that match inside it plus near-variants of the wording, with a verdict (consensus = one license/risk, '
      . 'conflict = curated patterns disagree, none = no precedent) and dissent (close variants classified '
      . 'differently); pattern_id returns the patterns most similar to that one. Without a subject it lists '
      . 'patterns by filter (license, risk, flag, catch_all, search, min_skip), or runs report=inconsistent_risk '
      . '(licenses whose patterns disagree on risk). Rows carry license, risk, flags, widest $SKIP, match counts '
      . 'and coverage (pattern_cov = share of the pattern\'s wording found in the subject, text_cov = share of '
      . 'the subject it covers). Read-only',
    input_schema => {
      type       => 'object',
      properties => {
        snippet_id => {type => 'integer', minimum     => 1, description => 'subject snippet (requires package_id)'},
        package_id => {type => 'integer', minimum     => 1, description => 'package the snippet belongs to'},
        text       => {type => 'string',  description => 'subject text, e.g. a draft pattern or a file excerpt'},
        pattern_id => {type => 'integer', minimum     => 1, description => 'subject pattern: find similar patterns'},
        report     => {type => 'string',  enum        => ['inconsistent_risk']},
        license    => {type => 'string',  description => 'exact license name'},
        risk       => {type => 'integer', minimum     => 0, maximum => 9},
        flag       =>
          {type => 'string', description => 'patent | trademark | export_restricted | cla | eula | full_license_text'},
        catch_all => {type => 'boolean', description => 'Any .../...Unspecified pseudo-licenses only (or none)'},
        search    => {type => 'string',  description => 'substring of the pattern text'},
        min_skip  => {type => 'integer', minimum     => 1, description => 'widest $SKIPn is at least this'},
        limit     => {type => 'integer', minimum     => 1, maximum     => 100, default => 20},
        offset    => {type => 'integer', minimum     => 0, default     => 0}
      },
      required => []
    },
    code => \&tool_cavil_search_patterns
  );
  $mcp->tool(
    name        => 'cavil_test_pattern',
    description =>
      'Dry-run a draft pattern (or an existing pattern_id) against the snippet corpus before proposing it: how '
      . 'many snippets, occurrences and packages it would match (unresolved = what it would newly resolve), up '
      . 'to 5 samples with file, current resolution and the words each $SKIP swallowed there, and the existing '
      . 'patterns with the most similar wording (duplicates and conflicting classifications). Use it to check a '
      . 'pattern is neither too broad (matches unrelated text) nor too narrow. Counts only snippets that contain '
      . 'the whole pattern, so a pattern longer than the snippets it targets (a whole license body) shows few '
      . 'matches here but matches every file holding the text on re-index. Read-only',
    input_schema => {
      type       => 'object',
      properties => {
        pattern    => {type => 'string',  description => 'draft pattern text ($SKIPn allowed)'},
        pattern_id => {type => 'integer', minimum     => 1, description => 'existing pattern to test instead'},
        package_id => {type => 'integer', minimum     => 1, description => 'only count matches in this package'}
      },
      required => []
    },
    code => \&tool_cavil_test_pattern
  );

  return $mcp->to_action;
}

sub tool_cavil_accept_review ($tool, $args) {
  my $state  = _get_controller($tool)->current_user_can('review_lawyer') ? 'acceptable_by_lawyer' : 'acceptable';
  my $reason = $args->{reason};
  return _decide($tool, $args->{package_id}, $state, $reason ? "AI Assistant: $reason" : 'Reviewed ok', 'accepted');
}

sub tool_cavil_get_open_reviews ($tool, $args) {
  my $c = _get_controller($tool);
  my ($limit, $limit_error) = _bounded_int_arg($args->{limit}, 20, 1, 100, 'limit');
  return $tool->text_result($limit_error, 1) if $limit_error;
  my ($offset, $offset_error) = _bounded_int_arg($args->{offset}, 0, 0, undef, 'offset');
  return $tool->text_result($offset_error, 1) if $offset_error;
  my ($min_priority, $priority_error) = _bounded_int_arg($args->{min_priority}, 1, 1, 10, 'min_priority');
  return $tool->text_result($priority_error, 1) if $priority_error;

  my $without_review_note = $args->{without_review_note} ? 1 : 0;
  my $reviews             = $c->packages->paginate_open_reviews(
    {
      limit         => $limit,
      offset        => $offset,
      priority      => $min_priority,
      in_progress   => 'false',
      not_embargoed => 'true',
      search        => $args->{search} // '',
      notes         => $without_review_note ? 'without' : 'any',
      notes_tag     => REVIEW_TAG
    }
  );

  # No include_lawyer_only: an agent must not learn that lawyer-only notes exist
  my $notes       = $c->notes->relevant_notes($reviews->{page});
  my $recs        = $c->notes->ai_recommendations([map { $_->{id} } @{$reviews->{page}}]);
  my $products    = $c->products->annotations([map { $_->{external_link} } @{$reviews->{page}}]);
  my $next_offset = $reviews->{end} < $reviews->{total} ? $offset + $limit : undef;
  return $c->render_to_string(
    'mcp/open_reviews',
    format              => 'txt',
    reviews             => $reviews->{page},
    notes               => $notes,
    recs                => $recs,
    products            => $products,
    total               => $reviews->{total},
    start               => $reviews->{start},
    end                 => $reviews->{end},
    limit               => $limit,
    offset              => $offset,
    next_offset         => $next_offset,
    min_priority        => $min_priority,
    without_review_note => $without_review_note
  );
}

sub tool_cavil_search_packages ($tool, $args) {
  my $c = _get_controller($tool);
  my ($limit, $limit_error) = _bounded_int_arg($args->{limit}, 25, 1, 100, 'limit');
  return $tool->text_result($limit_error, 1) if $limit_error;
  my ($offset, $offset_error) = _bounded_int_arg($args->{offset}, 0, 0, undef, 'offset');
  return $tool->text_result($offset_error, 1) if $offset_error;

  # Same package search as the web UI and the search API, but never exposes embargoed packages, and obsolete ones only
  # for a cited id
  my $name      = $args->{name};
  my $component = $args->{component};
  my $product   = $args->{product} // '';
  my %common    = (
    search        => '',
    limit         => $limit,
    offset        => $offset,
    not_embargoed => 'true',
    notes         => $args->{without_review_note} ? 'without' : 'any',
    notes_tag     => REVIEW_TAG
  );
  my ($page, $lookup);
  if (length $product) {
    my %off = map { $_ => 'false' } qw(attention unresolved_matches patent trademark export_restricted cla eula);
    $page = $c->packages->paginate_product_reviews($product, {%common, %off, not_obsolete => 'true'});
    $_->{package} = $_->{name} for @{$page->{page}};
  }
  else {
    $lookup = defined $args->{id} ? $c->lookup_reviews($args->{id}, not_embargoed => 1) // [] : undef;
    $page   = $c->packages->paginate_review_search($name,
      {%common, component => $component, lookup => $lookup, not_obsolete => $lookup ? 'false' : 'true'});
  }
  my $links = $lookup ? $c->review_links([map { $_->{id} } @{$page->{page}}]) : {};

  # When searching by component, attach the matching components so a caller sees the exact version shipped
  my @ids        = map { $_->{id} } @{$page->{page}};
  my $components = length($component // '') ? $c->packages->matching_components(\@ids, $component) : {};

  # No include_lawyer_only: an agent must not learn that lawyer-only notes exist
  my $notes = $c->notes->relevant_notes($page->{page});
  my $recs  = $c->notes->ai_recommendations(\@ids);
  my $summary
    = length $product
    && !$offset
    && $page->{total} ? $c->packages->product_ai_summary($product, not_embargoed => 1, not_obsolete => 1) : undef;
  my $next_offset = $page->{end} < $page->{total} ? $offset + $limit : undef;
  return $c->render_to_string(
    'mcp/packages',
    format              => 'txt',
    packages            => $page->{page},
    notes               => $notes,
    recs                => $recs,
    summary             => $summary,
    product             => $product,
    without_review_note => $args->{without_review_note} ? 1 : 0,
    components          => $components,
    total               => $page->{total},
    start               => $page->{start},
    end                 => $page->{end},
    limit               => $limit,
    offset              => $offset,
    next_offset         => $next_offset,
    name                => $name,
    id                  => $args->{id},
    links               => $links,
    component           => $component
  );
}

sub tool_cavil_get_report ($tool, $args) {
  my $id = $args->{package_id};
  my $c  = _get_controller($tool);
  return $tool->text_result('Package not found', 1) unless my $pkg = $c->packages->find($id);
  return $tool->text_result('Package is embargoed and may not be processed with AI', 1) if $pkg->{embargoed};

  # A rebuild of the package is no reason to withhold the report: it is built beside the live one and only
  # replaces it at the very end, so what is served here is always a complete report
  return $tool->text_result('Package is not yet indexed, please try again later', 1) unless $pkg->{indexed};

  my ($url_limit, $ue) = _bounded_int_arg($args->{url_limit}, 10, 0, undef, 'url_limit');
  return $tool->text_result($ue, 1) if $ue;
  my ($email_limit, $ee) = _bounded_int_arg($args->{email_limit}, 10, 0, undef, 'email_limit');
  return $tool->text_result($ee, 1) if $ee;

  my ($components_limit, $ce) = _bounded_int_arg($args->{components_limit}, 50, 0, undef, 'components_limit');
  return $tool->text_result($ce, 1) if $ce;

  my $report = $c->helpers->mcp_report($id,
    {url_limit => $url_limit, email_limit => $email_limit, components_limit => $components_limit});
  return $tool->text_result('No report available', 1) unless defined $report;
  return $tool->text_result($report);
}

sub tool_cavil_search_patterns ($tool, $args) {
  my $c = _get_controller($tool);

  my ($limit, $le) = _bounded_int_arg($args->{limit}, 20, 1, 100, 'limit');
  return $tool->text_result($le, 1) if $le;
  my ($offset, $oe) = _bounded_int_arg($args->{offset}, 0, 0, undef, 'offset');
  return $tool->text_result($oe, 1) if $oe;

  my %opts = (
    limit  => $limit,
    offset => $offset,
    map { $_ => $args->{$_} } grep { defined $args->{$_} } qw(report license risk flag catch_all search min_skip)
  );
  my $subject;
  if (defined $args->{snippet_id}) {
    return $tool->text_result('package_id is required with snippet_id', 1) unless defined $args->{package_id};
    return $tool->text_result('Package not found', 1) unless my $pkg = $c->packages->find($args->{package_id});
    return $tool->text_result('Package is embargoed and may not be processed with AI', 1) if $pkg->{embargoed};
    return $tool->text_result('Snippet not found', 1) unless my $snippet = $c->snippets->find($args->{snippet_id});
    $opts{contained_in} = $snippet->{text};
    $subject = "snippet $args->{snippet_id}";
  }
  elsif (defined $args->{text}) {
    $opts{contained_in} = $args->{text};
    $subject = 'text';
  }
  elsif (defined $args->{pattern_id}) {
    return $tool->text_result('Pattern not found', 1) unless my $pattern = $c->patterns->find($args->{pattern_id});
    $opts{similar_to} = $pattern->{pattern};
    $opts{exclude_id} = $pattern->{id};
    $subject          = "pattern $pattern->{id} ($pattern->{license}, risk $pattern->{risk})";
  }

  my $result = eval { $c->patterns->search(%opts) };
  return $tool->text_result($@ =~ s/\n$//r, 1) unless $result;
  return $c->render_to_string('mcp/patterns', format => 'txt', result => $result, subject => $subject, %opts);
}

sub tool_cavil_test_pattern ($tool, $args) {
  my $c = _get_controller($tool);

  my ($pattern, $exclude);
  if (defined $args->{pattern_id}) {
    return $tool->text_result('Pattern not found', 1) unless my $row = $c->patterns->find($args->{pattern_id});
    ($pattern, $exclude) = ($row->{pattern}, $row->{id});
  }
  $pattern //= $args->{pattern};
  return $tool->text_result('pattern or pattern_id is required', 1) unless defined $pattern && $pattern =~ /\S/;
  if (defined $args->{package_id}) {
    return $tool->text_result('Package not found', 1) unless my $pkg = $c->packages->find($args->{package_id});
    return $tool->text_result('Package is embargoed and may not be processed with AI', 1) if $pkg->{embargoed};
  }

  my $impact = $c->patterns->test_pattern($pattern, package_id => $args->{package_id});
  return $tool->text_result($impact->{error}, 1) if $impact->{error};
  my $similar
    = $c->patterns->search(similar_to => $pattern, limit => 5, defined $exclude ? (exclude_id => $exclude) : ());
  return $c->render_to_string('mcp/pattern_test', format => 'txt', impact => $impact, similar => $similar->{rows});
}

sub tool_cavil_search_snippets ($tool, $args) {
  my $c = _get_controller($tool);

  my ($limit, $le) = _bounded_int_arg($args->{limit}, 20, 1, 100, 'limit');
  return $tool->text_result($le, 1) if $le;
  my ($offset, $oe) = _bounded_int_arg($args->{offset}, 0, 0, undef, 'offset');
  return $tool->text_result($oe, 1) if $oe;

  my $resolution = $args->{resolution} // 'unresolved';
  return $tool->text_result('resolution must be one of: unresolved, reported, fold, clear, overlap, covered, any', 1)
    unless $resolution =~ /^(?:unresolved|reported|fold|clear|overlap|covered|any)$/;
  my $group = ($args->{group} // 'text') eq 'none' ? 'none' : 'text';
  my $order = $args->{order} // 'occurrences';
  return $tool->text_result('order must be one of: occurrences, packages, risk, recent', 1)
    unless $order =~ /^(?:occurrences|packages|risk|recent)$/;

  my $package_id;
  if (defined $args->{package_id}) {
    my ($pid, $pe) = _bounded_int_arg($args->{package_id}, 0, 1, undef, 'package_id');
    return $tool->text_result($pe, 1) if $pe;
    $package_id = $pid;
    return $tool->text_result('Package not found', 1) unless my $pkg = $c->packages->find($package_id);
    return $tool->text_result('Package is embargoed and may not be processed with AI', 1) if $pkg->{embargoed};
  }

  my $result = $c->snippets->snippet_search(
    {
      resolution => $resolution,
      group      => $group,
      order      => $order,
      limit      => $limit,
      offset     => $offset,
      package_id => $package_id,
      snippet_id => $args->{snippet_id},
      license    => $args->{license},
      search     => $args->{search},
      timeout    => SNIPPET_SEARCH_TIMEOUT
    }
  );
  return $tool->text_result($result->{error}, 1) if $result->{error};

  return $c->render_to_string(
    'mcp/snippets',
    format     => 'txt',
    group      => $result->{group},
    resolution => $resolution,
    order      => $order,
    package_id => $package_id,
    snippet_id => $args->{snippet_id},
    license    => $args->{license},
    search     => $args->{search},
    limit      => $result->{limit},
    offset     => $result->{offset},
    has_more   => $result->{has_more},
    snippets   => $result->{snippets}
  );
}

sub tool_cavil_get_file ($tool, $args) {
  my $id         = $args->{package_id};
  my $start_line = $args->{start_line} // 1;
  my $end_line   = $args->{end_line}   // 100;
  my $c          = _get_controller($tool);
  return $tool->text_result('Package not found', 1) unless my $pkg = $c->packages->find($id);
  return $tool->text_result('Package is embargoed and may not be processed with AI', 1) if $pkg->{embargoed};

  my $base = _unpacked($c, $pkg);
  my $path = _package_name($base, $args->{file_path} =~ s,/$,,r);
  return $tool->text_result('Invalid file path', 1) if $path =~ qr/\.\./;
  my $file = $base->child($path);
  return $tool->text_result('Maximum line range exceeded',     1) if ($end_line - $start_line) > 1000;
  return $tool->text_result('Invalid line range',              1) if $start_line > $end_line;
  return $tool->text_result('File not found',                  1) unless -e $file && in_package_tree($base, $file);
  return $tool->text_result('Path is a directory, not a file', 1) if -d $file;

  return $tool->text_result(read_lines($file, $start_line, $end_line, 1));
}

sub tool_cavil_list_files ($tool, $args) {
  my $id   = $args->{package_id};
  my $glob = $args->{file_glob} // '*';
  my $c    = _get_controller($tool);
  return $tool->text_result('Package not found', 1) unless my $pkg = $c->packages->find($id);
  return $tool->text_result('Package is embargoed and may not be processed with AI', 1) if $pkg->{embargoed};

  my $regex = file_glob($glob);
  my $dir   = checkout_path($c->app->config->{checkout_dir}, $pkg->{name}, $pkg->{checkout_dir});

  # The unpack manifest, never a walk of the tree: stat-ing all files of a big checkout takes minutes on a cold cache
  return $tool->text_result('Package is not yet unpacked', 1) unless -f $dir->child('.postprocessed.json');
  my @files = map { decode_name($_) } grep {/$regex/} @{Cavil::Checkout->new($dir)->listed_names};
  return $tool->text_result('No files found', 1) unless @files;
  return $tool->text_result(join("\n", @files)) if @files <= 1000;
  return $tool->text_result(
    join("\n",
      "@{[scalar @files]} files match, showing the first 1000; narrow file_glob for the rest",
      @files[0 .. 999])
  );
}

sub tool_cavil_create_note ($tool, $args) {
  my $id   = $args->{package_id};
  my $body = $args->{body};
  my $c    = _get_controller($tool);
  return $tool->text_result('Package not found', 1) unless my $pkg = $c->packages->find($id);
  return $tool->text_result('Package is embargoed and may not be processed with AI', 1) if $pkg->{embargoed};
  return $tool->text_result('Note body is required', 1) unless defined $body && length $body;
  return $tool->text_result('Note body is too long', 1) if length($body) > NOTE_BODY_MAX_LENGTH;

  my @spec = defined $args->{verdict} ? (REVIEW_TAG, "verdict:$args->{verdict}") : ();
  push @spec, map {"issue:$_"} ref $args->{issues} eq 'ARRAY' ? @{$args->{issues}} : ();
  my $raw = $args->{tags} // [];
  $raw = [@$raw, @spec] if ref $raw eq 'ARRAY';
  my ($tags, $tag_error) = validate_note_tags($raw, 1);
  return $tool->text_result($tag_error, 1) if $tag_error;

  # Server-enforced idempotency guard: if a note carrying skip_if_existing_tag
  # already applies to this report (written on it, or on another review with an
  # identical license report), skip the write. Returned as a non-error so the
  # caller treats it as "already done" rather than retrying into a duplicate.
  my $include_lawyer_only = $c->current_user_can('curate') ? 1 : 0;
  my $gate                = $args->{skip_if_existing_tag};
  if (defined $gate && length $gate) {
    my $existing = $c->notes->relevant_tagged_note($pkg->{name}, $id, $pkg->{checksum}, $gate,
      include_lawyer_only => $include_lawyer_only);
    return $tool->text_result(
      "Skipped: package already has an up-to-date '$gate' note (#$existing) for this report's current license findings."
        . ' No new note was created.')
      if $existing;
  }

  my $author = $c->users->find(login => $c->current_user);
  return $tool->text_result('Unknown user', 1) unless $author;

  my $note = $c->notes->add($id, $pkg->{name}, $author->{id}, $body, 0, 1, $tags);
  return $tool->text_result("Note #$note->{id} has been successfully created");
}

sub tool_cavil_get_notes ($tool, $args) {
  my $id  = $args->{package_id};
  my $c   = _get_controller($tool);
  my $pkg = {};
  if (defined $id) {
    return $tool->text_result('Package not found', 1) unless $pkg = $c->packages->find($id);
    return $tool->text_result('Package is embargoed and may not be processed with AI', 1) if $pkg->{embargoed};
  }
  elsif ($args->{relevant_only}) { return $tool->text_result('relevant_only requires package_id', 1) }

  my ($limit, $limit_error) = _bounded_int_arg($args->{limit}, 20, 1, 100, 'limit');
  return $tool->text_result($limit_error, 1) if $limit_error;
  my ($offset, $offset_error) = _bounded_int_arg($args->{offset}, 0, 0, undef, 'offset');
  return $tool->text_result($offset_error, 1) if $offset_error;
  my ($tags, $tag_error) = validate_tags($args->{tags});
  return $tool->text_result($tag_error, 1) if $tag_error;
  my $relevant_only = $args->{relevant_only} ? 1 : 0;

  my $include_lawyer_only = $c->current_user_can('curate') ? 1 : 0;
  my $page                = $c->notes->paginate_for_package(
    $pkg->{name},
    limit               => $limit,
    offset              => $offset,
    tags                => $tags,
    include_lawyer_only => $include_lawyer_only,
    relevant_only       => $relevant_only,
    package_id          => $id,
    checksum            => $pkg->{checksum}
  );
  my $next_offset = $page->{end} < $page->{total} ? $offset + $limit : undef;

  return $c->render_to_string(
    'mcp/notes',
    format             => 'txt',
    notes              => $page->{page},
    total              => $page->{total},
    start              => $page->{start},
    end                => $page->{end},
    limit              => $limit,
    offset             => $offset,
    next_offset        => $next_offset,
    tags               => $tags,
    relevant_only      => $relevant_only,
    current_package_id => $id,
    current_checksum   => $pkg->{checksum},
    current_name       => $pkg->{name}
  );
}

sub tool_cavil_propose_ignore_snippet ($tool, $args) {
  my $package_id = $args->{package_id};
  my $snippet_id = $args->{snippet_id};
  my $reason     = $args->{reason};
  my $c          = _get_controller($tool);
  return $tool->text_result('Package not found', 1) unless my $pkg = $c->packages->find($package_id);
  return $tool->text_result('Package is embargoed and may not be processed with AI', 1) if $pkg->{embargoed};
  return $tool->text_result('Snippet not found', 1) unless my $snippet = $c->snippets->with_context($snippet_id);

  my $user_id = $c->users->id_for_login($c->current_user);
  my $result  = $c->patterns->propose_ignore(
    snippet              => $snippet_id,
    hash                 => $snippet->{hash},
    from                 => $pkg->{name},
    pattern              => $snippet->{text},
    highlighted_keywords => [sort keys %{$snippet->{keywords}}],
    highlighted_licenses => [sort keys %{$snippet->{matches}}],
    package              => $pkg->{id},
    owner                => $user_id,
    ai_assisted          => 1,
    reason               => "AI Assistant: $reason"
  );

  return $tool->text_result('Conflicting ignore pattern already exists',          1) if $result->{conflict};
  return $tool->text_result('Conflicting ignore pattern proposal already exists', 1) if $result->{proposal_conflict};

  return 'Proposal to ignore snippet has been successfully submitted';
}

sub tool_cavil_report_missing_license ($tool, $args) {
  my $package_id = $args->{package_id};
  my $snippet_id = $args->{snippet_id};
  my $reason     = $args->{reason};
  my $c          = _get_controller($tool);
  return $tool->text_result('Package not found', 1) unless my $pkg = $c->packages->find($package_id);
  return $tool->text_result('Package is embargoed and may not be processed with AI', 1) if $pkg->{embargoed};
  return $tool->text_result('Snippet not found', 1) unless my $snippet = $c->snippets->with_context($snippet_id);

  my $user_id = $c->users->id_for_login($c->current_user);
  my $result  = $c->patterns->propose_missing(
    snippet              => $snippet_id,
    hash                 => $snippet->{hash},
    from                 => $pkg->{name},
    pattern              => $snippet->{text},
    highlighted_keywords => [sort keys %{$snippet->{keywords}}],
    highlighted_licenses => [sort keys %{$snippet->{matches}}],
    package              => $pkg->{id},
    owner                => $user_id,
    ai_assisted          => 1,
    reason               => "AI Assistant: $reason"
  );

  return $tool->text_result('Conflicting license pattern already exists', 1) if $result->{conflict};
  return $tool->text_result('A missing license report already exists',    1) if $result->{proposal_conflict};

  return 'Missing license has been successfully reported';
}

sub tool_cavil_propose_license_pattern ($tool, $args) {
  my $package_id = $args->{package_id};
  my $snippet_id = $args->{snippet_id};
  my $pattern    = $args->{pattern};
  my $license    = $args->{license};
  my $reason     = $args->{reason};
  my $c          = _get_controller($tool);
  return $tool->text_result('Package not found', 1) unless my $pkg = $c->packages->find($package_id);
  return $tool->text_result('Package is embargoed and may not be processed with AI', 1) if $pkg->{embargoed};
  return $tool->text_result('Snippet not found', 1) unless my $snippet = $c->snippets->with_context($snippet_id);

  return $tool->text_result('License pattern does not match the original snippet', 1)
    unless pattern_matches($pattern, $snippet->{text});
  return $tool->text_result('License pattern contains redundant $SKIP at beginning or end', 1)
    if pattern_contains_redundant_skip($pattern);

  my $evidence = _pattern_evidence($c, $pattern, $snippet->{text});
  my $impact   = $evidence->{impact};

  # A capped or timed-out dry run only gives a lower bound, so it cannot prove the pattern is narrow
  my $reach
    = $impact->{error}  ? "could not be measured ($impact->{error})"
    : $impact->{capped} ? "is at least $impact->{other_packages} other packages (dry run capped, true reach unknown)"
    : $impact->{other_packages} > BROAD_PATTERN_PACKAGES ? "is $impact->{other_packages} other packages"
    :                                                      undef;
  return $tool->text_result(
    "Pattern reach $reach, limit @{[BROAD_PATTERN_PACKAGES]}."
      . ' Check it with cavil_test_pattern and narrow it, or call again with "broad_ok" and explain in the reason'
      . ' why it should match that widely',
    1
  ) if $reach && !$args->{broad_ok};

  my $matches = $c->patterns->closest_licenses($license);
  my $match   = $matches->{exact};

  # Args shared by both proposal shapes; only the license/risk/flags source and the target method differ.
  my %common = (
    snippet              => $snippet_id,
    pattern              => $pattern,
    highlighted_keywords => [],
    highlighted_licenses => [],
    edited               => 1,
    package              => $package_id,
    owner                => $c->users->id_for_login($c->current_user),
    ai_assisted          => 1,
    reason               => "AI Assistant: $reason",
    evidence             => $evidence,
    family               => $args->{family}
  );

  my ($result, $success);
  if ($match) {

    # Known license: add another pattern to it, inheriting risk/flags from an existing risk level (admin
    # Change Proposals page). Catch-alls span several levels, and guessing one could file proprietary terms
    # at risk 1, so with more than one level the caller has to choose.
    my $risks   = $c->patterns->license_risks($match->{license});
    my $wanted  = $args->{risk};
    my ($level) = defined $wanted ? grep { $_->{risk} == $wanted } @$risks : @$risks == 1 ? @$risks : ();
    unless ($level) {
      my $intro
        = defined $wanted
        ? qq{License "$match->{license}" has no patterns at risk $wanted; call again with "risk" set to one of}
        . ' its existing levels:'
        : qq{License "$match->{license}" has patterns at several risk levels; call again with "risk" set to the}
        . ' level whose examples are legally closest to this text:';
      my $list = join "\n", map {
        my $example = $_->{example} =~ s/\s+/ /gr;
        $example = substr($example, 0, 117) . '...' if length $example > 120;
        sprintf '* risk %d (%d patterns), e.g. "%s"', $_->{risk}, $_->{patterns}, $example
      } @$risks;
      return $tool->text_result("$intro\n$list", 1);
    }

    if (my $error = _precedent_error($evidence->{precedent}, $match->{license}, $level->{risk})) {
      return $tool->text_result($error, 1);
    }
    $result = $c->patterns->propose_create(
      %common,
      license => $match->{license},
      risk    => $level->{risk},

      # Facts about the license, inherited. Not full_license_text: a snippet is not the license in full
      # because it resembles one that is.
      (map { $_ => $level->{$_} } @LICENSE_FLAGS)
    );
    $success = qq{Proposal for new license pattern has been successfully submitted (license "$match->{license}",}
      . " risk $level->{risk})";
  }
  else {

    # Unknown license. With an explicit researched risk this is a request to introduce a NEW license (it
    # goes to the lawyers' Missing Licenses page to ratify); without one we cannot classify it, so fall
    # back to listing the closest known licenses.
    # A "LicenseRef-*" name would pass as a valid SPDX id (patterns --inherit-spdx), the SBOM derives it itself
    return $tool->text_result(
      'Name a new license in plain words (e.g. "Broadcom Standard Terms"), not as a "LicenseRef-*" identifier.'
        . ' Cavil derives the SBOM reference itself.',
      1
    ) if $license =~ /LicenseRef-/i;
    my $risk = $args->{risk};
    unless (defined $risk && $risk =~ /^[1-8]$/) {
      my $intro = 'License expression is not in the list of known licenses. To introduce it as a new license,'
        . ' call again with an integer "risk" (1-8, 8 = Unrated when you cannot place it).';
      my $closest = $matches->{closest};
      return $tool->text_result($intro, 1) unless @$closest;
      my $closest_list
        = join("\n", map { sprintf('* %s (%d%% match)', $_->{license}, int($_->{score} * 100 + 0.5)) } @$closest);
      return $tool->text_result("$intro Closest existing matches:\n$closest_list", 1);
    }

    if (my $error = _precedent_error($evidence->{precedent}, $license, $risk)) { return $tool->text_result($error, 1) }

    # Only the license-level flags the tool accepts; asserting that a text is a complete license is a
    # curator's call, not an assistant's
    $result = $c->patterns->propose_new_license(
      %common,
      license => $license,
      risk    => $risk,
      (map { $_ => $args->{$_} ? 1 : 0 } @LICENSE_FLAGS)
    );
    $success = qq{Proposal to introduce new license "$license" (risk $risk) has been successfully submitted};
  }

  return $tool->text_result($result->{error},                                      1) if $result->{error};
  return $tool->text_result('Conflicting license pattern already exists',          1) if $result->{conflict};
  return $tool->text_result('Conflicting license pattern proposal already exists', 1) if $result->{proposal_conflict};

  return $success;
}

sub tool_cavil_propose_ignore_glob ($tool, $args) {
  my $package_id = $args->{package_id};
  my $glob       = $args->{glob};
  my $reason     = $args->{reason};
  my $c          = _get_controller($tool);
  return $tool->text_result('Package not found', 1) unless my $pkg = $c->packages->find($package_id);
  return $tool->text_result('Package is embargoed and may not be processed with AI', 1) if $pkg->{embargoed};
  return $tool->text_result('Glob is required', 1) unless defined $glob && length $glob;
  return $tool->text_result('Glob does not match any files in the package report', 1)
    unless $c->packages->glob_matches_report_files($pkg->{id}, $glob);

  my $user_id = $c->users->id_for_login($c->current_user);
  my $result  = $c->patterns->propose_glob(
    glob        => $glob,
    from        => $pkg->{name},
    package     => $pkg->{id},
    owner       => $user_id,
    ai_assisted => 1,
    reason      => "AI Assistant: $reason"
  );

  return $tool->text_result('Conflicting ignore glob already exists',          1) if $result->{conflict};
  return $tool->text_result('Conflicting ignore glob proposal already exists', 1) if $result->{proposal_conflict};

  return 'Proposal to ignore glob has been successfully submitted';
}

sub tool_cavil_create_snippet ($tool, $args) {
  my $id         = $args->{package_id};
  my $start_line = $args->{start_line};
  my $end_line   = $args->{end_line};
  my $c          = _get_controller($tool);
  return $tool->text_result('Package not found', 1) unless my $pkg = $c->packages->find($id);
  return $tool->text_result('Package is embargoed and may not be processed with AI', 1) if $pkg->{embargoed};

  return $tool->text_result('Invalid line range',          1) if $start_line > $end_line;
  return $tool->text_result('Maximum line range exceeded', 1) if ($end_line - $start_line) > 1000;

  # Indexing records a file only once something matched in it, so a file with nothing matched has no row
  # yet; one is created on demand, and what has to exist is the file in the unpacked checkout
  my $path = _package_name(_unpacked($c, $pkg), $args->{file_path});
  return $tool->text_result('File not found in package', 1)
    unless defined(my $snippet_id = $c->snippets->from_file_path($id, $path, $start_line, $end_line));

  my $snippet = $c->snippets->find($snippet_id);
  my $counts  = $c->snippets->occurrences($snippet_id);
  return "Snippet $snippet_id created:\n\n$snippet->{text}" if $counts->{occurrences} <= 1;
  return "Snippet $snippet_id already existed ($counts->{occurrences} occurrences in $counts->{packages} packages),"
    . " check its precedent with cavil_search_patterns before proposing:\n\n$snippet->{text}";
}

sub tool_cavil_reject_review ($tool, $args) {
  return _decide($tool, $args->{package_id}, 'unacceptable', "AI Assistant: $args->{reason}", 'rejected');
}

sub _decide ($tool, $id, $state, $result, $outcome) {
  my $c    = _get_controller($tool);
  my $pkgs = $c->packages;
  return $tool->text_result('Package not found', 1) unless my $pkg = $pkgs->find($id);
  return $tool->text_result('Package is embargoed and may not be processed with AI',      1) if $pkg->{embargoed};
  return $tool->text_result('Package has already been reviewed',                          1) if $pkg->{state} ne 'new';
  return $tool->text_result('Limitations apply to this package, it needs a human review', 1)
    if @{$c->notes->limitations($pkg->{name})};

  my $review = {
    id               => $id,
    result           => $result,
    reviewing_user   => $c->users->id_for_login($c->current_user),
    state            => $state,
    review_timestamp => 1,
    ai_assisted      => 1
  };
  return $tool->text_result('Package has already been reviewed', 1) unless $pkgs->update($review, {state => 'new'});

  return "Review has been successfully $outcome";
}

sub _filter_tools ($server, $tools, $context) {
  my $c      = $context->{controller};
  my %scopes = map { $_ => 1 } @{$c->current_user_scopes};
  my %caps   = map { $_ => 1 } @{capabilities_for(@{$c->current_user_roles})};

  my $filtered = [];
  for my $tool (@$tools) {
    my $name = $tool->name;
    if ($WRITE_ACCESS_TOOLS->{$name}) {
      next unless $scopes{'cavil:write'};
    }
    if (my $cap = $WRITE_TOOL_CAPABILITIES->{$name}) {
      next unless $scopes{'cavil:write'} && $caps{$cap};
    }
    if ($FINALIZE_REVIEW_TOOLS->{$name}) {
      next unless $scopes{'cavil:reviews.finalize'};
    }
    push @$filtered, $tool;
  }

  @$tools = @$filtered;
}

# Facts the reviewer would otherwise have to research: which words each $SKIP swallowed in this snippet, what
# curated patterns say about the exact text the pattern covers, and how far the pattern reaches in the corpus
sub _unpacked ($c, $pkg) {
  checkout_path($c->app->config->{checkout_dir}, $pkg->{name}, $pkg->{checkout_dir}, '.unpacked');
}

sub _package_name ($base, $name) {
  my @spellings = name_spellings($name);
  return (grep { -e $base->child($_) } @spellings)[0] // $spellings[0];
}

sub _pattern_evidence ($c, $pattern, $text) {
  my $patterns  = $c->patterns;
  my $alignment = $patterns->align($pattern, $text) // {lines => [], text => $text, skips => []};
  my $precedent = $patterns->search(contained_in => $alignment->{text}, limit => 5);
  my $impact    = $patterns->test_pattern($pattern);

  # The proposal's own snippet is always one package, so breadth is what lies beyond it
  $impact->{other_packages} = max(0, ($impact->{packages} // 0) - 1);
  return {
    alignment => $alignment,
    precedent => {
      verdict => $precedent->{verdict},
      rows    => [
        map {
          { %$_{qw(id license risk contained pattern_cov text_cov)} }
        } @{$precedent->{rows}}
      ]
    },
    impact => $impact
  };
}

# Precedent wins: curated patterns classifying the same wording decide, disagreement goes to a reviewer
sub _precedent_error ($precedent, $license, $risk) {
  my $verdict = $precedent->{verdict};
  my $sides = join '; ', map {"$_->{license} risk $_->{risk} (#@{[join ', #', @{$_->{ids}}]})"} @{$verdict->{classes}};
  if ($verdict->{status} eq 'conflict') {
    return "Curated patterns already classify this wording inconsistently: $sides. Do not add to either side;"
      . ' leave the snippet open and report the conflict for a reviewer';
  }
  return undef unless $verdict->{status} eq 'consensus';
  my $class = $verdict->{classes}[0];
  return undef if $class->{license} eq $license && $class->{risk} == $risk;
  return "Curated patterns already classify this wording as $sides. File it with the same license and risk, or"
    . ' leave the snippet open and argue for reclassifying those patterns';
}

sub _bounded_int_arg ($value, $default, $min, $max, $name) {
  return ($default, undef) unless defined $value;
  my $range = defined $max ? "between $min and $max" : "greater than or equal to $min";
  return (undef, "$name must be an integer $range") unless "$value" =~ /^\d+$/;
  my $int = int $value;
  return (undef, "$name must be an integer $range") if $int < $min || (defined $max && $int > $max);
  return ($int,  undef);
}

sub _get_controller ($tool) { $tool->context->{controller} }

1;
