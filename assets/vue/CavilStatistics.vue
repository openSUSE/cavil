<template>
  <div class="stats-dashboard mt-3">
    <div class="stats-donuts">
      <donut-stat-tile
        title="Review activity"
        :total="activePackages"
        total-label="active reviews"
        center-label="reviewed"
        :center-value="reviewedPackages"
        :slices="packageActivitySlices"
      ></donut-stat-tile>
      <donut-stat-tile
        title="Review automation"
        :total="performedReviews"
        total-label="performed reviews"
        center-label="automated"
        :center-value="displayedAutomatedReviews"
        :slices="reviewAutomationSlices"
      >
        <template #actions>
          <div class="stats-scope-toggle" aria-label="Review automation scope">
            <button type="button" :class="{active: reviewScope === 'overall'}" @click="reviewScope = 'overall'">
              Overall
            </button>
            <button type="button" :class="{active: reviewScope === 'month'}" @click="reviewScope = 'month'">
              Month
            </button>
          </div>
        </template>
      </donut-stat-tile>
      <donut-stat-tile
        title="AI review notes"
        :total="aiReviews.total"
        center-label="pending"
        :center-value="aiReviews.total - aiReviews.noted"
        :slices="aiCoverageSlices"
      ></donut-stat-tile>
      <donut-stat-tile
        title="AI recommendations"
        :total="aiCoverage.open.total"
        center-label="assessed"
        :center-value="aiRecommended"
        :slices="aiRecommendationSlices"
      ></donut-stat-tile>
    </div>
    <div class="stats-numbers">
      <number-stat-tile
        v-for="tile in numberTiles"
        :key="tile.label"
        :label="tile.label"
        :value="tile.value"
      ></number-stat-tile>
    </div>
    <package-activity-tile
      subtitle="past 24 hours"
      label-mode="hourly"
      :series="importedActivity"
    ></package-activity-tile>
    <package-activity-tile
      subtitle="past week"
      label-mode="weekly"
      :series="weeklyImportedActivity"
    ></package-activity-tile>
  </div>
</template>

<script>
import DonutStatTile from './components/DonutStatTile.vue';
import NumberStatTile from './components/NumberStatTile.vue';
import PackageActivityTile from './components/PackageActivityTile.vue';
import Refresh from './mixins/refresh.js';

