<template>
  <CavilListLayout
    :current-page="currentPage"
    :end="end"
    :filter="filter"
    filter-aria-label="Recent review filters"
    filter-input-id="recent-reviews-filter-input"
    filter-label="Filter reviews"
    filter-placeholder="Filter reviews (try tag=CVE)"
    plural="recent reviews"
    singular="recent review"
    :start="start"
    :total="total"
    :total-pages="totalPages"
    @filter-submit="reload"
    @goto-page="gotoPage"
    @update:filter="filter = $event"
  >
    <template #controls>
      <button
        id="cavil-pkg-by-user"
        @click="toggleFilter('byUser')"
        :aria-pressed="params.byUser.toString()"
        :class="{'is-active': params.byUser}"
        type="button"
        class="cavil-list-toggle"
      >
        <i v-if="params.byUser" class="fa-solid fa-check" aria-hidden="true"></i>
        Reviewed by user
      </button>
      <button
        id="cavil-pkg-ai-assisted"
        @click="toggleFilter('aiAssisted')"
        :aria-pressed="params.aiAssisted.toString()"
        :class="{'is-active': params.aiAssisted}"
        type="button"
        class="cavil-list-toggle"
      >
        <i v-if="params.aiAssisted" class="fa-solid fa-check" aria-hidden="true"></i>
        Reviewed with AI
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

    <table class="cavil-list-table cavil-review-docket-table table">
      <thead>
        <tr>
          <th class="priority">Priority</th>
          <th class="link">Link</th>
          <th class="imported">Imported</th>
          <th class="reviewed">Reviewed</th>
          <th class="package">Name</th>
          <th class="state">State</th>
          <th class="result">Comment</th>
          <th class="login">Reviewing User</th>
          <th class="report">Report</th>
        </tr>
      </thead>
      <tbody v-if="reviews === null">
        <tr>
          <td id="all-done" colspan="9" class="cavil-list-state">
            <LegalLoading message="Loading review docket..." size="small" />
          </td>
        </tr>
      </tbody>
      <tbody v-else-if="reviews.length > 0">
        <tr v-for="review in reviews" :key="review.id">
          <td class="cavil-list-priority"><PriorityBadge :priority.sync="review.priority" /></td>
          <td class="cavil-list-link">
            <div class="cavil-list-link-inner">
              <ExternalLink :link="review.externalLink" />
              <CveBadge :tags="review.tags" @filter="applyFilter" />
            </div>
          </td>
          <td class="relative-time cavil-list-time">{{ review.imported }}</td>
          <td class="relative-time cavil-list-time">{{ review.reviewed }}</td>
          <td class="cavil-list-package" v-html="review.package"></td>
          <td v-html="review.state"></td>
          <td class="cavil-list-comment">
            <!-- Review comments are plain text, they must not be interpolated as HTML -->
            <div class="cavil-list-comment-body">{{ review.result }}</div>
          </td>
          <td v-html="review.login"></td>
          <td class="cavil-list-report" v-html="review.report"></td>
        </tr>
      </tbody>
      <tbody v-else>
        <tr>
          <td id="all-done" colspan="9" class="cavil-list-empty-cell">
            <EmptyState message="No recent reviews found." />
          </td>
        </tr>
      </tbody>
    </table>
  </CavilListLayout>
</template>

<script>
import CavilListLayout from './components/CavilListLayout.vue';
import CveBadge from './components/CveBadge.vue';
import EmptyState from './components/EmptyState.vue';
import ExternalLink from './components/ExternalLink.vue';
import LegalLoading from './components/LegalLoading.vue';
import PriorityBadge from './components/PriorityBadge.vue';
import dayjs from './helpers/dayjs.js';
import {packageLink, reportLink, setupPopoverDelayed} from './helpers/links.js';
import {genParamWatchers, getParams} from './helpers/params.js';
import Pagination from './mixins/pagination.js';

export default {
  name: 'RecentReviews',
  mixins: [Pagination],
  pageRows: 'reviews',
  components: {CavilListLayout, CveBadge, EmptyState, ExternalLink, LegalLoading, PriorityBadge},
  data() {
    const params = getParams({
      limit: 10,
      offset: 0,
      byUser: false,
      aiAssisted: false,
      unresolvedMatches: false,
      filter: ''
    });

    return {
      params,
      reviews: null,
      refreshUrl: '/pagination/reviews/recent',
      filter: params.filter
    };
  },
  methods: {
    refreshPage(data) {
      const reviews = [];
      for (const review of data.page) {
        const login = [];
        if (review.login) {
          login.push(review.login);
          if (review.ai_assisted) login.push('<i class="fa-solid fa-robot"></i>');
        }

        reviews.push({
          externalLink: review.external_link_data ?? review.external_link,
          imported: review.imported_epoch ? dayjs.unix(review.imported_epoch).fromNow() : '',
          reviewed: dayjs.unix(review.reviewed_epoch).fromNow(),
          package: packageLink(review),
          priority: review.priority,
          report: reportLink(review),
          login: login.join(' '),
          result: review.result,
          state: review.state,
          tags: review.tags
        });
      }
      this.reviews = reviews;
      setupPopoverDelayed();
    }
  },
  watch: {
    ...genParamWatchers('byUser', 'aiAssisted', 'unresolvedMatches')
  }
};
</script>
