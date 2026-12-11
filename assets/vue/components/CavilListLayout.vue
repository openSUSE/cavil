<template>
  <div class="cavil-list-page mt-3">
    <header v-if="pageTitle" class="cavil-list-page-heading">
      <h2>{{ pageTitle }}</h2>
    </header>

    <slot name="page-header"></slot>

    <section v-show="!listHidden" class="cavil-list-toolbar" :aria-label="filterAriaLabel">
      <form id="cavil-pkg-filter" class="cavil-list-filter" @submit.prevent="$emit('filter-submit')">
        <label :for="filterInputId">{{ filterLabel }}</label>
        <div class="cavil-list-filter-box" :class="{'has-help': $slots['filter-help']}">
          <i class="fa-solid fa-magnifying-glass" aria-hidden="true"></i>
          <input
            :id="filterInputId"
            :value="filter"
            type="search"
            class="form-control"
            :placeholder="filterPlaceholder"
            autocomplete="off"
            autocapitalize="none"
            spellcheck="false"
            @input="$emit('update:filter', $event.target.value)"
          />
          <button
            v-if="$slots['filter-help']"
            type="button"
            class="cavil-list-filter-help"
            :aria-label="`Help: ${filterLabel}`"
            title="What can I filter by?"
            data-filter-help
            @click="$refs.filterHelp.open()"
          >
            <i class="fa-regular fa-circle-question" aria-hidden="true"></i>
          </button>
        </div>
        <HelpDialog v-if="$slots['filter-help']" ref="filterHelp" :title="filterLabel"
          ><slot name="filter-help"></slot
        ></HelpDialog>
      </form>
      <slot name="toolbar"></slot>
    </section>

    <section v-show="!listHidden" class="cavil-list-panel" aria-live="polite">
      <div class="cavil-list-header">
        <div class="cavil-list-title">
          <i :class="countIcon" aria-hidden="true"></i>
          <strong>{{ total.toLocaleString() }}</strong>
          <span>{{ total === 1 ? singular : plural }}</span>
        </div>
        <div class="cavil-list-actions">
          <div class="cavil-list-controls">
            <slot name="controls"></slot>
          </div>
          <div class="cavil-list-per-page">
            <slot name="per-page"></slot>
          </div>
        </div>
      </div>
      <div class="cavil-list-table-wrap">
        <slot></slot>
      </div>
    </section>

    <footer v-show="!listHidden" class="cavil-list-footer">
      <div id="cavil-pagination">
        <PaginationLinks
          :end="end"
          :start="start"
          :total="total"
          :current-page="currentPage"
          :total-pages="totalPages"
          @goto-page="$emit('goto-page', $event)"
        />
      </div>
    </footer>
  </div>
</template>

<script>
import HelpDialog from './HelpDialog.vue';
import PaginationLinks from './PaginationLinks.vue';

export default {
  name: 'CavilListLayout',
  components: {HelpDialog, PaginationLinks},
  props: {
    currentPage: {type: Number, required: true},
    end: {type: Number, required: true},
    filter: {type: String, default: ''},
    filterAriaLabel: {type: String, default: 'List filters'},
    filterInputId: {type: String, default: 'cavil-list-filter-input'},
    filterLabel: {type: String, default: 'Filter'},
    filterPlaceholder: {type: String, default: 'Filter'},
    listHidden: {type: Boolean, default: false},
    pageTitle: {type: String, default: ''},
    plural: {type: String, required: true},
    singular: {type: String, required: true},
    start: {type: Number, required: true},
    total: {type: Number, required: true},
    totalPages: {type: Number, required: true},
    countIcon: {type: String, default: 'fa-regular fa-circle-dot'}
  },
  emits: ['filter-submit', 'goto-page', 'update:filter']
};
</script>

<style>
.cavil-list-page {
  color: var(--cavil-fg-emphasis);
  font-size: 0.875rem;
  line-height: 1.5;
}

.cavil-list-page-heading {
  border-bottom: 1px solid var(--cavil-border-muted);
  margin-bottom: 1rem;
  padding-bottom: 0.6rem;
}

