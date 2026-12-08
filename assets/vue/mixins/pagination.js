import Refresh from './refresh.js';
import {genParamWatchers, setParam} from '../helpers/params.js';

// Paged list backed by a /pagination endpoint. The component names the data field holding its rows with a
// `pageRows` option (cleared to show the loading state) and turns each page into rows in refreshPage(data).
export default {
  mixins: [Refresh],
  data() {
    return {end: 0, start: 0, total: 0};
  },
  computed: {
    currentPage() {
      return Math.ceil(this.end / this.params.limit);
    },
    totalPages() {
      return Math.ceil(this.total / this.params.limit);
    }
  },
  methods: {
    applyFilter(val) {
      // The `filter` watcher has to copy the value into params before the reload
      this.filter = val;
      this.$nextTick(this.reload);
    },
    gotoPage(num) {
      this.params.offset = (num - 1) * this.params.limit;
      this.reload();
    },
    refreshData(data) {
      this.start = data.start;
      this.end = data.end;
      this.total = data.total;
      this.refreshPage(data);
    },
    reload() {
      this.cancelApiRefresh();
      this[this.$options.pageRows] = null;
      this.doApiRefresh();
    },
    toggleFilter(name) {
      this.params[name] = !this.params[name];
      this.gotoPage(1);
    }
  },
  watch: {
    ...genParamWatchers('limit', 'offset'),
    filter(val) {
      this.params.filter = val;
      this.params.offset = 0;
      setParam('filter', val);
    }
  }
};
