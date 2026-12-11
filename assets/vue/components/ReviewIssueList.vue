<template>
  <ul class="review-issue-list">
    <li v-for="issue in issues" :key="issue.name" :data-issue-help="issue.name">
      <span v-html="issueLabel(issue)"></span> <code>{{ issue.name }}</code>
      <div>{{ issue.description }}</div>
    </li>
  </ul>
</template>

<script>
import {issueLabel} from '../helpers/links.js';

export default {
  name: 'ReviewIssueList',
  props: {issues: {type: Array, required: true}},
  methods: {issueLabel}
};
</script>

<style>
.review-issue-list {
  list-style: none;
  margin: 0.4rem 0 0.8rem;
  padding: 0;
}
.review-issue-list li {
  margin-top: 0.5rem;
}
.review-issue-list .cavil-issue-label {
  font-weight: 600;
}
.review-issue-list code {
  color: var(--cavil-fg-muted);
  margin-left: 0.25rem;
}
</style>
