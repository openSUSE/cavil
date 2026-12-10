<template>
  <div class="file-browser">
    <div v-if="loading && !meta" class="file-browser-loading">
      <LegalLoading message="Opening case files..." size="full" />
    </div>
    <div v-else-if="error" class="alert alert-danger file-browser-error">{{ error }}</div>
    <div v-else-if="meta">
      <div v-if="editorError" class="alert alert-danger file-browser-error" role="alert">{{ editorError }}</div>
      <div v-if="notice" class="alert alert-warning file-browser-error" role="status">{{ notice }}</div>
      <CavilNoticePanel
        v-if="reindexing"
        title="Report update in progress"
        tone="info"
        icon="fa-solid fa-arrows-rotate"
        data-reindexing-notice
      >
        <p class="cavil-notice-summary">Pattern creation is frozen until the new report is ready.</p>
        <div v-if="rebuildStage" class="file-browser-rebuild-progress">
          <ProgressBar :stage="rebuildStage" :labels="rebuildLabels" compact />
        </div>
      </CavilNoticePanel>
      <div class="file-browser-header">
        <div class="file-browser-title">
          <a :href="meta.package.detailsUrl" class="file-browser-package">
            <i class="fa-solid fa-box"></i>
            {{ meta.package.name }}
          </a>
          <span class="file-browser-checkout">{{ meta.checkoutDir }}</span>
        </div>
      </div>

      <nav class="file-browser-breadcrumb" aria-label="File path">
        <span v-for="(crumb, index) in meta.breadcrumbs" :key="crumb.path" class="file-browser-breadcrumb-item">
          <span v-if="index > 0" class="file-browser-separator">/</span>
          <a :href="crumb.url" @click="openPath($event, crumb.path)">{{ displayName(crumb.name) }}</a>
        </span>
        <span class="file-browser-count">
          <template v-if="meta.kind === 'unavailable'">unavailable</template>
          <template v-else-if="meta.kind === 'directory'">
            {{ meta.entries.length }} {{ meta.entries.length === 1 ? 'item' : 'items' }}
          </template>
          <template v-else-if="meta.source.window"
            >lines {{ meta.source.window.from }}-{{ meta.source.window.to }}</template
          >
          <template v-else
            >{{ meta.source.lines.length }} {{ meta.source.lines.length === 1 ? 'line' : 'lines' }}</template
          >
        </span>
        <a
          v-if="meta.kind === 'file'"
          :href="meta.source.rawUrl"
          class="file-browser-download"
          download
          title="Download raw file"
          aria-label="Download raw file"
          ><i class="fa-solid fa-download" aria-hidden="true"></i
        ></a>
      </nav>

      <div v-if="meta.kind === 'unavailable'" class="file-browser-panel">
        <div class="file-browser-unavailable" role="status">
          <i class="fa-solid fa-box-open"></i>
          <strong>The sources are being unpacked.</strong>
          <span>Files will be browsable again once {{ meta.package.name }} has finished reindexing.</span>
        </div>
      </div>

      <div v-else-if="meta.kind === 'directory'" class="file-browser-panel">
        <table class="file-browser-table">
          <tbody>
            <tr v-for="entry in meta.entries" :key="entry.path" :class="{'has-match': entry.hasMatch}">
              <td class="file-browser-icon">
                <i v-if="entry.kind === 'directory'" class="fa-solid fa-folder"></i>
                <i v-else-if="entry.processed" class="fa-regular fa-copy"></i>
                <i v-else class="fa-regular fa-file"></i>
              </td>
              <td class="file-browser-name">
                <a :href="entry.url" @click="openPath($event, entry.path)">{{ displayName(entry.name) }}</a>
              </td>
              <td class="file-browser-kind">
                <span v-if="entry.hasMatch" class="file-browser-match-badge">matched</span>
                <span v-else-if="entry.processed">processed</span>
                <span v-else>{{ entry.kind }}</span>
              </td>
            </tr>
            <tr v-if="meta.entries.length === 0">
              <td colspan="3" class="file-browser-empty">No files in this directory.</td>
            </tr>
          </tbody>
        </table>
      </div>

      <div v-else-if="meta.kind === 'file'" class="file-browser-panel file-browser-source-panel">
        <div class="source file-browser-source">
          <FileSource
            :lines="meta.source.lines"
            :file-window="meta.source.window || null"
            :target-line="targetLine"
            :file-id="meta.source.id || 0"
            :package-id="meta.package.id"
            :filename="meta.source.filename"
            :packname="meta.source.name"
            :has-admin-role="hasAdminRole"
            :has-contributor-role="hasContributorRole"
            :read-only="reindexing"
            :pending-actions="pendingActionsForCurrentFile"
            :inline-editor="openInlineEditor"
            @page="onPage"
            @extend="onExtend"
            @open-editor="openEditor"
            @ignore-match="onIgnoreMatch"
            @dismiss-action="dismissAction"
            @close-editor="closeInlineEditor"
            @editor-submit="onEditorSubmit"
          />
        </div>
      </div>
      <PendingActionsWidget v-if="isAdminOrContributor && pendingActions.length > 0" :read-only="reindexing" />
      <ToastNotifier ref="toaster" />
    </div>
  </div>
