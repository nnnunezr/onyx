'use strict';
// No network: every fetch goes through fake bridges backed by tests/fixtures.
const fs = require('fs');
const path = require('path');
const F = require(path.join(__dirname, '..', 'onyx-feeds.js'));
const I = F._internals;
const fx = (n) => fs.readFileSync(path.join(__dirname, 'fixtures', n), 'utf8');

let failed = 0;
let pending = Promise.resolve(); // tests share module state, so run them one at a time
function test(name, fn) {
  pending = pending.then(() => Promise.resolve().then(fn)).then(() => console.log('ok:   ' + name), (e) => { failed++; console.log('FAIL: ' + name + ' (' + e.message + ')'); });
}
const eq = (a, b, w) => { if (JSON.stringify(a) !== JSON.stringify(b)) throw new Error((w || '') + ' got ' + JSON.stringify(a) + ' want ' + JSON.stringify(b)); };
const ok = (c, w) => { if (!c) throw new Error(w || 'assertion failed'); };

const T0 = Date.parse('2026-12-14T20:00:00Z'); // fixtures were saved at about 19:59Z
function memStore() { const m = {}; return { getItem: (k) => (k in m ? m[k] : null), setItem: (k, v) => { m[k] = v; }, m }; }
function clock(start) { const c = { t: start, now: () => new Date(c.t) }; return c; }
const URLS = [
  ['news/world/rss.xml', 'bbc.xml'], ['aljazeera.com', 'aljazeera.xml'], ['headlines/section/topic/WORLD', 'gnworld.xml'],
  ['headlines/section/topic/BUSINESS', 'gnbiz.xml'], ['rss/search', 'gnsearch.xml'], ['news.google.com/rss?', 'google.xml'], ['feeds.bbci.co.uk/news/rss.xml', 'bbc.xml'],
  ['hn.algolia.com', 'hn.json'], ['api.github.com', 'github.json'], ['theverge.com', 'verge.xml'], ['arstechnica', 'ars.xml'],
];
function fakeFetch(extra) {
  const calls = [];
  const fn = async (url) => {
    calls.push(url);
    if (extra) { const r = extra(url); if (r !== undefined) return r; }
    const hit = URLS.find((u) => url.indexOf(u[0]) !== -1);
    if (!hit) throw new Error('no fixture for ' + url);
    return fx(hit[1]);
  };
  fn.calls = calls;
  return fn;
}
function setup(over) {
  const c = clock(T0), st = memStore(), f = fakeFetch(over && over.extra);
  F.configure(Object.assign({ fetchText: f, market: async () => { throw new Error('no key'); }, now: c.now, storage: st, finnhubGapMs: 0, timeoutMs: 200 }, over && over.cfg));
  return { c, st, f };
}
const story = (o) => Object.assign({ id: o.url, sourceId: 'x', host: 'x', summary: null, image: null, section: 's', topics: [], companies: [], cities: [], regions: [], related: [], breaking: false, published: null }, o);