.cavil-list-page-heading h2 {
  color: var(--cavil-fg-emphasis);
  font-size: 1.25rem;
  font-weight: 600;
  line-height: 1.3;
  margin: 0;
}

.cavil-list-toolbar {
  align-items: center;
  background: transparent;
  border: 0;
  display: flex;
  gap: 0.75rem;
  justify-content: space-between;
  margin-bottom: 1rem;
}

.cavil-list-controls {
  align-items: center;
  display: flex;
  flex-wrap: wrap;
  gap: 0.5rem;
}

.cavil-list-actions {
  align-items: center;
  display: flex;
  flex: 1 1 auto;
  flex-wrap: wrap;
  gap: 0.5rem;
  justify-content: flex-start;
  min-width: 0;
}

.cavil-list-per-page {
  align-items: center;
  display: flex;
  gap: 0.75rem;
  margin-left: auto;
}

.cavil-list-control {
  align-items: center;
  display: flex;
  gap: 0.4rem;
}

.cavil-list-control span {
  color: var(--cavil-fg-muted);
  font-size: 0.875rem;
  font-weight: 500;
  white-space: nowrap;
}

.cavil-list-control .form-select {
  background-color: var(--cavil-canvas-subtle);
  border-color: var(--cavil-border);
  border-radius: 6px;
  color: var(--cavil-fg-emphasis);
  font-size: 0.875rem;
  min-height: 32px;
  min-width: 4.75rem;
  padding-bottom: 0.25rem;
  padding-top: 0.25rem;
}

.cavil-list-check {
  align-items: center;
  display: inline-flex;
  gap: 0.45rem;
  min-height: 32px;
  padding: 0 0.25rem;
}

.cavil-list-check .form-check-input {
  float: none;
  margin: 0;
}

.cavil-list-check label {
  color: var(--cavil-fg-muted);
  font-size: 0.875rem;
  font-weight: 500;
  margin: 0;
  white-space: nowrap;
}

.cavil-list-toggle {
  align-items: center;
  background: var(--cavil-canvas-subtle);
  border: 1px solid var(--cavil-border);
  border-radius: 999px;
  color: var(--cavil-fg-muted);
  display: inline-flex;
  font-size: 0.8125rem;
  font-weight: 600;
  gap: 0.35rem;
  line-height: 1.25;
  min-height: 28px;
  padding: 0.25rem 0.6rem;
  white-space: nowrap;
}

.cavil-list-toggle:hover,
.cavil-list-toggle:focus {
  background: var(--cavil-tint-4);
  border-color: var(--cavil-border-strong);
  color: var(--cavil-fg-emphasis);
}

.cavil-list-toggle:focus {
  box-shadow: 0 0 0 3px rgba(var(--cavil-accent-rgb), 0.2);
  outline: none;
}

.cavil-list-toggle.is-active {
  background: var(--cavil-accent-bg);
  border-color: var(--cavil-accent-vivid);
  color: var(--cavil-accent);
}

.cavil-list-toggle i {
  font-size: 0.75rem;
}

#cavil-pkg-filter {
  flex: 1 1 20rem;
  margin: 0;
  min-width: min(20rem, 100%);
  white-space: nowrap;
}

.cavil-list-filter label {
  border: 0;
  clip: rect(0, 0, 0, 0);
  height: 1px;
  margin: -1px;
  overflow: hidden;
  padding: 0;
  position: absolute;
  white-space: nowrap;
  width: 1px;
}

.cavil-list-filter-box {
  align-items: center;
  display: flex;
  position: relative;
}

.cavil-list-filter-box > i {
  color: var(--cavil-fg-muted);
  left: 0.75rem;
  position: absolute;
}

.cavil-list-filter-box input {
  border-color: var(--cavil-border);
  border-radius: 6px;
  font-size: 0.875rem;
  min-height: 32px;
  padding-left: 2.1rem;
}

.cavil-list-filter-box.has-help input {
  padding-right: 2rem;
}

