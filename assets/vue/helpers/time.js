// All times are epochs in seconds, as the API sends them

const pad = n => String(n).padStart(2, '0');

// moment.js wording and thresholds, but months are average length rather than calendar months
const RELATIVE = [
  ['s', 45, () => 'a few seconds'],
  ['m', 2, () => 'a minute'],
  ['m', 45, n => `${n} minutes`],
  ['h', 2, () => 'an hour'],
  ['h', 22, n => `${n} hours`],
  ['d', 2, () => 'a day'],
  ['d', 26, n => `${n} days`],
  ['M', 2, () => 'a month'],
  ['M', 11, n => `${n} months`],
  ['y', 2, () => 'a year'],
  ['y', Infinity, n => `${n} years`]
];

export function fromNow(epoch) {
  const diff = Date.now() / 1000 - epoch;
  const seconds = Math.abs(diff);
  const months = (seconds / 86400) * (4800 / 146097);
  const units = {s: seconds, m: seconds / 60, h: seconds / 3600, d: seconds / 86400, M: months, y: months / 12};
  for (const [unit, limit, format] of RELATIVE) {
    const n = Math.round(units[unit]);
    if (n < limit) return diff < 0 ? `in ${format(n)}` : `${format(n)} ago`;
  }
}

export const clock = date => `${pad(date.getHours())}:${pad(date.getMinutes())}`;

export const weekday = (date, style = 'short') => date.toLocaleDateString('en-US', {weekday: style});

export const monthDay = (date, withYear) =>
  date.toLocaleDateString('en-US', {month: 'short', day: 'numeric', year: withYear ? 'numeric' : undefined});

// "YYYY-MM-DD HH:mm", or with seconds and UTC offset when precise
export function stamp(epoch, precise = false) {
  const date = new Date(epoch * 1000);
  const text = `${date.getFullYear()}-${pad(date.getMonth() + 1)}-${pad(date.getDate())} ${clock(date)}`;
  if (!precise) return text;
  const offset = -date.getTimezoneOffset();
  const zone = `${offset < 0 ? '-' : '+'}${pad(Math.floor(Math.abs(offset) / 60))}:${pad(Math.abs(offset) % 60)}`;
  return `${text}:${pad(date.getSeconds())} ${zone}`;
}

// Picks a format by calendar day: sameDay, lastDay, lastWeek (2 to 6 days ago) or sameElse
export function calendar(epoch, formats) {
  const date = new Date(epoch * 1000);
  const days = Math.round((new Date().setHours(0, 0, 0, 0) - new Date(date).setHours(0, 0, 0, 0)) / 86400000);
  const key = days === 0 ? 'sameDay' : days === 1 ? 'lastDay' : days > 1 && days < 7 ? 'lastWeek' : 'sameElse';
  return formats[key](date);
}
