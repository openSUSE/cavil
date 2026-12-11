<template>
  <div class="product-ai-summary">
    <LegalLoading v-if="summary === null" message="Counting AI reviews..." size="small" />
    <p v-else-if="summary.error" class="product-ai-empty">Could not count the AI reviews, try reloading the page.</p>
    <p v-else-if="summary.packages === 0" class="product-ai-empty" data-ai-summary-empty>No packages.</p>
    <p v-else-if="reviewed === 0" class="product-ai-empty" data-ai-summary-empty>
      No AI reviews for {{ summary.packages === 1 ? 'this package' : `these ${summary.packages} packages` }}.
    </p>
    <template v-else>
      <CavilNoticePanel id="product-ai-verdicts" icon="fa-solid fa-robot" title="AI recommendations">
        <template #help>
          <p>
            Every package gets the recommendation of its newest AI-assisted review note for the current report. Packages
            without one are counted as "No AI review", which is normal for new imports or skipped packages.
          </p>
          <p>
            The sentences below the numbers compare the recommendations with the human reviews. A package that was
            accepted although the AI recommends rejecting it is the one to look at first.
          </p>
          <p>Every number opens the package list with that filter applied.</p>
        </template>
        <div class="product-ai-overview">
          <div class="product-ai-bar" role="img" :aria-label="barLabel">
            <span
              v-for="row in summary.verdicts.filter(row => row.total > 0)"
              :key="row.verdict"
              :class="`product-ai-segment is-${row.verdict}`"
              :style="{flexGrow: row.total}"
              :title="`${VERDICTS[row.verdict]}: ${packages(row.total)} (${share(row.total)})`"
            ></span>
          </div>
          <div class="product-ai-tiles">
            <component
              :is="row.total > 0 ? 'a' : 'div'"
              v-for="row in summary.verdicts"
              :key="row.verdict"
              class="product-ai-tile"
              :href="row.total > 0 ? '#reviews' : null"
              :data-ai-verdict="row.verdict"
              @click.prevent="row.total > 0 && pick(`verdict:${row.verdict}`)"
            >
              <span class="product-ai-tile-label"
                ><span :class="`product-ai-swatch is-${row.verdict}`"></span>{{ VERDICTS[row.verdict] }}</span
              >
              <span class="product-ai-tile-value">{{ row.total.toLocaleString() }}</span>
            </component>
          </div>
          <ul v-if="takeaways.length > 0" class="product-ai-takeaways">
            <li v-for="item in takeaways" :key="item.filter" :data-ai-takeaway="item.filter">
              <i v-if="item.alarm" class="fa-solid fa-triangle-exclamation" aria-hidden="true"></i>
              <a href="#reviews" @click.prevent="pick(item.filter)">{{ packages(item.count) }}</a> {{ item.text }}
            </li>
          </ul>
        </div>
      </CavilNoticePanel>

      <CavilNoticePanel id="product-ai-issues" icon="fa-solid fa-list-check" title="Issues to resolve">
        <template #help>
          <p>
            What the AI-assisted review notes found in the packages that need a closer look or that the AI recommends
            rejecting, grouped by who resolves it. A note can name several issues, so a package can be counted more than
            once.
          </p>
          <p>Every number opens the package list with that filter applied.</p>
        </template>
        <section v-for="group in groups" :key="group.owner" class="product-ai-group">
          <h3><i :class="group.icon" aria-hidden="true"></i> {{ group.title }}</h3>
          <div v-for="issue in group.issues" :key="issue.name" class="product-ai-issue" :data-ai-issue="issue.name">
            <div class="product-ai-issue-text">
              <span class="product-ai-issue-name">{{ issue.label }}</span>
              <span class="product-ai-issue-description">
                {{ issue.description
                }}<template v-if="issue.reject > 0">
                  &middot;
                  <a href="#reviews" @click.prevent="pick(`issue:${issue.name}`, 'verdict:reject')"
                    >{{ issue.reject.toLocaleString() }} recommended for rejection</a
                  ></template
                >
              </span>
            </div>
            <div class="product-ai-issue-bar">
              <span v-if="issueTotal(issue) > 0" :style="{width: `${(100 * issueTotal(issue)) / maxIssue}%`}"></span>
            </div>
            <a
              v-if="issueTotal(issue) > 0"
              class="product-ai-issue-count"
              href="#reviews"
              @click.prevent="pick(`issue:${issue.name}`)"
              >{{ issueTotal(issue).toLocaleString() }}</a
            >
            <span v-else class="product-ai-issue-count product-ai-none">None</span>
          </div>
        </section>
      </CavilNoticePanel>

      <details class="product-ai-all">
        <summary>All numbers</summary>
        <table class="product-ai-table">
          <thead>
            <tr>
              <th>Recommendation</th>
              <th v-for="state in STATES" :key="state[0]">{{ state[1] }}</th>
              <th>Total</th>
            </tr>
          </thead>
          <tbody>
            <tr v-for="row in summary.verdicts" :key="row.verdict">
              <th><span :class="`product-ai-swatch is-${row.verdict}`"></span>{{ VERDICTS[row.verdict] }}</th>
              <td v-for="state in STATES" :key="state[0]">
                <a
                  v-if="row[state[0]] > 0"
                  href="#reviews"
                  @click.prevent="pick(`verdict:${row.verdict}`, `state:${state[0]}`)"
                  >{{ row[state[0]].toLocaleString() }}</a
                >
                <span v-else class="product-ai-none">0</span>
              </td>
              <td>
                <a v-if="row.total > 0" href="#reviews" @click.prevent="pick(`verdict:${row.verdict}`)">{{
                  row.total.toLocaleString()
                }}</a>
                <span v-else class="product-ai-none">0</span>
              </td>
            </tr>
          </tbody>
        </table>
      </details>
    </template>
  </div>
