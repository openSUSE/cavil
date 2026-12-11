<template>
  <CavilListLayout
    :current-page="currentPage"
    :end="end"
    :filter="filter"
    count-icon="fa-solid fa-box-open"
    filter-aria-label="Package review filters"
    filter-input-id="product-reviews-filter-input"
    filter-label="Filter reviews"
    filter-placeholder="Filter reviews"
    :list-hidden="activeTab !== 'reviews'"
    :page-title="currentProduct"
    plural="packages"
    singular="package"
    :start="start"
    :total="total"
    :total-pages="totalPages"
    @filter-submit="reload"
    @goto-page="gotoPage"
    @update:filter="filter = $event"
  >
    <template #toolbar>
      <div v-if="canCurate && isCodestream" class="cavil-curate">
        <div class="cavil-list-filter-box cavil-curate-box">
          <i class="fa-solid fa-box" aria-hidden="true"></i>
          <input
            id="cavil-product-annotation"
            v-model="annotationDraft"
            @input="annotationSaved = false"
            @keyup.enter="saveAnnotation"
            type="text"
            class="form-control"
            aria-label="Product"
            placeholder="e.g. Multi-Linux Manager"
          />
        </div>
        <label class="cavil-list-control">
          <span>Priority</span>
          <select
            id="cavil-product-priority"
            v-model="priorityDraft"
            @change="annotationSaved = false"
            class="form-select"
          >
            <option value="">Default</option>
            <option v-for="p in 8" :key="p" :value="String(p)">{{ p }}</option>
          </select>
        </label>
        <button
          id="cavil-save-annotation"
          @click="saveAnnotation"
          :disabled="
            savingAnnotation || (annotationDraft === annotationSavedValue && priorityDraft === prioritySavedValue)
          "
          type="button"
          class="cavil-list-toggle"
        >
          <i v-if="annotationSaved" class="fa-solid fa-check" aria-hidden="true"></i>
          Save
        </button>
      </div>
    </template>

    <template #page-header>
      <details v-if="canCurate && members.length > 0" class="cavil-codestreams">
        <summary>{{ members.length }} {{ members.length === 1 ? 'codestream' : 'codestreams' }}</summary>
        <ul>
          <li v-for="name in members" :key="name">
            <a :href="codestreamUrl(name)">{{ name }}</a>
          </li>
        </ul>
      </details>
      <div class="report-tabs" role="tablist">
        <button
          v-for="(tab, i) in TABS"
          :key="tab[0]"
          type="button"
          class="report-tab"
          :class="{active: activeTab === tab[0]}"
          role="tab"
          :aria-selected="activeTab === tab[0]"
          :data-tab="tab[0]"
          :title="`${tab[2]} (${i + 1})`"
          @click="setActiveTab(tab[0])"
        >
          <i :class="tab[1]"></i> {{ tab[2] }}
          <span v-if="tab[0] === 'insights' && rejectCount > 0" class="report-tab-badge" data-reject-count>{{
            rejectCount.toLocaleString()
          }}</span>
        </button>
      </div>
      <ProductAiSummary v-if="activeTab === 'insights'" :summary="summary" @filter="showFiltered" />
    </template>

    <template #filter-help><ReviewFilterHelp :issues="reviewIssues" product /></template>

    <template #controls>
      <button
        id="cavil-pkg-annotated"
        @click="toggleFilter('annotated')"
        :aria-pressed="params.annotated.toString()"
        :class="{'is-active': params.annotated}"
        type="button"
        class="cavil-list-toggle"
      >
        <i v-if="params.annotated" class="fa-solid fa-check" aria-hidden="true"></i>
        Annotated
      </button>
      <button
        id="cavil-pkg-attention"
        @click="toggleFilter('attention')"
        :aria-pressed="params.attention.toString()"
        :class="{'is-active': params.attention}"
        type="button"
        class="cavil-list-toggle"
      >
        <i v-if="params.attention" class="fa-solid fa-check" aria-hidden="true"></i>
        Needs attention
      </button>
      <button
        id="cavil-pkg-unresolved-matches"
        @click="toggleFilter('unresolvedMatches')"
        :aria-pressed="params.unresolvedMatches.toString()"
        :class="{'is-active': params.unresolvedMatches}"
        type="button"
        class="cavil-list-toggle"
      >
        <i v-if="params.unresolvedMatches" class="fa-solid fa-check" aria-hidden="true"></i>
        Unresolved matches
      </button>
      <button
        id="cavil-pkg-patent"
        @click="toggleFilter('patent')"
        :aria-pressed="params.patent.toString()"
        :class="{'is-active': params.patent}"
        type="button"
        class="cavil-list-toggle"
      >
        <i v-if="params.patent" class="fa-solid fa-check" aria-hidden="true"></i>
        Patent
      </button>
      <button
        id="cavil-pkg-trademark"
        @click="toggleFilter('trademark')"
        :aria-pressed="params.trademark.toString()"
        :class="{'is-active': params.trademark}"
        type="button"
        class="cavil-list-toggle"
      >
        <i v-if="params.trademark" class="fa-solid fa-check" aria-hidden="true"></i>
        Trademark
      </button>
      <button
        id="cavil-pkg-cla"
        @click="toggleFilter('cla')"
        :aria-pressed="params.cla.toString()"
        :class="{'is-active': params.cla}"
        type="button"
        class="cavil-list-toggle"
      >
        <i v-if="params.cla" class="fa-solid fa-check" aria-hidden="true"></i>
        CLA
      </button>
      <button
        id="cavil-pkg-eula"
        @click="toggleFilter('eula')"
        :aria-pressed="params.eula.toString()"
        :class="{'is-active': params.eula}"
        type="button"
        class="cavil-list-toggle"
      >
        <i v-if="params.eula" class="fa-solid fa-check" aria-hidden="true"></i>
        EULA
      </button>
      <button
        id="cavil-pkg-export-restricted"
        @click="toggleFilter('exportRestricted')"
        :aria-pressed="params.exportRestricted.toString()"
        :class="{'is-active': params.exportRestricted}"
        type="button"
        class="cavil-list-toggle"
      >
        <i v-if="params.exportRestricted" class="fa-solid fa-check" aria-hidden="true"></i>
        Export restricted
      </button>
    </template>

    <template #per-page>
      <label class="cavil-list-control">
        <span>Per page</span>
        <select v-model="params.limit" @change="gotoPage(1)" class="form-select">
          <option>10</option>
          <option>25</option>
          <option>50</option>
          <option>100</option>
        </select>
      </label>
    </template>

    <table class="cavil-list-table table">
      <thead>
        <tr>
          <th class="package">Name</th>
          <th class="state">State</th>
          <th class="report">Report</th>
        </tr>
      </thead>
      <tbody v-if="reviews === null">
        <tr>
          <td id="all-done" colspan="3" class="cavil-list-state">
            <LegalLoading message="Loading review docket..." size="small" />
          </td>
        </tr>
      </tbody>
      <tbody v-else-if="reviews.length > 0">
        <tr v-for="review in reviews" :key="review.id">
          <td class="cavil-list-package" v-html="review.package"></td>
          <td v-html="review.state"></td>
          <td class="cavil-list-report" v-html="review.report"></td>
        </tr>
      </tbody>
      <tbody v-else>
        <tr>
          <td id="all-done" colspan="3" class="cavil-list-empty-cell">
            <EmptyState message="No package reviews found." />
          </td>
        </tr>
      </tbody>
    </table>
  </CavilListLayout>
