<template>
  <p class="cavil-settings-last-change">
    <template v-if="change">Last changed by {{ change.login ?? 'Cavil' }} {{ when }}</template>
    <template v-else>{{ empty }}</template>
    - <a href="/audit?category=settings">History</a>
  </p>
</template>

<script>
import dayjs from '../helpers/dayjs.js';

export default {
  name: 'SettingsLastChange',
  props: {
    change: {type: Object, default: null},
    empty: {type: String, required: true}
  },
  computed: {
    when() {
      return dayjs.unix(this.change.created_epoch).fromNow();
    }
  }
};
</script>