// ---------- parsing ----------
test('BBC: CDATA title, entity-decoded url, date, thumbnail upgraded to 976', () => {
  const r = I.parseSource(F.sources('world')[0], fx('bbc.xml'));
  eq(r.length, 10);
  ok(/Pelicot/.test(r[0].title) && !/CDATA|</.test(r[0].title), r[0].title);
  eq(r[0].published, Date.parse('Mon, 14 Dec 2026 18:03:33 GMT'));
  ok(r[0].url.indexOf('&at_campaign') > 0 && r[0].url.indexOf('&amp;') === -1);
  ok(/\/standard\/976\/cpsprodpb\//.test(r[0].image) && /^https:/.test(r[0].image), r[0].image);
  eq(r[0].source, 'BBC World');
});
test('Google News: publisher split from title, redirect url kept, no image or summary', () => {
  const r = I.parseSource(F.sources('markets')[0], fx('gnbiz.xml'));
  eq(r[0].title, "White House kicks off probe of Fed's Cook in move that could reshape central bank");
  eq(r[0].source, 'Politico');
  ok(r.every((s) => s.url.indexOf('https://news.google.com/rss/articles/') === 0 && s.image === null && s.summary === null));
  ok(r.every((s) => s.title.indexOf(' - ' + s.source) === -1));
  ok(r[0].published > 0);
});
test('Verge (Atom): href link, published, first img from content, plain summary', () => {
  const r = I.parseSource(F.sources('technology')[0], fx('verge.xml'));
  eq(r[0].url, 'https://www.theverge.com/policy/1055178/fcc-id-required-online-marketplaces-amazon-ebay-aliexpress-temu-etsy-tiktok');
  eq(r[0].published, Date.parse('2026-12-14T14:41:50-05:00'));
  ok(/^https:\/\/platform\.theverge\.com\/.*\.jpg\?quality=90&strip=all/.test(r[0].image), r[0].image);
  ok(r[0].summary.length <= 281 && r[0].summary.indexOf('<') === -1 && r[0].summary.indexOf('&#') === -1);
});
test('Ars: full media:content beats sized thumbnail; description stripped', () => {
  const r = I.parseSource(F.sources('technology')[1], fx('ars.xml'));
  eq(r[0].image, 'https://cdn.arstechnica.net/wp-content/uploads/2026/12/Microsoft_Azure_Storage_Racks.png');
  eq(r[0].summary, 'Tooling and permissions issues led to a delay in automated recovery.');
});
test('Guardian-shaped feed: largest media:content width, entities decoded, html stripped', () => {
  const r = I.parseFeed(fx('guardian.synthetic.xml'));
  eq(r[0].image, 'https://i.guim.co.uk/img/sample/1000.jpg');
  eq(r[0].title, 'Markets & leaders: why the G20 can’t agree');
  eq(r[0].summary, 'Leaders meet again in Miami.');
});
test('Al Jazeera: items without images give null', () => {
  const r = I.parseSource(F.sources('world')[1], fx('aljazeera.xml'));
  eq(r.length, 10); eq(r[0].image, null); ok(/’/.test(r[0].title));
});
test('Numeric and named entities, http images dropped, long summaries clipped', () => {
  eq(I.decode('a &#8217; b &#x41; &amp;amp; &hellip;'), 'a ’ b A &amp; …');
  const xml = '<rss><channel><item><title>T</title><link>https://e.com/a</link><description>' + 'word '.repeat(100) + '</description><media:content url="http://e.com/i.jpg" medium="image"/></item></channel></rss>';
  const s = I.parseSource({ id: 'e', name: 'E', host: 'e.com', kind: 'rss' }, xml)[0];
  ok(s.summary.length <= 281 && /…$/.test(s.summary), s.summary.length);
  eq(s.image, null);
});
test('HN: points and url; GitHub: repo title, stars, language, description', () => {
  const hn = I.parseSource(F.sources('technology')[2], fx('hn.json'));
  eq(hn.length, 10); ok(/ points, \d+ comments on Hacker News$/.test(hn[0].summary)); ok(hn[0].published > 0);
  const gh = I.parseSource(F.sources('technology')[4], fx('github.json'));
  eq(gh[0].title, 'tiann/iDroid'); eq(gh[0].source, 'GitHub'); eq(gh[0].meta.stars, 12868); eq(gh[0].meta.language, 'C++');
  eq(gh[0].summary, "Open an app. You're in iOS.");
});
test('sources(): per section, github url carries the date 7 days back, reading has none', () => {
  setup();
  eq(F.sources('reading').length, 0);
  ok(F.sources('discover').length >= 3 && F.sources('world').length >= 3);
  const g = F.sources('technology').find((s) => s.kind === 'github');
  ok(g.url.indexOf('created:%3E2026-12-07') !== -1, g.url);
  eq(F.SECTIONS.map((s) => s.id), ['discover', 'markets', 'technology', 'business', 'world', 'reading']);
});

// ---------- clustering, breaking, rank ----------
test('cluster: similar titles merge, image-bearing story leads, one entry per publisher', () => {
  const now = Date.parse('2026-12-14T20:00:00Z');
  const a = story({ title: 'Putin tells G20 Ukraine war is not an invasion', source: 'BBC', published: now - 30 * 60000 });
  const b = story({ title: 'Putin tells G20 that Ukraine war is not an invasion', source: 'Reuters', published: now - 20 * 60000, image: 'https://i/x.jpg' });
  const c = story({ title: 'Putin tells G20 Ukraine war is not an invasion', source: 'BBC', published: now - 10 * 60000 });
  const d = story({ title: 'Apple unveils new headset', source: 'Verge', published: now - 5 * 60000 });
  const out = I.cluster([a, b, c, d], now);
  eq(out.length, 2);
  const g = out.find((s) => /Putin/.test(s.title));
  eq(g.source, 'Reuters'); eq(g.related.map((r) => r.source), ['BBC']);
  eq(g.breaking, true);
});
test('cluster: different wording of one event merges on 4+ shared words, unrelated titles do not', () => {
  const now = Date.parse('2026-12-14T20:00:00Z');
  const out = I.cluster([
    story({ title: 'Serbia blast is latest at a European arms factory: What is going on?', source: 'Al Jazeera', published: now - 9e5 }),
    story({ title: 'EU calls for terrorism probe into Serbia arms factory blast', source: 'FT', published: now - 6e5 }),
    story({ title: 'EU adopts sanctions against Iran over supermarket cyber attack', source: 'AP', published: now - 3e5 }),
  ], now);
  eq(out.length, 2);
});
test('breaking needs 2 publishers and a start within 45 minutes', () => {
  const now = Date.parse('2026-12-14T20:00:00Z'), t = 'Earthquake strikes coastal region overnight';
  const two = I.cluster([story({ title: t, source: 'A', published: now - 40 * 60000 }), story({ title: t, source: 'B', published: now - 5 * 60000 })], now);
  eq(two[0].breaking, true);
  const one = I.cluster([story({ title: t, source: 'A', published: now - 5 * 60000 })], now);
  eq(one[0].breaking, false);
  const old = I.cluster([story({ title: t, source: 'A', published: now - 50 * 60000 }), story({ title: t, source: 'B', published: now - 5 * 60000 })], now);
  eq(old[0].breaking, false);
});
test('rank: 3+ publisher cluster within 6 h first, then newest; HN counts as older', () => {
  const now = Date.parse('2026-12-14T20:00:00Z'), H = 3600000;
  const rel = (n) => Array.from({ length: n }, (_, i) => story({ title: 'r' + i, source: 'r' + i }));
  const big = story({ title: 'big', published: now - 5 * H, related: rel(2) });
  const old = story({ title: 'old big', published: now - 8 * H, related: rel(3) });
  const fresh = story({ title: 'fresh', published: now - 1 * 60000 });
  const hn = story({ title: 'hn', published: now - 1.5 * H, sourceId: 'hn' });
  const mid = story({ title: 'mid', published: now - 2 * H });
  eq(F.rank([fresh, old, hn, mid, big], now).map((s) => s.title), ['big', 'fresh', 'mid', 'hn', 'old big']);
});

// ---------- tagging ----------
test('tags: topics, companies, cities, regions; Paris Hilton is not Paris', () => {
  const tag = I.compileTagger();
  const s = tag(story({ title: 'Nvidia and TSMC chip deal lifts Wall Street as the Fed holds interest rates', summary: 'Ransomware hit a Tokyo firm; UAE and Ukraine talks continue.' }));
  for (const t of ['semiconductors', 'mergers', 'central-banks', 'cybersecurity']) ok(s.topics.indexOf(t) !== -1, t + ' in ' + s.topics);
  eq(s.companies.sort(), ['Nvidia', 'TSMC']);
  eq(s.cities.sort(), ['dubai', 'newyork', 'tokyo']);
  ok(s.regions.indexOf('Europe') !== -1 && s.regions.indexOf('Middle East') !== -1 && s.regions.indexOf('Asia') !== -1, s.regions.join());
  eq(tag(story({ title: 'Paris Hilton launches a podcast' })).cities, []);
  eq(tag(story({ title: 'Series A: robot startup raises $20m' })).topics.sort(), ['robotics', 'startups']);
  ok(tag(story({ title: 'airline said' })).topics.indexOf('ai') === -1, 'word match only');
});

// ---------- load, cache, backoff ----------
test('load(world): merges sources, tags, sorts, second call is served from cache', async () => {
  const { f } = setup();
  const a = await F.load('world');
  ok(a.stories.length > 10 && a.errors.length === 0 && a.fromCache === false, 'first: ' + JSON.stringify(a.errors));
  ok(a.stories.every((s) => s.section === 'world' && Array.isArray(s.related)));
  eq(a.updatedAt, T0);
  const n = f.calls.length, b = await F.load('world');
  eq(f.calls.length, n); eq(b.fromCache, true); eq(b.stories.length, a.stories.length);
  await F.load('world', { force: true });
  ok(f.calls.length > n, 'force refetches');
});
test('stale cache is served with fromCache and an error when a fetch fails', async () => {
  let fail = false;
  const { c } = setup({ extra: () => { if (fail) throw new Error('boom'); } });
  const a = await F.load('world');
  fail = true; c.t += 11 * 60000;
  const b = await F.load('world');
  eq(b.fromCache, true); eq(b.stories.length, a.stories.length);
  eq(b.errors.map((e) => e.message), ['boom', 'boom', 'boom']);
});
test('backoff: failing source is skipped, then retried after 1, then 2 minutes', async () => {
  let fail = true;
  const { c, f } = setup({ extra: (u) => { if (u.indexOf('aljazeera') !== -1 && fail) throw new Error('503'); } });
  const aj = () => f.calls.filter((u) => u.indexOf('aljazeera') !== -1).length;
  let r = await F.load('world', { force: true });
  eq(aj(), 1); eq(r.errors.filter((e) => e.sourceId === 'aljazeera').length, 1);
  ok(r.stories.length > 10, 'other sources still resolve');
  c.t += 30000; r = await F.load('world', { force: true });
  eq(aj(), 1, 'skipped during backoff'); ok(/backing off/.test(r.errors[0].message));
  c.t += 31000; await F.load('world', { force: true });
  eq(aj(), 2); // failed again: next wait is 2 minutes
  c.t += 90000; await F.load('world', { force: true });
  eq(aj(), 2);
  fail = false; c.t += 31000; r = await F.load('world', { force: true });
  eq(aj(), 3); eq(r.errors.length, 0);
});
test('backoff and cache persist in storage under onyx-feed:<id>; items capped at 40', async () => {
  const { st } = setup();
  const big = '<rss><channel>' + Array.from({ length: 60 }, (_, i) => '<item><title>Story number ' + i + ' alpha</title><link>https://e.com/' + i + '</link></item>').join('') + '</channel></rss>';
  F.configure({ fetchText: async () => big, now: () => new Date(T0), storage: st });
  await F.load('world');
  const rec = JSON.parse(st.m['onyx-feed:bbc-world']);
  eq(rec.items.length, 40); eq(rec.fetchedAt, T0); eq(rec.fails, 0);
});
test('slow source times out without blocking the rest; quota errors are swallowed', async () => {
  const st = { getItem: () => null, setItem: () => { throw new Error('QuotaExceededError'); } };
  setup({ cfg: { storage: st }, extra: (u) => (u.indexOf('aljazeera') !== -1 ? new Promise(() => {}) : undefined) });
  const r = await F.load('world');
  ok(r.stories.length > 5);
  eq(r.errors.map((e) => [e.sourceId, e.message]), [['aljazeera', 'timeout']]);
});
test('load never throws; unknown and reading sections are empty', async () => {
  setup({ cfg: { fetchText: null } });
  const r = await F.load('world');
  eq(r.stories, []); eq(r.errors.length, 3);
  eq((await F.load('reading')).stories, []);
  eq((await F.load('nope')).errors, []);
});
test('cityHeadlines: Google News search, newest first, max 12, cached 15 min', async () => {
  const { c, f } = setup();
  const a = await F.cityHeadlines('New York');
  ok(a.stories.length > 0 && a.stories.length <= 12 && f.calls[0].indexOf('q=New%20York') !== -1);
  for (let i = 1; i < a.stories.length; i++) ok(a.stories[i - 1].published >= a.stories[i].published, 'order');
  await F.cityHeadlines('New York'); eq(f.calls.length, 1);
  c.t += 16 * 60000; await F.cityHeadlines('New York'); eq(f.calls.length, 2);
});

// ---------- markets ----------
test('NYSE status at known instants', () => {
  eq(I.nyseStatus(new Date('2024-12-16T15:00:00Z')), 'open');
  eq(I.nyseStatus(new Date('2024-12-14T15:00:00Z')), 'closed');
  eq(I.nyseStatus(new Date('2024-12-16T22:00:00Z')), 'closed');
  eq(I.nyseStatus(new Date('2024-12-16T14:29:00Z')), 'closed');
  eq(I.nyseStatus(new Date('2024-12-16T14:30:00Z')), 'open');
  eq(I.nyseStatus(new Date('2024-07-15T13:30:00Z')), 'open'); // summer time
});
test('instrument(): catalog, typed tickers, invalid input; default watchlist resolves', () => {
  eq(F.instrument('stock:tsla').symbol, 'TSLA');
  eq(F.instrument('stock:BRK.B').provider, 'finnhub');
  eq(F.instrument('stock:TOOLONGSYM'), null); eq(F.instrument('x:y'), null);
  ok(F.DEFAULT_WATCHLIST.every((id) => F.instrument(id)));
  ok(!F.INSTRUMENTS.some((i) => i.id === 'fx:USDDOP'));
});
test('Finnhub quotes: fields, status, unknown symbol, order preserved', async () => {
  const seen = [];
  setup({ cfg: {
    now: () => new Date('2024-12-16T15:00:00Z'),
    market: async (r) => {
      if (r.endpoint === 'status') return '{"configured":true}';
      seen.push(r.symbol);
      return r.symbol === 'ZZZZ' ? '{"c":0,"d":null,"dp":null,"h":0,"l":0,"o":0,"pc":0,"t":0}' : '{"c":250.5,"d":2.5,"dp":1.008,"h":251,"l":247,"o":248,"pc":248,"t":1734376800}';
    } } });
  const q = await F.quotes(['etf:SPY', 'stock:ZZZZ', 'stock:AAPL']);
  eq(q.map((x) => x.id), ['etf:SPY', 'stock:ZZZZ', 'stock:AAPL']);
  eq([q[0].price, q[0].change, q[0].dayLow, q[0].dayHigh, q[0].prevClose, q[0].asOf, q[0].status, q[0].delay], [250.5, 2.5, 247, 251, 248, 1734376800000, 'open', 'Real-time']);
  eq(q[0].source.name, 'Finnhub'); eq(q[0].spark, null); eq(q[0].error, null);
  eq(q[1].error, 'Unknown symbol'); eq(q[1].price, null);
  eq(seen, ['SPY', 'ZZZZ', 'AAPL']);
});
test('Finnhub without key: error no key, no quote calls; marketKeyStatus', async () => {
  let quoteCalls = 0;
  setup({ cfg: { market: async (r) => { if (r.endpoint === 'status') return '{"configured":false}'; quoteCalls++; return '{}'; } } });
  const q = await F.quotes(['etf:SPY', 'crypto:BTC-USD']);
  eq(q[0].error, 'no key'); eq(quoteCalls, 0); eq(await F.marketKeyStatus(), false);
  setup({ cfg: { market: async () => { throw new Error('rate limited'); } } });
  eq(await F.marketKeyStatus(), false);
});
test('Finnhub calls are spaced by the gap', async () => {
  const stamps = [];
  setup({ cfg: { finnhubGapMs: 60, market: async (r) => { if (r.endpoint === 'status') return '{"configured":true}'; stamps.push(Date.now()); return '{"c":1,"t":1}'; } } });
  await F.quotes(['stock:AAPL', 'stock:MSFT', 'stock:NVDA']);
  ok(stamps[1] - stamps[0] >= 55 && stamps[2] - stamps[1] >= 55, stamps.join());
});
test('Coinbase quote: 24 h change vs open, 24 hourly closes oldest first, candle time', async () => {
  setup({ extra: (u) => (u.indexOf('/stats') !== -1 ? fx('cb_stats.json') : u.indexOf('/candles') !== -1 ? fx('cb_candles.json') : undefined) });
  const [q] = await F.quotes(['crypto:BTC-USD']);
  const candles = JSON.parse(fx('cb_candles.json'));
  eq(q.price, 46764.61); eq(q.prevClose, 47943.54); eq(q.dayLow, 46418.01); eq(q.dayHigh, 48031.62);
  ok(Math.abs(q.change - (46764.61 - 47943.54)) < 1e-6 && Math.abs(q.changePct - (-2.4590)) < 0.001, q.changePct);
  eq(q.spark.length, 24); eq(q.spark[23], candles[0][4]); eq(q.spark[0], candles[23][4]);
  eq(q.asOf, candles[0][0] * 1000); eq(q.status, '24h'); eq(q.delay, 'Near real-time'); eq(q.source.name, 'Coinbase');
});
test('Coinbase: candles failure keeps the quote, stats failure errors', async () => {
  setup({ extra: (u) => { if (u.indexOf('/candles') !== -1) throw new Error('x'); return fx('cb_stats.json'); } });
  const [a] = await F.quotes(['crypto:ETH-USD']);
  eq(a.spark, null); eq(a.error, null); eq(a.asOf, null);
  setup({ extra: () => { throw new Error('down'); } });
  const [b] = await F.quotes(['crypto:ETH-USD']);
  eq(b.error, 'down'); eq(b.price, null);
});
test('Frankfurter FX: latest vs previous business day, asOf 16:00 CET', async () => {
  const { f } = setup({ extra: (u) => (u.indexOf('frankfurter') !== -1 ? fx('fx_series.json') : undefined) });
  const [q] = await F.quotes(['fx:EURUSD']);
  eq(q.price, 1.0754); eq(q.prevClose, 1.082); eq(q.change, -0.0066); eq(q.currency, 'USD');
  eq(q.asOf, Date.parse('2026-12-14T15:00:00Z')); eq(q.delay, 'ECB reference, daily');
  ok(/from=EUR&to=USD/.test(f.calls[0]) && /v1\/2026-12-04\.\./.test(f.calls[0]), f.calls[0]);
  eq(q.source.name, 'European Central Bank via Frankfurter');
});
test('Treasury yields: previous row for change, falls back to previous month when the month is new', async () => {
  const { f } = setup({ extra: (u) => (u.indexOf('treasury.gov') !== -1 ? fx('treasury.csv') : undefined) });
  const q = await F.quotes(['yield:US10Y', 'yield:US2Y']);
  eq(q[0].price, 4.88); eq(q[0].prevClose, 4.93); eq(q[0].change, -0.05); eq(q[0].asOf, Date.UTC(2026, 11, 11));
  eq(q[1].price, 4.74); eq(q[0].delay, 'US Treasury, daily close'); eq(q[0].source.name, 'U.S. Department of the Treasury');
  eq(f.calls.length, 1, 'csv shared by both yields');
  ok(/all\/202612\?type=daily_treasury_yield_curve&field_tdr_date_value_month=202612&page&_format=csv/.test(f.calls[0]));
  const lines = fx('treasury.csv').split('\n');
  const one = lines.slice(0, 2).join('\n'), prevMonth = lines[0] + '\n' + lines[2].replace('12/10/2026', '11/28/2026');
  const c = setup({ extra: (u) => (u.indexOf('/202612?') !== -1 ? one : prevMonth) });
  c.c.t = Date.parse('2026-12-01T12:00:00Z');
  const [r] = await F.quotes(['yield:US10Y']);
  eq(c.f.calls.length, 2); ok(/\/202611\?/.test(c.f.calls[1]), c.f.calls[1]); eq(r.change, -0.05);
});
test('quotes are cached 60 s and failures are not cached; unknown instrument reported', async () => {
  let n = 0, down = true;
  const { c } = setup({ extra: (u) => { n++; if (down) throw new Error('down'); return u.indexOf('/stats') !== -1 ? fx('cb_stats.json') : '[]'; } });
  await F.quotes(['crypto:BTC-USD']); const failedCalls = n;
  down = false; await F.quotes(['crypto:BTC-USD']); ok(n > failedCalls, 'retried after failure');
  const before = n; await F.quotes(['crypto:BTC-USD']); eq(n, before);
  c.t += 61000; await F.quotes(['crypto:BTC-USD']); ok(n > before);
  eq((await F.quotes(['nope']))[0].error, 'Unknown instrument');
});
test('no em dashes in the module', () => {
  ok(fs.readFileSync(path.join(__dirname, '..', 'onyx-feeds.js'), 'utf8').indexOf(String.fromCharCode(0x2014)) === -1);
});

pending.then(() => {
  console.log(failed ? failed + ' FAILED' : 'ALL PASS');
  process.exit(failed ? 1 : 0);
});
