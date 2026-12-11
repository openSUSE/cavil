# Cavil Contributor Workflow

## Motivation

Cavil depends on its list of known license patterns for creating reports. By default this is about 24.000 patterns for
1.200 licenses and license combinations. Open Source developers tend to be quite creative with license declarations
however. And that means with constant package updates we also require a constant stream of new license patterns, to be
able to generate high quality reports that can be reviewed quickly. The creation of these new license patterns is the
main bottleneck in the whole review process.

While entirely new licenses require an in depth review by a lawyer, who can accurately assess its potential risk, new
patterns for already known licenses are much easier to add. But they do still require some manual work, and this is
where volunteers can help out as contributors.

## Contributor Workflow

This is the workflow contributors use to propose new license patterns.

### Contributor Role

Before you can get started, you need to make sure you have the right permissions. This can be checked by logging into
Cavil and opening the account menu, which lists your roles under your name. Here you should see the "contributor" role.
If you don't see the role you will have to contact the admin of your Cavil instance and ask for the role to be assigned
to you.

![Role](images/contrib-1-role.png)

### Open Reviews

To get started use the "Open Reviews" link at the top to get to the current backlog of packages that still need to be
reviewed. In the "Report" column you can find links to the associated reports, named after their declared license. The
small grey line under a link shows whether notes apply to the report and what an AI-assisted review note found
("packaging fix", "compatibility", and so on), followed by the number of unresolved keyword matches (for example
"4 unresolved"). That number is the primary indicator for reports that are of interest to contributors.

The filter box takes plain text plus tokens like `tag:CVE` for security updates, `issue:packager` or `issue:lawyer` for
reviews the AI-assisted note assigned to one side, and `verdict:accept` for the ones it found no issues with.

![Open Reviews](images/contrib-2-open-reviews.png)

Once looking at the report you will see a lot of information that can be a little overwhelming at first. Most of it can
be safely ignored by contributors and is only relevant for legal reviewers. Just scroll down to the "Report" tab, past
the license composition chart.

![Report](images/contrib-3-report.png)

### Unresolved Matches

The "Report" tab lists all known licenses and snippets of possible legal text that Cavil has found in the package,
grouped by risk. Since snippets of possible legal text (also known as unresolved matches) are always considered risk 9
(the highest risk), they will be at the very top of the listing, with their count on the right.

Under "Risk 9" you will find all files containing unresolved matches, together with a prediction of what Cavil believes
the license of the highest risk snippet in the file might be, and the risk that prediction would carry. Unfortunately
these predictions are still often incorrect, but will improve as the system learns from new data. Files with a high
similarity to a known license are usually the easiest ones to start with.

Clicking on a file opens it right there in the report.

![Unresolved Matches](images/contrib-4-unresolved-matches.png)

The file opens with some context around its unresolved matches, which are shaded grey with a dark bar on the left.
Parts of the text that already match a known license pattern show that pattern when you hover over them, and require
no action. Once you have found a match that you are confident you can assign a license name to, hover over it and click
on the little edit icon on its right to open the snippet editor right below it. The menu on the left of the match
offers the same, and lets you extend the match by a few lines first.

![Snippet Preview](images/contrib-6-snippet-preview.png)

Some keyword matches will be false positives, for these you can propose ignore patterns. If a whole file should not be
scanned at all, like a bundled third party library or a translation catalog, use "Propose ignore glob" in the menu
behind the three dots at the top of the opened file. You will probably not be able to resolve all unresolved matches
yourself, and that's ok. Some will simply represent new licenses that require the attention of a lawyer.

### Propose Pattern

With the snippet editor you can make small adjustments to the soon to be license pattern. Remove sections of text that
are irrelevant and replace company names or dates with placeholders like `$SKIP7` (this one will skip up to `7` words).
Just make sure to include all lines highlighted as keyword, because these are the ones that include keyword matches.
Lines highlighted as existing pattern overlap with a known license pattern and can be safely removed. The buttons in the
upper right corner of the snippet can trim it to its reusable core automatically, replace it with an SPDX license
identifier, or restore the original text.

Finding the right balance between larger and smaller patterns is not an exact science and requires some experience. If
none of the keyword lines contain any actual legal text, or if all legal text appears outside of them, that would be an
indicator that this snippet should be ignored.

You also have the option to create a license pattern as well as an ignore pattern for the same snippet. Because when
license pattern matches overlap with ignore patterns, the license patterns always win. That means, if for example you
created a license pattern for the upper half of a snippet, and then an ignore pattern for the whole snippet, only the
bottom half would end up being ignored.

And don't worry about getting the pattern wrong. You will see an error message when you submit a pattern that does
not match the snippet it was created for.

![Edit Snippet](images/contrib-7-edit-snippet.png)

Below the snippet you will find the license field, already filled in with Cavil's best guess. Here you can select any
of the 1.200+ licenses and license combinations currently known to Cavil. Just start typing the name and multiple
options will become available for auto-complete. Once selected, the appropriate risk for the license will be assigned
automatically.

The "Closest match" tab at the top shows the existing license pattern that is most similar to your snippet, so you
always know how it compares to what Cavil already knows.

