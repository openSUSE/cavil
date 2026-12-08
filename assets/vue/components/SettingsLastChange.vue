<template>
  <p class="cavil-settings-last-change">
    <template v-if="change">Last changed by {{ change.login ?? 'Cavil' }} {{ when }}</template>
    <template v-else>{{ empty }}</template>
    - <a href="/audit?category=settings">History</a>
  </p>
</template>

<script>
import {fromNow} from '../helpers/time.js';

export default {
  name: 'SettingsLastChange',
  props: {
    change: {type: Object, default: null},
    empty: {type: String, required: true}
  },
  computed: {
    when() {
      return fromNow(this.change.created_epoch);
    }
  }
};
</script>