</template>

<script>
import CavilNoticePanel from './CavilNoticePanel.vue';
import LegalLoading from './LegalLoading.vue';

const VERDICTS = {
  accept: 'Accept',
  'needs-human-review': 'Needs human review',
  reject: 'Reject',
  none: 'No AI review'
};

const WORDS = [
  ['are', 'them'],
  ['is', 'it']
];

// The cells of recommendation x review state worth a sentence, in the order a reviewer should act on them
const TAKEAWAYS = [
  ['reject', 'accepted', (be, them) => `${be} accepted, although the AI recommends rejecting ${them}`, true],
  ['reject', 'new', (be, them) => `${be} still open, the AI recommends rejecting ${them}`],
  ['needs-human-review', 'new', be => `${be} still open and need${be === 'is' ? 's' : ''} a closer look`],
  ['accept', 'new', be => `${be} still open, the AI found no issues`],
  ['accept', 'rejected', be => `${be} rejected, although the AI found no issues`]
];

export default {
  name: 'ProductAiSummary',
  components: {CavilNoticePanel, LegalLoading},
  props: {summary: {type: Object, default: null}},
  emits: ['filter'],
  created() {
    this.VERDICTS = VERDICTS;
    this.STATES = [
      ['new', 'Open'],
      ['accepted', 'Accepted'],
      ['rejected', 'Rejected']
    ];
  },
  computed: {
    reviewed() {
      return this.summary.verdicts.filter(row => row.verdict !== 'none').reduce((sum, row) => sum + row.total, 0);
    },
    barLabel() {
      return this.summary.verdicts.map(row => `${VERDICTS[row.verdict]}: ${row.total}`).join(', ');
    },
    takeaways() {
      const rows = Object.fromEntries(this.summary.verdicts.map(row => [row.verdict, row]));
      return TAKEAWAYS.map(([verdict, state, text, alarm]) => {
        const count = rows[verdict][state];
        return {count, filter: `verdict:${verdict} state:${state}`, alarm, text: text(...WORDS[count === 1 ? 1 : 0])};
      }).filter(item => item.count > 0);
    },
    groups() {
      return [
        ['lawyer', 'fa-solid fa-scale-balanced', 'For lawyers'],
        ['packager', 'fa-solid fa-cube', 'For packagers']
      ].map(([owner, icon, title]) => ({
        owner,
        icon,
        title,
        issues: this.summary.issues.filter(issue => issue.owner === owner)
      }));
    },
    maxIssue() {
      return Math.max(1, ...this.summary.issues.map(this.issueTotal));
    }
  },
  methods: {
    issueTotal(issue) {
      return issue['needs-human-review'] + issue.reject;
    },
    packages(count) {
      return `${count.toLocaleString()} ${count === 1 ? 'package' : 'packages'}`;
    },
    pick(...tokens) {
      this.$emit('filter', tokens.join(' '));
    },
    share(count) {
      const percent = (100 * count) / this.summary.packages;
      return percent > 0 && percent < 1 ? '<1%' : `${Math.round(percent)}%`;
    }
  }
};
</script>

