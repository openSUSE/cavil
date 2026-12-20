# SPDX-FileCopyrightText: SUSE LLC
# SPDX-License-Identifier: GPL-2.0-or-later

package Cavil::Model::Notes;
use Mojo::Base -base, -signatures;
use Cavil::Model::AuditLog qw(audit_event);
use Cavil::Role            qw(roles_with_capability);
use Cavil::Util            qw(family_of paginate validate_tags FAMILY_OF);
use Exporter 'import';

our @EXPORT_OK = (
  qw(NOTE_BODY_MAX_LENGTH REVIEW_ISSUES REVIEW_TAG REVIEW_VERDICTS recommendation_sql relevance_predicate),
  qw(review_issue_names review_issues validate_note_tags)
);
use constant NOTE_BODY_MAX_LENGTH => 65535;

# The tag review notes carry, their idempotency guard checks, and the review listings key their "the agent has been
# here" icon on.
use constant REVIEW_TAG => 'review';

# The "verdict:" and "issue:" tags are a spec owned by Cavil, not by an agent skill, so any skill writing them works
# with every server feature. Issues are in severity order, worst first, which picks the label a listing shows.
use constant REVIEW_VERDICTS => ['accept', 'needs-human-review', 'reject'];
use constant REVIEW_ISSUES => [
  ['license-change', 'license change', 'lawyer', 'An update moved from open source to non-free terms'],
  ['non-free',       'non-free', 'lawyer', 'Proprietary, non-commercial or source-available terms in shipped code'],
  [
    'license-policy',
    'license policy',
    'lawyer',
    "Another license that needs a lawyer's ruling (AGPL, BSD-4-Clause, patent terms, an unrated or unidentified license)"
  ],
  ['compatibility', 'compatibility', 'lawyer', 'A flagged license combination not shown to be separate'],
  [
    'pkg-fix',
    'packaging fix',
    'packager',
    'The package metadata needs fixing: the declared license is wrong or incomplete, or a required license text is missing'
  ]
];
my %ISSUES = map { $_->[0] => $_ } @{REVIEW_ISSUES()};

has 'pg';

# Notes belong to a package name; the nullable package id is only a permalink.
# Pinned notes apply to every review and stay outside keyset pagination.

# "Applies to the review being looked at": a limitation, pinned, written on it, or written on another review with
# an identical license report. Shared with Cavil::Model::Packages so a listing filter and the icon
# beside it can never disagree. Callers supply the joins: note c, the review it was written on np.
sub relevance_predicate ($outer) {
  return "(c.pinned OR c.limitation OR c.package = $outer.id OR np.checksum = $outer.checksum)";
}

sub add ($self, $package_id, $name, $author_id, $body, $lawyer_only, $ai_assisted = 0, $tags = undef, $limitation = 0) {

  # The handle goes out of scope before find takes its own from the pool
  my $id = do {
    my $db = $self->pg->db;
    my $tx = $db->begin;
    my $id = $db->insert(
      'package_notes',
      {
        package      => $package_id,
        package_name => $name,
        family       => \[FAMILY_OF, family_of($name)],
        author       => $author_id,
        ai_assisted  => $ai_assisted ? 1 : 0,
        body         => $body,
        lawyer_only  => $lawyer_only ? 1 : 0,
        limitation   => $limitation  ? 1 : 0,
        tags         => $tags // []
      },
      {returning => 'id'}
    )->hash->{id};
    _audit_limitation($db, 'added', $author_id, {id => $id, package_name => $name, to => $body}) if $limitation;
    $tx->commit;
    $id;
  };
  return $self->find($id);
}

# Lifting a limitation unblocks auto-accept for every future version, and notes are hard-deleted, so the audit log
# is the only record left of what a limitation said and who changed it
sub _audit_limitation ($db, $action, $actor, $note) {
  audit_event(
    $db,
    type         => "limitation.$action",
    package_name => $note->{package_name},
    actor        => $actor,
    data         => {note => $note->{id}, map { exists $note->{$_} ? ($_ => $note->{$_}) : () } qw(from to)}
  );
}

sub find ($self, $id) {
  my $rows = $self->_query('AND c.id = ?', [$id]);
  return $rows->[0];
}

# While a package name has limitations, every new version needs a human review
sub limitations ($self, $package_name) {
  return $self->pg->db->query(
        'SELECT id, body, package, package_name FROM package_notes WHERE family = '
      . FAMILY_OF
      . ' AND limitation
     ORDER BY id DESC', family_of($package_name)
  )->hashes->to_array;
}

