import {Popover} from 'bootstrap';

const tooltip = `
<a
  data-bs-html="true"
  data-bs-toggle="popover"
  data-bs-trigger="hover focus"
  data-bs-title="Error"
  data-bs-content="Error during report generation, please contact an administrator."
>
  <i class="fa-solid fa-circle-exclamation"></i> error
</a>
`;

// File names arrive as the filesystem's bytes, one character per byte, and travel in URLs the same way: the
// server takes the bytes back as they are, which also keeps a name that is not UTF-8 reachable. Only what a
// person reads gets decoded.
const utf8 = new TextDecoder('utf-8', {fatal: true});
const isBytes = name => !/[\u0100-\uffff]/.test(name);

export function displayName(name) {
  if (!isBytes(name)) return name;
  try {
    return utf8.decode(Uint8Array.from(name, c => c.charCodeAt(0)));
  } catch {
    return name;
  }
}

export function encodePath(path) {
  return path
    .split('/')
    .filter(part => part.length > 0)
    .map(part =>
      isBytes(part)
        ? part.replace(
            /[^A-Za-z0-9\-_.!~*'()]/g,
            c => `%${c.charCodeAt(0).toString(16).toUpperCase().padStart(2, '0')}`
          )
        : encodeURIComponent(part)
    )
    .join('/');
}

export function pathFromUrl(path) {
  return path.replace(/%([0-9A-Fa-f]{2})/g, (_, hex) => String.fromCharCode(parseInt(hex, 16)));
}

export function fileViewUrl(pkgId, path, line = 0) {
  return `/reviews/file_view/${pkgId}/${encodePath(path)}${line ? `#L${line}` : ''}`;
}

export function licenseLink(license) {
  let name = license.license;
  if (name === '') name = '*Pattern without license*';
  return `<a href="/licenses/${encodeURIComponent(name)}">${name}</a>`;
}

export function packageLink(review) {
  const name = review.name;
  return `<a href="/search?q=${encodeURIComponent(name)}">${name}</a>`;
}

// In-page navigation by default (the product listing); the report metadata opens a new tab so a reviewer
// keeps their place, matching the other report links, by passing {blank: true}
export function productLink(product, {blank = false} = {}) {
  const name = product.name;
  const attrs = blank ? ' target="_blank" rel="noopener"' : '';
  return `<a href="/products/${encodeURIComponent(name)}"${attrs}>${name}</a>`;
}

export function reportLink(review) {
  const id = review.id;
  if (!review.imported_epoch) return progressLink(review, 'not yet imported');
  if (!review.unpacked_epoch) return progressLink(review, 'not yet unpacked');
  if (!review.indexed_epoch) return progressLink(review, 'not yet indexed');
  if (review.checksum) {
    const license = review.checksum.match(/^(.+)-\d+:[^:]+$/)?.[1] ?? review.checksum;
    return linkWithContext(
      `<a class="report-${id}" href="/reviews/details/${id}" title="${review.checksum}">${license}</a>`,
      review
    );
  }
  return progressLink(review, 'unpacked');
}

export function setupPopover() {
  const popoverTriggerList = document.querySelectorAll('[data-bs-toggle="popover"]');
  // getOrCreateInstance so a re-init (e.g. a list refresh or the report metadata poll) reuses the existing
  // popover instead of stacking a duplicate on the same element.
  [...popoverTriggerList].map(popoverTriggerEl => Popover.getOrCreateInstance(popoverTriggerEl));
}

export function setupPopoverDelayed() {
  setTimeout(setupPopover, 1);
}

// Lawyers triage by "has a review been written yet, and by whom", so one element swaps its glyph
// through these states.
const NOTE_STATES = {
  limitation: ['fa-solid fa-triangle-exclamation', 'limitations', 'Limitations apply to this package'],
  ai_review: ['fa-solid fa-robot', 'AI review', 'An AI-assisted review note applies to this report'],
  review: ['fa-solid fa-note-sticky', 'review note', 'A review note applies to this report'],
  note: ['fa-regular fa-note-sticky', 'note', 'A note applies to this report, but no review note yet']
};

// The only check mark: an AI recommendation, not a decision, so it says "no issues" rather than "accepted"
const AI_ACCEPT = [
  'fa-solid fa-circle-check',
  'no issues',
  'An AI-assisted review note recommends accepting this report'
];

function notesLink(review) {
  const accept = review.relevant_note === 'ai_review' && review.ai_verdict === 'accept';
  const state = accept ? AI_ACCEPT : NOTE_STATES[review.relevant_note];
  if (!state) return '';
  const [icon, text, title] = state;
  const kind = {note: '', limitation: ' is-limitation', ai_review: ' is-ai'}[review.relevant_note] ?? ' is-review';
  return `<a class="cavil-list-notes${kind}" href="/reviews/details/${review.id}#notes"
    title="${title}"><i class="${icon}"></i> ${text}</a>`;
}

const ISSUE_OWNERS = {
  packager: ['fa-solid fa-cube', 'Packager'],
  lawyer: ['fa-solid fa-scale-balanced', 'Lawyer']
};

// Deliberately muted: CVE is the priority signal, the issue label only informs
export function issueLabel(issue, href = null, others = []) {
  const owner = issue ? ISSUE_OWNERS[issue.owner] : null;
  if (!owner) return '';
  const tag = href ? 'a' : 'span';
  const link = href ? ` href="${href}"` : '';
  const also = others.length ? `, also: ${others.map(other => other.label).join(', ')}` : '';
  const title = `${owner[1]} to resolve: ${issue.label}${also} (from the AI-assisted review note)`;
  return `<${tag} class="cavil-issue-label is-${issue.owner}"${link}
    title="${title}"><i class="${owner[0]}"></i> ${issue.label}</${tag}>`;
}

// The link names the report, a muted line below says what kind of review it will be
function linkWithContext(html, review) {
  // A known issue is the specific version of the robot, so it takes its place
  const href = `/reviews/details/${review.id}#notes`;
  const issue = issueLabel(review.ai_issue, href, (review.ai_issues ?? []).slice(1));
  const marker = issue && review.relevant_note === 'ai_review' ? '' : notesLink(review);
  const parts = marker || issue ? [[marker, issue].filter(Boolean).join(' ')] : [];
  if (review.unresolved_matches) parts.push(`${review.unresolved_matches} unresolved`);

  if ((review.failed_jobs ?? 0) > 0) parts.push(tooltip);
  else if ((review.active_jobs ?? 0) > 0) parts.push('<i class="fa-solid fa-rotate fa-spin"></i> processing');

  return parts.length ? `${html}<div class="cavil-report-meta">${parts.join(' · ')}</div>` : html;
}

function progressLink(review, state) {
  return linkWithContext(`<a class="report-${review.id}" href="/reviews/details/${review.id}">${state}</a>`, review);
}
