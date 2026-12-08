<template>
  <div>
    <div class="row mt-3">
      <cavil-notice-panel intro class="col-12">
        These are the most recently added license patterns and some metrics for how well they are performing. The
        metrics are most useful after a full database reindexing. License patterns without any matches are highlighted
        in red.
      </cavil-notice-panel>
    </div>
    <div class="row g-4">
      <div class="col-9">
        <form>
          <div class="row g-4">
            <div class="col-lg-2">
              <div class="form-floating">
                <select v-model="params.timeframe" @change="refreshPage()" class="form-control cavil-pattern-timeframe">
                  <option value="any">Any</option>
                  <option value="year">1 year</option>
                  <option value="month">1 month</option>
                  <option value="week">1 week</option>
                  <option value="day">1 day</option>
                  <option value="hour">1 hour</option>
                </select>
                <label class="form-label">Timeframe</label>
              </div>
            </div>
            <div class="col-lg-3">
              <div class="form-check">
                <input
                  v-model="params.hasContributor"
                  @change="refreshPage()"
                  type="checkbox"
                  class="form-check-input"
                  id="pattern-has-contributor"
                />
                <label class="form-check-label" for="snippet-not-legal">Has contributor</label>
              </div>
            </div>
          </div>
        </form>
      </div>
      <div class="col-3">
        <p v-if="patterns === null" class="text-end"><LegalLoading message="Loading patterns" size="small" /></p>
      </div>
    </div>
    <div v-if="patterns !== null && patterns.length > 0">
      <div v-for="pattern in patterns" :key="pattern.id" class="row recent-pattern-container">
        <div class="col-12 recent-pattern-file-container">
          <div class="recent-pattern-header">
            <div class="recent-pattern-title">
              <b>{{ pattern.license }}</b>
              <span class="cavil-meta-badges recent-pattern-meta-badges">
                <span class="cavil-meta-badge cavil-meta-badge-muted">Risk {{ pattern.risk }}</span>
              </span>
            </div>
            <div v-if="hasAdminRole === true" class="recent-pattern-actions">
              <a class="cavil-icon-action" :href="pattern.editUrl" title="Edit pattern" aria-label="Edit pattern">
                <i class="fa-solid fa-pen-to-square"></i>
              </a>
            </div>
          </div>
          <div class="recent-pattern-source">
            <table class="pattern">
              <tbody>
                <tr v-for="line in pattern.lines" :key="line.num" :class="getClassForPattern(pattern)">
                  <td class="linenumber">{{ line.num }}</td>
                  <td class="code">{{ line.text }}</td>
                </tr>
              </tbody>
            </table>
          </div>
          <div class="recent-pattern-footer">
            <a :href="pattern.searchUrl" target="_blank">
              <b>{{ pattern.matches }}</b> matches in <b>{{ pattern.packages }}</b> packages</a
            >
            <span class="float-end">
              <span>Created {{ pattern.created }}</span>
              <span v-if="pattern.owner_login"
                >, by <b>{{ pattern.owner_login }}</b></span
              >
              <span v-if="pattern.contributor_login"
                >, contributed by <b>{{ pattern.contributor_login }}</b></span
              >
            </span>
          </div>
        </div>
      </div>
      <div v-if="loadingMore" class="text-center text-muted my-3">
        <LegalLoading message="Loading more patterns" size="small" />
      </div>
      <BackToTop />
    </div>
  </div>
</template>

<script>
import BackToTop from './components/BackToTop.vue';
import CavilNoticePanel from './components/CavilNoticePanel.vue';
import LegalLoading from './components/LegalLoading.vue';
import dayjs from './helpers/dayjs.js';
import {genParamWatchers, getParams} from './helpers/params.js';
import UserAgent from '@mojojs/user-agent';