</template>

<script>
import CavilListLayout from './components/CavilListLayout.vue';
import EmptyState from './components/EmptyState.vue';
import LegalLoading from './components/LegalLoading.vue';
import ProductAiSummary from './components/ProductAiSummary.vue';
import ReviewFilterHelp from './components/ReviewFilterHelp.vue';
import {packageLink, reportLink, setupPopoverDelayed} from './helpers/links.js';
import {genParamWatchers, getParams} from './helpers/params.js';
import Pagination from './mixins/pagination.js';
import UserAgent from '@mojojs/user-agent';

const TOGGLES = [
  'annotated',
  'attention',
  'unresolvedMatches',
  'patent',
  'trademark',
  'exportRestricted',
  'cla',
  'eula'
];

export default {
  name: 'ProductReviews',
  mixins: [Pagination],
  pageRows: 'reviews',
  components: {CavilListLayout, EmptyState, LegalLoading, ProductAiSummary, ReviewFilterHelp},
  data() {
    const params = getParams({
      limit: 10,
      offset: 0,
      annotated: false,
      attention: false,
      unresolvedMatches: false,
      patent: false,
      trademark: false,
      exportRestricted: false,
      cla: false,
      eula: false,
      filter: ''
    });

    return {
      params,
      reviews: null,
      activeTab: window.location.hash === '#insights' ? 'insights' : 'reviews',
      summary: null,
      refreshUrl: `/pagination/products/${this.currentProduct}`,
      filter: params.filter,
      annotationDraft: this.annotation,
      annotationSavedValue: this.annotation,
      annotationSaved: false,
      savingAnnotation: false,
      priorityDraft: this.priority,
      prioritySavedValue: this.priority
    };
  },
  computed: {
    rejectCount() {
      return this.summary?.verdicts?.find(row => row.verdict === 'reject')?.total ?? 0;
    }
  },
  created() {
    this.TABS = [
      ['reviews', 'fa-solid fa-box-open', 'Reviews'],
      ['insights', 'fa-solid fa-chart-simple', 'Insights']
    ];
  },
  async mounted() {
    window.addEventListener('keydown', this.handleKeydown);
    const ua = new UserAgent({baseURL: window.location.href});
    const res = await ua
      .get(`/pagination/products/summary/${encodeURIComponent(this.currentProduct)}`)
      .catch(() => null);
    this.summary = res?.isSuccess ? await res.json() : {error: true};
  },
  unmounted() {
    window.removeEventListener('keydown', this.handleKeydown);
  },
  methods: {
    setActiveTab(tab) {
      this.activeTab = tab;
      history.replaceState(
        null,
        '',
        tab === 'reviews' ? window.location.pathname + window.location.search : '#insights'
      );
    },
    showFiltered(filter) {
      for (const name of TOGGLES) this.params[name] = false;
      this.params.offset = 0;
      this.setActiveTab('reviews');
      this.applyFilter(filter);
    },
    handleKeydown(event) {
      if (event.ctrlKey || event.metaKey || event.altKey) return;
      const t = event.target;
      if (t && (t.isContentEditable || ['INPUT', 'TEXTAREA', 'SELECT'].includes(t.tagName))) return;
      if (document.querySelector('.modal.show')) return;
      const tab = this.TABS[Number(event.key) - 1];
      if (!tab) return;
      event.preventDefault();
      this.setActiveTab(tab[0]);
    },
    refreshPage(data) {
      const reviews = [];
      for (const review of data.page) {
        reviews.push({
          package: packageLink(review),
          report: reportLink(review),
          state: review.state
        });
      }
      this.reviews = reviews;
      setupPopoverDelayed();
    },
    codestreamUrl(name) {
      return `/products/${encodeURIComponent(name)}`;
    },
    // Curator-only: roll this codestream up to a human product name (or clear it when left empty)
    async saveAnnotation() {
      this.savingAnnotation = true;
      const ua = new UserAgent({baseURL: window.location.href});
      await ua.post(`/products/${encodeURIComponent(this.currentProduct)}/annotation`, {
        form: {product: this.annotationDraft, priority: this.priorityDraft},
        query: {_method: 'PUT'}
      });
      this.annotationSavedValue = this.annotationDraft;
      this.prioritySavedValue = this.priorityDraft;
      this.annotationSaved = true;
      this.savingAnnotation = false;
    }
  },
  watch: {
    ...genParamWatchers(...TOGGLES)
  }
};
</script>

<style scoped>
.cavil-curate {
  display: flex;
  align-items: center;
  gap: 0.5rem;
  flex: 1 1 20rem;
}
.cavil-curate-box {
  flex: 1 1 auto;
}
.cavil-curate-box input {
  width: 100%;
}
.cavil-curate .cavil-list-toggle:disabled {
  cursor: default;
  opacity: 0.55;
}
.cavil-codestreams {
  margin-bottom: 1rem;
  font-size: 0.8125rem;
}
.cavil-codestreams > summary {
  color: var(--cavil-fg-muted);
  cursor: pointer;
}
.cavil-codestreams ul {
  margin: 0.4rem 0 0;
  padding-left: 1.1rem;
  list-style: none;
}
.cavil-codestreams li {
  margin: 0.1rem 0;
}
.cavil-codestreams a {
  font-family: var(--bs-font-monospace, monospace);
  color: var(--cavil-fg-muted);
  text-decoration: none;
}
.cavil-codestreams a:hover {
  color: var(--cavil-accent);
  text-decoration: underline;
}
</style>