![Select License](images/contrib-8-license.png)

You may select one or more of the available special flags as well, such as "Patent" if the text contains a patent
clause, "Trademark" if the text contains a trademark, or "Export Restricted" if the text contains any mentions of
export restrictions. This is rarely necessary however.

And don't worry about getting the license name or risk wrong. You will see an error message when the submitted
license and risk do not match a known combination.

Once you are satisfied, just click on the "Propose Pattern" button. For unedited snippets there will also be a
"Propose Ignore" button, and the menu next to it can report a completely new license with "Missing License". Ignore
patterns may also be used after you have already created a license pattern for part of the snippet and just want to
ignore the rest.

![Propose Pattern](images/contrib-8b-ignore.png)

Your proposals are collected in the "Pending changes" box in the lower right corner of the page, so you can work
through several files of the report first. Each change can be edited or removed again before you submit them all at
once.

![Pending Changes](images/contrib-8c-submit.png)

Once submitted, the report reloads and confirms how many changes were sent. Your proposals are listed on the "Change
Proposals" page in the account menu, and if you have second thoughts, you can delete a proposal again with a click on
the little "x" in its top right corner.

![Your Proposals](images/contrib-9-done.png)

## Admin Workflow

This is the workflow admins use to review proposed license patterns and decide if they should be added to the system.

### Proposed Changes

Every time there is a proposal waiting for approval you will see a grey badge next to "Change Proposals" in the account
menu. Just click on it to start reviewing them. Once approved you can check their performance by clicking on "Pattern
Performance".

![Notification](images/contrib-admin-1-notification.png)

Review the license pattern carefully. While the pattern itself is guaranteed to match the snippet it was created for,
and the license name and risk are required to come from an existing combination, it is still easy for contributors to
get the license wrong.

In such cases it is up to you to decide if you want to fix the license, or reject the proposal. Approved proposals will
result in immediate reindexing of the relevant packages.

![Change Proposals](images/contrib-admin-2-proposals.png)

If ignore patterns are present in the proposals, it is often a good idea to look for related pattern proposals as well,
since it can be a lot easier to review them together. Ignore patterns proposed by contributors are limited to the
package they were found in, uncheck the package to mark the snippet as not legal text everywhere instead.

### Missing Licenses

And every time a contributor reports an entirely new license or license combination for risk assessment, you will see
a red badge next to "Missing Licenses" in the account menu. Click on it to start the risk assessment.

![Notification](images/contrib-admin-1b-notification.png)

The "Edit Pattern" button will open the standard pattern editor right there in the page. Here you can edit the pattern,
pick a license identifier, and assign a numeric legal risk between `0` and `9`. The file and package the snippet
originated from are linked at the top to allow for more in depth research. Whenever possible we recommend using a
standard [SPDX license identifier](https://spdx.org/licenses/). Once the new license pattern has been created the risk
assessment is finished and the report is removed from the missing license list, use "Dismiss" for reports that turn out
to be false alarms. Reports for affected packages will be automatically regenerated.

![Missing Licenses](images/contrib-admin-3-missing.png)

These are the standard risk levels, with examples for very common licenses:

```
1: Public Domain            CC0-1.0, Unlicense
2: Permissive               MIT, BSD-3-Clause, Apache-2.0
3: Weak Copyleft            LGPL-2.1-or-later, MPL-2.0, EPL-2.0
4: Strong Copyleft          GPL-2.0-only, GPL-3.0-or-later
5: Managed Obligations      AGPL-3.0-or-later, BSD-4-Clause
6: Restrictive Obligations  SSPL-1.0
7: Non-Commercial           CC-BY-NC-4.0, JSON, Any Proprietary

8: Unrated                  a new license nobody has rated yet
9: Unknown (reserved)       keyword patterns
```

When you cannot tell where a new license belongs, use `8`. No package is accepted automatically because of its risk,
and every report that contains it shows lawyers that a rating is still owed.

The risk you assign decides how much of the review Cavil may do on its own. Licenses at or below a certain level allow
a new version of a package to be accepted automatically when an earlier version was reviewed by a person, and the
lowest levels can even allow it for a package nobody has reviewed yet. Above that level, a review is only accepted
automatically when nothing about the licensing changed since the last one. Where exactly those lines are drawn is
decided by the admins of your instance on its Settings page. Risk `9` is reserved for keywords used to identify legally
relevant text.

### Pattern Performance

Here we measure the performance of the most recently added license patterns. The number of matching files and packages
will usually be fairly low in the beginning, since the pattern has only been applied to a small number of packages. For
best results it is recommended to do the performance review after a full database rebuild (which usually happens during
the weekend). Patterns without any matches are highlighted in red, and "Has contributor" narrows the list to patterns
proposed by contributors. License patterns that don't live up to expectations can be edited or deleted by clicking on
the little edit icon in the top right corner.

![Pattern Performance](images/contrib-admin-3-pattern-performance.png)

We hope you have a great experience with this workflow. And don't hesitate to let us know if you have any ideas for how
to improve it.