</template>

<script>
import CavilNoticePanel from './components/CavilNoticePanel.vue';
import FileSource from './components/FileSource.vue';
import LegalLoading from './components/LegalLoading.vue';
import PendingActionsWidget from './components/PendingActionsWidget.vue';
import ProgressBar from './components/ProgressBar.vue';
import ToastNotifier from './components/ToastNotifier.vue';
import {displayName, encodePath, fileViewUrl, pathFromUrl} from './helpers/links.js';
import {
  ignorePendingAction,
  resolveMatchChecksum,
  resolveSnippetFromFile,
  submitSnippetDecisions,
  submittedMessage
} from './helpers/snippetDecisions.js';

let openEditorKeySeq = 0;
let pendingActionIdSeq = 0;

// Matching Cavil::Plugin::Helpers and the report page, so a reviewer switching between the two sees the
// same rebuild described the same way
const REBUILD_LABELS = ['Queued', 'Unpacking', 'Indexing', 'Analyzing'];
const STATE_POLL_DELAY = 5000;
const IDLE_POLL_DELAY = 15000;
const WINDOW_LINES = 2000;

export default {
  name: 'FileBrowser',
  components: {CavilNoticePanel, FileSource, LegalLoading, PendingActionsWidget, ProgressBar, ToastNotifier},
  provide() {
    return {
      pendingActionsStore: {
        actions: this.pendingActions,
        add: action => this.pendingActions.push(action),
        remove: id => this.dismissAction(id),
        clear: () => {
          this.pendingActions.splice(0, this.pendingActions.length);
        },
        edit: id => this.editAction(id),
        scrollTo: id => this.scrollToAction(id),
        submitAll: () => this.submitAllActions()
      }
    };
  },
  data() {
    return {
      error: null,
      hasAdminRole: this.hasAdminRole ?? false,
      hasContributorRole: this.hasContributorRole ?? false,
      initialPath: this.fileBrowserInitialPath ?? '',
      loading: false,
      meta: null,
      editorError: null,
      notice: null,
      openInlineEditor: null,
      pendingActions: [],
      pkgId: this.pkgId,
      checksum: null,
      rebuildLabels: REBUILD_LABELS,
      rebuildStage: null,
      reindexing: false,
      statePollTimer: null,
      targetLine: 0
    };
  },
  computed: {
    isAdminOrContributor() {
      return this.hasAdminRole || this.hasContributorRole;
    },
    pendingActionsForCurrentFile() {
      if (!this.meta || this.meta.kind !== 'file') return [];
      return this.pendingActions.filter(a => a.fileId === this.meta.source.id);
    }
  },
  mounted() {
    window.addEventListener('popstate', this.onPopState);
    this.fetchPath(this.initialPath, {replace: true, seek: true});
  },
  beforeUnmount() {
    window.removeEventListener('popstate', this.onPopState);
    if (this.statePollTimer !== null) clearTimeout(this.statePollTimer);
  },
  methods: {
    displayName,
    metaUrl(path, from) {
      return `/reviews/file_view_meta/${this.pkgId}/${encodePath(path)}${from > 1 ? `?from=${from}` : ''}`;
    },
    viewUrl(path) {
      return fileViewUrl(this.pkgId, path);
    },
    async fetchPath(path, options = {}) {
      this.loading = true;
      this.error = null;
      this.editorError = null;
      this.notice = null;
      // A file too large to show at once opens on a window that starts a little above the linked line
      const line = options.replace ? Number((window.location.hash.match(/^#L(\d+)$/) || [])[1] ?? 0) : 0;
      const from = options.from ?? Math.max(1, line - 20);
      try {
        const res = await fetch(this.metaUrl(path, from));
        if (!res.ok) {
          this.error = `Could not load file browser data (HTTP ${res.status}).`;
          return;
        }
        this.meta = await res.json();
        this.checksum = this.meta.checksum ?? null;
        this.reindexing = !!this.meta.reindexing;
        this.rebuildStage = this.meta.rebuildStage ?? null;
        this.scheduleStatePoll();
        this.openInlineEditor = null;
        if (this.meta.kind === 'unavailable') document.title = `Unpacking ${this.meta.package.name}`;
        else if (this.meta.kind === 'directory')
          document.title = `Directory listing of ${displayName(this.meta.currentPath) || '/'}`;
        else document.title = `Content of ${displayName(this.meta.currentPath)}`;
        this.targetLine = line;
        const nextUrl = this.viewUrl(this.meta.currentPath) + (options.replace ? window.location.hash : '');
        if (options.replace) history.replaceState({path: this.meta.currentPath}, '', nextUrl);
        else history.pushState({path: this.meta.currentPath}, '', nextUrl);
      } finally {
        this.loading = false;
      }
      if (line && options.seek) {
        await this.$nextTick();
        document.querySelector('tr.line-target')?.scrollIntoView({block: 'center'});
      }
    },
    async onPage(direction) {
      const {from, to} = this.meta.source.window;
      await this.fetchPath(this.meta.currentPath, {
        replace: true,
        from: direction === 'next' ? to + 1 : Math.max(1, from - WINDOW_LINES)
      });
      const rows = document.querySelectorAll('.file-browser-source tr');
      if (direction === 'next') rows[0]?.scrollIntoView({block: 'start'});
      else rows[rows.length - 1]?.scrollIntoView({block: 'end'});
    },
    openPath(event, path) {
      if (event.metaKey || event.ctrlKey || event.shiftKey || event.altKey || event.button !== 0) return;
      event.preventDefault();
      this.fetchPath(path);
    },
    scheduleStatePoll() {
      if (this.statePollTimer !== null) return;
      this.statePollTimer = setTimeout(this.pollRebuildState, this.reindexing ? STATE_POLL_DELAY : IDLE_POLL_DELAY);
    },

    // A settled report keeps a slow watch too, because the rebuild is usually started by somebody else and
    // the point of this is to warn the reviewer before they stage work, not after. When it is over the
    // whole path is fetched again: a promote replaces the matched file rows, so the ids this page is
    // holding are stale. Staged decisions survive that, they are submitted by snippet id.
    async pollRebuildState() {
      this.statePollTimer = null;

      let data;
      try {
        const res = await fetch(`/reviews/report_state/${this.pkgId}`, {cache: 'no-store'});
        if (!res.ok) return this.scheduleStatePoll();
        data = await res.json();
      } catch (err) {
        // Nothing on screen is wrong, the server just did not answer; try again on the next tick.
        return this.scheduleStatePoll();
      }

      const promoted = data.checksum && this.checksum && data.checksum !== this.checksum;
      if (promoted || (this.reindexing && !data.reindexing)) {
        await this.fetchPath(this.meta ? this.meta.currentPath : this.initialPath, {replace: true});
        return;
      }

      this.reindexing = !!data.reindexing;
      this.rebuildStage = data.rebuild_stage ?? null;
      this.scheduleStatePoll();
    },
    onPopState() {
      const prefix = `/reviews/file_view/${this.pkgId}`;
      let path = window.location.pathname.startsWith(prefix) ? window.location.pathname.slice(prefix.length) : '';
      path = path.replace(/^\//, '');
      this.fetchPath(pathFromUrl(path), {replace: true, seek: true});
    },
    async fetchSource(start = 0, end = 0) {
      if (!this.meta || this.meta.kind !== 'file' || !this.meta.source.id) return;
      const qs = new URLSearchParams();
      if (start) qs.set('start', start);
      if (end) qs.set('end', end);
      const url = `/reviews/fetch_source/${this.meta.source.id}.json${qs.toString() ? '?' + qs.toString() : ''}`;
      const res = await fetch(url);
      if (!res.ok) return;
      const data = await res.json();

      // A re-unpack has the checkout torn down, so there is nothing to expand into. Keep what is on
      // screen rather than replacing it with an empty file.
      if (data.source.unavailable) {
        this.notice = 'The sources are being unpacked, expanding is unavailable until reindexing finishes.';
        return;
      }
      this.meta.source = {id: this.meta.source.id, ...data.source};
    },
    onExtend(payload) {
      if (payload.kind === 'reset') return this.fetchPath(this.meta.currentPath, {replace: true});

      let start = Number(payload.start);
      let end = Number(payload.end);
      switch (payload.kind) {
        case 'one-line-above':
          start -= 1;
          break;
        case 'one-line-below':
          end += 1;
          break;
        case 'top':
          start = 1;
          break;
        case 'bottom':
          end += 3000;
          break;
        case 'match-above':
          start = Number(payload.prevstart);
          break;
        case 'match-below':
          end = Number(payload.nextend);
          break;
      }
      this.fetchSource(start, end);
    },
    async openEditor(meta) {
      this.editorError = null;
      let snippetId = meta.snippetId;
      let hash = meta.hash ?? null;
      let from = meta.from ?? null;
      try {
        if (snippetId === null) {
          // A selection has no snippet or hash yet; creating it returns both, and the hash is what
          // lets the editor offer the full set of actions right away (not just after a reload).
          const data = await resolveSnippetFromFile(meta);
          snippetId = data.snippet;
          if (!hash) hash = data.hash || null;
          if (!from) from = data.from || null;
        }
      } catch (err) {
        this.editorError = err.message ?? String(err);
        return;
      }
      await this.showInlineEditor({
        snippetId,
        fileId: meta.fileId,
        startLine: meta.startLine,
        endLine: meta.endLine,
        hash,
        from,
        filePath: meta.filePath ?? null,
        initial: null
      });
    },
    async showInlineEditor(payload) {
      this.openInlineEditor = {...payload, key: ++openEditorKeySeq};
      await this.$nextTick();
      const el = document.getElementById('inline-snippet-editor');
      if (el) el.scrollIntoView({block: 'nearest'});
    },
    closeInlineEditor() {
      this.openInlineEditor = null;
    },
    async onIgnoreMatch(meta) {
      // Curator correction path (the menu item is gated on the curate capability in FileSource): stage the
      // ignore in one click instead of opening the editor, since ignoring needs no editing.
      let hash;
      try {
        ({hash} = await resolveMatchChecksum(meta));
      } catch (err) {
        this.editorError = err.message ?? String(err);
        return;
      }
      this.pendingActions.push(ignorePendingAction({id: ++pendingActionIdSeq, meta, hash}));
    },
    onEditorSubmit(payload) {
      const ctx = this.openInlineEditor ?? {};
      const editingId = ctx.editingId ?? null;
      const existingIdx = editingId !== null ? this.pendingActions.findIndex(a => a.id === editingId) : -1;
      const baseId = existingIdx >= 0 ? this.pendingActions[existingIdx].id : ++pendingActionIdSeq;
      const action = {
        id: baseId,
        snippetId: ctx.snippetId,
        fileId: ctx.fileId,
        startLine: ctx.startLine,
        endLine: ctx.endLine,
        hash: ctx.hash,
        from: ctx.from,
        filePath: ctx.filePath,
        action: payload.action,
        formData: payload.formData,
        license: payload.license || (payload.formData && payload.formData.license) || '',
        locationLabel: `${ctx.filePath ?? `file ${ctx.fileId}`}:${ctx.startLine}-${ctx.endLine}`,
        state: 'pending',
        error: null
      };
      if (existingIdx >= 0) {
        this.pendingActions.splice(existingIdx, 1, action);
      } else {
        this.pendingActions.push(action);
      }
      this.closeInlineEditor();
    },
    dismissAction(id) {
      const idx = this.pendingActions.findIndex(a => a.id === id);
      if (idx >= 0) this.pendingActions.splice(idx, 1);
    },
    async scrollToAction(id) {
      const action = this.pendingActions.find(a => a.id === id);
      if (!action) return;
      if (action.filePath && (!this.meta || this.meta.kind !== 'file' || this.meta.currentPath !== action.filePath)) {
        await this.fetchPath(action.filePath);
      }
      await this.$nextTick();
      const indicator = document.getElementById('pending-indicator-' + id);
      const fallback = document.querySelector('.file-browser-source');
      const target = indicator || fallback;
      if (target) target.scrollIntoView({behavior: 'smooth', block: 'center'});
    },
    async editAction(id) {
      const action = this.pendingActions.find(a => a.id === id);
      if (!action) return;
      if (action.filePath && (!this.meta || this.meta.kind !== 'file' || this.meta.currentPath !== action.filePath)) {
        await this.fetchPath(action.filePath);
      }
      await this.showInlineEditor({
        snippetId: action.snippetId,
        fileId: action.fileId,
        startLine: action.startLine,
        endLine: action.endLine,
        hash: action.hash,
        from: action.from,
        filePath: action.filePath,
        initial: action.formData,
        editingId: action.id
      });
    },
    async submitAllActions() {
      const queue = this.pendingActions.filter(a => a.state !== 'done');
      if (queue.length === 0) return;

      for (const action of queue) {
        action.state = 'submitting';
        action.error = null;
      }

      let res;
      let data;
      let results;
      try {
        ({res, data, results} = await submitSnippetDecisions(
          queue.map(a => ({kind: a.action, snippetId: a.snippetId, formData: a.formData})),
          {report: this.pkgId}
        ));
      } catch (err) {
        for (const action of queue) {
          action.state = 'error';
          action.error = err.message ?? String(err);
        }
        return;
      }

      if (res.isSuccess && data && data.ok) {
        this.pendingActions.splice(0, this.pendingActions.length);
        this.closeInlineEditor();
        await this.fetchPath(this.meta.currentPath, {replace: true});
        this.$refs.toaster.notify(submittedMessage(queue.length));
        return;
      }

      for (let i = 0; i < queue.length; i++) {
        const action = queue[i];
        const result = results[i];
        if (result && result.error) {
          action.state = 'error';
          action.error = result.error;
        } else if (result && result.ok) {
          action.state = 'pending';
          action.error = null;
        } else {
          action.state = 'error';
          action.error = (data && data.error) || `Request failed (HTTP ${res.statusCode})`;
        }
      }
    }
  }
};
</script>

<style>
.file-browser {
  color: var(--cavil-fg);
  margin-top: 1rem;
}
.file-browser-loading {
  color: var(--cavil-fg-muted-alt);
  padding: 24px 0;
}
.file-browser-header {
  align-items: center;
  border: 1px solid var(--cavil-border);
  border-radius: 6px 6px 0 0;
  display: flex;
  justify-content: space-between;
  padding: 12px 16px;
}
.file-browser-title {
  align-items: center;
  display: flex;
  flex-wrap: wrap;
  gap: 8px;
  min-width: 0;
}
.file-browser-package {
  align-items: center;
  color: var(--cavil-accent);
  display: inline-flex;
  font-size: 16px;
  font-weight: 600;
  gap: 8px;
  text-decoration: none;
}
.file-browser-package:hover,
.file-browser-breadcrumb a:hover,
.file-browser-name a:hover {
  text-decoration: underline;
}
.file-browser-checkout,
.file-browser-match-badge {
  border: 1px solid var(--cavil-border);
  border-radius: 2em;
  color: var(--cavil-fg-muted-alt);
  font-size: 12px;
  line-height: 18px;
  padding: 0 7px;
  white-space: nowrap;
}
.file-browser-breadcrumb {
  align-items: center;
  background: var(--cavil-canvas-subtle);
  border: 1px solid var(--cavil-border);
  border-top: 0;
  display: flex;
  flex-wrap: wrap;
  font-size: 14px;
  gap: 6px;
  padding: 10px 16px;
}
.file-browser-count {
  color: var(--cavil-fg-muted-alt);
  font-size: 12px;
  margin-left: auto;
  white-space: nowrap;
}
.file-browser-breadcrumb a.file-browser-download {
  color: var(--cavil-fg-muted-alt);
  font-size: 13px;
  line-height: 1;
}
.file-browser-breadcrumb a.file-browser-download:hover,
.file-browser-breadcrumb a.file-browser-download:focus-visible {
  color: var(--cavil-accent);
  text-decoration: none;
}
.file-browser-breadcrumb-item {
  display: inline-flex;
  gap: 6px;
}
.file-browser-breadcrumb a {
  color: var(--cavil-accent);
  font-weight: 600;
  text-decoration: none;
}
.file-browser-separator {
  color: var(--cavil-fg-muted-alt);
}
.file-browser-panel {
  border: 1px solid var(--cavil-border);
  border-radius: 0 0 6px 6px;
  border-top: 0;
  margin-bottom: 24px;
}
.file-browser-table {
  border-collapse: collapse;
  font-size: 14px;
  width: 100%;
}
.file-browser-table tr {
  border-bottom: 1px solid var(--cavil-border-muted);
}
.file-browser-table tr:last-child {
  border-bottom: 0;
}
.file-browser-table tr:hover {
  background: var(--cavil-canvas-subtle);
}
.file-browser-table td {
  padding: 8px 10px;
}
.file-browser-icon {
  color: var(--cavil-fg-muted-alt);
  text-align: center;
  width: 36px;
}
.file-browser-table .has-match .file-browser-icon {
  color: var(--cavil-danger);
}
.file-browser-name a {
  color: var(--cavil-accent);
  text-decoration: none;
}
.file-browser-kind {
  color: var(--cavil-fg-muted-alt);
  font-size: 12px;
  text-align: right;
  white-space: nowrap;
  width: 120px;
}
.file-browser-match-badge {
  background: rgba(var(--cavil-danger-rgb), 0.08);
  border-color: rgba(var(--cavil-danger-rgb), 0.2);
  color: var(--cavil-danger);
}
.file-browser-empty {
  color: var(--cavil-fg-muted-alt);
  padding: 24px 16px !important;
  text-align: center;
}
.file-browser-rebuild-progress {
  padding: 0 0.85rem 0.75rem;
}
.file-browser-source.source {
  border: 0 !important;
  border-radius: 0;
  margin: 0;
}
.file-browser-source .snippet {
  margin-bottom: 0;
  width: 100%;
}
.file-browser-source .snippet tr.has-pattern-tooltip td.code {
  cursor: help;
}
.file-browser-unavailable {
  align-items: center;
  color: var(--cavil-fg-muted-alt);
  display: flex;
  flex-direction: column;
  gap: 8px;
  justify-content: center;
  min-height: 220px;
  padding: 32px 16px;
  text-align: center;
}
.file-browser-unavailable i {
  color: var(--cavil-fg-disabled);
  font-size: 32px;
}
.file-browser-unavailable strong {
  color: var(--cavil-fg);
  font-size: 16px;
}
.cavil-pattern-tip-floating {
  position: fixed;
  z-index: 1080;
}
@media (max-width: 640px) {
  .file-browser-header {
    align-items: flex-start;
    flex-direction: column;
    gap: 8px;
  }
  .file-browser-kind {
    display: none;
  }
}
</style>
