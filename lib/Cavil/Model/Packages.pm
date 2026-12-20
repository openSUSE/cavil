# SPDX-FileCopyrightText: SUSE LLC
# SPDX-License-Identifier: GPL-2.0-or-later

package Cavil::Model::Packages;
use Mojo::Base -base, -signatures;

use Cavil::Model::AuditLog qw(audit_event);
use Cavil::Model::Notes    qw(REVIEW_VERDICTS recommendation_sql relevance_predicate review_issue_names review_issues);
use Cavil::Model::Settings;
use Cavil::Util qw(checkout_path external_link_data file_glob incoming_priority lookup_tokens md5_file paginate),
  qw(family_of package_family parse_list_filter parse_lookup FAMILY_OF),
  qw(PRIORITY_INCOMING PRIORITY_SWEEP PRIORITY_UPKEEP), qw(PRIORITY_WAITING @LICENSE_FLAGS);
use IO::Uncompress::Gunzip;
use List::Util qw(max);
use Mojo::File qw(path);
use Mojo::JSON qw(false to_json true);
use Mojo::Util qw(dumper encode md5_sum scope_guard);

has [qw(checkout_dir classifier log minion pg)];

use constant STATE_GROUPS =>
  {new => ['new'], accepted => ['acceptable', 'acceptable_by_lawyer'], rejected => ['unacceptable']};

# Adding a derived format is an entry here plus its generator; the job, the polled state, the routes and
# the report UI all read this list. "gzip" is per entry because a format can be an archive served as it
# lies. The ".report.<key>" file name is not cosmetic: Cavil::Util::is_internal_name keeps files named so out of the
# unpacked tree and out of the indexer, so a format named anything else gets indexed as package content. A "stamp" names
# the method fingerprinting what the document was built from, taken when its build starts and recorded in the gzip
# header; a document whose stamp no longer matches counts as missing. That is what lets documents be built without
# holding the package: a report promoted in the middle of a build leaves a document nobody is ever handed.
use constant DOCUMENTS => [
  {
    key   => 'spdx',
    file  => '.report.spdx.json.gz',
    name  => 'spdx.json',
    label => 'SBOM (spdx.json)',
    type  => 'application/json',
    gzip  => 1,
    stamp => 'report_stamp'
  },
  {
    key   => 'notice',
    file  => '.report.notice.txt.gz',
    name  => 'NOTICE.txt',
    label => 'Notice (txt)',
    type  => 'text/plain',
    gzip  => 1,
    stamp => 'report_stamp'
  },
  {
    key   => 'dep5',
    file  => '.report.dep5.txt.gz',
    name  => 'copyright',
    label => 'DEP-5 (txt)',
    type  => 'text/plain',
    gzip  => 1,
    stamp => 'report_stamp'
  },
  {
    key   => 'dossier',
    file  => '.report.dossier.md.gz',
    name  => 'dossier.md',
    label => 'Dossier (md)',
    type  => 'text/markdown',
    gzip  => 1,
    stamp => 'dossier_stamp'
  }
];

sub document ($self, $key) {
  my ($doc) = grep { $_->{key} eq $key } @{DOCUMENTS()};
  return $doc;
}

sub document_path ($self, $id, $key) {
  return undef unless my $doc = $self->document($key);
  return $self->pkg_checkout_dir($id)->child($doc->{file});
}

# The size a download produces, not the size on disk: a gzipped document is served compressed, and gzip
# records the decompressed size in its last four bytes, so this costs a seek rather than a decompression.
sub _size ($doc, $path) {
  return undef unless my $compressed = -s $path;
  return $compressed unless $doc->{gzip};

  # ISIZE is the uncompressed size modulo 2^32, so it is only the answer while the report cannot have been
  # bigger than that. JSON gzips by roughly ten to one, leaving this bound with room to spare; above it we
  # would rather say nothing than name a size that has silently wrapped
  return undef if $compressed > 256 * 1024 * 1024;

  open my $fh, '<:raw', $path or return undef;
  seek $fh, -4, 2 or return undef;
  read($fh, my $isize, 4) == 4 or return undef;
  return unpack 'V', $isize;
}

# Everything the dossier quotes besides the report, as whole rows so a new column is covered without
# anybody remembering it. Only columns that change while nothing the dossier shows does are left out; one forgotten
# here costs a needless rebuild, never a stale dossier. (Not the package summary: it reports the documents' own state.)
sub dossier_stamp ($self, $pkg, $memo = {}) {
  my $rows = $self->pg->db->query(
    "SELECT md5(concat_ws('|',
       (SELECT (to_jsonb(p) - 'processing_job' - 'index_stage' - 'reindex_requested' - 'reindex_priority' - 'cleaned'
          - 'sbom_version' - 'family')::text FROM bot_packages p WHERE id = \$1),
       COALESCE((SELECT string_agg(to_jsonb(r)::text, ',' ORDER BY r.id) FROM bot_requests r WHERE package = \$1), ''),
       COALESCE((SELECT string_agg(to_jsonb(pp)::text, ',' ORDER BY pp.product) FROM bot_package_products pp
          WHERE package = \$1), ''),
       COALESCE((SELECT string_agg(to_jsonb(n)::text, ',' ORDER BY n.id) FROM package_notes n
          WHERE n.family = (SELECT family FROM bot_packages WHERE id = \$1)), '')))", $pkg->{id}
  )->array->[0];
  return md5_sum(encode('UTF-8', to_json([$rows, $self->review_history($pkg), $self->report_stamp($pkg, $memo)])));
}

sub has_document ($self, $id, $key) {
  my $doc  = $self->document($key);
  my $path = $self->document_path($id, $key);
  return -f $path && $self->_fresh($doc, $path, $self->find($id));
}

# Every registered document of a package row, built on its own, each ready or not
sub document_status ($self, $pkg) {
  my $dir = checkout_path($self->checkout_dir, $pkg->{name}, $pkg->{checkout_dir});
  my %memo;
  return [
    map {
      my $path  = $dir->child($_->{file});
      my $ready = -f $path && $self->_fresh($_, $path, $pkg, \%memo);
      {
        key   => $_->{key},
        name  => "$pkg->{id}.$_->{name}",
        label => $_->{label},
        ready => $ready ? 1                : 0,
        size  => $ready ? _size($_, $path) : undef
      }
    } @{DOCUMENTS()}
  ];
}

# The report a document was built from, as stored: every rebuild and re-analyze writes it anew. Its JSON is not
# serialised in a stable key order, so a re-analyze that changed nothing still makes the documents count as missing,
# a rebuild on the next request rather than evidence nobody can tell is outdated. The memo lets one status check hash
# a multi-megabyte report once for all of its documents.
sub report_stamp ($self, $pkg, $memo = {}) {
  return $memo->{report} //= do {
    my $row
      = $self->pg->db->query("SELECT md5(concat_ws('|', ldig_report, annotations)) FROM bot_reports WHERE package = ?",
      $pkg->{id})->array;
    $row ? $row->[0] // '' : '';
  };
}