export default {
  name: 'RecentPatterns',
  components: {BackToTop, CavilNoticePanel, LegalLoading},
  data() {
    const params = getParams({
      hasContributor: false,
      timeframe: 'any'
    });

    return {
      params: {...params, before: 0},
      patterns: null,
      patternUrl: '/licenses/recent/meta',
      hasMore: false,
      loadingMore: false
    };
  },
  mounted() {
    window.addEventListener('scroll', this.handleScroll);
    this.getPatterns();
  },
  beforeDestroy() {
    window.removeEventListener('scroll', this.handleScroll);
  },
  methods: {
    getClassForPattern(pattern) {
      return {
        'pattern-without-matches': pattern.matches === 0,
        'pattern-with-matches': pattern.matches > 0
      };
    },
    async getPatterns() {
      const query = this.params;
      const ua = new UserAgent({baseURL: window.location.href});
      const res = await ua.get(this.patternUrl, {query});
      const data = await res.json();

      const patterns = data.patterns;
      this.hasMore = data.hasMore === true;

      for (const pattern of patterns) {
        pattern.editUrl = `/licenses/edit_pattern/${pattern.id}`;
        pattern.searchUrl = `/search?pattern=${pattern.id}`;
        let num = 1;
        const lines = [];
        for (const line of pattern.pattern.split('\n')) {
          lines.push({num: num++, text: line});
        }
        pattern.lines = lines;
        pattern.created = dayjs.unix(pattern.created_epoch).fromNow();
        query.before = pattern.id;
      }

      if (this.patterns === null) this.patterns = [];
      this.patterns.push(...patterns);
    },
    handleScroll() {
      if (window.innerHeight + Math.ceil(window.scrollY) >= document.documentElement.scrollHeight) {
        this.loadMore();
      }
    },
    async loadMore() {
      if (this.loadingMore) return;
      if (!this.hasMore) return;
      this.loadingMore = true;
      try {
        await this.getPatterns();
      } finally {
        this.loadingMore = false;
      }
    },
    refreshPage() {
      this.hasMore = false;
      this.patterns = null;
      this.params.before = 0;
      this.getPatterns();
    }
  },
  watch: {...genParamWatchers('hasContributor', 'timeframe')}
};
</script>

<style scoped>
.recent-pattern-container {
  margin-bottom: 4rem;
  margin-top: 1rem;
}
.recent-pattern-header {
  align-items: center;
  background-color: var(--cavil-canvas-subtle);
  border-bottom: 1px solid var(--cavil-border);
  display: flex;
  font-size: 13px;
  gap: 0.75rem;
  justify-content: space-between;
  line-height: 20px;
  padding: 10px;
}
.recent-pattern-title {
  align-items: center;
  display: flex;
  flex-wrap: wrap;
  gap: 0.4rem;
  min-width: 0;
}
.recent-pattern-meta-badges {
  margin-left: 0.25rem;
}
.recent-pattern-actions {
  align-items: center;
  display: flex;
  flex: 0 0 auto;
  gap: 0.4rem;
}
.recent-pattern-header a,
.recent-pattern-footer a,
.recent-pattern-file a {
  color: var(--cavil-fg-body);
  text-decoration: none;
}
.recent-pattern-footer a:hover,
.recent-pattern-file a:hover {
  text-decoration: underline;
}
.recent-pattern-file-container {
  border: 1px solid var(--cavil-border);
  border-radius: 6px;
  overflow: hidden;
  padding: 0;
}
.recent-pattern-footer {
  background-color: var(--cavil-canvas-subtle);
  border-top: 1px solid var(--cavil-border);
  font-size: 13px;
  line-height: 20px;
  padding: 10px;
}
.recent-pattern-source {
  background: var(--cavil-canvas);
  overflow: auto;
}
.recent-pattern-source td.linenumber,
.recent-pattern-source td.code {
  font-family: monospace;
  padding: 0;
  margin: 0;
  font-size: 12px;
  line-height: 20px;
  color: var(--cavil-linenumber);
  border: 0 !important;
}
.recent-pattern-source td.code {
  padding-left: 0.75rem;
  padding-right: 0.75rem;
  color: var(--cavil-fg-code);
  margin-left: 0.5em;
  white-space: -moz-pre-wrap;
  white-space: -o-pre-wrap;
  white-space: pre-wrap;
  word-wrap: break-word;
  word-break: break-all;
}
.recent-pattern-source td.linenumber {
  border-right: 1px solid var(--cavil-border-faint);
  padding: 0 0.5em;
  margin-right: 0.5em;
  text-align: right;
  width: 1%;
  min-width: 25px;
  color: var(--cavil-linenumber);
  user-select: none;
}
.pattern-with-matches {
  background-color: var(--cavil-canvas);
}
.pattern-without-matches {
  background-color: var(--cavil-danger-bg);
}
</style>