/* Right of the input's native search clear button, which the padding above keeps clear of it */
.cavil-list-filter-help {
  background: none;
  border: 0;
  color: var(--cavil-fg-muted);
  line-height: 1;
  padding: 0;
  position: absolute;
  right: 0.65rem;
}

.cavil-list-filter-help:hover,
.cavil-list-filter-help:focus-visible {
  color: var(--cavil-accent);
}

.cavil-list-filter-box input:focus,
.cavil-list-control .form-select:focus {
  border-color: var(--cavil-accent);
  box-shadow: inset 0 0 0 1px var(--cavil-accent);
}

.cavil-list-panel {
  background: var(--cavil-canvas);
  border: 1px solid var(--cavil-border);
  border-radius: 6px;
  overflow: hidden;
}

.cavil-list-header {
  align-items: center;
  background: var(--cavil-canvas-subtle);
  border-bottom: 1px solid var(--cavil-border-muted);
  display: flex;
  gap: 1rem;
  justify-content: space-between;
  padding: 0.55rem 0.75rem;
}

.cavil-list-title {
  align-items: center;
  color: var(--cavil-fg-emphasis);
  display: inline-flex;
  gap: 0.35rem;
  font-size: 0.875rem;
  line-height: 1.4;
}

.cavil-list-title i {
  color: var(--cavil-success);
}

.cavil-list-title strong {
  font-weight: 600;
}

.cavil-list-table-wrap {
  overflow-x: auto;
}

.cavil-list-table.table {
  margin: 0;
}

.cavil-list-table thead th {
  background: var(--cavil-canvas);
  border-bottom: 1px solid var(--cavil-border-muted);
  color: var(--cavil-fg-muted);
  font-size: 0.8125rem;
  font-weight: 600;
  padding: 0.5rem 0.75rem;
  white-space: nowrap;
}

.cavil-list-table tbody td {
  border-color: var(--cavil-border-muted);
  font-size: 0.875rem;
  padding: 0.7rem 0.75rem;
  vertical-align: middle;
}

.cavil-list-table tbody tr:last-child td {
  border-bottom: 0;
}

.cavil-list-priority {
  text-align: center;
  width: 1%;
}

.cavil-list-table tbody td.cavil-list-link {
  color: var(--cavil-fg-muted);
  font-size: 0.8125rem;
  font-weight: 400;
  min-width: min(10rem, 22vw);
  max-width: 18rem;
  overflow-wrap: break-word;
}
/* Flex lives on an inner wrapper, not the td: a display:flex cell stops being a table-cell and breaks the
   row borders in narrow states. This lays the link box and its trailing CVE badge out with a real gap, so
   when the column is narrow and the badge wraps below the box, gap (unlike a margin) adds no leading indent. */
.cavil-list-link-inner {
  align-items: center;
  display: flex;
  flex-wrap: wrap;
  gap: 0.35rem;
}

.cavil-list-table a {
  text-decoration: none;
}

.cavil-list-link a:not(.cavil-external-link-target) {
  background: var(--cavil-canvas-subtle);
  border: 1px solid var(--cavil-border);
  border-radius: 6px;
  color: var(--cavil-fg-muted);
  display: inline-block;
  font-family: ui-monospace, SFMono-Regular, SFMono-Regular, Consolas, 'Liberation Mono', Menlo, monospace;
  font-size: 0.8125rem;
  line-height: 1.35;
  padding: 0.1rem 0.4rem;
}

.cavil-list-token {
  background: var(--cavil-canvas-subtle);
  border: 1px solid var(--cavil-border);
  border-radius: 6px;
  color: var(--cavil-fg-muted);
  display: inline-block;
  font-family: ui-monospace, SFMono-Regular, SFMono-Regular, Consolas, 'Liberation Mono', Menlo, monospace;
  font-size: 0.8125rem;
  line-height: 1.35;
  padding: 0.1rem 0.4rem;
}

.cavil-list-link a:not(.cavil-external-link-target):hover,
.cavil-list-link a:not(.cavil-external-link-target):focus,
.cavil-list-package a:hover,
.cavil-list-package a:focus {
  color: var(--cavil-accent);
}

