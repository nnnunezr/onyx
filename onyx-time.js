/* Onyx start page: astronomy and time math. Works in a browser (window.OnyxTime) and node. */
(function (root) {
  'use strict';

  const RAD = Math.PI / 180, DEG = 180 / Math.PI;
  const C = (id, name, lat, lon, tz) => Object.freeze({ id, name, lat, lon, tz });
  const CITIES = Object.freeze([
    C('newyork', 'New York', 40.7128, -74.0060, 'America/New_York'),
    C('newark', 'Newark', 40.7357, -74.1724, 'America/New_York'),
    C('london', 'London', 51.5074, -0.1278, 'Europe/London'),
    C('paris', 'Paris', 48.8566, 2.3522, 'Europe/Paris'),
    C('tokyo', 'Tokyo', 35.6762, 139.6503, 'Asia/Tokyo'),
    C('dubai', 'Dubai', 25.2048, 55.2708, 'Asia/Dubai'),
    C('singapore', 'Singapore', 1.3521, 103.8198, 'Asia/Singapore'),
    C('hongkong', 'Hong Kong', 22.3193, 114.1694, 'Asia/Hong_Kong'),
    C('losangeles', 'Los Angeles', 34.0522, -118.2437, 'America/Los_Angeles'),
    C('miami', 'Miami', 25.7617, -80.1918, 'America/New_York'),
    C('santodomingo', 'Santo Domingo', 18.4861, -69.9312, 'America/Santo_Domingo'),
  ]);

  const cityById = (id) => CITIES.find((c) => c.id === id) || null;
  const defaultCityFor = (tz) => { const c = CITIES.find((x) => x.tz === tz); return c ? c.id : null; };

  // NOAA solar calculator equations. Returns declination (deg) and equation of time (minutes).
  function sunParams(date) {
    const T = (date.getTime() / 86400000 + 2440587.5 - 2451545) / 36525;
    const L0 = (280.46646 + T * (36000.76983 + T * 0.0003032)) % 360;
    const M = 357.52911 + T * (35999.05029 - 0.0001537 * T);
    const e = 0.016708634 - T * (0.000042037 + 0.0000001267 * T);
    const Mr = M * RAD;
    const center = Math.sin(Mr) * (1.914602 - T * (0.004817 + 0.000014 * T))
      + Math.sin(2 * Mr) * (0.019993 - 0.000101 * T) + Math.sin(3 * Mr) * 0.000289;
    const omega = (125.04 - 1934.136 * T) * RAD;
    const lambda = (L0 + center - 0.00569 - 0.00478 * Math.sin(omega)) * RAD; // apparent longitude
    const eps0 = 23 + (26 + (21.448 - T * (46.815 + T * (0.00059 - T * 0.001813))) / 60) / 60;
    const eps = (eps0 + 0.00256 * Math.cos(omega)) * RAD; // corrected obliquity
    const decl = Math.asin(Math.sin(eps) * Math.sin(lambda)) * DEG;
    const y = Math.tan(eps / 2) ** 2, L0r = L0 * RAD;
    const eot = 4 * DEG * (y * Math.sin(2 * L0r) - 2 * e * Math.sin(Mr)
      + 4 * e * y * Math.sin(Mr) * Math.cos(2 * L0r) - 0.5 * y * y * Math.sin(4 * L0r)
      - 1.25 * e * e * Math.sin(2 * Mr));
    return { decl, eot };
  }

  function subsolarPoint(date) {
    const { decl, eot } = sunParams(date);
    const utcHours = (date.getTime() % 86400000 + 86400000) % 86400000 / 3600000;
    // Sun is at the meridian of lon where local apparent solar time = 12h:
    // each hour past 12:00 UTC (corrected by EoT) moves the sun 15 deg west, so lon is negative after noon UTC.
    const lon = -15 * (utcHours - 12 + eot / 60);
    return { lat: decl, lon: ((lon + 540) % 360 + 360) % 360 - 180 };
  }

  // Earth-fixed: x -> (0,0), y -> north pole, z -> (0, 90E).
  const latLonToVector = (lat, lon) => {
    const a = lat * RAD, b = lon * RAD;
    return [Math.cos(a) * Math.cos(b), Math.sin(a), Math.cos(a) * Math.sin(b)];
  };
  const sunVector = (date) => { const s = subsolarPoint(date); return latLonToVector(s.lat, s.lon); };

  function solarElevation(lat, lon, date) {
    const p = latLonToVector(lat, lon), s = sunVector(date);
    const d = p[0] * s[0] + p[1] * s[1] + p[2] * s[2];
    return Math.asin(Math.max(-1, Math.min(1, d))) * DEG;
  }
  const isDaylight = (lat, lon, date) => solarElevation(lat, lon, date) > -0.833;
  function phase(lat, lon, date) {
    const el = solarElevation(lat, lon, date);
    return el >= 6 ? 'day' : el > -0.833 ? 'golden' : el > -12 ? 'twilight' : 'night';
  }

  // Sunrise/sunset for the local solar day of `date` at lon. NOAA hour-angle method, zenith 90.833.
  function sunTimes(lat, lon, date) {
    // Local solar day: shift by longitude so the UTC calendar date matches the date at that place.
    const day0 = Math.floor((date.getTime() + lon / 15 * 3600000) / 86400000) * 86400000;
    const at = (sign) => {
      let t = day0 + (720 - 4 * lon) * 60000, polar = null;
      for (let i = 0; i < 2; i++) { // second pass re-evaluates declination at the estimate
        const { decl, eot } = sunParams(new Date(t));
        const cosH = Math.cos(90.833 * RAD) / (Math.cos(lat * RAD) * Math.cos(decl * RAD))
          - Math.tan(lat * RAD) * Math.tan(decl * RAD);
        if (cosH > 1) return { polar: 'night' };
        if (cosH < -1) return { polar: 'day' };
        t = day0 + (720 - 4 * (lon + sign * Math.acos(cosH) * DEG) - eot) * 60000;
      }
      return { t: new Date(t), polar };
    };
    const r = at(1), s = at(-1);
    if (r.polar) return { sunrise: null, sunset: null, polar: r.polar };
    return { sunrise: r.t, sunset: s.t, polar: null };
  }

  const fmtCache = new Map();
  function formatter(tz) {
    let f = fmtCache.get(tz);
    if (!f) {
      const opts = { hourCycle: 'h23', weekday: 'long', year: 'numeric', month: 'numeric', day: 'numeric',
        hour: 'numeric', minute: 'numeric', second: 'numeric', timeZoneName: 'short' };
      try { f = new Intl.DateTimeFormat('en-US', Object.assign({ timeZone: tz }, opts)); }
      catch (_) { f = new Intl.DateTimeFormat('en-US', opts); } // bad tz: system zone
      fmtCache.set(tz, f);
    }
    return f;
  }

  const MONTHS = ['January', 'February', 'March', 'April', 'May', 'June', 'July', 'August',
    'September', 'October', 'November', 'December'];

  function zoned(date, tz) {
    const p = {};
    for (const part of formatter(tz).formatToParts(date)) p[part.type] = part.value;
    const hour24 = Number(p.hour) % 24, month = Number(p.month);
    const wall = Date.UTC(Number(p.year), month - 1, Number(p.day), hour24, Number(p.minute), Number(p.second));
    return {
      hour24, hour12: hour24 % 12 || 12, minute: Number(p.minute), second: Number(p.second),
      ampm: hour24 < 12 ? 'AM' : 'PM', weekday: p.weekday, month: MONTHS[month - 1],
      day: Number(p.day), year: Number(p.year), tzAbbr: p.timeZoneName,
      offsetMinutes: Math.round((wall - Math.floor(date.getTime() / 1000) * 1000) / 60000),
    };
  }

  function offsetLabel(fromTz, toTz, date) {
    const d = zoned(date, toTz).offsetMinutes - zoned(date, fromTz).offsetMinutes;
    if (d === 0) return 'Same time';
    const a = Math.abs(d), h = Math.floor(a / 60), m = a % 60;
    return (d < 0 ? '−' : '+') + h + 'h' + (m ? ' ' + m + 'm' : '');
  }

  function formatTime(date, tz, opts) {
    const z = zoned(date, tz), pad = (n) => String(n).padStart(2, '0');
    let digits = pad(z.hour12) + ':' + pad(z.minute);
    if (opts && opts.seconds) digits += ':' + pad(z.second);
    return { digits, ampm: z.ampm };
  }

  const greeting = (h) => (h >= 5 && h <= 11 ? 'Good morning' : h >= 12 && h <= 16 ? 'Good afternoon'
    : h >= 17 && h <= 21 ? 'Good evening' : 'Good night');
  const systemTimeZone = () => Intl.DateTimeFormat().resolvedOptions().timeZone;

  // Regular trading sessions in local minutes, Monday to Friday. Holidays and half days are not
  // covered, so the UI says "regular hours".
  const EXCHANGES = Object.freeze([
    { id: 'nyse', name: 'NYSE', cityId: 'newyork', tz: 'America/New_York', sessions: [[570, 960]] },
    { id: 'lse', name: 'London Stock Exchange', cityId: 'london', tz: 'Europe/London', sessions: [[480, 990]] },
    { id: 'euronext', name: 'Euronext Paris', cityId: 'paris', tz: 'Europe/Paris', sessions: [[540, 1050]] },
    { id: 'tse', name: 'Tokyo Stock Exchange', cityId: 'tokyo', tz: 'Asia/Tokyo', sessions: [[540, 690], [750, 930]] },
    { id: 'hkex', name: 'Hong Kong Exchange', cityId: 'hongkong', tz: 'Asia/Hong_Kong', sessions: [[570, 720], [780, 960]] },
    { id: 'sgx', name: 'Singapore Exchange', cityId: 'singapore', tz: 'Asia/Singapore', sessions: [[540, 720], [780, 1020]] },
    { id: 'dfm', name: 'Dubai Financial Market', cityId: 'dubai', tz: 'Asia/Dubai', sessions: [[600, 900]] },
  ]);
  const WEEKDAYS = ['Sunday', 'Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday'];

  // { state: 'open'|'break'|'closed', changeAt: Date } for the exchange at `date`.
  // changeAt is the next open or close; minute arithmetic ignores a DST jump inside the gap.
  function exchangeStatus(ex, date) {
    const z = zoned(date, ex.tz), now = z.hour24 * 60 + z.minute;
    const at = (days, minute) => new Date(date.getTime() + ((days * 1440 + minute - now) * 60 - z.second) * 1000);
    const wd = WEEKDAYS.indexOf(z.weekday), trading = wd >= 1 && wd <= 5;
    if (trading) {
      for (let i = 0; i < ex.sessions.length; i++) {
        const [open, close] = ex.sessions[i];
        if (now >= open && now < close) return { state: 'open', changeAt: at(0, close) };
        if (now < open) return { state: i > 0 ? 'break' : 'closed', changeAt: at(0, open) };
      }
    }
    for (let d = 1; d <= 7; d++) {
      const nd = (wd + d) % 7;
      if (nd >= 1 && nd <= 5) return { state: 'closed', changeAt: at(d, ex.sessions[0][0]) };
    }
  }
  const exchangesIn = (cityId) => EXCHANGES.filter((e) => e.cityId === cityId);

  const api = { EXCHANGES, exchangeStatus, exchangesIn, CITIES, cityById, subsolarPoint, sunVector, latLonToVector, solarElevation, isDaylight,
    phase, sunTimes, zoned, offsetLabel, formatTime, greeting, systemTimeZone, defaultCityFor };
  if (typeof module !== 'undefined') module.exports = api; else root.OnyxTime = api;
})(this);
