'use strict';
// Planet positions for the start page solar system (JPL/Standish Table 1 elements). No network.
const path = require('path');
const S = require(path.join(__dirname, '..', 'solar-system.js'));
const T = require(path.join(__dirname, '..', 'onyx-time.js'));

let failed = 0;
function test(name, fn) {
  try { fn(); console.log('ok:   ' + name); }
  catch (e) { failed++; console.log('FAIL: ' + name + ' (' + e.message + ')'); }
}
const near = (a, b, tol, what) => { if (!(Math.abs(a - b) <= tol)) throw new Error((what || '') + ' got ' + a + ' want ' + b + ' +-' + tol); };
const D = (s) => new Date(s);
const get = (date, id) => S.positions(date).find((p) => p.id === id);
const angDiff = (a, b) => Math.abs(((a - b + 540) % 360 + 360) % 360 - 180);
// Elements are in the J2000 frame; the sky of date has longitudes larger by ~1.397 deg per century.
const precession = (date) => 1.39697 * S.centuries(date);

test('Earth heliocentric longitude at the 2024 March equinox is 180 (Sun at 0 of date)', () => {
  const d = D('2024-03-20T03:06:00Z'), e = get(d, 'earth');
  near(angDiff(e.lon + precession(d), 180), 0, 0.5, 'of-date longitude');
  near(angDiff(e.lon, 180), 0, 1, 'J2000 longitude');
});

test('Earth distance: perihelion 0.983 AU (2024-01-03), aphelion 1.017 AU (2024-07-05)', () => {
  near(get(D('2024-01-03T00:00:00Z'), 'earth').r, 0.9833, 0.002, 'perihelion');
  near(get(D('2024-07-05T00:00:00Z'), 'earth').r, 1.0167, 0.002, 'aphelion');
});

test('distances stay inside each planet\'s known range 2000 to 2050', () => {
  const range = { mercury: [0.307, 0.467], venus: [0.718, 0.729], earth: [0.983, 1.017], mars: [1.381, 1.666],
    jupiter: [4.95, 5.46], saturn: [9.02, 10.12], uranus: [18.27, 20.1], neptune: [29.8, 30.4] };
  for (let t = D('2000-01-01T00:00:00Z').getTime(); t < D('2050-01-01T00:00:00Z').getTime(); t += 20 * 86400000) {
    for (const p of S.positions(new Date(t))) {
      const [lo, hi] = range[p.id];
      if (p.r < lo - 0.01 || p.r > hi + 0.01) throw new Error(p.id + ' ' + p.r.toFixed(3) + ' AU on ' + new Date(t).toISOString());
    }
  }
});

test('Mars opposition 2025-01-16: Earth and Mars share a heliocentric longitude', () => {
  const d = D('2025-01-16T00:00:00Z');
  near(angDiff(get(d, 'earth').lon, get(d, 'mars').lon), 0, 2);
});

test('Jupiter opposition 2024-12-07: Earth and Jupiter share a heliocentric longitude', () => {
  const d = D('2024-12-07T00:00:00Z');
  near(angDiff(get(d, 'earth').lon, get(d, 'jupiter').lon), 0, 2);
});

test('light time and Earth distance are consistent', () => {
  const d = D('2025-01-16T00:00:00Z'), m = get(d, 'mars'); // Mars at opposition: 0.64 AU away, about 5.3 light minutes
  near(m.dEarth, 0.64, 0.03); near(m.lightMin, m.dEarth * 8.3167, 1e-3); near(get(d, 'earth').dEarth, 0, 1e-12);
});

// Frame check against onyx-time.js. Seen from Earth the Sun lies 180 degrees from Earth's heliocentric longitude, so
// its ecliptic longitude of date is lon + 180 + precession, and its declination follows sin(dec) = sin(eps) sin(lambda).
// onyx-time's subsolar latitude is that same declination, computed by NOAA's independent solar series.
test('Sun direction from Earth matches onyx-time subsolar latitude through 2024', () => {
  const eps = 23.4393 * Math.PI / 180;
  for (let m = 0; m < 12; m++) {
    const d = new Date(Date.UTC(2024, m, 15, 12));
    const lam = (get(d, 'earth').lon + 180 + precession(d)) * Math.PI / 180;
    const dec = Math.asin(Math.sin(eps) * Math.sin(lam)) * 180 / Math.PI;
    near(dec, T.subsolarPoint(d).lat, 0.3, d.toISOString().slice(0, 10));
  }
});

test('orbit points close and match the planet distance range', () => {
  const pts = S.orbitPoints('mars', D('2025-01-16T00:00:00Z'), 100);
  near(pts.length, 101, 0); near(pts[0][0], pts[100][0], 1e-9);
  const r = pts.map((p) => Math.hypot(p[0], p[1]));
  near(Math.min(...r), 1.381, 0.01); near(Math.max(...r), 1.666, 0.01);
});

