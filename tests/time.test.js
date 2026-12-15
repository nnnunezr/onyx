'use strict';
const path = require('path');
const T = require(path.join(__dirname, '..', 'onyx-time.js'));

let failed = 0;
function test(name, fn) {
  try { fn(); console.log('ok:   ' + name); }
  catch (e) { failed++; console.log('FAIL: ' + name + ' (' + e.message + ')'); }
}
const near = (a, b, tol, what) => { if (!(Math.abs(a - b) <= tol)) throw new Error((what || '') + ' got ' + a + ' want ' + b + ' +-' + tol); };
const eq = (a, b) => { if (a !== b) throw new Error('got ' + JSON.stringify(a) + ' want ' + JSON.stringify(b)); };
const D = (s) => new Date(s);
const minutesApart = (a, b) => Math.abs(a.getTime() - b.getTime()) / 60000;

test('subsolar latitude at solstices and equinox', () => {
  near(T.subsolarPoint(D('2024-06-20T20:51:00Z')).lat, 23.44, 0.05);
  near(T.subsolarPoint(D('2024-12-21T09:20:00Z')).lat, -23.44, 0.05);
  near(T.subsolarPoint(D('2024-03-20T03:06:00Z')).lat, 0, 0.05);
});

test('subsolar longitude at 2024-03-20 12:00Z', () => {
  // EoT is about -7.5 min (sun slow), so the sun crosses Greenwich 7.5 min after 12:00 UTC:
  // at exactly 12:00 UTC it has not yet arrived, so it is still east of Greenwich: lon = -15*(0 - 7.5/60) = +1.9.
  near(T.subsolarPoint(D('2024-03-20T12:00:00Z')).lon, 1.9, 0.3);
});

test('sunTimes New York 2024-06-21', () => {
  const t = T.sunTimes(40.7128, -74.0060, D('2024-06-21T16:00:00Z'));
  near(minutesApart(t.sunrise, D('2024-06-21T09:25:00Z')), 0, 3, 'sunrise');
  near(minutesApart(t.sunset, D('2024-06-22T00:31:00Z')), 0, 3, 'sunset');
});

test('sunTimes Tokyo 2024-12-21', () => {
  const t = T.sunTimes(35.6762, 139.6503, D('2024-12-21T03:00:00Z'));
  near(minutesApart(t.sunrise, D('2024-12-20T21:47:00Z')), 0, 3, 'sunrise');
  near(minutesApart(t.sunset, D('2024-12-21T07:32:00Z')), 0, 3, 'sunset');
});

test('polar night and midnight sun at Svalbard', () => {
  eq(T.sunTimes(78, 15, D('2024-12-21T12:00:00Z')).polar, 'night');
  eq(T.sunTimes(78, 15, D('2024-06-21T12:00:00Z')).polar, 'day');
  eq(T.sunTimes(78, 15, D('2024-12-21T12:00:00Z')).sunrise, null);
});

test('daylight at subsolar point and antipode, vector agreement', () => {
  const d = D('2024-09-10T14:30:00Z'), s = T.subsolarPoint(d);
  eq(T.isDaylight(s.lat, s.lon, d), true);
  eq(T.isDaylight(-s.lat, s.lon + 180, d), false);
  eq(T.phase(s.lat, s.lon, d), 'day');
  eq(T.phase(-s.lat, s.lon + 180, d), 'night');
  const a = T.sunVector(d), b = T.latLonToVector(s.lat, s.lon);
  near(a[0] * b[0] + a[1] * b[1] + a[2] * b[2], 1, 1e-9);
  near(T.solarElevation(s.lat, s.lon, d), 90, 1e-6);
});