sub _fresh ($self, $doc, $path, $pkg, $memo = {}) {
  return 1 unless my $stamp = $doc->{stamp};
  my $gz = IO::Uncompress::Gunzip->new("$path") or return 0;
  return ($gz->getHeaderInfo->{Comment} // '') eq $self->$stamp($pkg, $memo);
}

sub add ($self, %args) {

  my $db     = $self->pg->db;
  my $source = {
    api_url => $args{api_url},
    project => $args{project},
    package => $args{package},
    srcmd5  => $args{srcmd5},
    type    => $args{type} // 'obs'
  };
  my $source_id = $db->insert('bot_sources', $source, {returning => 'id'})->hash->{id};

  my $pkg = {
    name            => $args{name},
    family          => package_family($args{name}, Cavil::Model::Settings::separate_in($db)),
    checkout_dir    => $args{checkout_dir},
    created         => $args{created} || scalar localtime,
    source          => $source_id,
    requesting_user => $args{requesting_user},
    priority        => $args{priority},
    state           => 'new',
    embargoed       => $args{embargoed} ? 1 : 0,
    ephemeral       => $args{ephemeral} ? 1 : 0
  };
  return $db->insert('bot_packages', $pkg, {returning => 'id'})->hash->{id};
}

# Store and verify the archive before creating its row to prevent incomplete sources.
sub store_upload ($self, $upload, $opts) {
  my $file = $upload->asset->to_file;

  my $sum = md5_file($file->path);
  die {checksum_mismatch => 1} if defined $opts->{checksum} && lc($opts->{checksum}) ne $sum;

  # Identical uploads make client retries idempotent.
  my $name = $opts->{name};
  if (my $existing = $self->find_by_name_and_md5($name, $sum)) { return ($self->find($existing->{id}), 1) }

  my $dir = checkout_path($self->checkout_dir, $name, $sum);
  eval { $dir->make_path; $file->move_to($dir->child(path($upload->filename)->basename)) };
  if ($@) {
    $dir->remove_tree;
    die $@;
  }

  my $id = $self->add(
    name            => $name,
    checkout_dir    => $sum,
    api_url         => '',
    requesting_user => $opts->{requesting_user},
    project         => '',
    priority        => $opts->{priority},
    package         => $name,
    srcmd5          => $sum,
    ephemeral       => $opts->{ephemeral}
  );
  $self->update({id => $id, external_link => $opts->{external_link}});
  my $obj = $self->find($id);
  $self->imported($id);

  # Ephemeral one-off uploads run a whole band below normal incoming, so even a burst of them yields to
  # real reviews.
  my $priority = incoming_priority($opts->{priority});
  $priority -= PRIORITY_INCOMING - PRIORITY_UPKEEP if $opts->{ephemeral};
  $self->unpack($id, $priority);

  return ($obj, 0);
}

sub actions ($self, $link, $id) {

  # Requests with multiple actions are an OBS thing
  return [] if !$link || !($link =~ /^obs#/ || $link =~ /^ibs#/);

  return $self->pg->db->query(
    "select p.id from bot_packages p
     where (external_link = \$1
         or exists (select 1 from bot_requests where package = p.id and external_link = \$1 and removed is null))
       and p.id != \$2
     order by p.id desc", $link, $id
  )->arrays->flatten->to_array;
}

sub all ($self) { $self->pg->db->select('bot_packages')->hashes }

# A plain re-analyze (no generation) touches no files and rewrites nothing but the report row, so the
# default priority is above every band in Cavil::Util, clear of even the highest a build can climb to: it
# is a few seconds of work standing between a reviewer and a corrected report, and making it wait for the
# queue would cost far more than it saves. The analyze that ends a build passes its own priority instead
# and stays in the build's band.
sub analyze ($self, $id, $priority = 100, $parents = [], $generation = 0) {

  # Without a generation this is a plain re-analyze of the live report, which deduplicates like any other
  # per-package job
  return $self->_enqueue('analyze', $id, $priority, $parents) unless $generation;

  # An analyze that promotes a build must never be deduplicated away against a plain re-analyze that
  # happens to be queued: the build's rows only become the live report when this exact job runs, so
  # dropping it would strand the generation and leave the package claimed by a build that never promotes
  my $pkg = $self->find($id);
  return $self->minion->enqueue(
    analyze => [$id, $generation] => {
      parents  => $parents,
      priority => $priority,
      notes    => {external_link => $pkg->{external_link}, package => $pkg->{name}, "pkg_$id" => 1}
    }
  );
}

# Looser settings only reach the reviews waiting for a decision through their next auto review. A review below the old
# threshold is still waiting for another reason, so only the newly covered risks need it.
sub analyze_held ($self, $old, $new) {
  my %old_names = map  { $_ => 1 } @{$old->{acceptable_packages}};
  my @names     = grep { !$old_names{$_} } @{$new->{acceptable_packages}};
  my @ranges;
  push @ranges, [$old->{auto_accept_risk}, $new->{auto_accept_risk}]
    if $new->{auto_accept_risk} > $old->{auto_accept_risk};

  # Low risk changes compared to an accepted version make a package of any risk acceptable
  push @ranges, [$old->{acceptable_risk}, 9] if $new->{acceptable_risk} > $old->{acceptable_risk};

  # Only reports without a license can be accepted for their files
  my %old_files = map { $_ => 1 } @{$old->{acceptable_files}};
  push @ranges, [-1, 0] if grep { !$old_files{$_} } @{$new->{acceptable_files}};
  my $resumed = $new->{auto_accept} && !$old->{auto_accept} ? 1 : 0;
  return 0 unless @names || @ranges || $resumed;

  my %separate = map { $_ => 1 } @{$new->{separate_packages}};
  my $risk     = q{substring(checksum from '-(\d):[^:]+$')::int};
  my $ids      = $self->pg->db->query(
    "SELECT id FROM bot_packages WHERE state = 'new' AND NOT obsolete AND indexed IS NOT NULL
       AND (?::bool OR family = ANY(?) @{[map {qq{OR ($risk > ? AND $risk <= ?)}} @ranges]})", $resumed,
    [map { package_family($_, \%separate) } @names], map {@$_} @ranges
  )->arrays->flatten->to_array;
  $self->_enqueue('analyzed', $_, PRIORITY_UPKEEP) for @$ids;
  return scalar @$ids;
}

# A build tool's build files are shipped source, so the families added to or removed from the list need their
# reports rebuilt. A plain re-analyze is enough, it touches no files.
sub analyze_build_tools ($self, $old, $new) {
  my %count;
  $count{$_}++ for @{$old->{build_tool_packages}}, @{$new->{build_tool_packages}};
  return 0 unless my @changed = grep { $count{$_} == 1 } keys %count;
  my %separate = map { $_ => 1 } @{$new->{separate_packages}};
  my $rows     = $self->_family_packages([map { package_family($_, \%separate) } @changed]);
  $self->analyze($_->{id}, PRIORITY_UPKEEP) for @$rows;
  return scalar grep { $_->{state} eq 'new' } @$rows;
}

# A changed limitation only reaches the versions waiting for review through their next auto review
sub analyze_waiting ($self, $name) {
  $self->_enqueue('analyzed', $_->{id})
    for $self->pg->db->query(
    "SELECT id FROM bot_packages WHERE family = ${\FAMILY_OF} AND state = 'new' AND NOT obsolete",
    family_of($name))->hashes->each;
}

# A Minion job id provides exclusive ownership without expiring during long builds.
sub claim ($self, $id, $job_id) {
  return !!$self->pg->db->query(
    'UPDATE bot_packages SET processing_job = ?
      WHERE id = ? AND (processing_job IS NULL OR processing_job = ?) RETURNING id', $job_id, $id, $job_id
  )->rows;
}

# Multi-job report builds manage their longer-lived claim explicitly.
sub claim_guard ($self, $id, $job_id) {
  return undef unless $self->claim($id, $job_id);
  return scope_guard sub { $self->release($id, $job_id) };
}

# A superseded job must not release its successor's claim.
sub release ($self, $id, $job_id) {
  $self->pg->db->query('UPDATE bot_packages SET processing_job = NULL WHERE id = ? AND processing_job = ?',
    $id, $job_id);
}

# The final owner services rebuild requests recorded while the package was busy.
sub hand_back ($self, $id, $job_id) {
  $self->release($id, $job_id);

  # Preserve the requester's priority across the wait.
  return unless defined(my $priority = $self->reindex_request($id));

  # Clear only after enqueue succeeds, so requests cannot be lost.
  return unless ($self->reindex($id, $priority) // '') eq 'now';
  $self->log->info("[$id] Reindex was requested while the package was busy, queueing it now");
  $self->clear_reindex_request($id);
}

# One classifier run drains pending snippets across packages, so coalesce queued work.
sub classify ($self, $id) {
  return unless $self->classifier->url;

  my $db = $self->pg->db;
  return unless $db->query(
    'SELECT 1 FROM file_snippets fs JOIN snippets s ON s.id = fs.snippet
      WHERE fs.package = ? AND fs.generation = 0 AND s.classified = FALSE AND s.approved = FALSE LIMIT 1', $id
  )->rows;

  my $minion = $self->minion;
  return if $minion->jobs({tasks => ['classify'], states => ['inactive']})->total;
  $minion->enqueue(classify => [] => {priority => PRIORITY_INCOMING});
}

sub cleanup ($self, $id, $job_id) {
  my $db  = $self->pg->db;
  my $log = $self->log;

  # The claim is what keeps anybody else out while the checkout is torn down, and it is taken before the
  # transaction below rather than inside it. Claiming is a row update of its own, so holding it and a
  # locked package row on two connections at once would be a deadlock waiting to happen.
  return unless my $guard = $self->claim_guard($id, $job_id);

  # Scoped so the transaction is finished before the guard hands the package back, whichever way this ends. The row
  # lock makes a request or submission reopening the review meanwhile wait until it can see the review was cleaned.
  {
    my $tx  = $db->begin;
    my $pkg = $db->select('bot_packages', ['name', 'checkout_dir', 'obsolete'], {id => $id}, {for => 'update'})->hash;
    return if !$pkg || !$pkg->{obsolete};

    my $dir = checkout_path($self->checkout_dir, $pkg->{name}, $pkg->{checkout_dir});
    if (-d $dir) {
      $log->info("[$id] Removing checkout $pkg->{name}/$pkg->{checkout_dir}");
      $dir->remove_tree;
    }

    $db->query('UPDATE bot_packages SET cleaned = NOW() WHERE id = ?', $id);
    _delete_package_rows($db, $id);
    $tx->commit;
  }
}

# The package-owned rows both teardown paths remove. No generation predicate on purpose: the package is
# going away, so everything it owns goes, including the rows of a reindex that was still building when it
# was superseded. matched_files cascades to pattern_matches and file_snippets.
sub _delete_package_rows ($db, $id) {
  $db->query('delete from bot_reports where package = ?',        $id);
  $db->query('delete from emails where package = ?',             $id);
  $db->query('delete from urls where package = ?',               $id);
  $db->query('delete from copyrights where package = ?',         $id);
  $db->query('delete from package_components where package = ?', $id);
  $db->query('delete from pattern_matches where package = ?',    $id);
  $db->query('delete from matched_files where package = ?',      $id);
}

# Full teardown for an ephemeral one-off review: everything cleanup() removes, plus the bot_packages row
# itself and its private bot_sources row, so it leaves as little trace as possible. The shared content-hash
# dictionaries (snippets, report_checksums) are deliberately left alone: snippets keeps its cross-package
# learning with the origin back-reference nulled (ON DELETE SET NULL), and report_checksums has no
# per-package key. Deletes run parents-last because these FKs are NOT NULL without ON DELETE CASCADE.
sub purge ($self, $id, $job_id) {
  my $db  = $self->pg->db;
  my $log = $self->log;

  return unless my $guard = $self->claim_guard($id, $job_id);

  my $pkg = $db->select('bot_packages', ['name', 'checkout_dir', 'source', 'ephemeral'], {id => $id})->hash;
  return if !$pkg || !$pkg->{ephemeral};

  my $dir = checkout_path($self->checkout_dir, $pkg->{name}, $pkg->{checkout_dir});
  if (-d $dir) {
    $log->info("[$id] Purging ephemeral checkout $pkg->{name}/$pkg->{checkout_dir}");
    $dir->remove_tree;
  }

  my $tx = $db->begin;
  _delete_package_rows($db, $id);
  $db->query('delete from bot_requests where package = ?',         $id);
  $db->query('delete from bot_package_products where package = ?', $id);
  $db->query('delete from audit_events where package = ?',         $id);
  $db->query('delete from bot_packages where id = ?',              $id);
  $db->query('delete from bot_sources where id = ?',               $pkg->{source});
  $tx->commit;
}

# The name comes back from the database as characters, and joining a character string to a file name
# holding raw bytes upgrades the bytes into codepoints, so the path stops naming the file on disk. Every
# path under a checkout is built from this one, so the flag is dropped here rather than at each join.
sub pkg_checkout_dir ($self, $id) {
  my $pkg = $self->find($id);
  return checkout_path($self->checkout_dir, $pkg->{name}, $pkg->{checkout_dir});
}

# Check the bounded report set rather than packages that may contain millions of files.
sub glob_matches_report_files ($self, $id, $glob) {
  my $regex = file_glob($glob);

  my $files = $self->pg->db->select('matched_files', ['filename'], {package => $id, generation => 0});
  while (my $file = $files->hash) {
    next unless $file->{filename} =~ $regex;
    $files->finish;
    return 1;
  }
  return 0;
}

sub find ($self, $id) {
  return $self->pg->db->select(
    ['bot_packages', [-left => 'bot_users', id => 'reviewing_user']],
    [
      'bot_packages.*',
      \'extract(epoch from bot_packages.created)  as created_epoch',
      \'extract(epoch from bot_packages.reviewed) as reviewed_epoch',
      \'extract(epoch from bot_packages.imported) as imported_epoch',
      \'extract(epoch from bot_packages.unpacked) as unpacked_epoch',
      \'extract(epoch from bot_packages.indexed)  as indexed_epoch',
      \'extract(epoch from bot_packages.cleaned)  as cleaned_epoch',
      \'bot_users.login as login'
    ],
    {'bot_packages.id' => $id}
  )->hash;
}

# Only the candidates matching the most other words are kept. Words matching none (filler like "SR" or "PR") score
# nothing, so they never empty the result. A Cavil id is matched against its report URL, so a pasted report URL beats a
# request with the same number from a similar host. Primary links are active like in links_for.
sub lookup ($self, $query, $opts = {}) {
  return undef unless my $lookup = parse_lookup($query);
  my $number = $lookup->{number};
  my $id     = $number <= 2147483647 ? $number : undef;

  my $hits = $self->pg->db->query(
    q{SELECT * FROM (
        SELECT id, name, embargoed, ephemeral, NULL AS link, NOT obsolete AS active FROM bot_packages WHERE id = $1
        UNION ALL
        SELECT id, name, embargoed, ephemeral, external_link, NOT obsolete AND (state = 'new' AND NOT EXISTS (
            SELECT 1 FROM bot_requests r WHERE r.package = p.id AND r.external_link = p.external_link) OR EXISTS (
            SELECT 1 FROM bot_requests r
            WHERE r.package = p.id AND r.external_link = p.external_link AND r.removed IS NULL))
          FROM bot_packages p WHERE substring(external_link from '[#!](\d+)$') = $2
        UNION ALL
        SELECT p.id, p.name, p.embargoed, p.ephemeral, r.external_link, NOT p.obsolete AND r.removed IS NULL
          FROM bot_requests r JOIN bot_packages p ON p.id = r.package
          WHERE substring(r.external_link from '[#!](\d+)$') = $2
      ) AS hits WHERE NOT ephemeral AND NOT ($3 AND embargoed)}, $id, $number, $opts->{not_embargoed} ? 1 : 0
  )->hashes->to_array;

  my %score;
  for my $hit (@$hits) {
    my $data
      = defined $hit->{link}
      ? external_link_data($hit->{link}, $opts->{sources})
      : {text => 'cavil', url => ($opts->{base} // '') . "/reviews/details/$hit->{id}"};
    my %tokens
      = map { $_ => 1 } @{lookup_tokens(join ' ', grep {defined} $hit->{name}, @{$data}{qw(text url title label)})};
    my $score = grep { $tokens{$_} } @{$lookup->{words}};
    my $best  = $score{$hit->{id}} //= [-1, 0];
    if ($score > $best->[0]) { @$best = ($score, $hit->{active} ? 1 : 0) }
    elsif ($score == $best->[0] && $hit->{active}) { $best->[1] = 1 }
  }
  my $max = max(map { $_->[0] } values %score) // 0;
  my @ids = grep { $score{$_}[0] == $max } keys %score;

  return [sort { $score{$b}[1] <=> $score{$a}[1] || $b <=> $a } @ids];
}

# The primary link first, then the requests that are not just the primary again, active before closed. A primary link
# that is no request (a product) is active, and a request nobody ever recorded (an upload) is active while the review is
# still pending.
sub links_for ($self, $ids, $sources = []) {
  my $rows = $self->pg->db->query(
    q{SELECT id AS package, external_link, TRUE AS is_primary, target, 0 AS request,
        substring(external_link from '[#!](\d+)$') IS NULL
          OR (state = 'new' AND NOT obsolete AND NOT EXISTS (
            SELECT 1 FROM bot_requests r WHERE r.package = p.id AND r.external_link = p.external_link))
          OR EXISTS (SELECT 1 FROM bot_requests r
            WHERE r.package = p.id AND r.external_link = p.external_link AND r.removed IS NULL) AS active
      FROM bot_packages p WHERE id = ANY ($1) AND external_link IS NOT NULL
      UNION ALL
      SELECT r.package, r.external_link, FALSE, r.target, r.id, r.removed IS NULL
      FROM bot_requests r JOIN bot_packages p ON p.id = r.package
      WHERE r.package = ANY ($1) AND r.external_link IS DISTINCT FROM p.external_link
      ORDER BY package, is_primary DESC, active DESC, request DESC}, $ids
  )->hashes;

  my %links;
  for my $row ($rows->each) {
    my $data = external_link_data($row->{external_link}, $sources);
    $data->{target} = $row->{target} if defined $row->{target};
    push @{$links{$row->{package}}}, {%$data, active => $row->{active} ? true : false};
  }
  return \%links;
}

sub summaries ($self, $ids) {
  return $self->pg->db->query(
    'SELECT id, name, state, obsolete, EXTRACT(EPOCH FROM created)::bigint AS created FROM bot_packages
     WHERE id = ANY (?)', $ids
  )->hashes->each(sub { $_->{obsolete} = $_->{obsolete} ? true : false })->to_array;
}

sub find_by_link ($self, $link) {
  return $self->pg->db->query(
    'SELECT r.package FROM bot_requests r JOIN bot_packages p ON p.id = r.package
       WHERE r.external_link = $1 AND r.removed IS NULL AND p.embargoed = FALSE
     UNION SELECT id FROM bot_packages WHERE external_link = $1 AND obsolete = FALSE AND embargoed = FALSE ORDER BY 1',
    $link
  )->arrays->flatten->to_array;
}

sub find_by_name_and_md5 ($self, $pkg, $md5) {
  return $self->pg->db->select('bot_packages', '*', {name => $pkg, checkout_dir => $md5})->hash;
}

sub flags ($self, $id, $generation = 0) {

  # Only the license-level flags, which are the ones with a field in the bot_packages table
  my $flags   = {map { $_ => 0 } @LICENSE_FLAGS};
  my $columns = join ', ',   @LICENSE_FLAGS;
  my $any     = join ' OR ', map {"lp.$_ = true"} @LICENSE_FLAGS;

  my $results = $self->pg->db->query(
    qq{
      SELECT $columns
      FROM pattern_matches pm JOIN license_patterns lp ON pm.pattern = lp.id
      WHERE pm.package = ? AND pm.generation = ? AND pm.ignored = false AND ($any)
    }, $id, $generation
  )->hashes->to_array;
  for my $result (@$results) {
    for my $flag (@LICENSE_FLAGS) {
      $flags->{$flag} = 1 if $result->{$flag};
    }
  }

  return $flags;
}

# One job per document. The queue is the deduplication record and cannot outlive the job as a lock can, so a
# double click, or two reviewers on the same report, cost one job between them. Somebody is always waiting for the
# download, so the job goes in at waiting priority.
sub generate_document ($self, $id, $key) {
  return if $self->has_document($id, $key);

  my $jobs = $self->minion->jobs({tasks => ['documents'], states => ['inactive', 'active'], notes => ["pkg_$id"]});
  while (my $job = $jobs->next) { return if ($job->{args}[1] // '') eq $key }
  $self->minion->enqueue('documents' => [$id, $key] => {priority => PRIORITY_WAITING, notes => {"pkg_$id" => 1}});
}

# The rule lives in Perl, so "script/cavil families" brings the stored keys up to date and a changed rule needs no
# migration. One transaction, so a review never sees packages moved without their notes. Returns the families that
# gained or lost a name, old and new.
sub sync_families ($self) {
  my $db       = $self->pg->db;
  my $tx       = $db->begin;
  my $separate = Cavil::Model::Settings::separate_in($db);
  my %touched;
  for my $pair ([bot_packages => 'name'], [package_notes => 'package_name']) {
    my ($table, $column) = @$pair;
    my (@names, @families);
    for my $row ($db->query("SELECT DISTINCT $column AS name, family FROM $table")->hashes->each) {
      my $family = package_family($row->{name}, $separate);
      next if defined $row->{family} && $row->{family} eq $family;
      push @names,    $row->{name};
      push @families, $family;
      $touched{$_} = 1 for grep {defined} $family, $row->{family};
    }
    $db->query(
      "UPDATE $table AS t SET family = u.family FROM unnest(?::text[], ?::text[]) AS u(name, family)
       WHERE t.$column = u.name AND t.family IS DISTINCT FROM u.family", \@names, \@families
    ) if @names;
  }
  $tx->commit;
  return [sort keys %touched];
}

sub has_file_stats ($self, $id) {
  return defined($self->pg->db->select('bot_packages', 'unpacked_files', {id => $id})->hash->{unpacked_files});
}

# Ephemeral one-off reviews are excluded from every sibling lookup below: they must not anchor or veto a
# normal package's auto-review, and since they are fully purged their deletion must not change any decision.
sub has_manual_review ($self, $name) {
  return !!$self->pg->db->query(
    'SELECT COUNT(*) FROM bot_packages
     WHERE family = ' . FAMILY_OF . ' AND reviewing_user IS NOT NULL AND ephemeral = FALSE', family_of($name)
  )->array->[0];
}

sub rejected_since ($self, $name, $id) {
  return !!$self->pg->db->query(
    "SELECT COUNT(*) FROM bot_packages
     WHERE family = ${\FAMILY_OF} AND id > ? AND state = 'unacceptable' AND ephemeral = FALSE", family_of($name), $id
  )->array->[0];
}

sub history ($self, $name, $checksum, $id) {
  return $self->pg->db->query(
    "select p.id, p.name, external_link, result, state, login,
       extract(epoch from created) as created_epoch, obsolete
     from bot_packages p left join bot_users u on p.reviewing_user = u.id
     where family = ${\FAMILY_OF} and checksum = ? and p.id != ? and state != 'new' and ephemeral = false
     order by p.id desc", family_of($name), $checksum, $id
  )->hashes->to_array;
}

# Embargoed reviews stay out because a reviewer's result can describe the embargoed issue, and this history is
# handed to AI. The version comes from the stored declarations only, building them would need the checkout.
sub review_history ($self, $pkg, $limit = 5) {
  return $self->pg->db->query(
    "SELECT p.id, p.name, p.state, p.result, p.checksum, p.external_link, u.login,
       EXTRACT(EPOCH FROM COALESCE(p.reviewed, p.created)) AS reviewed_epoch,
       r.declarations::jsonb #>> '{declarations,0,version}' AS version
     FROM bot_packages p
       LEFT JOIN bot_users u ON u.id = p.reviewing_user
       LEFT JOIN bot_reports r ON r.package = p.id
     WHERE p.family = ${\FAMILY_OF} AND p.id != ? AND p.state != 'new' AND p.ephemeral = false AND p.embargoed = false
     ORDER BY p.id DESC LIMIT ?", family_of($pkg->{name}), $pkg->{id}, $limit
  )->hashes->to_array;
}

sub ignore_line ($self, $options) {
  my $db = $self->pg->db;
  my $tx = $db->begin;
  my $added
    = $db->query(
    'insert into ignored_lines (hash, packname, owner, contributor) values (?, ?, ?, ?) on conflict do nothing',
    $options->{hash}, $options->{package}, $options->{owner}, $options->{contributor})->rows;
  if ($added) {
    my $contributor
      = $options->{contributor}
      ? $db->select('bot_users', 'login', {id => $options->{contributor}})->hash->{login}
      : undef;
    audit_event(
      $db,
      type         => 'ignored_match.added',
      actor        => $options->{owner},
      package_name => $options->{package},
      data         => {hash => $options->{hash}, defined $contributor ? (contributor => $contributor) : ()}
    );
  }
  $tx->commit;

  # Suppression is applied at index time (see Cavil::FileIndexer), so every package in this family must
  # be reindexed. The ids are returned rather than reindexed here so a batch of decisions reindexes each
  # package once, at the priority the reviewer's own report deserves (Cavil::Controller::Snippet).
  return $db->query(
    'SELECT id FROM bot_packages
     WHERE family = ' . FAMILY_OF . ' AND NOT obsolete AND indexed IS NOT NULL', family_of($options->{package})
  )->arrays->flatten->to_array;
}

sub remove_ignored_line ($self, $id, $user) {
  my $hash = do {
    my $db   = $self->pg->db;
    my $tx   = $db->begin;
    my $hash = $db->delete('ignored_lines', {id => $id}, {returning => ['hash', 'packname']})->hash;
    audit_event(
      $db,
      type         => 'ignored_match.removed',
      actor        => $db->select('bot_users', 'id', {login => $user})->hash->{id},
      package_name => $hash->{packname},
      data         => {hash => $hash->{hash}}
    ) if $hash;
    $tx->commit;
    $hash;
  };
  return undef unless $hash;
  $self->log->info(qq{User "$user" removed ignored match "$hash->{hash}"});

  $self->reindex($_, PRIORITY_UPKEEP)
    for $self->pg->db->query('SELECT id FROM bot_packages WHERE family = ' . FAMILY_OF, family_of($hash->{packname}))
    ->arrays->flatten->each;

  return 1;
}

sub imported ($self, $id) {
  $self->pg->db->query('UPDATE bot_packages SET imported = NOW(), cleaned = NULL WHERE id = ?', $id);
}

sub index ($self, @args) { $self->_enqueue('index', @args) }

sub indexed ($self, $id) {
  $self->pg->db->update('bot_packages', {indexed => \'now()'}, {id => $id});
}

# How far along the rebuild of this package is, for the progress bar on the report page. Kept on the
# package row so the page can poll it without asking Minion on every request from every open tab.
sub index_stage ($self, $id, $stage) {
  $self->pg->db->update('bot_packages', {index_stage => $stage}, {id => $id});
}

# Is this package still building the given generation? A build's claim on the package *is* its generation
# (both are the id of its index job), so this asks whether the build still owns what it is about to
# promote. A build the cleanup sweep has discarded, or one that was promoted already, must not be swapped
# in (again).
sub is_building ($self, $id, $generation) {
  return !!$self->pg->db->select('bot_packages', 'id', {id => $id, processing_job => $generation})->hash;
}

sub is_imported ($self, @args) { $self->_check_field('imported', @args) }
sub is_indexed  ($self, @args) { $self->_check_field('indexed',  @args) }
sub is_obsolete ($self, @args) { $self->_check_field('obsolete', @args) }
sub is_unpacked ($self, @args) { $self->_check_field('unpacked', @args) }

# Iteration number for the next SBOM of this package. The SBOM URI is derived from the package id and so
# stays the same every time the report is rebuilt - a reindex, a reclassified snippet or an edited pattern
# all change what the report says without changing what it is called. The counter is what lets a recipient
# tell two iterations apart. It counts generations rather than content changes, so a rebuild that happens
# to produce an identical report still advances it; comparing two reports to avoid that is not worth it.
sub next_sbom_version ($self, $id) {
  return $self->pg->db->query(
    'UPDATE bot_packages SET sbom_version = sbom_version + 1 WHERE id = ? RETURNING sbom_version', $id)
    ->hash->{sbom_version};
}

sub old_reviews ($self, $pkg) {
  return $self->pg->db->query(
    "SELECT id, name, checksum FROM bot_packages
     WHERE family = ${\FAMILY_OF} AND state IN ('acceptable', 'acceptable_by_lawyer') AND id != ?
       AND NOT obsolete AND NOT ephemeral AND indexed IS NOT NULL
     ORDER BY id DESC", family_of($pkg->{name}), $pkg->{id}
  )->hashes->to_array;
}

# Reviews a note applies to, or that none applies to, optionally narrowed to one tag (how the agent
# asks for what it has not annotated yet). Empty unless asked for, so a listing that does not filter
# on notes keeps the plan it has today.
#
# Resolve the annotated ids first and match on those; correlating the relevance predicate with each
# candidate row instead costs 300ms on the production docket, because the planner then re-evaluates
# it once per (review, note) pair. IN is safe, the subquery yields a primary key.
sub _annotated_filter ($db, $options, $column = 'id') {
  return '' if ($options->{notes} // 'any') eq 'any';

  my $not    = $options->{notes} eq 'without'  ? 'NOT'                                  : '';
  my $tag    = $options->{notes_tag}           ? $db->dbh->quote($options->{notes_tag}) : '';
  my $lawyer = $options->{include_lawyer_only} ? ''                                     : 'AND c.lawyer_only = false';

  return "AND $column $not IN (SELECT p.id FROM bot_packages p
                            JOIN package_notes c ON c.family = p.family
                            LEFT JOIN bot_packages np ON c.package = np.id
                           WHERE "
    . relevance_predicate('p') . " $lawyer" . ($tag ? " AND c.tags @> ARRAY[$tag]::text[]" : '') . ')';
}

# Resolved first and matched with IN, like _annotated_filter; "verdict:none" is every review no recommendation applies to
sub _ai_filter ($db, $quals, $where) {
  my ($verdict, $issue) = map { defined $_ ? lc : undef } @$quals{qw(verdict issue)};
  ($verdict, $issue) = ('accept', undef) if defined $issue && $issue eq 'none' && !defined $verdict;
  return '' unless defined $verdict || defined $issue;

  my @match;
  if (defined $issue) {
    my $names = join ',', map { $db->dbh->quote($_) } @{review_issue_names($issue)};
    return 'AND FALSE' unless $names;
    push @match, "issues && ARRAY[$names]::text[]";
  }
  my $recs = recommendation_sql($db, $where);
  if (defined $verdict && $verdict eq 'none') {
    return 'AND FALSE' if @match;
    return "AND id NOT IN (SELECT package_id FROM ($recs) recs)";
  }
  push @match, 'verdict = ' . $db->dbh->quote($verdict) if defined $verdict;
  return "AND id IN (SELECT package_id FROM ($recs) recs WHERE " . join(' AND ', @match) . ')';
}

sub paginate_open_reviews ($self, $options) {
  my $db = $self->pg->db;

  my ($quals, $text) = parse_list_filter($options->{search}, ['tag', 'issue', 'verdict']);

  my $search = '';
  if (length($text) > 0) {
    my $quoted = $db->dbh->quote("\%$text\%");
    $search = "AND (checksum ILIKE $quoted OR external_link ILIKE $quoted OR name ILIKE $quoted
      OR external_link IN (SELECT bp.name FROM bot_products bp WHERE bp.product ILIKE $quoted))";
  }

  my $tag = '';
  if (defined(my $v = $quals->{tag})) {
    my $quoted = $db->dbh->quote($v);
    $tag = "AND EXISTS (SELECT 1 FROM unnest(tags) t WHERE t ILIKE $quoted)";
  }

  my $issue = _ai_filter($db, $quals, "r.state = 'new' AND NOT r.obsolete");

  my $priority = '';
  if ($options->{priority}) {
    my $quoted = $db->dbh->quote($options->{priority});
    $priority = "AND priority >= $quoted";
  }

  my $progress = '';
  if ($options->{in_progress} eq 'true') {
    $progress = 'AND (unpacked IS NULL OR indexed IS NULL)';
  }

  my $embargoed = '';
  if ($options->{not_embargoed} eq 'true') {
    $embargoed = 'AND embargoed = false';
  }

  my $notes = _annotated_filter($db, $options);

  my $results = $db->query(
    qq{
      SELECT id, name, EXTRACT(EPOCH FROM created) as created_epoch, EXTRACT(EPOCH FROM imported) as imported_epoch,
        EXTRACT(EPOCH FROM unpacked) as unpacked_epoch, EXTRACT(EPOCH FROM indexed) as indexed_epoch, external_link,
        priority, state, checksum, unresolved_matches, tags, COUNT(*) OVER() AS total
      FROM bot_packages
      WHERE state = 'new' AND obsolete = FALSE AND ephemeral = FALSE $priority $search $tag $issue $progress $embargoed
        $notes
      ORDER BY priority DESC, 'CVE' = ANY(tags) DESC, external_link, unresolved_matches, name
      LIMIT ? OFFSET ?
    }, $options->{limit}, $options->{offset}
  )->hashes->to_array;

  return paginate($results, $options);
}

# A name resolves either to a single codestream (bot_products.name) or to a curated product group (the
# bot_products.product annotation shared by several codestreams), so one query serves both cases
sub _product_ids ($db, $name) {
  return $db->query('SELECT id FROM bot_products WHERE name = ? OR product = ?', $name, $name)
    ->arrays->flatten->to_array;
}

# The AI recommendations across a product's current packages, live, for its Insights tab and agents
sub product_ai_summary ($self, $name, %opts) {
  my $db       = $self->pg->db;
  my $ids      = _product_ids($db, $name);
  my %verdicts = map { $_ => {verdict => $_, new => 0, accepted => 0, rejected => 0, total => 0} } @{REVIEW_VERDICTS()},
    'none';
  my %issues = map { $_->{name} => {%$_, 'needs-human-review' => 0, reject => 0} } @{review_issues()};

  my $rows = [];
  if (@$ids) {
    my $members = 'SELECT package FROM bot_package_products WHERE product IN (' . join(',', @$ids) . ')';
    my $hidden  = join ' ', $opts{not_embargoed} ? 'AND NOT embargoed' : (),
      $opts{not_obsolete} ? 'AND NOT obsolete' : ();
    my $recs = recommendation_sql($db, "r.id IN ($members)");
    $rows = $db->query(
      "SELECT p.state, recs.verdict, recs.issues FROM bot_packages p LEFT JOIN ($recs) recs ON recs.package_id = p.id
        WHERE p.id IN ($members) $hidden"
    )->hashes;
  }

  my %group = map {
    my $g = $_;
    map { $_ => $g } @{STATE_GROUPS->{$g}}
  } keys %{STATE_GROUPS()};
  for my $row (@$rows) {
    my $verdict = $verdicts{$row->{verdict} // 'none'};
    $verdict->{total}++;
    $verdict->{$group{$row->{state}}}++ if $group{$row->{state}};
    $issues{$_}{$verdict->{verdict}}++ for @{$row->{issues} // []};
  }

  return {
    packages => scalar @$rows,
    verdicts => [@verdicts{@{REVIEW_VERDICTS()}, 'none'}],
    issues   => [@issues{map { $_->{name} } @{review_issues()}}]
  };
}

sub paginate_product_reviews ($self, $name, $options) {
  my $db = $self->pg->db;

  my $product_ids = _product_ids($db, $name);
  return paginate([], $options) unless @$product_ids;

  my $attention = '';
  if ($options->{attention} eq 'true') {
    $attention = "AND state IN ('unacceptable', 'new')";
  }

  my $unresolved = '';
  if ($options->{unresolved_matches} eq 'true') {
    $unresolved = "AND unresolved_matches > 0";
  }

  my ($quals, $text) = parse_list_filter($options->{search}, ['issue', 'verdict', 'state']);
  my $search = '';
  if (length($text) > 0) {
    my $quoted = $db->dbh->quote("\%$text\%");
    $search = "AND (checksum ILIKE $quoted OR state::text ILIKE $quoted OR name ILIKE $quoted)";
  }

  my $in_product
    = 'r.id IN (SELECT package FROM bot_package_products WHERE product IN (' . join(',', @$product_ids) . '))';
  my $issue = _ai_filter($db, $quals, $in_product);

  my $state = '';
  if (defined(my $value = $quals->{state})) {
    my $states = STATE_GROUPS->{lc $value} // [lc $value];
    $state = 'AND state::text IN (' . join(',', map { $db->dbh->quote($_) } @$states) . ')';
  }

  my $patent = '';
  if ($options->{patent} eq 'true') {
    $patent = 'AND patent = true';
  }

  my $trademark = '';
  if ($options->{trademark} eq 'true') {
    $trademark = 'AND trademark = true';
  }

  my $export_restricted = '';
  if ($options->{export_restricted} eq 'true') {
    $export_restricted = 'AND export_restricted = true';
  }

  my $cla = '';
  if ($options->{cla} eq 'true') {
    $cla = 'AND cla = true';
  }

  my $eula = '';
  if ($options->{eula} eq 'true') {
    $eula = 'AND eula = true';
  }

  my $hidden = '';
  $hidden .= ' AND obsolete = false'  if ($options->{not_obsolete}  // '') eq 'true';
  $hidden .= ' AND embargoed = false' if ($options->{not_embargoed} // '') eq 'true';

  my $notes = _annotated_filter($db, $options);

  my $results = $db->query(
    qq{
      SELECT bot_packages.name, bot_packages.id, EXTRACT(EPOCH FROM imported) as imported_epoch,
        EXTRACT(EPOCH FROM unpacked) as unpacked_epoch, EXTRACT(EPOCH FROM indexed) as indexed_epoch, state,
        obsolete, checksum, unresolved_matches, COUNT(*) OVER() AS total
      FROM bot_packages
      WHERE bot_packages.id IN (SELECT package FROM bot_package_products WHERE product = ANY(?))
        $search $issue $state $attention $unresolved $patent $trademark $export_restricted $cla $eula $hidden $notes
      ORDER BY bot_packages.id DESC
      LIMIT ? OFFSET ?
    }, $product_ids, $options->{limit}, $options->{offset}
  )->hashes->to_array;

  return paginate($results, $options);
}

sub paginate_recent_reviews ($self, $options) {
  my $db = $self->pg->db;

  my ($quals, $text) = parse_list_filter($options->{search}, ['tag']);

  my $search = '';
  if (length($text) > 0) {
    my $quoted = $db->dbh->quote("\%$text\%");
    $search = "
      AND (
        p.checksum ILIKE $quoted
        OR p.external_link ILIKE $quoted
        OR p.name ILIKE $quoted
        OR p.state::text ILIKE $quoted
        OR p.result ILIKE $quoted
      )";
  }

  my $tag = '';
  if (defined(my $v = $quals->{tag})) {
    my $quoted = $db->dbh->quote($v);
    $tag = "AND EXISTS (SELECT 1 FROM unnest(p.tags) t WHERE t ILIKE $quoted)";
  }

  my $user = '';
  if ($options->{by_user} eq 'true') {
    $user = 'AND p.reviewing_user IS NOT NULL';
  }

  my $ai_assisted = '';
  if ($options->{ai_assisted} eq 'true') {
    $ai_assisted = 'AND p.ai_assisted = true';
  }

  my $unresolved = '';
  if ($options->{unresolved_matches} eq 'true') {
    $unresolved = "AND unresolved_matches > 0";
  }

  my $results = $db->query(
    qq{
      SELECT p.id, p.name, u.login, p.result, p.ai_assisted, EXTRACT(EPOCH FROM p.created) AS created_epoch,
        EXTRACT(EPOCH FROM p.reviewed) AS reviewed_epoch, EXTRACT(EPOCH FROM p.imported) as imported_epoch,
        EXTRACT(EPOCH FROM p.unpacked) as unpacked_epoch, EXTRACT(EPOCH FROM p.indexed) as indexed_epoch,
        external_link, priority, state, checksum, unresolved_matches, p.tags, COUNT(*) OVER() AS total
       FROM bot_packages p
         LEFT JOIN bot_users u ON p.reviewing_user = u.id
       WHERE reviewed IS NOT NULL AND reviewed > NOW() - INTERVAL '90 DAYS' AND p.ephemeral = FALSE
         $search $tag $user $ai_assisted $unresolved
       ORDER BY reviewed DESC
       LIMIT ? OFFSET ?
    }, $options->{limit}, $options->{offset}
  )->hashes->to_array;

  return paginate($results, $options);
}

# Every currently-active ephemeral review, in any state (they run the full pipeline and auto-review, so the
# set spans new/acceptable/acceptable_by_lawyer/unacceptable). login is the uploader, not a reviewer.
sub paginate_ephemeral_reviews ($self, $options) {
  my $db = $self->pg->db;

  my $search = '';
  if (length($options->{search}) > 0) {
    my $quoted = $db->dbh->quote("\%$options->{search}\%");
    $search = "
      AND (
        p.checksum ILIKE $quoted
        OR p.external_link ILIKE $quoted
        OR p.name ILIKE $quoted
        OR p.state::text ILIKE $quoted
      )";
  }

  my $results = $db->query(
    qq{
      SELECT p.id, p.name, u.login, EXTRACT(EPOCH FROM p.created) AS created_epoch,
        EXTRACT(EPOCH FROM p.imported) as imported_epoch, EXTRACT(EPOCH FROM p.unpacked) as unpacked_epoch,
        EXTRACT(EPOCH FROM p.indexed) as indexed_epoch, external_link, priority, state, checksum,
        unresolved_matches, COUNT(*) OVER() AS total
       FROM bot_packages p
         LEFT JOIN bot_users u ON p.requesting_user = u.id
       WHERE p.ephemeral = TRUE $search
       ORDER BY p.created DESC
       LIMIT ? OFFSET ?
    }, $options->{limit}, $options->{offset}
  )->hashes->to_array;

  return paginate($results, $options);
}

sub paginate_review_search ($self, $name, $options) {
  my $db = $self->pg->db;

  # A name not imported yet still has to respect "Never group these packages"
  my $fallback = $name ? package_family($name, Cavil::Model::Settings::separate_in($db)) : undef;

  # Generation 0 only: a reindex building alongside the live report is not yet what anybody is searching
  my $packages;
  if ($options->{pattern}) {
    $packages = $db->query('SELECT DISTINCT(package) FROM pattern_matches WHERE pattern = ? AND generation = 0',
      $options->{pattern})->arrays->flatten;
  }

  if ($options->{ignore}) {
    $packages = $db->query('SELECT DISTINCT(package) FROM pattern_matches WHERE ignored_line = ? AND generation = 0',
      $options->{ignore})->arrays->flatten;
  }

  # Find every package that ships a given vendored component (by name or purl, case-insensitive
  # substring - so "lodash" matches all versions and "pkg:npm/lodash@4.17.20" pins one). The term is
  # user input, so it is quoted.
  if (length($options->{component} // '') > 0) {
    my $like = $db->dbh->quote('%' . $options->{component} . '%');
    $packages
      = $db->query(
      "SELECT DISTINCT(package) FROM package_components WHERE generation = 0 AND (purl ILIKE $like OR name ILIKE $like)"
      )->arrays->flatten;
  }

  # Lookups narrow any other filter and keep their relevance order
  my $order = 'id DESC';
  if (my $lookup = $options->{lookup}) {
    my %in = map { $_ => 1 } @{$packages // $lookup};
    ($packages, $order) = ([grep { $in{$_} } @$lookup], 'array_position($2, p.id)');
  }

  my $search = '';
  if (length($options->{search}) > 0) {
    my $quoted = $db->dbh->quote("\%$options->{search}\%");
    $search = qq{AND (
                   p.checksum ILIKE $quoted
                   OR p.result ILIKE $quoted
                   OR u.login ILIKE $quoted
                   OR p.state::text ILIKE $quoted
                 )};
  }

  my $obsolete = '';
  if ($options->{not_obsolete} eq 'true') {
    $obsolete = 'AND (obsolete IS FALSE)';
  }

  # Hide embargoed packages (used by the API, which must not expose them - mirrors paginate_open_reviews)
  my $embargoed = '';
  if (($options->{not_embargoed} // '') eq 'true') {
    $embargoed = 'AND (p.embargoed IS FALSE)';
  }

  my $notes = _annotated_filter($db, $options, 'p.id');

  my $results = $db->query(
    qq{
      SELECT p.id AS id, name AS package, family, state, obsolete, checksum, p.result AS comment,
        EXTRACT(EPOCH FROM p.created) AS created_epoch, EXTRACT(EPOCH FROM p.imported) AS imported_epoch,
        EXTRACT(EPOCH FROM p.unpacked) AS unpacked_epoch, EXTRACT(EPOCH FROM p.indexed) AS indexed_epoch,
        u.login AS user,  unresolved_matches, COUNT(*) OVER() AS total
      FROM bot_packages p LEFT JOIN bot_users u ON p.reviewing_user = u.id
      WHERE (\$1::text IS NULL OR family = COALESCE((SELECT f.family FROM bot_packages f WHERE f.name = \$1 LIMIT 1), \$5))
        AND (p.id = ANY (\$2) OR \$2 IS NULL) AND p.ephemeral = FALSE
        $search $obsolete $embargoed $notes
      ORDER BY $order
      LIMIT \$3 OFFSET \$4
    }, $name || undef, $packages, $options->{limit}, $options->{offset}, $fallback
  )->hashes->to_array;

  # The page alone cannot tell, sibling names may only show up on later pages
  my $page = paginate($results, $options);
  if ($name) {
    my $family = $db->query(
          'SELECT f.family, COUNT(DISTINCT p.name) AS names FROM (SELECT '
        . FAMILY_OF
        . ' AS family) f
         JOIN bot_packages p ON p.family = f.family AND NOT p.ephemeral GROUP BY f.family', $name, $fallback
    )->hash;
    $page->{family} = $family->{family} if $family && $family->{names} > 1;
  }
  return $page;
}

# For a set of package ids, return the vendored components matching a name/purl substring, grouped by
# package id. Used by the API component search to show which exact version each package ships.
sub matching_components ($self, $ids, $query) {
  return {} unless @$ids && length($query // '');

  my $like = '%' . $query . '%';
  my $rows = $self->pg->db->query(
    'SELECT package, type, name, version, purl, license FROM package_components
       WHERE package = ANY (?) AND generation = 0 AND (purl ILIKE ? OR name ILIKE ?)
     ORDER BY name, version', $ids, $like, $like
  )->hashes;

  my %by_package;
  for my $row ($rows->each) {
    push @{$by_package{$row->{package}}},
      {
      type    => $row->{type},
      name    => $row->{name},
      version => $row->{version},
      purl    => $row->{purl},
      license => $row->{license}
      };
  }

  return \%by_package;
}

# Stream every detected vendored component with its package and product for a full export, invoking
# $cb->($row) per row. A package in several products fans out to one row per product; a package in no
# product yields a single row with product => undef (the caller falls back to external_link). Embargoed
# and obsolete packages are excluded. A server-side cursor keeps client memory flat over the full set.
sub export_components ($self, $cb) {
  my $db = $self->pg->db;
  my $tx = $db->begin;

  $db->query(
    q{
    DECLARE cavil_component_export NO SCROLL CURSOR FOR
      SELECT p.name AS package, p.checkout_dir AS checkout_dir, p.external_link AS external_link,
             pc.type AS source, pc.name AS component, pc.version AS version,
             prod.name AS product
        FROM package_components pc
        JOIN bot_packages p                ON p.id = pc.package
        LEFT JOIN bot_package_products pp   ON pp.package = p.id
        LEFT JOIN bot_products prod         ON prod.id = pp.product
       WHERE pc.generation = 0 AND p.embargoed = FALSE AND p.obsolete = FALSE AND p.ephemeral = FALSE
       ORDER BY p.id, pc.name, pc.version
  }
  );

  while (1) {
    my $rows = $db->query('FETCH FORWARD 5000 FROM cavil_component_export')->hashes;
    last unless @$rows;
    $cb->($_) for @$rows;
  }

  $db->query('CLOSE cavil_component_export');
}

# Same deal as reindex_package_ids, one step further back: the list of packages a pattern matches is not
# even known yet, so finding it out is a job of its own
sub mark_matched_for_reindex ($self, $pid, $priority = PRIORITY_UPKEEP) {
  $self->minion->enqueue(reindex_matched_later => [$pid] => {priority => $priority - 1});
}

sub need_cleanup ($self) {
  return $self->pg->db->query('SELECT id FROM bot_packages WHERE obsolete IS TRUE AND cleaned IS NULL ORDER BY ID')
    ->arrays->flatten->to_array;
}

sub need_ephemeral_cleanup ($self, $hours) {
  return $self->pg->db->query(
    "SELECT id FROM bot_packages WHERE ephemeral IS TRUE AND created < NOW() - (INTERVAL '1 hour' * ?) ORDER BY id",
    $hours)->arrays->flatten->to_array;
}

# Every package that is not in a clean, settled state as far as reindexing goes: one with rows from a
# report build that is not the live report, one still claimed by a job or stuck at a rebuild stage (a
# failed unpack leaves that behind), or one with a reindex request waiting to be picked up. Driven by
# partial indexes on the (huge) row tables, so the common answer - nothing at all - costs almost nothing.
sub unsettled_builds ($self) {
  return $self->pg->db->query(
    'SELECT DISTINCT package FROM matched_files      WHERE generation <> 0
      UNION SELECT DISTINCT package FROM urls               WHERE generation <> 0
      UNION SELECT DISTINCT package FROM emails             WHERE generation <> 0
      UNION SELECT DISTINCT package FROM copyrights         WHERE generation <> 0
      UNION SELECT DISTINCT package FROM package_components WHERE generation <> 0
      UNION SELECT id FROM bot_packages
              WHERE processing_job IS NOT NULL OR index_stage IS NOT NULL OR reindex_requested IS NOT NULL'
  )->arrays->flatten->to_array;
}

# Throw away every row that does not belong to the live report of this package and reset its build state,
# but only while the package is still owned by exactly who the caller saw owning it (including nobody).
# Called by the cleanup sweep once Minion has confirmed no job for the package is queued or running; the
# compare-and-swap closes the gap between that question and this answer, so a build that starts in between
# keeps both its claim and its rows. Returns the number of rows discarded, or undef when the package has
# moved on since - which also means two sweeps cannot both take the same package.
sub discard_builds ($self, $id, $owner) {
  my $db = $self->pg->db;

  my $tx = $db->begin;
  return undef unless $db->query(
    'UPDATE bot_packages SET processing_job = NULL, index_stage = NULL
      WHERE id = ? AND processing_job IS NOT DISTINCT FROM ? RETURNING id', $id, $owner
  )->rows;

  # matched_files last: pattern_matches and file_snippets cascade from it
  my $deleted = 0;
  for my $table (qw(package_components urls emails copyrights matched_files)) {

    # A statement that matched nothing answers -1 here, not 0, so a table with no rows of this build
    # would subtract one from the count of the tables that did have some
    my $rows = $db->query("DELETE FROM $table WHERE package = ? AND generation <> 0", $id)->rows;
    $deleted += $rows if $rows > 0;
  }
  $tx->commit;

  return $deleted;
}

# Take the package away from whoever owns it, for an admin re-unpacking a package that is stuck. The rows
# of a build that was still in flight are left behind on purpose: they are invisible to readers, and the
# cleanup sweep collects them once Minion agrees nothing is working on the package any more.
sub force_release ($self, $id) {
  return !!$self->pg->db->query(
    'UPDATE bot_packages SET processing_job = NULL, index_stage = NULL
      WHERE id = ? AND (processing_job IS NOT NULL OR index_stage IS NOT NULL) RETURNING id', $id
  )->rows;
}

sub name_autocomplete ($self, $partial, $limit = 10) {
  return [] unless defined $partial && length $partial;

  my $prefix    = $partial . '%';
  my $substring = '%' . $partial . '%';

  # Blend prefix, substring and trigram matches (typo tolerance) into a single
  # ranking: exact prefixes first, then by trigram similarity, then by length.
  # The inner DISTINCT collapses the per-version rows in bot_packages down to
  # unique names and lets the gin_trgm_ops index serve both the ILIKE and the
  # "%" (similarity) lookups.
  return $self->pg->db->query(
    q{SELECT name FROM (
        SELECT DISTINCT name, similarity(name, ?) AS sml
          FROM bot_packages
         WHERE name ILIKE ? OR name % ?
      ) AS matches
      ORDER BY (name ILIKE ?) DESC, sml DESC, length(name), name
      LIMIT ?}, $partial, $substring, $partial, $prefix, $limit
  )->arrays->flatten->to_array;
}

sub git_import ($self, $id, $data, $priority = PRIORITY_INCOMING) {
  my $pkg = $self->find($id);
  return $self->minion->enqueue(
    git_import => [$id, $data] => {
      priority => $priority,
      attempts => 5,
      notes    => {external_link => $pkg->{external_link}, package => $pkg->{name}, "pkg_$id" => 1}
    }
  );
}

sub obs_import ($self, $id, $data, $priority = PRIORITY_INCOMING) {
  my $pkg = $self->find($id);
  return $self->minion->enqueue(
    obs_import => [$id, $data] => {
      priority => $priority,
      attempts => 5,
      notes    => {external_link => $pkg->{external_link}, package => $pkg->{name}, "pkg_$id" => 1}
    }
  );
}

sub reimport ($self, $id) {
  my $src = $self->pg->db->query(
    'SELECT bp.name, bp.checkout_dir, bp.external_link, bp.priority, bs.api_url, bs.project, bs.package, bs.srcmd5,
       bs.type
     FROM bot_packages bp JOIN bot_sources bs ON bp.source = bs.id
     WHERE bp.id = ?', $id
  )->hash;
  return undef unless $src && length($src->{api_url} // '');

  # Not doubled when "POST /packages" has already started one
  return undef
    if $self->minion->jobs(
    {tasks => ['obs_import', 'git_import'], states => ['inactive', 'active'], notes => ["pkg_$id"]})->total;

  my %common = (external_link => $src->{external_link}, priority => $src->{priority});
  return $self->git_import(
    $id,
    {url => $src->{api_url}, pkg => $src->{package}, hash => $src->{srcmd5}, %common},
    incoming_priority($src->{priority})
  ) if $src->{type} eq 'git';
  return $self->obs_import(
    $id,
    {
      api       => $src->{api_url},
      project   => $src->{project},
      pkg       => $src->{package},
      srcpkg    => $src->{name},
      rev       => $src->{srcmd5},
      srcmd5    => $src->{srcmd5},
      verifymd5 => $src->{checkout_dir},
      %common
    },
    incoming_priority($src->{priority})
  );
}

sub obsolete_duplicate_new ($self) {
  my $db = $self->pg->db;

  # Mark all duplicate new packages as obsolete (same external_link and name)
  $db->query(
    q{
      UPDATE bot_packages
      SET obsolete = true
      WHERE id IN (
        SELECT a.id FROM (
          SELECT id, ROW_NUMBER() OVER (PARTITION BY external_link, name ORDER BY id DESC) row_no
          FROM bot_packages
          WHERE state = 'new' AND external_link IS NOT NULL
        ) AS a
        WHERE row_no > 1
      );
    }
  );
}

sub obsolete_if_unused ($self, $id) {

  # Only set the obsolete flag, never overwrite the state. The state is the audit
  # trail of the last real review decision (e.g. a lawyer's "unacceptable"); the
  # boolean flag is what everything else uses to tell that a record is retired.
  # A package shared by requests from several bots stays live until the last one is gone.
  $self->pg->db->query(
    q{UPDATE bot_packages SET obsolete = true
      WHERE id = ? AND state IN ('new', 'unacceptable')
        AND NOT EXISTS (SELECT 1 FROM bot_package_products WHERE package = bot_packages.id)
        AND NOT EXISTS (SELECT 1 FROM bot_requests WHERE package = bot_packages.id AND removed IS NULL)}, $id
  );
}

sub obsolete_old_packages ($self, $days_to_keep_orphaned, $days_to_keep_orphaned_duplicates) {
  my $db = $self->pg->db;

  # Mark duplicate old packages not in products as obsolete. Neither query touches a reopened package that is still
  # marked as cleaned: its sources are being imported again, and "imported" only moves once that is done.
  $db->query(
    "UPDATE bot_packages SET obsolete = true WHERE id IN (
       SELECT id FROM (
         SELECT id, imported, cleaned FROM (
           SELECT id, imported, cleaned, ROW_NUMBER() OVER (PARTITION BY name ORDER BY id DESC) AS row_no
           FROM bot_packages LEFT JOIN bot_package_products ON bot_package_products.package = bot_packages.id
           WHERE state != 'new' AND checksum IS NOT NULL AND obsolete = false AND bot_package_products.product IS NULL
         ) AS a
         WHERE row_no > 1
       ) AS b
       WHERE imported < NOW() - (INTERVAL '1 days' * ?) AND cleaned IS NULL
     )", $days_to_keep_orphaned_duplicates
  );

  # Mark all old packages not in products as obsolete. Open reviews only once no request is waiting for them either,
  # and never uploads: they have no request to wait for, and without a build service to import from again, their
  # sources would be gone for good.
  $db->query(
    "UPDATE bot_packages SET obsolete = true WHERE id IN (
       SELECT bot_packages.id
       FROM bot_packages JOIN bot_sources ON bot_sources.id = bot_packages.source
         LEFT JOIN bot_package_products ON bot_package_products.package = bot_packages.id
       WHERE obsolete = false AND cleaned IS NULL AND checksum IS NOT NULL
         AND imported < NOW() - (INTERVAL '1 days' * ?)
         AND bot_package_products.product IS NULL
         AND (state != 'new' OR (bot_sources.api_url != ''
           AND NOT EXISTS (SELECT 1 FROM bot_requests WHERE package = bot_packages.id AND removed IS NULL)))
     )", $days_to_keep_orphaned
  );
}

# Request a reindex. Returns 'now' when the job was enqueued, 'later' when the package was busy and the
# request was recorded to be picked up once it is free, and undef when the package is not eligible at all
# (gone, obsolete, or never indexed). A request is never silently dropped: reviewers create patterns in
# batches, and every one of those has to reach the packages it affects even when they are mid-rebuild.
sub reindex ($self, $id, $priority = PRIORITY_INCOMING, @args) {
  my $minion = $self->minion;
  my $db     = $self->pg->db;

  # Make sure package exists and is eligible for reindexing
  my $pkg = $db->select(
    'bot_packages',
    ['id', 'processing_job'],
    {id => $id, indexed => {'!=' => undef}, '-not_bool' => 'obsolete'}
  )->hash;
  return undef unless $pkg;

  # Busy: either somebody already owns the package, or an import/unpack is queued or running - that chain
  # will index the package itself, and an orphan reindex would race the unpack and fail "is not unpacked
  # yet" once the unpack clears the field. Either way the request is remembered rather than dropped, and
  # the job that is currently running picks it up when it finishes (see request_reindex).
  my $busy
    = defined $pkg->{processing_job}
    || $minion->jobs(
    {tasks => ['obs_import', 'git_import', 'unpack'], states => ['inactive', 'active'], notes => ["pkg_$id"]})->total;
  if ($busy) {
    $self->request_reindex($id, $priority);
    return 'later';
  }

  $self->index($id, $priority, @args);

  return 'now';
}

# Remember that this package still owes somebody a rebuild, for whoever frees it up to act on. Concurrent
# requests coalesce into this one timestamp, so a batch of new patterns costs one rebuild, and the record
# outlives the process that made it: whoever hands the package back picks it up (see hand_back), and
# failing that (a package that is no longer eligible for a rebuild at all) the cleanup sweep does. What
# coalescing must not do is lose the most impatient of the requests, so the rebuild they share is the one
# the highest of them asked for.
sub request_reindex ($self, $id, $priority = PRIORITY_UPKEEP) {
  $self->pg->db->query(
    'UPDATE bot_packages
     SET reindex_requested = NOW(), reindex_priority = GREATEST(COALESCE(reindex_priority, 0), ?)
     WHERE id = ?', $priority, $id
  );
}

# Is a reindex waiting for this package to become free? Read by the report page, so a reviewer whose
# pattern landed while the package was rebuilding sees that another rebuild is still coming.
sub reindex_requested ($self, $id) { defined $self->reindex_request($id) ? 1 : 0 }

# The same question with the answer whoever acts on the request needs: the priority it was made at, or
# undef when there is no request at all. Requests predating the priority column count as upkeep.
sub reindex_request ($self, $id) {
  my $pkg
    = $self->pg->db->select('bot_packages', ['reindex_priority'], {id => $id, reindex_requested => {'!=' => undef}})
    ->hash;
  return undef unless $pkg;
  return $pkg->{reindex_priority} // PRIORITY_UPKEEP;
}

# Clear a pending reindex request. Always called *after* the follow-up has been enqueued, so a crash in
# between leaves the request standing and it is simply picked up again, rather than being lost.
sub clear_reindex_request ($self, $id) {
  $self->pg->db->query('UPDATE bot_packages SET reindex_requested = NULL, reindex_priority = NULL WHERE id = ?', $id);
}

sub reindex_all ($self) {
  my $ids = $self->pg->db->query('select id from bot_packages where obsolete is not true')->arrays->flatten->to_array;
  $self->reindex_package_ids($ids, PRIORITY_SWEEP);
}

sub reindex_matched_packages ($self, $pid, $priority = PRIORITY_UPKEEP) {

  # Every generation, not just the live one: a package whose in-flight build matched the pattern needs the
  # reindex too, and enqueuing one for a package that turns out not to need it only costs a little work
  my $packages = $self->pg->db->query('select distinct package from pattern_matches where pattern = ?', $pid);
  $self->reindex_package_ids([map { $_->{package} } $packages->hashes->each], $priority);
}

# Ignored lines are applied while indexing, so families that gained or lost a name need fresh reports, and the
# automatic review that follows checks their waiting reviews again
sub reindex_families ($self, $families) {
  my $rows = $self->_family_packages($families);
  $self->reindex_package_ids([map { $_->{id} } @$rows]);
  return scalar grep { $_->{state} eq 'new' } @$rows;
}

# The priority is the one the rebuilds will run at. Turning the list into jobs is left to the queue
# because it can be tens of thousands of packages long, and those helper jobs sit one band below the
# rebuilds they produce, so a package that is already being rebuilt is finished first.
sub reindex_package_ids ($self, $ids, $priority = PRIORITY_UPKEEP) {
  my $minion = $self->minion;
  $minion->enqueue('index_later', [$_], {priority => $priority - 1}) for @$ids;
}

sub remove_documents ($self, $id) {
  my $dir = $self->pkg_checkout_dir($id);
  $dir->child($_->{file})->remove for @{DOCUMENTS()};

  # Legacy reports left behind by older Cavil versions (a processed variant, uncompressed JSON, and
  # pre-3.0.1 non-JSON tag-value)
  $dir->child($_)->remove for qw(
    .report.processed.spdx.json.gz
    .report.spdx.json .report.processed.spdx.json
    .report.spdx      .report.processed.spdx
  );
}

sub all_tags ($self) {
  return $self->pg->db->query(
    q{SELECT tag, COUNT(*)::int AS count FROM (SELECT unnest(tags) AS tag FROM bot_packages) t
      GROUP BY tag ORDER BY count DESC, tag LIMIT 100}
  )->hashes->to_array;
}

sub resolve_targets ($self, $id) {
  my $minion = $self->minion;

  # Deduplicate on its own note, not "pkg_$id": this light lookup must not count among a package's active
  # build jobs (the listing spinner) or block anything.
  return undef if $minion->jobs({tasks => ['resolve_targets'], states => ['inactive'], notes => ["target_$id"]})->next;
  return $minion->enqueue('resolve_targets' => [$id] => {priority => PRIORITY_UPKEEP, notes => {"target_$id" => 1}});
}

sub add_tags ($self, $id, $tags) {
  return unless @$tags;
  my $db       = $self->pg->db;
  my $existing = $db->select('bot_packages', ['tags'], {id => $id})->hash->{tags} // [];
  my %seen;
  my @merged = grep { !$seen{$_}++ } @$existing, @$tags;
  $db->query('UPDATE bot_packages SET tags = ? WHERE id = ?', \@merged, $id);
}

sub set_tags ($self, $id, $tags) {
  $self->pg->db->query('UPDATE bot_packages SET tags = ? WHERE id = ?', $tags, $id);
}

# An acceptance under limitations only covers the requests it was made for, a new one needs a human decision again
sub rereview_limited ($self, $id) {
  $self->_enqueue('analyzed', $id) if $self->pg->db->query(
    q{UPDATE bot_packages p SET state = 'new'
      WHERE id = ? AND state IN ('acceptable', 'acceptable_by_lawyer')
        AND EXISTS (SELECT 1 FROM package_notes WHERE family = p.family AND limitation)}, $id
  )->rows;
}

sub states ($self, $name) {
  return $self->pg->db->query(
    'select checkout_dir as checkout, state from bot_packages
     where name = ? order by created desc', $name
  )->hashes->to_array;
}

sub stats {
  my $self = shift;

  my $stats = $self->pg->db->query(
    "SELECT
       (SELECT COUNT(*) FROM bot_packages WHERE obsolete = false AND ephemeral = false) AS active_packages,
       (SELECT COUNT(*) FROM bot_packages WHERE obsolete = false AND ephemeral = false AND embargoed = true) AS embargoed_packages,
       (SELECT COUNT(*) FROM bot_packages WHERE obsolete = false AND ephemeral = false AND state = 'unacceptable') AS rejected_packages,
       (SELECT COUNT(*) FROM bot_packages WHERE obsolete = false AND ephemeral = false AND state = 'new') AS open_reviews,
       (SELECT COUNT(*) FROM bot_packages p WHERE obsolete = false AND ephemeral = false
          AND EXISTS (SELECT 1 FROM bot_package_products pp WHERE pp.package = p.id)) AS packages_in_products,
      (SELECT COALESCE(SUM(unresolved_matches), 0) FROM bot_packages WHERE obsolete = false AND ephemeral = false) AS unresolved_matches,
       overall_reviews.performed AS performed_reviews,
       overall_reviews.manual AS manual_reviews,
       overall_reviews.automated AS automated_reviews,
       monthly_reviews.performed AS monthly_performed_reviews,
       monthly_reviews.manual AS monthly_manual_reviews,
       monthly_reviews.automated AS monthly_automated_reviews,
       (SELECT COUNT(*) FROM package_components WHERE generation = 0) AS package_components,
       (SELECT COUNT(*) FROM snippets) AS total_snippets,
       (SELECT COUNT(*) FROM license_patterns) AS total_license_patterns
     FROM (
       SELECT COUNT(*) AS performed,
         COUNT(*) FILTER (WHERE reviewing_user IS NOT NULL) AS manual,
         COUNT(*) FILTER (WHERE reviewing_user IS NULL) AS automated
       FROM bot_packages
       WHERE reviewed IS NOT NULL
     ) overall_reviews,
     (
       SELECT COUNT(*) AS performed,
         COUNT(*) FILTER (WHERE reviewing_user IS NOT NULL) AS manual,
         COUNT(*) FILTER (WHERE reviewing_user IS NULL) AS automated
       FROM bot_packages
       WHERE reviewed >= now() - INTERVAL '1 month'
     ) monthly_reviews"
  )->hash;

  $stats->{imported_activity} = $self->pg->db->query(
    "SELECT EXTRACT(EPOCH FROM bucket) AS bucket,
       TO_CHAR(bucket, 'HH24:00') AS label,
       COUNT(bot_packages.id) AS count
     FROM GENERATE_SERIES(
       DATE_TRUNC('hour', NOW()) - INTERVAL '23 hours',
       DATE_TRUNC('hour', NOW()),
       INTERVAL '1 hour'
     ) bucket
     LEFT JOIN bot_packages ON imported >= bucket AND imported < bucket + INTERVAL '1 hour'
     GROUP BY bucket
     ORDER BY bucket"
  )->hashes->to_array;

  $stats->{weekly_imported_activity} = $self->pg->db->query(
    "SELECT EXTRACT(EPOCH FROM bucket) AS bucket,
       TO_CHAR(bucket, 'Dy') AS label,
       COUNT(bot_packages.id) AS count
     FROM GENERATE_SERIES(
       DATE_TRUNC('day', NOW()) - INTERVAL '6 days',
       DATE_TRUNC('day', NOW()),
       INTERVAL '1 day'
     ) bucket
     LEFT JOIN bot_packages ON imported >= bucket AND imported < bucket + INTERVAL '1 day'
     GROUP BY bucket
     ORDER BY bucket"
  )->hashes->to_array;

  return $stats;
}

sub unpack ($self, @args) { $self->_enqueue('unpack', @args) }

sub unpacked ($self, $id) {
  $self->pg->db->update(
    'bot_packages',
    {unpacked => \'now()', unpacked_files => undef, unpacked_size => undef},
    {id       => $id}
  );
}

# Pass only the fields being changed, never a whole row read earlier: writing back what was read reverts whatever
# changed in between, like a reviewer's decision or a freshly promoted report. Nothing is written unless the row still
# has the expected values. Returns the number of rows changed.
sub update ($self, $pkg, $expected = {}) {
  my %updates = map { exists $pkg->{$_} ? ($_ => $pkg->{$_}) : () } (
    qw(created checksum priority state obsolete result notice diff_report reviewed reviewing_user external_link),
    qw(embargoed target ai_assisted)
  );
  $updates{reviewed} = \'now()' if $pkg->{review_timestamp};
  return 0 unless %updates;
  return $self->pg->db->update('bot_packages', \%updates, {%$expected, id => $pkg->{id}})->rows;
}

sub update_file_stats ($self, $id, $stats) {
  my $db = $self->pg->db;
  $db->update('bot_packages', {unpacked_files => $stats->{files}, unpacked_size => $stats->{size}}, {id => $id});
}

sub matched_files ($self, $id) {
  return $self->pg->db->query('SELECT filename FROM matched_files WHERE package = ? AND generation = 0', $id)
    ->arrays->flatten->to_array;
}

sub _check_field ($self, $field, $id) {
  return undef unless my $hash = $self->pg->db->select('bot_packages', [$field], {id => $id})->hash;
  return !!$hash->{$field};
}

sub _enqueue ($self, $task, $id, $priority = PRIORITY_INCOMING, $parents = [], $delay = 0) {
  my $minion = $self->minion;

  # Deduplicate jobs for same package. A job that is already waiting does the same work, so a second one
  # is not enqueued - but a request that outranks it moves it up the queue, or a reviewer clicking Reindex
  # would inherit the place of the weekly sweep that got there first. Minion has no way to change a
  # priority other than a retry, so the job shows up in the admin UI as retried once.
  if (my $queued = $minion->jobs({tasks => [$task], states => ['inactive'], notes => ["pkg_$id"]})->next) {
    if ($queued->{priority} < $priority && (my $job = $minion->job($queued->{id}))) {
      $job->retry({priority => $priority});
    }
    return undef;
  }

  my $pkg = $self->find($id);
  return $minion->enqueue(
    $task => [$id] => {
      delay    => $delay,
      parents  => $parents,
      priority => $priority,
      notes    => {external_link => $pkg->{external_link}, package => $pkg->{name}, "pkg_$id" => 1}
    }
  );
}

sub _family_packages ($self, $families) {
  return $self->pg->db->query(
    'SELECT id, state FROM bot_packages WHERE family = ANY(?) AND NOT obsolete AND indexed IS NOT NULL', $families)
    ->hashes;
}

1;
