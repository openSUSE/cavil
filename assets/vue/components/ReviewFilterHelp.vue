<template>
  <div>
    <p>
      Plain words match the package name{{ product ? ', its state' : ', the request, the product' }} and the report's
      license summary. Add any of these, they all have to match:
    </p>
    <dl class="review-filter-help">
      <template v-if="!product">
        <dt><code>tag:CVE</code></dt>
        <dd>Reviews with a tag, such as security updates.</dd>
      </template>
      <dt><code>verdict:reject</code></dt>
      <dd>
        What the AI-assisted review note recommends: <code>accept</code>, <code>needs-human-review</code> or
        <code>reject</code>, or <code>none</code> for reviews without one.
      </dd>
      <dt><code>issue:lawyer</code></dt>
      <dd>
        Reviews where the AI-assisted note names an issue for <code>lawyer</code> or <code>packager</code>, or one
        issue: <code>license-change</code>, <code>non-free</code>, <code>license-policy</code>,
        <code>compatibility</code> or <code>pkg-fix</code>.
      </dd>
      <template v-if="product">
        <dt><code>state:accepted</code></dt>
        <dd>Where the human review stands: <code>new</code>, <code>accepted</code> or <code>rejected</code>.</dd>
      </template>
    </dl>
    <div class="help-example">
      <pre>{{ product ? 'verdict:reject state:accepted' : 'tag:CVE issue:packager' }}</pre>
    </div>
    <p>
      {{
        product
          ? 'Packages that were accepted although the AI recommends rejecting them.'
          : 'Security updates waiting for a packaging fix.'
      }}
    </p>
  </div>
</template>

<script>
export default {
  name: 'ReviewFilterHelp',
  props: {product: {type: Boolean, default: false}}
};
</script>

<style>
.review-filter-help dt {
  margin-top: 0.6rem;
}
.review-filter-help dd {
  margin: 0.15rem 0 0;
}
</style>
