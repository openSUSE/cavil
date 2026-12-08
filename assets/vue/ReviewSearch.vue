<template>
  <CavilListLayout
    :current-page="currentPage"
    :end="end"
    :filter="filter"
    count-icon="fa-solid fa-magnifying-glass"
    filter-aria-label="Search result filters"
    filter-input-id="review-search-filter-input"
    filter-label="Filter search results"
    filter-placeholder="Filter search results"
    page-title="Search Results"
    plural="search results"
    singular="search result"
    :start="start"
    :total="total"
    :total-pages="totalPages"
    @filter-submit="reload"
    @goto-page="gotoPage"
    @update:filter="filter = $event"
  >
    <template #page-header>
      <p v-if="family !== null && !lookup" class="cavil-search-family">
        Includes other versions from the <strong>{{ family }}</strong> package family, which share decisions and notes.
      </p>
    </template>

    <template #controls>
      <button
        v-if="!lookup"
        id="cavil-search-not-obsolete"
        @click="toggleFilter('notObsolete')"
        :aria-pressed="params.notObsolete.toString()"
        :class="{'is-active': params.notObsolete}"
        type="button"
        class="cavil-list-toggle"
      >
        <i v-if="params.notObsolete" class="fa-solid fa-check" aria-hidden="true"></i>
        Not obsolete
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
          <th class="imported">Imported</th>
          <th class="state">State</th>
          <th class="comment">Comment</th>
          <th class="user">Reviewing User</th>
          <th class="created">Name</th>
          <th class="ids">Ids</th>
          <th class="report">Report</th>
        </tr>
      </thead>
      <tbody v-if="reviews === null">
        <tr>
          <td id="all-done" colspan="7" class="cavil-list-state">
            <LegalLoading message="Searching review docket..." size="small" />
          </td>
        </tr>
      </tbody>
      <tbody v-else-if="reviews.length > 0">
        <tr v-for="review in reviews" :key="review.id">
          <td class="relative-time cavil-list-time">{{ review.imported }}</td>
          <td>
            <span v-html="review.state"></span>
            <span v-if="review.obsolete" class="cavil-search-obsolete"> · obsolete</span>
          </td>
          <td class="cavil-list-comment">
            <!-- Review comments are plain text, they must not be interpolated as HTML -->
            <div class="cavil-list-comment-body">{{ review.comment }}</div>
          </td>
          <td v-html="review.user"></td>
          <td class="cavil-list-package"><PackageName :name="review.package" :family="review.family" /></td>
          <td class="cavil-list-link">
            <div class="cavil-list-link-inner">
              <span :class="['cavil-list-token', {'is-matched': review.idMatched}]">cavil#{{ review.id }}</span>
              <span
                v-for="link in review.links"
                :key="link.text"
                :class="['cavil-search-link', {'is-closed': !link.active, 'is-matched': link.matched}]"
                :title="link.active ? null : 'Closed'"
              >
                <ExternalLink :link="link" />
              </span>
            </div>
          </td>
          <td class="cavil-list-report" v-html="review.report"></td>
        </tr>
      </tbody>
      <tbody v-else>
        <tr>
          <td id="all-done" colspan="7" class="cavil-list-empty-cell">
            <EmptyState message="No reviews found." />
          </td>
        </tr>
      </tbody>
    </table>
  </CavilListLayout>
</template>

<script>
import CavilListLayout from './components/CavilListLayout.vue';
import EmptyState from './components/EmptyState.vue';
import ExternalLink from './components/ExternalLink.vue';
import LegalLoading from './components/LegalLoading.vue';
import PackageName from './components/PackageName.vue';
import dayjs from './helpers/dayjs.js';
import {reportLink, setupPopoverDelayed} from './helpers/links.js';
import {genParamWatchers, getParams} from './helpers/params.js';
import Pagination from './mixins/pagination.js';

export default {
  name: 'ReviewSearch',
  mixins: [Pagination],
  pageRows: 'reviews',
  components: {CavilListLayout, EmptyState, ExternalLink, LegalLoading, PackageName},
  data() {
    const params = getParams({
      limit: 10,
      offset: 0,
      notObsolete: true,
      filter: ''
    });

    return {
      params,
      family: null,
      lookup: false,
      reviews: null,
      refreshUrl: `/pagination/search/${encodeURIComponent(this.currentPackage)}`,
      filter: params.filter
    };
  },
  methods: {
    refreshPage(data) {
      this.family = data.family ?? null;
      this.lookup = data.lookup !== null;

      const number = data.lookup ?? '';
      const reviews = [];
      for (const review of data.page) {
        reviews.push({
          id: review.id,
          idMatched: number !== '' && String(review.id) === number,
          links: review.links.map(link => ({
            ...link,
            target: undefined,
            matched: number !== '' && new RegExp(`[#!]${number}$`).test(link.text)
          })),
          obsolete: review.obsolete,
          comment: review.comment,
          imported: review.imported_epoch ? dayjs.unix(review.imported_epoch).fromNow() : '',
          family: review.family,
          package: review.package,
          report: reportLink(review),
          state: review.state,
          user: review.user
        });
      }
      this.reviews = reviews;
      setupPopoverDelayed();
    }
  },
  watch: {
    ...genParamWatchers('notObsolete')
  }
};
</script>

<style>
.cavil-search-family {
  margin-bottom: 1rem;
  color: var(--cavil-fg-muted);
  font-size: 0.8125rem;
}
/* Long Gitea links wrap instead of ellipsizing like in the review lists, the number at the end is what was searched */
.cavil-search-link {
  max-width: 100%;
  min-width: 0;
}
.cavil-search-link .cavil-external-link-target {
  line-height: 1.25;
  overflow-wrap: anywhere;
  white-space: normal;
}
.cavil-search-obsolete,
.cavil-search-link.is-closed {
  opacity: 0.6;
}
.cavil-list-token.is-matched,
.cavil-search-link.is-matched .cavil-external-link-text {
  color: var(--cavil-fg);
  font-weight: 600;
}
</style>
