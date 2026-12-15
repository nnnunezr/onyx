/* OnyxSolar: the solar system behind the start page globe.
 * Part 1 is pure astronomy (browser and node). Part 2 is a cheap 2D canvas layer that the globe zooms out into.
 *
 * DATA: E.M. Standish, "Keplerian Elements for Approximate Positions of the Major Planets" (JPL), Table 1,
 * valid 1800 to 2050. Per planet: a (AU), e, I, L, long. perihelion, long. node (degrees), value at J2000 plus
 * rate per Julian century. Earth is the Earth-Moon barycentre (4,700 km from Earth, invisible at this scale).
 * Frame: heliocentric ecliptic of J2000. Longitudes of date are larger by about 1.397 deg per century (precession).
 */
(function (root) {
  'use strict';
  const RAD = Math.PI / 180, DEG = 180 / Math.PI, TAU = Math.PI * 2;
  const AU_LIGHT_MIN = 8.316746; // light minutes per AU (499.0048 s)

  // [a, da, e, de, I, dI, L, dL, peri, dperi, node, dnode]
  const TABLE = [
    ['mercury', 'Mercury', [0.38709927, 0.00000037, 0.20563593, 0.00001906, 7.00497902, -0.00594749, 252.25032350, 149472.67411175, 77.45779628, 0.16047689, 48.33076593, -0.12534081]],
    ['venus', 'Venus', [0.72333566, 0.00000390, 0.00677672, -0.00004107, 3.39467605, -0.00078890, 181.97909950, 58517.81538729, 131.60246718, 0.00268329, 76.67984255, -0.27769418]],
    ['earth', 'Earth', [1.00000261, 0.00000562, 0.01671123, -0.00004392, -0.00001531, -0.01294668, 100.46457166, 35999.37244981, 102.93768193, 0.32327364, 0.0, 0.0]],
    ['mars', 'Mars', [1.52371034, 0.00001847, 0.09339410, 0.00007882, 1.84969142, -0.00813131, -4.55343205, 19140.30268499, -23.94362959, 0.44441088, 49.55953891, -0.29257343]],
    ['jupiter', 'Jupiter', [5.20288700, -0.00011607, 0.04838624, -0.00013253, 1.30439695, -0.00183714, 34.39644051, 3034.74612775, 14.72847983, 0.21252668, 100.47390909, 0.20469106]],
    ['saturn', 'Saturn', [9.53667594, -0.00125060, 0.05386179, -0.00050991, 2.48599187, 0.00193609, 49.95424423, 1222.49362201, 92.59887831, -0.41897216, 113.66242448, -0.28867794]],
    ['uranus', 'Uranus', [19.18916464, -0.00196176, 0.04725744, -0.00004397, 0.77263783, -0.00242939, 313.23810451, 428.48202785, 170.95427630, 0.40805281, 74.01692503, 0.04240589]],
    ['neptune', 'Neptune', [30.06992276, 0.00026291, 0.00859048, 0.00005105, 1.77004347, 0.00035372, -55.12002969, 218.45945325, 44.96476227, -0.32241464, 131.78422574, -0.00508664]],
  ];
  const IDS = TABLE.map((r) => r[0]);

  const centuries = (date) => (date.getTime() / 86400000 + 2440587.5 - 2451545) / 36525; // UTC taken as TT (about 69 s)
  const elementsAt = (row, T) => { const o = []; for (let i = 0; i < 6; i++) o.push(row[2 * i] + row[2 * i + 1] * T); return o; };

  function solveKepler(Mrad, e) { // E - e sin E = M, Newton iteration
    const M = Mrad - TAU * Math.round(Mrad / TAU);
    let E = M + e * Math.sin(M);
    for (let i = 0; i < 20; i++) {
      const d = (E - e * Math.sin(E) - M) / (1 - e * Math.cos(E));
      E -= d; if (Math.abs(d) < 1e-12) break;
    }
    return E;
  }
  // Orbital plane point for eccentric anomaly E, then rotated into the ecliptic: [x, y, z] in AU.
  function fromE(el, E) {
    const a = el[0], e = el[1], I = el[2] * RAD, w = (el[4] - el[5]) * RAD, N = el[5] * RAD;
    const xp = a * (Math.cos(E) - e), yp = a * Math.sqrt(1 - e * e) * Math.sin(E);
    const cw = Math.cos(w), sw = Math.sin(w), cN = Math.cos(N), sN = Math.sin(N), cI = Math.cos(I), sI = Math.sin(I);
    return [
      (cw * cN - sw * sN * cI) * xp + (-sw * cN - cw * sN * cI) * yp,
      (cw * sN + sw * cN * cI) * xp + (-sw * sN + cw * cN * cI) * yp,
      (sw * sI) * xp + (cw * sI) * yp,
    ];
  }

  // Heliocentric ecliptic positions of the eight planets at `date`, plus distances from Earth.
  function positions(date) {
    const T = centuries(date);
    const out = TABLE.map(([id, name, row]) => {
      const el = elementsAt(row, T), E = solveKepler((el[3] - el[4]) * RAD, el[1]);
      const p = fromE(el, E), r = Math.hypot(p[0], p[1], p[2]);
      return { id, name, x: p[0], y: p[1], z: p[2], r, lon: ((Math.atan2(p[1], p[0]) * DEG) % 360 + 360) % 360 };
    });
    const earth = out[2];
    for (const q of out) { q.dEarth = Math.hypot(q.x - earth.x, q.y - earth.y, q.z - earth.z); q.lightMin = q.dEarth * AU_LIGHT_MIN; }
    return out;
  }
  // The planet's orbit as n+1 ecliptic points, for drawing (shape at `date`).
  function orbitPoints(id, date, n) {
    const row = TABLE[IDS.indexOf(id)][2], el = elementsAt(row, centuries(date)), pts = [];
    for (let i = 0; i <= n; i++) { const p = fromE(el, TAU * i / n); pts.push([p[0], p[1]]); }
    return pts;
  }

  // Where the Sun is, as seen from the planet in a camera that looks at it from Earth. View space: x right, y up
  // (ecliptic north, projected), z toward the viewer. Returns the unit vector from the planet to the Sun in that
  // space, so z = cos(phase angle): +1 is a full face toward Earth, -1 is the night side toward us.
  function lightVector(q, earth) {
    const un = (v) => { const l = Math.hypot(v[0], v[1], v[2]) || 1; return [v[0] / l, v[1] / l, v[2] / l]; };
    const dt = (a, b) => a[0] * b[0] + a[1] * b[1] + a[2] * b[2];
    const zc = un([earth.x - q.x, earth.y - q.y, earth.z - q.z]), sun = un([-q.x, -q.y, -q.z]);
    let up = [-zc[2] * zc[0], -zc[2] * zc[1], 1 - zc[2] * zc[2]]; // ecliptic north minus its part along zc
    up = un(up);
    const right = [up[1] * zc[2] - up[2] * zc[1], up[2] * zc[0] - up[0] * zc[2], up[0] * zc[1] - up[1] * zc[0]]; // up x zc
    return [dt(sun, right), dt(sun, up), dt(sun, zc)];
  }

  const api = { IDS, AU_LIGHT_MIN, positions, orbitPoints, centuries, lightVector };

  /* ------------------------------------------------------------------ rendering (browser only) */
  const clamp = (x, a, b) => Math.min(b, Math.max(a, x));
  const smooth = (a, b, x) => { const t = clamp((x - a) / (b - a), 0, 1); return t * t * (3 - 2 * t); };
  const fmtAU = (v) => v.toFixed(2);
  const TILT = 0.5;      // screen y squash: the ecliptic seen 60 degrees off the pole
  const K_INNER = 2.4;   // magnification of the "inner planets" level (Jupiter's orbit just leaves the frame)
  const AU_MAX = 30.5;   // Neptune's orbit edge on the "whole system" level
  const R_EARTH = 3.5;   // Earth glyph radius, px
  // Planet look: [tint, glyph radius px]. Symbolic sizes and muted tints, not to scale.
  const LOOK = {
    mercury: ['#9b9b9f', 2], venus: ['#e4d2a0', 3], earth: ['#5b8def', R_EARTH], mars: ['#c1623f', 2.5],
    jupiter: ['#d2b48c', 6], saturn: ['#e3d6b0', 5], uranus: ['#a6dde0', 4], neptune: ['#3f5fd0', 4],
  };

  const CSS = `
.os-wrap{position:absolute;inset:0;z-index:2;pointer-events:none;overflow:visible}
.os-canvas{position:absolute;inset:0;width:100%;height:100%;display:block;touch-action:none;-webkit-user-select:none;user-select:none}
.os-on .os-canvas{pointer-events:auto;cursor:grab}
.os-on .os-canvas.os-drag{cursor:grabbing}
.os-planets{position:absolute;inset:0;pointer-events:none}
.os-fade .os-canvas,.os-fade .os-planet{pointer-events:none!important}
.os-fade .os-planet{visibility:hidden!important}
.os-planet{position:absolute;left:0;top:0;width:24px;height:24px;margin:-12px 0 0 -12px;padding:0;border:0;border-radius:50%;background:none;pointer-events:auto;cursor:pointer;visibility:hidden;outline:none;-webkit-tap-highlight-color:transparent}
.os-planet:focus-visible{outline:1px solid rgba(255,255,255,.7);outline-offset:1px}
.os-cap{position:absolute;left:0;right:0;bottom:4px;text-align:center;font:500 11px/1.4 var(--mono,ui-monospace,Menlo,monospace);letter-spacing:.12em;text-transform:uppercase;color:var(--text-subtle,#71717a);opacity:0;pointer-events:none;padding:0 8px;text-wrap:balance}`;

  function create(stage, opts) {
    opts = opts || {};
    if (!document.getElementById('onyx-solar-css')) {
      const s = document.createElement('style'); s.id = 'onyx-solar-css'; s.textContent = CSS; document.head.appendChild(s);
    }
    const call = (f, ...a) => { if (typeof f === 'function') return f(...a); };
    const nowFn = opts.now || (() => new Date());
    const wrap = document.createElement('div'); wrap.className = 'os-wrap'; wrap.style.display = 'none';
    const canvas = document.createElement('canvas'); canvas.className = 'os-canvas'; canvas.setAttribute('aria-hidden', 'true');
    const layer = document.createElement('div'); layer.className = 'os-planets';
    const cap = document.createElement('div'); cap.className = 'os-cap'; cap.setAttribute('aria-hidden', 'true');
    wrap.append(canvas, layer, cap); stage.appendChild(wrap);
    const cs = getComputedStyle(stage);
    const accent = cs.getPropertyValue('--accent').trim() || '#ffffff';
    const mono = cs.getPropertyValue('--mono').trim() || 'ui-monospace, Menlo, monospace';
    const ctx = canvas.getContext('2d');

    let cw = 0, ch = 0, dpr = 1, p = 0, level = 0, flat = false, rot = 0, hover = -1, active = false;
    let data = null, dataAt = 0, items = [], raf = 0, inView = true, destroyed = false, drag = null, geo = null;
    const cleanups = [];
    const on = (t, ev, fn, o) => { t.addEventListener(ev, fn, o); cleanups.push(() => t.removeEventListener(ev, fn, o)); };

    // A sparse fixed-seed starfield: ~0.03 percent of the pixels, dim, never moving.
    const stars = []; { let s = 20240; const rnd = () => ((s = (s * 1664525 + 1013904223) >>> 0) / 4294967296);
      for (let i = 0; i < 90; i++) stars.push([rnd(), rnd(), 0.08 + rnd() * 0.22]); }

    const buttons = IDS.map((id, i) => {
      const b = document.createElement('button'); b.type = 'button'; b.className = 'os-planet';
      on(b, 'click', () => call(opts.onSelect, data && data[i]));
      const show = (e) => { hover = i; request(); call(opts.onHover, data && data[i], e.clientX, e.clientY); };
      on(b, 'pointerenter', show); on(b, 'pointermove', show);
      on(b, 'pointerleave', () => { hover = -1; request(); call(opts.onHover, null, 0, 0); });
      on(b, 'focus', () => { const r = b.getBoundingClientRect(); hover = i; request(); call(opts.onHover, data && data[i], r.left + r.width / 2, r.top + r.height / 2); });
      on(b, 'blur', () => { hover = -1; request(); call(opts.onHover, null, 0, 0); });
      layer.appendChild(b); return b;
    });

    function refresh() {
      data = positions(nowFn()); dataAt = Date.now();
      data.forEach((q, i) => {
        buttons[i].setAttribute('aria-label', q.id === 'earth'
          ? 'Earth, ' + fmtAU(q.r) + ' AU from the Sun. Return to the globe'
          : q.name + ', ' + fmtAU(q.r) + ' AU from the Sun, ' + fmtAU(q.dEarth) + ' AU from Earth');
      });
      const d = nowFn();
      cap.textContent = 'Positions for ' + d.toLocaleDateString('en-US', { day: 'numeric', month: 'short', year: 'numeric' }) + ' · distances not to scale';
    }

    // ---- geometry. World px: Sun at the origin, radial scale ~ sqrt(AU) so all eight orbits fit (not to scale).
    function layout() {
      if (!data || !cw) return;
      const S = Math.min(cw, ch), R = 0.45 * S, k = Math.exp(Math.log(K_INNER) * (1 - level));
      const earth = data[2], a0 = Math.atan2(earth.y, earth.x);
      const toW = (x, y) => { // ecliptic AU -> world px; Earth is turned to the bottom (nearest the viewer), plus the user's rotation
        const r = Math.hypot(x, y), a = Math.atan2(y, x) - a0 - Math.PI / 2 + rot, rp = R * k * Math.sqrt(r / AU_MAX);
        return [rp * Math.cos(a), -rp * Math.sin(a) * TILT];
      };
      const ew = toW(earth.x, earth.y), gp = flat ? 1 : p;
      const sigma0 = Math.max(1.5, ((opts.globeRadius && opts.globeRadius()) || S * 0.24) / R_EARTH);
      const sigma = flat ? 1 : Math.pow(sigma0, 1 - gp);
      const cx = cw / 2, cy = ch / 2, gx = cx + ew[0] * gp, gy = cy + ew[1] * gp;
      const map = (w) => [gx + sigma * (w[0] - ew[0]), gy + sigma * (w[1] - ew[1])];
      geo = { S, cx, cy, gx, gy, sigma, sigma0, toW, map, ew };
      items = data.map((q, i) => {
        const sp = map(toW(q.x, q.y)), look = LOOK[q.id];
        return { i, q, x: sp[0], y: sp[1], r: q.id === 'earth' ? R_EARTH * sigma : look[1], color: look[0] };
      });
      const act = p >= 0.98;
      items.forEach((it) => {
        const b = buttons[it.i], vis = act && it.x > -12 && it.x < cw + 12 && it.y > -12 && it.y < ch + 12;
        b.style.visibility = vis ? 'visible' : 'hidden';
        if (vis) b.style.transform = 'translate3d(' + it.x.toFixed(1) + 'px,' + it.y.toFixed(1) + 'px,0)';
      });
      if (act !== active) { active = act; wrap.classList.toggle('os-on', act); call(opts.onActive, act); }
    }

    function applyGlobe() {
      const g = opts.globeEl; if (!g) return;
      if (p > 0.001 && !geo) return;
      if (p <= 0.001) { g.style.transform = ''; g.style.opacity = ''; g.style.willChange = ''; return; }
      if (flat) { g.style.transform = ''; g.style.opacity = String(1 - p); return; }
      const limb = (opts.globeRadius && opts.globeRadius()) || geo.S * 0.24;
      const sc = geo.sigma * R_EARTH / limb;
      g.style.willChange = 'transform, opacity';
      g.style.transform = 'translate(' + (geo.gx - geo.cx).toFixed(2) + 'px,' + (geo.gy - geo.cy).toFixed(2) + 'px) scale(' + sc.toFixed(5) + ')';
      g.style.opacity = (1 - smooth(0.6, 0.97, p)).toFixed(3);
    }

    // ---- drawing (on demand, coalesced into one rAF)
    function request() { if (!raf && !destroyed) raf = requestAnimationFrame(draw); }
    function draw() {
      raf = 0;
      if (destroyed || !geo || p <= 0.001 || document.hidden || !inView) return;
      ctx.setTransform(dpr, 0, 0, dpr, 0, 0); ctx.clearRect(0, 0, cw, ch);
      const a = flat ? p : smooth(0.15, 0.7, p), ga = flat ? p : smooth(0.55, 0.95, p), la = flat ? p : smooth(0.88, 1, p);
      cap.style.opacity = String(la * 0.85);
      if (a > 0.01) {
        ctx.fillStyle = '#fff';
        for (const s of stars) { ctx.globalAlpha = s[2] * a; ctx.fillRect(Math.round(s[0] * cw), Math.round(s[1] * ch), 1, 1); }
        ctx.globalAlpha = a; ctx.strokeStyle = 'rgba(255,255,255,0.08)'; ctx.lineWidth = 1;
        for (const id of IDS) {
          const pts = orbitPoints(id, nowFn(), 160); ctx.beginPath();
          pts.forEach((pt, j) => { const s = geo.map(geo.toW(pt[0], pt[1])); j ? ctx.lineTo(s[0], s[1]) : ctx.moveTo(s[0], s[1]); });
          ctx.stroke();
        }
        const sun = geo.map([0, 0]); // restrained warm glow, no flare
        const gr = ctx.createRadialGradient(sun[0], sun[1], 0, sun[0], sun[1], 34);
        gr.addColorStop(0, 'rgba(255,228,170,0.40)'); gr.addColorStop(0.3, 'rgba(255,214,140,0.12)'); gr.addColorStop(1, 'rgba(255,200,120,0)');
        ctx.fillStyle = gr; ctx.beginPath(); ctx.arc(sun[0], sun[1], 34, 0, TAU); ctx.fill();
        ctx.fillStyle = '#ffe9b8'; ctx.beginPath(); ctx.arc(sun[0], sun[1], 4, 0, TAU); ctx.fill();
      }
      const order = items.slice().sort((u, v) => u.y - v.y); // lower on screen = nearer = drawn later
      for (const it of order) {
        const earth = it.q.id === 'earth', al = earth ? ga : a;
        if (al < 0.01 || it.x < -40 || it.x > cw + 40 || it.y < -40 || it.y > ch + 40) continue;
        ctx.globalAlpha = al; ctx.fillStyle = it.color; ctx.beginPath(); ctx.arc(it.x, it.y, it.r, 0, TAU); ctx.fill();
        if (it.q.id === 'saturn') { ctx.strokeStyle = 'rgba(227,214,176,0.7)'; ctx.beginPath(); ctx.ellipse(it.x, it.y, 9, 2.6, -0.35, 0, TAU); ctx.stroke(); }
        if (earth) {
          ctx.strokeStyle = 'rgba(255,255,255,0.4)'; ctx.beginPath(); ctx.arc(it.x, it.y, it.r + 2, 0, TAU); ctx.stroke();
          ctx.globalAlpha = al * 0.6; ctx.strokeStyle = accent; ctx.beginPath(); ctx.arc(it.x, it.y, it.r + 6, 0, TAU); ctx.stroke();
        }
        if (it.i === hover) { ctx.globalAlpha = al; ctx.strokeStyle = 'rgba(255,255,255,0.7)'; ctx.beginPath(); ctx.arc(it.x, it.y, it.r + 4, 0, TAU); ctx.stroke(); }
      }
      if (la > 0.01) drawLabels(order, la);
      ctx.globalAlpha = 1;
    }
    // Names in 11px mono caps, Earth first, then outwards; a name is dropped if it would overlap another or a planet.
    function drawLabels(order, la) {
      ctx.font = '500 11px ' + mono; ctx.textBaseline = 'alphabetic';
      const near = items.filter((it) => it.x > -40 && it.x < cw + 40);
      const boxes = near.map((it) => ({ it, b: [it.x - it.r - 3, it.y - it.r - 3, it.x + it.r + 3, it.y + it.r + 3] }));
      const labelled = [], seq = [items[2]].concat(items.filter((it) => it.i !== 2));
      for (const it of seq) {
        if (it.x < 6 || it.x > cw - 6 || it.y < 6 || it.y > ch - 6) continue;
        const txt = it.q.name.toUpperCase(), w = ctx.measureText(txt).width;
        const tries = [[it.x + it.r + 7, it.y + 4], [it.x - it.r - 7 - w, it.y + 4], [it.x - w / 2, it.y - it.r - 8]];
        for (const [x, y] of tries) {
          const b = [x - 2, y - 10, x + w + 2, y + 3];
          if (b[0] < 4 || b[2] > cw - 4 || b[1] < 4 || b[3] > ch - 40) continue;
          // the planet's own glyph box is ignored so its name may sit right beside it
          if (boxes.some((o) => o.it !== it && b[0] < o.b[2] && b[2] > o.b[0] && b[1] < o.b[3] && b[3] > o.b[1])) continue;
          boxes.push({ it: null, b }); labelled.push([txt, x, y, it.q.id === 'earth']); break;
        }
      }
      for (const [txt, x, y, e] of labelled) { ctx.globalAlpha = la * (e ? 0.9 : 0.55); ctx.fillStyle = '#fff'; ctx.fillText(txt, x, y); }
    }

    // ---- sizing
    function resize() {
      cw = stage.clientWidth; ch = stage.clientHeight; dpr = Math.min(window.devicePixelRatio || 1, 2);
      canvas.width = Math.max(1, Math.round(cw * dpr)); canvas.height = Math.max(1, Math.round(ch * dpr));
      layout(); applyGlobe(); request();
    }
    const ro = typeof ResizeObserver === 'function' ? new ResizeObserver(() => { if (cw !== stage.clientWidth || ch !== stage.clientHeight) resize(); }) : null;
    ro && ro.observe(stage);
    const io = typeof IntersectionObserver === 'function' ? new IntersectionObserver((es) => { inView = es[es.length - 1].isIntersecting; if (inView) request(); }) : null;
    io && io.observe(stage);
    on(document, 'visibilitychange', () => { if (!document.hidden) { if (p > 0 && Date.now() - dataAt > 60000) refresh(); layout(); request(); } });
    const minute = setInterval(() => { if (p > 0 && !document.hidden && inView) { refresh(); layout(); request(); } }, 60000);

    // ---- drag: rotate the view around the ecliptic pole
    const angleAt = (e) => { const r = canvas.getBoundingClientRect(); return { a: Math.atan2(-(e.clientY - r.top - geo.cy) / TILT, e.clientX - r.left - geo.cx), d: Math.hypot(e.clientX - r.left - geo.cx, (e.clientY - r.top - geo.cy) / TILT) }; };
    on(canvas, 'pointerdown', (e) => {
      if (!active || e.button !== 0 || !geo) return;
      canvas.setPointerCapture(e.pointerId); drag = { id: e.pointerId, a: angleAt(e).a }; canvas.classList.add('os-drag');
    });
    on(canvas, 'pointermove', (e) => {
      if (!drag || e.pointerId !== drag.id) return;
      const g = angleAt(e); if (g.d < 10) return;
      let d = g.a - drag.a; d -= TAU * Math.round(d / TAU); rot += d; drag.a = g.a;
      layout(); request();
    });
    const endDrag = (e) => { if (drag && e.pointerId === drag.id) { drag = null; canvas.classList.remove('os-drag'); } };
    on(canvas, 'pointerup', endDrag); on(canvas, 'pointercancel', endDrag);

    const self = {
      // p: 0 globe .. 1 system; level: 0 inner planets .. 1 whole system; flat: crossfade only (reduced motion)
      setState(np, nl, nflat) {
        p = clamp(np, 0, 1); level = clamp(nl, 0, 1); flat = !!nflat;
        if (p <= 0.001) {
          rot = 0; wrap.style.display = 'none'; applyGlobe();
          if (active) { active = false; wrap.classList.remove('os-on'); call(opts.onActive, false); }
          buttons.forEach((b) => (b.style.visibility = 'hidden')); return;
        }
        if (wrap.style.display) { wrap.style.display = ''; if (!cw) resize(); }
        if (!data || Date.now() - dataAt > 60000) refresh();
        layout(); applyGlobe(); request();
      },
      isActive: () => active,
      // Screen spot of a planet's glyph in stage px, for the fly into it: {x, y, r} or null.
      planetScreen(id) { const it = items.find((o) => o.q.id === id); return it ? { x: it.x, y: it.y, r: it.r } : null; },
      positionOf: (id) => data && data.find((q) => q.id === id) || null,
      // 0..1: fades the whole system layer (used while a planet grows out of it); also stops it taking clicks.
      setFade(f) { wrap.style.opacity = f >= 0.999 ? '' : String(clamp(f, 0, 1)); wrap.classList.toggle('os-fade', f < 0.999); wrap.style.visibility = f <= 0.001 ? 'hidden' : ''; },
      destroy() {
        destroyed = true; cancelAnimationFrame(raf); clearInterval(minute); ro && ro.disconnect(); io && io.disconnect();
        cleanups.forEach((f) => f()); wrap.remove();
      },
    };
    return self;
  }

  api.create = create;
  if (typeof module !== 'undefined') module.exports = api; else root.OnyxSolar = api;
})(typeof window !== 'undefined' ? window : this);
