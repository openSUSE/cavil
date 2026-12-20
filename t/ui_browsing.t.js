#!/usr/bin/env node
import {assertNoUnexpectedConsoleErrors, launchUi, openAccountMenu, skipUnlessOnline} from './lib/ui_helpers.js';
import t from 'tap';

// Admin browsing surface: the read-mostly pages an admin clicks through
// before doing real work. Login, the menubar, the basic list pages, and
// the account-menu landing pages (Missing Licenses, Statistics, ...). This
// file does not create or mutate patterns, notes, or reviews - those belong
// in the dedicated subject files.
t.test('Cavil UI - admin browsing', skipUnlessOnline, async t => {
  const ui = await launchUi('js_ui_browsing');
  const {page, url, errorLogs} = ui;

  try {
    await t.test('Login', async t => {
      await page.goto(url);
      t.equal(await page.innerText('title'), 'List open reviews');
      await page.click('text=Login');
      t.equal(await page.innerText('title'), 'List open reviews');
      await openAccountMenu(page);
      await page.click('text=Logout');
      t.equal(await page.innerText('title'), 'List open reviews');
      await page.click('text=Login');
      t.equal(await page.innerText('title'), 'List open reviews');
    });

    await t.test('Minion dashboard', async t => {
      await page.goto(url);
      await openAccountMenu(page);
      await page.click('text="Minion Dashboard"');
      t.match(await page.innerText('title'), /Minion/);
      await page.click('text=Back to Site');
      t.equal(await page.innerText('title'), 'List open reviews');
    });

    await t.test('Navigation (logged in)', async t => {
      await page.goto(url);
      t.equal(await page.innerText('title'), 'List open reviews');
      await page.click('text=Open Reviews');
      t.equal(await page.innerText('title'), 'List open reviews');
      await page.click('text=Recently Reviewed');
      t.equal(await page.innerText('title'), 'List recent reviews');
      await page.click('text=Products');
      t.equal(await page.innerText('title'), 'List products');
      await page.click('text=Licenses');
      t.equal(await page.innerText('title'), 'List licenses');
    });

    await t.test('Products (grouping and curator annotation)', async t => {
      // Report metadata collapses a package's codestreams into the curated product name (pristine state,
      // checked before any mutation below so it does not depend on test ordering)
      await page.goto(url);
      await page.click('text=Artistic');
      t.equal(await page.innerText('title'), 'Report for perl-Mojolicious');
      await page.waitForSelector('#license-chart');
      t.ok(
        (await page.locator('.report-metadata-list a', {hasText: 'Multi-Linux Manager'}).count()) > 0,
        'report shows the curated product name'
      );

      // The annotated codestreams collapse into one deliverable row; the unannotated one stays a singleton
      await page.goto(url);
      await page.click('text=Products');
      t.equal(await page.innerText('title'), 'List products');
      await page.waitForSelector('#known-products tbody > tr');
      const mlm = page.locator('#known-products tbody > tr').filter({hasText: 'Multi-Linux Manager'}).first();
      await mlm.waitFor();
      t.match(await mlm.innerText(), /codestreams/, 'annotated codestreams collapse into one group');
      t.equal(
        await page.locator('#known-products tbody > tr').filter({hasText: 'openSUSE:Factory'}).count(),
        1,
        'unannotated codestream stays a singleton'
      );

      // Product links navigate in-page, not in a new tab
      t.equal(await mlm.locator('a[target="_blank"]').count(), 0, 'listing links stay in the same tab');

      // Toggling the grouping chip off switches to a flat view with each codestream's product exposed
      await Promise.all([
        page.waitForResponse(
          resp => /\/pagination\/products\/known/.test(resp.url()) && resp.url().includes('grouped=false')
        ),
        page.click('#cavil-products-grouped')
      ]);
      const flatRow = page.locator('#known-products tbody > tr').filter({hasText: 'MLM51:Update'}).first();
      await flatRow.waitFor();
      t.match(await flatRow.innerText(), /Multi-Linux Manager/, 'flat view exposes each codestream product');

      // Back to the default grouped view for the drill-down
      await page.goto(url);
      await page.click('text=Products');
      await page.waitForSelector('#known-products tbody > tr');
      const grouped = page.locator('#known-products tbody > tr').filter({hasText: 'Multi-Linux Manager'}).first();
      await grouped.waitFor();

      // Drilling into the group: the aggregate page has no annotation form but lists its member codestreams
      await grouped.locator('a').first().click();
      await page.waitForSelector('#product-reviews .cavil-codestreams');
      t.equal(await page.locator('#cavil-product-annotation').count(), 0, 'group page has no annotation form');
      await page.click('.cavil-codestreams > summary');
      t.equal(await page.locator('.cavil-codestreams a').count(), 2, 'group lists its member codestreams');

      // From a member codestream the annotation is editable and pre-filled with the current product
      await page.locator('.cavil-codestreams a').filter({hasText: 'MLM51:Update'}).first().click();
      await page.waitForSelector('#cavil-product-annotation');
      t.equal(await page.inputValue('#cavil-product-annotation'), 'Multi-Linux Manager', 'annotation is pre-filled');

      // Clearing the annotation returns the codestream to the listing as its own row (no dead end)
      await page.fill('#cavil-product-annotation', '');
      await Promise.all([
        page.waitForResponse(resp => /\/products\/.*\/annotation/.test(resp.url())),
        page.click('#cavil-save-annotation')
      ]);
      await page.waitForSelector('#cavil-save-annotation .fa-check');
      await page.goto(url);
      await page.click('text=Products');
      await page.waitForSelector('#known-products tbody > tr');
      t.equal(
        await page.locator('#known-products tbody > tr').filter({hasText: 'MLM51:Update'}).count(),
        1,
        'cleared codestream reappears as its own row'
      );

      // A curator can also set an annotation on a standalone codestream
      await page.goto(`${url}/products/openSUSE:Factory`);
      await page.waitForSelector('#cavil-product-annotation');
      await page.fill('#cavil-product-annotation', 'Tumbleweed Family');
      await Promise.all([
        page.waitForResponse(resp => /\/products\/.*\/annotation/.test(resp.url())),
        page.click('#cavil-save-annotation')
      ]);
      await page.waitForSelector('#cavil-save-annotation .fa-check');

      // The review priority override is saved with the same button and survives a reload
      t.equal(await page.inputValue('#cavil-product-priority'), '', 'priority defaults to the bots');
      await page.selectOption('#cavil-product-priority', '6');
      await Promise.all([
        page.waitForResponse(resp => /\/products\/.*\/annotation/.test(resp.url())),
        page.click('#cavil-save-annotation')
      ]);
      await page.waitForSelector('#cavil-save-annotation .fa-check');
      await page.reload();
      await page.waitForSelector('#cavil-product-priority');
      t.equal(await page.inputValue('#cavil-product-priority'), '6', 'priority override is pre-selected');
    });

    await t.test('Open reviews (logged in)', async t => {
      await page.goto(url);
      t.equal(await page.innerText('title'), 'List open reviews');
      await page.waitForSelector('#open-reviews tbody > tr:nth-child(10)');
      t.equal(await page.innerText('#open-reviews tbody > tr:nth-child(1) > td:nth-child(2)'), 'mojo#1');
      t.match(await page.innerText('#open-reviews tbody > tr:nth-child(1) > td:nth-child(3)'), /ago/);
      t.equal(await page.innerText('#open-reviews tbody > tr:nth-child(1) > td:nth-child(4)'), 'perl-Mojolicious');
      t.match(await page.innerText('#open-reviews tbody > tr:nth-child(1) > td:nth-child(5)'), /Artistic/);

      await page.click('text=Next');
      t.equal(await page.innerText('#open-reviews tbody > tr:nth-child(1) > td:nth-child(2)'), 'test#7');
      t.equal(
        await page.innerText('#open-reviews tbody > tr:nth-child(1) > td:nth-child(3)'),
        '',
        'no import time yet'
      );
      t.equal(await page.innerText('#open-reviews tbody > tr:nth-child(1) > td:nth-child(4)'), 'perl-UI-Test7');
      t.equal(await page.innerText('#open-reviews tbody > tr:nth-child(1) > td:nth-child(5)'), 'not yet imported');

      await page.click('text=Previous');
      t.equal(await page.innerText('#open-reviews tbody > tr:nth-child(1) > td:nth-child(2)'), 'mojo#1');
      t.match(await page.innerText('#open-reviews tbody > tr:nth-child(1) > td:nth-child(3)'), /ago/);
      t.equal(await page.innerText('#open-reviews tbody > tr:nth-child(1) > td:nth-child(4)'), 'perl-Mojolicious');
      t.match(await page.innerText('#open-reviews tbody > tr:nth-child(1) > td:nth-child(5)'), /Artistic/);
    });

    await t.test('CVE badge next to the external link', async t => {
      await page.route('**/pagination/reviews/open*', async route => {
        const response = await route.fetch();
        const data = await response.json();
        // A bare "CVE" tag counts too, and a hostile tag proves the badge escapes tag content.
        if (data.page && data.page[0]) data.page[0].tags = ['CVE', 'CVE-<img src=x onerror=alert(1)>'];
        await route.fulfill({response, json: data});
      });

      await page.goto(url);
      const badge = page.locator('#open-reviews tbody > tr:nth-child(1) .cavil-list-link .cavil-cve-badge');
      await badge.waitFor();
      t.equal(await badge.innerText(), 'CVE', 'CVE badge sits in the link cell for a CVE-tagged review');
      t.match(await badge.getAttribute('title'), /security fixes/, 'badge explains the CVE');
      t.equal(
        await page.locator('#open-reviews tbody > tr:nth-child(1) img').count(),
        0,
        'hostile tag content is escaped, not rendered as HTML'
      );

      await page.unroute('**/pagination/reviews/open*');
    });

    await t.test('CVE badge on recent reviews', async t => {
      // ui_fixtures has no reviewed packages, so inject a synthetic recent row to exercise the wiring.
      const now = Date.now() / 1000;
      await page.route('**/pagination/reviews/recent*', async route => {
        const response = await route.fetch();
        const data = await response.json();
        data.page = [
          {
            id: 999999,
            name: 'cve-recent-test',
            external_link: 'ibs#4321',
            imported_epoch: now,
            reviewed_epoch: now,
            unpacked_epoch: now,
            indexed_epoch: now,
            checksum: 'deadbeefdeadbeefdeadbeefdeadbeef',
            unresolved_matches: 0,
            priority: 5,
            result: 'ok',
            state: 'acceptable',
            login: 'tester',
            tags: ['CVE']
          }
        ];
        data.total = 1;
        data.start = 1;
        data.end = 1;
        await route.fulfill({response, json: data});
      });

      await page.goto(url);
      await page.click('text=Recently Reviewed');
      const badge = page.locator('#recent-reviews tbody > tr:nth-child(1) .cavil-list-link .cavil-cve-badge');
      await badge.waitFor();
      t.equal(await badge.innerText(), 'CVE', 'CVE badge sits in the recent-reviews link cell');

      // A fresh click (no filter typed first) must refetch with the tag filter, not the stale empty one
      await Promise.all([
        page.waitForResponse(
          resp => /\/pagination\/reviews\/recent/.test(resp.url()) && /filter=tag(%3A|%3D|:|=)CVE/i.test(resp.url())
        ),
        badge.click()
      ]);
      t.equal(
        await page.inputValue('#recent-reviews-filter-input'),
        'tag=CVE',
        'badge click fills the recent filter box and refetches with it'
      );

      await page.unroute('**/pagination/reviews/recent*');
    });

    await t.test('Filter reviews by CVE tag', async t => {
      await page.goto(url);
      await page.waitForSelector('#open-reviews tbody > tr:nth-child(1)');

      // Typing a tag:field token narrows to the one CVE-tagged fixture (harbor-helm)
      await Promise.all([
        page.waitForResponse(
          resp => /\/pagination\/reviews\/open/.test(resp.url()) && /filter=tag(%3A|%3D|:|=)CVE/i.test(resp.url())
        ),
        (async () => {
          await page.fill('#open-reviews-filter-input', 'tag:CVE');
          await page.press('#open-reviews-filter-input', 'Enter');
        })()
      ]);
      await page.waitForFunction(() => document.querySelectorAll('#open-reviews tbody > tr').length === 1);
      const row = page.locator('#open-reviews tbody > tr').first();
      t.match(await row.innerText(), /harbor-helm/, 'only the CVE-tagged review remains');
      t.equal(await row.locator('.cavil-cve-badge').count(), 1, 'the surviving row keeps its CVE badge');

      // Clicking the badge is the point-and-click path into the same filter
      await Promise.all([
        page.waitForResponse(
          resp => /\/pagination\/reviews\/open/.test(resp.url()) && /filter=tag(%3A|%3D|:|=)CVE/i.test(resp.url())
        ),
        row.locator('.cavil-cve-badge').click()
      ]);
      t.equal(await page.inputValue('#open-reviews-filter-input'), 'tag=CVE', 'badge click fills the filter box');
    });

    await t.test('Note icons and the Annotated filter', async t => {
      await page.goto(url);
      await page.waitForSelector('#open-reviews tbody > tr:nth-child(10)');

      // One fixture package per state: perl-UI-Test1 an agent review naming an issue, perl-UI-Test2 one that
      // does not, perl-Mojolicious a human one (it also has an AI-assisted note, untagged, which must not promote
      // it), harbor-helm a plain note
      const row = text => page.locator('#open-reviews tbody > tr').filter({hasText: text}).first();
      const [mojo1, mojo2, harbor, robot, issue] = ['mojo#1', 'mojo#2', 'harbor-helm', 'test#2', 'test#1'].map(row);
      t.equal(await robot.locator('.cavil-list-notes.is-ai .fa-robot').count(), 1, 'robot for an agent review');
      t.equal(
        await mojo1.locator('.cavil-list-notes.is-review .fa-note-sticky').count(),
        1,
        'filled note for a human review, an untagged AI note does not make it an agent review'
      );
      t.equal(
        await harbor.locator('.cavil-list-notes:not(.is-review, .is-ai)').count(),
        1,
        'muted note for a plain note'
      );
      t.equal(await mojo2.locator('.cavil-list-notes').count(), 0, 'no icon without a relevant note');

      const label = issue.locator('.cavil-issue-label.is-packager');
      t.equal((await label.innerText()).trim(), 'packaging fix', 'an issue label takes the place of the robot');
      t.equal(await label.locator('.fa-cube').count(), 1, 'with the packager glyph');
      t.equal(await issue.locator('.cavil-list-notes').count(), 0, 'and no robot beside it');
      t.equal(await page.locator('#open-reviews .cavil-issue-label').count(), 1, 'only where the agent named one');

      const accept = row('test#3').locator('.cavil-list-notes.is-ai');
      t.equal((await accept.innerText()).trim(), 'no issues', 'an accept recommendation stands out as an easy review');
      t.equal(await accept.locator('.fa-circle-check').count(), 1, 'with a check mark instead of the robot');
      t.equal((await robot.locator('.cavil-list-notes.is-ai').innerText()).trim(), 'AI review', 'others stay generic');

      await Promise.all([
        page.waitForResponse(
          resp => /\/pagination\/reviews\/open/.test(resp.url()) && resp.url().includes('annotated=true')
        ),
        page.click('#cavil-pkg-annotated')
      ]);
      await page.waitForFunction(() => document.querySelectorAll('#open-reviews tbody > tr').length === 5);
      t.equal(
        await page.locator('#open-reviews tbody > tr').locator('.cavil-list-notes, .cavil-issue-label').count(),
        5,
        'only annotated reviews'
      );

      // The icon is a shortcut into the Notes tab of the report, scrolled to, not just switched to
      await page.locator('#open-reviews tbody > tr').first().locator('.cavil-list-notes').click();
      await page.waitForSelector('#report-notes-pane.is-active .report-note');
      t.equal(await page.innerText('title'), 'Report for perl-Mojolicious');
      await page.waitForFunction(() => document.getElementById('report-tabs').getBoundingClientRect().top < 80);
      t.pass('tab strip scrolled to the top of the viewport');
    });

    await t.test('Filter by issue', async t => {
      await page.goto(url);
      await page.waitForSelector('#open-reviews tbody > tr:nth-child(10)');
      await Promise.all([
        page.waitForResponse(resp => /\/pagination\/reviews\/open/.test(resp.url()) && /issue/.test(resp.url())),
        (async () => {
          await page.fill('#open-reviews-filter-input', 'issue=packager');
          await page.press('#open-reviews-filter-input', 'Enter');
        })()
      ]);
      await page.waitForFunction(() => {
        const rows = document.querySelectorAll('#open-reviews tbody > tr');
        return rows.length === 1 && rows[0].innerText.includes('perl-UI-Test1');
      });
      t.pass('only the packager issue is left');

      const href = await page.getAttribute('#open-reviews .cavil-issue-label', 'href');
      t.match(href, /^\/reviews\/details\/\d+#notes$/, 'the label leads to the notes of the report');

      // The ? inside the filter field explains the tokens
      await page.click('#cavil-pkg-filter [data-filter-help]');
      await page.waitForSelector('.help-modal.show');
      const help = await page.innerText('.help-modal.show');
      t.match(help, /verdict:reject/, 'help lists the verdict token');
      t.equal(await page.locator('.help-modal.show [data-issue-help]').count(), 5, 'and every issue');
      t.match(
        await page.innerText('.help-modal.show [data-issue-help="non-free"]'),
        /non-free[\s\S]*Proprietary, non-commercial or source-available terms/,
        'with what it means'
      );
      t.equal(
        await page.locator('.help-modal.show [data-issue-help="pkg-fix"] .cavil-issue-label.is-packager').count(),
        1,
        'and who resolves it'
      );
      t.notMatch(help, /state:accepted/, 'state is for product pages only');
      await page.locator('.help-modal.show .btn-close').click();
      await page.waitForSelector('.help-modal.show', {state: 'detached'});
      await page.locator('.modal-backdrop').waitFor({state: 'detached'});
      t.ok(
        await page.evaluate(() => document.activeElement.matches('[data-filter-help]')),
        'focus returns to the ? button'
      );
    });

    await t.test('Note icons and the Annotated filter on a product', async t => {
      // openSUSE:Factory ships the annotated perl-Mojolicious review
      await page.goto(`${url}/products/openSUSE:Factory`);
      await page.waitForSelector('#product-reviews tbody > tr');
      t.equal(await page.locator('.cavil-list-notes.is-review').count(), 1, 'review note icon on the product listing');
      await Promise.all([
        page.waitForResponse(
          resp => /\/pagination\/products\//.test(resp.url()) && resp.url().includes('annotated=true')
        ),
        page.click('#cavil-pkg-annotated')
      ]);
      await page.waitForSelector('#product-reviews tbody > tr .cavil-list-notes');
      t.equal(await page.locator('#product-reviews tbody > tr').count(), 1, 'annotated review survives the filter');

      // The other codestream ships the review nobody has annotated
      await page.goto(`${url}/products/${encodeURIComponent('SUSE:SLE-15-SP7:Update:Products:MLM51:Update')}`);
      await page.waitForSelector('#product-reviews tbody > tr');
      t.equal(await page.locator('.cavil-list-notes').count(), 0, 'no icon there');
      await Promise.all([
        page.waitForResponse(
          resp => /\/pagination\/products\//.test(resp.url()) && resp.url().includes('annotated=true')
        ),
        page.click('#cavil-pkg-annotated')
      ]);
      await page.waitForSelector('#all-done');
      t.equal(await page.locator('#product-reviews tbody > tr .cavil-list-notes').count(), 0, 'filtered away');
    });

    await t.test('AI review insights on a product', async t => {
      // openSUSE:Leap:16.0 ships the three agent reviews: one accept, two needing a human, one naming pkg-fix
      await page.goto(`${url}/products/openSUSE:Leap:16.0`);
      await page.waitForSelector('#product-reviews tbody > tr');
      t.equal(await page.locator('[data-reject-count]').count(), 0, 'no tab badge without rejects');
      await page.click('[data-tab="insights"]');
      await page.waitForSelector('#product-ai-verdicts');
      t.match(page.url(), /#insights$/, 'the tab is in the URL');
      t.equal(
        await page.isVisible('#product-reviews .cavil-list-panel'),
        false,
        'the list is hidden behind the other tab'
      );
      const tile = name => page.locator(`[data-ai-verdict="${name}"] .product-ai-tile-value`).innerText();
      t.equal(await tile('accept'), '1', 'one accept');
      t.equal(await tile('needs-human-review'), '2', 'two need a human');
      t.equal(await tile('reject'), '0', 'no reject');
      t.equal(await tile('none'), '0', 'every package has an AI review');
      t.equal(await page.locator('[data-ai-verdict="reject"] a').count(), 0, 'a zero is not a link');
      t.match(
        await page.innerText('[data-ai-takeaway="verdict:needs-human-review state:new"]'),
        /^2 packages are still open and need a closer look$/,
        'the state split reads as a sentence'
      );
      t.match(
        await page.innerText('[data-ai-takeaway="verdict:accept state:new"]'),
        /^1 package is still open, the AI found no issues$/,
        'singular too'
      );
      t.equal(await page.locator('[data-ai-takeaway^="verdict:reject"]').count(), 0, 'no sentence for an empty cell');
      const pkgFix = page.locator('[data-ai-issue="pkg-fix"]');
      t.equal((await pkgFix.locator('.product-ai-issue-count').innerText()).trim(), '1', 'packaging fix counted');
      t.match(await pkgFix.innerText(), /declared license is wrong or incomplete/, 'with what it means');
      t.equal(
        (await page.locator('[data-ai-issue="non-free"] .product-ai-issue-count').innerText()).trim(),
        'None',
        'absence in place'
      );

      await Promise.all([
        page.waitForResponse(
          resp => /\/pagination\/products\//.test(resp.url()) && /issue(%3A|:)pkg-fix/.test(resp.url())
        ),
        pkgFix.locator('a.product-ai-issue-count').click()
      ]);
      await page.waitForFunction(() => document.querySelectorAll('#product-reviews tbody > tr').length === 1);
      t.equal(
        await page.inputValue('#product-reviews-filter-input'),
        'issue:pkg-fix',
        'a count opens the list with its filter'
      );
      t.match(await page.innerText('#product-reviews tbody'), /perl-UI-Test1/, 'the package with that issue');

      // Number keys switch tabs; a product without AI reviews collapses to one line
      await page.keyboard.press('2');
      await page.waitForSelector('#product-ai-verdicts');
      await page.goto(`${url}/products/openSUSE:Factory#insights`);
      await page.waitForSelector('[data-ai-summary-empty]');
      t.match(await page.innerText('[data-ai-summary-empty]'), /No AI reviews for this package/);
      t.equal(await page.locator('#product-ai-verdicts').count(), 0, 'no empty tables');
    });

    await t.test('Reports', async t => {
      await page.goto(url);
      await page.click('text=Unknown');
      t.equal(await page.innerText('title'), 'Report for harbor-helm');
      await page.click('text=Open Reviews');
      t.equal(await page.innerText('title'), 'List open reviews');

      await page.click('text=Artistic');
      t.equal(await page.innerText('title'), 'Report for perl-Mojolicious');
      await page.waitForSelector('#license-chart');
    });

    await t.test('Licenses', async t => {
      await page.goto(url);
      await page.click('text=Licenses');
      t.equal(await page.innerText('title'), 'List licenses');

      await page.click('text=Artistic-2.0');
      t.equal(await page.innerText('title'), 'License details of Artistic-2.0');
      await page.waitForSelector('#license-details .license-pattern-card');
      t.match(await page.innerText('#license-details .license-details-header'), /Artistic-2.0/);
      t.match(await page.innerText('#license-details .license-details-header'), /patterns/);
      t.ok(
        (await page.locator('#license-details button[data-action="edit-pattern-inline"]').count()) > 0,
        'admin sees inline edit buttons'
      );

      const initialCards = await page.locator('#license-details .license-pattern-card').count();
      t.ok(initialCards > 0, 'license detail has pattern cards');
      await page.locator('#license-details input[placeholder="Filter patterns"]').fill('this-filter-matches-nothing');
      await page.waitForSelector('#license-details .license-empty-state');
      t.equal(await page.locator('#license-details .license-pattern-card').count(), 0, 'filter can hide all cards');
      await page.locator('#license-details input[placeholder="Filter patterns"]').fill('');
      await page.waitForFunction(
        count => document.querySelectorAll('#license-details .license-pattern-card').length === count,
        initialCards
      );

      const spdxInput = page.locator('#license-details #license-edit-spdx');
      await spdxInput.fill(await spdxInput.inputValue());
      page.once('dialog', dialog => dialog.accept());
      await page.locator('#license-details #license-edit-form button[type="submit"]').click();
      await page.waitForSelector('#license-details .toast-item.toast-success');
      t.match(await page.innerText('#license-details .toast-item'), /patterns updated/);
    });

    await t.test('Search (logged in)', async t => {
      await page.goto(url);
      await page.click('#cavil-package-search .cavil-package-search-trigger');
      await page.locator('#cavil-package-search-input').fill('perl-Mojolicious');
      await page.locator('#cavil-package-search-input').press('Enter');
      await page.waitForURL(`${url}/search?q=perl-Mojolicious`);
      t.equal(await page.innerText('title'), 'Search Results');
      await page.waitForFunction(() => {
        const row = document.querySelector('#review-search tbody > tr:nth-child(1)');
        return row && !/Loading reviews/.test(row.textContent);
      });
      t.match(await page.innerText('#review-search tbody > tr:nth-child(1) > td:nth-child(1)'), /ago/);
      t.equal(await page.innerText('#review-search tbody > tr:nth-child(1) > td:nth-child(2)'), 'new');
      t.match(await page.innerText('#review-search tbody > tr:nth-child(1) > td:nth-child(5)'), /perl-Mojolicious/);
      t.match(await page.innerText('#review-search tbody > tr:nth-child(1) > td:nth-child(7)'), /GPL/);
      t.match(await page.innerText('#review-search tbody > tr:nth-child(2) > td:nth-child(1)'), /ago/);
      t.equal(await page.innerText('#review-search tbody > tr:nth-child(2) > td:nth-child(2)'), 'new');
      t.match(await page.innerText('#review-search tbody > tr:nth-child(2) > td:nth-child(5)'), /perl-Mojolicious/);
      t.match(await page.innerText('#review-search tbody > tr:nth-child(2) > td:nth-child(7)'), /Artistic/);
    });

    await t.test('File list cap per license (min_files_short_report)', async t => {
      // The Apache-2.0 bucket has been inflated to 102 unique files by the test
      // fixture. The in-bucket file list must be capped to
      // min_files_short_report + 1 = 21 to keep huge reports navigable.
      await page.goto(url);
      await page.click('text=Artistic');
      t.equal(await page.innerText('title'), 'Report for perl-Mojolicious');
      await page.waitForSelector('#license-chart');

      const apache = page.locator('#risk-5 > li').filter({hasText: 'Apache-2.0'}).first();
      t.match(await apache.innerText(), /102 files/);
      t.equal(await apache.locator('a.file-link').count(), 3, 'every license shows its first 3 files');
      await apache.locator('button.risk-file-more').click();
      t.equal(await apache.locator('a.file-link').count(), 21);
      t.match(await apache.textContent(), /81 more/);
    });

    await t.test('Large unresolved report loads no sources until a file is opened', async t => {
      // synthetic-many-unresolved is a fixture package with 110 files, each
      // containing one unresolved keyword match (real index pipeline, real
      // sources). Navigate via the priority-1 open-reviews page -> row link
      // so we cover the actual user flow, not just the report URL. The
      // report has no license matches, so there's no #license-chart to wait
      // on - wait for the unmatched-files block to confirm the report loaded.
      await page.goto(url);
      await page.selectOption('select.cavil-pkg-priority', '1');
      await page.locator('#open-reviews-filter-input').fill('synth');
      await Promise.all([
        page.waitForResponse(
          resp => /\/pagination\/reviews\/open/.test(resp.url()) && resp.url().includes('filter=synth')
        ),
        page.locator('#open-reviews-filter-input').press('Enter')
      ]);
      const synthRow = page.locator('#open-reviews tbody > tr').filter({hasText: 'zzz_synth#1'}).first();
      await synthRow.waitFor();
      await synthRow.locator('a[href^="/reviews/details/"]').click();
      t.equal(await page.innerText('title'), 'Report for synthetic-many-unresolved');
      await page.waitForSelector('#unmatched-files');
      t.match(await page.innerText('#unmatched-files'), /110 files/);
      t.equal(await page.locator('.report-match-panel').count(), 0, 'no match panel is open');
      await page.locator('#filelist-snippets .file-link').first().click();
      await page.waitForSelector('.report-match-panel table.snippet');
      t.equal(await page.locator('.report-match-panel tr.match-start').count(), 1, 'the file opens inline');
    });

    await t.test('Missing Licenses', async t => {
      // ui_fixtures seeds one new-license proposal, so the landing page renders that card (the full
      // approve/dismiss/edit flow lives in ui_patterns). This is a read-only presence check.
      await page.goto(url);
      await openAccountMenu(page);
      await page.click('text=Missing Licenses');
      t.equal(await page.innerText('title'), 'Missing Licenses');
      await page.waitForSelector('#missing-licenses .change-container');
      t.match(
        await page.innerText('#missing-licenses .change-header'),
        /Proposed license by/,
        'renders the seeded proposal card'
      );
    });

    await t.test('Change Proposals', async t => {
      await page.goto(url);
      await openAccountMenu(page);
      await page.click('text=Change Proposals');
      t.equal(await page.innerText('title'), 'Change Proposals');
      await page.waitForFunction(() =>
        /All caught up!\s+No proposed changes are waiting for review/.test(document.body.innerText)
      );
      t.match(
        await page.innerText('#proposed-patterns > div > div:nth-child(3)'),
        /All caught up!\s+No proposed changes are waiting for review/
      );
    });

    await t.test('Statistics', async t => {
      await page.goto(url);
      await openAccountMenu(page);
      await page.click('text=Statistics');
      t.equal(await page.innerText('title'), 'Statistics');
      await page.waitForSelector('#statistics .stats-dashboard');
      t.equal(await page.locator('#statistics .stats-donut-tile').count(), 4, 'renders the donut tiles');
      t.equal(await page.locator('#statistics .stats-activity-tile').count(), 2, 'renders the activity tiles');
      t.equal(await page.locator('#statistics .stats-number-tile').count(), 6, 'renders the number tiles');
      t.match(await page.innerText('#statistics'), /Review activity/i);
      t.match(await page.innerText('#statistics'), /Review automation/i);
      t.match(await page.innerText('#statistics'), /Imported Reviews/i);
      t.match(await page.innerText('#statistics'), /AI review notes/i);
      t.match(await page.innerText('#statistics'), /AI recommendations/i);
      t.match(await page.innerText('#statistics'), /Reviews in Products/i);
      t.match(await page.innerText('#statistics'), /Subcomponents/i);
      t.match(await page.innerText('#statistics'), /Embargoed Reviews/i);
      t.match(await page.innerText('#statistics'), /Snippets/i);
      t.match(await page.innerText('#statistics'), /License Patterns/i);
      t.match(await page.innerText('#statistics'), /Unresolved Matches/i);

      await page.locator('#statistics .stats-scope-toggle button', {hasText: 'Month'}).click();
      t.match(
        await page.locator('#statistics .stats-donut-tile').filter({hasText: 'Review automation'}).innerText(),
        /performed reviews/
      );
      t.ok(
        await page.locator('#statistics .stats-scope-toggle button.active', {hasText: 'Month'}).isVisible(),
        'can switch review automation to monthly stats'
      );
    });

    await t.test('API Keys', async t => {
      await page.goto(url);
      await openAccountMenu(page);
      await page.click('.dropdown-item >> text=Settings');
      t.equal(await page.innerText('title'), 'Settings');
      await page.waitForSelector('.cavil-settings-nav-item.active');
      t.equal(await page.innerText('.cavil-settings-nav-item.active'), 'API keys', 'settings open on the API keys');
      await page.waitForSelector('#api-keys .empty-state');
      t.match(await page.innerText('#api-keys .empty-state'), /No API keys found\./, 'empty state');
      t.match(await page.innerText('#api-keys .cavil-list-title'), /0\s+API keys/, 'count in the list header');
    });

    t.test('Console errors', t => {
      assertNoUnexpectedConsoleErrors(t, errorLogs);
      t.end();
    });
  } finally {
    await ui.teardown();
  }
});