<style scoped>
.product-ai-summary {
  --ai-accept: #1a7f37;
  --ai-needs-human-review: #bf8700;
  --ai-reject: #cf222e;
  --ai-none: #afb8c1;
}
[data-bs-theme='dark'] .product-ai-summary {
  --ai-accept: #238636;
  --ai-needs-human-review: #e3b341;
  --ai-reject: #f85149;
  --ai-none: #6e7681;
}
.product-ai-empty {
  color: var(--cavil-fg-muted);
  margin: 1.25rem 0;
}
.product-ai-overview {
  padding: 1rem 1rem 0.75rem;
}
.product-ai-bar {
  display: flex;
  gap: 2px;
  height: 8px;
}
.product-ai-segment {
  border-radius: 4px;
  min-width: 4px;
}
.product-ai-segment.is-accept,
.product-ai-swatch.is-accept {
  background: var(--ai-accept);
}
.product-ai-segment.is-needs-human-review,
.product-ai-swatch.is-needs-human-review {
  background: var(--ai-needs-human-review);
}
.product-ai-segment.is-reject,
.product-ai-swatch.is-reject {
  background: var(--ai-reject);
}
.product-ai-segment.is-none,
.product-ai-swatch.is-none {
  background: var(--ai-none);
}
.product-ai-tiles {
  display: grid;
  gap: 0.5rem;
  grid-template-columns: repeat(auto-fit, minmax(10rem, 1fr));
  margin-top: 1rem;
}
.product-ai-tile {
  border-radius: 6px;
  color: var(--cavil-fg);
  display: flex;
  flex-direction: column;
  gap: 0.15rem;
  padding: 0.35rem 0.5rem;
  text-decoration: none;
}
a.product-ai-tile:hover {
  background: var(--cavil-canvas-subtle);
}
a.product-ai-tile:hover .product-ai-tile-value {
  color: var(--cavil-accent);
}
.product-ai-tile-label {
  color: var(--cavil-fg-muted);
  font-size: 13px;
}
.product-ai-swatch {
  border-radius: 2px;
  display: inline-block;
  height: 10px;
  margin-right: 0.4rem;
  width: 10px;
}
.product-ai-tile-value {
  font-size: 26px;
  font-weight: 600;
  line-height: 1.2;
}
div.product-ai-tile .product-ai-tile-value {
  color: var(--cavil-fg-subtle);
}
.product-ai-takeaways {
  border-top: 1px solid var(--cavil-border-muted);
  font-size: 14px;
  list-style: none;
  margin: 0.75rem 0 0;
  padding: 0.75rem 0.5rem 0;
}
.product-ai-takeaways li {
  line-height: 1.5;
  margin: 0.2rem 0;
  position: relative;
}
.product-ai-takeaways a {
  font-weight: 600;
}
/* Hangs in the gutter so every sentence starts at the same edge */
.product-ai-takeaways i {
  color: var(--cavil-danger);
  font-size: 12px;
  left: -1.15rem;
  position: absolute;
  top: 0.3rem;
}
.product-ai-group {
  padding: 0.75rem 1rem 0.5rem;
}
.product-ai-group + .product-ai-group {
  border-top: 1px solid var(--cavil-border-muted);
}
.product-ai-group h3 {
  color: var(--cavil-fg-muted);
  font-size: 12px;
  font-weight: 600;
  margin: 0 0 0.25rem;
}
.product-ai-group h3 i {
  font-size: 11px;
  margin-right: 0.25rem;
}
.product-ai-issue {
  align-items: center;
  display: grid;
  gap: 1rem;
  grid-template-columns: minmax(0, 1fr) 8rem 4rem;
  padding: 0.5rem 0;
}
.product-ai-issue-text {
  display: flex;
  flex-direction: column;
}
.product-ai-issue-name {
  font-size: 14px;
  font-weight: 600;
}
.product-ai-issue-name::first-letter {
  text-transform: uppercase;
}
.product-ai-issue-description {
  color: var(--cavil-fg-muted);
  font-size: 13px;
}
.product-ai-issue-bar {
  background: var(--cavil-canvas-subtle);
  border-radius: 4px;
  height: 8px;
}
.product-ai-issue-bar span {
  background: var(--cavil-fg-subtle);
  border-radius: 4px;
  display: block;
  height: 100%;
  min-width: 4px;
}
.product-ai-issue-count {
  font-size: 14px;
  font-weight: 600;
  text-align: right;
}
.product-ai-none {
  color: var(--cavil-fg-subtle);
  font-weight: 400;
}
.product-ai-all {
  font-size: 13px;
  margin: 0 0 1.25rem;
}
.product-ai-all > summary {
  color: var(--cavil-fg-muted);
  cursor: pointer;
}
.product-ai-table {
  margin-top: 0.5rem;
  width: 100%;
}
.product-ai-table th,
.product-ai-table td {
  border-bottom: 1px solid var(--cavil-border-muted);
  padding: 0.4rem 0.75rem;
}
.product-ai-table th {
  font-weight: 600;
}
.product-ai-table td,
.product-ai-table thead th:not(:first-child) {
  font-variant-numeric: tabular-nums;
  text-align: right;
  width: 8rem;
}
.product-ai-table tbody th {
  font-weight: 400;
}
.product-ai-overview a,
.product-ai-group a,
.product-ai-table a {
  text-decoration: none;
}
.product-ai-takeaways a:hover,
.product-ai-group a:hover,
.product-ai-table a:hover {
  text-decoration: underline;
}
</style>
