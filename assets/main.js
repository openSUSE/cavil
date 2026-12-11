import '@fortawesome/fontawesome-free/css/fontawesome.css';
import '@fortawesome/fontawesome-free/css/regular.css';
import '@fortawesome/fontawesome-free/css/solid.css';
import '@fortawesome/fontawesome-free/css/brands.css';
import './css/app.css';
import 'bootstrap/dist/css/bootstrap.css';
import 'bootstrap';
import ArchiveUpload from './vue/ArchiveUpload.vue';
import AuditLog from './vue/AuditLog.vue';
import CavilMenu from './vue/CavilMenu.vue';
import CavilStatistics from './vue/CavilStatistics.vue';
import ClassifySnippets from './vue/ClassifySnippets.vue';
import LicenseDialog from './vue/components/LicenseDialog.vue';
import PackageSearch from './vue/components/PackageSearch.vue';
import PatternEditor from './vue/components/PatternEditor.vue';
import EditSnippet from './vue/EditSnippet.vue';
import EphemeralReviews from './vue/EphemeralReviews.vue';
import FileBrowser from './vue/FileBrowser.vue';
import IgnoredFiles from './vue/IgnoredFiles.vue';
import IgnoredMatches from './vue/IgnoredMatches.vue';
import KnownLicenses from './vue/KnownLicenses.vue';
import KnownProducts from './vue/KnownProducts.vue';
import LegalReport from './vue/LegalReport.vue';
import LicenseDetails from './vue/LicenseDetails.vue';
import MissingLicenses from './vue/MissingLicenses.vue';
import OpenReviews from './vue/OpenReviews.vue';
import ProductReviews from './vue/ProductReviews.vue';
import ProposedPatterns from './vue/ProposedPatterns.vue';
import RecentNotes from './vue/RecentNotes.vue';
import RecentPatterns from './vue/RecentPatterns.vue';
import RecentReviews from './vue/RecentReviews.vue';
import ReviewSearch from './vue/ReviewSearch.vue';
import SettingsPage from './vue/SettingsPage.vue';
import {createApp} from 'vue';

function updateBackToTopVisibility() {
  const visible = window.scrollY > 200;
  document.querySelectorAll('.back-to-top').forEach(el => {
    el.classList.toggle('visible', visible);
  });
}
window.addEventListener('scroll', updateBackToTopVisibility, {passive: true});
document.addEventListener('DOMContentLoaded', updateBackToTopVisibility);

function mount(component, target, globals = null, props = null) {
  const app = createApp(component, props);
  Object.assign(app.config.globalProperties, globals);
  return app.mount(target);
}

function parseJsonData(el, name, fallback) {
  const value = el.dataset[name];
  if (!value) return fallback;
  return JSON.parse(value);
}