export default {
  name: 'CavilStatistics',
  components: {DonutStatTile, NumberStatTile, PackageActivityTile},
  mixins: [Refresh],
  data() {
    return {
      activePackages: 0,
      aiCoverage: {open: {total: 0, noted: 0}, decided: {total: 0, noted: 0}, verdicts: {}},
      automatedReviews: 0,
      embargoedPackages: 0,
      importedActivity: [],
      manualReviews: 0,
      monthlyAutomatedReviews: 0,
      monthlyManualReviews: 0,
      monthlyPerformedReviews: 0,
      openReviews: 0,
      packageComponents: 0,
      packagesInProducts: 0,
      performedReviewsOverall: 0,
      refreshDelay: 120000,
      refreshUrl: '/stats/meta',
      rejectedPackages: 0,
      reviewScope: 'overall',
      totalSnippets: 0,
      totalLicensePatterns: 0,
      unresolvedMatches: 0,
      weeklyImportedActivity: []
    };
  },
  computed: {
    aiReviews() {
      const {open, decided} = this.aiCoverage;
      return {total: open.total + decided.total, noted: open.noted + decided.noted};
    },
    aiCoverageSlices() {
      const {total, noted} = this.aiReviews;
      return [
        {label: 'without note', value: total - noted, color: 'var(--cavil-chart-3)'},
        {label: 'with note', value: noted, color: 'var(--cavil-chart-1)'}
      ];
    },
    aiRecommended() {
      const verdicts = this.aiCoverage.verdicts;
      return (verdicts.accept ?? 0) + (verdicts['needs-human-review'] ?? 0) + (verdicts.reject ?? 0);
    },
    aiRecommendationSlices() {
      const {open, verdicts} = this.aiCoverage;
      return [
        {label: 'without note', value: open.total - open.noted, color: 'var(--cavil-chart-3)'},
        {label: 'accept', value: verdicts.accept ?? 0, color: 'var(--cavil-chart-1)'},
        {label: 'needs human review', value: verdicts['needs-human-review'] ?? 0, color: 'var(--cavil-chart-7)'},
        {label: 'reject', value: verdicts.reject ?? 0, color: 'var(--cavil-chart-5)'}
      ];
    },
    packageActivitySlices() {
      return [
        {label: 'open reviews', value: this.openReviews, color: 'var(--cavil-chart-2)'},
        {label: 'rejected reviews', value: this.rejectedPackages, color: 'var(--cavil-chart-5)'}
      ];
    },
    reviewedPackages() {
      return Math.max(this.activePackages - this.openReviews, 0);
    },
    performedReviews() {
      if (this.reviewScope === 'month') return this.monthlyPerformedReviews;

      return this.performedReviewsOverall;
    },
    displayedManualReviews() {
      return this.reviewScope === 'month' ? this.monthlyManualReviews : this.manualReviews;
    },
    displayedAutomatedReviews() {
      return this.reviewScope === 'month' ? this.monthlyAutomatedReviews : this.automatedReviews;
    },
    reviewAutomationSlices() {
      return [
        {label: 'manual reviews', value: this.displayedManualReviews, color: 'var(--cavil-chart-6)'},
        {label: 'automated reviews', value: this.displayedAutomatedReviews, color: 'var(--cavil-chart-1)'}
      ];
    },
    numberTiles() {
      return [
        {label: 'Product Reviews', value: this.packagesInProducts},
        {label: 'Embargoed Reviews', value: this.embargoedPackages},
        {label: 'Subcomponents', value: this.packageComponents},
        {label: 'Unresolved Matches', value: this.unresolvedMatches},
        {label: 'Snippets', value: this.totalSnippets},
        {label: 'License Patterns', value: this.totalLicensePatterns}
      ];
    }
  },
  methods: {
    refreshData(data) {
      this.activePackages = data.active_packages;
      this.aiCoverage = data.ai_review_coverage;
      this.automatedReviews = data.automated_reviews;
      this.embargoedPackages = data.embargoed_packages;
      this.importedActivity = data.imported_activity;
      this.openReviews = data.open_reviews;
      this.manualReviews = data.manual_reviews;
      this.monthlyAutomatedReviews = data.monthly_automated_reviews;
      this.monthlyManualReviews = data.monthly_manual_reviews;
      this.monthlyPerformedReviews = data.monthly_performed_reviews;
      this.packageComponents = data.package_components;
      this.packagesInProducts = data.packages_in_products;
      this.performedReviewsOverall = data.performed_reviews;
      this.rejectedPackages = data.rejected_packages;
      this.totalSnippets = data.total_snippets;
      this.totalLicensePatterns = data.total_license_patterns;
      this.unresolvedMatches = data.unresolved_matches;
      this.weeklyImportedActivity = data.weekly_imported_activity;
    }
  }
};
</script>

<style>
.stats-dashboard,
.stats-donuts,
.stats-numbers {
  display: grid;
  gap: 1rem;
}

.stats-dashboard {
  grid-template-columns: auto minmax(0, 1fr);
}

.stats-donuts {
  grid-template-columns: repeat(2, minmax(0, 360px));
}

.stats-numbers {
  grid-auto-rows: 1fr;
  grid-template-columns: repeat(2, minmax(0, 1fr));
}

@media (max-width: 991.98px) {
  .stats-dashboard {
    grid-template-columns: repeat(2, minmax(0, 1fr));
  }

  .stats-donuts,
  .stats-numbers {
    grid-column: 1 / -1;
  }

  .stats-numbers {
    grid-template-columns: repeat(3, minmax(0, 1fr));
  }
}

@media (max-width: 767.98px) {
  .stats-dashboard,
  .stats-donuts {
    grid-template-columns: minmax(0, 1fr);
  }
}

@media (max-width: 575.98px) {
  .stats-numbers {
    grid-template-columns: repeat(2, minmax(0, 1fr));
  }
}

.stats-scope-toggle {
  align-self: flex-start;
  background: var(--cavil-canvas-subtle);
  border: 1px solid var(--cavil-border);
  border-radius: 6px;
  display: inline-flex;
  margin-top: 0.65rem;
  padding: 2px;
  width: max-content;
}

.stats-scope-toggle button {
  background: transparent;
  border: 0;
  border-radius: 4px;
  color: var(--cavil-fg-muted);
  font-size: 0.75rem;
  font-weight: 600;
  line-height: 1.25;
  padding: 0.3rem 0.55rem;
}

.stats-scope-toggle button.active {
  background: var(--cavil-canvas);
  box-shadow: 0 1px 2px rgba(var(--cavil-shadow-rgb), 0.08);
  color: var(--cavil-fg-emphasis);
}
</style>