const PV = require(path.join(__dirname, '..', 'planet-view.js'));
const light = (date, id) => { const ps = S.positions(date); return S.lightVector(ps.find((p) => p.id === id), ps.find((p) => p.id === 'earth')); };

test('fact table: eight planets in Sun order, every field present and sane', () => {
  near(PV.ORDER.length, 8, 0);
  const keys = ['name', 'radiusKm', 'rotationH', 'orbitDays', 'tiltDeg', 'moons', 'tempC', 'oblate', 'gas'];
  PV.ORDER.forEach((id, i) => {
    const f = PV.FACTS[id]; if (!f) throw new Error('missing ' + id);
    keys.forEach((k) => { if (f[k] === undefined || (typeof f[k] === 'number' && !isFinite(f[k]))) throw new Error(id + '.' + k); });
    if (!(f.radiusKm > 2000 && f.orbitDays > 80 && f.moons >= 0 && f.oblate >= 0 && f.oblate < 0.11)) throw new Error(id + ' out of range');
    if (i && f.orbitDays <= PV.FACTS[PV.ORDER[i - 1]].orbitDays) throw new Error(id + ' not outward');
  });
  if (PV.ORDER.join() !== S.IDS.join()) throw new Error('order differs from solar-system.js');
  near(PV.FACTS.saturn.oblate, 0.098, 0.001); near(PV.FACTS.jupiter.oblate, 0.065, 0.001);
});

test('retrograde and tilt: Venus and Uranus spin backwards and are flagged', () => {
  ['venus', 'uranus'].forEach((id) => { if (!(PV.FACTS[id].rotationH < 0) || !/retrograde/.test(PV.fmtRotation(PV.FACTS[id].rotationH))) throw new Error(id); });
  if (/retrograde/.test(PV.fmtRotation(PV.FACTS.mars.rotationH))) throw new Error('mars');
  if (!(PV.FACTS.venus.tiltDeg > 90 && PV.FACTS.uranus.tiltDeg > 90 && PV.FACTS.earth.tiltDeg < 90)) throw new Error('tilt');
  const rows = PV.rows('mars', get(D('2025-01-16T00:00:00Z'), 'mars'), 1).map((r) => r[0]);
  ['From the Sun', 'From Earth', 'Year', 'Day (sidereal)', 'Axial tilt', 'Radius', 'Known moons', 'Mean temperature'].forEach((k) => { if (!rows.includes(k)) throw new Error('row ' + k); });
});

test('render definitions: only Saturn has rings, textures come from the table or the paths', () => {
  const noRing = PV.ORDER.filter((id) => id !== 'earth' && PV.bodyDef(id, null).ring);
  if (noRing.join() !== 'saturn') throw new Error('rings on ' + noRing);
  if (PV.bodyDef('mars', {}).tex !== null || PV.bodyDef('mars', { mars: 'data:x' }).tex !== 'data:x') throw new Error('texture table');
  if (PV.bodyDef('uranus', null).tex !== null) throw new Error('uranus has no honest map');
  near(PV.bodyDef('saturn', null).q, 1 - 0.09796, 1e-9);
});

test('light direction: at opposition Mars shows its lit face to Earth', () => {
  const l = light(D('2025-01-16T00:00:00Z'), 'mars');
  near(Math.hypot(l[0], l[1], l[2]), 1, 1e-9, 'unit'); if (l[2] < 0.98) throw new Error('z ' + l[2]);
  const j = light(D('2024-12-07T00:00:00Z'), 'jupiter'); if (j[2] < 0.995) throw new Error('jupiter z ' + j[2]);
});

test('light direction: Venus at inferior conjunction (2025-03-23) shows its night side', () => {
  const l = light(D('2025-03-23T00:00:00Z'), 'venus'); if (l[2] > -0.95) throw new Error('z ' + l[2]);
});

test('light direction: Sun lies to the left when the planet is west of the Sun in the sky', () => {
  const l = S.lightVector({ x: 0, y: 1.5, z: 0 }, { x: 1, y: 0, z: 0 }); // planet 90 deg ahead of Earth, morning sky
  if (!(l[0] < -0.5)) throw new Error('x ' + l[0]);
  const m = S.lightVector({ x: 0, y: -1.5, z: 0 }, { x: 1, y: 0, z: 0 }); // evening sky: Sun to the right
  if (!(m[0] > 0.5)) throw new Error('x ' + m[0]);
});

console.log(failed ? failed + ' FAILED' : 'ALL PASS');
process.exit(failed ? 1 : 0);