.cavil-list-link a:not(.cavil-external-link-target):hover,
.cavil-list-link a:not(.cavil-external-link-target):focus {
  background: var(--cavil-accent-bg);
  border-color: var(--cavil-accent-vivid-fade);
}

.cavil-list-package a,
.cavil-list-primary a,
.cavil-list-report a {
  color: var(--cavil-accent);
  font-weight: 600;
}

.cavil-list-package a:hover,
.cavil-list-package a:focus,
.cavil-list-primary a:hover,
.cavil-list-primary a:focus,
.cavil-list-report a:hover,
.cavil-list-report a:focus {
  color: var(--cavil-accent-strong);
}

.cavil-review-docket-table .cavil-list-package a {
  color: var(--cavil-fg-muted);
}

.cavil-review-docket-table .cavil-list-package a:hover,
.cavil-review-docket-table .cavil-list-package a:focus {
  color: var(--cavil-accent);
}

.cavil-list-table a:hover,
.cavil-list-table a:focus {
  text-decoration: underline;
}

.cavil-list-table tbody td.cavil-list-time {
  color: var(--cavil-fg-muted);
  font-size: 0.8125rem;
  font-weight: 400;
  letter-spacing: 0;
  white-space: nowrap;
}

.cavil-list-comment {
  max-width: 24rem;
}

.cavil-list-comment-body {
  background: var(--cavil-canvas-subtle);
  border-radius: 6px;
  color: var(--cavil-fg-muted);
  display: inline-block;
  font-size: 0.8125rem;
  line-height: 1.45;
  max-width: 24rem;
  overflow-wrap: anywhere;
  white-space: pre-wrap;
  padding: 0.45rem 0.6rem;
}

.cavil-list-state {
  color: var(--cavil-fg-muted);
  font-weight: 600;
  height: 6rem;
  text-align: center;
}

.cavil-list-state i {
  margin-right: 0.35rem;
}

.cavil-list-empty-cell {
  padding: 0 !important;
}

.cavil-list-footer {
  align-items: center;
  background: transparent;
  display: flex;
  flex-direction: column;
  gap: 0.5rem;
  justify-content: center;
  margin-top: 0.85rem;
  padding: 0 0 0.5rem;
}

#cavil-pagination {
  margin: 0;
  white-space: nowrap;
}

#cavil-pagination ul {
  justify-content: center;
  margin: 0;
  white-space: nowrap;
}

.cavil-list-footer #cavil-pagination .pagination {
  gap: 0.15rem;
}

.cavil-list-footer #cavil-pagination .page-link {
  align-items: center;
  background: transparent;
  border: 1px solid transparent;
  border-radius: 6px;
  color: var(--cavil-accent);
  display: inline-flex;
  font-size: 0.875rem;
  justify-content: center;
  line-height: 1.25;
  min-width: 2rem;
  min-height: 2rem;
  padding: 0.35rem 0.6rem;
  text-align: center;
}

.cavil-list-footer #cavil-pagination .page-link:hover,
.cavil-list-footer #cavil-pagination .page-link:focus {
  background: var(--cavil-accent-bg);
  color: var(--cavil-accent-strong);
  box-shadow: none;
}

.cavil-list-footer #cavil-pagination .page-item.active .page-link {
  background: var(--cavil-accent-emphasis);
  border-color: var(--cavil-accent-emphasis);
  color: var(--cavil-on-accent);
  font-weight: 600;
}

.cavil-list-footer #cavil-pagination .page-item.disabled .page-link {
  background: transparent;
  color: var(--cavil-fg-disabled);
}

@media (max-width: 767.98px) {
  .cavil-list-toolbar,
  .cavil-list-header,
  .cavil-list-footer {
    align-items: stretch;
    flex-direction: column;
  }

  .cavil-list-controls,
  .cavil-list-actions,
  .cavil-list-per-page,
  #cavil-pkg-filter {
    width: 100%;
  }

  .cavil-list-per-page {
    margin-left: 0;
  }

  .cavil-list-control,
  .cavil-list-control .form-select {
    flex: 1 1 9rem;
  }
}
</style>
