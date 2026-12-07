#!/usr/bin/env node
import {
  assertNoUnexpectedConsoleErrors,
  expandFileDetails,
  launchUi,
  openCreatePatternEditor,
  skipUnlessOnline,
  waitForInlineSnippetEditor,
  waitForInlineSnippetEditorClosed
} from './lib/ui_helpers.js';
import t from 'tap';

// Report view interactions: everything that a logged-in admin does on a
// single report page without committing pattern/note changes. Browsing into
// the checkout file viewer, expanding file previews, keyboard navigation
// between unresolved matches, deep-linking via URL hash, hovering pattern
// tooltips.
t.test('Cavil UI - report view', skipUnlessOnline, async t => {
  const ui = await launchUi('js_ui_report');
  const {page, context, url, performJobs, errorLogs} = ui;

  try {
    // Make sure we're logged in (the wrapper's dummy auth creates the admin
    // "tester" on first login). Subsequent goto()s in the file then keep
    // the admin session cookie.
    await page.goto(url);
    await page.click('text=Login');

    await t.test('Checkout file browser renders directories, full files, and match tooltips', async t => {
      await page.goto(url);
      await page.click('text=Artistic');
      t.equal(await page.innerText('title'), 'Report for perl-Mojolicious');
      await page.waitForSelector('#license-chart');
      await page.waitForSelector('#checkout-url a');

      // The size is a quiet aside next to the count, not a parenthesis after it
      t.match(await page.innerText('#unpacked-files'), /^[\d.]+ files \d[\d.]*\s?\w+$/, 'unpacked count and size');

      // The life cycle reads in a fixed order, the index time is only the last reindex so it stays in the tooltip
      const timeline = page.locator('#review-timeline');
      t.same(
        await timeline.locator('.review-timeline-label').allInnerTexts(),
        ['Requested', 'Imported', 'Unpacked', 'Indexed', 'Awaiting review'],
        'progress steps in life cycle order'
      );
      const indexed = timeline.locator('.review-timeline-point', {hasText: 'Indexed'});
      t.equal(await indexed.locator('.review-timeline-when').count(), 0, 'no index time on the track');
      t.match(await indexed.getAttribute('title'), /^Last indexed \d{4}-\d\d-\d\d \d\d:\d\d$/, 'index time in tooltip');
      t.match(
        await timeline.locator('.review-timeline-point.is-pending').innerText(),
        /waiting/,
        'pending review counts the wait'
      );

      const [browserPage] = await Promise.all([context.waitForEvent('page'), page.locator('#checkout-url a').click()]);
      await browserPage.waitForLoadState('load');
      await browserPage.waitForSelector('.file-browser-table');
      t.equal(await browserPage.innerText('title'), 'Directory listing of /');
      t.match(await browserPage.innerText('.file-browser-breadcrumb'), /perl-Mojolicious/);
      t.match(
        await browserPage.innerText('.file-browser-count'),
        /\d+ items?/,
        'directory count is shown in breadcrumb row'
      );
      t.equal(await browserPage.locator('.file-browser-panel-header').count(), 0, 'directory summary header is hidden');

      const rootRows = await browserPage.innerText('.file-browser-table');
      t.match(rootRows, /Mojolicious-7\.25/, 'root directory lists unpacked source directory');
      t.ok(
        (await browserPage.locator('.file-browser-table tr.has-match').count()) > 0,
        'directory tree marks entries containing matched files'
      );

      await browserPage
        .locator('.file-browser-table tr')
        .filter({has: browserPage.locator('.file-browser-name a', {hasText: 'Mojolicious-7.25'})})
        .locator('.file-browser-name a')
        .click();
      await browserPage.waitForURL(/\/reviews\/file_view\/1\/Mojolicious-7\.25$/);
      await browserPage.waitForSelector('.file-browser-table');
      t.match(browserPage.url(), /\/reviews\/file_view\/1\/Mojolicious-7\.25$/);
      await browserPage
        .locator('.file-browser-table tr')
        .filter({has: browserPage.locator('.file-browser-name a', {hasText: 'lib'})})
        .locator('.file-browser-name a')
        .click();
      await browserPage.waitForURL(/\/reviews\/file_view\/1\/Mojolicious-7\.25\/lib$/);
      await browserPage.waitForSelector('.file-browser-table');
      await browserPage
        .locator('.file-browser-table tr')
        .filter({has: browserPage.locator('.file-browser-name a', {hasText: 'Mojolicious.pm'})})
        .locator('.file-browser-name a')
        .click();
      await browserPage.waitForURL(/\/reviews\/file_view\/1\/Mojolicious-7\.25\/lib\/Mojolicious\.pm$/);
      await browserPage.waitForSelector('.file-browser-source table.snippet');
      t.match(browserPage.url(), /\/reviews\/file_view\/1\/Mojolicious-7\.25\/lib\/Mojolicious\.pm$/);
      t.equal(await browserPage.innerText('title'), 'Content of Mojolicious-7.25/lib/Mojolicious.pm');
      t.match(
        await browserPage.innerText('.file-browser-count'),
        /\d+ lines?/,
        'file line count is shown in breadcrumb row'
      );
      t.equal(await browserPage.locator('.file-browser-panel-header').count(), 0, 'file source header is hidden');

      const sourceText = await browserPage.innerText('.file-browser-source');
      t.match(sourceText, /package Mojolicious;/, 'full source includes file beginning');
      t.match(sourceText, /sub new \{/, 'full source includes later file content');
      t.ok(
        (await browserPage.locator('.file-browser-source tr.has-pattern-tooltip').count()) > 0,
        'source rows expose pattern tooltip markers'
      );

      const highlighted = browserPage.locator('.file-browser-source tr.has-pattern-tooltip').first();
      await highlighted.scrollIntoViewIfNeeded();
      t.equal(await highlighted.getAttribute('title'), null, 'matched source row has no native title tooltip');
      await highlighted.hover();
      const card = browserPage.locator('.cavil-pattern-tip-floating .cavil-pattern-tip-card').first();
      await card.waitFor({timeout: 5000});
      const fileTooltipClear = await browserPage.evaluate(() => {
        const row = document.querySelector('.file-browser-source tr.has-pattern-tooltip');
        const tip = document.querySelector('.cavil-pattern-tip-floating');
        const rowRect = row.getBoundingClientRect();
        const tipRect = tip.getBoundingClientRect();
        return tipRect.bottom <= rowRect.top || tipRect.top >= rowRect.bottom;
      });
      t.ok(fileTooltipClear, 'file browser tooltip does not cover the active source row');
      t.match(await card.innerText(), /risk \d/i, 'file browser tooltip shows pattern risk');
      t.equal(await card.locator('a').count(), 0, 'file browser tooltip is informational only');

      await browserPage.mouse.wheel(0, 200);
      await browserPage.waitForSelector('.cavil-pattern-tip-floating', {state: 'detached'});
      await highlighted.scrollIntoViewIfNeeded();
      await highlighted.hover();
      await card.waitFor({timeout: 5000});

      await browserPage.mouse.move(0, 0);
      await browserPage.goBack();
      await browserPage.waitForSelector('.file-browser-table');
      t.match(browserPage.url(), /\/reviews\/file_view\/1\/Mojolicious-7\.25\/lib$/);
      await browserPage.close();
    });

    await t.test('A license row opens only its matches inline', async t => {
      await page.goto(url);
      await page.click('text=Artistic');
      t.equal(await page.innerText('title'), 'Report for perl-Mojolicious');
      await page.waitForSelector('#license-chart');

      // File 6 lives in the Apache-2.0 risk-5 bucket
      const apache = page.locator('#risk-5 > li').filter({hasText: 'Apache-2.0'}).first();
      const row = apache.locator('a[href="#file-6"]');
      await row.click();
      await page.waitForSelector('#file-details-6 table.snippet');
      t.equal(await row.getAttribute('aria-expanded'), 'true', 'the row is the panel header');
      t.equal(await page.locator('#file-details-6 tr.match-start:not(.risk-5)').count(), 0, 'only risk-5 matches');

      // "View file" in the row's menu opens the whole file in a new tab, at the first match
      await page.locator('#file-menu-6').click();
      const [page2] = await Promise.all([
        context.waitForEvent('page'),
        page.locator('[aria-labelledby="file-menu-6"] .dropdown-item', {hasText: 'View file'}).click()
      ]);
      await page2.waitForLoadState();
      t.match(await page2.innerText('title'), /Content of Mojolicious.+js/);
      await page2.waitForSelector('.file-browser-source tr.line-target');
      t.match(await page2.innerText('.file-browser-source'), /Apache.+indexOf/s);
      await page2.close();

      await page.locator('.report-file-close').click();
      await page.waitForSelector('#file-details-6', {state: 'detached'});
      t.pass('the close button closes the panel');
      await row.click();
      await page.waitForSelector('#file-details-6 table.snippet');
      await row.click();
      await page.waitForSelector('#file-details-6', {state: 'detached'});
      t.pass('so does clicking the row again');
    });

    await t.test('Report sections (chart, risks, missed files, emails, urls)', async t => {
      await page.goto(url);
      await page.click('text=Artistic');
      t.equal(await page.innerText('title'), 'Report for perl-Mojolicious');
      await page.waitForSelector('#license-chart');
      t.equal(await page.locator('[data-tab="components"]').count(), 0, 'components tab is hidden without components');

      // Chart canvas is rendered
      t.same(await page.isVisible('#license-chart'), true);

      // Risk 5 bucket lists Apache-2.0 and SUSE-NotALicense
      await page.waitForSelector('#risk-5');
      const risk5 = await page.innerText('#risk-5');
      t.match(risk5, /Apache-2\.0/);
      t.match(risk5, /SUSE-NotALicense/);

      // Unresolved matches block shows file count and license/match info
      const unmatched = await page.innerText('#unmatched-files');
      t.match(unmatched, /unresolved match/);
      t.match(unmatched, /4 files/);

      // Click a missed-file link (file 7 is auto-expanded as a risk-9 file) -
      // verifies the click handler runs and the preview stays visible.
      await page.locator('#filelist-snippets a[href="#file-7"]').click();
      await page.waitForSelector('#file-details-7');
      t.same(await page.isVisible('#file-details-7'), true);

      // Harvested artifacts are fetched only when their tab is opened, so none of them are on the page
      // until it is clicked - that is the whole point of the tab, so assert it before opening
      t.equal(await page.locator('[data-artifact-section]').count(), 0, 'artifacts are not on the report payload');
      await page.click('[data-tab="artifacts"]');
      await page.waitForSelector('[data-artifact-section="emails"]');

      // Every list is open on the frequency-ordered head: the tab click is the disclosure
      const emails = page.locator('[data-artifact-section="emails"]');
      const urls = page.locator('[data-artifact-section="urls"]');
      const copyrights = page.locator('[data-artifact-section="copyrights"]');
      t.match(await emails.innerText(), /14 Emails/);
      t.match(await emails.innerText(), /coolo@suse\.com/);
      t.match(await urls.innerText(), /54 URLs/);
      t.match(await copyrights.innerText(), /7 Copyright notices/);
      t.match(await copyrights.innerText(), /Copyright \(C\) 2008-2017, Sebastian Riedel/);
      t.match(await copyrights.innerText(), /1 file\b/, 'a notice is counted in the files it covers');
      t.match(await emails.innerText(), /\d+ occurrences/, 'the other two spell out their unit too');

      // Lists are ordered by how often each occurs, most frequent first
      const urlCounts = await urls
        .locator('.report-artifact-source')
        .evaluateAll(cells => cells.map(cell => parseInt(cell.innerText, 10)));
      t.same(
        urlCounts,
        [...urlCounts].sort((a, b) => b - a),
        'URLs are ordered by occurrences'
      );

      // Only the head is shown; the tail is a click away rather than several hundred rows of scroll
      t.equal(urlCounts.length, 10, 'the 54 URLs open on their top 10');
      t.equal(await copyrights.locator('.report-artifact-item').count(), 7, 'a short list shows in full');
      t.equal(await copyrights.locator('[data-artifact-more]').count(), 0, 'and offers nothing to expand');

      // Never a total the click cannot deliver: the endpoint caps each list, so a package with 996 emails
      // loads 500 of them and "Show all 996" would be a lie
      t.equal(
        (await page.locator('[data-artifact-more="urls"]').innerText()).trim(),
        'Show 44 more',
        'the button offers what it can actually reveal'
      );
      await page.click('[data-artifact-more="urls"]');
      await page.waitForFunction(() => {
        const list = document.querySelector('[data-artifact-section="urls"]');
        return list && list.querySelectorAll('.report-artifact-item').length === 54;
      });
      t.pass('and reveals the rest');
      await page.click('[data-artifact-more="urls"]');
      await page.waitForFunction(() => {
        const list = document.querySelector('[data-artifact-section="urls"]');
        return list && list.querySelectorAll('.report-artifact-item').length === 10;
      });
      t.pass('and collapses back to the top 10');

      await page.click('[data-tab="review"]');

      // Each declaration names the file it comes from, one click from the file browser
      const declaration = page.locator('#pkg-declarations .metadata-declaration').first();
      t.match(
        await declaration.innerText(),
        /^Artistic-2\.0\s+perl-Mojolicious\.spec$/,
        'license and the file it comes from'
      );
      t.equal(await page.locator('.cavil-package-format-icon .fa-cube').count(), 1, 'icon of the primary declaration');
      t.equal(await page.locator('#incomplete-checkout').count(), 0, 'no warning for a complete checkout');

      const declarationFile = declaration.locator('.metadata-declaration-file');
      const declarationHref = await declarationFile.getAttribute('href');
      const [filePage] = await Promise.all([context.waitForEvent('page'), declarationFile.click()]);
      await filePage.waitForLoadState('load');
      await filePage.waitForSelector('.file-browser');
      t.match(filePage.url(), new RegExp(`${declarationHref}$`), 'declaration file opens file browser tab');
      await filePage.close();
    });

    await t.test('Packages without declarations', async t => {
      await page.route('**/reviews/meta/1', async route => {
        const response = await route.fetch();
        const data = await response.json();
        data.declarations = [];
        data.incomplete_checkout = [{name: 'download_files', mode: 'trylocal'}];
        await route.fulfill({response, json: data});
      });

      await page.goto(url);
      await page.click('text=Artistic');
      const panel = page.locator('#incomplete-checkout');
      await panel.waitFor();
      t.match(await panel.innerText(), /Remote service in _service file: download_files \(mode: trylocal\)/);
      t.equal(await page.locator('.cavil-package-format-icon').count(), 0, 'no format icon');
      t.equal((await page.locator('#pkg-declarations').innerText()).trim(), 'No license declared', 'license row');

      await page.unroute('**/reviews/meta/1');
    });

    await t.test('Subpackage names and declarations without a license', async t => {
      const spec = {format: 'spec', file: 'perl-Mojolicious.spec', license: 'MIT', license_html: 'MIT'};
      await page.route('**/reviews/meta/1', async route => {
        const response = await route.fetch();
        const data = await response.json();
        data.declarations = [
          {...spec, name: 'perl-Mojolicious'},
          {...spec, name: 'perl-Mojolicious-doc'},
          {format: 'dockerfile', file: 'Dockerfile', name: 'mojo-image', license: null, license_html: null}
        ];
        await route.fulfill({response, json: data});
      });

      await page.goto(url);
      await page.click('text=Artistic');
      const names = page.locator('#pkg-declarations .metadata-declaration-name');
      await names.first().waitFor();
      t.same(
        await names.allInnerTexts(),
        ['perl-Mojolicious', 'perl-Mojolicious-doc', ''],
        'only subpackages are named'
      );
      t.match(await page.locator('#pkg-declarations').innerText(), /No license declared\s+Dockerfile\s+this file only/);
      t.equal(
        await page.locator('#pkg-declarations .metadata-declaration-scope').count(),
        1,
        'only the Dockerfile is marked as covering just itself'
      );
      t.equal(await page.locator('.cavil-package-format-icon .fa-cube').count(), 1, 'format icon');

      await page.unroute('**/reviews/meta/1');
    });

    await t.test('Long declaration lists are collapsed', async t => {
      await page.route('**/reviews/meta/1', async route => {
        const response = await route.fetch();
        const data = await response.json();
        data.declarations = Array.from({length: 12}, (_, i) => ({
          format: 'spec',
          file: `cross-${i}.spec`,
          name: `cross-${i}`,
          license: 'MIT',
          license_html: 'MIT'
        }));
        await route.fulfill({response, json: data});
      });

      await page.goto(url);
      await page.click('text=Artistic');
      const rows = page.locator('#pkg-declarations .metadata-declaration');
      const toggle = page.locator('#pkg-declarations .list-more-toggle button');
      await rows.first().waitFor();
      t.equal(await rows.count(), 10, 'first 10 declarations');
      t.match(await toggle.innerText(), /Show 2 more/);

      await toggle.click();
      t.equal(await rows.count(), 12, 'all declarations');
      t.match(await toggle.innerText(), /Show top 10/);

      await toggle.click();
      t.equal(await rows.count(), 10, 'collapsed again');

      await page.unroute('**/reviews/meta/1');
    });

    await t.test('Embargoed metadata is visually distinct', async t => {
      await page.route('**/reviews/meta/1', async route => {
        const response = await route.fetch();
        const data = await response.json();
        data.embargoed = true;
        await route.fulfill({response, json: data});
      });

      await page.goto(url);
      await page.click('text=Artistic');
      const embargoed = page.locator('#pkg-embargoed');
      await embargoed.locator('.fa-lock').waitFor();
      t.equal(await embargoed.innerText(), 'Yes');
      t.equal(await embargoed.getAttribute('title'), 'Package is embargoed');
      t.equal(await embargoed.locator('.fa-lock').count(), 1, 'embargoed yes includes a lock icon');
      t.equal(
        await page.locator('.report-form-field.is-flagged #pkg-embargoed').count(),
        1,
        'the whole field is highlighted'
      );

      await page.unroute('**/reviews/meta/1');
    });

    // Fields reviewers check on every report keep their place and say so when they are empty
    await t.test('Empty metadata fields say None in place', async t => {
      await page.route('**/reviews/meta/1', async route => {
        const response = await route.fetch();
        const data = await response.json();
        Object.assign(data, {products: [], links: [], package_url: null, package_version: null, ephemeral: false});
        await route.fulfill({response, json: data});
      });

      await page.goto(url);
      await page.click('text=Artistic');
      const field = label => page.locator('.report-form-field', {has: page.locator('dt', {hasText: label})});
      await field('Products').waitFor();
      for (const label of ['Products', 'URL', 'Version', 'Links']) {
        t.equal(await field(label).locator('dd').innerText(), 'None', `${label} says None`);
      }
      t.equal(await field('Ephemeral').locator('dd').innerText(), 'No', 'Ephemeral says No');
      t.equal(await page.locator('#pkg-ephemeral').count(), 0, 'without the one-off marker');

      await page.unroute('**/reviews/meta/1');
    });

    await t.test('Related reviews link to the request lookup', async t => {
      const rows = '#review-search tbody > tr';
      await page.goto(`${url}/search?q=harbor-helm`);
      await page.locator(`${rows}:nth-child(1) .cavil-list-report a[class^="report-"]`).click();
      const related = page.locator('#related-reviews');
      t.match(await related.innerText(), /^Related reviews\s*1$/, 'related reviews with their count');
      const href = await related.getAttribute('href');
      t.equal(href, `/search?q=${encodeURIComponent('obs#123456')}`);

      await page.goto(`${url}${href}`);
      await page.waitForSelector(`${rows}:nth-child(2) > td:nth-child(5)`);
      t.equal(await page.locator(rows).count(), 2, 'the package and its related review');
      t.match(await page.innerText(`${rows}:nth-child(2) > td:nth-child(5)`), /perl-UI-Test21/);
    });

    await t.test('Targets and read-only tags are shown', async t => {
      await page.route('**/reviews/meta/1', async route => {
        const response = await route.fetch();
        const data = await response.json();
        data.tags = ['CVE', 'needs-second-opinion'];
        data.can_edit_tags = false;
        data.links = [
          {text: 'obs#123', label: 'SUSE', target: 'openSUSE:Factory/perl-Mojolicious', active: true},
          {text: 'soo#products/PackageHub!7', target: 'products/PackageHub', active: true},
          {text: 'obs#456', target: 'openSUSE:Backports:SLE-15-SP7/perl-Mojolicious', active: true},
          {text: 'obs#99', url: 'https://build.opensuse.org/request/show/99', active: false},
          {text: 'Multi-Linux Manager', title: 'SUSE:SLE-15-SP7:Update:Products:MLM51', active: true}
        ];
        data.products = ['Multi-Linux Manager'];
        await route.fulfill({response, json: data});
      });

      await page.goto(url);
      await page.click('text=Artistic');

      const pills = page.locator('#pkg-tags .report-note-tag');
      await pills.first().waitFor();
      t.equal(await pills.count(), 2, 'both tags shown as read-only pills');
      t.equal(await page.locator('#pkg-tags .report-cve-tag').count(), 1, 'CVE tag styled distinctly');

      await page.waitForSelector('#pkg-link .report-metadata-link:first-child .cavil-external-link-submission');
      t.same(
        await page.locator('#pkg-link .cavil-external-link-text').allTextContents(),
        ['obs#123', 'soo#products/PackageHub!7', 'obs#456', 'obs#99'],
        'every link in one row, in server order, a product link only in the Products row'
      );
      t.equal(
        await page.locator('#pkg-link .report-metadata-link.is-closed').innerText(),
        'obs#99',
        'closed link muted'
      );
      t.equal((await page.locator('dt:has(+ #pkg-link)').textContent()).trim(), 'Links', 'one row for all links');
      t.same(
        await page
          .locator('#pkg-link .report-metadata-link:first-child .cavil-external-link')
          .evaluate(element => [...element.children].map(child => child.className)),
        ['cavil-external-link-source', 'cavil-external-link-target', 'cavil-external-link-submission'],
        'source label prefixes the external reference and submission target'
      );
      t.equal(
        await page
          .locator('#pkg-link .report-metadata-link:first-child .cavil-external-link-submission-text')
          .textContent(),
        'openSUSE:Factory/perl-Mojolicious',
        'primary submission target is visible beside the link'
      );
      t.equal(
        await page
          .locator('#pkg-link .report-metadata-link:first-child .cavil-external-link-target-project')
          .innerText(),
        'openSUSE:Factory',
        'submission project is separated for emphasis'
      );
      t.equal(
        await page
          .locator('#pkg-link .report-metadata-link:first-child .cavil-external-link-target-package')
          .innerText(),
        '/perl-Mojolicious',
        'less important package suffix remains visible'
      );
      const primaryTarget = page.locator('#pkg-link .report-metadata-link:first-child .cavil-external-link-submission');
      const primaryTargetPackage = page.locator(
        '#pkg-link .report-metadata-link:first-child .cavil-external-link-target-package'
      );
      t.equal((await primaryTargetPackage.boundingBox()).width, 0, 'package suffix is collapsed by default');
      await primaryTarget.hover();
      await page.waitForFunction(
        selector => document.querySelector(selector).getBoundingClientRect().width > 0,
        '#pkg-link .report-metadata-link:first-child .cavil-external-link-target-package'
      );
      t.ok((await primaryTargetPackage.boundingBox()).width > 0, 'hover reveals the package suffix');
      await primaryTarget.locator('summary').click();
      await page.mouse.move(0, 0);
      t.ok(await primaryTarget.evaluate(element => element.open), 'click keeps the full target expanded');
      t.same(
        await page
          .locator('.report-metadata-link:not(:first-child) .cavil-external-link-submission-text')
          .allTextContents(),
        ['products/PackageHub', 'openSUSE:Backports:SLE-15-SP7/perl-Mojolicious'],
        'multiple request submission targets are individually visible'
      );

      await page.setViewportSize({width: 480, height: 720});
      const requestLayout = await page.locator('.report-metadata-links').evaluate(element => ({
        clientWidth: element.clientWidth,
        scrollWidth: element.scrollWidth,
        tops: [...element.children].map(child => child.getBoundingClientRect().top)
      }));
      t.equal(requestLayout.scrollWidth, requestLayout.clientWidth, 'request targets do not overflow at mobile width');
      t.ok(requestLayout.tops[1] > requestLayout.tops[0], 'multiple request targets wrap onto separate lines');
      await page.setViewportSize({width: 1280, height: 720});

      await page.unroute('**/reviews/meta/1');
    });

    await t.test('Curators get a tag editor', async t => {
      await page.route('**/reviews/meta/1', async route => {
        const response = await route.fetch();
        const data = await response.json();
        data.tags = ['CVE'];
        data.can_edit_tags = true;
        await route.fulfill({response, json: data});
      });

      await page.goto(url);
      await page.click('text=Artistic');

      const editor = page.locator('#pkg-tags .report-note-tag-editor');
      await editor.waitFor();
      t.ok(await editor.count(), 'tag editor rendered for curator');
      t.equal(
        await page.locator('#pkg-tags .report-note-tag-removable').count(),
        1,
        'existing tag shown as removable chip'
      );

      await page.unroute('**/reviews/meta/1');
    });

    await t.test('Components render in their own tab with capped license chart', async t => {
      await page.route('**/reviews/report_details/1', async route => {
        const response = await route.fetch();
        const data = await response.json();
        const licenses = [
          'Apache-2.0',
          'MIT',
          'BSD-3-Clause',
          'ISC',
          'MPL-2.0',
          'Zlib',
          '0BSD',
          'CC0-1.0',
          'EPL-2.0',
          'LGPL-2.1-only',
          'Unlicense',
          'WTFPL'
        ];
        data.components = licenses.map((license, index) => ({
          type: 'npm',
          name: `component-${index + 1}`,
          version: '1.0.0',
          purl: `pkg:npm/component-${index + 1}@1.0.0`,
          license,
          license_html: `<a href="/licenses/${license}">${license}</a>`,
          file_url: `/reviews/file_view/1/component-${index + 1}/package.json`,
          search_url: `/search?component=pkg:npm/component-${index + 1}%401.0.0`
        }));
        data.components.push({
          type: 'cargo',
          name: 'unlicensed-component',
          version: '0.1.0',
          purl: 'pkg:cargo/unlicensed-component@0.1.0',
          license: null,
          license_html: null,
          file_url: null,
          search_url: '/search?component=pkg:cargo/unlicensed-component%400.1.0'
        });
        data.components.push({
          type: 'cargo',
          name: 'missing-license-component',
          version: '0.2.0',
          purl: 'pkg:cargo/missing-license-component@0.2.0',
          license: null,
          license_html: null,
          file_url: null,
          search_url: '/search?component=pkg:cargo/missing-license-component%400.2.0'
        });
        await route.fulfill({response, json: data});
      });

      await page.goto(url);
      await page.click('text=Artistic');
      await page.waitForSelector('[data-tab="components"]');
      t.match(await page.innerText('[data-tab="components"]'), /Components\s+14/);

      await page.click('[data-tab="components"]');
      await page.waitForSelector('#component-license-chart');
      t.same(await page.isVisible('#license-chart'), false, 'report chart is hidden while components tab is active');
      t.match(await page.innerText('#report-components-pane'), /Component license composition/);
      t.match(await page.innerText('#report-components-pane'), /14\s+components/);
      t.match(await page.innerText('#report-components-pane'), /Apache-2\.0/);
      t.match(await page.innerText('#report-components-pane'), /Misc/);
      t.match(await page.innerText('#component-license-chart'), /No license detected/);
      t.equal(await page.locator('#component-license-chart .license-composition-slice').count(), 8);
      t.equal(
        await page.locator('#component-license-chart .license-composition-item').first().innerText(),
        'Misc\n43%',
        'misc bucket is sorted by combined percentage'
      );
      t.equal(await page.locator('.report-component-item').count(), 14);
      t.equal(
        await page
          .locator('.report-component-item', {hasText: 'unlicensed-component'})
          .locator('.report-component-license')
          .innerText(),
        '',
        'component listing leaves missing license blank'
      );

      await page.locator('#report-component-filter-input').fill('Apache');
      t.equal(await page.locator('.report-component-item').count(), 1, 'component list filters by license');
      t.match(await page.innerText('.report-component-item'), /component-1/);

      await page.locator('#report-component-filter-input').fill('cargo');
      t.equal(await page.locator('.report-component-item').count(), 2, 'component list filters by component type');
      t.match(await page.innerText('.report-component-item'), /unlicensed-component/);

      await page.locator('#report-component-filter-input').fill('missing 0.2');
      t.equal(await page.locator('.report-component-item').count(), 1, 'component list filters by name and version');
      t.match(await page.innerText('.report-component-item'), /missing-license-component@0\.2\.0/);

      await page.locator('#report-component-filter-input').fill('does-not-exist');
      t.equal(await page.locator('.report-component-item').count(), 0, 'component list can filter to empty');
      t.match(await page.innerText('.report-component-empty'), /No components match this filter/);
      t.equal(await page.locator('.report-component-list').count(), 0, 'empty filter hides component list shell');

      await page.unroute('**/reviews/report_details/1');
    });

    await t.test('Keyboard shortcuts for unresolved match navigation', async t => {
      await page.route('**/reviews/report_details/1', async route => {
        const response = await route.fetch();
        const data = await response.json();
        data.components = [
          {
            type: 'npm',
            name: 'shortcut-component',
            version: '1.0.0',
            purl: 'pkg:npm/shortcut-component@1.0.0',
            license: 'MIT',
            license_html: '<a href="/licenses/MIT">MIT</a>',
            file_url: '/reviews/file_view/1/shortcut-component/package.json',
            search_url: '/search?component=pkg:npm/shortcut-component%401.0.0'
          }
        ];
        await route.fulfill({response, json: data});
      });

      await page.goto(url);
      await page.click('text=Artistic');
      t.equal(await page.innerText('title'), 'Report for perl-Mojolicious');
      await page.waitForSelector('#license-chart');
      await page.waitForSelector('#filelist-snippets a.file-link');
      await page.waitForSelector('[data-tab="components"]');
      t.same(
        await page.locator('#report-tabs [data-tab]').evaluateAll(tabs => tabs.map(tab => tab.dataset.tab)),
        ['review', 'notes', 'artifacts', 'components'],
        'the optional components tab sorts last, so the always-present tabs never move'
      );

      const inViewport = id => async () => {
        return await page.evaluate(elId => {
          const el = document.getElementById(elId);
          if (!el) return false;
          const r = el.getBoundingClientRect();
          return r.top >= -50 && r.top <= window.innerHeight;
        }, id);
      };
      const waitForMatchInView = async id => {
        const check = inViewport(id);
        const start = Date.now();
        while (Date.now() - start < 5000) {
          if (await check()) return;
          await new Promise(r => setTimeout(r, 50));
        }
        throw new Error(`Timed out waiting for ${id} to enter viewport`);
      };

      // 'n' opens the first unresolved file and walks its snippets, then moves on to the next file, one
      // panel at a time
      const missed = await page
        .locator('#filelist-snippets a.file-link')
        .evaluateAll(links => links.map(a => a.getAttribute('href').replace('#file-', '')));
      t.ok(missed.length >= 2, 'have at least two unresolved files');
      const panelMatches = async fileId => {
        await page.waitForSelector(`#file-details-${fileId} tr.match-start`);
        return page.locator(`#file-details-${fileId} tr.match-start`).evaluateAll(rows => rows.map(r => r.id));
      };
      await page.keyboard.press('n');
      const first = await panelMatches(missed[0]);
      for (const [i, id] of first.entries()) {
        if (i > 0) await page.keyboard.press('n');
        await waitForMatchInView(id);
        t.pass(`'n' #${i + 1} landed on ${id}`);
      }
      await page.keyboard.press('n');
      const second = await panelMatches(missed[1]);
      await waitForMatchInView(second[0]);
      await page.waitForSelector('.cavil-reveal-leave-active', {state: 'detached'});
      t.equal(await page.locator('.report-match-panel').count(), 1, "'n' moved on to the next file's panel");

      await page.keyboard.press('p');
      await panelMatches(missed[0]);
      await waitForMatchInView(first[first.length - 1]);
      t.pass(`'p' walked back to ${first[first.length - 1]}`);

      await page.evaluate(() => window.scrollTo(0, document.body.scrollHeight));
      await page.keyboard.press('u');
      await waitForMatchInView('unmatched-files');
      t.pass("'u' jumped to the Risk 9 unresolved matches list");

      await page.keyboard.press('3');
      await page.waitForSelector('#report-artifacts-pane.is-active');
      await page.waitForSelector('[data-artifact-section="copyrights"]');
      t.pass("'3' opened and loaded the Artifacts tab");

      await page.keyboard.press('4');
      await page.waitForSelector('#report-components-pane.is-active');
      t.match(await page.innerText('#report-components-pane'), /shortcut-component/, "'4' opened the Components tab");

      await page.locator('#report-component-filter-input').fill('');
      await page.locator('#report-component-filter-input').click();
      await page.keyboard.type('234');
      t.equal(
        await page.locator('#report-component-filter-input').inputValue(),
        '234',
        'tab shortcut keys are typed normally inside the component filter'
      );

      await page.locator('#report-component-filter-input').blur();
      await page.evaluate(() => window.scrollTo(0, document.body.scrollHeight));
      await page.keyboard.press('2');
      await page.waitForSelector('#report-notes-pane.is-active');
      await waitForMatchInView('report-tabs');
      t.same(await page.locator('#report-notes-pane .report-notes').count(), 1, "'2' mounted the Notes tab");
      t.pass("'2' scrolled back to the report tab position");

      await page.keyboard.press('1');
      await page.waitForSelector('.report-tab-pane.is-active #license-chart');
      t.pass("'1' returned to the Report tab");

      // '?' opens the shortcuts help modal
      await page.keyboard.press('Shift+/');
      await page.waitForSelector('#shortcutsModal.show');
      const modalText = await page.innerText('#shortcutsModal');
      t.match(modalText, /Keyboard shortcuts/);
      t.match(modalText, /Jump to next unresolved match/);
      t.match(modalText, /Jump to previous unresolved match/);
      t.match(modalText, /Jump to Risk 9 unresolved matches list/);
      t.match(modalText, /Open Report tab/);
      t.match(modalText, /Open Components tab/);
      t.match(modalText, /Open Notes tab/);
      t.match(modalText, /Open Artifacts tab/);

      await page.locator('#shortcutsModal .btn-close').click();
      await page.waitForFunction(() => {
        const m = document.getElementById('shortcutsModal');
        return !m || !m.classList.contains('show');
      });

      // Shortcut must not fire while typing into an editor input - open the
      // inline editor in the open panel and confirm pressing shortcut keys inside the license
      // field inserts the letter instead of jumping to the next match.
      await page.locator('.report-match-panel .quick-actions a').first().click();
      await waitForInlineSnippetEditor(page);
      await page.locator('#inline-snippet-editor input[name=license]').click();
      await page.keyboard.type('npu');
      t.equal(
        await page.locator('#inline-snippet-editor input[name=license]').inputValue(),
        'npu',
        'shortcut keys are typed normally inside the license input'
      );
      await page.locator('#inline-snippet-editor [data-action="cancel"]').click();
      await waitForInlineSnippetEditorClosed(page);
      await page.unroute('**/reviews/report_details/1');
    });

    await t.test('Initial URL hash opens the file inline', async t => {
      await page.goto(url);
      await page.click('text=Artistic');
      await page.waitForSelector('#license-chart');
      const reportUrl = page.url().split('#')[0];

      // Visit a different URL first so the next goto triggers a real reload (page.goto to the same URL
      // with only a hash change does NOT remount Vue). File 6 has no unresolved snippets, so its first
      // license row opens, even past the first 3 files of its list.
      await page.goto(url);
      await page.goto(`${reportUrl}#file-6`);
      await page.waitForSelector('#file-details-6 table.snippet', {timeout: 10000});
      t.equal(await page.getAttribute('#risk-5 a[href="#file-6"]', 'aria-expanded'), 'true', 'file-6 opened');

      // File 1 has unresolved snippets, so its row in the unresolved list opens instead
      await page.goto(url);
      await page.goto(`${reportUrl}#file-1`);
      await page.waitForSelector('#file-details-1 table.snippet', {timeout: 10000});
      const unresolvedLink = '.risk-license-section-unresolved a[href="#file-1"]';
      t.equal(await page.getAttribute(unresolvedLink, 'aria-expanded'), 'true', 'file-1 opened');
    });

    await t.test('Pattern tooltip links are reachable in reports and inline editor', async t => {
      await page.goto(url);
      await page.click('text=Artistic');
      t.equal(await page.innerText('title'), 'Report for perl-Mojolicious');
      await page.waitForSelector('#license-chart');

      const reportFileId = await page.evaluate(() => {
        const link = document.querySelector('[id^="risk-"] a.file-link[href^="#file-"]');
        if (!link) throw new Error('No license-match file link found in risk buckets');
        link.click();
        return link.getAttribute('href').replace('#file-', '');
      });
      const reportFileIds = await page.evaluate(() => {
        return [
          ...new Set(
            [...document.querySelectorAll('[id^="risk-"] a.file-link[href^="#file-"]')].map(link => {
              return link.getAttribute('href').replace('#file-', '');
            })
          )
        ];
      });
      await page.waitForSelector(`#file-details-${reportFileId} table.snippet`);
      const reportRows = page.locator(`#file-details-${reportFileId} tr.has-pattern-tooltip`);
      await reportRows.first().waitFor();
      const reportCard = page.locator('.cavil-pattern-tip-floating .cavil-pattern-tip-card').first();
      for (let i = 0; i < (await reportRows.count()); i++) {
        const row = reportRows.nth(i);
        await row.scrollIntoViewIfNeeded();
        await row.locator('td.code').hover({position: {x: 24, y: 8}});
        try {
          await reportCard.waitFor({timeout: 1000});
          break;
        } catch (_error) {
          await page.mouse.move(0, 0);
        }
      }
      await reportCard.waitFor({timeout: 5000});
      const reportTooltipClear = await page.evaluate(fileId => {
        const row = document.querySelector(`#file-details-${fileId} tr.has-pattern-tooltip`);
        const tip = document.querySelector('.cavil-pattern-tip-floating');
        const rowRect = row.getBoundingClientRect();
        const tipRect = tip.getBoundingClientRect();
        return tipRect.bottom <= rowRect.top || tipRect.top >= rowRect.bottom;
      }, reportFileId);
      t.ok(reportTooltipClear, 'report tooltip does not cover the active source row');
      t.match(await reportCard.innerText(), /risk \d/i, 'report tooltip shows pattern risk');
      t.equal(await reportCard.locator('a').count(), 0, 'report tooltip is informational only');

      const secondReportFileId = reportFileIds.find(id => id !== reportFileId);
      t.ok(secondReportFileId, 'report fixture has another matched file for tooltip handoff');
      if (secondReportFileId) {
        // Matched files live in the risk buckets, not in #filelist-snippets, so
        // expand the second file via its risk-bucket link (expandFileDetails
        // only knows about the unresolved snippet list).
        await page.evaluate(() => {
          window.emptyPanels = 0;
          new MutationObserver(records => {
            for (const node of records.flatMap(r => [...r.addedNodes])) {
              if (node.classList?.contains('report-match-panel') && !node.querySelector('.source'))
                window.emptyPanels++;
            }
          }).observe(document.body, {childList: true, subtree: true});
        });
        await page.locator(`[id^="risk-"] a.file-link[href="#file-${secondReportFileId}"]`).click();
        await page.waitForSelector(`#file-details-${secondReportFileId} table.snippet`);
        t.equal(await page.evaluate(() => window.emptyPanels), 0, 'the panel mounts with its matches already in');
        // With a tooltip already open over the first file, hover a matched row in
        // the second file: the pointer moving between previews must hand the
        // transient tooltip over so only one stays alive.
        const secondRow = page.locator(`#file-details-${secondReportFileId} tr.has-pattern-tooltip`).first();
        await secondRow.waitFor();
        await secondRow.scrollIntoViewIfNeeded();
        await secondRow.locator('td.code').hover({position: {x: 24, y: 8}});
        await page.waitForFunction(() => document.querySelectorAll('.cavil-pattern-tip-floating').length === 1);
        t.equal(
          await page.locator('.cavil-pattern-tip-floating').count(),
          1,
          'moving between report file previews keeps only one pattern tooltip active'
        );
      }
      await page.mouse.move(0, 0);
      await page.waitForSelector('.cavil-pattern-tip-floating', {state: 'detached'});

      const fileId = (await page.locator('#filelist-snippets a.file-link').first().getAttribute('href')).replace(
        '#file-',
        ''
      );
      await expandFileDetails(page, fileId);
      const unresolved = page.locator(`#file-details-${fileId} tr.match-start`).first();
      await unresolved.waitFor();
      await openCreatePatternEditor(page, fileId);

      // Make sure at least one match-decorated line is in the editor.
      const highlighted = page.locator('#inline-snippet-editor .cm-line.found-pattern').first();
      await highlighted.waitFor();
      await highlighted.scrollIntoViewIfNeeded();

      // CM6's hoverTooltip requires a mousemove event within the editor over
      // actual text. Use a manual mouse.move sequence into the line's box so
      // the source callback fires reliably regardless of which character index
      // the line happens to start at.
      const box = await highlighted.boundingBox();
      await page.mouse.move(box.x + 5, box.y + box.height / 2);
      await page.mouse.move(box.x + 20, box.y + box.height / 2);

      const tip = page.locator('.cavil-pattern-tip').first();
      await tip.waitFor({timeout: 5000});

      // The tooltip starts in a loading state; wait for the card to render
      // after /licenses/pattern/<id>.json returns.
      const card = page.locator('.cavil-pattern-tip .cavil-pattern-tip-card').first();
      await card.waitFor({timeout: 5000});
      const tipText = await card.innerText();
      t.match(tipText, /risk \d/i, 'tooltip shows risk indicator');
      t.ok(tipText.length > 0, 'tooltip shows pattern info');

      // The "Open pattern" link in the tooltip targets the pattern editor.
      const href = await card.locator('a').first().getAttribute('href');
      t.match(href, /\/licenses\/edit_pattern\/\d+/, 'tooltip link points to pattern editor');

      const [inlinePatternPage] = await Promise.all([context.waitForEvent('page'), card.locator('a').first().click()]);
      await inlinePatternPage.waitForLoadState('load');
      t.match(inlinePatternPage.url(), /\/licenses\/edit_pattern\/\d+/, 'inline editor tooltip link can be clicked');
      await inlinePatternPage.close();

      // Tidy up: move the mouse away so the tooltip closes, then close the editor.
      await page.mouse.move(0, 0);
      await page.keyboard.press('Escape');
      await page.locator('#inline-snippet-editor button[data-action="cancel"]').click();
      await waitForInlineSnippetEditorClosed(page);
    });

    await t.test('Propose ignore glob: reject, redo, accept, confirm', async t => {
      // Drive the whole human lifecycle: propose a glob from a file header, reject it on the
      // Change Proposals page, propose it again, accept it, and confirm it lands on the admin
      // Ignored Files page with the proposer credited as contributor.
      const proposeGlobFromFile6 = async () => {
        await page.goto(url);
        await page.click('text=Artistic');
        await page.waitForSelector('#license-chart');

        // Open file 6 (Apache-2.0 risk-5 bucket) so its panel - and the file-actions dropdown that
        // lives in it - becomes visible.
        const apache = page.locator('#risk-5 > li').filter({hasText: 'Apache-2.0'}).first();
        await apache.locator('a[href="#file-6"]').click();
        await page.waitForSelector('#file-details-6');

        // Open the file-actions pulldown and choose "Propose ignore glob"
        await page.locator('#file-menu-6').click();
        const fileMenu = page.locator('[aria-labelledby="file-menu-6"]');
        await fileMenu.waitFor({state: 'visible'});
        await fileMenu.locator('.dropdown-item', {hasText: 'Propose ignore glob'}).click();

        // The modal opens pre-filled with a glob derived from the file path, with the versioned
        // top-level directory turned into a wildcard.
        await page.waitForSelector('#globProposalModal.show');
        const value = await page.locator('#glob-proposal-input').inputValue();
        await page.locator('#glob-proposal-reason').fill('Bundled jQuery, not part of the package license');
        await page.locator('#glob-proposal-submit').click();
        await page.waitForSelector('#globProposalModal', {state: 'hidden'});

        // The proposal is queued in the floating pending-changes widget; submitting posts it and
        // reloads the report.
        await page.locator('#pending-actions-widget .pending-actions-toggle').click();
        const item = page.locator('.pending-actions-item').filter({hasText: 'Propose ignore glob'}).first();
        await item.waitFor();
        t.match(await item.innerText(), /Mojolicious-\*\//, 'queued action is labelled with the glob');
        await Promise.all([page.waitForNavigation(), page.locator('#pending-actions-submit').click()]);

        return value;
      };

      const globCard = () => page.locator('.change-file-container').filter({hasText: 'ignore glob'}).first();

      // Propose, then reject it on the Change Proposals page.
      const suggested = await proposeGlobFromFile6();
      t.match(suggested, /^Mojolicious-\*\//, 'suggested glob wildcards the versioned top-level directory');

      await page.goto(new URL('licenses/proposed', url).toString());
      await page.waitForSelector('#proposed-patterns');
      await globCard().waitFor();
      t.equal(
        await globCard().locator('.change-glob-input').inputValue(),
        suggested,
        'proposed glob is shown for the reviewer'
      );
      await globCard().locator('button.btn-danger', {hasText: 'Reject'}).click();
      await page.locator('.change-file-container').filter({hasText: 'ignore glob'}).waitFor({state: 'detached'});
      t.equal(
        await page.locator('.change-file-container').filter({hasText: 'ignore glob'}).count(),
        0,
        'rejected glob proposal is gone'
      );

      // Propose the same glob again and this time accept it.
      const suggestedAgain = await proposeGlobFromFile6();
      t.equal(suggestedAgain, suggested, 'same glob is suggested on the second proposal');

      await page.goto(new URL('licenses/proposed', url).toString());
      await page.waitForSelector('#proposed-patterns');
      await globCard().waitFor();
      await globCard().locator('button.btn-success', {hasText: 'Accept'}).click();
      await page.locator('.change-file-container').filter({hasText: 'ignore glob'}).waitFor({state: 'detached'});

      // The accepted glob now appears on the admin Ignored Files page, crediting the proposer.
      await page.goto(new URL('ignored-files', url).toString());
      await page.waitForSelector('#ignored-files tbody tr');
      const row = page.locator('#ignored-files tbody tr').filter({hasText: suggested}).first();
      await row.waitFor();
      t.equal(await row.locator('td').nth(0).innerText(), suggested, 'accepted glob is listed');
      t.equal(await row.locator('td').nth(3).innerText(), 'tester', 'proposer is credited as contributor');

      // Accepting enqueued a reindex of the originating package; run it, then confirm the report
      // now reports the file as suppressed by the new glob.
      const jobs = await context.newPage();
      await jobs.goto(performJobs, {timeout: 120000});
      t.match(await jobs.innerText('div'), /done/);
      await jobs.close();

      await page.goto(url);
      await page.click('text=Artistic');
      await page.waitForSelector('#license-chart');
      const globList = page.locator('.report-glob-list');
      await globList.waitFor();
      t.ok(
        (await globList.innerText()).includes(suggested),
        'report lists the accepted glob as matching after reindexing'
      );
    });

    // Open the first license-match file, returning its id, so the panel's actions menu is on screen. Earlier tests have already suppressed some files, so
    // a fixed file id is not safe here - pick whatever the report still shows.
    const openFirstReportFile = async () => {
      await page.goto(url);
      await page.click('text=Artistic');
      await page.waitForSelector('#license-chart');
      const fileId = await page.evaluate(() => {
        const link = document.querySelector('[id^="risk-"] a.file-link[href^="#file-"]');
        if (!link) throw new Error('No license-match file link found in risk buckets');
        link.click();
        return link.getAttribute('href').replace('#file-', '');
      });
      await page.waitForSelector(`#file-details-${fileId}`);
      return fileId;
    };

    // Every response re-sends the session cookie, so a request still running on the previous page would
    // restore the old user's session right after the login. Leaving the page cancels them.
    const loginVia = async path => {
      await page.goto('about:blank');
      await page.goto(new URL(path, url).toString());
    };

    await t.test('Leaving the page with unsubmitted changes asks first', async t => {
      const fileId = await openFirstReportFile();
      await page.locator(`#file-menu-${fileId}`).click();
      const fileMenu = page.locator(`[aria-labelledby="file-menu-${fileId}"]`);
      await fileMenu.waitFor({state: 'visible'});
      await fileMenu.locator('.dropdown-item', {hasText: 'Propose ignore glob'}).click();
      await page.waitForSelector('#globProposalModal.show');
      await page.locator('#glob-proposal-reason').fill('Staged but never submitted');
      await page.locator('#glob-proposal-submit').click();
      await page.waitForSelector('#globProposalModal', {state: 'hidden'});
      await page.waitForSelector('#pending-actions-widget');

      const dialogs = [];
      const onDialog = dialog => {
        dialogs.push(dialog.type());
        dialog.dismiss();
      };
      page.on('dialog', onDialog);
      await page.goto(url, {timeout: 2000}).catch(() => {});
      t.same(dialogs, ['beforeunload'], 'browser asks before leaving');
      t.ok(await page.locator('#pending-actions-widget').isVisible(), 'staying keeps the pending changes');

      await page.locator('#pending-actions-widget .pending-actions-toggle').click();
      await page.locator('#pending-actions-widget button', {hasText: 'Clear'}).click();
      await page.waitForSelector('#pending-actions-widget', {state: 'detached'});
      await page.goto(url);
      t.same(dialogs, ['beforeunload'], 'no question once the batch is cleared');
      page.off('dialog', onDialog);
    });

    await t.test('Only curators get the direct "Add ignore glob" file action', async t => {
      // A contributor may propose but not curate, so their file-header menu offers only the
      // proposal path - no direct add.
      await loginVia('login_as_contributor');

      const fileId = await openFirstReportFile();
      await page.locator(`#file-menu-${fileId}`).click();
      const contribMenu = page.locator(`[aria-labelledby="file-menu-${fileId}"]`);
      await contribMenu.waitFor({state: 'visible'});
      t.equal(
        await contribMenu.locator('.dropdown-item', {hasText: 'Add ignore glob'}).count(),
        0,
        'contributor has no direct add'
      );
      t.equal(
        await contribMenu.locator('.dropdown-item', {hasText: 'Propose ignore glob'}).count(),
        1,
        'contributor can still propose'
      );
    });

    await t.test('Add ignore glob directly as a curator', async t => {
      // Back to the admin "tester" (a curator). This drives the direct path: the glob goes
      // straight into ignored_files, never becoming a change proposal.
      await loginVia('login');

      const fileId = await openFirstReportFile();
      await page.locator(`#file-menu-${fileId}`).click();
      const fileMenu = page.locator(`[aria-labelledby="file-menu-${fileId}"]`);
      await fileMenu.waitFor({state: 'visible'});
      await fileMenu.locator('.dropdown-item', {hasText: 'Add ignore glob'}).click();

      // Create mode: titled for adding, and it drops the reason field a proposal would carry.
      await page.waitForSelector('#globProposalModal.show');
      t.match(await page.innerText('#globProposalModalLabel'), /Add ignore glob/, 'modal is in add mode');
      t.equal(await page.locator('#glob-proposal-reason').count(), 0, 'reason field is hidden when adding directly');
      const glob = await page.locator('#glob-proposal-input').inputValue();
      t.match(glob, /^Mojolicious-\*\//, 'suggested glob wildcards the versioned top-level directory');
      // Focus lands after the modal's fade transition (shown.bs.modal), so poll for it.
      await page.waitForFunction(() => {
        const el = document.getElementById('glob-proposal-input');
        return el && document.activeElement === el && el.selectionStart === el.value.length;
      });
      t.pass('input is focused with the cursor at the end so the filename tail is in view');
      await page.locator('#glob-proposal-submit').click();
      await page.waitForSelector('#globProposalModal', {state: 'hidden'});

      // Staged as an "Add ignore glob" action, then committed as a batch.
      await page.locator('#pending-actions-widget .pending-actions-toggle').click();
      const item = page.locator('.pending-actions-item').filter({hasText: 'Add ignore glob'}).first();
      await item.waitFor();
      await Promise.all([page.waitForNavigation(), page.locator('#pending-actions-submit').click()]);

      // It went straight into ignored_files, without ever creating a change proposal.
      await page.goto(new URL('licenses/proposed', url).toString());
      await page.waitForSelector('#proposed-patterns');
      t.equal(
        await page.locator('.change-file-container').filter({hasText: glob}).count(),
        0,
        'direct add never created a change proposal'
      );

      // The added glob appears on the admin Ignored Files page, owned by the curator.
      await page.goto(new URL('ignored-files', url).toString());
      await page.waitForSelector('#ignored-files tbody tr');
      const row = page.locator('#ignored-files tbody tr').filter({hasText: glob}).first();
      await row.waitFor();
      t.equal(await row.locator('td').nth(0).innerText(), glob, 'added glob is listed');
      t.equal(await row.locator('td').nth(2).innerText(), 'tester', 'curator is recorded as owner');

      // Adding enqueued a reindex of the originating package; run it, then confirm the report now
      // lists the file as suppressed by the new glob.
      const jobs = await context.newPage();
      await jobs.goto(performJobs, {timeout: 120000});
      t.match(await jobs.innerText('div'), /done/);
      await jobs.close();

      await page.goto(url);
      await page.click('text=Artistic');
      await page.waitForSelector('#license-chart');
      const globList = page.locator('.report-glob-list');
      await globList.waitFor();
      t.ok((await globList.innerText()).includes(glob), 'report lists the added glob after reindexing');
    });

    t.test('Console errors', t => {
      assertNoUnexpectedConsoleErrors(t, errorLogs);
      t.end();
    });
  } finally {
    await ui.teardown();
  }
});
