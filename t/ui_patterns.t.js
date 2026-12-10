#!/usr/bin/env node
import {
  assertNoUnexpectedConsoleErrors,
  expandFileDetails,
  fillInlinePatternBasics,
  inlineEditorDoc,
  launchUi,
  openAccountMenu,
  openCreatePatternEditor,
  replaceInlineEditorDoc,
  skipUnlessOnline,
  submitPendingActions,
  waitForInlineSnippetEditor,
  waitForInlineSnippetEditorClosed
} from './lib/ui_helpers.js';
import t from 'tap';

// Pattern + snippet workflows: every interaction that mutates pattern state
// (create, propose, batch queue/dismiss/edit, ignore, accept review, manual
// reindex, classify-snippets page, Vue pattern editor pages, license inline
// editor, pattern performance). The contributor-role snippet editor layout
// check rounds off the file because it exercises the same inline editor UI
// from a different angle.
t.test('Cavil UI - pattern workflows', skipUnlessOnline, async t => {
  const ui = await launchUi('js_ui_patterns');
  const {page, context, url, performJobs, errorLogs} = ui;

  try {
    // Establish the admin session (dummy auth picks up "tester" on first login).
    await page.goto(url);
    await page.click('text=Login');

    await t.test('Create pattern from report match', async t => {
      await page.goto(url);
      await page.waitForSelector('#open-reviews tbody > tr:nth-child(2)');
      await page.click('text=Artistic');
      t.equal(await page.innerText('title'), 'Report for perl-Mojolicious');
      await page.waitForSelector('#license-chart');

      // Use menu to select a pattern (the action line shifts after each extend, so
      // use a position-stable selector rooted at the file's source container).
      await expandFileDetails(page, 1);
      const actionTrigger = '#file-details-1 .source a[data-bs-toggle="dropdown"]';
      const actionMenuItem = label => `#file-details-1 .dropdown-menu :has-text("${label}")`;
      await page.locator(actionTrigger).click();
      await page.locator(actionMenuItem('Extend one line above')).click();
      await page.locator(actionTrigger).click();
      await page.locator(actionMenuItem('Extend one line below')).click();
      await openCreatePatternEditor(page, 1, {triggerSelector: actionTrigger});

      // Modal opens with the snippet editor instead of navigating away
      await waitForInlineSnippetEditor(page);
      // Inline editor hides the source-file/package origin line (only the page version shows it).
      t.notMatch(await page.innerText('#inline-snippet-editor'), /The example shown here is from the file/);

      // Fill the pattern metadata right in the inline editor
      await fillInlinePatternBasics(page, 'Made-Up-License-1.0');
      await page.locator('#inline-snippet-editor input[name="trademark"]').check();
      await page.locator('#inline-snippet-editor input[name="cla"]').check();
      await page.locator('#inline-snippet-editor input[name="eula"]').check();

      // Selecting a whole license file in the viewer is how a curator produces terms a NOTICE can print
      await page.locator('#inline-snippet-editor input[name="full_license_text"]').check();

      // Queue the create-pattern action (editor closes, indicator + widget appear)
      await page.locator('#inline-snippet-editor button[data-action="create-pattern"]').click();
      await waitForInlineSnippetEditorClosed(page);
      await page.waitForSelector('#pending-actions-widget');
      t.match(await page.innerText('#pending-actions-widget'), /Pending changes/);

      // Expand the widget and submit the batch
      await page.locator('#pending-actions-widget .pending-actions-toggle').click();
      t.match(await page.innerText('#pending-actions-widget'), /Made-Up-License-1.0/);
      const decisionResp = await submitPendingActions(page);
      t.equal(decisionResp.status(), 200);
      const drainPage = await context.newPage();
      await drainPage.goto(performJobs, {timeout: 120000});
      await drainPage.close();
      await page.goto(url);
      await page.click('text=Artistic');
      t.equal(await page.innerText('title'), 'Report for perl-Mojolicious');
      await page.waitForSelector('#license-chart');
      t.match(await page.innerText('ul#risk-3 li'), /Made-Up-License-1.0/);

      // Standalone pattern edit page still works (page-mode SnippetEditor)
      await page.click('text=Licenses');
      t.equal(await page.innerText('title'), 'List licenses');
      await page.click('text=Made-Up-License-1.0');
      t.equal(await page.innerText('title'), 'License details of Made-Up-License-1.0');

      // Flags ticked in the inline editor are persisted and rendered as chips
      await page.waitForSelector('#license-details .license-pattern-card .license-chip-flag');
      const flagChips = await page.locator('.license-chip-flag').allInnerTexts();
      t.ok(flagChips.includes('Trademark'), 'Trademark flag chip rendered');
      t.ok(flagChips.includes('CLA'), 'CLA flag chip rendered');
      t.ok(flagChips.includes('EULA'), 'EULA flag chip rendered');
      t.ok(flagChips.includes('Full license text'), 'the full-text claim is visible on the pattern');

      // Which is what lets a license with no SPDX identifier resolve to terms at all
      const meta = await page.evaluate(async () => {
        const res = await fetch('/licenses/text_meta?license=Made-Up-License-1.0');
        return {status: res.status, body: await res.text()};
      });
      t.equal(meta.status, 200, 'the license text viewer can now serve it');
      t.match(JSON.parse(meta.body).text, /\S/, 'with the curated text');

      // The license list is where reviewers research, so a curated text has to be reachable there without
      // opening the individual patterns. It has no identifier to hang the link on, hence the shared column.
      await page.click('text=Licenses');
      const row = page.locator('.cavil-list-table tbody tr', {hasText: 'Made-Up-License-1.0'});
      await row.waitFor();
      const opener = row.locator('button.license-link');
      t.equal(await opener.innerText(), 'Curated text', 'the row offers its text under a shared column');
      t.equal(await opener.getAttribute('data-license'), 'Made-Up-License-1.0', 'keyed by the license itself');

      await opener.click();
      await page.locator('.license-modal [data-license-text]').waitFor({timeout: 15000});
      t.match(
        await page.locator('.license-modal [data-license-text]').innerText(),
        /\S/,
        'and opens the same overlay the report uses'
      );
      t.equal(
        await page.locator('.license-modal .license-source').count(),
        0,
        'with no spdx.org link, since there is no canonical page for it'
      );
      // Bootstrap only hands the overlay focus once its show transition ends, and Escape is ignored until then
      await page.waitForFunction(() => document.activeElement.classList.contains('modal-body'));
      await page.keyboard.press('Escape');
      await page.locator('.license-modal').waitFor({state: 'hidden'});
    });

    await t.test('Ignore a resolved license match from the file preview', async t => {
      await page.goto(url);
      await page.click('text=Artistic');
      t.equal(await page.innerText('title'), 'Report for perl-Mojolicious');
      await page.waitForSelector('#license-chart');

      // Open a file listed under a concrete license (not the risk-9 unresolved bucket)
      const section = page.locator('.risk-license-section:not(.risk-license-section-unresolved)').first();
      const fileLink = section.locator('ul.risk-file-list a.file-link').first();
      const fileId = (await fileLink.getAttribute('href')).replace('#file-', '');
      await fileLink.click();
      await page.waitForSelector(`#file-details-${fileId} table.snippet`);

      // A resolved license match (risk 1-8, never the unresolved risk-9) offers "Ignore this match"
      await page.locator(`#file-details-${fileId} tr:not(.risk-9) a[data-bs-toggle="dropdown"]`).first().click();
      const ignoreItem = page
        .locator(`#file-details-${fileId} .dropdown-menu.show a.dropdown-item`)
        .filter({hasText: 'Ignore this match'});
      t.equal(await ignoreItem.count(), 1, 'a resolved license match offers "Ignore this match"');

      // One click stages the ignore for an admin - no editor step in between
      await ignoreItem.click();
      await page.waitForSelector('#pending-actions-widget');
      t.equal(await page.locator('#inline-snippet-editor').count(), 0, 'no editor step for a one-click ignore');
      await page.locator('#pending-actions-widget .pending-actions-toggle').click();
      t.match(
        await page.innerText('#pending-actions-widget'),
        /Create ignore/,
        'the ignore is staged as a pending action'
      );
      t.equal(
        await page.locator(`#file-details-${fileId} .pending-action-badge`).count(),
        1,
        'the pending-change marker shows on the match line'
      );

      // Drop it again so the shared report state is left untouched for later subtests
      await page.locator('#pending-actions-widget [data-action-control="remove"]').first().click();
      await page.waitForSelector('#pending-actions-widget', {state: 'detached'});
      t.equal(
        await page.locator(`#file-details-${fileId} .pending-action-badge`).count(),
        0,
        'the marker clears when the pending change is dropped'
      );
    });

    await t.test('A picked selection extends itself, in the report preview and the file browser', async t => {
      const extendSelection = async (t, root, fileId) => {
        const table = root.locator('table.snippet');
        const pickable = table.locator('tr:has(.select-line-btn)');
        const lineNumber = async row => Number((await row.locator('td.linenumber').innerText()).trim());
        const start = await lineNumber(pickable.nth(1));
        const end = await lineNumber(pickable.nth(2));
        await pickable.nth(1).locator('.select-line-btn').click();
        await pickable.nth(2).hover();
        await pickable.nth(2).locator('.select-line-btn').click();

        const menu = table.locator('.dropdown-menu.show a.dropdown-item');
        await table.locator('tr.line-selected a[data-bs-toggle="dropdown"]').click();
        t.equal(await menu.filter({hasText: 'Extend one line above'}).count(), 1, 'the menu extends upwards');
        t.equal(await menu.filter({hasText: 'Extend one line below'}).count(), 1, 'and downwards');

        await menu.filter({hasText: 'Extend one line below'}).click();
        const pen = table.locator(`td.quick-actions a[href^="/snippets/from_file/${fileId}/${start}/${end + 1}?"]`);
        await pen.waitFor();
        t.pass('the selection grew by one line');
        t.equal(await table.locator('tr.line-selected').count(), 0, 'and became a range like an extended match');
      };

      await page.goto(url);
      await page.click('text=Artistic');
      await page.waitForSelector('#license-chart');
      const section = page.locator('.risk-license-section:not(.risk-license-section-unresolved)').first();
      const fileLink = section.locator('ul.risk-file-list a.file-link').first();
      const fileId = (await fileLink.getAttribute('href')).replace('#file-', '');
      await fileLink.click();
      await page.waitForSelector(`#file-details-${fileId} table.snippet`);
      await t.test('report preview', t => extendSelection(t, page.locator(`#file-details-${fileId}`), fileId));

      const viewUrl = await page.locator(`.dropdown-menu a.dropdown-item:has-text("View file")`).getAttribute('href');
      await page.goto(`${url}${viewUrl}`);
      await page.waitForSelector('.file-browser-source table.snippet');
      await t.test('file browser', t => extendSelection(t, page.locator('.file-browser-source'), fileId));
    });

    await t.test('Propose pattern: CLA/EULA flow through proposals page to accepted pattern', async t => {
      await page.goto(url);
      await page.click('text=Artistic');
      t.equal(await page.innerText('title'), 'Report for perl-Mojolicious');
      await page.waitForSelector('#license-chart');

      const href = await page.locator('#filelist-snippets a.file-link').first().getAttribute('href');
      const fileId = href.replace('#file-', '');
      await expandFileDetails(page, fileId);

      // Propose a pattern (Made-Up-License-1.0 at risk 3 was registered in the previous
      // subtest, satisfying propose-pattern's license+risk existence requirement)
      await openCreatePatternEditor(page, fileId);
      await fillInlinePatternBasics(page, 'Made-Up-License-1.0');
      await page.locator('#inline-snippet-editor input[name="cla"]').check();
      await page.locator('#inline-snippet-editor input[name="eula"]').check();
      await page.locator('#inline-snippet-editor input[name="full_license_text"]').check();
      await page.locator('#inline-snippet-editor button[aria-label="More actions"]').click();
      await page.locator('#inline-snippet-editor .dropdown-menu a[data-action="propose-pattern"]').click();
      await waitForInlineSnippetEditorClosed(page);

      await page.locator('#pending-actions-widget .pending-actions-toggle').click();
      const proposeResp = await submitPendingActions(page);
      t.equal(proposeResp.status(), 200, 'propose-pattern submission succeeds');
      await page.waitForSelector('.toast-item');
      t.match(await page.innerText('.toast-item'), /1 change submitted/, 'the reloaded report confirms the submit');

      // Proposal arrives on the change proposals page with CLA/EULA pre-checked
      await page.goto(`${url}/licenses/proposed`);
      t.equal(await page.innerText('title'), 'Change Proposals');
      await page.waitForSelector('#proposed-patterns .change-container');
      const proposal = page.locator('#proposed-patterns .change-container').first();
      const claCheckbox = proposal.locator('.form-check', {hasText: 'CLA'}).locator('input[type=checkbox]');
      const eulaCheckbox = proposal.locator('.form-check', {hasText: 'EULA'}).locator('input[type=checkbox]');
      t.equal(await claCheckbox.isChecked(), true, 'CLA checkbox pre-checked in proposal row');
      t.equal(await eulaCheckbox.isChecked(), true, 'EULA checkbox pre-checked in proposal row');

      // The proposal round-trip stores flags as JSON 0/1 and reads them back, so a flag added later has to
      // survive both hops rather than being dropped between propose and accept
      const fullTextCheckbox = proposal
        .locator('.form-check', {hasText: 'Full license text'})
        .locator('input[type=checkbox]');
      t.equal(await fullTextCheckbox.isChecked(), true, 'full license text pre-checked in proposal row');

      // Accept the proposal and capture the resulting pattern id
      const [acceptResp] = await Promise.all([
        page.waitForResponse(resp => /\/snippet\/batch_decision/.test(resp.url())),
        proposal.locator('button.btn-success', {hasText: 'Accept'}).click()
      ]);
      t.equal(acceptResp.status(), 200, 'accept request succeeds');
      const acceptBody = await acceptResp.json();
      const patternId = acceptBody?.results?.[0]?.id;
      t.ok(patternId, 'accept response carries the new pattern id');

      // Drain the reindex jobs the accept queued so later subtests see a settled report
      const drainPage = await context.newPage();
      await drainPage.goto(performJobs, {timeout: 120000});
      await drainPage.close();

      // The created pattern's own editor page must show CLA/EULA as set
      await page.goto(`${url}/licenses/edit_pattern/${patternId}`);
      await page.waitForSelector('#edit-pattern input[name=cla]');
      t.equal(await page.locator('#edit-pattern input[name=cla]').isChecked(), true, 'CLA checked on pattern editor');
      t.equal(await page.locator('#edit-pattern input[name=eula]').isChecked(), true, 'EULA checked on pattern editor');
      t.equal(
        await page.locator('#edit-pattern input[name=full_license_text]').isChecked(),
        true,
        'and the full-text claim survived propose -> accept'
      );
    });

    await t.test('Batch: queue multiple actions, dismiss one, submit the rest', async t => {
      await page.goto(url);
      await page.click('text=Artistic');
      t.equal(await page.innerText('title'), 'Report for perl-Mojolicious');
      await page.waitForSelector('#license-chart');

      // Find two unresolved-match files from the missed-files list
      const hrefs = await page
        .locator('#filelist-snippets a.file-link')
        .evaluateAll(els => els.slice(0, 2).map(e => e.getAttribute('href')));
      t.equal(hrefs.length, 2, 'have at least two unresolved-match files');
      const fileA = hrefs[0].replace('#file-', '');
      const fileB = hrefs[1].replace('#file-', '');

      // Make sure both files are expanded (some are auto-expanded as risk-9 already)
      await expandFileDetails(page, fileA);
      await expandFileDetails(page, fileB);

      // Helper: queue a create-pattern via the inline editor. A file can host multiple
      // risk-9 dropdowns; bypass the dropdown UI entirely and invoke the
      // matching item handler directly so we don't depend on Bootstrap's menu
      // animation/positioning settling between iterations.
      const queueAction = async (fileId, licenseName) => {
        await openCreatePatternEditor(page, fileId);
        await fillInlinePatternBasics(page, licenseName);
        await page.locator('#inline-snippet-editor button[data-action="create-pattern"]').click();
        await waitForInlineSnippetEditorClosed(page);
      };

      // Names start with "Z" so they sort after Made-Up-License-1.0 in alphabetised
      // risk lists - downstream tests assert against the first li.
      await queueAction(fileA, 'Zzz-Batch-License-A');
      await queueAction(fileB, 'Zzz-Batch-License-B');

      // Widget shows both queued actions
      await page.waitForSelector('#pending-actions-widget');
      await page.locator('#pending-actions-widget .pending-actions-toggle').click();
      t.equal(await page.locator('#pending-actions-widget .pending-actions-item').count(), 2);
      t.match(await page.innerText('#pending-actions-widget'), /Zzz-Batch-License-A/);
      t.match(await page.innerText('#pending-actions-widget'), /Zzz-Batch-License-B/);

      // Dismiss the first action via its trash button
      await page
        .locator('#pending-actions-widget .pending-actions-item')
        .first()
        .locator('button[title="Remove from batch"]')
        .click();
      t.equal(await page.locator('#pending-actions-widget .pending-actions-item').count(), 1);
      t.notMatch(await page.innerText('#pending-actions-widget'), /Zzz-Batch-License-A/);

      // Submit the remaining action
      const decisionResp = await submitPendingActions(page);
      t.equal(decisionResp.status(), 200);
      const drainPage = await context.newPage();
      await drainPage.goto(performJobs, {timeout: 120000});
      await drainPage.close();
      await page.goto(url);
      await page.click('text=Artistic');
      await page.waitForSelector('#license-chart');
      const risk3 = await page.innerText('ul#risk-3');
      t.match(risk3, /Zzz-Batch-License-B/);
      t.notMatch(risk3, /Zzz-Batch-License-A/);
    });

    await t.test('Batch: server-side error surfaces per action', async t => {
      await page.goto(url);
      await page.click('text=Artistic');
      t.equal(await page.innerText('title'), 'Report for perl-Mojolicious');
      await page.waitForSelector('#license-chart');

      // Take the first remaining unresolved match
      const href = await page.locator('#filelist-snippets a.file-link').first().getAttribute('href');
      const fileId = href.replace('#file-', '');
      await expandFileDetails(page, fileId);

      // Bypass the Bootstrap dropdown UI and trigger the matching item directly
      await openCreatePatternEditor(page, fileId);

      // Replace the CodeMirror contents so the proposed pattern cannot match the
      // original snippet text (triggers the server's pattern_matches guard)
      await replaceInlineEditorDoc(page, 'zzz nothing here matches the actual snippet zzz');

      await fillInlinePatternBasics(page, 'Error-Test-License');

      // Use the propose-pattern path - it runs the pattern_matches validation.
      // For admin+contributor users, propose-pattern lives in the shared
      // More actions dropdown.
      await page.locator('#inline-snippet-editor button[aria-label="More actions"]').click();
      await page.locator('#inline-snippet-editor .dropdown-menu a[data-action="propose-pattern"]').click();
      await waitForInlineSnippetEditorClosed(page);

      await page.locator('#pending-actions-widget .pending-actions-toggle').click();
      const [decisionResp] = await Promise.all([
        page.waitForResponse(resp => /\/snippet\/batch_decision/.test(resp.url())),
        page.locator('#pending-actions-submit').click()
      ]);
      t.equal(decisionResp.status(), 400);

      // Action stays queued in the error state with the server's message
      await page.waitForSelector('#pending-actions-widget .pending-actions-item.state-error');
      t.match(await page.innerText('#pending-actions-widget'), /License pattern does not match/);
      // Page must not have reloaded (widget still mounted, action still present)
      t.equal(await page.locator('#pending-actions-widget .pending-actions-item').count(), 1);

      // Clean up so the next test starts with an empty queue
      await page.locator('#pending-actions-widget button[title="Clear all"]').click();
    });

    await t.test('Batch: edit a failed action and resubmit', async t => {
      await page.goto(url);
      await page.click('text=Artistic');
      t.equal(await page.innerText('title'), 'Report for perl-Mojolicious');
      await page.waitForSelector('#license-chart');

      const href = await page.locator('#filelist-snippets a.file-link').first().getAttribute('href');
      const fileId = href.replace('#file-', '');
      await expandFileDetails(page, fileId);

      await openCreatePatternEditor(page, fileId);

      // Capture the original snippet text so we can restore it during edit
      const originalSnippetText = await inlineEditorDoc(page);
      t.ok(originalSnippetText.length > 0, 'captured original snippet text');

      // First pass: queue a propose-pattern with a deliberately bad pattern
      await replaceInlineEditorDoc(page, 'zzz nothing here matches the actual snippet zzz');
      await fillInlinePatternBasics(page, 'Edit-Recovery-License');
      await page.locator('#inline-snippet-editor button[aria-label="More actions"]').click();
      await page.locator('#inline-snippet-editor .dropdown-menu a[data-action="propose-pattern"]').click();
      await waitForInlineSnippetEditorClosed(page);

      // Submit and confirm the validation error puts the action into error state
      await page.locator('#pending-actions-widget .pending-actions-toggle').click();
      const [decisionResp] = await Promise.all([
        page.waitForResponse(resp => /\/snippet\/batch_decision/.test(resp.url())),
        page.locator('#pending-actions-submit').click()
      ]);
      t.equal(decisionResp.status(), 400);
      await page.waitForSelector('#pending-actions-widget .pending-actions-item.state-error');
      t.match(await page.innerText('#pending-actions-widget'), /Edit-Recovery-License/);

      const locationBefore = await page.innerText('#pending-actions-widget .pending-actions-item-link');
      t.notMatch(locationBefore, /^\s*file \d+/, 'the queued action names its file');

      // Click Edit on the failed action - the inline editor re-opens with the prior data
      await page.locator('#pending-actions-widget button[data-action-control="edit"]').click();
      await waitForInlineSnippetEditor(page);

      // Verify the form was pre-filled with the failed action's data
      t.equal(
        await page.inputValue('#inline-snippet-editor input[name=license]'),
        'Edit-Recovery-License',
        'license pre-filled from failed action'
      );
      t.equal(
        await page.inputValue('#inline-snippet-editor select[name="risk"]'),
        '3',
        'risk pre-filled from failed action'
      );
      const cmTextInEdit = await inlineEditorDoc(page);
      t.match(cmTextInEdit, /zzz nothing here matches/, 'pattern pre-filled from failed action');

      // Restore the matchable snippet text so the resubmission passes validation
      await replaceInlineEditorDoc(page, originalSnippetText);

      await page.locator('#inline-snippet-editor button[aria-label="More actions"]').click();
      await page.locator('#inline-snippet-editor .dropdown-menu a[data-action="propose-pattern"]').click();
      await waitForInlineSnippetEditorClosed(page);

      // The edit must REPLACE the original entry, not append a new one
      const countAfterEdit = await page.locator('#pending-actions-widget .pending-actions-item').count();
      t.equal(countAfterEdit, 1, 'edited action replaces failed one (queue still has 1 item)');
      t.equal(
        await page.innerText('#pending-actions-widget .pending-actions-item-link'),
        locationBefore,
        'and still names its file after the edit'
      );
      t.notMatch(
        await page.innerText('#pending-actions-widget'),
        /state-error|circle-exclamation/,
        'no error state remains after successful edit'
      );

      // Submit the edited action - it must now succeed and reload the page
      await Promise.all([page.waitForURL(/\/reviews\/details\//), page.locator('#pending-actions-submit').click()]);
      await page.waitForSelector('#license-chart');

      // Make sure the queue is empty for any later subtests
      if (await page.isVisible('#pending-actions-widget button[title="Clear all"]')) {
        await page.locator('#pending-actions-widget button[title="Clear all"]').click();
      }
    });

    await t.test('Pending widget meta link scrolls to and expands target file', async t => {
      await page.goto(url);
      await page.click('text=Artistic');
      t.equal(await page.innerText('title'), 'Report for perl-Mojolicious');
      await page.waitForSelector('#license-chart');

      // Queue an action on the first unresolved-match file
      const href = await page.locator('#filelist-snippets a.file-link').first().getAttribute('href');
      const fileId = href.replace('#file-', '');
      await expandFileDetails(page, fileId);

      await openCreatePatternEditor(page, fileId);
      await fillInlinePatternBasics(page, 'Scroll-Link-Test');
      await page.locator('#inline-snippet-editor button[data-action="create-pattern"]').click();
      await waitForInlineSnippetEditorClosed(page);
      await page.waitForSelector('#pending-actions-widget');

      // Collapse the file again so we can verify the widget link re-expands it
      await page.locator(`#filelist-snippets a[href="#file-${fileId}"]`).click();
      await page.waitForSelector(`#file-details-${fileId}`, {state: 'detached'});
      t.pass('file collapsed before jump');

      // Expand widget and click the location link
      await page.locator('#pending-actions-widget .pending-actions-toggle').click();
      const pendingAction = page.locator('#pending-actions-widget .pending-actions-item', {
        hasText: 'Scroll-Link-Test'
      });
      await pendingAction.locator('.pending-actions-item-link').click();

      // Clicking the link must re-expand the target file and collapse the widget panel
      await page.waitForSelector(`#file-details-${fileId} table.snippet`, {timeout: 10000});
      t.same(await page.isVisible(`#file-details-${fileId}`), true, 'file re-expanded by widget link');
      t.same(
        await page.isVisible('#pending-actions-widget .pending-actions-panel'),
        false,
        'widget collapses back to toggle button after jump'
      );

      // Verify the pending indicator (the badge inside the file source) is in view.
      // The exact action ID is not stable, but the queued license label is.
      const pendingIndicator = page.locator('[id^="pending-indicator-"][title*="Scroll-Link-Test"]');
      await page
        .waitForFunction(
          () => {
            for (const el of document.querySelectorAll('[id^="pending-indicator-"][title*="Scroll-Link-Test"]')) {
              const r = el.getBoundingClientRect();
              if (r.top >= -50 && r.top <= window.innerHeight) return true;
            }
            return false;
          },
          {timeout: 5000}
        )
        .catch(() => {});
      const indicatorInView = await page.evaluate(() => {
        const indicators = document.querySelectorAll('[id^="pending-indicator-"][title*="Scroll-Link-Test"]');
        for (const el of indicators) {
          const r = el.getBoundingClientRect();
          if (r.top >= -50 && r.top <= window.innerHeight) return true;
        }
        return false;
      });
      t.ok(indicatorInView, 'pending indicator is scrolled into view');

      await pendingIndicator.locator('.pending-action-edit').click();
      await waitForInlineSnippetEditor(page);
      t.equal(
        await page.inputValue('#inline-snippet-editor input[name=license]'),
        'Scroll-Link-Test',
        'pending indicator label reopens editor with queued license'
      );
      await page.locator('#inline-snippet-editor button', {hasText: 'Cancel'}).click();
      await waitForInlineSnippetEditorClosed(page);

      // Clean up so any later subtest starts with an empty queue
      await page.locator('#pending-actions-widget .pending-actions-toggle').click();
      await page.locator('#pending-actions-widget button[title="Clear all"]').click();
    });

    await t.test('Smart edit button trims snippet, restore-original recovers initial text', async t => {
      // Page-mode editor exposes the same SnippetEditor component used inline.
      // Pick a snippet with keywords so smart_edit actually trims the text.
      const trimmableId = await page.evaluate(async () => {
        for (let id = 1; id <= 50; id++) {
          const r = await fetch(`/snippet/smart_edit/${id}`);
          if (!r.ok) continue;
          const j = await r.json();
          if (j.changed) return id;
        }
        return null;
      });
      t.ok(trimmableId !== null, `found a fixture snippet that smart_edit trims (id=${trimmableId})`);

      await page.goto(`${url}/snippet/edit/${trimmableId}`);
      t.equal(await page.innerText('title'), 'Edit snippet');
      await page.waitForSelector('#edit-snippet .cm-editor');

      const smartBtn = page.locator('#edit-snippet button[data-action="smart-edit"]');
      const spdxBtn = page.locator('#edit-snippet button[data-action="spdx-edit"]');
      const restoreBtn = page.locator('#edit-snippet button[data-action="restore-original"]');
      await smartBtn.waitFor();
      await spdxBtn.waitFor();
      await restoreBtn.waitFor();
      t.equal(await restoreBtn.isDisabled(), true, 'restore-original is disabled before any edits');

      const docText = () =>
        page.evaluate(() => document.querySelector('#edit-snippet .cm-editor').cmView.state.doc.toString());
      const highlightCount = () => page.locator('#edit-snippet .cm-line.found-pattern').count();

      const originalText = await docText();
      const originalHighlights = await highlightCount();

      const [smartResp] = await Promise.all([
        page.waitForResponse(resp => /\/snippet\/smart_edit\//.test(resp.url())),
        smartBtn.click()
      ]);
      t.equal(smartResp.status(), 200, 'smart edit endpoint returns 200');

      await page.waitForFunction(
        orig => document.querySelector('#edit-snippet .cm-editor').cmView.state.doc.toString() !== orig,
        originalText
      );
      const trimmedText = await docText();
      t.not(trimmedText, originalText, 'doc changed after smart edit');
      t.equal(await restoreBtn.isDisabled(), false, 'restore-original is enabled after smart edit');
      if (originalHighlights > 0) {
        t.ok((await highlightCount()) > 0, 'highlights are preserved after smart edit');
      }

      // Type a stray character on top of the trimmed text, then click restore.
      await page.locator('#edit-snippet .cm-editor .cm-content').click();
      await page.keyboard.press('End');
      await page.keyboard.type('x');
      await restoreBtn.click();
      await page.waitForFunction(
        orig => document.querySelector('#edit-snippet .cm-editor').cmView.state.doc.toString() === orig,
        originalText
      );
      t.equal(await docText(), originalText, 'doc restored to original after restore-original');
      t.equal(await highlightCount(), originalHighlights, 'highlights restored after restore-original');
      t.equal(await restoreBtn.isDisabled(), true, 'restore-original disables again once back at original');

      const [spdxResp] = await Promise.all([
        page.waitForResponse(resp => /\/snippet\/smart_edit\/.+mode=spdx/.test(resp.url())),
        spdxBtn.click()
      ]);
      t.equal(spdxResp.status(), 200, 'SPDX edit endpoint returns 200');
      await page.waitForFunction(
        () =>
          document.querySelector('#edit-snippet .cm-editor').cmView.state.doc.toString() === 'SPDX-License-Identifier: '
      );
      t.equal(await docText(), 'SPDX-License-Identifier: ', 'SPDX edit inserts empty identifier template');
      t.equal(await highlightCount(), 0, 'SPDX edit clears stale source-line highlights');
      t.ok(
        await page.evaluate(() => {
          const host = document.querySelector('#edit-snippet .snippet-editor-host').getBoundingClientRect();
          const buttons = [...document.querySelectorAll('#edit-snippet .snippet-editor-tool-btn')];
          return buttons.every(button => button.getBoundingClientRect().bottom <= host.bottom);
        }),
        'SPDX one-line editor keeps toolbar buttons inside the editor host'
      );

      await restoreBtn.click();
      await page.waitForFunction(
        orig => document.querySelector('#edit-snippet .cm-editor').cmView.state.doc.toString() === orig,
        originalText
      );
      t.equal(await docText(), originalText, 'doc restored after SPDX edit');
      t.equal(await highlightCount(), originalHighlights, 'highlights restored after SPDX edit');
    });

    await t.test('Accept request', async t => {
      await page.goto(url);
      await page.click('text=Artistic');
      t.equal(await page.innerText('title'), 'Report for perl-Mojolicious');
      await page.waitForSelector('#license-chart');
      await Promise.all([
        page.waitForResponse(
          res => res.url().includes('/reviews/review_package/') && res.request().method() === 'POST'
        ),
        page.click('text="Acceptable"')
      ]);

      // The review is submitted with AJAX, so the state updates in place and the page never navigates
      t.equal(await page.innerText('.toast-message'), 'Reviewed perl-Mojolicious as acceptable', 'toast');
      await page.waitForFunction(() => document.querySelector('#pkg-state').innerText.trim() === 'acceptable');
      t.equal(await page.innerText('#pkg-state'), 'acceptable', 'state badge updated in place');
      t.match(
        await page.innerText('.comment-editor-footer .metadata-review-status'),
        /Review finalized/i,
        'comment footer confirms the finalized decision'
      );
      t.equal(
        await page.locator('.comment-editor-footer .cavil-meta-badge').count(),
        0,
        'comment footer does not repeat the selected decision'
      );
      t.equal(await page.locator('#acceptable').getAttribute('aria-pressed'), 'true', 'chosen decision is pressed');
      t.equal(
        await page.locator('#unacceptable').getAttribute('aria-pressed'),
        'false',
        'alternative decision is not pressed'
      );
      t.equal(await page.innerText('title'), 'Report for perl-Mojolicious', 'still on the report');

      await page.reload();
      await page.waitForSelector('.comment-editor-footer .metadata-review-status');
      t.match(
        await page.innerText('.comment-editor-footer .metadata-review-status'),
        /Review finalized/i,
        'finalized decision remains explicit after reload'
      );

      await page.click('text=Recently Reviewed');
      t.equal(await page.innerText('title'), 'List recent reviews');
      await page.waitForSelector('#recent-reviews tbody > tr:nth-child(1)');
      t.equal(await page.innerText('#recent-reviews tbody > tr:nth-child(1) > td:nth-child(2)'), 'mojo#1');
      t.match(await page.innerText('#recent-reviews tbody > tr:nth-child(1) > td:nth-child(3)'), /ago/);
      t.match(await page.innerText('#recent-reviews tbody > tr:nth-child(1) > td:nth-child(4)'), /ago/);
      t.equal(await page.innerText('#recent-reviews tbody > tr:nth-child(1) > td:nth-child(5)'), 'perl-Mojolicious');
      t.equal(await page.innerText('#recent-reviews tbody > tr:nth-child(1) > td:nth-child(6)'), 'acceptable');
      t.match(await page.innerText('#recent-reviews tbody > tr:nth-child(1) > td:nth-child(9)'), /Artistic/);

      // The tester is a non-lawyer curator, so the accept button reads "Acceptable" and the state is
      // derived as a plain "acceptable". The lawyer-derived acceptable_by_lawyer state (and the fact
      // that a non-lawyer can never mint it) is covered end-to-end in t/roles.t.
    });

    await t.test('Manual reindexing', async t => {
      await page.goto(url);
      await page.click('text=Recently Reviewed');
      t.equal(await page.innerText('title'), 'List recent reviews');
      await page.click('text=Artistic');
      t.equal(await page.innerText('title'), 'Report for perl-Mojolicious');
      await page.waitForSelector('#license-chart');

      // An open panel survives the reindex, although every file id changes
      const row = page.locator('#filelist-snippets a.file-link').first();
      const path = await row.innerText();
      await row.click();
      await page.waitForSelector('.report-match-panel table.snippet');

      // Wait for the reindex POST to complete before triggering job processing -
      // otherwise page2.goto(performJobs) can race ahead of the job being queued.
      const page2 = await context.newPage();
      await Promise.all([
        page.waitForResponse(resp => /reindex/.test(resp.url()) && resp.request().method() === 'POST'),
        page.click('text=Reindex')
      ]);
      await page2.goto(performJobs, {timeout: 120000});
      t.match(await page2.innerText('div'), /done/);
      await page2.close();

      await page.waitForSelector('#license-chart');
      t.match(await page.innerText('ul#risk-3 li'), /Made-Up-License-1.0/);
      const reopened = page.locator('#filelist-snippets a.file-link[aria-expanded="true"]');
      t.equal(await reopened.innerText(), path, 'the same file is still open');
      await page.waitForSelector('.report-match-panel table.snippet');
    });

    await t.test('Missing Licenses page: approve a proposed new license', async t => {
      // The cavil-refine agent files new-license proposals (action=new_license); a lawyer
      // ratifies one with a single click. ui_fixtures seeds one against an unresolved mojo#2 snippet, so
      // this runs before the report/dismiss subtests below and consumes that seeded card.
      await openAccountMenu(page);
      await page.click('text=Missing Licenses');
      t.equal(await page.innerText('title'), 'Missing Licenses');
      await page.waitForSelector('#missing-licenses .change-container');

      const card = page.locator('#missing-licenses .change-container', {hasText: 'UI-New-License-1.0'});
      const header = await card.locator('.change-header').innerText();
      t.match(header, /Proposed license by/, 'framed as a proposal, not a bare report');
      t.match(header, /UI-New-License-1\.0/, 'shows the proposed license identifier');
      t.match(header, /risk 2/, 'shows the researched risk');
      const rationale = await card.locator('.change-rationale').innerText();
      t.match(rationale, /attribution notice/, 'shows the plain-language rationale');
      t.notMatch(rationale, /AI Assistant:/, 'strips the AI Assistant prefix from the rationale');

      const [resp] = await Promise.all([
        page.waitForResponse(r => /\/snippet\/batch_decision/.test(r.url())),
        card.locator('button:has-text("Approve")').click()
      ]);
      t.equal(resp.status(), 200, 'one-click Approve posts a create-pattern decision');
      await card.waitFor({state: 'detached'});
      t.match(await page.innerText('#missing-licenses .toast-item'), /Pattern created/, 'approval confirmed via toast');

      // Drain the reindex queued by the new pattern, then confirm the introduced license now exists.
      const drain = await context.newPage();
      await drain.goto(performJobs, {timeout: 120000});
      await drain.close();
      await page.goto(`${url}/licenses/UI-New-License-1.0`);
      t.equal(await page.innerText('title'), 'License details of UI-New-License-1.0', 'the introduced license exists');
    });

    await t.test('Propose missing license -> page -> dismiss', async t => {
      // Use perl-Mojolicious mojo#2 (id=2) - earlier subtests resolved snippets
      // in mojo#1, but mojo#2 is untouched and still has unmatched snippets.
      await page.goto(`${url}/reviews/details/2`);
      t.equal(await page.innerText('title'), 'Report for perl-Mojolicious');
      await page.waitForSelector('#license-chart');

      // Pick the first unresolved-match file from the missed-files list and
      // expand its container if needed (low-risk files start collapsed).
      const href = await page.locator('#filelist-snippets a.file-link').first().getAttribute('href');
      const fileId = href.replace('#file-', '');
      await expandFileDetails(page, fileId);

      // Bypass Bootstrap's dropdown UI and trigger the menu item directly
      await openCreatePatternEditor(page, fileId);

      // Missing License lives in the shared More actions dropdown
      await page.locator('#inline-snippet-editor button[aria-label="More actions"]').click();
      await page.locator('#inline-snippet-editor .dropdown-menu a[data-action="propose-missing"]').click();
      await waitForInlineSnippetEditorClosed(page);

      // Submit the queued proposal
      await page.waitForSelector('#pending-actions-widget');
      await page.locator('#pending-actions-widget .pending-actions-toggle').click();
      t.match(await page.innerText('#pending-actions-widget'), /Propose missing license/);
      const decisionResp = await submitPendingActions(page);
      t.equal(decisionResp.status(), 200);

      // Navigate to the Missing Licenses page from the user menu
      await openAccountMenu(page);
      await page.click('text=Missing Licenses');
      t.equal(await page.innerText('title'), 'Missing Licenses');

      await page.waitForSelector('#missing-licenses .change-container');
      const headerText = await page.innerText('#missing-licenses .change-header');
      t.match(headerText, /Missing license reported by/, 'proposal listed on the page');
      t.match(headerText, /tester/, 'reporter shown as tester');

      // Dismiss the proposal (admin sees the red Dismiss button)
      await page.locator('#missing-licenses button:has-text("Dismiss")').click();
      await page.waitForSelector('#missing-licenses .change-container', {state: 'detached'});
      t.match(
        await page.innerText('#missing-licenses .toast-item'),
        /Proposal dismissed/,
        'dismissal confirmed via toast'
      );
    });

    await t.test('Missing license -> inline editor -> create pattern -> performance page', async t => {
      // Full lawyer journey: a snippet is reported as a missing license, then an
      // admin authors the real pattern in the inline editor right on the Missing
      // Licenses page, and finally browses the new pattern on its performance page.
      const licenseName = 'Missing-Flow-License-1.0';
      const patternText = 'missing flow unique license pattern body for ui coverage';

      // 1. Proposal: report a missing license against an unresolved mojo#2 snippet.
      await page.goto(`${url}/reviews/details/2`);
      t.equal(await page.innerText('title'), 'Report for perl-Mojolicious');
      await page.waitForSelector('#license-chart');
      const href = await page.locator('#filelist-snippets a.file-link').first().getAttribute('href');
      const fileId = href.replace('#file-', '');
      await expandFileDetails(page, fileId);
      await openCreatePatternEditor(page, fileId);
      await page.locator('#inline-snippet-editor button[aria-label="More actions"]').click();
      await page.locator('#inline-snippet-editor .dropdown-menu a[data-action="propose-missing"]').click();
      await waitForInlineSnippetEditorClosed(page);
      await page.waitForSelector('#pending-actions-widget');
      await page.locator('#pending-actions-widget .pending-actions-toggle').click();
      const proposeResp = await submitPendingActions(page);
      t.equal(proposeResp.status(), 200);

      // 2. License editing: open the inline editor on the Missing Licenses page.
      await openAccountMenu(page);
      await page.click('text=Missing Licenses');
      t.equal(await page.innerText('title'), 'Missing Licenses');
      await page.waitForSelector('#missing-licenses .change-container');
      await page.locator('#missing-licenses button:has-text("Edit Pattern")').first().click();
      await waitForInlineSnippetEditor(page);
      t.equal(
        await page.locator('#inline-snippet-editor button[data-action="create-pattern"]').count(),
        1,
        'admin gets the Create Pattern action in the inline editor'
      );
      // The missing-licenses editor is intentionally narrowed to Create Pattern + Cancel.
      t.equal(
        await page.locator('#inline-snippet-editor button[data-action="cancel"]').count(),
        1,
        'Cancel button present'
      );
      t.equal(
        await page.locator('#inline-snippet-editor button[aria-label="More actions"]').count(),
        0,
        'no extra actions dropdown on the missing-licenses editor'
      );
      for (const action of [
        'create-ignore',
        'propose-pattern',
        'propose-ignore',
        'propose-missing',
        'mark-non-license'
      ]) {
        t.equal(
          await page.locator(`#inline-snippet-editor button[data-action="${action}"]`).count(),
          0,
          `no ${action} action on the missing-licenses editor`
        );
      }

      // Author a unique pattern so it cannot md5-collide with earlier fixtures.
      await replaceInlineEditorDoc(page, patternText);
      await fillInlinePatternBasics(page, licenseName, '3');
      const [createResp] = await Promise.all([
        page.waitForResponse(resp => /\/snippet\/batch_decision/.test(resp.url())),
        page.locator('#inline-snippet-editor button[data-action="create-pattern"]').click()
      ]);
      t.equal(createResp.status(), 200);
      await page.waitForSelector('#missing-licenses .change-container', {state: 'detached'});
      t.match(
        await page.innerText('#missing-licenses .toast-item'),
        /Pattern created/,
        'pattern creation confirmed via toast and report cleared from the queue'
      );

      // Drain the reindex job queued by the new pattern so its match counts populate.
      const drainPage = await context.newPage();
      await drainPage.goto(performJobs, {timeout: 120000});
      await drainPage.close();

      // 3. Pattern performance: the new pattern shows on its license details page.
      await page.goto(`${url}/licenses/${licenseName}`);
      t.equal(await page.innerText('title'), `License details of ${licenseName}`);
      const card = page.locator('#license-details .license-pattern-card').first();
      await card.waitFor();
      t.match(await card.innerText(), /missing flow unique license pattern body/, 'new pattern body shown');
      t.match(await card.innerText(), /Risk 3/, 'new pattern risk shown');
    });

    await t.test('Create pattern from classify-snippets page (page mode)', async t => {
      // Fixture snippets are never AI-classified, and the default filter hides
      // unclassified ones - widen the filter so cards are guaranteed to render.
      await page.goto(`${url}/snippets?isClassified=false`);
      t.equal(await page.innerText('title'), 'Snippets');
      await page.waitForSelector('.snippet-container .snippet-likelyness a');

      // Pick a snippet card with a real file origin so the page-mode editor
      // has package context to render the "example shown here is from..." line.
      const cardWithFile = page
        .locator('.snippet-container')
        .filter({has: page.locator('.snippet-file a[href*="/reviews/file_view/"]')})
        .first();
      const [editorPage] = await Promise.all([
        context.waitForEvent('page'),
        cardWithFile.locator('.snippet-likelyness a').click()
      ]);
      await editorPage.waitForLoadState('load');
      t.equal(await editorPage.innerText('title'), 'Edit snippet');

      await editorPage.waitForSelector('#edit-snippet .cm-editor');
      await editorPage.waitForSelector('#edit-snippet input[name=license]');
      t.match(await editorPage.innerText('#edit-snippet button[data-action="create-pattern"]'), /Create Pattern/);
      // Page mode shows the source-file/package origin line (inline mode hides it).
      t.match(await editorPage.innerText('#edit-snippet'), /The example shown here is from the file/);

      const editorDoc = async () =>
        editorPage.evaluate(() => document.querySelector('#edit-snippet .cm-editor').cmView.state.doc.toString());
      const replaceEditorDoc = async text =>
        editorPage.evaluate(value => {
          const view = document.querySelector('#edit-snippet .cm-editor').cmView;
          view.dispatch({changes: {from: 0, to: view.state.doc.length, insert: value}});
        }, text);
      const originalEditorText = await editorDoc();

      // Success path: fill the form and append a unique marker into the
      // CodeMirror editor so the resulting pattern doesn't md5-collide with one
      // created by the prior batch subtests. Then retry - EditSnippet.vue
      // redirects to the new pattern's edit page on success.
      await editorPage.locator('#edit-snippet input[name=license]').fill('Page-Editor-License-1.0');
      await editorPage.locator('#edit-snippet select[name="risk"]').selectOption('2');
      await replaceEditorDoc(`${originalEditorText}\nunique-page-mode-test-marker`);
      const [okResp] = await Promise.all([
        editorPage.waitForResponse(resp => /\/snippet\/batch_decision/.test(resp.url())),
        editorPage.locator('#edit-snippet button[data-action="create-pattern"]').click()
      ]);
      t.equal(okResp.status(), 200);
      await editorPage.waitForURL(/\/licenses\/edit_pattern\/\d+/);
      t.equal(await editorPage.innerText('title'), 'Edit license pattern');
      await editorPage.close();
    });

    await t.test('Edit pattern page (Vue) - match count, editor, closest, update', async t => {
      // Pattern 1 is the Apache-2.0 fixture row ("You may obtain a copy of the
      // License at"). Visit the Vue page directly to exercise the same mount
      // that production links use.
      await page.goto(`${url}/licenses/edit_pattern/1`);
      t.equal(await page.innerText('title'), 'Edit license pattern');
      await page.waitForSelector('#edit-pattern[data-pattern]');

      // Form hydrates synchronously from the currentPattern global property.
      await page.waitForSelector('#edit-pattern input[name=license]');
      t.equal(await page.inputValue('#edit-pattern input[name=license]'), 'Apache-2.0');
      t.equal(await page.locator('#edit-pattern input#spdx').isDisabled(), true);

      // PatternCodeMirror mounts and is pre-filled with the saved pattern text.
      await page.waitForSelector('#edit-pattern .cm-editor');
      await page.waitForFunction(() => {
        const editor = document.querySelector('#edit-pattern .cm-editor');
        const view = editor && editor.cmView;
        return view && view.state.doc.toString().includes('You may obtain a copy of the License at');
      });

      // The match-count block opens in a loading state and then renders the
      // controller's count text. The spinner can resolve quickly, so just wait
      // until the loading icon is gone and assert on the final wording.
      await page.waitForFunction(() => {
        const el = document.querySelector('.edit-pattern-match-count');
        return el && !el.querySelector('i.fa-spin');
      });
      const countText = await page.innerText('.edit-pattern-match-count');
      t.match(countText, /(no matches|This pattern has)/, 'match count rendered after async load');
      t.equal(
        await page.locator('#edit-pattern .pattern-editor-tab[data-tab="edit"]').count(),
        1,
        'pattern editor shows the edit tab'
      );
      t.equal(
        await page.locator('#edit-pattern .pattern-editor-tab[data-tab="closest"]').count(),
        1,
        'pattern editor shows the closest-match tab'
      );
      t.equal(
        await page.locator('#edit-pattern .pattern-editor-tab-pane.is-active .cm-editor').count(),
        1,
        'edit form is active by default'
      );
      t.equal(
        await page.locator('#edit-pattern > .closest-container').count(),
        0,
        'closest match is not rendered below the pattern editor'
      );

      // Editing the pattern text in the CodeMirror editor must re-trigger
      // ClosestPattern's debounced fetch.
      const [refetchResp] = await Promise.all([
        page.waitForResponse(resp => /\/snippet\/closest/.test(resp.url())),
        page.evaluate(() => {
          const view = document.querySelector('#edit-pattern .cm-editor').cmView;
          view.dispatch({changes: {from: view.state.doc.length, insert: '\nedit-pattern-test-marker'}});
        })
      ]);
      t.equal(refetchResp.status(), 200, 'closest-match refetches after pattern edit');

      // Restore the original pattern text so the Update we're about to submit
      // doesn't drift fixture state for later tests.
      await page.evaluate(() => {
        const view = document.querySelector('#edit-pattern .cm-editor').cmView;
        const doc = view.state.doc.toString();
        view.dispatch({changes: {from: 0, to: doc.length, insert: doc.replace(/\nedit-pattern-test-marker$/, '')}});
      });

      // Dismissing the confirm dialog must leave us on the edit page (no DELETE
      // request fires).
      page.once('dialog', dialog => dialog.dismiss());
      await page.locator('#edit-pattern .del-pattern').click();
      t.match(page.url(), /\/licenses\/edit_pattern\/1/, 'cancelled delete stays on edit page');

      // Update button submits the standard form POST; the controller redirects
      // back to the same edit page with a flash message.
      await Promise.all([
        page.waitForURL(/\/licenses\/edit_pattern\/1/),
        page.locator('#edit-pattern button[type=submit]').click()
      ]);
      await page.waitForSelector('#edit-pattern[data-pattern]');
      t.equal(await page.innerText('title'), 'Edit license pattern');
    });

    await t.test('Edit pattern page (Vue) - license autocomplete predicts risk', async t => {
      // The dropdown is fed by /licenses/autocomplete.json on mount; wait for that
      // fetch so the suggestions are in place before we start typing.
      await Promise.all([
        page.waitForResponse(resp => /\/licenses\/autocomplete\.json/.test(resp.url())),
        page.goto(`${url}/licenses/edit_pattern/1`)
      ]);
      t.equal(await page.innerText('title'), 'Edit license pattern');
      await page.waitForSelector('#edit-pattern input[name=license]');

      // Force a risk that differs from the license we will pick, so a successful
      // prediction visibly overwrites it (Made-Up-License-1.0 was created at risk 3).
      await page.locator('#edit-pattern select[name=risk]').selectOption('9');

      const licenseInput = page.locator('#edit-pattern input[name=license]');
      await licenseInput.click();
      await licenseInput.fill('Made-Up');

      // Typing filters the dropdown down to the matching license.
      const suggestion = page.locator('#edit-pattern .autocomplete-item', {hasText: 'Made-Up-License-1.0'});
      await suggestion.first().waitFor();

      // Picking a suggestion fills the license name and predicts its risk.
      await suggestion.first().click();
      t.equal(await licenseInput.inputValue(), 'Made-Up-License-1.0', 'autocomplete fills the license name');
      t.equal(
        await page.locator('#edit-pattern select[name=risk]').inputValue(),
        '3',
        'autocomplete predicts the license risk'
      );

      // Navigate away without submitting so pattern 1 keeps its Apache-2.0 fixture state.
      await page.goto(url);
    });

    await t.test('New pattern page (Vue) - create form posts to /licenses/create_pattern', async t => {
      // Drive the same Vue mount with no pattern.id so it switches to "create" mode.
      await page.goto(`${url}/licenses/new_pattern?license-name=Vue-Create-Test-License`);
      t.equal(await page.innerText('title'), 'New license pattern');
      await page.waitForSelector('#edit-pattern[data-pattern]');

      // License field is pre-filled from the license-name query parameter.
      await page.waitForSelector('#edit-pattern input[name=license]');
      t.equal(await page.inputValue('#edit-pattern input[name=license]'), 'Vue-Create-Test-License');

      // Match count block and SPDX field are hidden in create mode (no pattern id yet).
      t.equal(await page.locator('.edit-pattern-match-count').count(), 0, 'no match count in create mode');
      t.equal(await page.locator('#edit-pattern #spdx').count(), 0, 'no SPDX field in create mode');

      // Delete button is hidden; submit button reads "Create".
      t.equal(await page.locator('#edit-pattern .del-pattern').count(), 0, 'no delete button in create mode');
      t.equal(await page.innerText('#edit-pattern button[type=submit]'), 'Create');

      // Form posts to the create endpoint.
      const action = await page.locator('#edit-pattern form').getAttribute('action');
      t.match(action, /\/licenses\/create_pattern$/, 'form action targets create endpoint');

      // PatternCodeMirror mounts empty; type a unique pattern body so the create succeeds
      // without colliding with any existing fixture pattern.
      await page.waitForSelector('#edit-pattern .cm-editor');
      await page.evaluate(() => {
        const view = document.querySelector('#edit-pattern .cm-editor').cmView;
        view.dispatch({changes: {from: 0, insert: 'unique-vue-create-test-pattern-body'}});
      });

      // Submit redirects to /licenses/edit_pattern/<new-id> with a flash message.
      await Promise.all([
        page.waitForURL(/\/licenses\/edit_pattern\/\d+/),
        page.locator('#edit-pattern button[type=submit]').click()
      ]);
      t.equal(await page.innerText('title'), 'Edit license pattern');
      // Now in edit mode: SPDX field and Delete button must be present.
      await page.waitForSelector('#edit-pattern #spdx');
      await page.waitForSelector('#edit-pattern .del-pattern');
      t.equal(await page.inputValue('#edit-pattern input[name=license]'), 'Vue-Create-Test-License');
    });

    await t.test('Licenses list links names with quotes', async t => {
      const name = "Monkey's Audio License";
      await page.goto(`${url}/licenses/new_pattern?${new URLSearchParams({'license-name': name})}`);
      await page.waitForSelector('#edit-pattern .cm-editor');
      await page.evaluate(() => {
        const view = document.querySelector('#edit-pattern .cm-editor').cmView;
        view.dispatch({changes: {from: 0, insert: 'unique-monkeys-audio-test-pattern-body'}});
      });
      await Promise.all([
        page.waitForURL(/\/licenses\/edit_pattern\/\d+/),
        page.locator('#edit-pattern button[type=submit]').click()
      ]);

      await page.goto(`${url}/licenses`);
      await page.click(`text=${name}`);
      t.equal(await page.innerText('title'), `License details of ${name}`);
    });

    await t.test('License details page (Vue) - inline edit updates pattern card', async t => {
      await page.goto(`${url}/licenses/Vue-Create-Test-License`);
      t.equal(await page.innerText('title'), 'License details of Vue-Create-Test-License');
      const card = page.locator('#license-details .license-pattern-card').first();
      await card.waitFor();
      await card.locator('button[data-action="edit-pattern-inline"]').click();
      await page.waitForSelector('#license-details .license-inline-editor .cm-editor');
      t.equal(await card.locator('.license-pattern-code').count(), 0, 'inline editor replaces the pattern preview');
      t.equal(
        await card.locator('.license-pattern-footer').count(),
        0,
        'inline editor replaces the pattern metadata footer'
      );
      t.equal(
        await card.locator('.pattern-editor-tab[data-tab="edit"]').count(),
        1,
        'inline editor shows the edit tab'
      );
      t.equal(
        await card.locator('.pattern-editor-tab[data-tab="closest"]').count(),
        1,
        'inline editor shows the closest-match tab'
      );
      await page.locator('#license-details .license-inline-editor select[name="risk"]').selectOption('4');
      await page.locator('#license-details .license-inline-editor button[type="submit"]').click();
      await page.waitForSelector('#license-details .license-inline-editor', {state: 'detached'});
      await page.waitForSelector('#license-details .toast-item.toast-success');
      t.match(await page.innerText('#license-details .license-pattern-card'), /Risk 4/);
    });

    await t.test('License details page (Vue) - combined edit renames, sets risk, clears SPDX', async t => {
      // Give Vue-Create-Test-License a second pattern at a different risk so it has mixed risks (its
      // first pattern was set to risk 4 by the inline-edit subtest above).
      await page.goto(`${url}/licenses/new_pattern?license-name=Vue-Create-Test-License`);
      await page.waitForSelector('#edit-pattern .cm-editor');
      await page.locator('#edit-pattern select[name=risk]').selectOption('7');
      await page.evaluate(() => {
        const view = document.querySelector('#edit-pattern .cm-editor').cmView;
        view.dispatch({changes: {from: 0, insert: 'second unique pattern body for the combined edit test'}});
      });
      await Promise.all([
        page.waitForURL(/\/licenses\/edit_pattern\/\d+/),
        page.locator('#edit-pattern button[type=submit]').click()
      ]);

      await page.goto(`${url}/licenses/Vue-Create-Test-License`);
      await page.waitForSelector('#license-edit-form');
      t.equal(await page.locator('.license-edit-warning').count(), 1, 'danger notice shown for mixed risks');
      t.equal(await page.inputValue('#license-edit-risk'), '', 'risk defaults to "Keep current" when risks are mixed');

      // First, set an SPDX in place (no rename) so the later clear is meaningful.
      await page.locator('#license-edit-spdx').fill('MIT');
      page.once('dialog', dialog => dialog.accept());
      await Promise.all([
        page.waitForResponse(resp => /\/licenses\/meta\//.test(resp.url()) && resp.request().method() === 'POST'),
        page.locator('#license-edit-form button[type="submit"]').click()
      ]);
      await page.waitForSelector('#license-details .toast-item');
      t.equal(await page.inputValue('#license-edit-spdx'), 'MIT', 'SPDX set in place without a reload');

      // Now rename + flatten the risk + clear the SPDX in one combined save; the page reloads under the
      // new name because the whole view keys on it.
      await page.locator('#license-edit-name').fill('Vue-Combined-Renamed');
      await page.locator('#license-edit-risk').selectOption('6');
      await page.locator('#license-edit-spdx').fill('');
      page.once('dialog', dialog => dialog.accept());
      await Promise.all([
        page.waitForURL(/\/licenses\/Vue-Combined-Renamed$/),
        page.locator('#license-edit-form button[type="submit"]').click()
      ]);

      t.equal(await page.innerText('title'), 'License details of Vue-Combined-Renamed', 'reloaded under the new name');
      await page.waitForSelector('#license-details .license-pattern-card');
      const cards = await page.locator('#license-details .license-pattern-card').allInnerTexts();
      t.equal(cards.length, 2, 'both patterns carried over to the new name');
      t.ok(
        cards.every(text => /Risk 6/.test(text)),
        'every pattern flattened to the chosen risk'
      );
      t.equal(await page.inputValue('#license-edit-spdx'), '', 'SPDX cleared by the combined edit');
      t.equal(await page.locator('.license-edit-warning').count(), 0, 'no danger notice once risks are uniform');

      // Drain the reindex jobs the rename queued so later subtests see a settled queue.
      const drainPage = await context.newPage();
      await drainPage.goto(performJobs, {timeout: 120000});
      await drainPage.close();
    });

    await t.test('Edit pattern page (Vue) - delete redirects to /licenses', async t => {
      // Use the throwaway pattern created in the classify-snippets subtest
      // above so we can exercise the destructive DELETE path without breaking
      // later assertions (Pattern Performance only checks Made-Up-License-1.0).
      await page.goto(`${url}/licenses/Page-Editor-License-1.0`);
      t.equal(await page.innerText('title'), 'License details of Page-Editor-License-1.0');
      const patternId = await page
        .locator('#license-details .license-pattern-card')
        .first()
        .getAttribute('data-pattern-id');
      t.ok(patternId, 'license details page exposes the pattern id');

      await page.goto(`${url}/licenses/edit_pattern/${patternId}`);
      t.equal(await page.innerText('title'), 'Edit license pattern');
      await page.waitForSelector('#edit-pattern[data-pattern]');
      await page.waitForSelector('#edit-pattern .del-pattern');

      // Accept the confirm dialog so the AJAX DELETE fires; the component
      // then navigates to /licenses.
      page.once('dialog', dialog => dialog.accept());
      await Promise.all([page.waitForURL(/\/licenses\/?(\?|#|$)/), page.locator('#edit-pattern .del-pattern').click()]);
      t.equal(await page.innerText('title'), 'List licenses', 'redirected to license list after delete');

      await page.goto(`${url}/audit?category=patterns`);
      await page.waitForSelector('#audit-log tbody > tr:nth-child(1) td:nth-child(4)');
      const removed = page.locator('#audit-log tbody > tr').first();
      t.match(await removed.innerText(), /Pattern removed/, 'the removal is the latest pattern event');
      t.match(await removed.innerText(), /Page-Editor-License-1\.0/, 'with what the pattern was');
      t.equal(await removed.locator('td:nth-child(3) a').count(), 0, 'a removed pattern has no link');
      const created = page.locator('#audit-log tbody > tr', {hasText: 'Vue-Create-Test-License'}).last();
      t.match(await created.innerText(), /Pattern created/, 'the creation from the new pattern page');
      t.match(await created.locator('td:nth-child(3) a').getAttribute('href'), /\/licenses\/edit_pattern\/\d+$/);
    });

    await t.test('Change Proposals: evidence panel and family label', async t => {
      await page.goto(`${url}/test/evidence_proposals`);
      await page.goto(`${url}/licenses/proposed`);
      await page.waitForSelector('#proposed-patterns .pattern-evidence');

      const families = page.locator('#proposed-patterns .change-family');
      t.equal(await families.count(), 2, 'each proposal of the family is labelled');
      t.match(await families.first().innerText(), /Evidence Corp spec notice/);
      t.equal(await page.locator('#proposed-patterns button', {hasText: 'Reject all'}).count(), 0, 'no bulk buttons');

      const card = n => page.locator('#proposed-patterns .change-container').nth(n);
      const evidence = page.locator('#proposed-patterns .pattern-evidence').first();
      t.equal(await evidence.locator('.evidence-skip').innerText(), '2024 evidence corp', 'skipped words shown greyed');
      t.match(
        await evidence.locator('.evidence-source').innerText(),
        /snippet lines 1-1, exactly as in the file; \$SKIP swallowed:\s*2024 evidence corp\s+Copyright 2024 Evidence Corp spec notice 2\. All rights reserved\./,
        'exact source shown'
      );
      t.equal(await evidence.locator('.evidence-text').count(), 1, 'source shown once, no second pattern view');
      t.match(await evidence.innerText(), /follows Any Proprietary risk 7/);
      t.equal(await evidence.locator('.evidence-precedent details[open]').count(), 0, 'agreeing precedent collapsed');
      t.equal(await card(0).locator('.change-footer').count(), 0, 'no closest-similarity footer next to evidence');
      t.equal(await evidence.locator('tr.evidence-agree').count(), 1, 'agreeing precedent marked');
      t.equal(await evidence.locator('tr.evidence-differ').count(), 1, 'differing precedent marked');
      t.match(await evidence.innerText(), /matches 3 snippets in 2 packages/);
      await evidence.locator('.evidence-impact summary').click();
      t.match(await evidence.innerText(), /evidence-pkg a\/NOTICE:4 · unresolved/, 'samples on demand');

      // The raw $SKIP pattern stays behind a toggle
      t.equal(await card(0).locator('.change-source').count(), 0, 'raw pattern hidden by default');
      await card(0).locator('.change-raw-toggle a').click();
      t.match(await card(0).locator('.change-source').innerText(), /\$SKIP5 Evidence Corp/, 'raw pattern on demand');

      for (let n = 0; n < 2; n++) {
        await page
          .locator('#proposed-patterns .change-container')
          .first()
          .locator('button', {hasText: 'Reject'})
          .click();
      }
      await page.waitForFunction(() => document.querySelectorAll('#proposed-patterns .pattern-evidence').length === 0);
      t.pass('proposals rejected one by one');
    });

    await t.test('Pattern Performance', async t => {
      await page.goto(url);
      await openAccountMenu(page);
      await page.click('text=Pattern Performance');
      t.equal(await page.innerText('title'), 'Pattern Performance');
      await page.waitForSelector('#recent-patterns .recent-pattern-header');
      const names = await page.locator('#recent-patterns .recent-pattern-header b').allInnerTexts();
      t.ok(names.includes('Made-Up-License-1.0'), 'Made-Up-License-1.0 listed among recent patterns');
    });

    await t.test('Snippet editor action layout (contributor)', async t => {
      // Switch to a contributor-only user via the wrapper helper. The dummy
      // login always picks up the admin "tester"; this route logs in as a
      // user that only has the 'contributor' role.
      await page.goto(`${url}/login_as_contributor`);
      await page.locator('#cavil-menubar .cavil-user-name', {hasText: 'contrib_tester'}).waitFor();

      // Pattern create/delete in earlier subtests enqueues reindex jobs
      // noted as pkg_2 - drain them so the report is not in its read-only
      // rebuild state, which takes the very actions away that are checked
      // below.
      const drainPage = await context.newPage();
      await drainPage.goto(performJobs, {timeout: 120000});
      await drainPage.close();

      // mojo#2 still has unresolved files - earlier subtests only *proposed*
      // against it (a non-resolving action).
      await page.goto(`${url}/reviews/details/2`);
      t.equal(await page.innerText('title'), 'Report for perl-Mojolicious');
      await page.waitForSelector('#license-chart');

      const href = await page.locator('#filelist-snippets a.file-link').first().getAttribute('href');
      const fileId = href.replace('#file-', '');
      await expandFileDetails(page, fileId);

      await openCreatePatternEditor(page, fileId);

      // No admin-only "Create Pattern" / "Ignore Pattern" buttons for contributor
      t.equal(
        await page.locator('#inline-snippet-editor button[data-action="create-pattern"]').count(),
        0,
        'no admin Create Pattern button'
      );
      t.equal(
        await page.locator('#inline-snippet-editor button[data-action="create-ignore"]').count(),
        0,
        'no admin Ignore Pattern button'
      );

      // Primary slot: Propose Pattern (green)
      const propose = page.locator('#inline-snippet-editor button[data-action="propose-pattern"]');
      t.equal(await propose.count(), 1);
      t.match(await propose.innerText(), /Propose Pattern/);
      t.ok(await propose.evaluate(el => el.classList.contains('btn-success')), 'Propose Pattern is the green primary');

      // Secondary slot: Propose Ignore (neutral)
      const ignore = page.locator('#inline-snippet-editor button[data-action="propose-ignore"]');
      t.equal(await ignore.count(), 1);
      t.match(await ignore.innerText(), /Propose Ignore/);
      t.ok(await ignore.evaluate(el => el.classList.contains('snippet-editor-neutral')), 'Propose Ignore is neutral');

      // Shared More actions dropdown contains exactly "Missing License"
      await page.locator('#inline-snippet-editor button[aria-label="More actions"]').click();
      const items = await page.locator('#inline-snippet-editor .dropdown-menu a.dropdown-item').allInnerTexts();
      t.same(
        items.map(s => s.trim()),
        ['Missing License'],
        'contributor More actions dropdown holds just Missing License'
      );
      await page.keyboard.press('Escape');

      // Cancel closes the inline editor
      await page.locator('#inline-snippet-editor button[data-action="cancel"]').click();
      await waitForInlineSnippetEditorClosed(page);
    });

    await t.test('Proposing from the snippet editor page lands on the proposals with a toast', async t => {
      const href = await page.locator('#filelist-snippets a.file-link').last().getAttribute('href');
      const fileId = href.replace('#file-', '');
      await expandFileDetails(page, fileId);
      // The pen opens the inline editor on click, its href is the standalone editor for a new tab
      const editHref = await page.locator(`#file-details-${fileId} td.quick-actions a`).first().getAttribute('href');
      const editorPage = await context.newPage();
      await editorPage.goto(url + editHref);
      await editorPage.waitForSelector('#edit-snippet button[data-action="propose-ignore"]');

      await editorPage.locator('#edit-snippet button[data-action="propose-ignore"]').click();
      await editorPage.waitForURL(/\/licenses\/proposed$/);
      t.match(await editorPage.innerText('.toast-item'), /Proposal submitted/, 'confirmed with a toast');
      await editorPage.reload();
      await editorPage.waitForSelector('.change-header');
      t.equal(await editorPage.locator('.toast-item').count(), 0, 'the toast is shown once');
      await editorPage.close();
    });

    await t.test('Unrated license: grey in the report, curators rate it on the license page', async t => {
      const saveRisk = async (target, risk) => {
        await target.locator('#license-edit-risk').selectOption(risk);
        target.once('dialog', dialog => dialog.accept());
        await Promise.all([
          target.waitForResponse(resp => /\/licenses\/meta\//.test(resp.url()) && resp.request().method() === 'POST'),
          target.locator('#license-edit-form button[type="submit"]').click()
        ]);
        const drainPage = await context.newPage();
        await drainPage.goto(performJobs, {timeout: 120000});
        await drainPage.close();
      };

      await page.goto(`${url}/login`);
      await page.goto(`${url}/licenses/Apache-2.0`);
      await page.waitForSelector('#license-edit-form');
      t.equal(
        await page.locator('#license-edit-risk option[value="8"]').innerText(),
        '8 - Unrated',
        'risk options carry their names'
      );
      await saveRisk(page, '8');

      await page.goto(`${url}/licenses`);
      await page.waitForSelector('#cavil-licenses-unrated');
      await Promise.all([
        page.waitForResponse(
          resp => /\/pagination\/licenses\/known/.test(resp.url()) && resp.url().includes('unrated=true')
        ),
        page.click('#cavil-licenses-unrated')
      ]);
      await page.waitForSelector('.known-licenses-list tbody tr td.cavil-list-primary');
      t.same(
        await page.locator('.known-licenses-list td.cavil-list-primary').allInnerTexts(),
        ['Apache-2.0'],
        'only licenses with unrated patterns'
      );
      await page.reload();
      await page.waitForSelector('.known-licenses-list td.cavil-list-primary');
      t.equal(await page.getAttribute('#cavil-licenses-unrated', 'aria-pressed'), 'true', 'kept across a reload');
      await page.click('#cavil-licenses-unrated');
      await page.reload();
      await page.waitForSelector('.known-licenses-list td.cavil-list-primary');
      t.notMatch(
        await page.getAttribute('#cavil-licenses-unrated', 'class'),
        /is-active/,
        'off stays off after a reload'
      );
      t.ok((await page.locator('.known-licenses-list td.cavil-list-primary').count()) > 1, 'all licenses again');

      const reportUrl = `${url}/reviews/details/2`;
      await page.goto(reportUrl);
      await page.waitForSelector('#risk-8');
      t.match(await page.innerText('#risk-8'), /Apache-2\.0/, 'unrated license in its own section');
      const section = page.locator('.risk-license-section').filter({has: page.locator('#risk-8')});
      t.match(await section.locator('.risk-license-heading').innerText(), /Unrated, waiting for a lawyer/);
      t.match(await section.locator('.risk-license-heading .badge').getAttribute('class'), /cavil-risk-unknown-badge/);
      t.equal(await section.locator('.risk-license-rate').count(), 1, 'admins can rate');
      await section.locator('.cavil-notice-help-button').click();
      const help = page.locator('.help-modal.show');
      await help.waitFor();
      t.match(await help.innerText(), /Unrated licenses[\s\S]*Rate link/, 'the unrated tab explains itself');
      await help.locator('.btn-close').click();
      await help.waitFor({state: 'detached'});
      await page.locator('.modal-backdrop').waitFor({state: 'detached'});

      await page.goto(`${url}/login_as_contributor`);
      await page.goto(reportUrl);
      await page.waitForSelector('#risk-8');
      t.equal(await page.locator('.risk-license-rate').count(), 0, 'contributors cannot');

      await page.goto(`${url}/login_as_lawyer`);
      await page.goto(reportUrl);
      await page.waitForSelector('#risk-8');
      const rate = page.locator('.risk-license-rate');
      t.equal(await rate.getAttribute('href'), '/licenses/Apache-2.0', 'links to the license page');
      const [licensePage] = await Promise.all([context.waitForEvent('page'), rate.click()]);
      await licensePage.waitForSelector('#license-edit-form');
      await saveRisk(licensePage, '5');
      await licensePage.close();

      await page.goto(reportUrl);
      await page.waitForSelector('#risk-5');
      t.match(await page.innerText('#risk-5'), /Apache-2\.0/, 'rated license back in its tier');
      t.equal(await page.locator('#risk-8').count(), 0, 'nothing unrated left');

      await page.goto(`${url}/licenses?unrated=true`);
      await page.waitForSelector('#all-done');
      t.match(await page.innerText('#all-done'), /No licenses found/, 'no unrated licenses left');
    });

    t.test('Console errors', t => {
      assertNoUnexpectedConsoleErrors(t, errorLogs);
      t.end();
    });
  } finally {
    await ui.teardown();
  }
});
