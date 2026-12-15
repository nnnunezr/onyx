/* Onyx information hub: editorial news, markets and a reading library for the start page.
   API: const hub = OnyxHub.mount(container, opts); hub.show(id); hub.refresh(); hub.cityHeadlines(city, el); hub.destroy().
   Data comes only from OnyxFeeds (see contract); nothing is invented here. */
(() => {
'use strict';

const KEY = 'onyx-hub';
const FOLLOW_BOOST = 12; // ranking positions gained by a followed topic or company

// ---------- small helpers ----------
function h(tag, props, ...kids) {
  const el = document.createElement(tag);
  for (const k in props || {}) {
    const v = props[k];
    if (v == null || v === false) continue;
    if (k === 'class') el.className = v;
    else if (k === 'html') el.innerHTML = v;
    else if (k.startsWith('on')) el.addEventListener(k.slice(2), v);
    else el.setAttribute(k, v === true ? '' : v);
  }
  for (const c of kids.flat(Infinity)) if (c != null && c !== false) el.append(c.nodeType ? c : document.createTextNode(String(c)));
  return el;
}
const IC = {
  save: '<path d="M7 4h10v16l-5-3.5L7 20z"/>', later: '<circle cx="12" cy="12" r="8"/><path d="M12 8v4.5l3 1.5"/>',
  share: '<path d="M12 15V4M8 8l4-4 4 4M5 13v7h14v-7"/>', related: '<path d="M4 7h16M4 12h16M4 17h9"/>',
  more: '<path d="M6 9l6 6 6-6"/>', less: '<path d="M6 15l6-6 6 6"/>', dots: '<circle cx="5" cy="12" r="1.6"/><circle cx="12" cy="12" r="1.6"/><circle cx="19" cy="12" r="1.6"/>',
  refresh: '<path d="M19 12a7 7 0 10-2.2 5.1M19 5v5h-5"/>', close: '<path d="M6 6l12 12M18 6L6 18"/>', up: '<path d="M6 14l6-6 6 6"/>', down: '<path d="M6 10l6 6 6-6"/>',
  star: '<path d="M12 4l2.5 5.2 5.5.8-4 3.9.9 5.6-4.9-2.6-4.9 2.6.9-5.6-4-3.9 5.5-.8z"/>', sliders: '<path d="M4 8h10M18 8h2M4 16h2M10 16h10"/><circle cx="16" cy="8" r="2"/><circle cx="8" cy="16" r="2"/>',
};
const ico = (n) => h('span', { class: 'oh-ico', 'aria-hidden': 'true', html: `<svg viewBox="0 0 24 24">${IC[n]}</svg>` });
const strs = (v) => Array.isArray(v) ? [...new Set(v.filter((x) => typeof x === 'string' && x.trim()))] : [];
const okStory = (s) => s && typeof s === 'object' && typeof s.id === 'string' && typeof s.title === 'string' && /^https?:/i.test(s.url || '');
const slim = (s) => { const c = { ...s }; delete c.related; return c; };
const join = (a) => a.length < 3 ? a.join(' and ') : a.slice(0, -1).join(', ') + ' and ' + a[a.length - 1];

function ago(ms) {
  if (ms == null) return '';
  const d = Date.now() - ms, m = Math.floor(d / 60000);
  if (m < 1) return 'just now';
  if (m < 60) return m + ' min ago';
  if (m < 1440) return Math.floor(m / 60) + ' hr ago';
  return new Date(ms).toLocaleDateString(undefined, { month: 'short', day: 'numeric' });
}
function ageWords(ms) {
  const m = Math.max(1, Math.round((Date.now() - ms) / 60000));
  if (m < 60) return m + (m === 1 ? ' minute' : ' minutes');
  const hr = Math.round(m / 60);
  return hr < 48 ? hr + (hr === 1 ? ' hour' : ' hours') : Math.round(hr / 24) + ' days';
}

// ---------- persisted state (validated on every load) ----------
function loadState(st, ids, defWatch) {
  let raw = null;
  try { raw = JSON.parse(st.getItem(KEY)); } catch (e) { /* corrupt: fall back */ }
  if (!raw || typeof raw !== 'object' || Array.isArray(raw)) raw = {};
  const list = (v, max) => (Array.isArray(v) ? v.filter(okStory).slice(0, max) : []);
  const coll = {};
  if (raw.collections && typeof raw.collections === 'object' && !Array.isArray(raw.collections)) {
    for (const k of Object.keys(raw.collections)) if (k.trim()) coll[k] = strs(raw.collections[k]);
  }
  const order = strs(raw.order).filter((i) => ids.includes(i));
  return {
    section: typeof raw.section === 'string' ? raw.section : null,
    order: order.concat(ids.filter((i) => !order.includes(i))),
    hidden: strs(raw.hidden).filter((i) => ids.includes(i)),
    follow: strs(raw.follow), hideTopics: strs(raw.hideTopics), companies: strs(raw.companies), muted: strs(raw.muted),
    saved: list(raw.saved, 300), later: list(raw.later, 300),
    history: list(raw.history, 200).filter((s) => typeof s.at === 'number'),
    collections: coll,
    density: raw.density === 'compact' ? 'compact' : 'comfortable',
    watchlist: Array.isArray(raw.watchlist) ? strs(raw.watchlist) : defWatch.slice(),
  };
}

// ---------- mount ----------
function mount(container, opts = {}) {
  const feeds = opts.feeds || window.OnyxFeeds;
  const store = opts.storage || window.localStorage;
  const extras = opts.extraTabs || [];
  const ALL = extras.map((e) => ({ id: e.id, label: e.label, extra: e })).concat((feeds.SECTIONS || []).map((s) => ({ id: s.id, label: s.label })));
  const S = loadState(store, ALL.map((t) => t.id), feeds.DEFAULT_WATCHLIST || []);
  const save = () => { try { store.setItem(KEY, JSON.stringify(S)); } catch (e) { /* quota: keep running */ } };

  const cache = {}, fetchedAt = {}, why = new Map(), byId = new Map(), seenTopics = new Set();
  const q = { list: [], at: 0, error: null, bySym: new Map(), byName: new Map() };
  let active = null, tok = 0, cur = null, timer = null, vis = true, rtab = 'saved', menu = null, toastT = 0, sheet = null;
  const cleanups = [];
  const on = (t, ev, fn, o) => { t.addEventListener(ev, fn, o); cleanups.push(() => t.removeEventListener(ev, fn, o)); };

  // ----- skeleton DOM -----
  const tablist = h('div', { class: 'oh-tablist', role: 'tablist', 'aria-label': 'Hub sections' });
  const ind = h('span', { class: 'oh-ind', 'aria-hidden': 'true' });
  const upd = h('span', { class: 'oh-upd', 'aria-live': 'polite' });
  const refreshBtn = h('button', { class: 'oh-btn oh-ibtn', type: 'button', 'aria-label': 'Refresh', title: 'Refresh', onclick: () => api.refresh() }, ico('refresh'));
  const custBtn = h('button', { class: 'oh-btn', type: 'button', onclick: () => openSheet() }, ico('sliders'), 'Customize');
  const panel = h('div', { class: 'oh-panel', role: 'tabpanel', tabindex: '-1' });
  const toastEl = h('div', { class: 'oh-toast', role: 'status' });
  const root = h('div', { class: 'oh-root' },
    h('div', { class: 'oh-bar' }, h('div', { class: 'oh-tabs' }, tablist), h('div', { class: 'oh-tools' }, upd, refreshBtn, custBtn)),
    panel, toastEl);
  root.dataset.density = S.density;
  container.append(root);

  function toast(msg) {
    toastEl.textContent = msg; toastEl.classList.add('oh-show');
    clearTimeout(toastT); toastT = setTimeout(() => toastEl.classList.remove('oh-show'), 2000);
  }

  // ----- tabs -----
  const tabsNow = () => S.order.map((id) => ALL.find((t) => t.id === id)).filter((t) => t && !S.hidden.includes(t.id));

  function renderTabs() {
    tablist.replaceChildren(...tabsNow().map((t) => h('button', {
      class: 'oh-tab', type: 'button', role: 'tab', id: 'oh-tab-' + t.id, 'data-id': t.id, onclick: () => show(t.id),
    }, t.label)), ind);
    markTabs(); requestAnimationFrame(() => moveInd(false));
  }
  function markTabs() {
    for (const b of tablist.querySelectorAll('[role=tab]')) {
      const on = b.dataset.id === active;
      b.setAttribute('aria-selected', on); b.tabIndex = on ? 0 : -1;
    }
    panel.setAttribute('aria-labelledby', 'oh-tab-' + active);
  }
  function moveInd(anim) {
    const t = tablist.querySelector('[aria-selected=true]');
    if (!t) return;
    ind.style.transition = anim ? '' : 'none';
    ind.style.transform = `translateX(${t.offsetLeft}px) scaleX(${t.offsetWidth})`;
    const l = tablist.scrollLeft, w = tablist.clientWidth;
    if (t.offsetLeft < l + 24 || t.offsetLeft + t.offsetWidth > l + w - 24) tablist.scrollTo({ left: t.offsetLeft - (w - t.offsetWidth) / 2, behavior: anim ? 'smooth' : 'auto' });
    edges();
  }
  function edges() {
    const l = tablist.scrollLeft, max = tablist.scrollWidth - tablist.clientWidth;
    tablist.parentNode.style.setProperty('--oh-fl', l > 4 ? '24px' : '0px');
    tablist.parentNode.style.setProperty('--oh-fr', l < max - 4 ? '24px' : '0px');
  }
  on(tablist, 'scroll', edges);
  on(tablist, 'keydown', (e) => {
    const tabs = [...tablist.querySelectorAll('[role=tab]')], n = tabs.length;
    let i = tabs.indexOf(document.activeElement);
    if (i < 0) return;
    if (e.key === 'ArrowRight') i = (i + 1) % n; else if (e.key === 'ArrowLeft') i = (i - 1 + n) % n;
    else if (e.key === 'Home') i = 0; else if (e.key === 'End') i = n - 1; else return;
    e.preventDefault(); tabs[i].focus(); show(tabs[i].dataset.id);
  });
  const ro = typeof ResizeObserver === 'function' ? new ResizeObserver(() => moveInd(false)) : null;
  if (ro) ro.observe(tablist);
  if (document.fonts && document.fonts.ready) document.fonts.ready.then(() => moveInd(false));
  const io = typeof IntersectionObserver === 'function' ? new IntersectionObserver((e) => { vis = e[e.length - 1].isIntersecting; }) : null;
  if (io) io.observe(panel);

  // ----- section switching -----
  function show(id) {
    const tabs = tabsNow();
    const t = tabs.find((x) => x.id === id) || tabs[0];
    if (!t) return;
    const first = active == null;
    active = t.id; S.section = t.id; save(); tok++;
    clearInterval(timer); closeMenu();
    markTabs(); moveInd(!first);
    const body = h('div', { class: 'oh-body oh-enter' });
    panel.replaceChildren(body);
    cur = null;
    if (t.extra) { t.extra.element.hidden = false; body.append(t.extra.element); }
    else if (t.id === 'markets') drawMarketsShell(body);
    else if (t.id === 'reading') { cur = { draw: () => drawReading(body) }; cur.draw(); }
    else drawNewsShell(body, t.id);
    if (!t.extra && t.id !== 'reading') startTimer(t.id);
    updLabel();
  }
  function startTimer(id) {
    let iv = feeds.refreshInterval && feeds.refreshInterval(id);
    if (!iv) return;
    if (iv < 1000) iv *= 1000;
    timer = setInterval(() => { if (document.hidden || !vis) return; id === 'markets' ? refreshMarkets(true) : fetchSection(id, false); }, iv);
  }
  function updLabel() {
    const t = active === 'markets' ? (q.at || null) : (cache[active] && cache[active].updatedAt);
    upd.textContent = t ? 'Updated ' + ago(t) : '';
  }
  const labelT = setInterval(updLabel, 30000);
  const redraw = () => { if (cur) cur.draw(); };
  function prefsChanged(msg) { save(); root.dataset.density = S.density; redraw(); syncBtns(); if (msg) toast(msg); }

  // ----- ranking (transparent: muted/hidden removed, followed boosted, reason shown on card) -----
  function rank(list) {
    why.clear();
    const lc = (a) => new Set(a.map((x) => x.toLowerCase()));
    const ft = lc(S.follow), ht = lc(S.hideTopics), fc = lc(S.companies), ms = new Set(S.muted);
    const out = [];
    list.forEach((s, i) => {
      if (!okStory(s) || ms.has(s.sourceId)) return;
      const tp = s.topics || [];
      if (tp.length && tp.every((t) => ht.has(t.toLowerCase()))) return;
      tp.forEach((t) => seenTopics.add(t));
      const hit = tp.find((t) => ft.has(t.toLowerCase())) || (s.companies || []).find((c) => fc.has(c.toLowerCase()));
      if (hit) why.set(s.id, hit);
      out.push({ s, sc: -i + (hit ? FOLLOW_BOOST : 0) });
    });
    return out.sort((a, b) => b.sc - a.sc).map((x) => x.s);
  }

  // ----- story cards -----
  const inList = (arr, s) => arr.some((x) => x.id === s.id);
  function record(s) {
    const e = slim(s); e.at = Date.now();
    S.history = [e, ...S.history.filter((x) => x.id !== s.id)].slice(0, 200); save();
  }
  function toggle(key, s) {
    if (inList(S[key], s)) S[key] = S[key].filter((x) => x.id !== s.id);
    else S[key] = [slim(s), ...S[key]].slice(0, 300);
    save(); syncBtns();
    if (active === 'reading') redraw();
  }
  function syncBtns() {
    for (const b of root.querySelectorAll('[data-act=save],[data-act=later]')) {
      const k = b.dataset.act === 'save' ? 'saved' : 'later';
      b.setAttribute('aria-pressed', S[k].some((x) => x.id === b.dataset.sid));
    }
  }
  function share(s) {
    if (navigator.share) { navigator.share({ title: s.title, url: s.url }).catch(() => {}); return; }
    (navigator.clipboard ? navigator.clipboard.writeText(s.url) : Promise.reject()).then(() => toast('Link copied'), () => toast('Could not copy link'));
  }
  const abtn = (name, label, s, fn, extra) => h('button', {
    class: 'oh-act', type: 'button', 'data-act': name, 'data-sid': s.id, title: label, 'aria-label': label,
    'aria-pressed': name === 'save' || name === 'later' ? String(inList(S[name === 'save' ? 'saved' : 'later'], s)) : null, onclick: fn,
  }, ico(name === 'more' || name === 'less' ? name : name), extra);

  function metaEl(s, v) {
    const m = h('div', { class: 'oh-meta' });
    if (s.breaking) m.append(h('span', { class: 'oh-brk' }, h('i'), 'Breaking'));
    m.append(h('span', null, s.source || s.host));
    if (s.published != null) m.append(h('span', null, ago(s.published)));
    if (v !== 'item' && s.topics && s.topics[0]) m.append(h('span', null, s.topics[0]));
    if (why.has(s.id)) m.append(h('span', { class: 'oh-why' }, 'Following: ' + why.get(s.id)));
    return m;
  }
  function chipEl(c) {
    const chip = h('span', { class: 'oh-chip', 'data-co': c }, c);
    fillChip(chip); return chip;
  }
  function fillChip(chip) {
    const c = chip.dataset.co, quote = q.bySym.get(c.toUpperCase()) || q.byName.get(c.toLowerCase());
    chip.querySelector('.oh-chg') && chip.querySelector('.oh-chg').remove();
    if (quote && quote.changePct != null && !quote.error) {
      const up = quote.changePct >= 0;
      chip.append(h('span', { class: 'oh-chg ' + (up ? 'oh-up' : 'oh-dn') }, (up ? '▲ ' : '▼ ') + Math.abs(quote.changePct).toFixed(2) + '%'));
    }
  }

  function card(s, v) {
    byId.set(s.id, s);
    const el = h('article', { class: 'oh-card oh-' + v, 'data-sid': s.id });
    if (s.image && v !== 'text' && v !== 'item') {
      const box = h('div', { class: 'oh-img' });
      const img = h('img', { src: s.image, alt: '', loading: 'lazy', decoding: 'async', referrerpolicy: 'no-referrer' });
      img.addEventListener('error', () => { box.remove(); el.classList.add('oh-noimg'); });
      box.append(img); el.append(box);
    } else el.classList.add('oh-noimg');
    const body = h('div', { class: 'oh-cbody' });
    if (v === 'item') body.append(h('span', { class: 'oh-num', 'aria-hidden': 'true' }));
    const main = h('div', { class: 'oh-main' });
    main.append(metaEl(s, v), h('h3', { class: 'oh-title' }, h('a', { class: 'oh-link', href: s.url, 'data-sid': s.id, rel: 'noopener noreferrer' }, s.title)));
    const long = s.summary && s.summary.length > 120;
    if (s.summary && (v === 'feat' || v === 'sec' || v === 'std')) main.append(h('p', { class: 'oh-sum' }, s.summary));
    if (s.companies && s.companies.length) main.append(h('div', { class: 'oh-chips' }, s.companies.slice(0, 2).map(chipEl)));
    if (s.breaking && s.related && s.related.length) {
      const names = [...new Set(s.related.map((r) => r.source).filter(Boolean))].slice(0, 3);
      if (names.length) main.append(h('p', { class: 'oh-also' }, 'Also covered by: ' + names.join(', ')));
    }
    const acts = h('div', { class: 'oh-actions' },
      abtn('save', 'Save', s, () => toggle('saved', s)), abtn('later', 'Read later', s, () => toggle('later', s)),
      abtn('share', 'Share', s, () => share(s)));
    if (s.related && s.related.length) {
      const rb = abtn('related', 'Related stories', s, () => {
        const open = el.classList.toggle('oh-relopen');
        rb.setAttribute('aria-expanded', open);
        if (open && !main.querySelector('.oh-rel')) main.append(h('ul', { class: 'oh-rel' }, s.related.map((r) => { byId.set(r.id, r); return h('li', null, h('span', null, r.source), h('a', { href: r.url, 'data-sid': r.id, rel: 'noopener noreferrer' }, r.title)); })));
      }, String(s.related.length));
      rb.setAttribute('aria-expanded', 'false'); acts.append(rb);
    }
    if (long && v !== 'item') {
      const mb = abtn('more', 'More', s, () => { const o = el.classList.toggle('oh-open'); mb.setAttribute('aria-expanded', o); mb.title = o ? 'Less' : 'More'; mb.setAttribute('aria-label', mb.title); mb.firstChild.innerHTML = `<svg viewBox="0 0 24 24">${IC[o ? 'less' : 'more']}</svg>`; });
      mb.setAttribute('aria-expanded', 'false'); acts.append(mb);
    }
    const ob = h('button', { class: 'oh-act', type: 'button', title: 'More options', 'aria-label': 'More options', 'aria-haspopup': 'menu', 'aria-expanded': 'false', onclick: (e) => { e.stopPropagation(); openMenu(s, ob, acts); } }, ico('dots'));
    acts.append(ob);
    main.append(acts); body.append(main); el.append(body);
    if (s.cities && s.cities.length && opts.onStoryFocus) {
      el.addEventListener('pointerenter', () => opts.onStoryFocus(s));
      el.addEventListener('pointerleave', () => opts.onStoryFocus(null));
      el.addEventListener('focusin', () => opts.onStoryFocus(s));
      el.addEventListener('focusout', (e) => { if (!el.contains(e.relatedTarget)) opts.onStoryFocus(null); });
    }
    return el;
  }

  // history + optional openUrl, via delegation so related links and list rows are covered
  const openStory = (e) => {
    const a = e.target.closest && e.target.closest('a[data-sid]');
    const s = a && byId.get(a.dataset.sid);
    if (!s) return;
    record(s);
    if (e.type === 'click' && opts.openUrl && e.button === 0 && !(e.metaKey || e.ctrlKey || e.shiftKey || e.altKey)) { e.preventDefault(); opts.openUrl(s.url, { newTab: false }); }
  };
  on(root, 'click', openStory); on(root, 'auxclick', openStory);

  // per-card overflow menu: only the follow/hide/mute choices that apply
  function closeMenu() {
    if (!menu) return;
    menu.el.remove(); menu.btn.setAttribute('aria-expanded', 'false'); menu = null;
  }
  function openMenu(s, btn, host) {
    const was = menu && menu.btn === btn; closeMenu();
    if (was) return;
    const has = (arr, x) => arr.some((y) => y.toLowerCase() === x.toLowerCase());
    const items = [];
    for (const t of (s.topics || []).slice(0, 2)) {
      if (!has(S.follow, t)) items.push([`Follow topic ${t}`, () => { S.follow.push(t); prefsChanged('Following ' + t); }]);
      if (!has(S.hideTopics, t)) items.push([`Hide topic ${t}`, () => { S.hideTopics.push(t); prefsChanged('Hiding ' + t); }]);
    }
    if (s.sourceId && !S.muted.includes(s.sourceId)) items.push([`Mute source ${s.source || s.host}`, () => { S.muted.push(s.sourceId); prefsChanged('Muted ' + (s.source || s.host)); }]);
    for (const c of (s.companies || []).slice(0, 2)) if (!has(S.companies, c)) items.push([`Follow company ${c}`, () => { S.companies.push(c); prefsChanged('Following ' + c); }]);
    if (!items.length) items.push(['Nothing to adjust', () => {}]);
    const el = h('div', { class: 'oh-menu', role: 'menu' }, items.map(([t, fn]) => h('button', { class: 'oh-mi', type: 'button', role: 'menuitem', onclick: () => { closeMenu(); fn(); } }, t)));
    host.append(el); btn.setAttribute('aria-expanded', 'true'); menu = { el, btn };
    el.firstChild.focus();
    el.addEventListener('keydown', (e) => {
      const b = [...el.children], i = b.indexOf(document.activeElement);
      if (e.key === 'ArrowDown') { b[(i + 1) % b.length].focus(); e.preventDefault(); }
      else if (e.key === 'ArrowUp') { b[(i - 1 + b.length) % b.length].focus(); e.preventDefault(); }
      else if (e.key === 'Escape') { e.stopPropagation(); closeMenu(); btn.focus(); }
    });
  }
  on(document, 'click', (e) => { if (menu && !menu.el.contains(e.target)) closeMenu(); });

  // ----- news sections -----
  function skeleton() {
    const b = (c) => h('div', { class: 'oh-sk ' + c });
    const line = () => h('div', { class: 'oh-sk oh-sk-l' });
    return h('div', { class: 'oh-grid oh-skel', 'aria-hidden': 'true' },
      h('div', { class: 'oh-lead' }, b('oh-sk-i16'), line(), line()),
      h('div', { class: 'oh-side' }, b('oh-sk-i32'), line(), line(), line()),
      [0, 1, 2].map(() => h('div', { class: 'oh-card oh-std' }, b('oh-sk-i32'), line(), line())));
  }
  function empty(msg, retry) {
    return h('div', { class: 'oh-empty' }, h('p', null, msg), retry && h('button', { class: 'oh-btn', type: 'button', onclick: retry }, 'Try again'));
  }
  function noteEl(res, id) {
    const bits = [], errs = res.errors || [];
    if (!navigator.onLine) bits.push('You are offline');
    if (errs.length) {
      const src = (feeds.sources && feeds.sources(id)) || [];
      const names = [...new Set(errs.map((e) => (src.find((x) => x.id === e.sourceId) || {}).name || e.sourceId))];
      bits.push(join(names) + ' did not respond');
    }
    if (res.fromCache && res.updatedAt) bits.push('showing ' + ageWords(res.updatedAt) + ' old copy');
    if (!bits.length) return null;
    const t = bits.join(', ') + '.';
    return h('p', { class: 'oh-note' }, t[0].toUpperCase() + t.slice(1));
  }
  function repoStrip(repos) {
    return h('section', { class: 'oh-repos' }, h('h2', { class: 'oh-h' }, 'Trending on GitHub'),
      h('div', { class: 'oh-repo-row' }, repos.slice(0, 6).map((s) => {
        byId.set(s.id, s);
        const m = s.meta || {};
        return h('article', { class: 'oh-repo' },
          h('a', { class: 'oh-link oh-rname', href: s.url, 'data-sid': s.id, rel: 'noopener noreferrer' }, m.repo || s.title),
          s.summary && h('p', null, s.summary),
          h('div', { class: 'oh-meta' }, m.language && h('span', null, m.language), m.stars != null && h('span', null, '★ ' + Number(m.stars).toLocaleString())));
      })));
  }
  function buildGrid(list, repos) {
    const rest = list.slice();
    const take = (pred) => { const i = rest.findIndex(pred); return i < 0 ? null : rest.splice(i, 1)[0]; };
    const grid = h('div', { class: 'oh-grid' });
    const lead = take((s) => s.image) || rest.shift();
    const sec = take((s) => s.image);
    grid.append(h('div', { class: 'oh-lead' }, card(lead, 'feat')));
    // The side column gets plenty of headlines; balanceLead() trims it to the featured story's height.
    grid.append(h('div', { class: 'oh-side' }, sec && card(sec, 'sec'), rest.splice(0, 8).map((s) => card(s, 'text'))));
    if (repos.length) grid.append(repoStrip(repos));
    rest.splice(0, 3).forEach((s) => grid.append(card(s, 'std')));
    const items = rest.splice(0, 8);
    grid.append(h('div', { class: 'oh-items' }, items.map((s) => card(s, 'item'))));
    rest.splice(0, 12).forEach((s) => grid.append(card(s, 'std')));
    return grid;
  }
  function drawNews(view, id) {
    const res = cache[id];
    view.replaceChildren();
    if (!res) { view.append(skeleton()); return; }
    const n = noteEl(res, id);
    if (n) view.append(n);
    let list = rank(res.stories || []), repos = [];
    if (id === 'technology') { repos = list.filter((s) => s.meta && s.meta.repo); list = list.filter((s) => !(s.meta && s.meta.repo)); }
    if (!list.length) {
      view.append(empty((res.stories || []).length ? 'Everything here is muted or hidden. Change that in Customize.' : navigator.onLine ? 'Nothing to show right now.' : 'You are offline. Stories will load when you reconnect.', () => api.refresh()));
      return;
    }
    view.append(buildGrid(list, repos));
    balanceLead(view);
    const co = view.querySelector('[data-co]');
    if (co) ensureQuotes().then(() => view.querySelectorAll('.oh-chip').forEach(fillChip));
  }
  // Side headlines that would hang below the featured story move into the numbered list, so the
  // lead row ends evenly instead of leaving a hole under the featured story.
  function balanceLead(view) {
    const lead = view.querySelector('.oh-lead'), side = view.querySelector('.oh-side'), items = view.querySelector('.oh-items');
    if (!lead || !side || !items || getComputedStyle(side).gridColumnEnd === '-1') return;
    let texts = side.querySelectorAll(':scope > .oh-text');
    while (texts.length > 2 && side.offsetHeight - lead.offsetHeight > texts[texts.length - 1].offsetHeight / 2) {
      const last = texts[texts.length - 1], s = byId.get(last.dataset.sid);
      last.remove();
      if (s) items.prepend(card(s, 'item'));
      texts = side.querySelectorAll(':scope > .oh-text');
    }
    // And the other way: a short side column borrows from the list.
    let next = items.querySelector(':scope > .oh-item');
    while (next && lead.offsetHeight - side.offsetHeight > 80) {
      const s = byId.get(next.dataset.sid);
      next.remove();
      if (s) side.append(card(s, 'text'));
      next = items.querySelector(':scope > .oh-item');
    }
  }
  function drawNewsShell(body, id) {
    const view = h('div', { class: 'oh-news' });
    body.append(view);
    cur = { draw: () => drawNews(view, id) };
    // Column widths change heights, so a resized window re-runs the layout once it settles.
    let w = 0, t = 0;
    new ResizeObserver(([e]) => {
      const nw = Math.round(e.contentRect.width);
      if (w && nw !== w) { clearTimeout(t); t = setTimeout(() => view.isConnected && drawNews(view, id), 150); }
      w = nw;
    }).observe(view);
    cur.draw();
    if (!cache[id] || Date.now() - (fetchedAt[id] || 0) > 30000) fetchSection(id, false);
  }
  function fetchSection(id, force) {
    refreshBtn.classList.add('oh-spin');
    return feeds.load(id, { force }).then((res) => {
      cache[id] = res; fetchedAt[id] = Date.now();
      if (active === id) { redraw(); updLabel(); }
    }).catch(() => {}).then(() => refreshBtn.classList.remove('oh-spin'));
  }

  // ----- markets -----
  const instList = () => { const I = feeds.INSTRUMENTS || []; return (Array.isArray(I) ? I : Object.entries(I).map(([id, v]) => ({ id, ...v }))).filter((x) => x && x.id); };
  function loadQuotes() {
    const ins = S.watchlist.map((id) => feeds.instrument && feeds.instrument(id)).filter(Boolean);
    return Promise.resolve(ins.length ? feeds.quotes(ins) : []).then((list) => {
      q.list = Array.isArray(list) ? list : []; q.at = Date.now(); q.bySym.clear(); q.byName.clear();
      for (const x of q.list) { if (x.symbol) q.bySym.set(String(x.symbol).toUpperCase(), x); if (x.name) q.byName.set(x.name.toLowerCase(), x); }
    }).catch(() => { q.list = []; q.at = Date.now(); });
  }
  const ensureQuotes = () => (Date.now() - q.at < 60000 ? Promise.resolve() : loadQuotes());

  const nf = (n, d) => n.toLocaleString(undefined, { minimumFractionDigits: d, maximumFractionDigits: d });
  function fmtPrice(x) {
    if (x.price == null) return '–';
    if (x.kind === 'yield') return nf(x.price, 3) + '%';
    if (x.kind === 'fx') return nf(x.price, 4);
    const d = Math.abs(x.price) < 1 ? 4 : 2;
    if (/^[A-Z]{3}$/.test(x.currency || '')) { try { return new Intl.NumberFormat(undefined, { style: 'currency', currency: x.currency, minimumFractionDigits: d, maximumFractionDigits: d }).format(x.price); } catch (e) { /* fall through */ } }
    return nf(x.price, d);
  }
  function rangeBar(x) {
    const { dayLow: lo, dayHigh: hi, price: p, prevClose: pc } = x;
    if (![lo, hi, p].every((v) => typeof v === 'number') || hi <= lo) return null;
    const pos = (v) => Math.min(100, Math.max(0, ((v - lo) / (hi - lo)) * 100)) + '%';
    return h('div', { class: 'oh-range' },
      h('div', { class: 'oh-rbar', role: 'img', 'aria-label': `Day range ${nf(lo, 2)} to ${nf(hi, 2)}` },
        typeof pc === 'number' && pc >= lo && pc <= hi && h('i', { class: 'oh-rprev', style: 'left:' + pos(pc), title: 'Previous close' }),
        h('i', { class: 'oh-rnow', style: 'left:' + pos(p) })),
      h('div', { class: 'oh-rlab' }, h('span', null, nf(lo, 2)), h('span', null, nf(hi, 2))));
  }
  function spark(pts) {
    const v = pts.filter((n) => typeof n === 'number');
    if (v.length < 2) return null;
    const lo = Math.min(...v), hi = Math.max(...v), span = hi - lo || 1;
    const d = v.map((n, i) => `${(i / (v.length - 1) * 100).toFixed(1)},${(28 - ((n - lo) / span) * 26 - 1).toFixed(1)}`).join(' ');
    return h('div', { class: 'oh-spark', 'aria-hidden': 'true', html: `<svg viewBox="0 0 100 28" preserveAspectRatio="none"><polyline points="${d}" fill="none" stroke="currentColor" stroke-width="1.5" vector-effect="non-scaling-stroke"/></svg>` });
  }
  function quoteCard(x) {
    const up = (x.change || 0) >= 0, c = x.change == null ? '' : up ? 'oh-up' : 'oh-dn';
    const el = h('article', { class: 'oh-q' });
    el.append(h('div', { class: 'oh-qh' }, h('span', { class: 'oh-qn' }, x.name), h('span', { class: 'oh-sym' }, x.symbol)));
    if (x.error) { el.append(h('p', { class: 'oh-note' }, x.error === 'Unknown symbol' ? 'Unknown symbol.' : 'Quote unavailable.')); return el; }
    el.append(h('div', { class: 'oh-qp' }, fmtPrice(x)));
    if (x.change != null) {
      const pct = x.changePct != null ? ` (${up ? '+' : '−'}${Math.abs(x.changePct).toFixed(2)}%)` : '';
      const amount = x.kind === 'yield' ? nf(Math.abs(x.change), 2) + ' pts' : nf(Math.abs(x.change), x.kind === 'fx' ? 4 : 2);
      el.append(h('div', { class: 'oh-qc ' + c }, (up ? '▲ ' : '▼ ') + (up ? '+' : '−') + amount + pct + (x.kind === 'crypto' ? ' 24h' : '')));
    }
    const viz = x.kind === 'crypto' && x.spark ? spark(x.spark) : (x.kind === 'stock' || x.kind === 'etf') ? rangeBar(x) : null;
    if (viz) { if (c) viz.classList.add(c); el.append(viz); }
    const f = h('div', { class: 'oh-qf' }, h('span', null, x.delay));
    // Daily reference data carries a date, not a moment: show the date so no clock time is implied.
    const daily = /daily/i.test(x.delay || '');
    if (x.asOf) f.append(h('span', null, 'as of ' + (daily
      ? new Date(x.asOf).toLocaleDateString([], { month: 'short', day: 'numeric', timeZone: 'UTC' })
      : new Date(x.asOf).toLocaleTimeString([], { hour: 'numeric', minute: '2-digit' }))));
    if (x.source) f.append(x.source.url ? h('a', { href: x.source.url, rel: 'noopener noreferrer' }, x.source.name) : h('span', null, x.source.name));
    el.append(f);
    return el;
  }
  function drawQuotes(box) {
    box.replaceChildren();
    const noKey = q.list.some((x) => x.error === 'no key');
    const ok = q.list.filter((x) => x.error !== 'no key');
    const st = q.list.filter((x) => (x.kind === 'stock' || x.kind === 'etf') && x.status);
    const strip = h('div', { class: 'oh-strip' });
    if (st.length) { const open = st.some((x) => x.status === 'open'); strip.append(h('span', { class: 'oh-state' }, h('i', { class: open ? 'oh-on' : '' }), open ? 'NYSE open' : 'NYSE closed')); }
    if (q.list.some((x) => x.kind === 'crypto')) strip.append(h('span', { class: 'oh-state' }, h('i', { class: 'oh-on' }), 'Crypto trades 24h'));
    if (strip.childNodes.length) box.append(strip);
    if (noKey) box.append(h('div', { class: 'oh-keybox' }, h('p', null, 'Connect a free Finnhub key in Settings to see stocks and ETFs. Crypto, exchange rates and Treasury yields work without it.'),
      h('button', { class: 'oh-btn', type: 'button', onclick: () => window.OnyxBridge && window.OnyxBridge.openSettings && window.OnyxBridge.openSettings() }, 'Open Settings')));
    if (ok.length) box.append(h('div', { class: 'oh-qgrid' }, ok.map(quoteCard)));
    else if (!noKey) box.append(empty(q.at ? (S.watchlist.length ? 'Quotes are not available right now.' : 'Your watchlist is empty. Add instruments in Customize.') : 'Loading quotes.', q.at ? () => refreshMarkets(true) : null));
  }
  function drawMarketNews(box) {
    const res = cache.markets;
    box.replaceChildren();
    if (!res) return;
    const list = rank(res.stories || []);
    box.append(h('h2', { class: 'oh-h' }, 'Market news'));
    const n = noteEl(res, 'markets');
    if (n) box.append(n);
    if (!list.length) { box.append(empty('No market stories right now.', () => fetchSection('markets', true))); return; }
    box.append(h('div', { class: 'oh-items oh-items-mk' }, list.slice(0, 14).map((s) => card(s, 'item'))));
    if (box.querySelector('[data-co]')) box.querySelectorAll('.oh-chip').forEach(fillChip);
  }
  function drawMarketsShell(body) {
    const top = h('div', { class: 'oh-mk-top' }), news = h('div', { class: 'oh-mk-news' });
    body.append(h('div', { class: 'oh-mk' }, top, news));
    cur = { draw: () => { drawQuotes(top); drawMarketNews(news); } };
    cur.draw();
    refreshMarkets(false);
    if (!cache.markets || Date.now() - (fetchedAt.markets || 0) > 30000) fetchSection('markets', false);
  }
  function refreshMarkets(force) {
    if (!force && Date.now() - q.at < 15000) return Promise.resolve();
    refreshBtn.classList.add('oh-spin');
    const my = tok;
    return loadQuotes().then(() => { refreshBtn.classList.remove('oh-spin'); if (active === 'markets' && my === tok) { redraw(); updLabel(); } });
  }

  // ----- reading library -----
  const findStory = (id) => [...S.saved, ...S.later, ...S.history].find((s) => s.id === id);
  function rowEl(s, o = {}) {
    byId.set(s.id, s);
    const row = h('article', { class: 'oh-row' });
    if (s.image) { const t = h('div', { class: 'oh-thumb' }); const im = h('img', { src: s.image, alt: '', loading: 'lazy', decoding: 'async', referrerpolicy: 'no-referrer' }); im.addEventListener('error', () => t.remove()); t.append(im); row.append(t); }
    const m = h('div', { class: 'oh-meta' }, h('span', null, s.source || s.host));
    if (o.at) m.append(h('span', null, new Date(o.at).toLocaleTimeString([], { hour: 'numeric', minute: '2-digit' })));
    else if (s.published != null) m.append(h('span', null, ago(s.published)));
    row.append(h('div', { class: 'oh-main' }, m, h('h3', { class: 'oh-title' }, h('a', { class: 'oh-link', href: s.url, 'data-sid': s.id, rel: 'noopener noreferrer' }, s.title))));
    const act = h('div', { class: 'oh-ract' });
    if (o.collect) {
      const names = Object.keys(S.collections);
      if (names.length) act.append(h('select', { class: 'oh-sel', 'aria-label': 'Add to collection', onchange: (e) => {
        const n = e.target.value; e.target.value = '';
        if (n && !S.collections[n].includes(s.id)) { S.collections[n].push(s.id); save(); toast('Added to ' + n); }
      } }, h('option', { value: '' }, 'Add to collection'), names.map((n) => h('option', { value: n }, n))));
    }
    if (o.remove) act.append(h('button', { class: 'oh-act', type: 'button', title: o.removeLabel || 'Remove', 'aria-label': o.removeLabel || 'Remove', onclick: o.remove }, ico('close')));
    row.append(act);
    return row;
  }
  const readEmpty = (t) => h('div', { class: 'oh-empty' }, h('p', null, t));
  function drawReading(body) {
    const tabs = [['saved', 'Saved'], ['later', 'Read later'], ['history', 'History'], ['collections', 'Collections'], ['sources', 'Sources']];
    const sub = h('div', { class: 'oh-sub', role: 'group', 'aria-label': 'Reading library' }, tabs.map(([k, l]) => h('button', {
      class: 'oh-subtab', type: 'button', 'aria-pressed': String(k === rtab), onclick: () => { rtab = k; drawReading(body); },
    }, l)));
    const out = h('div', { class: 'oh-rows' });
    if (rtab === 'saved' || rtab === 'later') {
      const key = rtab === 'saved' ? 'saved' : 'later';
      if (!S[key].length) out.append(readEmpty(key === 'saved' ? 'Save a story with the bookmark icon and it appears here.' : 'Mark a story with the clock icon to read it later.'));
      S[key].forEach((s) => out.append(rowEl(s, { collect: true, remove: () => toggle(key, s), removeLabel: 'Remove' })));
    } else if (rtab === 'history') {
      if (!S.history.length) out.append(readEmpty('Stories you open will be listed here.'));
      else {
        out.append(h('button', { class: 'oh-btn oh-clear', type: 'button', onclick: () => { S.history = []; save(); drawReading(body); } }, 'Clear history'));
        let day = '';
        S.history.forEach((s) => {
          const d = new Date(s.at).toLocaleDateString(undefined, { weekday: 'long', month: 'short', day: 'numeric' });
          if (d !== day) { day = d; out.append(h('h2', { class: 'oh-h' }, d)); }
          out.append(rowEl(s, { at: s.at }));
        });
      }
    } else if (rtab === 'collections') drawCollections(out, body);
    else {
      const counts = new Map();
      S.history.forEach((s) => { const k = s.source || s.host; if (k) counts.set(k, (counts.get(k) || 0) + 1); });
      if (!counts.size) out.append(readEmpty('Sources you open most will show up here.'));
      else {
        out.append(h('h2', { class: 'oh-h' }, 'Recently opened sources'));
        [...counts].sort((a, b) => b[1] - a[1]).forEach(([n, c]) => out.append(h('div', { class: 'oh-srow' }, h('span', null, n), h('span', { class: 'oh-meta' }, h('span', null, c + (c === 1 ? ' story' : ' stories'))))));
      }
    }
    body.replaceChildren(sub, out);
  }
  function drawCollections(out, body) {
    const inp = h('input', { class: 'oh-input', type: 'text', placeholder: 'New collection name', 'aria-label': 'New collection name', maxlength: '60' });
    const add = () => { const n = inp.value.trim(); if (!n || S.collections[n]) { inp.focus(); return; } S.collections[n] = []; save(); drawReading(body); };
    inp.addEventListener('keydown', (e) => { if (e.key === 'Enter') add(); });
    out.append(h('div', { class: 'oh-form' }, inp, h('button', { class: 'oh-btn', type: 'button', onclick: add }, 'Create')));
    const names = Object.keys(S.collections);
    if (!names.length) out.append(readEmpty('Create a collection to group stories you want to keep together.'));
    names.forEach((n) => {
      const items = S.collections[n].map(findStory).filter(Boolean);
      const head = h('div', { class: 'oh-chead' }, h('h2', { class: 'oh-h' }, n, h('span', { class: 'oh-meta' }, h('span', null, items.length + ' stories'))));
      const rename = h('button', { class: 'oh-btn', type: 'button', onclick: () => {
        const ri = h('input', { class: 'oh-input', type: 'text', value: n, 'aria-label': 'Rename collection' });
        const commit = () => { const v = ri.value.trim(); if (v && v !== n && !S.collections[v]) { const o = {}; for (const k of names) o[k === n ? v : k] = S.collections[k]; S.collections = o; save(); } drawReading(body); };
        ri.addEventListener('keydown', (e) => { if (e.key === 'Enter') commit(); else if (e.key === 'Escape') drawReading(body); });
        head.replaceChildren(ri, h('button', { class: 'oh-btn', type: 'button', onclick: commit }, 'Save'));
        ri.focus(); ri.select();
      } }, 'Rename');
      const del = h('button', { class: 'oh-btn', type: 'button', onclick: () => { delete S.collections[n]; save(); drawReading(body); } }, 'Delete');
      head.append(h('div', { class: 'oh-chead-a' }, rename, del));
      const sec = h('section', { class: 'oh-coll' }, head);
      items.forEach((s) => sec.append(rowEl(s, { remove: () => { S.collections[n] = S.collections[n].filter((i) => i !== s.id); save(); drawReading(body); }, removeLabel: 'Remove from collection' })));
      out.append(sec);
    });
  }

  // ----- customize sheet -----
  function openSheet() {
    if (sheet) return;
    const prev = document.activeElement;
    const back = h('div', { class: 'oh-back', onclick: closeSheet });
    const sbody = h('div', { class: 'oh-sbody' });
    const panelEl = h('aside', { class: 'oh-sheet', role: 'dialog', 'aria-modal': 'true', 'aria-label': 'Customize hub' },
      h('div', { class: 'oh-shead' }, h('h2', null, 'Customize'), h('button', { class: 'oh-act', type: 'button', 'aria-label': 'Close', 'data-fk': 'close', onclick: closeSheet }, ico('close'))), sbody);
    const wrap = h('div', { class: 'oh-sheetwrap' }, back, panelEl);
    wrap.addEventListener('keydown', (e) => {
      if (e.key === 'Escape') { e.stopPropagation(); closeSheet(); return; }
      if (e.key !== 'Tab') return;
      const f = [...panelEl.querySelectorAll('button,input,select,[tabindex="0"]')].filter((x) => !x.disabled);
      const first = f[0], last = f[f.length - 1];
      if (e.shiftKey && document.activeElement === first) { e.preventDefault(); last.focus(); }
      else if (!e.shiftKey && document.activeElement === last) { e.preventDefault(); first.focus(); }
    });
    root.append(wrap);
    sheet = { wrap, sbody, prev, draw: () => drawSheet(sbody) };
    sheet.draw();
    requestAnimationFrame(() => { wrap.classList.add('oh-in'); panelEl.querySelector('[data-fk=close]').focus(); });
  }
  function closeSheet() {
    if (!sheet) return;
    const { wrap, prev } = sheet; sheet = null;
    wrap.classList.remove('oh-in'); setTimeout(() => wrap.remove(), 240);
    if (prev && prev.focus) prev.focus();
  }
  function drawSheet(sbody) {
    const fk = document.activeElement && document.activeElement.dataset && document.activeElement.dataset.fk;
    const sc = sbody.scrollTop;
    const ch = (arr, key, fn, label) => h('div', { class: 'oh-chipset' }, arr.map((v) => h('button', { class: 'oh-tag', type: 'button', 'data-fk': key + v, 'aria-label': `Remove ${v} from ${label}`, onclick: () => { fn(v); } }, v, ico('close'))));
    const addRow = (ph, key, fn) => {
      const i = h('input', { class: 'oh-input', type: 'text', placeholder: ph, 'aria-label': ph, 'data-fk': key });
      const go = () => { const v = i.value.trim(); if (v) fn(v); };
      i.addEventListener('keydown', (e) => { if (e.key === 'Enter') go(); });
      return h('div', { class: 'oh-form' }, i, h('button', { class: 'oh-btn', type: 'button', onclick: go }, 'Add'));
    };
    const sec = (t, ...kids) => h('section', { class: 'oh-ss' }, h('h3', null, t), ...kids);
    const lc = (a, v) => a.some((x) => x.toLowerCase() === v.toLowerCase());
    const changed = (wl) => { prefsChanged(); renderTabs(); if (wl && active === 'markets') refreshMarkets(true); if (!tabsNow().some((t) => t.id === active)) show(null); sheet && sheet.draw(); };
    const mv = (arr, i, d) => { const j = i + d; if (j < 0 || j >= arr.length) return false; [arr[i], arr[j]] = [arr[j], arr[i]]; return true; };

    const secRows = S.order.map((id, i) => {
      const t = ALL.find((x) => x.id === id), vis = !S.hidden.includes(id);
      return h('li', { class: 'oh-li' },
        h('label', { class: 'oh-chk' }, h('input', { type: 'checkbox', checked: vis, 'data-fk': 'v' + id, onchange: (e) => { S.hidden = e.target.checked ? S.hidden.filter((x) => x !== id) : [...S.hidden, id]; changed(); } }), t.label),
        h('span', { class: 'oh-lia' },
          h('button', { class: 'oh-act', type: 'button', 'aria-label': `Move ${t.label} earlier`, 'data-fk': 'u' + id, disabled: i === 0, onclick: () => { mv(S.order, i, -1); changed(); } }, ico('up')),
          h('button', { class: 'oh-act', type: 'button', 'aria-label': `Move ${t.label} later`, 'data-fk': 'd' + id, disabled: i === S.order.length - 1, onclick: () => { mv(S.order, i, 1); changed(); } }, ico('down'))));
    });
    const sugg = [...seenTopics].filter((t) => !lc(S.follow, t) && !lc(S.hideTopics, t)).slice(0, 14);
    const srcs = new Map();
    (feeds.SECTIONS || []).forEach((s) => ((feeds.sources && feeds.sources(s.id)) || []).forEach((x) => srcs.set(x.id, x)));
    let dragI = -1;
    const wl = S.watchlist.map((id, i) => {
      const ins = feeds.instrument && feeds.instrument(id);
      return h('li', { class: 'oh-li', draggable: 'true',
        ondragstart: (e) => { dragI = i; e.dataTransfer.effectAllowed = 'move'; e.dataTransfer.setData('text/plain', id); },
        ondragover: (e) => e.preventDefault(),
        ondrop: (e) => { e.preventDefault(); if (dragI >= 0 && dragI !== i) { const [m] = S.watchlist.splice(dragI, 1); S.watchlist.splice(i, 0, m); changed(true); } dragI = -1; } },
        h('span', { class: 'oh-grip', 'aria-hidden': 'true' }, '⋮⋮'),
        h('span', { class: 'oh-lname' }, (ins && (ins.name || ins.symbol)) || id, h('span', { class: 'oh-sym' }, (ins && ins.symbol) || '')),
        h('span', { class: 'oh-lia' },
          h('button', { class: 'oh-act', type: 'button', 'aria-label': `Move ${id} up`, 'data-fk': 'wu' + id, disabled: i === 0, onclick: () => { mv(S.watchlist, i, -1); changed(true); } }, ico('up')),
          h('button', { class: 'oh-act', type: 'button', 'aria-label': `Move ${id} down`, 'data-fk': 'wd' + id, disabled: i === S.watchlist.length - 1, onclick: () => { mv(S.watchlist, i, 1); changed(true); } }, ico('down')),
          h('button', { class: 'oh-act', type: 'button', 'aria-label': `Remove ${id}`, 'data-fk': 'wr' + id, onclick: () => { S.watchlist.splice(i, 1); changed(true); } }, ico('close'))));
    });
    const avail = instList().filter((x) => !S.watchlist.includes(x.id));
    const sel = h('select', { class: 'oh-sel', 'aria-label': 'Add instrument', 'data-fk': 'wsel' }, h('option', { value: '' }, 'Add instrument'), avail.map((x) => h('option', { value: x.id }, x.name || x.symbol || x.id)));
    sel.addEventListener('change', () => { if (sel.value) { S.watchlist.push(sel.value); changed(true); } });

    sbody.replaceChildren(
      sec('Sections', h('ul', { class: 'oh-ul' }, secRows)),
      sec('Followed topics', ch(S.follow, 'ft', (v) => { S.follow = S.follow.filter((x) => x !== v); changed(); }, 'followed topics'),
        sugg.length && h('div', { class: 'oh-chipset oh-sugg' }, sugg.map((t) => h('button', { class: 'oh-tag oh-tag-add', type: 'button', 'data-fk': 'sg' + t, onclick: () => { S.follow.push(t); changed(); } }, '+ ' + t))),
        addRow('Follow a topic', 'addf', (v) => { if (!lc(S.follow, v)) { S.follow.push(v); S.hideTopics = S.hideTopics.filter((x) => x.toLowerCase() !== v.toLowerCase()); changed(); } })),
      sec('Hidden topics', ch(S.hideTopics, 'ht', (v) => { S.hideTopics = S.hideTopics.filter((x) => x !== v); changed(); }, 'hidden topics'),
        addRow('Hide a topic', 'addh', (v) => { if (!lc(S.hideTopics, v)) { S.hideTopics.push(v); S.follow = S.follow.filter((x) => x.toLowerCase() !== v.toLowerCase()); changed(); } })),
      sec('Followed companies', ch(S.companies, 'fc', (v) => { S.companies = S.companies.filter((x) => x !== v); changed(); }, 'followed companies'),
        addRow('Follow a company', 'addc', (v) => { if (!lc(S.companies, v)) { S.companies.push(v); changed(); } })),
      sec('Muted sources', srcs.size ? h('ul', { class: 'oh-ul' }, [...srcs.values()].map((x) => h('li', { class: 'oh-li' }, h('label', { class: 'oh-chk' },
        h('input', { type: 'checkbox', checked: S.muted.includes(x.id), 'data-fk': 'm' + x.id, onchange: (e) => { S.muted = e.target.checked ? [...S.muted, x.id] : S.muted.filter((i) => i !== x.id); changed(); } }), x.name, h('span', { class: 'oh-sym' }, x.host || ''))))) : h('p', { class: 'oh-note' }, 'No sources listed.')),
      sec('Density', h('div', { class: 'oh-seg', role: 'radiogroup', 'aria-label': 'Density' }, ['comfortable', 'compact'].map((d) => h('button', {
        class: 'oh-subtab', type: 'button', role: 'radio', 'aria-checked': String(S.density === d), 'data-fk': 'den' + d, onclick: () => { S.density = d; changed(); },
      }, d[0].toUpperCase() + d.slice(1))))),
      sec('Watchlist', h('ul', { class: 'oh-ul' }, wl), h('div', { class: 'oh-form' }, sel),
        addRow('US ticker, for example TSLA', 'addt', (v) => {
          const t = v.toUpperCase();
          if (!/^[A-Z][A-Z.\-]{0,5}$/.test(t)) { toast('Use a US ticker such as TSLA'); return; }
          if (!S.watchlist.includes('stock:' + t)) { S.watchlist.push('stock:' + t); changed(true); }
        })));
    sbody.scrollTop = sc;
    if (fk) { const n = [...sbody.querySelectorAll('[data-fk]')].find((x) => x.dataset.fk === fk); if (n && !n.disabled) n.focus(); }
  }
  // ----- public API -----
  const api = {
    show,
    refresh() {
      if (active === 'markets') { refreshMarkets(true); return fetchSection('markets', true); }
      if (cur && active !== 'reading' && !ALL.find((t) => t.id === active).extra) return fetchSection(active, true);
    },
    cityHeadlines(city, el) {
      el.replaceChildren(h('p', { class: 'oh-ch-note' }, 'Loading headlines.'));
      Promise.resolve(feeds.cityHeadlines ? feeds.cityHeadlines(city) : []).then((r) => {
        const list = (Array.isArray(r) ? r : (r && r.stories) || []).filter(okStory).slice(0, 5);
        if (!list.length) { el.replaceChildren(h('p', { class: 'oh-ch-note' }, 'No headlines for this city right now.')); return; }
        el.replaceChildren(...list.map((s) => h('a', { class: 'oh-ch', href: s.url, rel: 'noopener noreferrer', onclick: () => record(s) },
          h('span', { class: 'oh-ch-m' }, [s.source || s.host, ago(s.published)].filter(Boolean).join(' · ')), h('span', { class: 'oh-ch-t' }, s.title))));
      }).catch(() => el.replaceChildren(h('p', { class: 'oh-ch-note' }, 'Headlines are unavailable right now.')));
    },
    destroy() {
      clearInterval(timer); clearInterval(labelT); clearTimeout(toastT); tok++;
      cleanups.forEach((f) => f());
      if (ro) ro.disconnect();
      if (io) io.disconnect();
      extras.forEach((e) => e.element.remove());
      root.remove();
    },
  };
  on(window, 'online', redraw); on(window, 'offline', redraw);

  renderTabs();
  show(opts.initialSection || S.section || (tabsNow()[0] || {}).id);
  return api;
}

window.OnyxHub = { mount };
})();