sub list ($self, $package_name, %opts) {
  my $limit = $opts{limit} // 20;
  $limit = 1   if $limit < 1;
  $limit = 100 if $limit > 100;

  my @sql  = ('AND c.family = ' . FAMILY_OF);
  my @args = (family_of($package_name));

  push @sql, 'AND c.lawyer_only = false' unless $opts{include_lawyer_only};

  push @sql, 'AND c.pinned = false AND c.limitation = false' if $opts{exclude_pinned};

  if (defined $opts{before_id}) {
    push @sql,  'AND c.id < ?';
    push @args, $opts{before_id};
  }

  if    ($opts{relevant_only}) { _relevant_only(\@sql, \@args, \%opts) }
  elsif ($opts{history_only}) {
    push @sql,  'AND c.pinned = false AND c.limitation = false AND c.package IS DISTINCT FROM ?';
    push @args, $opts{package_id};
    if (defined $opts{checksum}) {
      push @sql,  'AND p.checksum IS DISTINCT FROM ?';
      push @args, $opts{checksum};
    }
  }

  my $rows = $self->_query(join(' ', @sql), \@args, 'ORDER BY c.id DESC LIMIT ?', [$limit + 1]);

  my $has_more = @$rows > $limit ? 1 : 0;
  splice @$rows, $limit if $has_more;
  return {notes => $rows, has_more => $has_more};
}

# A separate query prevents pinned rows from crossing keyset cursors.
sub pinned_for_package ($self, $package_name, %opts) {
  my @sql  = ('AND c.family = ' . FAMILY_OF, 'AND (c.pinned OR c.limitation)');
  my @args = (family_of($package_name));
  push @sql, 'AND c.lawyer_only = false' unless $opts{include_lawyer_only};
  return $self->_query(join(' ', @sql), \@args, 'ORDER BY c.limitation DESC, c.id DESC');
}

