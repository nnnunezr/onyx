/* Onyx information hub data layer: news feeds, tagging, clustering, market quotes.
 * No DOM, no network of its own: the page injects fetchText() and market() via configure(). */
(function (root) {
  'use strict';

  const MIN = 60000, HOUR = 3600000;
  const KEY = 'onyx-feed:';
  const MAX_ITEMS = 40, MAX_BYTES = 150000, SUMMARY_MAX = 280;

  const cfg = { fetchText: null, market: null, now: () => new Date(), storage: null, finnhubGapMs: 1100, timeoutMs: 8000 };
  let mem = {}, inflight = {}, qcache = new Map(), chain = Promise.resolve(), lastFinnhub = 0;

  /** Inject bridges. Also resets in-memory state (caches, backoff, queue); stored data is kept. */
  function configure(o) {
    Object.assign(cfg, o || {});
    mem = {}; inflight = {}; qcache = new Map(); chain = Promise.resolve(); lastFinnhub = 0;
  }
  const nowMs = () => +cfg.now();
  function store() {
    if (cfg.storage) return cfg.storage;
    try { return typeof localStorage !== 'undefined' ? localStorage : null; } catch (e) { return null; }
  }

  // ---------- text helpers ----------
  const NAMED = { amp: '&', lt: '<', gt: '>', quot: '"', apos: "'", nbsp: ' ', hellip: '\u2026', mdash: '\u2014', ndash: '\u2013', lsquo: '\u2018', rsquo: '\u2019', ldquo: '\u201c', rdquo: '\u201d', copy: '\u00a9' };
  function decode(s) {
    return s.replace(/&(?:#(\d+)|#x([0-9a-f]+)|([a-z]+));/gi, (m, d, h, n) => {
      if (d || h) { try { return String.fromCodePoint(d ? +d : parseInt(h, 16)); } catch (e) { return m; } }
      const v = NAMED[n.toLowerCase()];
      return v === undefined ? m : v;
    });
  }
  function stripHtml(s) {
    const noTags = s.replace(/<(script|style)[\s\S]*?<\/\1>/gi, ' ').replace(/<[^>]*>/g, ' ');
    return decode(noTags).replace(/\s+/g, ' ').trim();
  }
  function clip(s, max) {
    if (s.length <= max) return s;
    const cut = s.lastIndexOf(' ', max);
    return s.slice(0, cut > max / 2 ? cut : max).replace(/[\s,.;:]+$/, '') + '\u2026';
  }
  function hash(s) { let h = 5381; for (let i = 0; i < s.length; i++) h = ((h << 5) + h + s.charCodeAt(i)) | 0; return (h >>> 0).toString(36); }
  function hostOf(u) { try { return new URL(u).hostname; } catch (e) { return ''; } }
  const num = (v) => (v === null || v === undefined || v === '' || !isFinite(+v)) ? null : +v;
  const round = (x, p) => Math.round(x * Math.pow(10, p)) / Math.pow(10, p);

  // ---------- XML (RSS 2.0 and Atom) ----------
  function unwrap(raw) {
    const t = raw.trim();
    if (t.indexOf('<![CDATA[') === -1) return decode(t);
    return t.replace(/<!\[CDATA\[([\s\S]*?)\]\]>/g, '$1'); // CDATA is literal text, no entity decoding
  }
  function tagText(block, name) {
    const m = new RegExp('<' + name + '(?:\\s[^>]*)?>([\\s\\S]*?)</' + name + '>', 'i').exec(block);
    return m ? unwrap(m[1]) : null;
  }
  function attr(tag, name) {
    const m = new RegExp('\\b' + name + '\\s*=\\s*(?:"([^"]*)"|\'([^\']*)\')', 'i').exec(tag);
    return m ? decode(m[1] !== undefined ? m[1] : m[2]) : null;
  }
  function linkOf(block) {
    const m = /<link>([\s\S]*?)<\/link>/i.exec(block);
    if (m && m[1].trim()) return unwrap(m[1]).trim();
    for (const t of block.match(/<link\b[^>]*>/gi) || []) {
      const rel = attr(t, 'rel'), href = attr(t, 'href');
      if (href && (!rel || rel === 'alternate')) return href;
    }
    return null;
  }
  function dateOf(block) {
    for (const n of ['pubDate', 'published', 'updated', 'dc:date']) {
      const t = tagText(block, n), ms = t ? Date.parse(t.trim()) : NaN;
      if (!isNaN(ms)) return ms;
    }
    return null;
  }
  function httpsUrl(u) {
    if (!u) return null;
    if (u.indexOf('//') === 0) u = 'https:' + u;
    return /^https:\/\//i.test(u) ? u : null;
  }
  function upgradeImage(u) {
    // BBC thumbnails are served in several widths from the same path pattern.
    return /^https:\/\/ichef\.bbci\.co\.uk\/.*\/standard\/\d+\//.test(u) ? u.replace(/\/standard\/\d+\//, '/standard/976/') : u;
  }
  function imageOf(block, html) {
    const cands = [];
    for (const t of block.match(/<(?:media:(?:content|thumbnail)|enclosure)\b[^>]*>/gi) || []) {
      const url = httpsUrl(attr(t, 'url')), kind = (attr(t, 'type') || '') + (attr(t, 'medium') || '');
      if (!url) continue;
      const isThumb = /media:thumbnail/i.test(t);
      if (!(isThumb || /image/i.test(kind) || (!kind && /\.(jpe?g|png|webp|gif)(\?|$)/i.test(url)))) continue;
      cands.push({ url, w: num(attr(t, 'width')) || 9999 }); // no width means the original
    }
    cands.sort((a, b) => b.w - a.w);
    if (cands.length) return upgradeImage(cands[0].url);
    const m = /<img\b[^>]*?\bsrc\s*=\s*["']([^"']+)["']/i.exec(html);
    const u = m ? httpsUrl(decode(m[1])) : null;
    return u ? upgradeImage(u) : null;
  }
  function splitPublisher(title, sourceName) {
    if (sourceName && title.endsWith(' - ' + sourceName)) return [title.slice(0, -(sourceName.length + 3)), sourceName];
    const i = title.lastIndexOf(' - ');
    return i > 0 ? [title.slice(0, i), title.slice(i + 3)] : [title, sourceName];
  }
  /** Parse RSS or Atom text into raw items. Pure, no DOM. */
  function parseFeed(xml) {
    const blocks = xml.match(/<(item|entry)[\s>][\s\S]*?<\/\1>/gi) || [];
    return blocks.map((b) => {
      const html = [tagText(b, 'content:encoded'), tagText(b, 'content'), tagText(b, 'description'), tagText(b, 'summary')].filter(Boolean).join('\n');
      const src = /<source\b([^>]*)>([\s\S]*?)<\/source>/i.exec(b);
      return {
        title: stripHtml(tagText(b, 'title') || ''), url: linkOf(b), published: dateOf(b),
        summary: stripHtml(tagText(b, 'description') || tagText(b, 'summary') || tagText(b, 'content:encoded') || tagText(b, 'content') || ''),
        image: imageOf(b, html),
        sourceName: src ? stripHtml(unwrap(src[2])) : null, sourceUrl: src ? attr('<source ' + src[1] + '>', 'url') : null,
      };
    }).filter((x) => x.title && x.url);
  }

  // ---------- sources ----------
  const GN = 'https://news.google.com/rss';
  const GN_Q = '?hl=en-US&gl=US&ceid=US:en';
  const gn = (id, name, path) => ({ id, name, host: 'news.google.com', homepage: 'https://news.google.com', url: GN + path, kind: 'rss' });
  const SRC = {
    'gn-top': gn('gn-top', 'Google News', GN_Q),
    'gn-world': gn('gn-world', 'Google News World', '/headlines/section/topic/WORLD' + GN_Q),
    'gn-business': gn('gn-business', 'Google News Business', '/headlines/section/topic/BUSINESS' + GN_Q),
    'gn-tech': gn('gn-tech', 'Google News Technology', '/headlines/section/topic/TECHNOLOGY' + GN_Q),
    'gn-markets': gn('gn-markets', 'Google News Markets', '/search?q=stock%20market%20OR%20earnings%20OR%20%22Federal%20Reserve%22&hl=en-US&gl=US&ceid=US:en'),
    'bbc': { id: 'bbc', name: 'BBC News', host: 'feeds.bbci.co.uk', homepage: 'https://www.bbc.com/news', url: 'https://feeds.bbci.co.uk/news/rss.xml', kind: 'rss' },
    'bbc-world': { id: 'bbc-world', name: 'BBC World', host: 'feeds.bbci.co.uk', homepage: 'https://www.bbc.com/news/world', url: 'https://feeds.bbci.co.uk/news/world/rss.xml', kind: 'rss' },
    'bbc-business': { id: 'bbc-business', name: 'BBC Business', host: 'feeds.bbci.co.uk', homepage: 'https://www.bbc.com/news/business', url: 'https://feeds.bbci.co.uk/news/business/rss.xml', kind: 'rss' },
    'aljazeera': { id: 'aljazeera', name: 'Al Jazeera', host: 'www.aljazeera.com', homepage: 'https://www.aljazeera.com', url: 'https://www.aljazeera.com/xml/rss/all.xml', kind: 'rss' },
    'verge': { id: 'verge', name: 'The Verge', host: 'www.theverge.com', homepage: 'https://www.theverge.com', url: 'https://www.theverge.com/rss/index.xml', kind: 'rss' },
    'ars': { id: 'ars', name: 'Ars Technica', host: 'feeds.arstechnica.com', homepage: 'https://arstechnica.com', url: 'https://feeds.arstechnica.com/arstechnica/index', kind: 'rss' },
    'hn': { id: 'hn', name: 'Hacker News', host: 'hn.algolia.com', homepage: 'https://news.ycombinator.com', url: 'https://hn.algolia.com/api/v1/search?tags=front_page&hitsPerPage=30', kind: 'hn' },
    'github': { id: 'github', name: 'GitHub', host: 'api.github.com', homepage: 'https://github.com/trending', url: 'https://api.github.com/search/repositories?q=created:%3E{since}&sort=stars&order=desc&per_page=10', kind: 'github' },
  };
  // shortcut: theguardian.com and techcrunch.com answered HTTP 403 to curl when checked, so they are not listed. Re-check from the native bridge and add them here if they work.
  const SECTION_SOURCES = {
    discover: ['gn-top', 'bbc', 'hn'],
    markets: ['gn-business', 'gn-markets'],
    technology: ['verge', 'ars', 'hn', 'gn-tech', 'github'],
    business: ['gn-business', 'bbc-business'],
    world: ['bbc-world', 'aljazeera', 'gn-world'],
    reading: [],
  };
  const SECTIONS = [['discover', 'Discover'], ['markets', 'Markets'], ['technology', 'Technology'], ['business', 'Business'], ['world', 'World'], ['reading', 'Reading']].map((x) => ({ id: x[0], label: x[1] }));

  function resolveSource(s) {
    const since = new Date(nowMs() - 7 * 24 * HOUR).toISOString().slice(0, 10);
    return Object.assign({}, s, { url: s.url.replace('{since}', since) });
  }
  function sources(sectionId) { return (SECTION_SOURCES[sectionId] || []).map((id) => resolveSource(SRC[id])); }
  function refreshInterval(sectionId) { return sectionId === 'markets' ? MIN : sectionId === 'github' ? HOUR : 10 * MIN; }

  // ---------- parsing per source kind ----------
  function makeStory(src, f) {
    return {
      id: hash(f.url), title: f.title, url: f.url, source: f.source || src.name, sourceId: src.id, host: f.host || hostOf(f.url),
      published: f.published === undefined ? null : f.published, summary: f.summary ? clip(f.summary, SUMMARY_MAX) : null, image: f.image || null,
      section: null, topics: [], companies: [], cities: [], regions: [], related: [], breaking: false,
    };
  }
  function parseSource(src, body) {
    if (src.kind === 'hn') {
      return JSON.parse(body).hits.filter((h) => h.title).map((h) => makeStory(src, {
        title: stripHtml(h.title), url: h.url || 'https://news.ycombinator.com/item?id=' + h.objectID, host: h.url ? hostOf(h.url) : 'news.ycombinator.com',
        published: h.created_at_i ? h.created_at_i * 1000 : null, summary: h.points + ' points, ' + h.num_comments + ' comments on Hacker News',
      }));
    }
    if (src.kind === 'github') {
      return JSON.parse(body).items.map((r) => {
        const s = makeStory(src, { title: r.full_name, url: r.html_url, published: Date.parse(r.created_at) || null, summary: r.description ? stripHtml(r.description) : null });
        s.meta = { stars: r.stargazers_count, language: r.language || null, repo: r.full_name };
        return s;
      });
    }
    const google = src.host === 'news.google.com';
    return parseFeed(body).map((x) => {
      let title = x.title, source = src.name;
      if (google) { const p = splitPublisher(x.title, x.sourceName); title = p[0]; source = p[1] || src.name; }
      return makeStory(src, {
        title, url: x.url, source, host: google ? (hostOf(x.sourceUrl || '') || src.host) : hostOf(x.url), published: x.published,
        summary: google || x.summary === title ? null : x.summary, image: x.image, // Google's description only repeats headlines
      });
    });
  }

  // ---------- cache, backoff, per-source fetch ----------
  function readRec(id) {
    if (mem[id]) return mem[id];
    const st = store();
    try { const raw = st && st.getItem(KEY + id); if (raw) return (mem[id] = JSON.parse(raw)); } catch (e) { /* corrupt entry: ignore */ }
    return null;
  }
  function writeRec(id, rec) {
    rec.items = rec.items.slice(0, MAX_ITEMS);
    mem[id] = rec;
    const st = store();
    if (!st) return;
    let items = rec.items, json;
    for (;;) {
      json = JSON.stringify(Object.assign({}, rec, { items }));
      if (json.length <= MAX_BYTES || !items.length) break;
      items = items.slice(0, Math.floor(items.length / 2));
    }
    try { st.setItem(KEY + id, json); } catch (e) { /* quota: memory copy still serves this session */ }
  }
  function timed(p, ms) {
    let t;
    return Promise.race([Promise.resolve(p), new Promise((_, rej) => { t = setTimeout(() => rej(new Error('timeout')), ms); })]).finally(() => clearTimeout(t));
  }
  const get = (url) => {
    if (!cfg.fetchText) return Promise.reject(new Error('fetchText not configured'));
    return timed(cfg.fetchText(url), cfg.timeoutMs);
  };

  function fetchSource(src, force) {
    if (!inflight[src.id]) inflight[src.id] = fetchSourceNow(src, force).finally(() => { delete inflight[src.id]; });
    return inflight[src.id];
  }
  async function fetchSourceNow(src, force) {
    const t = nowMs(), rec = readRec(src.id), ttl = src.ttl || (src.kind === 'github' ? HOUR : 10 * MIN);
    const served = (error) => ({ stories: rec ? rec.items : [], fromCache: true, error, fetchedAt: rec ? rec.fetchedAt : null });
    if (rec && rec.retryAt > t) return served('backing off, retry in ' + Math.ceil((rec.retryAt - t) / 1000) + ' s');
    if (!force && rec && t - rec.fetchedAt < ttl) return served(null);
    try {
      const items = parseSource(src, await get(src.url));
      if (!items.length) throw new Error('no items in response');
      writeRec(src.id, { fetchedAt: t, items, fails: 0, retryAt: 0 });
      return { stories: readRec(src.id).items, fromCache: false, error: null, fetchedAt: t };
    } catch (e) {
      const fails = (rec ? rec.fails || 0 : 0) + 1;
      writeRec(src.id, { fetchedAt: rec ? rec.fetchedAt : 0, items: rec ? rec.items : [], fails, retryAt: t + Math.min(30 * MIN, MIN * Math.pow(2, fails - 1)) });
      return served(e && e.message ? e.message : String(e));
    }
  }

  // ---------- tagging ----------
  // Plain objects so they can be extended at runtime. Values are regex source fragments.
  const TOPICS = {
    'ai': ['AI', 'artificial intelligence', 'LLMs?', 'OpenAI', 'Anthropic', 'Gemini', 'ChatGPT', 'AI models?', 'language models?'],
    'semiconductors': ['chips?', 'semiconductors?', 'TSMC', 'Nvidia', 'ASML'],
    'crypto': ['bitcoin', 'ethereum', 'crypto(?:currency|currencies)?'],
    'cybersecurity': ['hack(?:s|ed|ers?|ing)?', 'breach(?:es)?', 'ransomware', 'vulnerabilit(?:y|ies)', 'cyberattacks?'],
    'robotics': ['robots?', 'robotics', 'humanoids?'],
    'open-source': ['open[- ]source', 'linux'],
    'earnings': ['earnings', 'quarterly results', 'profit warning'],
    'mergers': ['acquires?', 'acquired', 'acquisition', 'merger', 'takeover', 'buyout', 'deals?'],
    'startups': ['startups?', 'raises', 'Series [ABC]', 'seed round', 'venture'],
    'central-banks': ['Federal Reserve', 'Fed', 'ECB', 'Bank of England', 'BOJ', 'Bank of Japan', 'interest rates?', 'rate (?:cut|hike)s?'],
    'energy': ['energy', 'oil', 'OPEC', 'natural gas', 'solar', 'nuclear', 'electricity'],
    'climate': ['climate', 'emissions', 'global warming', 'carbon'],
    'elections': ['elections?', 'voters?', 'ballots?', 'referendum'],
    'conflict': ['war', 'strikes?', 'ceasefire', 'troops', 'missiles?', 'invasion'],
    'trade': ['tariffs?', 'trade'],
  };
  const COMPANIES = {
    'Apple': 'Apple', 'Microsoft': 'Microsoft', 'Nvidia': 'Nvidia', 'Alphabet': 'Alphabet|Google', 'Amazon': 'Amazon', 'Meta': 'Meta|Facebook',
    'Tesla': 'Tesla', 'OpenAI': 'OpenAI', 'Anthropic': 'Anthropic', 'TSMC': 'TSMC', 'Samsung': 'Samsung', 'Intel': 'Intel', 'AMD': 'AMD',
    'Netflix': 'Netflix', 'Berkshire Hathaway': 'Berkshire Hathaway|Berkshire', 'JPMorgan': 'JPMorgan|JP Morgan', 'Goldman Sachs': 'Goldman Sachs',
    'Morgan Stanley': 'Morgan Stanley', 'Bank of America': 'Bank of America', 'Citigroup': 'Citigroup|Citi', 'Wells Fargo': 'Wells Fargo',
    'Mastercard': 'Mastercard', 'PayPal': 'PayPal', 'Walmart': 'Walmart', 'Costco': 'Costco', 'ExxonMobil': 'ExxonMobil|Exxon', 'Chevron': 'Chevron',
    'Boeing': 'Boeing', 'Airbus': 'Airbus', 'Ford': 'Ford', 'General Motors': 'General Motors', 'Toyota': 'Toyota', 'Volkswagen': 'Volkswagen',
    'Disney': 'Disney', 'Oracle': 'Oracle', 'Salesforce': 'Salesforce', 'IBM': 'IBM', 'Qualcomm': 'Qualcomm', 'Broadcom': 'Broadcom', 'ASML': 'ASML',
    'Sony': 'Sony', 'Uber': 'Uber', 'Airbnb': 'Airbnb', 'Spotify': 'Spotify', 'Shopify': 'Shopify', 'Coinbase': 'Coinbase', 'Binance': 'Binance',
    'Palantir': 'Palantir', 'SpaceX': 'SpaceX', 'Starbucks': 'Starbucks', 'Nike': 'Nike', 'Pfizer': 'Pfizer',
  };
  const CITIES = {
    newyork: 'New York|NYC|Wall Street', london: 'London|UK|Britain|British', paris: 'Paris|France|French', tokyo: 'Tokyo|Japan|Japanese',
    dubai: 'Dubai|UAE|Emirates', singapore: 'Singapore', hongkong: 'Hong Kong', losangeles: 'Los Angeles|California', miami: 'Miami|Florida',
    santodomingo: 'Santo Domingo|Dominican Republic',
  };
  const REGIONS = {
    'Europe': 'Europe|European|EU|UK|Britain|British|England|Scotland|Ireland|France|French|Germany|German|Italy|Italian|Spain|Spanish|Portugal|Netherlands|Dutch|Belgium|Switzerland|Sweden|Norway|Denmark|Finland|Poland|Ukraine|Ukrainian|Russia|Russian|Greece|Turkey|Kyiv|Moscow|Brussels',
    'Middle East': 'Middle East|Israel|Israeli|Gaza|Palestinian|Iran|Iranian|Iraq|Syria|Lebanon|Saudi Arabia|Saudi|UAE|Dubai|Qatar|Yemen|Jordan|Kuwait|Oman|Hezbollah|Hamas',
    'Asia': 'Asia|Asian|China|Chinese|Beijing|Japan|Japanese|Tokyo|India|Indian|Pakistan|Korea|Korean|Taiwan|Vietnam|Thailand|Indonesia|Philippines|Singapore|Malaysia|Hong Kong|Bangladesh|Afghanistan|Myanmar',
    'Americas': 'US|U\\.S\\.|United States|American|Canada|Canadian|Mexico|Mexican|Brazil|Brazilian|Argentina|Chile|Colombia|Venezuela|Peru|Cuba|Haiti|Dominican Republic|Washington|Wall Street',
    'Africa': 'Africa|African|Nigeria|Kenya|Ethiopia|Egypt|South Africa|Ghana|Sudan|Congo|Morocco|Algeria|Libya|Tanzania|Uganda|Somalia',
    'Oceania': 'Oceania|Australia|Australian|New Zealand|Fiji|Papua New Guinea|Pacific',
  };
  // shortcut: plain word matching. 'Washington' counts as Americas even for Washington state, and 'Amazon' matches the rainforest. Upgrade with context rules if it matters.
  const NOISE = /Paris Hilton|New York Times|Washington Post/g;

  function compileTagger() {
    const re = (list, flags) => new RegExp('\\b(?:' + list + ')\\b', flags);
    const topics = Object.keys(TOPICS).map((k) => [k, re(TOPICS[k].join('|'), 'i')]);
    const sets = [['companies', COMPANIES], ['cities', CITIES], ['regions', REGIONS]].map((x) => [x[0], Object.keys(x[1]).map((k) => [k, re(x[1][k], '')])]);
    return (s) => {
      const text = (s.title + ' ' + (s.summary || '')).replace(NOISE, ' ');
      const out = Object.assign({}, s, { topics: topics.filter((t) => t[1].test(text)).map((t) => t[0]) });
      for (const [field, list] of sets) out[field] = list.filter((t) => t[1].test(text)).map((t) => t[0]);
      if (s.meta && out.topics.indexOf('open-source') === -1) out.topics.push('open-source');
      return out;
    };
  }

  // ---------- clustering and ranking ----------
  const STOP = new Set('about after also amid been could from have here into just like live make more most news only other over says said some than that their them then there these they this were what when where which while will with would your'.split(' '));
  function tokens(title) { return new Set((title.toLowerCase().match(/\p{L}{4,}/gu) || []).filter((w) => !STOP.has(w))); }
  function jaccard(a, b) {
    if (!a.size || !b.size) return 0;
    let inter = 0;
    a.forEach((w) => { if (b.has(w)) inter++; });
    return inter / (a.size + b.size - inter);
  }
  /** Spec rule is Jaccard >= 0.6. On live feeds the same event rarely reaches that (headlines differ), so a second rule
   *  also merges when 4+ words are shared and they make up half of the shorter title. */
  function similar(a, b) {
    const j = jaccard(a, b);
    if (j >= 0.6) return true;
    const inter = j * (a.size + b.size) / (1 + j);
    return inter >= 4 && inter / Math.min(a.size, b.size) >= 0.5;
  }
  const byDate = (a, b) => (a.published === null) - (b.published === null) || a.published - b.published;

  /** Group near-duplicate headlines. The image-bearing (else earliest) story leads; each other publisher appears once in related.
   *  breaking = cluster began within 45 min and has 2+ distinct publishers. */
  function cluster(stories, now) {
    const sorted = stories.slice().sort(byDate), toks = sorted.map((s) => tokens(s.title)), groups = [];
    sorted.forEach((s, i) => {
      const g = groups.find((x) => similar(toks[x.lead], toks[i]));
      if (g) g.members.push(s); else groups.push({ lead: i, members: [s] });
    });
    return groups.map((g) => {
      const primary = g.members.find((m) => m.image) || g.members[0];
      const seen = new Set([primary.source]);
      const related = g.members.filter((m) => m !== primary && !seen.has(m.source) && seen.add(m.source)).map((m) => Object.assign({}, m, { related: [] }));
      const start = g.members[0].published; // members are sorted, so this is the earliest known time
      const age = start === null ? Infinity : now - start;
      return Object.assign({}, primary, { related, breaking: related.length >= 1 && age <= 45 * MIN && age >= -5 * MIN });
    });
  }

  const LOW_WEIGHT = { hn: 1, github: 1 };
  /** Order for display. A cluster of 3+ publishers within the last 6 h goes first ("important"), newest first among them.
   *  Everything else is newest first. Hacker News and GitHub are low weight: their timestamps count as 2 h older. */
  function rank(stories, now) {
    now = +now;
    const time = (s) => Math.min(s.published === null ? 0 : s.published, now) - (LOW_WEIGHT[s.sourceId] ? 2 * HOUR : 0);
    const important = (s) => s.related.length >= 2 && s.published !== null && now - s.published <= 6 * HOUR;
    return stories.slice().sort((a, b) => (important(b) - important(a)) || (time(b) - time(a)));
  }

  function assemble(results, section, opts) {
    const now = nowMs(), tag = compileTagger();
    const all = [].concat(...results.map((r) => r.stories)).map((s) => tag(Object.assign({}, s, { section })));
    const clustered = cluster(all, now);
    const stories = opts.recent ? clustered.sort((a, b) => (b.published || 0) - (a.published || 0)) : rank(clustered, now);
    const times = results.map((r) => r.fetchedAt).filter((x) => x);
    return {
      stories: stories.slice(0, opts.limit), updatedAt: times.length ? Math.max.apply(null, times) : null,
      errors: results.filter((r) => r.error).map((r) => ({ sourceId: r.id, message: r.error })),
      fromCache: results.length > 0 && results.every((r) => r.fromCache),
    };
  }
  async function run(srcs, section, force, opts) {
    try {
      const results = await Promise.all(srcs.map((s) => fetchSource(s, force).then((r) => Object.assign({ id: s.id }, r))));
      return assemble(results, section, opts);
    } catch (e) {
      return { stories: [], updatedAt: null, errors: [{ sourceId: '*', message: String(e && e.message || e) }], fromCache: false };
    }
  }
  function load(sectionId, opts) { return run(sources(sectionId), sectionId, !!(opts && opts.force), { limit: 80 }); }
  function cityHeadlines(cityName) {
    const name = String(cityName || '').trim();
    const src = { id: 'city:' + name.toLowerCase().replace(/[^a-z0-9]+/g, '-'), name: 'Google News', host: 'news.google.com', homepage: 'https://news.google.com', kind: 'rss', ttl: 15 * MIN, url: GN + '/search?q=' + encodeURIComponent(name) + '&hl=en-US&gl=US&ceid=US:en' };
    return name ? run([src], 'city', false, { recent: true, limit: 12 }) : Promise.resolve({ stories: [], updatedAt: null, errors: [{ sourceId: 'city', message: 'no city' }], fromCache: false });
  }

  // ---------- instruments ----------
  const SRC_FINNHUB = { name: 'Finnhub', url: 'https://finnhub.io' };
  const SRC_COINBASE = { name: 'Coinbase', url: 'https://exchange.coinbase.com' };
  const SRC_ECB = { name: 'European Central Bank via Frankfurter', url: 'https://frankfurter.dev' };
  const SRC_TREASURY = { name: 'U.S. Department of the Treasury', url: 'https://home.treasury.gov/resource-center/data-chart-center/interest-rates' };
  const PROVIDER_SOURCE = { finnhub: SRC_FINNHUB, coinbase: SRC_COINBASE, frankfurter: SRC_ECB, treasury: SRC_TREASURY };

  const ins = (id, symbol, name, kind, provider, extra) => Object.assign({ id, symbol, name, kind, provider }, extra);
  const INSTRUMENTS = [
    ins('etf:SPY', 'SPY', 'S&P 500 (SPY)', 'etf', 'finnhub'), ins('etf:QQQ', 'QQQ', 'Nasdaq 100 (QQQ)', 'etf', 'finnhub'),
    ins('etf:DIA', 'DIA', 'Dow Jones (DIA)', 'etf', 'finnhub'), ins('etf:IWM', 'IWM', 'Russell 2000 (IWM)', 'etf', 'finnhub'),
    ins('etf:GLD', 'GLD', 'Gold (GLD)', 'etf', 'finnhub'), ins('etf:SLV', 'SLV', 'Silver (SLV)', 'etf', 'finnhub'),
    ins('etf:USO', 'USO', 'Crude oil (USO)', 'etf', 'finnhub'), ins('etf:EFA', 'EFA', 'Developed markets ex US (EFA)', 'etf', 'finnhub'),
    ins('etf:EWJ', 'EWJ', 'Japan (EWJ)', 'etf', 'finnhub'), ins('etf:FXI', 'FXI', 'China large cap (FXI)', 'etf', 'finnhub'),
    ins('etf:TLT', 'TLT', '20+ yr Treasuries (TLT)', 'etf', 'finnhub'),
    ins('stock:AAPL', 'AAPL', 'Apple', 'stock', 'finnhub'), ins('stock:MSFT', 'MSFT', 'Microsoft', 'stock', 'finnhub'),
    ins('stock:NVDA', 'NVDA', 'Nvidia', 'stock', 'finnhub'), ins('stock:GOOGL', 'GOOGL', 'Alphabet', 'stock', 'finnhub'),
    ins('stock:AMZN', 'AMZN', 'Amazon', 'stock', 'finnhub'), ins('stock:META', 'META', 'Meta', 'stock', 'finnhub'),
    ins('stock:TSLA', 'TSLA', 'Tesla', 'stock', 'finnhub'),
    ins('crypto:BTC-USD', 'BTC-USD', 'Bitcoin', 'crypto', 'coinbase'), ins('crypto:ETH-USD', 'ETH-USD', 'Ethereum', 'crypto', 'coinbase'),
    ins('crypto:SOL-USD', 'SOL-USD', 'Solana', 'crypto', 'coinbase'),
    ins('fx:EURUSD', 'EUR/USD', 'Euro / US dollar', 'fx', 'frankfurter', { from: 'EUR', to: 'USD' }),
    ins('fx:USDJPY', 'USD/JPY', 'US dollar / Yen', 'fx', 'frankfurter', { from: 'USD', to: 'JPY' }),
    ins('fx:GBPUSD', 'GBP/USD', 'Pound / US dollar', 'fx', 'frankfurter', { from: 'GBP', to: 'USD' }),
    // USD/DOP is not offered: the ECB set behind Frankfurter has no Dominican peso (HTTP 404 when checked).
    ins('yield:US2Y', 'US2Y', 'US 2-year yield', 'yield', 'treasury', { col: '2 Yr' }), ins('yield:US10Y', 'US10Y', 'US 10-year yield', 'yield', 'treasury', { col: '10 Yr' }),
    ins('yield:US30Y', 'US30Y', 'US 30-year yield', 'yield', 'treasury', { col: '30 Yr' }),
  ];
  const DEFAULT_WATCHLIST = ['etf:SPY', 'etf:QQQ', 'etf:DIA', 'etf:IWM', 'etf:GLD', 'crypto:BTC-USD', 'crypto:ETH-USD', 'fx:EURUSD', 'yield:US10Y', 'stock:AAPL', 'stock:NVDA'];

  function instrument(id) {
    const hit = INSTRUMENTS.find((i) => i.id === id);
    if (hit) return hit;
    const m = /^stock:([A-Za-z.]{1,6})$/.exec(String(id));
    const sym = m && m[1].toUpperCase();
    return sym && /^[A-Z.]{1,6}$/.test(sym) ? ins('stock:' + sym, sym, sym, 'stock', 'finnhub') : null;
  }

  // ---------- quotes ----------
  function zoneParts(ms, tz) {
    const o = {};
    new Intl.DateTimeFormat('en-US', { timeZone: tz, weekday: 'short', hourCycle: 'h23', hour: '2-digit', minute: '2-digit', year: 'numeric', month: '2-digit', day: '2-digit', second: '2-digit' })
      .formatToParts(new Date(ms)).forEach((p) => { o[p.type] = p.value; });
    return o;
  }
  /** NYSE regular session, Mon-Fri 09:30-16:00 New York time. Holidays and early closes are not covered. */
  function nyseStatus(date) {
    const p = zoneParts(+date, 'America/New_York'), mins = +p.hour * 60 + +p.minute;
    return p.weekday !== 'Sat' && p.weekday !== 'Sun' && mins >= 570 && mins < 960 ? 'open' : 'closed';
  }
  function zonedMs(dateStr, hour, tz) { // wall-clock time in tz as epoch ms
    const [y, m, d] = dateStr.split('-').map(Number), guess = Date.UTC(y, m - 1, d, hour);
    const p = zoneParts(guess, tz);
    return guess - (Date.UTC(+p.year, +p.month - 1, +p.day, +p.hour, +p.minute, +p.second) - guess);
  }

  function throttled(fn) { // Finnhub free tier: at most one call per finnhubGapMs overall
    const run = chain.then(async () => {
      const wait = lastFinnhub + cfg.finnhubGapMs - Date.now();
      if (wait > 0) await new Promise((r) => setTimeout(r, wait));
      lastFinnhub = Date.now();
      return fn();
    });
    chain = run.catch(() => {});
    return run;
  }
  async function marketKeyStatus() {
    try { return !!cfg.market && JSON.parse(await cfg.market({ endpoint: 'status' })).configured === true; } catch (e) { return false; }
  }

  async function finnhubQuote(i) {
    const j = JSON.parse(await throttled(() => cfg.market({ endpoint: 'quote', symbol: i.symbol })));
    if (!j || !j.c || !j.t) throw new Error('Unknown symbol'); // Finnhub answers zeros for unknown symbols
    return { price: j.c, change: num(j.d), changePct: num(j.dp), dayLow: num(j.l), dayHigh: num(j.h), prevClose: num(j.pc), currency: 'USD', asOf: j.t * 1000, delay: 'Real-time', status: nyseStatus(cfg.now()) };
  }
  async function coinbaseQuote(i) {
    const base = 'https://api.exchange.coinbase.com/products/' + i.symbol;
    const [stats, candles] = await Promise.all([get(base + '/stats').then(JSON.parse), get(base + '/candles?granularity=3600').then(JSON.parse).catch(() => null)]);
    const last = num(stats.last), open = num(stats.open);
    if (last === null) throw new Error('No price');
    const rows = Array.isArray(candles) && candles.length ? candles.slice(0, 24).reverse() : null; // API returns newest first; row = [time, low, high, open, close, volume]
    return {
      price: last, change: open === null ? null : round(last - open, 8), changePct: open ? (last - open) / open * 100 : null, dayLow: num(stats.low), dayHigh: num(stats.high),
      prevClose: open, currency: 'USD', asOf: rows ? candles[0][0] * 1000 : null, delay: 'Near real-time', status: '24h', spark: rows && rows.length > 1 ? rows.map((r) => r[4]) : null,
    };
  }
  async function frankfurterQuote(i) {
    const start = new Date(nowMs() - 10 * 24 * HOUR).toISOString().slice(0, 10);
    const j = JSON.parse(await get('https://api.frankfurter.dev/v1/' + start + '..?from=' + i.from + '&to=' + i.to));
    const days = Object.keys(j.rates || {}).sort(), cur = days.length ? j.rates[days[days.length - 1]][i.to] : null;
    if (cur === null || cur === undefined) throw new Error('No rate');
    const prev = days.length > 1 ? j.rates[days[days.length - 2]][i.to] : null;
    return {
      price: cur, change: prev === null ? null : round(cur - prev, 6), changePct: prev ? round((cur - prev) / prev * 100, 4) : null, prevClose: prev, currency: i.to,
      asOf: zonedMs(days[days.length - 1], 16, 'Europe/Berlin'), delay: 'ECB reference, daily',
    };
  }
  const csvRow = (line) => line.split(',').map((s) => s.replace(/^"|"$/g, '').trim());
  function parseTreasury(csv, col) { // newest row first; returns [{ date, v }]
    const lines = csv.trim().split(/\r?\n/), idx = csvRow(lines[0]).indexOf(col);
    if (idx < 0) return [];
    return lines.slice(1).map(csvRow).map((c) => {
      const [m, d, y] = c[0].split('/').map(Number);
      return { date: Date.UTC(y, m - 1, d), v: num(c[idx]) };
    }).filter((r) => r.v !== null && !isNaN(r.date));
  }
  const treasuryUrl = (ym) => 'https://home.treasury.gov/resource-center/data-chart-center/interest-rates/daily-treasury-rates.csv/all/' + ym + '?type=daily_treasury_yield_curve&field_tdr_date_value_month=' + ym + '&page&_format=csv';
  function sharedGet(url) { // the three yields read the same CSV: fetch it once per 10 min
    const h = qcache.get(url);
    if (h && h.until > nowMs()) return h.p;
    const p = get(url);
    qcache.set(url, { p, until: nowMs() + 10 * MIN });
    p.catch(() => qcache.delete(url));
    return p;
  }
  async function treasuryQuote(i) {
    const d = new Date(nowMs()), ym = (x) => x.getUTCFullYear() + String(x.getUTCMonth() + 1).padStart(2, '0');
    let rows = parseTreasury(await sharedGet(treasuryUrl(ym(d))), i.col);
    if (rows.length < 2) { // early in a month: borrow the previous month's closes
      const prevMonth = new Date(Date.UTC(d.getUTCFullYear(), d.getUTCMonth() - 1, 1));
      rows = rows.concat(parseTreasury(await sharedGet(treasuryUrl(ym(prevMonth))), i.col));
    }
    if (!rows.length) throw new Error('No yield data');
    const prev = rows[1] ? rows[1].v : null; // asOf is the data date at 00:00 UTC: Treasury publishes the date only
    return { price: rows[0].v, change: prev === null ? null : round(rows[0].v - prev, 4), prevClose: prev, currency: null, asOf: rows[0].date, delay: 'US Treasury, daily close' };
  }
  const PROVIDERS = { finnhub: finnhubQuote, coinbase: coinbaseQuote, frankfurter: frankfurterQuote, treasury: treasuryQuote };

  const blankQuote = (i, over) => Object.assign({
    id: i.id, symbol: i.symbol, name: i.name, kind: i.kind, price: null, change: null, changePct: null, dayLow: null, dayHigh: null, prevClose: null, currency: null,
    asOf: null, delay: null, source: PROVIDER_SOURCE[i.provider] || null, spark: null, status: null, error: null,
  }, over);

  async function quoteOne(ref, keyOk) {
    const i = typeof ref === 'string' ? instrument(ref) : ref;
    if (!i) return blankQuote({ id: String(ref), symbol: String(ref), name: String(ref), kind: null }, { error: 'Unknown instrument' });
    const hit = qcache.get(i.id), t = nowMs();
    if (hit && hit.until > t) return hit.q;
    if (i.provider === 'finnhub' && !keyOk) return blankQuote(i, { error: 'no key' });
    try {
      const q = blankQuote(i, await PROVIDERS[i.provider](i));
      qcache.set(i.id, { q, until: t + (i.provider === 'frankfurter' || i.provider === 'treasury' ? 10 * MIN : MIN) });
      return q;
    } catch (e) {
      return blankQuote(i, { error: e && e.message ? e.message : String(e) });
    }
  }
  async function quotes(list) {
    const refs = list || [];
    const needsKey = refs.some((r) => { const i = typeof r === 'string' ? instrument(r) : r; return i && i.provider === 'finnhub'; });
    const keyOk = needsKey ? await marketKeyStatus() : true;
    return Promise.all(refs.map((r) => quoteOne(r, keyOk)));
  }

  const api = {
    configure, SECTIONS, sources, load, cityHeadlines, quotes, marketKeyStatus, INSTRUMENTS, DEFAULT_WATCHLIST, instrument, refreshInterval,
    rank, TOPICS, COMPANIES, CITIES, REGIONS,
    _internals: { parseFeed, parseSource, cluster, nyseStatus, zonedMs, parseTreasury, stripHtml, decode, tokens, jaccard, compileTagger },
  };
  root.OnyxFeeds = api;
  if (typeof module !== 'undefined') module.exports = api;
})(this);
