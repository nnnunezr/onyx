/* OnyxGlobe: a lit, interactive 3D Earth for the Onyx new-tab page.
 * Vanilla JS + WebGL2, one full-canvas triangle, ray-sphere per pixel.
 *
 * AXIS CONVENTION (matches onyx-time.js): point (lat, lon) = [cos(lat)cos(lon), sin(lat), cos(lat)sin(lon)],
 * y = north. This frame is left-handed relative to a screen (seen from outside, east would be on the LEFT
 * of an unrotated globe). We avoid that by never rotating the sphere: the view is described by three
 * Earth-frame unit vectors, c (centre of view, outward), n (north on screen) and e (east on screen).
 * A view-space point v maps to Earth space as p = e*v.x + n*v.y + c*v.z (a mirroring matrix, which is
 * exactly what makes east appear on the RIGHT). Test: view centred on lat 0 lon 0 shows Asia on the right.
 */
(function (global) {
  'use strict';
  const D2R = Math.PI / 180, TAU = Math.PI * 2;
  const PITCH = 65 * D2R, D0 = 8.4, TANH = Math.tan(11 * D2R); // fov 22 degrees on the short side
  // The whole planet always floats inside the canvas: at the closest zoom the limb plus its halo
  // (about 4 percent of the radius) still leaves a margin. Default size is about 62 percent of that.
  const D_FIT = Math.sqrt(1 + Math.pow(1.06 / (0.96 * TANH), 2));
  const ZMIN = 0.75, ZMAX = (D0 - 1) / (D_FIT - 1), MERGE_PX = 14, IDLE_MS = 30000;
  const clamp = (x, a, b) => Math.min(b, Math.max(a, x));
  const ease = (t) => (t < 0.5 ? 4 * t * t * t : 1 - Math.pow(-2 * t + 2, 3) / 2);
  const wrap = (a) => a - TAU * Math.round(a / TAU); // to [-pi, pi]
  const camDist = (zoom) => 1 + (D0 - 1) / zoom;      // zoom is magnification; distance stays > 1
  const smooth = (a, b, x) => { const t = clamp((x - a) / (b - a), 0, 1); return t * t * (3 - 2 * t); };
  const norm3 = (v) => { const l = Math.hypot(v[0], v[1], v[2]) || 1; return [v[0] / l, v[1] / l, v[2] / l]; };
  const toVec = (lat, lon) => [Math.cos(lat) * Math.cos(lon), Math.sin(lat), Math.cos(lat) * Math.sin(lon)];

  const CSS = `
.og-wrap{position:absolute;inset:0;overflow:hidden;--og-dot:rgba(255,255,255,.92);--og-ring:rgba(255,255,255,.28)}
.og-canvas{position:absolute;inset:0;width:100%;height:100%;display:block;cursor:grab;touch-action:none;outline:none;-webkit-user-select:none;user-select:none}
.og-canvas.og-drag{cursor:grabbing}
.og-canvas.og-flat{cursor:default}
.og-canvas:focus-visible{outline:1px solid rgba(255,255,255,.3);outline-offset:-4px}
.og-markers{position:absolute;inset:0;pointer-events:none;overflow:hidden}
.og-marker{position:absolute;left:0;top:0;width:24px;height:24px;margin:-12px 0 0 -12px;padding:0;border:0;background:none;pointer-events:auto;cursor:pointer;will-change:transform;outline:none;-webkit-tap-highlight-color:transparent}
.og-marker::before{content:"";position:absolute;left:9.5px;top:9.5px;width:5px;height:5px;border-radius:50%;background:var(--og-dot);box-shadow:0 0 0 1px var(--og-ring)}
.og-marker::after{content:"";position:absolute;left:5px;top:5px;width:12px;height:12px;border-radius:50%;border:1px solid transparent;opacity:0}
.og-marker.og-pri::before{border-radius:0;width:4px;height:4px;left:10px;top:10px;transform:rotate(45deg);box-shadow:none}
.og-marker.og-sel::after{border-color:var(--accent,#fff);opacity:1;animation:og-pulse 3.6s ease-in-out infinite}
.og-marker:focus-visible::after{border-color:#fff;opacity:1}
.og-rm .og-marker.og-sel::after{animation:none}
@keyframes og-pulse{0%,100%{transform:scale(1);opacity:.95}50%{transform:scale(1.2);opacity:.45}}
@media (prefers-reduced-motion:reduce){.og-marker.og-sel::after{animation:none}}`;

  const VS = `#version 300 es
void main(){ vec2 p = vec2(float((gl_VertexID << 1) & 2), float(gl_VertexID & 2)); gl_Position = vec4(p * 2.0 - 1.0, 0.0, 1.0); }`;

  const FS = `#version 300 es
precision highp float;
uniform vec2 uRes; uniform float uD, uT; uniform mat3 uU; uniform vec3 uSun; uniform vec2 uMix;
uniform sampler2D uDay, uNight;
out vec4 outc;
const vec3 LUM = vec3(0.2126, 0.7152, 0.0722);
void main(){
  vec2 ndc = (gl_FragCoord.xy - 0.5 * uRes) / (0.5 * min(uRes.x, uRes.y));
  vec3 rd = normalize(vec3(ndc * uT, -1.0)), ro = vec3(0.0, 0.0, uD);
  float b = dot(ro, rd);
  float m = sqrt(max(uD * uD - b * b, 0.0));       // distance from sphere centre to the ray (limb at m = 1)
  float cov = clamp((1.0 - m) / max(fwidth(m), 1e-5) + 0.5, 0.0, 1.0); // 1 px antialiased limb
  vec3 n = ro + (-b - sqrt(max(1.0 - m * m, 0.0))) * rd;  // hit point = outward normal (view space)
  vec3 p = normalize(uU * n);                      // Earth-fixed direction
  float lon = atan(p.z, p.x), lat = asin(clamp(p.y, -1.0, 1.0));
  vec2 uv = vec2(lon * 0.15915494 + 0.5, 0.5 - lat * 0.31830989);
  // Seam fix: u jumps 1 -> 0 at lon +-180, giving huge derivatives (a mip line). Where that happens,
  // take derivatives from the shifted coordinate fract(u + 0.5), which is continuous across the seam.
  vec2 uvs = vec2(fract(uv.x + 0.5), uv.y);
  vec2 gx = dFdx(uv), gy = dFdy(uv);
  if (fwidth(uv.x) > fwidth(uvs.x)) { gx = dFdx(uvs); gy = dFdy(uvs); }
  vec3 texD = textureGrad(uDay, uv, gx, gy).rgb;   // sRGB textures: sampler returns linear
  vec3 texN = textureGrad(uNight, uv, gx, gy).rgb;
  vec3 dayc = mix(vec3(0.03, 0.033, 0.039), texD, uMix.x);          // graphite placeholder until loaded
  dayc = mix(vec3(dot(dayc, LUM)), dayc, 0.88);                      // ~12% desaturation

  float ndl = dot(p, uSun);
  float dl = smoothstep(-0.12, 0.18, ndl);                           // twilight band
  float shade = dl * (0.12 + 0.88 * clamp(ndl, 0.0, 1.0));
  vec3 col = dayc * (vec3(0.024, 0.027, 0.033) + 1.7 * shade);      // ambient ~0.03 + Lambert
  float tw = smoothstep(-0.04, 0.06, ndl) * (1.0 - smoothstep(0.06, 0.30, ndl));
  col *= mix(vec3(1.0), vec3(1.0, 0.80, 0.60), tw * 0.55);           // faint amber just inside the terminator
  float lights = pow(dot(texN, LUM), 0.9) * uMix.y * 0.9 * (1.0 - dl);
  col += vec3(1.0, 0.552, 0.216) * lights;                           // rgb(255,196,128) in linear

  vec3 V = normalize(ro - n), Vp = normalize(uU * V);
  vec3 sd = pow(max(texD, 0.0), vec3(1.0 / 2.2));
  float water = smoothstep(0.03, 0.09, sd.b - sd.r - 0.03) * (1.0 - smoothstep(0.25, 0.40, dot(sd, LUM))) * uMix.x;
  float spec = pow(max(dot(p, normalize(uSun + Vp)), 0.0), 60.0) * 0.25 * water * smoothstep(0.0, 0.15, ndl);
  col += vec3(1.0, 0.96, 0.88) * spec;

  vec3 atm = vec3(0.156, 0.352, 1.0);                                // rgb(110,160,255) in linear
  float lit = 0.04 + 0.96 * smoothstep(-0.25, 0.35, ndl);
  col += atm * pow(1.0 - clamp(dot(n, V), 0.0, 1.0), 4.0) * 0.6 * lit; // fresnel rim

  // Halo: outside the limb, strength falls off over ~4% of the radius, lit side only.
  vec3 q = ro + (-b) * rd;                                           // closest approach point, |q| = m
  float ndlh = dot(normalize(uU * (q / max(m, 1e-4))), uSun);
  float x = max(m - 1.0, 0.0) / 0.04;
  float ha = 0.55 * pow(max(1.0 - x, 0.0), 2.5) * (0.04 + 0.96 * smoothstep(-0.3, 0.4, ndlh)) * (1.0 - cov);
  vec3 hc = atm * 0.9;

  vec3 enc = pow(max(col, 0.0), vec3(1.0 / 2.2));
  vec3 hce = pow(hc, vec3(1.0 / 2.2));
  float dn = fract(sin(dot(gl_FragCoord.xy, vec2(12.9898, 78.233))) * 43758.5453) - 0.5; // anti-banding
  outc = vec4(enc * cov + hce * ha + dn / 255.0 * (cov + ha), cov + ha);
}`;

  // Planet fragment shader: oblate ellipsoid, optional ring plane, procedural surface until a texture is loaded.
  // Lighting is in view space (uSun is the unit vector toward the Sun, set by the page from the real geometry).
  const PFS = `#version 300 es
precision highp float;
uniform vec2 uRes; uniform float uD, uT, uQ, uHasTex, uHasRing; uniform mat3 uU; uniform vec3 uSun, uBase;
uniform vec4 uAtm; uniform vec2 uRing; uniform int uKind;
uniform sampler2D uTex, uRingTex;
out vec4 outc;
const vec3 LUM = vec3(0.2126, 0.7152, 0.0722);
float h31(vec3 p){ p = fract(p * 0.3183099 + vec3(0.1, 0.2, 0.3)); p *= 17.0; return fract(p.x * p.y * p.z * (p.x + p.y + p.z)); }
vec3 h33(vec3 p){ p = vec3(dot(p, vec3(127.1, 311.7, 74.7)), dot(p, vec3(269.5, 183.3, 246.1)), dot(p, vec3(113.5, 271.9, 124.6))); return fract(sin(p) * 43758.5453); }
float vn(vec3 x){
  vec3 i = floor(x), f = fract(x); f = f * f * (3.0 - 2.0 * f);
  return mix(mix(mix(h31(i), h31(i + vec3(1,0,0)), f.x), mix(h31(i + vec3(0,1,0)), h31(i + vec3(1,1,0)), f.x), f.y),
             mix(mix(h31(i + vec3(0,0,1)), h31(i + vec3(1,0,1)), f.x), mix(h31(i + vec3(0,1,1)), h31(i + vec3(1,1,1)), f.x), f.y), f.z);
}
float fbm(vec3 p){ float a = 0.5, s = 0.0; for (int i = 0; i < 5; i++) { s += a * vn(p); p = p * 2.03 + vec3(1.7, 9.2, 3.1); a *= 0.5; } return s; }
// crater field: x = floor darkening, y = rim brightening
vec2 craters(vec3 p, float sc){
  vec3 q = p * sc, i = floor(q), f = fract(q); float best = 9.0, rad = 0.3;
  for (int z = -1; z <= 1; z++) for (int y = -1; y <= 1; y++) for (int x = -1; x <= 1; x++) {
    vec3 g = vec3(float(x), float(y), float(z)), r = h33(i + g);
    float d = length(g + r - f);
    if (d < best) { best = d; rad = 0.14 + 0.2 * r.x; }
  }
  float t = best / rad;
  return vec2(1.0 - smoothstep(0.55, 0.9, t), smoothstep(0.85, 1.0, t) * (1.0 - smoothstep(1.0, 1.25, t)));
}
vec3 surface(vec3 p){
  float lat = asin(clamp(p.y, -1.0, 1.0)), lon = atan(p.z, p.x);
  if (uKind == 1) { // Mercury: grey regolith with two crater scales
    vec3 c = uBase * (0.82 + 0.3 * fbm(p * 5.0));
    vec2 a = craters(p, 4.0), b = craters(p + 3.7, 11.0);
    c *= 1.0 - 0.28 * a.x - 0.2 * b.x; c *= 1.0 + 0.22 * a.y + 0.16 * b.y;
    return c;
  } else if (uKind == 2) { // Venus: unbroken cloud deck, soft swirls
    float w = fbm(p * vec3(3.0, 6.0, 3.0));
    float s = fbm(p * vec3(2.5, 5.0, 2.5) + w * 1.6);
    return mix(uBase * 0.86, uBase * 1.1, s) * (0.96 + 0.06 * sin(p.y * 18.0 + w * 5.0));
  } else if (uKind == 3) { // Mars: ochre, darker albedo regions, polar caps
    float m = fbm(p * 3.0 + 4.0), d = fbm(p * 7.0);
    vec3 c = uBase * (0.88 + 0.28 * d);
    c = mix(c, vec3(0.36, 0.2, 0.15), smoothstep(0.5, 0.66, m) * 0.7);
    c = mix(c, vec3(0.82, 0.5, 0.3), smoothstep(0.46, 0.3, m) * 0.5);
    float cap = smoothstep(0.915, 0.95, abs(p.y) + 0.04 * vn(p * 14.0));
    return mix(c, vec3(0.92, 0.9, 0.88), cap);
  } else if (uKind == 4) { // Jupiter: belts and zones, turbulent edges, a red oval
    float w = fbm(vec3(p.x * 2.0, p.y * 7.0, p.z * 2.0));
    float y = p.y + (w - 0.5) * 0.09;
    float b = vn(vec3(y * 13.0, 3.1, 0.7)) * 0.6 + vn(vec3(y * 29.0, 8.3, 1.3)) * 0.4;
    vec3 c = mix(vec3(0.5, 0.31, 0.2), uBase, smoothstep(0.3, 0.7, b));
    c = mix(c, vec3(0.5, 0.45, 0.4), smoothstep(0.72, 0.95, abs(y)) * 0.5);
    c *= 0.9 + 0.2 * fbm(p * vec3(5.0, 34.0, 5.0));
    float dl = lon - 0.9; dl -= 6.2831853 * floor(dl / 6.2831853 + 0.5);
    float sp = 1.0 - smoothstep(0.55, 1.0, length(vec2(dl * cos(lat) / 0.17, (lat + 0.39) / 0.075)));
    return mix(c, vec3(0.62, 0.27, 0.17), sp * 0.8);
  } else if (uKind == 5) { // Saturn: low contrast gold bands
    float w = fbm(vec3(p.x * 2.0, p.y * 6.0, p.z * 2.0));
    float y = p.y + (w - 0.5) * 0.05;
    float b = vn(vec3(y * 11.0, 5.3, 0.2)) * 0.65 + vn(vec3(y * 27.0, 1.3, 4.1)) * 0.35;
    vec3 c = uBase * (0.82 + 0.3 * b) * (0.95 + 0.1 * fbm(p * vec3(4.0, 30.0, 4.0)));
    return mix(c, vec3(0.5, 0.52, 0.5), smoothstep(0.75, 0.97, abs(y)) * 0.35);
  } else if (uKind == 6) { // Uranus: smooth cyan haze, faint bands
    return uBase * (0.92 + 0.13 * vn(vec3(p.y * 8.0, 1.0, 2.0)) + 0.04 * fbm(p * vec3(3.0, 12.0, 3.0))) * (1.0 + 0.24 * smoothstep(0.55, 1.0, p.y));
  } else if (uKind == 7) { // Neptune: deeper blue, faint cloud streaks
    vec3 c = uBase * (0.93 + 0.1 * vn(vec3(p.y * 10.0, 4.0, 1.0)));
    float s = smoothstep(0.62, 0.75, fbm(p * vec3(4.0, 14.0, 4.0)));
    return mix(c, vec3(0.62, 0.72, 0.95), s * 0.35);
  }
  return uBase;
}
// ring: x = opacity, y = brightness at ring radius r (planet radii); procedural Saturn profile or the 1D texture
vec2 ringLook(float r){
  float u = (r - uRing.x) / (uRing.y - uRing.x);
  if (uHasRing > 0.5) { float l = dot(textureLod(uRingTex, vec2(clamp(u, 0.0, 1.0), 0.5), 0.0).rgb, LUM); return vec2(clamp(l * 1.5, 0.0, 1.0), l); } // luminance is opacity
  float n = 0.85 + 0.3 * vn(vec3(r * 140.0, 1.0, 2.0));
  float c = smoothstep(1.24, 1.26, r) * (1.0 - smoothstep(1.52, 1.54, r)) * 0.14;
  float b = smoothstep(1.52, 1.55, r) * (1.0 - smoothstep(1.94, 1.96, r)) * (0.78 + 0.2 * smoothstep(1.55, 1.9, r));
  float cs = smoothstep(1.94, 1.96, r) * (1.0 - smoothstep(2.02, 2.04, r)) * 0.06;
  float a = smoothstep(2.02, 2.04, r) * (1.0 - smoothstep(2.26, 2.27, r)) * 0.55 * (1.0 - 0.85 * smoothstep(0.004, 0.0, abs(r - 2.215)));
  float op = clamp((c + b + cs + a) * n, 0.0, 1.0);
  return vec2(op, 0.5 + 0.5 * smoothstep(1.3, 1.9, r) - 0.15 * step(2.0, r));
}
void main(){
  vec2 ndc = (gl_FragCoord.xy - 0.5 * uRes) / (0.5 * min(uRes.x, uRes.y));
  vec3 rd = normalize(vec3(ndc * uT, -1.0)), ro = vec3(0.0, 0.0, uD);
  vec3 rob = uU * ro, rdb = uU * rd, Lb = uU * uSun;      // body frame (y = spin axis), mirroring like globe.js
  vec3 sc = vec3(1.0, 1.0 / uQ, 1.0);                       // ellipsoid -> unit sphere
  vec3 o = rob * sc, d = rdb * sc;
  float a = dot(d, d), b = dot(o, d);
  float m = sqrt(max(dot(o, o) - b * b / a, 0.0));          // closest approach in sphere space (limb at 1)
  float disc = max(b * b - a * (dot(o, o) - 1.0), 0.0);
  float cov = clamp((1.0 - m) / max(fwidth(m), 1e-5) + 0.5, 0.0, 1.0);
  float tP = (-b - sqrt(disc)) / a;
  vec3 ps = normalize(o + tP * d);
  vec3 P = ps * vec3(1.0, uQ, 1.0), pd = normalize(P);       // surface point and its direction (body)
  vec3 nb = normalize(vec3(P.x, P.y / (uQ * uQ), P.z));
  vec3 nv = nb * uU;                                          // view-space normal (uU is orthonormal)
  vec3 V = normalize(-rd);
  float mu = clamp(dot(nv, V), 0.0, 1.0);
  vec2 uv = vec2(atan(pd.z, pd.x) * 0.15915494 + 0.5, 0.5 - asin(clamp(pd.y, -1.0, 1.0)) * 0.31830989);
  vec2 uvs = vec2(fract(uv.x + 0.5), uv.y), gx = dFdx(uv), gy = dFdy(uv);
  if (fwidth(uv.x) > fwidth(uvs.x)) { gx = dFdx(uvs); gy = dFdy(uvs); }
  float rrw = 0.0;
  float tR = 1e9, ra = 0.0, rbr = 0.0, rshadow = 0.0, rr = 0.0;
  if (uRing.y > 0.0 && abs(rdb.y) > 1e-4) { float t = -rob.y / rdb.y; if (t > 0.0) { tR = t; vec3 h = rob + t * rdb; rr = length(h.xz); } }
  rrw = fwidth(rr) * 0.75 + 1e-4;
  vec3 col = vec3(0.0);
  float atmA = uAtm.a;
  float ndl = dot(nv, uSun);
  if (cov > 0.0) {
    vec3 sf = uHasTex > 0.5 ? textureGrad(uTex, uv, gx, gy).rgb : pow(max(surface(pd), 0.0), vec3(2.2));
    if (uHasTex > 0.5) sf = mix(vec3(dot(sf, LUM)), sf, 0.9);
    if (uHasTex > 0.5 && uKind == 2) { // the radar map seen through a soft cloud haze, not hidden by it
      float hz = 0.45 + 0.2 * fbm(pd * vec3(3.0, 6.0, 3.0));
      sf = mix(sf, pow(uBase, vec3(2.2)) * (0.9 + 0.3 * fbm(pd * vec3(2.5, 5.0, 2.5))), hz);
    }
    float tw = 0.03 + 0.25 * atmA;
    float dl = smoothstep(-tw, tw + 0.1, ndl);
    float shade = dl * (0.1 + 0.9 * clamp(ndl, 0.0, 1.0));
    if (uRing.y > 0.0 && abs(Lb.y) > 1e-3) {                // the rings' shadow on the planet
      float s = -P.y / Lb.y;
      if (s > 0.0) { float r2 = length((P + s * Lb).xz); if (r2 > uRing.x && r2 < uRing.y) shade *= 1.0 - 0.85 * ringLook(r2).x; }
    }
    if (uKind >= 4 || uKind == 2) sf *= mix(0.5, 1.0, pow(mu, 0.45)); // limb darkening of a cloud deck
    col = sf * (vec3(0.02, 0.022, 0.027) + 1.5 * shade);
    col += uAtm.rgb * pow(1.0 - mu, 4.0) * 0.5 * atmA * (0.05 + 0.95 * smoothstep(-0.25, 0.35, ndl));
  }
  vec3 pc = pow(clamp(col, 0.0, 1.0), vec3(1.0 / 2.2));
  vec3 rc = vec3(0.0);
  if (uRing.y > 0.0 && tR < 1e8) {
    float e = smoothstep(uRing.x - rrw, uRing.x + rrw, rr) * (1.0 - smoothstep(uRing.y - rrw, uRing.y + rrw, rr));
    if (e > 0.0) {
      vec2 lk = ringLook(rr); ra = lk.x * e;
      vec3 h = (rob + tR * rdb) * sc, ld = Lb * sc;          // the planet's shadow across the ring
      float pp = dot(h, ld), perp = sqrt(max(dot(h, h) - pp * pp / dot(ld, ld), 0.0));
      rshadow = pp < 0.0 ? 1.0 - smoothstep(0.97, 1.03, perp) : 0.0;
      float same = step(0.0, rob.y * Lb.y);
      float lit = (same > 0.5 ? 1.0 : 0.22 + 0.3 * (1.0 - lk.x)) * (0.45 + 0.55 * smoothstep(0.0, 0.35, abs(Lb.y)));
      vec3 base = uHasRing > 0.5 ? vec3(1.0) : vec3(0.78, 0.7, 0.56);
      vec3 rcl = base * lk.y;
      if (uHasRing > 0.5) { vec3 tr = textureLod(uRingTex, vec2(clamp((rr - uRing.x) / (uRing.y - uRing.x), 0.0, 1.0), 0.5), 0.0).rgb; rcl = pow(tr / max(dot(tr, LUM), 0.3) * 0.8, vec3(2.2)); }
      rc = pow(clamp(rcl * lit * (1.0 - 0.96 * rshadow) * 1.35 + vec3(0.004), 0.0, 1.0), vec3(1.0 / 2.2));
    }
  }
  // Halo outside the limb, lit side only
  float x = max(m - 1.0, 0.0) / 0.04;
  vec3 qn = normalize(o + (-b / a) * d);                    // closest point of the ray to the planet (sphere space)
  float nq = dot(qn * uU, uSun);
  float ha = atmA * 0.5 * pow(max(1.0 - x, 0.0), 2.5) * (0.04 + 0.96 * smoothstep(-0.3, 0.4, nq)) * (1.0 - cov);
  vec3 hce = pow(max(uAtm.rgb, 0.0), vec3(1.0 / 2.2));
  vec3 oc; float oa;
  bool front = ra > 0.0 && tR < (cov > 0.0 ? tP : 1e9);
  if (front) { oc = rc * ra + pc * cov * (1.0 - ra); oa = ra + cov * (1.0 - ra); }
  else { oc = pc * cov + rc * ra * (1.0 - cov); oa = cov + ra * (1.0 - cov); }
  oc += hce * ha * (1.0 - oa); oa += ha * (1.0 - oa);
  float dn = fract(sin(dot(gl_FragCoord.xy, vec2(12.9898, 78.233))) * 43758.5453) - 0.5;
  outc = vec4(oc + dn / 255.0 * oa, oa);
}`;

  function injectCSS() {
    if (document.getElementById('onyx-globe-css')) return;
    const s = document.createElement('style'); s.id = 'onyx-globe-css'; s.textContent = CSS;
    document.head.appendChild(s);
  }

  function create(container, opts) {
    opts = opts || {};
    injectCSS();
    const cities = opts.cities || [];
    const reduced = !!opts.reducedMotion;
    const sunFn = opts.sunVector || (() => [1, 0, 0]);
    const call = (f, ...a) => { if (typeof f === 'function') return f(...a); };
    const iv = opts.initialView || { lat: 15, lon: 0 };
    const cleanups = [];
    const on = (t, ev, fn, o) => { t.addEventListener(ev, fn, o); cleanups.push(() => t.removeEventListener(ev, fn, o)); };

    if (getComputedStyle(container).position === 'static') container.style.position = 'relative';
    const root = document.createElement('div'); root.className = 'og-wrap' + (reduced ? ' og-rm' : '');
    let canvas = document.createElement('canvas'); canvas.className = 'og-canvas';
    canvas.tabIndex = 0; canvas.setAttribute('role', 'img');
    canvas.setAttribute('aria-label', 'Earth. Use arrow keys to rotate, plus and minus to zoom');
    const layer = document.createElement('div'); layer.className = 'og-markers';
    root.append(canvas, layer); container.appendChild(root);

    const api = { isWebGL: false, _frames: 0 };
    let gl = null, prog = null, loc = {}, texDay = null, texNight = null, lost = false, aniso = null;
    let ctx2d = null, dayImg = null;
    let cw = 0, ch = 0, dpr = 1, dprCap = 2, bw = 0, bh = 0;
    // View state (radians). lat/lon = Earth point at the centre of the view.
    let lat = clamp(iv.lat * D2R, -PITCH, PITCH), lon = wrap(iv.lon * D2R);
    let zoom = 1, zoomT = 1, vLat = 0, vLon = 0;
    let fly = null, drag = null, autoOn = false, pauseUntil = 0;
    let mixT = [0, 0], mix = [0, 0];
    let raf = 0, idleTimer = 0, last = 0, lastRender = 0, intersecting = true, destroyed = false, dirty = true;
    let timeOverride = null, sun = [1, 0, 0], sunAt = -1e9;
    let selectedId = null, primaryId = null;
    // Planet mode: the same canvas and context draw another body (see setBody). Earth's view is parked meanwhile.
    let body = null, progP = null, locP = {}, texBody = null, texRing = null, hasTex = 0, hasRing = 0, saved = null;
    let light = [0.7, 0.2, 0.68];

    // ---------- markers ----------
    const marks = cities.map((city, i) => {
      const el = document.createElement('button'); el.type = 'button'; el.className = 'og-marker';
      el.style.visibility = 'hidden'; el.tabIndex = -1;
      const m = { city, el, i, v: toVec(city.lat * D2R, city.lon * D2R), x: 0, y: 0, a: 0, px: -1e9, py: -1e9, op: -1, shown: false, key: null, base: city.name, merged: [] };
      on(el, 'click', () => call(opts.onSelect, city));
      on(el, 'pointerenter', (e) => call(opts.onHover, city, e.clientX, e.clientY));
      on(el, 'pointermove', (e) => call(opts.onHover, city, e.clientX, e.clientY));
      on(el, 'pointerleave', () => call(opts.onHover, null, 0, 0));
      on(el, 'focus', () => { const r = el.getBoundingClientRect(); call(opts.onHover, city, r.left + r.width / 2, r.top + r.height / 2); });
      on(el, 'blur', () => call(opts.onHover, null, 0, 0));
      layer.appendChild(el);
      return m;
    });
    const labelFor = (m) => { try { return call(opts.markerLabel, m.city) || m.city.name; } catch (e) { return m.city.name; } };
    function refreshLabels() { marks.forEach((m) => { m.base = labelFor(m); m.key = null; }); placeMarkers(); }
    function joinNames(a) { return a.length < 3 ? a.join(' and ') : a.slice(0, -1).join(', ') + ' and ' + a[a.length - 1]; }

    // project(m) -> {x, y, a} in CSS px relative to the container; a = visibility 0..1
    function placeMarkers() {
      if (!cw) return;
      const pj = api.isWebGL ? projectGL : projectFlat;
      const vis = [];
      for (const m of marks) { m.merged = []; m.hide = false; pj(m); if (m.a > 0.01) vis.push(m); }
      const rank = (m) => (m.city.id === selectedId ? 0 : m.city.id === primaryId ? 1 : 2);
      vis.sort((a, b) => rank(a) - rank(b) || a.i - b.i);
      const kept = [];
      for (const m of vis) {
        const k = kept.find((o) => Math.hypot(o.x - m.x, o.y - m.y) < MERGE_PX);
        if (k) { k.merged.push(m); m.hide = true; } else kept.push(m);
      }
      for (const m of marks) {
        const show = m.a > 0.01 && !m.hide;
        if (show !== m.shown) { m.shown = show; m.el.style.visibility = show ? 'visible' : 'hidden'; m.el.tabIndex = show ? 0 : -1; }
        if (!show) continue;
        if (Math.abs(m.x - m.px) >= 0.25 || Math.abs(m.y - m.py) >= 0.25) {
          m.px = m.x; m.py = m.y; m.el.style.transform = 'translate3d(' + m.x.toFixed(1) + 'px,' + m.y.toFixed(1) + 'px,0)';
        }
        if (Math.abs(m.a - m.op) > 0.02) { m.op = m.a; m.el.style.opacity = m.a.toFixed(2); }
        const key = m.merged.map((o) => o.city.id).join(',') + '|' + m.base;
        if (key !== m.key) {
          m.key = key;
          let t = m.base;
          if (m.merged.length) {
            const names = joinNames([m.city.name].concat(m.merged.map((o) => o.city.name)));
            t = t.startsWith(m.city.name) ? names + t.slice(m.city.name.length) : names + ', ' + t;
          }
          m.el.setAttribute('aria-label', t);
        }
      }
    }
    function setClasses() {
      for (const m of marks) {
        m.el.classList.toggle('og-sel', m.city.id === selectedId);
        m.el.classList.toggle('og-pri', m.city.id === primaryId);
        m.el.setAttribute('aria-pressed', m.city.id === selectedId ? 'true' : 'false');
      }
    }

    // ---------- view math ----------
    function basis() {
      const sl = Math.sin(lat), cl = Math.cos(lat), so = Math.sin(lon), co = Math.cos(lon);
      return { e: [-so, 0, co], n: [-sl * co, cl, -sl * so], c: [cl * co, sl, cl * so] };
    }
    const dot = (a, b) => a[0] * b[0] + a[1] * b[1] + a[2] * b[2];
    const shortSide = () => Math.min(cw, ch);
    const limbPx = () => { const D = camDist(zoom); return (shortSide() / 2) * Math.tan(Math.asin(1 / D)) / TANH; };
    function projectGL(m) {
      const B = basis(), D = camDist(zoom);
      const vx = dot(m.v, B.e), vy = dot(m.v, B.n), vz = dot(m.v, B.c);
      const k = (shortSide() / 2) / TANH / (D - vz);
      m.x = cw / 2 + vx * k; m.y = ch / 2 - vy * k;
      m.a = clamp((vz - 1 / D) / 0.15, 0, 1);  // horizon is vz = 1/D; start fading 0.15 before
    }
    function projectFlat(m) {
      const r = flatRect();
      m.x = r.x + (m.city.lon + 180) / 360 * r.w; m.y = r.y + (90 - m.city.lat) / 180 * r.h; m.a = 1;
    }
    function flatRect() { const w = Math.min(cw, ch * 2); return { x: (cw - w) / 2, y: (ch - w / 2) / 2, w, h: w / 2 }; }
    // screen point -> [lat, lon] (radians) on the sphere, or null
    function pick(cx, cy) {
      const r = canvas.getBoundingClientRect(), D = camDist(zoom), s = shortSide() / 2;
      const nx = (cx - r.left - cw / 2) / s * TANH, ny = -(cy - r.top - ch / 2) / s * TANH;
      const l = Math.hypot(nx, ny, 1), d = [nx / l, ny / l, -1 / l];
      const b = D * d[2], disc = b * b - (D * D - 1);
      if (disc <= 0) return null;
      const t = -b - Math.sqrt(disc), h = [t * d[0], t * d[1], D + t * d[2]], B = basis();
      const p = [0, 1, 2].map((k) => B.e[k] * h[0] + B.n[k] * h[1] + B.c[k] * h[2]);
      return [Math.asin(clamp(p[1], -1, 1)), Math.atan2(p[2], p[0])];
    }

    // ---------- WebGL ----------
    function sh(type, src) {
      const s = gl.createShader(type); gl.shaderSource(s, src); gl.compileShader(s);
      if (!gl.getShaderParameter(s, gl.COMPILE_STATUS)) throw new Error(gl.getShaderInfoLog(s));
      return s;
    }
    function initGL() {
      prog = gl.createProgram();
      gl.attachShader(prog, sh(gl.VERTEX_SHADER, VS)); gl.attachShader(prog, sh(gl.FRAGMENT_SHADER, FS));
      gl.linkProgram(prog);
      if (!gl.getProgramParameter(prog, gl.LINK_STATUS)) throw new Error(gl.getProgramInfoLog(prog));
      ['uRes', 'uD', 'uT', 'uU', 'uSun', 'uMix', 'uDay', 'uNight'].forEach((n) => (loc[n] = gl.getUniformLocation(prog, n)));
      gl.useProgram(prog); gl.disable(gl.DEPTH_TEST); gl.disable(gl.BLEND);
      aniso = gl.getExtension('EXT_texture_filter_anisotropic');
      texDay = placeholderTex(0); texNight = placeholderTex(1);
      gl.uniform1i(loc.uDay, 0); gl.uniform1i(loc.uNight, 1);
      const dbg = gl.getExtension('WEBGL_debug_renderer_info');
      const rend = dbg ? String(gl.getParameter(dbg.UNMASKED_RENDERER_WEBGL)) : '';
      if (/SwiftShader|llvmpipe|Software/i.test(rend) || (navigator.hardwareConcurrency || 8) <= 4) dprCap = 1;
    }
    function placeholderTex(unit) {
      const t = gl.createTexture(); gl.activeTexture(gl.TEXTURE0 + unit); gl.bindTexture(gl.TEXTURE_2D, t);
      gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA8, 1, 1, 0, gl.RGBA, gl.UNSIGNED_BYTE, new Uint8Array([0, 0, 0, 255]));
      gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.LINEAR);
      return t;
    }
    function uploadTex(unit, img) {
      const t = gl.createTexture(); gl.activeTexture(gl.TEXTURE0 + unit); gl.bindTexture(gl.TEXTURE_2D, t);
      try { gl.texImage2D(gl.TEXTURE_2D, 0, gl.SRGB8_ALPHA8, gl.RGBA, gl.UNSIGNED_BYTE, img); } catch (e) { gl.deleteTexture(t); return null; }
      gl.generateMipmap(gl.TEXTURE_2D);
      gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.LINEAR_MIPMAP_LINEAR);
      gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.LINEAR);
      gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.REPEAT);
      gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE);
      if (aniso) gl.texParameterf(gl.TEXTURE_2D, aniso.TEXTURE_MAX_ANISOTROPY_EXT, Math.min(8, gl.getParameter(aniso.MAX_TEXTURE_MAX_ANISOTROPY_EXT)));
      return t;
    }
    function loadImg(url) {
      return new Promise((res, rej) => {
        if (!url) return rej(new Error('no url'));
        const im = new Image(); im.src = url;
        (im.decode ? im.decode() : new Promise((r, j) => { im.onload = r; im.onerror = j; })).then(() => res(im), rej);
      });
    }
    function loadTextures() {
      const jobs = [[opts.dayTexture, 0], [opts.nightTexture, 1]];
      jobs.forEach(([url, unit]) => loadImg(url).then((img) => {
        if (destroyed || lost) return;
        if (!api.isWebGL) { if (unit === 0) { dayImg = img; draw(); } return; }
        const t = uploadTex(unit, img);
        if (!t) return;                       // upload refused (e.g. tainted image): keep placeholder, no error UI
        gl.deleteTexture(unit ? texNight : texDay);
        if (unit) texNight = t; else texDay = t;
        mixT[unit] = 1; kick();
      }, () => {}));
    }

    // ---------- planet mode ----------
    function initPlanetGL() {
      if (progP) return;
      progP = gl.createProgram();
      gl.attachShader(progP, sh(gl.VERTEX_SHADER, VS)); gl.attachShader(progP, sh(gl.FRAGMENT_SHADER, PFS));
      gl.linkProgram(progP);
      if (!gl.getProgramParameter(progP, gl.LINK_STATUS)) { const m = gl.getProgramInfoLog(progP); gl.deleteProgram(progP); progP = null; throw new Error(m); }
      ['uRes', 'uD', 'uT', 'uQ', 'uHasTex', 'uHasRing', 'uU', 'uSun', 'uBase', 'uAtm', 'uRing', 'uKind', 'uTex', 'uRingTex'].forEach((n) => (locP[n] = gl.getUniformLocation(progP, n)));
      gl.useProgram(progP); gl.uniform1i(locP.uTex, 2); gl.uniform1i(locP.uRingTex, 3);
      texBody = placeholderTex(2); texRing = placeholderTex(3);
      gl.useProgram(prog);
    }
    function loadBodyTextures(b) {
      const done = (kind, ok) => { if (body === b) call(opts.onBodyTexture, { id: b.def.id, kind, ok }); };
      if (b.def.tex) loadImg(b.def.tex).then((img) => {
        if (destroyed || lost || body !== b) return;
        const t = uploadTex(2, img); if (!t) return done('map', false);
        gl.deleteTexture(texBody); texBody = t; hasTex = 1; dirty = true; kick(); done('map', true);
      }, () => done('map', false));
      if (b.def.ring && b.def.ringTex) loadImg(b.def.ringTex).then((img) => {
        if (destroyed || lost || body !== b) return;
        const t = gl.createTexture(); gl.activeTexture(gl.TEXTURE3); gl.bindTexture(gl.TEXTURE_2D, t);
        try { gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA8, gl.RGBA, gl.UNSIGNED_BYTE, img); } catch (e) { gl.deleteTexture(t); return done('ring', false); }
        gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.LINEAR); gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.LINEAR);
        gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE); gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE);
        gl.deleteTexture(texRing); texRing = t; hasRing = 1;
        if (b.def.ringTexRange) b.ring = b.def.ringTexRange.slice();
        dirty = true; kick(); done('ring', true);
      }, () => done('ring', false));
    }
    // def: {id, label, kind 1..7, base [r,g,b] sRGB, q (polar/equatorial radius), tilt (deg, spin axis vs screen vertical),
    //       ring [in,out] | null, ringTex, ringTexRange, atm [r,g,b,a], spin (rad/s), tex (url) | null, view {lat, lon}}
    function setBody(def) {
      if (!def) { // back to Earth
        if (!body) return true;
        body = null; hasTex = hasRing = 0;
        if (saved) { lat = saved.lat; lon = saved.lon; zoom = saved.zoom; zoomT = saved.zoomT; autoOn = saved.autoOn; saved = null; }
        fly = null; vLat = vLon = 0; layer.style.display = '';
        canvas.setAttribute('aria-label', 'Earth. Use arrow keys to rotate, plus and minus to zoom');
        dirty = true; kick(); draw(); return true;
      }
      if (!api.isWebGL || lost) return false;
      try { initPlanetGL(); } catch (e) { return false; }
      if (!body) saved = { lat, lon, zoom, zoomT, autoOn };
      const v = def.view || { lat: 10, lon: 0 };
      body = { def, ring: def.ring ? def.ring.slice() : null };
      hasTex = hasRing = 0; gl.deleteTexture(texBody); texBody = placeholderTex(2); gl.deleteTexture(texRing); texRing = placeholderTex(3);
      lat = clamp(v.lat * D2R, -PITCH, PITCH); lon = wrap(v.lon * D2R); zoom = zoomT = 1; fly = null; vLat = vLon = 0; autoOn = !reduced;
      layer.style.display = 'none';
      canvas.setAttribute('aria-label', (def.label || def.id) + '. Drag to rotate, plus and minus to zoom');
      loadBodyTextures(body); dirty = true; kick(); draw(); return true;
    }
    const rollOf = () => (body ? body.def.tilt * D2R : 0);

    // ---------- sizing ----------
    let sizeTimer = 0;
    function measure() { cw = container.clientWidth; ch = container.clientHeight; }
    function realloc() {
      sizeTimer = 0; if (destroyed) return;
      dpr = Math.min(window.devicePixelRatio || 1, dprCap);
      bw = Math.max(1, Math.round(cw * dpr)); bh = Math.max(1, Math.round(ch * dpr));
      if (canvas.width !== bw || canvas.height !== bh) { canvas.width = bw; canvas.height = bh; }
      draw();
    }

    // ---------- render ----------
    function sunNow() {
      const t = timeOverride ? timeOverride.getTime() : Date.now();
      if (timeOverride || t - sunAt > 1000) { try { sun = norm3(sunFn(timeOverride || new Date(t))); } catch (e) {} sunAt = t; }
      return sun;
    }
    function draw() {
      if (destroyed || !cw) return;
      api._frames++; lastRender = performance.now();
      if (api.isWebGL) {
        if (lost) return;
        if (body) return drawBody();
        gl.useProgram(prog);
        const B = basis(), s = sunNow();
        gl.viewport(0, 0, bw, bh);
        gl.uniform2f(loc.uRes, bw, bh); gl.uniform1f(loc.uD, camDist(zoom)); gl.uniform1f(loc.uT, TANH);
        gl.uniformMatrix3fv(loc.uU, false, new Float32Array([...B.e, ...B.n, ...B.c]));
        gl.uniform3f(loc.uSun, s[0], s[1], s[2]); gl.uniform2f(loc.uMix, mix[0], mix[1]);
        gl.activeTexture(gl.TEXTURE0); gl.bindTexture(gl.TEXTURE_2D, texDay);
        gl.activeTexture(gl.TEXTURE1); gl.bindTexture(gl.TEXTURE_2D, texNight);
        gl.clearColor(0, 0, 0, 0); gl.clear(gl.COLOR_BUFFER_BIT);
        gl.drawArrays(gl.TRIANGLES, 0, 3);
      } else drawFlat();
      if (!body) placeMarkers();
    }
    function drawBody() {
      const d = body.def, B = basis(), th = rollOf(), ct = Math.cos(th), st = Math.sin(th), ring = body.ring;
      const ext = ring ? ring[1] * 1.04 : 1;               // keep the whole body (rings included) inside the frame
      gl.useProgram(progP); gl.viewport(0, 0, bw, bh);
      gl.uniform2f(locP.uRes, bw, bh); gl.uniform1f(locP.uD, ext * camDist(zoom)); gl.uniform1f(locP.uT, TANH);
      gl.uniform1f(locP.uQ, d.q || 1); gl.uniform1f(locP.uHasTex, hasTex); gl.uniform1f(locP.uHasRing, hasRing);
      // view -> body: the view is rolled by the axial tilt before the lat/lon basis is applied
      const xc = [0, 1, 2].map((k) => B.e[k] * ct + B.n[k] * st), yc = [0, 1, 2].map((k) => -B.e[k] * st + B.n[k] * ct);
      gl.uniformMatrix3fv(locP.uU, false, new Float32Array([...xc, ...yc, ...B.c]));
      gl.uniform3f(locP.uSun, light[0], light[1], light[2]);
      gl.uniform3f(locP.uBase, d.base[0], d.base[1], d.base[2]);
      const at = d.atm || [0, 0, 0, 0]; gl.uniform4f(locP.uAtm, at[0], at[1], at[2], at[3]);
      gl.uniform2f(locP.uRing, ring ? ring[0] : 0, ring ? ring[1] : 0); gl.uniform1i(locP.uKind, d.kind | 0);
      gl.activeTexture(gl.TEXTURE2); gl.bindTexture(gl.TEXTURE_2D, texBody);
      gl.activeTexture(gl.TEXTURE3); gl.bindTexture(gl.TEXTURE_2D, texRing);
      gl.clearColor(0, 0, 0, 0); gl.clear(gl.COLOR_BUFFER_BIT);
      gl.drawArrays(gl.TRIANGLES, 0, 3);
    }
    // 2D fallback: day texture + night shading from a 180x90 grid of solar elevations
    let nightCv = null;
    function drawFlat() {
      const r = flatRect(), s = sunNow(), W = 180, H = 90;
      ctx2d.setTransform(dpr, 0, 0, dpr, 0, 0); ctx2d.clearRect(0, 0, cw, ch);
      if (dayImg) ctx2d.drawImage(dayImg, r.x, r.y, r.w, r.h); else { ctx2d.fillStyle = '#17181c'; ctx2d.fillRect(r.x, r.y, r.w, r.h); }
      if (!nightCv) { nightCv = document.createElement('canvas'); nightCv.width = W; nightCv.height = H; }
      const nc = nightCv.getContext('2d'), id = nc.createImageData(W, H);
      for (let j = 0; j < H; j++) for (let i = 0; i < W; i++) {
        const e = dot(toVec((90 - (j + 0.5) * 2) * D2R, (-180 + (i + 0.5) * 2) * D2R), s);
        const o = (j * W + i) * 4;
        id.data[o] = 4; id.data[o + 1] = 5; id.data[o + 2] = 9; id.data[o + 3] = Math.round(255 * 0.75 * (1 - smooth(-0.12, 0.18, e)));
      }
      nc.putImageData(id, 0, 0);
      ctx2d.imageSmoothingEnabled = true; ctx2d.imageSmoothingQuality = 'high';
      ctx2d.drawImage(nightCv, r.x, r.y, r.w, r.h);
    }

    // ---------- loop ----------
    const visible = () => !document.hidden && intersecting && !destroyed;
    function kick() {
      if (!api.isWebGL || !visible() || raf) { if (!api.isWebGL) draw(); return; }
      clearTimeout(idleTimer); idleTimer = 0; last = performance.now(); raf = requestAnimationFrame(tick);
    }
    function scheduleIdle() {
      clearTimeout(idleTimer); idleTimer = 0;
      if (visible()) idleTimer = setTimeout(() => { idleTimer = 0; draw(); scheduleIdle(); }, IDLE_MS);
    }
    function tick(ts) {
      raf = 0; if (!visible() || lost) return;
      const dt = clamp((ts - last) / 1000, 0, 0.1); last = ts;
      let active = false, autoOnly = false;
      if (fly) {
        const t = clamp((ts - fly.t0) / fly.dur, 0, 1), k = ease(t);
        lat = fly.la0 + (fly.la1 - fly.la0) * k; lon = wrap(fly.lo0 + fly.dlo * k);
        if (t >= 1) fly = null; active = true;
      } else if (!drag) {
        const sp = Math.hypot(vLat, vLon);
        if (sp > 0.003) {
          lat = clamp(lat + vLat * dt, -PITCH, PITCH); lon = wrap(lon + vLon * dt);
          const f = Math.pow(0.92, dt * 60); vLat *= f; vLon *= f; active = true;
        } else { vLat = vLon = 0; }
        if (!active && autoOn && !reduced && ts > pauseUntil) {
          lon = wrap(lon - (body ? body.def.spin : TAU / 180) * dt); active = autoOnly = true;   // 1 rev per 3 min, turning eastward like the real Earth
        }
      } else active = true;
      if (Math.abs(zoom - zoomT) > 1e-3) { zoom += (zoomT - zoom) * (1 - Math.exp(-dt * 12)); active = true; autoOnly = false; } else zoom = zoomT;
      for (let i = 0; i < 2; i++) if (mix[i] !== mixT[i]) { mix[i] = clamp(mix[i] + Math.sign(mixT[i] - mix[i]) * dt / 0.6, 0, 1); active = true; autoOnly = false; }
      if (!autoOnly || ts - lastRender >= 30 || dirty) { draw(); dirty = false; }  // auto-rotate alone: ~30 fps
      if (active) raf = requestAnimationFrame(tick); else scheduleIdle();
    }

    // ---------- interaction ----------
    function stopMotion() { fly = null; vLat = vLon = 0; }
    function userTouch() { pauseUntil = performance.now() + 4000; }
    on(canvas, 'pointerdown', (e) => {
      if (!api.isWebGL || e.button !== 0) return;
      canvas.setPointerCapture(e.pointerId); stopMotion(); userTouch();
      drag = { id: e.pointerId, x: e.clientX, y: e.clientY, sx: e.clientX, sy: e.clientY, t: e.timeStamp, moved: 0 };
      canvas.classList.add('og-drag'); kick();
    });
    on(canvas, 'pointermove', (e) => {
      if (!drag || e.pointerId !== drag.id) return;
      const dx = e.clientX - drag.x, dy = e.clientY - drag.y, dt = Math.max((e.timeStamp - drag.t) / 1000, 0.016);
      drag.x = e.clientX; drag.y = e.clientY; drag.t = e.timeStamp;
      drag.moved = Math.max(drag.moved, Math.hypot(e.clientX - drag.sx, e.clientY - drag.sy));
      const R = limbPx(), th = rollOf(), sx = dx, sy = -dy; // screen move, turned into the tilted body frame
      const bx = sx * Math.cos(th) - sy * Math.sin(th), by = sx * Math.sin(th) + sy * Math.cos(th);
      const dLon = -bx / R / Math.max(Math.cos(lat), 0.4), dLat = -by / R;
      lon = wrap(lon + dLon); lat = clamp(lat + dLat, -PITCH, PITCH);
      vLon = clamp(vLon * 0.5 + (dLon / dt) * 0.5, -4, 4); vLat = clamp(vLat * 0.5 + (dLat / dt) * 0.5, -4, 4);
      userTouch(); dirty = true; kick();
    });
    const endDrag = (e) => {
      if (!drag || e.pointerId !== drag.id) return;
      const stale = e.timeStamp - drag.t > 80 || drag.moved < 4 || reduced;
      if (stale) vLat = vLon = 0;
      drag = null; canvas.classList.remove('og-drag'); userTouch(); kick();
    };
    on(canvas, 'pointerup', endDrag); on(canvas, 'pointercancel', endDrag);
    on(container, 'wheel', (e) => {
      if (!api.isWebGL) return;
      const r = canvas.getBoundingClientRect(), dx = e.clientX - r.left - cw / 2, dy = e.clientY - r.top - ch / 2;
      if (Math.hypot(dx, dy) > limbPx()) return;  // empty canvas: let the page scroll
      e.preventDefault();
      const px = e.deltaMode === 1 ? e.deltaY * 16 : e.deltaY;
      zoomBy(Math.exp(-px * (e.ctrlKey ? 0.01 : 0.0015)));
    }, { passive: false });
    on(canvas, 'dblclick', (e) => { if (body) return; const p = pick(e.clientX, e.clientY); if (p) flyTo(p[0] / D2R, p[1] / D2R); });
    on(canvas, 'keydown', (e) => {
      if (!api.isWebGL) return;
      const step = 0.75 / zoom, k = e.key; let used = true;
      if (k === 'ArrowLeft') vLon = -step; else if (k === 'ArrowRight') vLon = step;
      else if (k === 'ArrowUp') vLat = step; else if (k === 'ArrowDown') vLat = -step;
      else if (k === '+' || k === '=') zoomBy(1.25); else if (k === '-' || k === '_') zoomBy(0.8);
      else if (k === '0') reset(); else used = false;
      if (used) { e.preventDefault(); if (/Arrow/.test(k)) { fly = null; if (reduced) { lon = wrap(lon + vLon * 0.2); lat = clamp(lat + vLat * 0.2, -PITCH, PITCH); vLat = vLon = 0; dirty = true; } } userTouch(); kick(); }
    });

    // ---------- public API ----------
    function flyTo(la, lo, o) {
      if (!api.isWebGL) return;
      const la1 = clamp(la * D2R, -PITCH, PITCH), lo1 = lo * D2R;
      vLat = vLon = 0; userTouch();
      if (reduced) { lat = la1; lon = wrap(lo1); fly = null; dirty = true; kick(); return; }
      fly = { t0: performance.now(), dur: ((o && o.duration) || 1.2) * 1000, la0: lat, la1, lo0: lon, dlo: wrap(lo1 - lon) }; // shortest way round
      kick();
    }
    function zoomBy(f) {
      // Asking for more zoom-out than the closest allowed view: tell the page how far past (log units), it turns that into the solar system.
      const past = Math.log(ZMIN / (zoomT * f));
      // Earth zooms out into the solar system; any other planet zooms back out to it.
      if (f < 1 && past > 0) call(opts.onZoomPastMin, past, !!body);
      zoomT = clamp(zoomT * f, ZMIN, ZMAX); userTouch();
      if (reduced) { zoom = zoomT; dirty = true; }
      kick();
    }
    function reset() { zoomT = 1; if (reduced) zoom = 1; if (body) { const v = body.def.view || { lat: 10, lon: 0 }; flyTo(v.lat, v.lon); } else flyTo(iv.lat, iv.lon); }
    Object.assign(api, {
      flyTo, zoomBy, reset, refreshLabels, setBody,
      setLight(v) { light = norm3(v); dirty = true; if (body) { kick(); draw(); } }, // view-space unit vector toward the Sun
      inBody: () => !!body,
      _view: () => ({ lat: lat / D2R, lon: lon / D2R, zoom }), // debug
      _pick: pick,
      limbPx: () => (api.isWebGL ? limbPx() : shortSide() / 2), // on-screen radius of the planet (half the map width in 2D mode)
      setSelected(id) { selectedId = id == null ? null : id; setClasses(); placeMarkers(); },
      setPrimary(id) { primaryId = id == null ? null : id; setClasses(); placeMarkers(); },
      setAutoRotate(v) { autoOn = !!v && !reduced; if (autoOn) kick(); },
      setTime(d) { timeOverride = d || null; sunAt = -1e9; dirty = true; kick(); draw(); }, // extra: pin the sun to a date (testing)
      destroy() {
        destroyed = true; cancelAnimationFrame(raf); clearTimeout(idleTimer); clearTimeout(sizeTimer); clearInterval(labelTimer);
        ro && ro.disconnect(); io && io.disconnect(); cleanups.forEach((f) => f());
        if (gl) {
          gl.deleteTexture(texDay); gl.deleteTexture(texNight); gl.deleteProgram(prog); progP && gl.deleteProgram(progP);
          const lc = gl.getExtension('WEBGL_lose_context'); lc && lc.loseContext();
        }
        root.remove();
      },
    });

    // ---------- boot ----------
    measure();
    if (!opts.forceFallback) {
      try { gl = canvas.getContext('webgl2', { premultipliedAlpha: true, alpha: true, antialias: false, depth: false, stencil: false, powerPreference: 'low-power' }); if (gl) { initGL(); api.isWebGL = true; } } catch (e) { gl = null; }
    }
    if (!api.isWebGL) {
      if (gl) { const lc = gl.getExtension('WEBGL_lose_context'); lc && lc.loseContext(); gl = null; }
      const c2 = document.createElement('canvas');           // a canvas that already had a webgl context cannot give 2d
      c2.className = 'og-canvas og-flat'; c2.setAttribute('role', 'img'); c2.setAttribute('aria-label', 'World map with day and night');
      root.replaceChild(c2, canvas);
      canvas = c2; ctx2d = c2.getContext('2d');
    }
    on(canvas, 'webglcontextlost', (e) => { e.preventDefault(); lost = true; cancelAnimationFrame(raf); raf = 0; });
    on(canvas, 'webglcontextrestored', () => {
      try {
        loc = {}; locP = {}; progP = null; initGL(); lost = false; mix = [0, 0]; mixT = [0, 0]; loadTextures();
        if (body) { const b = body; initPlanetGL(); hasTex = hasRing = 0; loadBodyTextures(b); }
        kick();
      } catch (e) { /* stay blank */ }
    });
    setClasses(); refreshLabels();
    const ro = typeof ResizeObserver === 'function' ? new ResizeObserver(() => {
      measure(); placeMarkers();
      if (!sizeTimer) sizeTimer = setTimeout(() => { realloc(); kick(); }, 100);
    }) : null;
    ro && ro.observe(container);
    const io = typeof IntersectionObserver === 'function' ? new IntersectionObserver((es) => {
      intersecting = es[es.length - 1].isIntersecting; if (visible()) { draw(); kick(); scheduleIdle(); } else { cancelAnimationFrame(raf); raf = 0; clearTimeout(idleTimer); }
    }) : null;
    io && io.observe(container);
    on(document, 'visibilitychange', () => { if (visible()) { draw(); kick(); scheduleIdle(); } else { cancelAnimationFrame(raf); raf = 0; clearTimeout(idleTimer); } });
    const labelTimer = setInterval(() => { if (visible()) refreshLabels(); }, 60000);
    realloc(); loadTextures(); scheduleIdle();
    return api;
  }

  global.OnyxGlobe = { create };
})(typeof window !== 'undefined' ? window : this);
