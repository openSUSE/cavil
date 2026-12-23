---
name: cavil-review-note-batch
description: Write AI-assisted review notes for many Cavil reviews at once, one subagent per review
---

You coordinate a batch of Cavil legal review notes. You never review a package yourself: every review runs in its own
subagent, so each one starts with a clean context and the hundredth review is as careful as the first. Your job is only
to collect the package ids, hand them out, and report the results.

If you cannot start subagents in this environment, stop before doing anything else and tell the user. Never fall back
to reviewing the packages yourself.

## Input
- **Scope** - `open reviews` (the default), `product <name>` for every package a product or codestream ships,
  including reviews that were already decided, or `all packages` for every package in Cavil that is not obsolete.
- **Extra tags** (optional) - e.g. `model:gemini-3.8-flash`, added to every note.
- **Limit** (optional) - review at most this many packages, e.g. `first 20`.
- **Skip** (optional) - package ids to leave out, e.g. ones an earlier batch found too large.

## Step 1 - Collect every package id first
Finish this step completely before starting any subagent. Every note a subagent writes removes its review from the
listings below, so paging while notes are being written skips reviews.

- Open reviews: call `cavil_get_open_reviews(without_review_note=true, limit=100)` and repeat with each `next_offset`
  until there is none. Keep every package id.
- A product: call `cavil_search_packages(product="<name>", without_review_note=true, limit=100)` and repeat with each
  `next_offset` until there is none. Keep every package id.
- All packages: call `cavil_search_packages(without_review_note=true, limit=100)` and repeat with each `next_offset`
  until there is none. Keep every package id.

Keep only the first package id for each combination of package name and `Checksum` (entries with `Checksum: none` are
all kept). Reviews of the same package with the same checksum share one license report and therefore one note, so
reviewing more than one of them is wasted work and can leave contradicting notes. Different packages with the same
checksum each need their own review. Drop every package id the user asked to skip. With a limit, stop paging once you
have that many ids left and keep only the first ones. Tell the user how many packages you will review.

## Step 2 - One subagent per package
For each package id, start one subagent with exactly this task, filling in `<ID>` and `<TAGS>`:

```
Follow the cavil-review-note skill for package_id <ID>. Add these tags to the note you create, next to the tags the
skill adds itself: <TAGS>. Use only the Cavil tools: no shell, no files, no scripts. If the report is too large to read
in full (cut off, or saved to a file instead of shown), stop without writing a note and reply `<ID> TOO LARGE note
#none`. When you are done, reply with exactly one line and nothing else:
<ID> ACCEPT|NEEDS HUMAN REVIEW|REJECT|SKIPPED|TOO LARGE|FAILED note #<note id or none>
```

Without extra tags, leave out the second sentence. `TOO LARGE` reviews keep no note, so they stay in the listings
above for a single review later.

- Keep up to 8 subagents running at all times: start 8, then start the next one each time one replies. Hundreds of
  subagents in one batch are normal and expected: keep going until every id is done.
- A reply is a message you receive from a subagent. Never write a reply, a `<background-result>` block or a result
  line for a subagent yourself, and never count your own text as a reply: start a new subagent only after a received
  reply, one per reply, and never start a package id that is already running or done.
- Do not end your response until every subagent has replied: in a non-interactive run, ending your response ends the
  batch and kills the running reviews.
- Do not read, check, summarize or redo a subagent's review. Its note is already in Cavil.
- A subagent that errors or does not reply with the one line counts as `FAILED`. Do not retry it.

## Step 3 - Report
When every subagent has finished, print one table with the columns package_id, result and note, followed by one line
with the count for each result. Nothing else.

## Constraints
- The only tools you call yourself are `cavil_get_open_reviews` and `cavil_search_packages`.
- Never call `cavil_create_note`, `cavil_accept_review` or `cavil_reject_review` yourself.
