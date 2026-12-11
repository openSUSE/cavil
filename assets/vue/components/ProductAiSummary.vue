<template>
  <div class="product-ai-summary">
    <LegalLoading v-if="summary === null" message="Counting AI reviews..." size="small" />
    <p v-else-if="summary.error" class="product-ai-empty">Could not count the AI reviews, try reloading the page.</p>
    <p v-else-if="summary.packages === 0" class="product-ai-empty" data-ai-summary-empty>No packages.</p>
    <p v-else-if="reviewed === 0" class="product-ai-empty" data-ai-summary-empty>
      No AI reviews for {{ summary.packages === 1 ? 'this package' : `these ${summary.packages} packages` }}.
    </p>
    <template v-else>
      <CavilNoticePanel id="product-ai-verdicts" icon="fa-solid fa-robot" title="AI review verdicts">
        <template #help>
          <p>
            Every package gets the verdict of its newest AI-assisted review note for the current report. Packages
            without one are counted as "No AI review", which is normal for new imports or skipped packages.
          </p>
          <p>
            The columns show where the human review stands. A rejected verdict on an accepted package is the case to
            look at first, the AI disagrees with a decision that was already made.
          </p>
          <p>Every count opens the package list with that filter applied.</p>
        </template>
        <table class="product-ai-table">
          <thead>
            <tr>
              <th>Verdict</th>
              <th v-for="state in STATES" :key="state[0]">{{ state[1] }}</th>
              <th>Total</th>
            </tr>
          </thead>
          <tbody>
            <tr v-for="row in summary.verdicts" :key="row.verdict" :data-ai-verdict="row.verdict">
              <th :class="`is-${row.verdict}`">{{ VERDICTS[row.verdict] }}</th>
              <td
                v-for="state in STATES"
                :key="state[0]"
                :class="{'is-alarm': row.verdict === 'reject' && state[0] === 'accepted' && row.accepted > 0}"
              >
                <a v-if="row[state[0]] > 0" href="#reviews" @click.prevent="pick(row.verdict, `state:${state[0]}`)">{{
                  row[state[0]].toLocaleString()
                }}</a>
                <span v-else class="product-ai-zero">0</span>
              </td>
              <td>
                <a v-if="row.total > 0" href="#reviews" @click.prevent="pick(row.verdict)">{{
                  row.total.toLocaleString()
                }}</a>
                <span v-else class="product-ai-zero">0</span>
              </td>
            </tr>
          </tbody>
        </table>
      </CavilNoticePanel>
      <CavilNoticePanel
        id="product-ai-issues"
        icon="fa-solid fa-list-check"
        title="Issues"
        :note="hasIssues ? null : 'None'"
      >
        <template #help>
          <p>
            The issues named by the AI review notes that need a closer look or recommend rejecting. A note can name
            several issues, so a package can be counted in more than one row.
          </p>
          <p>
            Lawyers resolve license changes, non-free licenses, other licenses that need a ruling, and license
            compatibility. Packagers resolve packaging fixes, a wrong or incomplete declared license or a missing
            license text.
          </p>
        </template>
        <table v-if="hasIssues" class="product-ai-table">
          <thead>
            <tr>
              <th>Issue</th>
              <th>{{ VERDICTS['needs-human-review'] }}</th>
              <th>{{ VERDICTS.reject }}</th>
            </tr>
          </thead>
          <tbody>
            <tr v-for="issue in summary.issues" :key="issue.name" :data-ai-issue="issue.name">
              <th :class="{'is-reject': SEVERE.includes(issue.name)}" v-html="issueLabel(issue)"></th>
              <td v-for="verdict in ['needs-human-review', 'reject']" :key="verdict">
                <a v-if="issue[verdict] > 0" href="#reviews" @click.prevent="pick(verdict, `issue:${issue.name}`)">{{
                  issue[verdict].toLocaleString()
                }}</a>
                <span v-else class="product-ai-zero">0</span>
              </td>
            </tr>
          </tbody>
        </table>
      </CavilNoticePanel>
    </template>
  </div>
</template>

<script>
import CavilNoticePanel from './CavilNoticePanel.vue';
import LegalLoading from './LegalLoading.vue';
import {issueLabel} from '../helpers/links.js';

const VERDICTS = {
  accept: 'Accept',
  'needs-human-review': 'Needs human review',
  reject: 'Reject',
  none: 'No AI review'
};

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
    this.SEVERE = ['license-change', 'non-free'];
  },
  computed: {
    reviewed() {
      return this.summary.verdicts.filter(row => row.verdict !== 'none').reduce((sum, row) => sum + row.total, 0);
    },
    hasIssues() {
      return this.summary.issues.some(issue => issue['needs-human-review'] + issue.reject > 0);
    }
  },
  methods: {
    issueLabel,
    pick(verdict, extra = null) {
      this.$emit('filter', [`verdict:${verdict}`, extra].filter(Boolean).join(' '));
    }
  }
};
</script>

<style scoped>
.product-ai-empty {
  color: var(--cavil-fg-muted);
  margin: 1.25rem 0;
}
.product-ai-table {
  font-size: 14px;
  width: 100%;
}
.product-ai-table th,
.product-ai-table td {
  border-top: 1px solid var(--cavil-border-muted);
  padding: 0.45rem 0.9rem;
}
.product-ai-table thead th {
  border-top: 0;
  color: var(--cavil-fg-muted);
  font-size: 12px;
  font-weight: 500;
}
.product-ai-table tbody th {
  font-weight: 500;
}
.product-ai-table td,
.product-ai-table thead th:not(:first-child) {
  font-variant-numeric: tabular-nums;
  text-align: right;
  width: 9rem;
}
.product-ai-table .is-accept {
  color: var(--cavil-success);
}
.product-ai-table .is-needs-human-review {
  color: var(--cavil-attention-deep);
}
.product-ai-table .is-reject {
  color: var(--cavil-danger);
}
.product-ai-table .is-none,
.product-ai-zero {
  color: var(--cavil-fg-subtle);
}
.product-ai-table a {
  text-decoration: none;
}
.product-ai-table a:hover {
  text-decoration: underline;
}
.product-ai-table td.is-alarm a {
  color: var(--cavil-danger);
  font-weight: 600;
}
</style>
