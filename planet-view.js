/* OnyxPlanetView: open any planet of the start page solar system as a 3D body you can turn and zoom.
 * Part 1 is data and formatting (browser and node): the fact table, the render definitions, text helpers.
 * Part 2 is the controller: info panel, planet switcher, and the fly in and out of the system view.
 * The 3D drawing is globe.js (setBody), on the same canvas and WebGL context as the Earth.
 */
(function (root) {
  'use strict';
  const TAU = Math.PI * 2;

  // Order by distance from the Sun. Earth is in the row but is the main globe, not a planet view.
  const ORDER = ['mercury', 'venus', 'earth', 'mars', 'jupiter', 'saturn', 'uranus', 'neptune'];

  // Physical reference values: NASA Space Science Data Coordinated Archive, Planetary Fact Sheet
  // (nssdc.gsfc.nasa.gov/planetary/factsheet). radiusKm is equatorial. rotationH is the sidereal rotation period
  // in hours, negative when retrograde (Venus, Uranus). tiltDeg is the obliquity to the orbit. tempC is the mean
  // temperature (for the four giants, at the 1 bar level; they have no surface). oblate is (a - b) / a.
  // Moon counts are the confirmed counts listed by NASA when this was written and grow with discoveries.
  const FACTS = {
    mercury: { name: 'Mercury', radiusKm: 2439.5, rotationH: 1407.6, orbitDays: 88.0, tiltDeg: 0.034, moons: 0, tempC: 167, oblate: 0, gas: false },
    venus: { name: 'Venus', radiusKm: 6052, rotationH: -5832.5, orbitDays: 224.7, tiltDeg: 177.4, moons: 0, tempC: 464, oblate: 0, gas: false },
    earth: { name: 'Earth', radiusKm: 6378.137, rotationH: 23.9, orbitDays: 365.2, tiltDeg: 23.4, moons: 1, tempC: 15, oblate: 0.00335, gas: false },
    mars: { name: 'Mars', radiusKm: 3396, rotationH: 24.6, orbitDays: 687.0, tiltDeg: 25.2, moons: 2, tempC: -65, oblate: 0.00589, gas: false },
    jupiter: { name: 'Jupiter', radiusKm: 71492, rotationH: 9.9, orbitDays: 4331, tiltDeg: 3.1, moons: 95, tempC: -110, oblate: 0.06487, gas: true },
    saturn: { name: 'Saturn', radiusKm: 60268, rotationH: 10.7, orbitDays: 10747, tiltDeg: 26.7, moons: 274, tempC: -140, oblate: 0.09796, gas: true },
    uranus: { name: 'Uranus', radiusKm: 25559, rotationH: -17.2, orbitDays: 30589, tiltDeg: 97.8, moons: 28, tempC: -195, oblate: 0.0229, gas: true },
    neptune: { name: 'Neptune', radiusKm: 24764, rotationH: 16.1, orbitDays: 59800, tiltDeg: 28.3, moons: 16, tempC: -200, oblate: 0.0171, gas: true },
  };
  const EARTH_RADIUS_KM = 6378.137;

  // Credits of the maps in planets/ (files that exist are listed in planets/CREDITS.md). Saturn's globe, Uranus and
  // Neptune have no global map, so they stay a labelled illustration. Empty credit = no real map for that body.
  const CREDITS = {
    mercury: 'MESSENGER mosaic · NASA/JHU APL/Carnegie Institution, via USGS',
    venus: 'Magellan radar map of the surface below the clouds · NASA/JPL, via USGS',
    mars: 'Viking colour mosaic · NASA/JPL/USGS',
    jupiter: 'Cassini map · NASA/JPL/Space Science Institute',
    saturn: '', uranus: '', neptune: '',
  };
  const RING_CREDIT = 'Rings: Cassini ring profile · NASA/JPL/Space Science Institute';
  const ILLUSTRATION = 'Surface is an illustration until NASA maps are added.';

  // How each body is drawn (globe.js setBody). kind picks the procedural look; base is an sRGB tint; tilt is the
  // axial tilt applied as a roll of the view; atm is [r, g, b, strength] of the rim glow; view is the opening view.
  const D2R = Math.PI / 180;
  const spinRate = (h) => (TAU / 180) * Math.min(2.4, Math.max(0.25, 24 / Math.abs(h))); // stylised, always eastward about the pole
  const LOOKS = {
    mercury: { kind: 1, base: [0.6, 0.58, 0.56], atm: [0, 0, 0, 0], view: { lat: 10, lon: 40 } },
    venus: { kind: 2, base: [0.93, 0.84, 0.6], atm: [0.9, 0.8, 0.5, 0.5], view: { lat: 8, lon: 0 } },
    mars: { kind: 3, base: [0.66, 0.36, 0.22], atm: [0.8, 0.55, 0.4, 0.15], view: { lat: 6, lon: 70 } },
    jupiter: { kind: 4, base: [0.84, 0.74, 0.58], atm: [0.8, 0.7, 0.55, 0.3], view: { lat: 6, lon: 52 } },
    saturn: { kind: 5, base: [0.84, 0.76, 0.55], atm: [0.9, 0.8, 0.55, 0.25], view: { lat: 6, lon: 0 }, ring: [1.24, 2.27], ringTexRange: [1.24, 2.33] },
    uranus: { kind: 6, base: [0.67, 0.9, 0.93], atm: [0.6, 0.9, 0.95, 0.4], view: { lat: 10, lon: 0 } },
    neptune: { kind: 7, base: [0.2, 0.33, 0.78], atm: [0.3, 0.5, 1, 0.4], view: { lat: 10, lon: 0 } },
  };
  const MAPS = { mercury: 'planets/mercury.jpg', venus: 'planets/venus.jpg', mars: 'planets/mars.jpg', jupiter: 'planets/jupiter.jpg' };
  const RING_MAP = 'planets/saturn-rings.png';

  // textures: optional { id: dataURL, 'saturn-rings': dataURL } from planet-textures.js; null = use the file paths.
  function bodyDef(id, textures) {
    const f = FACTS[id], l = LOOKS[id];
    if (!f || !l) return null;
    const pick = (key, path) => (textures ? textures[key] || null : path);
    return Object.assign({}, l, {
      id, label: f.name, q: 1 - f.oblate, tilt: f.tiltDeg, spin: spinRate(f.rotationH),
      tex: MAPS[id] ? pick(id, MAPS[id]) : null,
      ringTex: l.ring ? pick('saturn-rings', RING_MAP) : null,
    });
  }

  // ---- text helpers
  const fmtAU = (v) => v.toFixed(2) + ' AU';
  const fmtLight = (m) => (m < 100 ? m.toFixed(1) : Math.round(m)) + ' min';
  const fmtPeriod = (d) => (d < 1000 ? d.toFixed(1) + ' days' : (d / 365.25).toFixed(d / 365.25 < 100 ? 2 : 1) + ' years');
  function fmtRotation(h) {
    const a = Math.abs(h), t = a >= 72 ? (a / 24).toFixed(1) + ' days' : a.toFixed(1) + ' h';
    return h < 0 ? t + ', retrograde' : t;
  }
  const fmtRadius = (km) => { const r = km / EARTH_RADIUS_KM; return (r < 3 ? r.toFixed(2) : r.toFixed(1)) + ' × Earth'; };
  const fmtTemp = (f) => (f.tempC < 0 ? '−' + Math.abs(f.tempC) : String(f.tempC)) + ' °C' + (f.gas ? ' (1 bar)' : '');
  // Rows of the info panel for planet `id`. pos: OnyxSolar.positions entry (or null), lit: 0..1 face lit as seen from Earth.
  function rows(id, pos, lit) {
    const f = FACTS[id], out = [];
    if (pos) {
      out.push(['From the Sun', fmtAU(pos.r) + ' · ' + fmtLight(pos.r * 8.316746)]);
      out.push(['From Earth', fmtAU(pos.dEarth) + ' · ' + fmtLight(pos.lightMin)]);
    }
    out.push(['Year', fmtPeriod(f.orbitDays)]);
    out.push(['Day (sidereal)', fmtRotation(f.rotationH)]);
    out.push(['Axial tilt', f.tiltDeg.toFixed(f.tiltDeg < 1 ? 2 : 1) + '°']);
    out.push(['Radius', fmtRadius(f.radiusKm)]);
    out.push(['Known moons', String(f.moons)]);
    out.push(['Mean temperature', fmtTemp(f)]);
    if (lit != null) out.push(['Lit, seen from Earth', Math.round(lit * 100) + '%']);
    return out;
  }
  const api = { ORDER, FACTS, CREDITS, RING_CREDIT, ILLUSTRATION, LOOKS, bodyDef, rows, fmtPeriod, fmtRotation, fmtRadius, fmtTemp, spinRate };

  /* ------------------------------------------------------------------ controller (browser only) */
  const clamp = (x, a, b) => Math.min(b, Math.max(a, x));
  const smooth = (a, b, x) => { const t = clamp((x - a) / (b - a), 0, 1); return t * t * (3 - 2 * t); };
  const CSS = `
.planet-card{z-index:21}
.pc-eyebrow{margin-top:var(--space-1);font:500 11px/1.4 var(--mono);letter-spacing:.08em;color:var(--text-subtle);text-transform:uppercase}
.pc-switch{display:flex;align-items:center;gap:var(--space-1);margin:0 0 var(--space-3)}
.pc-step,.pc-name{border:0;border-radius:6px;background:transparent;color:var(--text-subtle);font:500 11px/1 var(--mono);letter-spacing:.06em;text-transform:uppercase;cursor:pointer;transition:background-color 160ms ease,color 160ms ease}
.pc-step{width:24px;height:24px;flex:0 0 auto;font-size:16px}
.pc-names{display:flex;flex:1;justify-content:space-between;min-width:0}
.pc-name{height:24px;padding:0 4px}
.pc-step:hover:not([disabled]),.pc-name:hover{background:var(--surface-hover);color:var(--text)}
.pc-step[disabled]{opacity:.3;cursor:default}
.pc-name[aria-current="true"]{color:var(--text);box-shadow:inset 0 -1px 0 var(--accent,#fff)}
.pc-step:focus-visible,.pc-name:focus-visible{outline:2px solid var(--border-focus,#fff);outline-offset:-2px}
.pc-cap{margin:0;font:500 11px/1.5 var(--mono);letter-spacing:.04em;color:var(--text-subtle)}
.pc-cap:empty{display:none}
.pc-cap + .pc-cap{margin-top:var(--space-1)}
.planet-card .city-card-facts{margin:var(--space-3) 0}
@media (max-width:1100px){.planet-card{bottom:calc(var(--space-4) + 72px)}}
@media (max-width:480px){.pc-switch{gap:0}.pc-name{padding:0 2px;font-size:10px;letter-spacing:0}}`;

  // o: { stage, globeEl, hero, getGlobe(), getSolar(), calm(), bez(t), onOpen(), onLeaveToEarth(), restoreGlobe() }
  function create(o) {
    if (!document.getElementById('onyx-planet-css')) {
      const s = document.createElement('style'); s.id = 'onyx-planet-css'; s.textContent = CSS; document.head.appendChild(s);
    }
    const mk = (tag, cls, txt) => { const e = document.createElement(tag); if (cls) e.className = cls; if (txt != null) e.textContent = txt; return e; };
    const card = mk('div', 'city-card planet-card'); card.hidden = true; card.setAttribute('role', 'dialog'); card.setAttribute('aria-labelledby', 'pc-title');
    const head = mk('div', 'city-card-head'), titleBox = mk('div');
    const title = mk('div', 'city-card-name'); title.id = 'pc-title';
    const eyebrow = mk('div', 'pc-eyebrow');
    const close = mk('button', 'city-card-close', '×'); close.type = 'button'; close.setAttribute('aria-label', 'Back to the solar system'); close.title = 'Back to the solar system (Esc)';
    titleBox.append(title, eyebrow); head.append(titleBox, close);
    const dl = mk('dl', 'city-card-facts');
    const sw = mk('nav', 'pc-switch'); sw.setAttribute('aria-label', 'Planets');
    const prev = mk('button', 'pc-step', '‹'), next = mk('button', 'pc-step', '›'), names = mk('div', 'pc-names');
    prev.type = next.type = 'button'; prev.setAttribute('aria-label', 'Previous planet, closer to the Sun'); next.setAttribute('aria-label', 'Next planet, further from the Sun');
    const nameBtns = ORDER.map((id) => {
      const b = mk('button', 'pc-name', FACTS[id].name.slice(0, 3)); b.type = 'button'; b.title = FACTS[id].name; b.setAttribute('aria-label', FACTS[id].name);
      b.addEventListener('click', () => go(id)); names.append(b); return b;
    });
    sw.append(prev, names, next);
    const cap1 = mk('p', 'pc-cap'), cap2 = mk('p', 'pc-cap');
    card.append(head, dl, sw, cap1, cap2); o.hero.appendChild(card);

    let cur = null, busy = false, wanted = {}, texturesP = null, raf = 0, timer = 0, texState = {};
    const self = { get active() { return !!cur; }, get busy() { return busy; } };

    function loadTextures() { // planet-textures.js (data URLs, written by build.sh) loads once, on first use
      if (texturesP) return texturesP;
      texturesP = new Promise((res) => {
        if (window.OnyxPlanetTextures) return res(window.OnyxPlanetTextures);
        const sc = document.createElement('script'); sc.src = 'planet-textures.js';
        sc.onload = () => res(window.OnyxPlanetTextures || null); sc.onerror = () => res(null); // no file: use the image paths
        document.head.append(sc);
      });
      return texturesP;
    }

    function light(id) {
      const S = window.OnyxSolar, pos = S.positions(new Date()), q = pos.find((p) => p.id === id), e = pos.find((p) => p.id === 'earth');
      return { pos: q, v: S.lightVector(q, e) };
    }
    function fill(id) {
      const L = light(id), f = FACTS[id], i = ORDER.indexOf(id), g = o.getGlobe();
      g && g.setLight(L.v);
      title.textContent = f.name;
      eyebrow.textContent = 'Planet ' + (i + 1) + ' of 8 from the Sun';
      dl.textContent = '';
      rows(id, L.pos, (1 + L.v[2]) / 2).forEach(([k, v]) => { const dt = mk('dt', null, k), dd = mk('dd', null, v); if (/AU/.test(v)) dd.title = 'Astronomical units · minutes of light travel'; dl.append(dt, dd); });
      prev.disabled = i === 0; next.disabled = i === ORDER.length - 1;
      nameBtns.forEach((b, j) => b.setAttribute('aria-current', j === i ? 'true' : 'false'));
      caption(id);
    }
    function caption(id) {
      const expect = !!wanted[id], st = texState[id] || {};
      let a = '', b = '';
      if (st.map) a = CREDITS[id]; else if (!expect || st.map === false) a = ILLUSTRATION;
      if (id === 'saturn' && st.ring) b = RING_CREDIT;
      cap1.textContent = a; cap2.textContent = b;
    }
    self.onTexture = (r) => { (texState[r.id] = texState[r.id] || {})[r.kind === 'ring' ? 'ring' : 'map'] = r.ok; if (cur === r.id) caption(r.id); };

    const timeTick = () => { if (cur && !document.hidden) fill(cur); };
    // animation helper: fn(k) for k 0..1 over dur ms
    function anim(dur, fn, done) {
      cancelAnimationFrame(raf); const t0 = performance.now();
      const step = (ts) => { const k = clamp((ts - t0) / dur, 0, 1); fn(k); if (k < 1) raf = requestAnimationFrame(step); else { raf = 0; done && done(); } };
      raf = requestAnimationFrame(step);
    }
    // Where the body sits on the stage for k = 0 (its glyph in the system view): translate px and scale.
    function from(id) {
      const s = o.getSolar(), g = o.getGlobe(), sp = s && s.planetScreen(id), W = o.stage.clientWidth, H = o.stage.clientHeight;
      const def = bodyDef(id, null), ext = def.ring ? def.ring[1] * 1.04 : 1, limb = g.limbPx() || Math.min(W, H) * 0.24;
      if (!sp) return { dx: 0, dy: 0, sc: 0.05 };
      return { dx: sp.x - W / 2, dy: sp.y - H / 2, sc: clamp(Math.max(sp.r, 2) * ext / limb, 0.01, 1) };
    }
    function place(f, k) { // k: 0 at the glyph, 1 centred
      const g = o.globeEl, e = o.bez(k), sc = Math.pow(f.sc, 1 - e);
      g.style.willChange = 'transform, opacity';
      g.style.transform = 'translate(' + (f.dx * (1 - e)).toFixed(2) + 'px,' + (f.dy * (1 - e)).toFixed(2) + 'px) scale(' + sc.toFixed(5) + ')';
      g.style.opacity = smooth(0, 0.3, k).toFixed(3);
    }
    function rest() { const g = o.globeEl; g.style.transform = ''; g.style.opacity = ''; g.style.willChange = ''; }

    async function open(id) {
      const g = o.getGlobe(), s = o.getSolar();
      if (cur || busy || !g || !g.isWebGL || !s || !FACTS[id] || id === 'earth') return false;
      busy = true;
      const tex = await loadTextures();
      const def = bodyDef(id, tex); wanted[id] = !!def.tex;
      if (!g.setBody(def)) { busy = false; return false; }
      const f = from(id); // after setBody: the zoom is the planet's opening zoom
      cur = id; o.onOpen && o.onOpen();
      fill(id); card.hidden = false; o.globeEl.inert = false;
      clearInterval(timer); timer = setInterval(timeTick, 60000);
      if (o.calm()) {
        anim(200, (k) => { o.globeEl.style.opacity = k.toFixed(3); s.setFade(1 - k); }, () => { rest(); busy = false; });
      } else {
        anim(700, (k) => { place(f, k); s.setFade(1 - smooth(0, 0.7, k)); }, () => { rest(); busy = false; });
      }
      return true;
    }
    // Back to the system view (toEarth: carry on to the main globe afterwards).
    function leave(toEarth) {
      const g = o.getGlobe(), s = o.getSolar();
      if (!cur || busy) return;
      busy = true; const id = cur; const f = from(id);
      clearInterval(timer); card.hidden = true;
      const finish = () => {
        g.setBody(null); cur = null; rest(); s.setFade(1); o.globeEl.inert = true; o.restoreGlobe(); busy = false;
        if (toEarth && o.onLeaveToEarth) o.onLeaveToEarth();
      };
      if (o.calm()) anim(200, (k) => { o.globeEl.style.opacity = (1 - k).toFixed(3); s.setFade(k); }, finish);
      else anim(560, (k) => { place(f, 1 - k); s.setFade(smooth(0, 0.7, k)); }, finish);
    }
    // Hop to another planet: the old one slides away along the direction of travel, the new one arrives from the other side.
    function go(id) {
      if (!cur || busy || id === cur) return;
      if (id === 'earth') { leave(true); return; }
      const g = o.getGlobe(), dir = ORDER.indexOf(id) > ORDER.indexOf(cur) ? 1 : -1, el = o.globeEl, calm = o.calm();
      busy = true;
      const slide = (x, a) => { el.style.willChange = 'transform, opacity'; el.style.transform = calm ? '' : 'translateX(' + (x * 7).toFixed(2) + '%)'; el.style.opacity = a.toFixed(3); };
      loadTextures().then((tex) => {
        anim(calm ? 100 : 220, (k) => slide(-dir * o.bez(k), 1 - k), () => {
          const def = bodyDef(id, tex); wanted[id] = !!def.tex;
          cur = id; g.setBody(def); fill(id);
          anim(calm ? 100 : 480, (k) => slide(dir * (1 - o.bez(k)), k), () => { rest(); busy = false; });
        });
      });
    }
    prev.addEventListener('click', () => { const i = ORDER.indexOf(cur); if (i > 0) go(ORDER[i - 1]); });
    next.addEventListener('click', () => { const i = ORDER.indexOf(cur); if (i < ORDER.length - 1) go(ORDER[i + 1]); });
    close.addEventListener('click', () => leave(false));
    Object.assign(self, { open, leave, go, current: () => cur, card });
    return self;
  }

  api.create = create;
  if (typeof module !== 'undefined') module.exports = api; else root.OnyxPlanetView = api;
})(typeof window !== 'undefined' ? window : this);
