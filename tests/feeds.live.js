'use strict';
// Live smoke check, NOT part of the test suite: node tests/feeds.live.js
// Loads every section through real curl and prints counts, errors and 3 sample stories.
const { execFile } = require('child_process');
const F = require('../onyx-feeds.js');

const fetchText = (url) => new Promise((resolve, reject) => {
  execFile('curl', ['-sL', '--fail', '-m', '10', url], { maxBuffer: 20e6 }, (err, out) => (err ? reject(new Error('curl ' + (err.code || err.message))) : resolve(out)));
});
const store = {}; // keep the smoke run off any real storage
F.configure({ fetchText, market: async () => { throw new Error('no key'); }, storage: { getItem: (k) => store[k] || null, setItem: (k, v) => { store[k] = v; } } });

(async () => {
  for (const sec of F.SECTIONS.filter((s) => s.id !== 'reading')) {
    const r = await F.load(sec.id);
    console.log('\n== ' + sec.id + ': ' + r.stories.length + ' stories after clustering, fromCache=' + r.fromCache);
    for (const s of F.sources(sec.id)) {
      const rec = JSON.parse(store['onyx-feed:' + s.id] || 'null');
      console.log('   ' + s.id.padEnd(13) + (rec && rec.items.length ? rec.items.length + ' items' : 'NONE'));
    }
    r.errors.forEach((e) => console.log('   ERROR ' + e.sourceId + ': ' + e.message));
    r.stories.slice(0, 3).forEach((s) => console.log('   - [' + s.source + '] ' + s.title.slice(0, 90) + ' | img=' + (s.image ? 'yes' : 'no') + ' related=' + s.related.length + ' breaking=' + s.breaking + ' topics=' + s.topics.join(',')));
  }
  const c = await F.cityHeadlines('Tokyo');
  console.log('\n== cityHeadlines(Tokyo): ' + c.stories.length + ' stories, errors=' + c.errors.length + (c.stories[0] ? ' first: ' + c.stories[0].title.slice(0, 80) : ''));
  const q = await F.quotes(['crypto:BTC-USD', 'fx:EURUSD', 'fx:USDJPY', 'fx:GBPUSD', 'yield:US10Y', 'etf:SPY']);
  console.log('\n== quotes');
  q.forEach((x) => console.log('   ' + x.id.padEnd(15) + (x.error ? 'ERROR ' + x.error : x.price + ' chg=' + x.change + ' asOf=' + new Date(x.asOf).toISOString() + ' spark=' + (x.spark ? x.spark.length : null))));
})();