test('zoned New York', () => {
  const z = T.zoned(D('2024-12-14T20:24:00Z'), 'America/New_York');
  eq(z.hour12, 3); eq(z.minute, 24); eq(z.ampm, 'PM'); eq(z.hour24, 15);
  eq(z.weekday, 'Saturday'); eq(z.month, 'December'); eq(z.day, 14); eq(z.year, 2024);
  eq(z.offsetMinutes, -300); eq(z.tzAbbr, 'EST');
});

test('zoned bad tz does not throw', () => {
  eq(typeof T.zoned(D('2024-12-14T20:24:00Z'), 'Not/AZone').hour24, 'number');
});

test('formatTime', () => {
  const f = T.formatTime(D('2024-12-14T20:24:00Z'), 'America/New_York');
  eq(f.digits, '03:24'); eq(f.ampm, 'PM');
  eq(T.formatTime(D('2024-12-14T20:24:09Z'), 'America/New_York', { seconds: true }).digits, '03:24:09');
});

test('offsetLabel', () => {
  const dec = D('2024-12-14T12:00:00Z');
  eq(T.offsetLabel('America/New_York', 'Asia/Tokyo', dec), '+14h');
  eq(T.offsetLabel('America/New_York', 'America/Santo_Domingo', dec), '+1h');
  eq(T.offsetLabel('America/New_York', 'America/New_York', dec), 'Same time');
  eq(T.offsetLabel('Europe/London', 'Asia/Kolkata', dec), '+5h 30m');
  eq(T.offsetLabel('Asia/Tokyo', 'America/New_York', dec), '−14h');
});

test('greeting boundaries', () => {
  eq(T.greeting(4), 'Good night'); eq(T.greeting(5), 'Good morning'); eq(T.greeting(11), 'Good morning');
  eq(T.greeting(12), 'Good afternoon'); eq(T.greeting(16), 'Good afternoon');
  eq(T.greeting(17), 'Good evening'); eq(T.greeting(21), 'Good evening');
  eq(T.greeting(22), 'Good night'); eq(T.greeting(0), 'Good night');
});

test('cities and defaults', () => {
  eq(T.CITIES.length, 11); eq(Object.isFrozen(T.CITIES), true);
  eq(T.cityById('tokyo').tz, 'Asia/Tokyo'); eq(T.cityById('nope'), null);
  eq(T.defaultCityFor('America/New_York'), 'newyork'); eq(T.defaultCityFor('Mars/Base'), null);
});

test('exchange hours', () => {
  const nyse = T.EXCHANGES.find((e) => e.id === 'nyse'), tse = T.EXCHANGES.find((e) => e.id === 'tse');
  const s1 = T.exchangeStatus(nyse, new Date('2024-12-16T15:00:00Z')); // Monday 10:00 EST
  eq(s1.state, 'open'); eq(s1.changeAt.toISOString(), '2024-12-16T21:00:00.000Z');
  const s2 = T.exchangeStatus(nyse, new Date('2024-12-14T15:00:00Z')); // Saturday
  eq(s2.state, 'closed'); eq(s2.changeAt.toISOString(), '2024-12-16T14:30:00.000Z');
  const s3 = T.exchangeStatus(nyse, new Date('2024-12-16T22:00:00Z')); // Monday after close
  eq(s3.state, 'closed'); eq(s3.changeAt.toISOString(), '2024-12-17T14:30:00.000Z');
  const s4 = T.exchangeStatus(tse, new Date('2024-12-16T03:00:00Z')); // Tokyo 12:00, lunch
  eq(s4.state, 'break'); eq(s4.changeAt.toISOString(), '2024-12-16T03:30:00.000Z');
  const s5 = T.exchangeStatus(nyse, new Date('2024-12-20T21:30:00Z')); // Friday after close
  eq(s5.changeAt.toISOString(), '2024-12-23T14:30:00.000Z');
  eq(T.exchangesIn('newark').length, 0); eq(T.exchangesIn('tokyo')[0].id, 'tse');
});

console.log(failed ? failed + ' FAILED' : 'ALL PASS');
process.exit(failed ? 1 : 0);
