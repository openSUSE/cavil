# Cavil User API

## Contents

- [Authentication](#authentication)
- [MCP API](#mcp-api)
- [Agent Skills](#agent-skills)
- [REST API](#rest-api)

## Authentication

All user API endpoints use bearer tokens you can generate in the **API keys** section of **Settings**, which you find
in the account menu after logging into Cavil.
These bearer tokens are passed with every request via the `Authorization` header.

```
GET /api/v1/whoami
Authorization: Bearer generated_api_key_here
Accept: application/json
```

Authentication failures will result in a `403` response.

```
HTTP/1.1 403 Forbidden
Content-Length: 123
Content-Type: application/json
{
  "error": "It appears you have insufficient permissions for accessing this resource"
}
```

You can use any HTTP user-agent to access API endpoints, `curl` for example is great for testing purposes:

```
$ curl -H 'Authorization: Bearer generated_api_key_here' https://legaldb.suse.de/api/v1/whoami
...
```

## MCP API

The [Model Context Protocol](https://modelcontextprotocol.io/) (MCP) is a standard that allows Large Language Models
(LLMs) to interact with web services. MCP is supported natively by Cavil. An MCP endpoint is available with API key
authentication under the path `/mcp`.

Many features have access restrictions, and which are available to you will depend on the type of API key being used
(read-only or read-write), and which roles your user account has assigned.

**Important**: Embargoed package updates cannot be processed with AI and are completely hidden from MCP tools. That
means you have to manually review them in the UI.

Cavil supports the OAuth login from the MCP authorization specification. Clients with OAuth support only need the URL
`https://legaldb.suse.de/mcp`: they open your browser, you log in to Cavil as usual, and you click **Allow**. There are
no API keys to create or copy. Write access and accepting/rejecting reviews are both off by default, and you can turn
them on in the same Allow dialog. Every connection appears as "<client name> (OAuth)" in the **API keys** section of **Settings**.
Deleting it there disconnects the client immediately. Some clients don't tell Cavil when you disconnect them on their
side, so this is the only reliable way to revoke access. See the [claude](#claude) section below for an example.

Clients without OAuth support can use Bearer token authentication with an API key instead. This example configuration
in the `mcp.json` format, which is commonly used by MCP clients, shows how to include a Cavil API key by setting the
Authorization HTTP header:

```
{
  "mcpServers": {
    "cavil": {
      "url": "https://legaldb.suse.de/mcp",
      "headers": {
        "Authorization": "Bearer generated_api_key_here"
      }
    }
  }
}
```

### MCP tool index

| Tool | Access | Purpose |
| --- | --- | --- |
| [`cavil_get_open_reviews`](#cavil_get_open_reviews) | Read-only | List highest-priority open reviews |
| [`cavil_search_packages`](#cavil_search_packages) | Read-only | Search packages by name, cited id, vendored component or product |
| [`cavil_get_report`](#cavil_get_report) | Read-only | Get a package's legal report |
| [`cavil_search_snippets`](#cavil_search_snippets) | Read-only | Search and aggregate snippets |
| [`cavil_search_patterns`](#cavil_search_patterns) | Read-only | Precedent research over curated patterns |
| [`cavil_test_pattern`](#cavil_test_pattern) | Read-only | Dry-run a draft or existing pattern against all snippets |
| [`cavil_get_file`](#cavil_get_file) | Read-only | Read part of a package file |
| [`cavil_list_files`](#cavil_list_files) | Read-only | List files in a package |
| [`cavil_create_note`](#cavil_create_note) | Read-write | Add an AI-assisted note |
| [`cavil_get_notes`](#cavil_get_notes) | Read-only | List notes for a package or recent notes |
| [`cavil_accept_review`](#cavil_accept_review) | Read-write | Accept a legal review |
| [`cavil_reject_review`](#cavil_reject_review) | Read-write | Reject a legal review |
| [`cavil_propose_ignore_snippet`](#cavil_propose_ignore_snippet) | Read-write | Propose ignoring a snippet |
| [`cavil_propose_license_pattern`](#cavil_propose_license_pattern) | Read-write | Propose a license pattern |
| [`cavil_propose_ignore_glob`](#cavil_propose_ignore_glob) | Read-write | Propose a file exclusion glob |
| [`cavil_create_snippet`](#cavil_create_snippet) | Read-write | Capture a line range as a new snippet |
| [`cavil_report_missing_license`](#cavil_report_missing_license) | Read-write | Report an unrecognized license |

### MCP tools

#### cavil_get_open_reviews

Get a paginated list of highest priority open reviews, each reporting whether a `review` tagged note already applies
to its report and listing its tags (including a `CVE` tag for updates that fix a security issue).

- **Required Roles**: `user` (read-only)
- `search`: Filter results by package name, checksum, or external link. (string, optional)
- `limit`: Maximum number of reviews to return. Defaults to `20`, maximum `100`. (number, optional)
- `offset`: Number of reviews to skip for pagination. Defaults to `0`. (number, optional)
- `min_priority`: Minimum package priority to include. Defaults to `1`, maximum `10`. (number, optional)
- `without_review_note`: Only return reviews no `review` tagged note applies to yet. Defaults to `false`.
  (boolean, optional)

#### cavil_search_packages

Search all packages (any review state) by name, by any cited id, by a vendored component they ship or by product.
Each result reports whether a `review` tagged note already applies to its report. Embargoed packages are always
excluded, obsolete ones unless searching by id.

- **Required Roles**: `user` (read-only)
- `name`: Package name, finds every package of its [family](Architecture.md#package-families). (string, optional)
- `id`: Any id as it was cited, like the `q` parameter of [Locate Reports](#locate-reports). Lists every package it may
  refer to, with all its links, closed ones marked. (string, optional)
- `component`: Case-insensitive substring matched against a vendored component's name and its purl, e.g. `lodash` or
  `pkg:npm/lodash@4.17.20`. Matching components are attached to each result. (string, optional)
- `product`: Product or codestream name, lists every package it currently ships in any review state. Takes precedence
  over the other filters. (string, optional)
- `without_review_note`: Only return packages no `review` tagged note applies to yet. Defaults to `false`.
  (boolean, optional)
- `limit`: Maximum number of packages to return. Defaults to `25`, maximum `100`. (number, optional)
- `offset`: Number of packages to skip for pagination. Defaults to `0`. (number, optional)

#### cavil_get_report

Get legal report for a specific package. Unresolved snippets are summarised as a top-by-impact rollup; use
`cavil_search_snippets` for the full list and per-snippet detail. A **Review History** section lists the last five
decisions on other versions of the package and its package family (named when it is another name), with the reviewer's
result and whether the report was identical, and licenses or unresolved files this version added compared with the
closest earlier review are marked `NEW`. Decisions on embargoed versions are never listed.

- **Required Roles**: `user` (read-only)
- `package_id`: ID of package to get report for. (number, required)
- `url_limit`: Maximum number of URLs to include (occurrence-ordered). Defaults to `10`, `0` omits the section.
  (number, optional)
- `email_limit`: Maximum number of email addresses to include (occurrence-ordered). Defaults to `10`, `0` omits the
  section. (number, optional)
- `components_limit`: Vendored components to list. Past it the section becomes a license tally plus the components
  that are not plainly permissive (risk above 2, or a license Cavil has no pattern for). Defaults to `50`, `0` omits
  the section. (number, optional)

#### cavil_search_snippets

Query the unresolved-snippet backlog: filter by resolution, package, license, or full text; aggregate identical
snippets by impact; or list individual occurrences with per-snippet detail.

- **Required Roles**: `user` (read-only)
- `resolution`: One of `unresolved` (default), `reported` (has an open missing-license report, whatever its resolution
  - reporting a snippet Cavil auto-resolved is a valid correction), `fold`, `clear`, `overlap`, `covered`, `any`.
  (string, optional)
- `group`: `text` (default, impact-ranked distinct snippets) or `none` (individual occurrences with
  overlaps/keywords/covered-by detail). (string, optional)
- `order`: For `group=text`, one of `occurrences` (default), `packages`, `risk`, `recent`. (string, optional)
- `package_id`: Scope to one package; omit for fleet-wide. (number, optional)
- `snippet_id`: Only this snippet; with `group=none` it lists the snippet's verbatim text and every occurrence.
  (number, optional)
- `license`: Filter by the snippet's closest license name. (string, optional)
- `search`: Full-text search over snippet bodies only, not the surrounding file text. Every word must appear; a
  `"quoted phrase"` matches the exact wording. (string, optional)
- `limit`: Maximum number of rows to return. Defaults to `20`, maximum `100`. (number, optional)
- `offset`: Number of rows to skip for pagination. Defaults to `0`. (number, optional)

#### cavil_search_patterns

Query the curated license patterns. With a subject it answers "what does Cavil already say about this text?": the
patterns matching inside it plus near-variants, with a verdict (`consensus`, `conflict`, `partial` or `none`) and
the close variants classified differently (dissent). Without a subject it lists patterns by filter or runs a report.

- **Required Roles**: `user` (read-only)
- `snippet_id`: Subject snippet; requires `package_id`, embargoed packages are refused. (number, optional)
- `package_id`: Package the snippet belongs to. (number, optional)
- `text`: Subject text, e.g. a draft pattern or a file excerpt. (string, optional)
- `pattern_id`: Subject pattern; returns the most similar other patterns. (number, optional)
- `report`: `inconsistent_risk` lists licenses whose patterns disagree on risk. (string, optional)
- `license`, `risk`, `flag` (`patent`, `trademark`, `export_restricted`, `cla`, `eula`, `full_license_text`),
  `catch_all`, `search` (pattern substring), `min_skip` (widest `$SKIPn` at least n): Filters. (optional)
- `limit`: Maximum number of rows to return. Defaults to `20`, maximum `100`. (number, optional)
- `offset`: Number of rows to skip for pagination. Defaults to `0`. (number, optional)

#### cavil_test_pattern

Dry-run a pattern: how many snippets and packages it would match, up to 5 samples with the words each `$SKIPn`
swallowed, and the most similar existing patterns. Candidates are prefiltered by full-text search on the pattern's
longest words (at most 1000 candidates). Occurrence and package counts stop at 10000 and 1000, and the whole dry run
has a 10 second statement timeout, so it is safe on a production-sized database; a `+` marks a lower bound. Only
snippets containing the whole pattern count, so a pattern longer than the snippets it targets (a whole license body)
shows few matches here but matches every file holding the text on re-index.

- **Required Roles**: `user` (read-only)
- `pattern`: Draft pattern text. (string, optional)
- `pattern_id`: Existing pattern to test instead. (number, optional)
- `package_id`: Restrict the dry run to one package. (number, optional)

#### cavil_get_file

Get content of a specific file in the package. Lines longer than 8000 bytes are cut there and end with a
`[line truncated, 8000 byte limit]` marker.

- **Required Roles**: `user` (read-only)
- `package_id`: ID of package to read file from. (number, required)
- `file_path`: Path to file inside the package checkout. (string, required)
- `start_line`: First line to read. Defaults to `1`. (number, optional)
- `end_line`: Last line to read. Defaults to `100` and maximum range is 1000 lines. (number, optional)

#### cavil_list_files

List files in the package. Past 1000 matching files it returns the total and the first 1000.

- **Required Roles**: `user` (read-only)
- `package_id`: ID of package to list files from. (number, required)
- `file_glob`: Optional glob pattern used to filter listed files. Defaults to `*` (all files). (string, optional)

#### cavil_create_note

Create a public note for a specific package, marked as AI-assisted.

- **Required Roles**: `user` (read-write)
- `package_id`: ID of package to add a note to. (number, required)
- `body`: Note body in Markdown format. (string, required)
- `verdict`: Review recommendation, `accept`, `needs-human-review` or `reject`; makes the note a review note. (string,
  optional)
- `issues`: Every open issue the review names, from `license-change`, `non-free`, `license-policy`, `compatibility` and
  `pkg-fix`; only with a verdict other than `accept`. (array of strings, optional)
- `tags`: Array of tag strings, at most 32 characters each and 16 per note. (array of strings, optional)
- `skip_if_existing_tag`: Skip the write if a note with this tag already applies to the report, making the call
  idempotent. (string, optional)

`verdict` and `issues` are stored as the tags `review`, `verdict:<value>` and `issue:<value>`, the fixed vocabulary
every Cavil feature reads, so any agent that uses them works with the report page, the review listings and the product
statistics. Unknown values are rejected with the allowed list, and an AI-assisted `review` note always needs a verdict.
The newest review note for a report is shown as its recommendation when its author has the `manager`, `admin`, `lawyer`
or `agent` role.

#### cavil_get_notes

Get a paginated list of notes for a specific package, optionally filtered by tags. Notes a reviewer has pinned are
marked `[pinned]`, sort first, and are always returned regardless of `relevant_only`. Notes marked `[limitation]` are
limitations a lawyer set for every version of this package and its package family, they sort first as well. Notes are
shared across the package family. Without `package_id` it lists the most recent notes across all packages instead,
newest first, each naming the package it was written on and its review state. Notes written on embargoed packages are
left out.

- **Required Roles**: `user` (read-only)
- `package_id`: ID of package to list notes for. (number, optional)
- `tags`: Return only notes carrying all of the given tags. (array of strings, optional)
- `relevant_only`: When `true`, return only notes that apply to this report, requires `package_id`. Defaults to
  `false`. (boolean, optional)
- `limit`: Maximum number of notes to return. Defaults to `20`, maximum `100`. (number, optional)
- `offset`: Number of notes to skip for pagination. Defaults to `0`. (number, optional)

#### cavil_accept_review

Accept a legal review for a specific package. Packages with limitations always need a human review and are refused.

- **Required Roles**: `manager`, `lawyer` or `admin` (read-write)
- **Also requires**: the API key was created with the "Allow accept/reject of reviews" option enabled.
- `package_id`: ID of package to accept. (number, required)
- `reason`: Reason for package acceptance. (string, optional)

#### cavil_reject_review

Reject a legal review for a specific package. Packages with limitations always need a human review and are refused.

- **Required Roles**: `lawyer` or `admin` (read-write)
- **Also requires**: the API key was created with the "Allow accept/reject of reviews" option enabled.
- `package_id`: ID of package to reject. (number, required)
- `reason`: Reason for package rejection. (string, required)

#### cavil_propose_ignore_snippet

Propose to ignore a specific snippet in the legal review.

- **Required Roles**: `contributor`, `agent`, `lawyer` or `admin` (read-write)
- `package_id`: ID of package to ignore snippet for. (number, required)
- `snippet_id`: ID of snippet to ignore. (number, required)
- `reason`: Reason for snippet to be ignored. (string, required)

#### cavil_propose_license_pattern

Propose a license pattern. If the license already exists, the pattern is added to it and the proposal lands on the
admin **Change Proposals** page, inheriting risk and flags from one of the license's existing risk levels. A license
whose patterns all share one risk is inherited silently. Catch-alls like `Any Proprietary` usually span several levels,
and guessing one could file restrictive terms at risk 1, so there the call fails with a list of the levels (pattern
count and an example pattern each) and must be repeated with `risk` set to one of them. The success message echoes the
license and risk that were filed. If the license is unknown, pass an integer `risk` to propose introducing it as a new
license; that proposal lands on the lawyers' **Missing Licenses** page to ratify.

- **Required Roles**: `contributor`, `agent`, `lawyer` or `admin` (read-write)
- `package_id`: ID of the package the snippet belongs to. (number, required)
- `snippet_id`: ID of the snippet the pattern is derived from. (number, required)
- `pattern`: License pattern text; must match the snippet. (string, required)
- `license`: License expression or SPDX identifier. (string, required)
- `reason`: Why this is the license (shown as the proposal's rationale). (string, required)
- `risk`: For an existing license, one of its existing risk levels (0-9); required when it has more than one. For a new
  (unknown) license, the researched risk level 1-7, or 8 (Unrated) when it cannot be placed on the scale; required.
  (number, optional)
- `patent`, `trademark`, `export_restricted`, `cla`, `eula`: Flags describing a new license. (boolean, optional)

#### cavil_propose_ignore_glob

Propose a file path glob to exclude whole files from scanning system-wide.

- **Required Roles**: `contributor`, `agent`, `lawyer` or `admin` (read-write)
- `package_id`: ID of package the glob is proposed from; rejected unless it matches a reported file. (number, required)
- `glob`: File path glob, e.g. `pkgname-*/testdata/*.log`. (string, required)
- `reason`: Reason the matched files should be ignored. (string, required)

#### cavil_create_snippet

Create a new snippet from a line range in a file, to capture more than an existing snippet covers (for example when an
unresolved match is only a fragment of a full license text). Returns the new snippet id, which can then be used with
`cavil_propose_license_pattern`.

- **Required Roles**: `contributor`, `agent`, `lawyer` or `admin` (read-write)
- `package_id`: ID of package the file belongs to. (number, required)
- `file_path`: Path of the file, as listed by `cavil_list_files`. (string, required)
- `start_line`: First line of the snippet. (number, required)
- `end_line`: Last line of the snippet. (number, required)

#### cavil_report_missing_license

Report a snippet as genuine license text that cannot be confidently patterned, so a lawyer can author the real
pattern (it lands on the Missing Licenses review queue).

- **Required Roles**: `contributor`, `agent`, `lawyer` or `admin` (read-write)
- `package_id`: ID of package the snippet belongs to. (number, required)
- `snippet_id`: ID of snippet to report as a missing license. (number, required)
- `reason`: Reason the snippet needs human review. (string, required)

### Agent Skills

An [Agent Skill](https://agentskills.io) is a short, pre-written instruction sheet that tells an AI agent exactly how
to perform a recurring legal-review task in Cavil. Think of it like a checklist a colleague would follow: when you ask
the agent to "review report 472890" with a skill enabled, it knows which Cavil tools to use, what to look at, what
recommendation styles are acceptable, and what _not_ to do (like never accept or reject a review on your behalf).

You don't need to write or edit the skill files yourself. They ship inside this repository under
[`examples/skills/`](../examples/skills/), ready to be downloaded and dropped into a folder on your laptop. After that,
running one is as simple as typing a short command at the agent prompt.

#### What each bundled skill does

- **[cavil-review-note](../examples/skills/cavil-review-note/)** - produces a short advisory note on a package review
  and posts it to the Notes tab, tagged `review`. The note tells you the AI's recommendation
  (**ACCEPT** / **REJECT** / **NEEDS HUMAN REVIEW**), a few specific things to look at, and how confident the AI is.
  **The skill never accepts or rejects the review itself** - that decision stays with you. Run it interactively on
  packages you're about to read, or kick it off against the whole backlog each morning so you arrive at your desk
  with a curated reading list. Scheduled runs like that belong under a dedicated bot account rather than your own API
  key; the [Setup](Setup.md) guide shows how to create one. Most reviewers will want to learn this skill first.

  When the report carries a **Legal Review Notices from Packagers** section, the skill treats it as claims to check
  rather than as an answer, and the note tells you which ones it confirmed and which it could not. That matters
  because such a notice is usually derived from package metadata (`cargo tree`, `package.json`), which cannot see the
  license headers inside individual files - so an honest notice can still miss something the scan found.

  Without an agent that can reach Cavil, the [AI review dossier](#retrieve-ai-review-dossiers) on the report page
  carries the evidence the skill would have fetched, for any AI you can upload a file to. It brings no review method
  of its own; the skill's `SKILL.md` makes a good starting point for your own prompt.

- **[cavil-review-note-batch](../examples/skills/cavil-review-note-batch/)** - runs cavil-review-note over many reviews
  at once: every open review, or every package of a product (`/cavil-review-note-batch product <name>`), optionally
  with extra tags such as `model:<name>`. Each review runs in its own subagent, so quality does not drop as the batch
  grows, and you get back a one-line result per package. It needs an agent that supports subagents and stops if yours
  does not.

- **[cavil-review](../examples/skills/cavil-review/)** - walks you through a full review of one package end to end, and
  (only if you confirm) actually accepts or rejects it. Use this when you're sitting at your desk working on a single
  package interactively, not for unattended backlog runs.

- **[cavil-refine](../examples/skills/cavil-refine/)** - complex skill that is not recommended to be used with models
  less capable than Claude Opus 4.8. Helps clean up the license database by proposing new license patterns, marking
  irrelevant snippets to be ignored, or proposing globs to exclude whole fixture/data files, so future reviews of
  similar packages have fewer false positives. Licenses it can name but Cavil lacks are researched and proposed as new
  licenses with a risk. Run `/cavil-refine reported` to sweep the backlog of *reported* missing licenses instead: the
  confident cases land on the **Missing Licenses** page as one-click **Approve** cards, and anything it cannot identify
  is left as a standing report for a human. The proposals still need a human to approve them in the admin UI.

- **[cavil-license-research](../examples/skills/cavil-license-research/)** - researches a single license that Cavil does
  not recognise yet - a license name, an unfamiliar SPDX identifier, or the license text behind an unresolved snippet -
  and writes an advisory assessment that recommends where it belongs on Cavil's risk scale, which flags it should carry,
  and what a lawyer should still check, all backed by cited sources. Use it before teaching Cavil a new license, for
  example when a **Missing Licenses** report names an identifier you don't know. **The skill never writes anything to
  Cavil** - you still author the pattern and set the risk yourself. Because it only reads, this is the one bundled skill
  that works with a **read-only** API key.

#### Setting up a skill on your own laptop

You can do this end to end yourself. Three one-time steps:

1. **Create a Cavil API key.** Log into the Cavil web UI, open **Settings** from your user menu, and in the **API keys** section create a
   **read-write** key - four of the bundled skills write something back (notes, decisions, or pattern proposals), and a
   read-write key also works for the read-only `cavil-license-research`, so one key covers them all. Copy the generated
   key somewhere safe and treat it like a password. Anything the AI does with this key shows up under your name in
   Cavil, so don't share it.

2. **Install an AI agent that supports MCP.** Pick one from the [3rd Party MCP Clients](#3rd-party-mcp-clients) section
   below. Claude Code is the easiest starting point for most reviewers - its install page at
   <https://code.claude.com/docs/en/quickstart> walks you through it. After installing, follow the matching
   sub-section in this document to tell the agent how to talk to Cavil with your API key (a single `claude mcp add ...`
   command for Claude Code, similar one-liners for Gemini CLI, opencode, and goose).

3. **Download the skill folders and put them in the right place.** From the [Cavil GitHub repository](https://github.com/openSUSE/cavil)
   you need the four folders under `examples/skills/`: `cavil-review-note`, `cavil-review`, `cavil-refine`, and
   `cavil-license-research`. The
   easiest way to grab them is to download the repository as a ZIP (the green "Code" button on GitHub → "Download ZIP"),
   unzip it, and then move each folder into your agent's skills directory:

   - **Claude Code**: copy each folder into `~/.claude/skills/` (on Windows: `%USERPROFILE%\.claude\skills\`). Create
     that folder first if it doesn't exist yet. The final paths should look like `~/.claude/skills/cavil-review-note/`.
   - **Gemini CLI**: same idea, but the folder is `~/.gemini/skills/`.
   - **opencode / goose**: see those clients' own documentation for the skills-directory location - they evolve
     faster than this doc; the rest of the workflow is identical.

After those three steps, restart the agent. Every time you launch it from then on it picks the skill up automatically.
You invoke it by typing `/cavil-review-note` (or `/cavil-review`, `/cavil-refine`, `/cavil-license-research`)
followed by what you'd like reviewed.

**Troubleshooting.** If `/cavil-review-note` doesn't appear in the agent's auto-complete, the most common causes are
(a) the folder name is wrong (it must match exactly, including the dash), (b) the folder is in the wrong place
(`~/.claude/skills/cavil-review-note/SKILL.md` must exist), or (c) the agent was already running when you copied the
files - restart it. If the skill runs but the agent says it can't see Cavil, the MCP setup from step 2 isn't active;
re-run the `mcp add` command and double-check the API key was pasted correctly.

#### Example uses for cavil-review-note

**Take a look at one specific package.** When a maintainer pings you about a particular update and you want a quick
second opinion before opening the report:

```
/cavil-review-note 472890
```

You can also pass the package name if you can't remember the id:

```
/cavil-review-note perl-Mojo-JWT
```

The agent looks the package up, checks whether it has already left a `review` note (and skips it if so, to avoid
duplicates), otherwise reads the report and posts a short note for you. You then open the report in your browser, read
the note in the Notes tab, and make the call.

**Clear the top of the backlog before standup.** Same idea, but you let the agent walk the backlog and write notes for
the highest-priority reviews so you arrive at your desk with a curated reading list:

```
/cavil-review-note process the top 20 open reviews with priority 5 or higher
```

Each new package gets its own advisory note. Packages that already have a `review` note from a previous run are
skipped, so you can re-issue this command every morning without the agent re-doing work.

**Cover everything a product ships.** The same sweep also works for reviews that were already accepted or rejected,
for example to get a second look at a whole product before a release:

```
/cavil-review-note write review notes for all reviews in product openSUSE:Factory that have none yet
```

Reviews with an identical license report share one note, so the agent writes one per distinct report and a re-run only
picks up what is new. Run it after the daily backlog run, so open reviews always come first.

**Re-check a package after something changed.** Maybe the package was re-indexed against a freshly added license
pattern, or you got a smarter model since the last note was written, and you want the AI to take another look:

```
/cavil-review-note re-review perl-Mojolicious even if a review note already exists
```

This is the explicit "redo" override. Without that phrase the agent assumes the existing note still applies and skips.

**What you'll see in the Notes tab.** Every note left by this skill is tagged `review` (the small grey chip in the
note header) and marked **AI assisted** (the blue badge). Click any note for the full body. Notes are advisory only -
nothing changes the package state until a human reviewer accepts or rejects it in the normal UI.

**What you'll see on the report.** The recommendation also appears right on the report, as a small robot with a speech
bubble below "why this needs review" (for example "I recommend accepting this review."). Click it to jump to the full
note. It shows the newest review note that applies to this exact report, written on it or on another review with an
identical license report, and only if it was written by someone who can review packages themselves (the `manager`,
`admin` and `lawyer` roles) or by a bot account (the `agent` role). Notes from anyone else stay in the Notes tab.

**What you'll see in the review listings.** When the skill does not recommend accepting, it also names every open issue
it found, and the listings show the worst one instead of "AI review" in the grey line under the report link, with a
glyph for who has to act (hover it for the others):

| Label | Who acts | Meaning |
|---|---|---|
| license change | lawyer (scales) | An update moved from open source to non-free terms |
| non-free | lawyer (scales) | Proprietary, non-commercial or source-available terms in shipped code |
| license policy | lawyer (scales) | Another license that needs a lawyer's ruling, such as AGPL, BSD-4-Clause or patent terms |
| compatibility | lawyer (scales) | Licenses that may not be combined, not shown to be separate |
| packaging fix | packager (cube) | The declared license is wrong or incomplete, or a required license text is missing |

Labels only come from a note that also shows as the recommendation on the report, whose speech bubble lists them all.
Decided reviews keep their labels, so product pages show what the AI-assisted note found. Reviews the skill recommends
accepting show "no issues" instead, the easiest reviews in the queue, and "AI review" marks any other AI-assisted review
note. The open reviews and product filters take `issue:lawyer` or `issue:packager` (or one issue name like
`issue:pkg-fix`) for one side's work, and `verdict:accept`, `verdict:needs-human-review`, `verdict:reject` or
`verdict:none` (no AI review yet). Product pages also take `state:new`, `state:accepted` or `state:rejected`.

**What you'll see on a product page.** The Insights tab counts the AI review verdicts of every package in the product,
split by where the human review stands, and how often each issue was named. Every count opens the package list with
that filter, for example `verdict:reject state:accepted` for packages that were accepted although the AI recommends
rejecting them.

If a note turns out to matter beyond the review it was written on - a standing decision about the package, a caveat
for whoever picks up the next version - lawyers and admins can **pin** it with the thumbtack in the note header.
Pinned notes are lifted out of the chronological list into a block at the top, stay there while you scroll, and keep
full contrast on every review of that package name instead of receding behind "Not relevant to this report". Ten pins
per package is the limit, so the block stays worth reading; unpin one to make room. Pins are visible to everyone the
note itself is visible to, including in the plain text report and to AI assistants.

#### Example uses for the other three skills

**cavil-review (interactive single-package review).** When you have decided to actually finish a review at your desk:

```
/cavil-review perl-Mojo-JWT
```

The agent walks you through what it found, recommends ACCEPT or REJECT, and asks for your go-ahead before calling the
accept/reject action. You stay in the driver's seat for every state change.

**cavil-refine (clean-up proposals).** When a report has lots of repeated false-positive matches and you want
the AI to propose pattern fixes that an admin can later approve:

```
/cavil-refine perl-Mojolicious
```

The proposals show up in the Cavil admin UI for review, just as if a contributor had submitted them.

**cavil-license-research (assess an unfamiliar license).** When you hit a license Cavil doesn't know yet - say a
**Missing Licenses** report names an SPDX identifier you're not sure how to rate - and you want a researched
recommendation before you author the pattern:

```
/cavil-license-research what risk level should SSPL-1.0 get?
```

You can also point it at the unresolved snippet that raised the question:

```
/cavil-license-research identify and assess the license in the missing-license report for package 472890
```

The agent researches the license on the web, reads its actual text, and writes back an assessment with a recommended
risk level and flags, the reasoning, and its sources. Nothing is written to Cavil - you take the recommendation into the
pattern editor and set the risk yourself.

#### Finding a package id

Skill examples often want a numeric package id. The id is the number in the report URL - for example, in
`https://legaldb.suse.de/reviews/details/472890` the id is `472890`. If you don't have a URL handy, you can also just
pass the package name and the agent will use `cavil_get_open_reviews` to look it up; if more than one match comes
back, it'll ask you to pick.

### 3rd Party MCP Clients

While most MCP clients will work with Cavil, we recommend the use of models specifically designed for legal
professionals.

#### gemini-cli

Once you have installed and set up [gemini-cli](https://github.com/google-gemini/gemini-cli), you can use the gemini
mcp command to add Cavil:

```
$ gemini mcp add cavil https://legaldb.suse.de/mcp -H 'Authorization: Bearer generated_api_key_here' -t http
```

After restarting gemini-cli, it will automatically discover available Cavil tools and make use of them on its own:

```
> You are a legal reviewer for SUSE Linux Enterprise. Take a look at
   report 472890 and make a recommendation if that package update
   should be accepted for distribution to customers. Don't be too
   critical of legal risks classified as low by the license scanner.

✦ I will retrieve the legal report for package ID 472890 to evaluate
  its distribution suitability.

╭────────────────────────────────────────────────────────────────────╮
│ ✓  cavil_get_report (cavil MCP Server) {"package_id":472890}     │
│                                                                  │
│    ...                                                           │
╰────────────────────────────────────────────────────────────────────╯
✦ The legal report for perl-Mojo-JWT (ID 472890) indicates that all
  identified risks are classified as "Low". The primary license is
  Artistic-1.0-Perl OR GPL-1.0-or-later, which is standard and
  acceptable for Perl modules within SUSE distributions. Since there
  are no significant changes from previous versions and no high-risk
  concerns, I recommend accepting this package update.


╭────────────────────────────────────────────────────────────────────╮
│ ✓  cavil_accept_review (cavil MCP Server) {"reason":"Standard P… │
│                                                                  │
│    ...                                                           │
╰────────────────────────────────────────────────────────────────────╯
✦ I have reviewed report 472890 for the perl-Mojo-JWT package. The
  licenses found (Artistic-1.0-Perl OR GPL-1.0-or-later) are standard
  for Perl modules and all identified risks were classified as low.
  Finding no significant issues or deviations from previous versions,
  I have accepted the review for distribution.
```

#### claude

Once you have installed and set up [Claude Code](https://code.claude.com/docs/en/quickstart), you can use the claude
mcp command to add Cavil:

```
claude mcp add --transport http cavil https://legaldb.suse.de/mcp
```

Then start claude, type `/mcp`, select **cavil** and choose **Authenticate**. Your browser opens the Cavil login, and
after you click **Allow** claude will automatically discover available Cavil tools and make use of them on its own.

If you prefer an API key, add it as a header instead:

```
claude mcp add --transport http cavil https://legaldb.suse.de/mcp --header "Authorization: Bearer generated_api_key_here"
```

#### opencode

Once you have installed and set up [opencode](https://opencode.ai/) for use with your preferred model, you can add
Cavil to the "mcp" section of the `opencode.json` config file:

```
{
  "$schema": "https://opencode.ai/config.json",
  "mcp": {
    "cavil": {
      "type": "remote",
      "url": "https://legaldb.suse.de/mcp",
      "enabled": true,
      "headers": {
        "Authorization": "Bearer generated_api_key_here"
      }
    }
  }
}
```

After restarting opencode, it will automatically discover available Cavil tools and make use of them on its own:

```
> You are a legal reviewer for SUSE Linux Enterprise. Take a look at report 476346 and make a recommendation
> if that package update should be accepted for distribution to customers. Don't be too critical of legal
> risks classified as low by the license scanner. Only give a short summary with the reason for your decision.

* cavil_get_report [package_id=476346]

Recommendation: Accept the update for distribution.

Reason: The legal report for perl-Mojolicious (report 476346) shows all detected license risks as low. The main
license findings are standard open source licenses (MIT, Artistic-2.0, BSD-3-Clause, CC-BY-SA-4.0, OFL-1.1),
which are compatible with SUSE's distribution policies. There is one unmatched keyword related to mixed license
statements, but it references recognized open source and documentation licenses only. No significant legal or
compliance barriers are present.
```

#### goose

Once you have installed and set up [goose](https://github.com/block/goose) for use with your preferred model, you can
add Cavil with the `goose configure` command:

```
$ goose configure

This will update your existing config files
  if you prefer, you can edit them directly at /home/user/.config/goose

┌   goose-configure
│
◇  What would you like to configure?
│  Add Extension
│
◇  What type of extension would you like to add?
│  Remote Extension (Streamable HTTP)
│
◇  What would you like to call this extension?
│  cavil
│
◇  What is the Streaming HTTP endpoint URI?
│  https://legaldb.suse.de/mcp
│
◇  Please set the timeout for this tool (in secs):
│  300
│
◇  Enter a description for this extension:
│  Cavil
│
◇  Would you like to add custom headers?
│  Yes
│
◇  Header name:
│  Authorization
│
◇  Header value:
│  Bearer generated_api_key_here
│
◇  Add another header?
│  No
│
└  Added cavil extension
└  Configuration saved successfully to /home/user/.config/goose/config.yaml
```

Additionally, we strongly recommend running goose in "Approve Mode", so you can carefully review all MCP tool calls
before they are performed.

```
┌   goose-configure
│
◇  What would you like to configure?
│  goose settings
│
◇  What setting would you like to configure?
│  goose mode
│
◇  Which goose mode would you like to configure?
│  Approve Mode
│
└  Set to Approve Mode - all tools and modifications require approval
```

After restarting goose, it will automatically discover available Cavil tools and make use of them on its own:

```
( O)> You are a legal reviewer for SUSE Linux Enterprise. Take a look at report 476346 and make a
recommendation if that package update should be accepted for distribution to customers. Don't be too
critical of legal risks classified as low by the license scanner. Only give a short summary with the
reason for your decision.

─── cavil_get_report | cavil ──────────────────────────
package_id: 476346

### Recommendation: Accept for Distribution

**Summary:**
The legal report for the update to `perl-Mojolicious` (version 9.420.0) indicates only low risks according
to the license scanner. All detected licenses (Artistic-2.0, BSD-3-Clause, MIT, OFL-1.1, and CC-BY-SA-4.0)
are compatible with SUSE’s distribution policies. Unmatched license keyword snippets also reference
well-known open-source licenses without red flags. There are no significant unresolved legal issues.

**Reason:**
All risk findings are classified as low or minor. No action is required beyond the routine, and the update
should be approved for release to customers.
```

## REST API

### Endpoint index

| Method | Endpoint | Description |
| --- | --- | --- |
| `GET` | [`/api/v1/whoami`](#diagnostics) | Identify the API user |
| `GET` | [`/api/v1/reports`](#locate-reports) | Locate reports by any cited id or external link |
| `GET` | [`/api/v1/search`](#search-packages) | Search packages and components |
| `POST` | [`/api/v1/packages/upload`](#submit-a-package-for-review) | Submit a source archive for review |
| `GET` | [`/api/v1/report/<package_id>.<format>`](#retrieve-license-reports) | Retrieve a legal report |
| `GET` | [`/api/v1/documents/<package_id>/spdx`](#retrieve-spdx-reports) | Retrieve an SPDX document |
| `GET` | [`/api/v1/documents/<package_id>/notice`](#retrieve-notice-files) | Retrieve a NOTICE file |
| `GET` | [`/api/v1/documents/<package_id>/dossier`](#retrieve-ai-review-dossiers) | Retrieve an AI review dossier |

### Compression

All responses larger than `860` bytes will be automatically `gzip` compressed for user-agents that include an
`Accept-Encoding: gzip` header with their requests.

```
HTTP/1.1 200 Ok
Content-Length: 123
Content-Type: application/json
Vary: Accept-Encoding
Content-Encoding: gzip
...gzip binary data...
```

### Diagnostics

`GET /api/v1/whoami`

Get information about the user this API key belongs to in JSON format.

**Request:**

```
GET /api/v1/whoami
Host: legaldb.suse.de
Authorization: Bearer generated_api_key_here
```

**Response:**

```
HTTP/1.1 200 OK
Content-Length: 24
Content-Type: application/json

{
  "id": 23,
  "user": "tester"
  "write_access": false
}
```

### Locate Reports

`GET /api/v1/reports`

Find every legal report an id may refer to. This is the same lookup as the "Find Review" search in the web UI.

**Request parameters:**

* `q` (optional): Any id as it was cited, for example `540123`, `SR#1234567`, `ibs#331002`, `pool/foo!12`, a
                  request URL or a Cavil report URL. The number matches Cavil package ids and the number of every
                  external link, current or closed. All other words narrow the results down to the reviews whose
                  link, link URL, report URL or package name contain the most of them, and are ignored when they
                  appear nowhere. Obsolete reviews are included, embargoed and ephemeral ones never.

* `external_link` (optional): Exact external link, like `obs#123`, `ibs#123`, `soo#org/package!123` or
                              `ssd#org/package!123`. Only matches open requests and packages that are not obsolete
                              or embargoed.

One of `q` or `external_link` is required. Results from `q` are ordered by relevance: open requests on reviews that
are not obsolete first, then newest first. `active` describes the request, not the review: it is `false` for closed
requests, whether the review is obsolete is the separate `obsolete` field. A request link Cavil has no record of is
`active` while the review is still pending. Links that are no request at all, like a product name, are always `active`,
and show the curated product name if there is one.

```
GET /api/v1/reports?q=SR%23123
Host: legaldb.suse.de
Authorization: Bearer generated_api_key_here
Accept: application/json

```

**Response:**

```
HTTP/1.1 200 OK
Content-Type: application/json

{"reports": [
  {
    "id": 23,
    "name": "perl-Mojolicious",
    "state": "new",
    "obsolete": false,
    "created": 1792402303,
    "links": [
      {"text": "ibs#123", "url": "https://build.suse.de/request/show/123", "active": true},
      {"text": "ibs#99", "url": "https://build.suse.de/request/show/99", "active": false}
    ]
  },
  ...
]}
```

### Search Packages

`GET /api/v1/search`

The programmatic equivalent of the web UI's search page: find packages by name, or by a vendored component
they ship. The component filter is useful for security and supply-chain triage, for example locating every
package that bundles a vulnerable dependency. Embargoed and obsolete packages are always excluded.

**Request parameters** (all optional; combine to narrow results, or omit all to page through every package):

* `name`: Package name, finds every package of its [family](Architecture.md#package-families).
* `component`: Case-insensitive substring matched against a vendored component's name and its purl.
               `lodash` matches every version, `pkg:npm/lodash@4.17.20` pins one, `pkg:npm/lodash@4.17`
               matches a prefix range.
* `limit`: Maximum number of packages to return. Defaults to `25`, maximum `100`.
* `offset`: Number of packages to skip, for pagination. Defaults to `0`.

When you search by `component`, each returned package lists the components that matched, so you can see the
exact version each one ships.

**Request:**

```
GET /api/v1/search?component=pkg:npm/lodash@4.17.19
Host: legaldb.suse.de
Authorization: Bearer generated_api_key_here
Accept: application/json
```

**Response:**

```
HTTP/1.1 200 OK
Content-Type: application/json

{
  "total": 2,
  "start": 1,
  "end": 2,
  "packages": [
    {
      "id": 23,
      "name": "some-product",
      "state": "acceptable",
      "checksum": "AbCdEf",
      "components": [
        {"purl": "pkg:npm/lodash@4.17.19", "name": "lodash", "version": "4.17.19", "type": "npm", "license": "MIT"}
      ]
    }
  ]
}
```

### Submit a Package for Review

`POST /api/v1/packages/upload`

Upload a source archive to start a standard legal review, the same pipeline the web upload form and the bot API
use. This is the entry point for a command-line or CI legal check: package your working tree into an archive,
upload it, then poll the report endpoint below. It requires a read-write key whose user holds the `upload_ephemeral`
capability (the same access level as the web upload form); other keys receive a `403`. Unless the user also holds
the `infra` capability, every submission is ephemeral (see below), whatever the `ephemeral` parameter says.

The request is `multipart/form-data`.

**Request parameters:**

* `name` (required): Package name, used for the checkout directory and queue.

* `priority` (required): Priority of this package review.

* `tarball` (required): The source archive file (tar.*, zip, and the other formats the review pipeline unpacks). Its
                        size is limited by the instance's `max_request_size` setting (250 MiB by default), which
                        `GET /api/v1/whoami` reports in bytes as `max_upload_size`.

* `checksum` (required): MD5 checksum of the archive, in lower-case hex. A mismatch is rejected with a `400`
                         `Checksum mismatch`, so a truncated upload never starts a review over incomplete sources.

* `external_link` (optional): Short string describing the source, for traceability (for example a repository URL
                              and commit).

* `ephemeral` (optional): Request a one-off report that leaves as little trace as possible. An ephemeral
                          submission runs the exact same pipeline as a normal one (same license patterns,
                          ignore rules, report formats and endpoints), but it never appears in the open
                          review backlog, the recent reviews list, package or component search, or the
                          snippet backlog, and it never influences the automatic review of normal packages.
                          It runs at a lower priority than normal uploads, so a burst of them stays out of
                          the way of day-to-day reviews. It is reachable only by the `id` returned below, via
                          the report and document endpoints. Ephemeral reviews are fully purged (row,
                          checkout and all derived data) a short, instance-configurable time after upload, so
                          fetch the report and any documents you need promptly. The `saved` object below echoes
                          `ephemeral`.

**Request:**

```
POST /api/v1/packages/upload
Host: legaldb.suse.de
Authorization: Bearer generated_api_key_here
Accept: application/json
Content-Type: multipart/form-data; boundary=...

...multipart body with name, priority, checksum, external_link and the tarball file...
```

**Response:**

Uploading the same archive under the same name again is idempotent: the existing package is returned with
`duplicate` set to `true`, and no second review is started. The `id` in `saved` is the package/review id used
with the report and document endpoints below.

```
HTTP/1.1 200 OK
Content-Type: application/json

{
  "duplicate": false,
  "saved": {
    "id": 23,
    "name": "my-project",
    "state": "new",
    "checkout_dir": "c1ffb4256878c64eb0e40c48f36d24d2",
    "priority": 5
  }
}
```

### Retrieve License Reports

`GET /api/v1/report/<package_id>.<format>`

Get legal report in plain text or JSON format. Additionally to `txt` and `json`, the extended report format used for
MCP is available with the format identifier `mcp`. That format is meant for AI, so like the MCP tools it answers `403`
for embargoed packages. Note that the exact report format is not static and will change from time to time.

While the package is still being unpacked, indexed or analyzed the endpoint returns `408`; poll until it returns
`200`. For the JSON format the `408` body carries a `stage` field (`queued`, `unpacking`, `indexing`,
`analyzing` or `finalizing`) so a client can show progress. Once ready, the JSON includes two top-level fields
for gating a CI run without a second request: `risk`, the report's maximum license risk on the 1-9 scale (the
same number the web report shows, `8` for a license nobody has rated yet, forced to `9` when there are unresolved
matches), and `acceptable_risk`, the threshold at or below which a report is considered acceptable, as admins have
set it on the Settings page.

**Request:**

```
GET /api/v1/report/23.txt
Host: legaldb.suse.de
Authorization: Bearer generated_api_key_here
```

**Response:**

```
HTTP/1.1 200 OK
Content-Length: 1024
Content-Type: text/plain

# Legal Report

Package: perl-Mojolicious
Checkout: c7cfdab0e71b0bebfdf8b2dc3badfecd
Unpacked: 341 files (2.5MiB)


## System Notice

Diff to closest match 12345

  Declared license
    removed  Artistic-2.0
    added    BSD-3-Clause
    added    MIT

  New licenses (by risk)
    1  MIT


## Licenses

### Risk 1 (Low)

* BSD-3-Clause: 30 files
* MIT: 10 files
...
```

### Retrieve SPDX Reports

`GET /api/v1/documents/<package_id>/spdx`

Get the legal report as an SPDX 3.0.1 SBOM in JSON format, following BSI TR-03183-2 (and, where the two do not
conflict, the CISA minimum elements). Note that this report may be generated on demand, and in such cases the server
will return a `408` error code until the report has been generated. Building it can take a long time for large
packages, and it is built on its own, so asking for it never delays the other documents.
These documents are meant to be saved rather than read in a browser, so the response carries
`Content-Disposition: attachment; filename="<package_id>.spdx.json"`.

**Request:**

```
GET /api/v1/documents/23/spdx
Host: legaldb.suse.de
Authorization: Bearer generated_api_key_here
```

**Response:**

```
HTTP/1.1 200 OK
Content-Type: application/json

{
  "@context": "https://spdx.org/rdf/3.0.1/spdx-context.jsonld",
  "@graph": [
    {
      "type": "CreationInfo",
      "@id": "_:creationInfo",
      "specVersion": "3.0.1",
      "created": "2026-04-26T00:06:19Z",
      "createdBy": ["http://legaldb.suse.de/spdx/23#creator"],
      "createdUsing": ["http://legaldb.suse.de/spdx/23#tool-cavil"]
    },
    {
      "type": "Tool",
      "spdxId": "http://legaldb.suse.de/spdx/23#tool-cavil",
      "creationInfo": "_:creationInfo",
      "name": "Cavil",
      "externalIdentifier": [
        {
          "type": "ExternalIdentifier",
          "externalIdentifierType": "packageUrl",
          "identifier": "pkg:generic/cavil@1.031"
        }
      ]
    },
    {
      "type": "software_Sbom",
      "spdxId": "http://legaldb.suse.de/spdx/23",
      "creationInfo": "_:creationInfo",
      "software_sbomType": ["source"],
      "rootElement": ["http://legaldb.suse.de/spdx/23#package"],
      "comment": "Unknown information is stated rather than omitted. ...",
      "externalIdentifier": [
        {
          "type": "ExternalIdentifier",
          "externalIdentifierType": "other",
          "identifier": "1.3",
          "comment": "SBOM version"
        }
      ]
    },
    {
      "type": "software_Package",
      "spdxId": "http://legaldb.suse.de/spdx/23#package",
      "creationInfo": "_:creationInfo",
      "name": "perl-Mojolicious",
      "software_packageVersion": "7.25"
    }
  ]
}
```

### Retrieve NOTICE Files

`GET /api/v1/documents/<package_id>/notice`

Get the attribution document for the package: one section per license Cavil detected, listing the copyright notices
harvested from the files that license was matched in, followed by its terms. Notices from files no license was matched
in are kept in a final section rather than dropped. Like the SPDX report this may be generated on demand, and the
server will return a `408` error code until it is ready. It is meant to be saved rather than read in a browser, so the
response carries `Content-Disposition: attachment; filename="<package_id>.NOTICE.txt"`.

Cavil cannot resolve terms for every license it detects, so the document opens with a completeness statement naming
every license whose text is missing and why. Check it before shipping the file.

**Request:**

```
GET /api/v1/documents/23/notice
Host: legaldb.suse.de
Authorization: Bearer generated_api_key_here
```

**Response:**

```
HTTP/1.1 200 OK
Content-Type: text/plain

NOTICE for perl-Mojolicious 7.25
Generated by Cavil 1.032 from source checkout c7cfdab0e71b0bebfdf8b2dc3badfecd.

==============================================================================
Completeness
==============================================================================

This document reproduces the license text Cavil holds for 2 of the 2 licenses detected in this package.

==============================================================================
Artistic-2.0
==============================================================================

Copyright (C) 2008-2017, Sebastian Riedel and others.
Copyright (C) 2013 Google Inc.

  The Artistic License 2.0

  Copyright (c) 2000-2006, The Perl Foundation.
  ...

------------------------------------------------------------------------------
Notices not attributable to a specific license
------------------------------------------------------------------------------

Copyright (c) 2017 SUSE LINUX GmbH, Nuernberg, Germany.
```

### Retrieve AI Review Dossiers

`GET /api/v1/documents/<package_id>/dossier`

Get a single Markdown file with everything an AI reviewer needs, for AI tools that cannot reach Cavil, such as an
external legal assistant a lawyer uploads files to. It opens with a short legend explaining Cavil's markers and
terms, but no review method or output format, which are left to the prompt of whoever uses it. The legend is followed
by the MCP report and the notes in full except lawyer-only ones (newest first after limitations and pinned notes, as
many as fit its size budget). Then come the files of evidence, in five sections: the package's license documents,
the build evidence that decides what ships (the packaging recipe, such as the spec file or Debian rules, project
manifests and install rules), unresolved snippets, high-risk and flagged licenses, and incompatible license pairs.
Every file appears once, under the first section that needs it, with every reason it is included. Short files are
shown whole, long ones as their beginning and windows around the lines that matter, with line numbers and the lines
no known license pattern matched marked `>>`. Every section has a size budget and lists what it left out.

Like the other documents it may be generated on demand, and the server will return a `408` error code until it is
ready. Notes, review decisions and the package's own metadata change without a reindex, so a dossier whose inputs have
changed since it was generated counts as missing and is generated again on the next request. The response carries
`Content-Disposition: attachment; filename="<package_id>.dossier.md"`.

Dossiers are built for embargoed packages too, since an on premise AI system may be allowed to handle embargoed
information. Which AI a dossier is handed to is up to the user, and the dossier of an embargoed package says so at the
top.

Every document Cavil derives from a package is available at `GET /api/v1/documents/<package_id>/<key>`; `spdx`,
`notice` and `dossier` are the keys it currently builds, and an unknown key is a `404`. Each document is built on its
own: the first request for a missing one builds that document alone and answers `408` until it is ready, and requests
for different documents are built in parallel. A document is built again once the license report it was built from
has been replaced, by a reindex or a re-analysis.
