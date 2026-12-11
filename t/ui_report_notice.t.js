#!/usr/bin/env node
import {assertNoUnexpectedConsoleErrors, launchUi, skipUnlessOnline} from './lib/ui_helpers.js';
import t from 'tap';

// The "why this needs review" box summarizes the diff against the closest
// previous review as plain text (including a count of new unresolved matches).
// The individual new files are flagged with a "new" badge in the Risk 9
// unresolved-matches section, driven by the structured diff report stored at
// analyze time - complete coverage, alongside each file's similarity and
// estimated risk. New licenses get the same badge in their risk bucket. The
// "report_notice" fixture builds two synthetic versions of one package through
// the real pipeline: version 1 is accepted, version 2 (id 2) adds eight
// brand-new unresolved files and one brand-new Apache-2.0 license. A second
// package (ids 3 and 4) covers the zero-delta notice.
t.test('Cavil UI - new unresolved matches badges', skipUnlessOnline, async t => {
  process.env.JS_UI_FIXTURES = 'report_notice';
  const ui = await launchUi('js_ui_report_notice');
  const {page, url, errorLogs} = ui;

  try {
    await page.goto(url);
    await page.click('text=Login');
    await page.goto(`${url}/reviews/details/2`);
    await page.waitForSelector('#review-information');

    await t.test('box summarizes the diff as plain text, with no file links', async t => {
      // Only the compared report id is a link; the individual files are not

      const box = await page.innerText('#review-information');
      t.match(box, /New unresolved matches in 8 files/, 'box shows the full count of new unresolved files');
      t.equal(await page.locator('#review-information a').count(), 1, 'box links nothing but the compared report');
    });

    await t.test('the compared report id is a link that opens in a new tab', async t => {
      const box = await page.innerText('#review-information');
      t.match(box, /Diff to closest match 1/, 'box names the closest match');

      const link = page.locator('#review-information a');
      t.equal((await link.innerText()).trim(), '1', 'the package id itself is the link');
      t.equal(await link.getAttribute('href'), '/reviews/details/1', 'link points at the compared report');
      t.equal(await link.getAttribute('target'), '_blank', 'link opens in another tab');

      const [popup] = await Promise.all([page.waitForEvent('popup'), link.click()]);
      await popup.waitForSelector('.report-metadata-name');
      t.match(popup.url(), /\/reviews\/details\/1$/, 'the new tab shows the compared report');
      t.match(await popup.innerText('.report-metadata-name'), /report-notice/, 'it is a real report page');
      await popup.close();
    });

    await t.test('an AI recommendation names every issue and who resolves it', async t => {
      await page.goto(`${url}/reviews/details/1`);
      const labels = page.locator('#ai-recommendation .cavil-issue-label');
      await labels.first().waitFor();
      t.same(
        (await labels.allInnerTexts()).map(text => text.trim()),
        ['compatibility', 'packaging fix'],
        'all issues in the meta line, worst first'
      );
      t.equal(await labels.first().locator('.fa-scale-balanced').count(), 1, 'with the lawyer glyph');
      t.equal(await labels.last().locator('.fa-cube').count(), 1, 'and the packager glyph');
      await page.goto(`${url}/reviews/details/2`);
      await page.waitForSelector('#ai-recommendation');
      t.equal(await page.locator('#ai-recommendation .cavil-issue-label').count(), 0, 'none without an issue tag');
    });

    await t.test('an AI recommendation below the box leads to its note', async t => {
      const rec = page.locator('#ai-recommendation');
      t.match(await rec.innerText(), /I recommend\s+accepting\s+this review/, 'verdict in a sentence');
      t.match(await rec.innerText(), /Sent by review-bot · /, 'a bot account sent it');
      t.equal(await rec.locator('.ai-recommendation-success').count(), 1, 'accept is green');

      await rec.click();
      await page.waitForSelector('#report-notes-pane.is-active .report-note-highlight');
      t.match(page.url(), /#note-\d+$/, 'the URL is a permalink to the note');
      t.match(await page.innerText('.report-note-highlight'), /Declared license matches/);
      t.equal(await page.locator('.report-note-highlight [data-note-verdict="accept"]').count(), 1, 'verdict badge');

      // Clicking again from the top has to scroll back down, even though the hash does not change
      await page.waitForSelector('.report-note-highlight', {state: 'detached'});
      await page.evaluate(() => window.scrollTo(0, 0));
      await rec.click();
      await page.waitForSelector('.report-note-highlight');
      t.ok(await page.locator('.report-note-highlight').isVisible(), 'the note is highlighted again');
      await page.click('[data-tab="review"]');
    });

    await t.test('every new unresolved file is badged in the Risk 9 section', async t => {
      await page.waitForSelector('#filelist-snippets .risk-new');
      const rows = page.locator('#filelist-snippets .risk-unresolved-item');
      const badges = page.locator('#filelist-snippets .risk-new');
      t.equal(await rows.count(), 8, 'all eight unresolved files are listed');
      t.equal(await badges.count(), 8, 'all eight are badged "new" (complete coverage, no cap)');
      t.equal((await badges.first().innerText()).trim().toLowerCase(), 'new', 'badge reads "new"');

      // The badge sits alongside the similarity + estimated-risk already shown
      const firstRow = rows.first();
      t.ok(await firstRow.locator('.risk-unresolved-match').count(), 'row still shows similarity');
      t.ok(await firstRow.locator('.risk-unresolved-estimate').count(), 'row still shows estimated risk');
    });

    await t.test('a new license is badged in its risk bucket', async t => {
      const apacheRow = page
        .locator('.risk-license-item')
        .filter({has: page.locator('.risk-license-name', {hasText: 'Apache-2.0'})});
      await apacheRow.first().waitFor();
      t.equal(await apacheRow.locator('.risk-new').count(), 1, 'the brand-new Apache-2.0 license is badged "new"');
    });

    // The other notice shape that names an older review by id
    await t.test('the "no significant difference" notice links its id too', async t => {
      await page.goto(`${url}/reviews/details/4`);
      await page.waitForSelector('#review-information');

      const box = await page.innerText('#review-information');
      t.match(box, /Not found any significant difference against 3/, 'box names the review it matched');

      const link = page.locator('#review-information a');
      t.equal(await link.count(), 1, 'the id is the only link');
      t.equal((await link.innerText()).trim(), '3', 'the package id itself is the link');
      t.equal(await link.getAttribute('href'), '/reviews/details/3', 'link points at the matched report');
      t.equal(await link.getAttribute('target'), '_blank', 'link opens in another tab');
      t.equal(await page.locator('#ai-recommendation').count(), 0, 'no AI note, no recommendation');
    });

    await t.test('a limitation note holds the next version and links where it was noted', async t => {
      await page.goto(`${url}/reviews/details/3`);
      await page.click('[data-tab="notes"]');
      await page.locator('[data-composer-input="new"]').fill('Only with approval');
      await page.click('[data-note-lawyer-only]');
      await page.click('[data-note-limitation]');
      t.equal(
        await page.getAttribute('[data-note-lawyer-only]', 'aria-pressed'),
        'false',
        'a limitation is not lawyer-only'
      );
      t.equal(await page.getAttribute('[data-note-limitation]', 'aria-pressed'), 'true', 'one kind at a time');
      const [post] = await Promise.all([
        page.waitForResponse(res => /\/reviews\/notes\/3$/.test(res.url()) && res.request().method() === 'POST'),
        page.locator('[data-composer-save="new"]').click()
      ]);
      t.equal(post.status(), 200, 'posted');
      const card = page.locator('.report-note-limitation');
      await card.waitFor();
      t.equal(await card.locator('[data-note-limitation-badge]').count(), 1, 'the card carries the badge');
      t.equal(await card.locator('[data-note-pin]').count(), 0, 'and no pin button');

      // Package 4 was auto-accepted against 3, a bot reopening it brings it back through the auto review
      const reopen = await page.request.post(`${url}/packages/import/4`, {
        headers: {Authorization: 'Token test_token'},
        form: {state: 'new'}
      });
      t.equal(reopen.status(), 200, 'reopened');
      await page.goto(`${url}/perform_jobs`);
      await page.goto(`${url}/reviews/details/4`);
      await page.waitForSelector('#review-information');

      const box = await page.innerText('#review-information');
      t.match(box, /Limitation noted in 3\s+Only with approval/, 'box quotes the limitation');
      const link = page.locator('#review-information a').first();
      t.equal((await link.innerText()).trim(), '3', 'the review it was noted on is a link');
      t.equal(await link.getAttribute('href'), '/reviews/details/3', 'link points at that review');
      t.match(box, /Otherwise accepted no significant difference against 3$/, 'blocked');
      t.equal(await page.locator('#review-information a').count(), 2, 'both ids are links');

      await page.goto(url);
      const row = page.locator('#open-reviews tbody > tr').filter({has: page.locator('a[href="/reviews/details/4"]')});
      await row.first().waitFor();
      t.equal(
        await row.locator('.cavil-list-notes.is-limitation .fa-triangle-exclamation').count(),
        1,
        'the listing warns about the limitation'
      );
    });

    await t.test('removing the limitation lets the next version be accepted automatically again', async t => {
      await page.goto(`${url}/reviews/details/3`);
      await page.click('[data-tab="notes"]');
      const card = page.locator('.report-note-limitation');
      await card.waitFor();
      let question;
      page.once('dialog', dialog => {
        question = dialog.message();
        dialog.accept();
      });
      await Promise.all([
        page.waitForResponse(res => /\/reviews\/notes\/\d+$/.test(res.url()) && res.request().method() === 'DELETE'),
        card.locator('.report-note-delete').click()
      ]);
      t.match(question, /^Remove this limitation\? Future versions of report-notice-\S+ can be accepted/, 'warns');

      await page.goto(`${url}/perform_jobs`);
      const pkg = await page.request.get(`${url}/package/4`, {headers: {Authorization: 'Token test_token'}});
      t.match((await pkg.json()).state, /^acceptable/, 'held version accepted without a reindex');
    });

    await t.test('the review form sets and lifts the limitation together with the decision', async t => {
      const checkbox = page.locator('[data-limitation-checkbox]');
      const effect = page.locator('[data-limitation-effect]');
      const accept = () =>
        Promise.all([
          page.waitForResponse(res => /\/reviews\/review_package\/3$/.test(res.url())),
          page.click('#acceptable')
        ]);
      const state = async () => {
        await page.goto(`${url}/perform_jobs`);
        const pkg = await page.request.get(`${url}/package/4`, {headers: {Authorization: 'Token test_token'}});
        return (await pkg.json()).state;
      };

      await page.goto(`${url}/reviews/details/3`);
      await page.click('[data-tab="notes"]');
      await page.locator('.report-notes-list, .report-notes-empty').first().waitFor();
      t.equal(await checkbox.isChecked(), false, 'unchecked without a limitation');
      t.equal(await effect.count(), 0, 'and nothing to explain');

      await page.click('.metadata-review-editor .cm-content');
      await page.keyboard.press('ControlOrMeta+a');
      await page.keyboard.type('Only for internal use');
      await checkbox.check();
      t.match(await effect.innerText(), /^Accepting saves your comment as a limitation\.$/, 'says what accepting does');
      const [review] = await accept();
      t.equal(review.status(), 200, 'accepted');
      const card = page.locator('.report-note-limitation');
      await card.waitFor();
      t.match(await card.innerText(), /Only for internal use/, 'the comment is the limitation, shown right away');

      await page.request.post(`${url}/packages/import/4`, {
        headers: {Authorization: 'Token test_token'},
        form: {state: 'new'}
      });
      t.equal(await state(), 'new', 'the next version is held');

      await page.goto(`${url}/reviews/details/3`);
      await effect.waitFor();
      t.equal(await checkbox.isChecked(), true, 'checked while the limitation exists');
      t.equal(await effect.innerText(), 'Noted in this review.', 'names where it was noted');
      await checkbox.uncheck();
      t.match(
        await effect.innerText(),
        /Accepting removes the limitation\. Future versions can be accepted automatically\.$/,
        'warns before removing it'
      );
      t.equal(await page.locator('[data-limitation-effect].is-removing .fa-triangle-exclamation').count(), 1, 'loudly');
      await accept();
      await effect.waitFor({state: 'detached'});
      t.equal(await checkbox.isChecked(), false, 'unchecked again');
      t.match(await state(), /^acceptable/, 'the held version is accepted automatically again');
    });

    assertNoUnexpectedConsoleErrors(t, errorLogs);
  } finally {
    delete process.env.JS_UI_FIXTURES;
    await ui.teardown();
  }
});
