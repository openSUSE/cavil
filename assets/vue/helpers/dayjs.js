import dayjs from 'dayjs';
import calendar from 'dayjs/plugin/calendar.js';
import relativeTime from 'dayjs/plugin/relativeTime.js';

dayjs.extend(calendar);
dayjs.extend(relativeTime);

export default dayjs;