window.cavil = {
  setupMenu() {
    const el = document.getElementById('cavil-menubar');
    if (!el) return;

    mount(CavilMenu, el, null, {
      currentUser: el.dataset.currentUser,
      canCurate: el.dataset.canCurate === '1',
      canInfra: el.dataset.canInfra === '1',
      canUpload: el.dataset.canUpload === '1',
      initialStats: parseJsonData(el, 'stats', {missing: 0, proposals: 0}),
      roles: parseJsonData(el, 'roles', []),
      urls: parseJsonData(el, 'urls', {})
    });
  },

  setupProposedPatterns(currentUser, hasAdminRole) {
    mount(ProposedPatterns, '#proposed-patterns', {currentUser, hasAdminRole});
  },

  setupMissingLicenses(currentUser, hasAdminRole, hasContributorRole) {
    mount(MissingLicenses, '#missing-licenses', {currentUser, hasAdminRole, hasContributorRole});
  },

  setupClassifySnippets(hasClassifierRole) {
    mount(ClassifySnippets, '#classify-snippets', {hasClassifierRole});
  },

  setupEditSnippet(currentSnippet, hasContributorRole, hasAdminRole) {
    mount(EditSnippet, '#edit-snippet', {currentSnippet, hasContributorRole, hasAdminRole});
  },

  setupEditPattern(pattern) {
    mount(PatternEditor, '#edit-pattern', null, {pattern});
  },

  setupIgnoredMatches() {
    mount(IgnoredMatches, '#ignored-matches');
  },

  setupIgnoredFiles() {
    mount(IgnoredFiles, '#ignored-files');
  },

  setupSettings(section, canInfra, canCurate) {
    mount(SettingsPage, '#settings', null, {section, canInfra, canCurate});
  },

  setupKnownLicenses() {
    mount(KnownLicenses, '#known-licenses');
  },

  setupKnownProducts() {
    mount(KnownProducts, '#known-products');
  },

  setupLicenseDetails(licenseName) {
    mount(LicenseDetails, '#license-details', {licenseName});
  },

  // Some license-links are rendered with v-html by the server, so there is no component to hang a click
  // handler on; one delegated listener covers every producer
  setupSpdxViewer() {
    const el = document.createElement('div');
    document.body.appendChild(el);
    const viewer = mount(LicenseDialog, el);

    document.addEventListener('click', event => {
      const link = event.target.closest('.license-link');
      if (link === null) return;
      viewer.open(link.dataset.license, link.classList.contains('spdx'));
    });
    document.addEventListener('cavil:obligations', event =>
      viewer.open(event.detail.label, false, event.detail.entries)
    );
  },

  setupRecentPatterns(hasAdminRole) {
    mount(RecentPatterns, '#recent-patterns', {hasAdminRole});
  },

  setupAuditLog() {
    mount(AuditLog, '#audit-log');
  },

  setupEphemeralReviews() {
    mount(EphemeralReviews, '#ephemeral-reviews');
  },

  setupOpenReviews() {
    const el = document.querySelector('#open-reviews');
    mount(OpenReviews, el, {reviewIssues: parseJsonData(el, 'reviewIssues', [])});
  },

  setupPackageSearch() {
    const el = document.getElementById('cavil-package-search');
    if (!el) return;

    mount(PackageSearch, el, {
      searchUrl: el.dataset.searchUrl,
      autocompleteUrl: el.dataset.autocompleteUrl,
      initialQuery: el.dataset.query ?? ''
    });
  },

  setupProductReviews(currentProduct) {
    const el = document.querySelector('#product-reviews');
    mount(ProductReviews, el, {
      currentProduct,
      canCurate: el.dataset.canCurate === '1',
      isCodestream: el.dataset.codestream === '1',
      annotation: el.dataset.annotation ?? '',
      priority: el.dataset.priority ?? '',
      members: parseJsonData(el, 'members', []),
      reviewIssues: parseJsonData(el, 'reviewIssues', [])
    });
  },

  setupRecentReviews() {
    mount(RecentReviews, '#recent-reviews');
  },

  setupRecentNotes(canSeeLawyerOnly) {
    mount(RecentNotes, '#recent-notes', {canSeeLawyerOnly});
  },

  setupLegalReport(
    pkgId,
    hasManagerRole,
    hasAdminRole,
    hasLawyerRole,
    hasContributorRole,
    reindexUrl,
    shouldReindex,
    isObsolete = false
  ) {
    mount(LegalReport, '#legal-report', {
      pkgId,
      hasManagerRole,
      hasAdminRole,
      hasLawyerRole,
      hasContributorRole,
      reindexUrl,
      shouldReindex,
      isObsolete
    });
  },

  setupReviewSearch(currentPackage) {
    mount(ReviewSearch, '#review-search', {currentPackage});
  },

  setupFileBrowser(pkgId, fileBrowserInitialPath, hasAdminRole, hasContributorRole) {
    mount(FileBrowser, '#file-browser', {pkgId, fileBrowserInitialPath, hasAdminRole, hasContributorRole});
  },

  setupStatistics() {
    mount(CavilStatistics, '#statistics');
  },

  setupArchiveUpload(storeUrl, ephemeralOnly) {
    mount(ArchiveUpload, '#archive-upload', {storeUrl, ephemeralOnly});
  }
};