sub recent ($self, %opts) {
  my $limit = $opts{limit} // 20;
  $limit = 1   if $limit < 1;
  $limit = 100 if $limit > 100;

  my @sql;
  my @args;

  push @sql, 'AND c.lawyer_only = false' unless $opts{include_lawyer_only};
  if (defined $opts{before_id}) {
    push @sql,  'AND c.id < ?';
    push @args, $opts{before_id};
  }
  push @sql, "AND c.$1" if ($opts{kind} // "") =~ /^(pinned|lawyer_only|limitation)$/;
  if (defined $opts{tags} && @{$opts{tags}}) {
    push @sql,  'AND c.tags @> ?::text[]';
    push @args, $opts{tags};
  }

  my $rows = $self->_query(join(' ', @sql), \@args, 'ORDER BY c.id DESC LIMIT ?', [$limit + 1]);

  my $has_more = @$rows > $limit ? 1 : 0;
  splice @$rows, $limit if $has_more;
  return {notes => $rows, has_more => $has_more};
}

sub all_tags ($self, %opts) {
  my $where = $opts{include_lawyer_only} ? '' : 'WHERE lawyer_only = false';
  return $self->pg->db->query(
    qq{
    SELECT unnest(tags) AS tag, COUNT(*)::int AS count
      FROM package_notes
      $where
     GROUP BY tag
     ORDER BY count DESC, tag
  }
  )->hashes->to_array;
}

sub paginate_for_package ($self, $package_name, %opts) {
  my $limit  = $opts{limit}  // 20;
  my $offset = $opts{offset} // 0;

  my (@sql, @args);
  if (defined $package_name) {
    push @sql,  'AND c.family = ' . FAMILY_OF;
    push @args, family_of($package_name);
  }

  # Without a package this is a feed for AI paths, which must not see notes written on embargoed reviews
  else { push @sql, 'AND NOT COALESCE(p.embargoed, false)' }

  push @sql, 'AND c.lawyer_only = false' unless $opts{include_lawyer_only};
  if (defined $opts{tags} && @{$opts{tags}}) {
    push @sql,  'AND c.tags @> ?::text[]';
    push @args, $opts{tags};
  }
  _relevant_only(\@sql, \@args, \%opts) if $opts{relevant_only};

  # Notes for this report sort before newer ones from other versions, or a busy family pushes them off the page
  my $relevance = defined $package_name ? 'c.limitation DESC, c.pinned DESC,' : '';
  my @order;
  if (defined $opts{package_id}) {
    $relevance .= ' COALESCE(c.package = ? OR p.checksum = ?, false) DESC,';
    @order = ($opts{package_id}, $opts{checksum});
  }

  # Offset pagination, so unlike list() this one can just sort pinned notes to
  # the front without breaking a cursor.
  my $sql = qq{
    SELECT c.id, c.body, c.lawyer_only, c.ai_assisted, c.pinned, c.limitation, c.tags,
           c.package AS package_id, c.package_name, c.author AS author_id,
           u.login AS author_login, u.roles AS author_roles,
           EXTRACT(EPOCH FROM c.created) AS created_epoch,
           EXTRACT(EPOCH FROM c.edited)  AS edited_epoch,
           p.state AS package_state, p.obsolete AS package_obsolete,
           p.external_link AS package_external_link, p.checksum AS package_checksum,
           COUNT(*) OVER() AS total
      FROM package_notes c
      JOIN bot_users u ON c.author = u.id
      LEFT JOIN bot_packages p ON c.package = p.id
     WHERE 1 = 1 } . join(' ', @sql) . qq{
     ORDER BY $relevance c.id DESC
     LIMIT ? OFFSET ?
  };

  my $rows = $self->pg->db->query($sql, @args, @order, $limit, $offset)->hashes->to_array;
  return paginate($rows, {offset => $offset});
}

sub counts ($self, $package_name) {
  return $self->pg->db->query(
    'SELECT COUNT(*)::int AS total,
            COUNT(*) FILTER (WHERE lawyer_only = true)::int AS lawyer_only,
            COUNT(*) FILTER (WHERE pinned = true)::int AS pinned
       FROM package_notes WHERE family = ' . FAMILY_OF, family_of($package_name)
  )->hash;
}

sub relevant_count ($self, $package_name, $package_id, $checksum, %opts) {
  my $row      = {id => $package_id, name => $package_name, checksum => $checksum};
  my $relevant = $self->relevant_notes([$row], %opts)->{$package_id};
  return $relevant ? $relevant->{count} : 0;
}

# One query for a whole page of reviews, so a listing can show a note icon without a query per row.
# Returns {package id => {count, review, ai}}, reviews without a relevant note absent entirely.
sub relevant_notes ($self, $rows, %opts) {
  return {} unless @$rows;

  my $lawyer = $opts{include_lawyer_only} ? '' : 'AND c.lawyer_only = false';
  my $sql    = 'SELECT r.id, COUNT(*)::int AS count, bool_or(c.tags @> ?::text[]) AS review,
                       bool_or(c.tags @> ?::text[] AND c.ai_assisted) AS ai, bool_or(c.limitation) AS limitation
                  FROM unnest(?::bigint[], ?::text[]) AS r(id, checksum)
                  JOIN bot_packages rp ON rp.id = r.id
                  JOIN package_notes c ON c.family = rp.family
                  LEFT JOIN bot_packages np ON c.package = np.id
                 WHERE ' . relevance_predicate('r') . " $lawyer GROUP BY r.id";

  my $results
    = $self->pg->db->query($sql, [REVIEW_TAG], [REVIEW_TAG], [map { $_->{id} } @$rows], [map { $_->{checksum} } @$rows])
    ->hashes;

  my %relevant;
  for my $row ($results->each) {
    $relevant{$row->{id}} = {count => $row->{count}, map { $_ => $row->{$_} ? 1 : 0 } qw(review ai limitation)};
  }
  return \%relevant;
}

# Newest note id that carries $tag AND is relevant to the given review (native or
# identical license report), or undef. Powers the server-side idempotency guard
# in cavil_create_note: a relevant tagged note means this exact report (or one
# with identical license findings) was already annotated, so a re-run must skip.
# Pinning deliberately does not widen this the way it widens relevant_only: the
# question here is "was this report annotated", and a pinned note from an
# unrelated report would suppress the annotation that report never got.
sub relevant_tagged_note ($self, $package_name, $package_id, $checksum, $tag, %opts) {
  my @sql  = ('c.family = ' . FAMILY_OF, 'c.tags @> ?::text[]');
  my @args = (family_of($package_name), [$tag]);
  push @sql, 'c.lawyer_only = false' unless $opts{include_lawyer_only};
  if (defined $checksum) {
    push @sql, '(c.package = ? OR p.checksum = ?)';
    push @args, $package_id, $checksum;
  }
  else {
    push @sql,  'c.package = ?';
    push @args, $package_id;
  }
  my $sql = 'SELECT c.id FROM package_notes c
              LEFT JOIN bot_packages p ON c.package = p.id WHERE '
    . join(' AND ', @sql) . ' ORDER BY c.id DESC LIMIT 1';
  my $row = $self->pg->db->query($sql, @args)->hash;
  return $row ? $row->{id} : undef;
}

# Any user with a write key can post an AI note, so only those by trusted authors speak for the report. The newest
# such note per review, for the reviews matched by $where (on bot_packages r). Shared with the issue filters.
sub recommendation_sql ($db, $where) {
  my $quote = sub {
    join ',', map { $db->dbh->quote($_) } @_;
  };
  my $roles    = $quote->(@{roles_with_capability('recommend')});
  my $review   = $quote->(REVIEW_TAG);
  my $verdicts = $quote->(map {"verdict:$_"} @{REVIEW_VERDICTS()});
  my $issues   = $quote->(map { $_->[0] } @{REVIEW_ISSUES()});

  # An accept verdict has no open issue, whatever its tags say
  return qq{
    SELECT DISTINCT ON (r.id) r.id AS package_id, c.id, v.verdict, u.login AS author_login,
           'agent' = ANY(u.roles) AS bot, EXTRACT(EPOCH FROM c.created) AS created_epoch,
           CASE WHEN v.verdict = 'accept' THEN '{}'::text[] ELSE
             ARRAY(SELECT n FROM unnest(ARRAY[$issues]) WITH ORDINALITY i(n, o) WHERE 'issue:' || n = ANY(c.tags)
                    ORDER BY o)
           END AS issues
      FROM bot_packages r
      JOIN package_notes c ON c.family = r.family
      JOIN bot_users u ON c.author = u.id
      LEFT JOIN bot_packages np ON c.package = np.id
      CROSS JOIN LATERAL (SELECT substr(t, 9) AS verdict FROM unnest(c.tags) t WHERE t IN ($verdicts) LIMIT 1) v
     WHERE $where AND c.ai_assisted AND NOT c.lawyer_only AND c.tags @> ARRAY[$review]
       AND c.tags && ARRAY[$verdicts]::text[] AND u.roles && ARRAY[$roles]::text[]
       AND (c.package = r.id OR np.checksum = r.checksum)
     ORDER BY r.id, c.id DESC
  };
}

# Returns {package id => recommendation}, one query for a whole page of reviews
sub ai_recommendations ($self, $ids) {
  return {} unless @$ids;
  my $db   = $self->pg->db;
  my $recs = $db->query(recommendation_sql($db, 'r.id = ANY(?)'), $ids)->hashes;
  my %by_id;
  for my $rec (@$recs) {
    my $id = delete $rec->{package_id};
    $rec->{issues} = review_issues($rec->{issues});
    $rec->{issue}  = $rec->{issues}[0];
    $by_id{$id}    = $rec;
  }
  return \%by_id;
}

# Shape checks plus the spec of the reserved "verdict:" and "issue:" namespaces. Only AI-assisted review notes
# must carry a verdict, a human "review" note is the reviewer's own word.
sub validate_note_tags ($tags, $ai_assisted = 0) {
  my ($clean, $error) = validate_tags($tags);
  return (undef, $error) if $error;

  my (%seen, @tags);
  for my $tag (map { /^(?:verdict|issue):/i ? lc : $_ } @$clean) {
    push @tags, $tag unless $seen{$tag}++;
  }

  my %allowed = (verdict => REVIEW_VERDICTS, issue => [map { $_->[0] } @{REVIEW_ISSUES()}]);
  for my $tag (grep {/^(?:verdict|issue):/} @tags) {
    my ($space, $value) = split /:/, $tag, 2;
    next if grep { $_ eq $value } @{$allowed{$space}};
    return (undef, qq{Unknown $space "$value", allowed: } . join(', ', @{$allowed{$space}}));
  }

  my @verdicts = grep {/^verdict:/} @tags;
  return (undef, 'A note can have only one verdict')             if @verdicts > 1;
  return (undef, 'A verdict needs the "' . REVIEW_TAG . '" tag') if @verdicts  && !$seen{+REVIEW_TAG};
  return (undef, 'Issues need a verdict')                        if !@verdicts && grep {/^issue:/} @tags;
  return (undef, 'A "' . REVIEW_TAG . '" note needs a verdict, allowed: ' . join(', ', @{REVIEW_VERDICTS()}))
    if $ai_assisted && $seen{+REVIEW_TAG} && !@verdicts;
  return (undef,  'An accept verdict has no issues') if $seen{'verdict:accept'} && grep {/^issue:/} @tags;
  return (\@tags, undef);
}

# Issue names (all without) to display objects, worst first
sub review_issues ($names = undef) {
  my %want = map { $_ => 1 } @{$names // [map { $_->[0] } @{REVIEW_ISSUES()}]};
  return [map { {name => $_->[0], label => $_->[1], owner => $_->[2], description => $_->[3]} }
    grep { $want{$_->[0]} } @{REVIEW_ISSUES()}];
}

# Issue names an owner (or the name itself) stands for in the issue filters
sub review_issue_names ($value) {
  return [$value] if $ISSUES{$value};
  return [map { $_->[0] } grep { $_->[2] eq $value } @{REVIEW_ISSUES()}];
}

use constant CANDIDATE_SQL => "c.ai_assisted AND c.tags @> ARRAY['"
  . REVIEW_TAG
  . "'] AND NOT c.pinned AND NOT c.limitation AND NOT c.lawyer_only";

# An AI review note is superseded unless a live review still relies on it, as its recommendation or as the newest
# review note the idempotency guard and the "without review note" listings see
sub superseded_review_notes ($self) {
  my $db = $self->pg->db;
  return $db->query(_superseded_sql($db, 'SELECT c.id, c.family, c.package_name'))->hashes->to_array;
}

sub remove_superseded_review_notes ($self) {
  return _remove_superseded($self->pg->db);
}

# Superseded notes go first, or deleting a review's newest note would bring up an older one and keep it "noted"
sub remove_oldest_review_notes ($self, $limit) {
  my $db         = $self->pg->db;
  my $tx         = $db->begin;
  my $superseded = _remove_superseded($db);
  my $oldest     = $db->query(
    'DELETE FROM package_notes WHERE id IN (SELECT c.id FROM package_notes c WHERE '
      . CANDIDATE_SQL
      . ' ORDER BY c.id LIMIT ?)',
    $limit
  )->rows;
  $tx->commit;
  return {superseded => $superseded, oldest => $oldest};
}

sub ai_review_coverage ($self) {
  my $db       = $self->pg->db;
  my $coverage = $db->query(
    q{SELECT r.state = 'new' AS open, COUNT(*)::int AS total, COUNT(*) FILTER (WHERE r.id IN (
               SELECT p.id FROM bot_packages p
                 JOIN package_notes c ON c.family = p.family
                 LEFT JOIN bot_packages np ON c.package = np.id
                WHERE NOT p.obsolete AND NOT p.ephemeral AND } . relevance_predicate('p') . q{
                  AND NOT c.lawyer_only AND c.tags @> ?::text[]))::int AS noted
        FROM bot_packages r WHERE NOT r.obsolete AND NOT r.ephemeral GROUP BY 1}, [REVIEW_TAG]
  )->hashes;

  my $verdicts = $db->query(
    q{SELECT COALESCE(rec.verdict, 'none') AS verdict, COUNT(*)::int AS count
        FROM bot_packages r
        LEFT JOIN (}
      . recommendation_sql($db, "r.state = 'new' AND NOT r.obsolete AND NOT r.ephemeral")
      . q{) rec ON rec.package_id = r.id
       WHERE r.state = 'new' AND NOT r.obsolete AND NOT r.ephemeral GROUP BY 1}
  )->hashes;

  my %scope = (open => {total => 0, noted => 0}, decided => {total => 0, noted => 0});
  $scope{delete $_->{open} ? 'open' : 'decided'} = $_ for @$coverage;
  return {%scope, verdicts => {map { $_->{verdict} => $_->{count} } @$verdicts}};
}

sub stats ($self) {
  my $coverage = $self->ai_review_coverage;
  my $db       = $self->pg->db;
  my $notes    = $db->query(
    'SELECT COUNT(*)::int AS total, COUNT(*) FILTER (WHERE ai_assisted AND tags @> ?::text[])::int AS ai_review,
            COUNT(*) FILTER (WHERE pinned)::int AS pinned, COUNT(*) FILTER (WHERE limitation)::int AS limitations
       FROM package_notes', [REVIEW_TAG]
  )->hash;
  $notes->{superseded}
    = $db->query('SELECT COUNT(*)::int AS n FROM (' . _superseded_sql($db, 'SELECT c.id') . ') s')->hash->{n};

  return {notes => $notes, %$coverage};
}

sub _remove_superseded ($db) {
  return $db->query('DELETE FROM package_notes WHERE id IN (' . _superseded_sql($db, 'SELECT c.id') . ')')->rows;
}

sub _superseded_sql ($db, $select) {
  my $candidate = CANDIDATE_SQL;
  return qq{
    WITH keep AS (
      SELECT id FROM (${\recommendation_sql($db, 'NOT r.obsolete')}) rec
      UNION
      (SELECT DISTINCT ON (r.id) c.id
        FROM bot_packages r
        JOIN package_notes c ON c.family = r.family
        LEFT JOIN bot_packages np ON c.package = np.id
       WHERE NOT r.obsolete AND $candidate AND (c.package = r.id OR np.checksum = r.checksum)
       ORDER BY r.id, c.id DESC)
    )
    $select FROM package_notes c WHERE $candidate AND c.id NOT IN (SELECT id FROM keep)
  };
}

sub remove ($self, $id, $actor = undef) {
  my $db = $self->pg->db;
  my $tx = $db->begin;
  my $note
    = $db->query('DELETE FROM package_notes WHERE id = ? RETURNING id, package_name, body AS "from", limitation', $id)
    ->hash;
  _audit_limitation($db, 'removed', $actor, $note) if $note && $note->{limitation};
  $tx->commit;
  return $note ? 1 : 0;
}

sub edit ($self, $id, $body, $tags = undef, $actor = undef) {
  my $found = do {
    my $db  = $self->pg->db;
    my $tx  = $db->begin;
    my $old = $db->query('SELECT package_name, body, limitation FROM package_notes WHERE id = ? FOR UPDATE', $id)->hash;
    if ($old) {
      $db->query('UPDATE package_notes SET body = ?, tags = COALESCE(?, tags), edited = now() WHERE id = ?',
        $body, $tags, $id);
      _audit_limitation($db, 'edited', $actor,
        {id => $id, package_name => $old->{package_name}, from => $old->{body}, to => $body})
        if $old->{limitation} && $old->{body} ne $body;
      $tx->commit;
    }
    $old;
  };
  return $found ? $self->find($id) : undef;
}

# Pinning is curation, not an edit; preserve the content timestamp.
sub set_pinned ($self, $id, $pinned) {
  my $rows
    = $self->pg->db->query('UPDATE package_notes SET pinned = ? WHERE id = ? RETURNING id', $pinned ? 1 : 0, $id)->rows;
  return undef unless $rows;
  return $self->find($id);
}

sub pinned_count ($self, $package_name) {
  return $self->pg->db->query(
    'SELECT COUNT(*)::int AS pinned FROM package_notes WHERE family = ' . FAMILY_OF . ' AND pinned',
    family_of($package_name))->hash->{pinned};
}

sub _relevant_only ($sql, $args, $opts) {
  push @$sql,
    'AND (c.pinned OR c.limitation OR c.package = ?' . (defined $opts->{checksum} ? ' OR p.checksum = ?)' : ')');
  push @$args, $opts->{package_id}, defined $opts->{checksum} ? $opts->{checksum} : ();
}

sub _query ($self, $extra_sql, $extra_args, $tail_sql = '', $tail_args = []) {
  my $sql = qq{
    SELECT c.id, c.body, c.lawyer_only, c.ai_assisted, c.pinned, c.limitation, c.tags,
           c.package AS package_id, c.package_name, c.author AS author_id,
           u.login AS author_login, u.roles AS author_roles,
           EXTRACT(EPOCH FROM c.created) AS created_epoch,
           EXTRACT(EPOCH FROM c.edited)  AS edited_epoch,
           p.state AS package_state, p.obsolete AS package_obsolete,
           p.external_link AS package_external_link, p.checksum AS package_checksum
      FROM package_notes c
      JOIN bot_users u ON c.author = u.id
      LEFT JOIN bot_packages p ON c.package = p.id
     WHERE 1 = 1 $extra_sql $tail_sql
  };
  return $self->pg->db->query($sql, @$extra_args, @$tail_args)->hashes->to_array;
}

1;
