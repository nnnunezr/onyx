/* OnyxKinetic: per-character mask transitions and a rolling-digit clock.
   Animates transform and opacity only (Web Animations API). No dependencies. */
(function (root) {
  'use strict';
  var EASE = 'cubic-bezier(0.22, 1, 0.36, 1)';
  // Slot padding/negative margin keep descenders and diacritics inside the mask without changing layout.
  var CSS =
    '.kx-c{position:relative;display:inline-block;overflow:hidden;vertical-align:top;padding:.2em 0;margin:-.2em 0}' +
    '.kx-i{display:block;white-space:pre}' +
    '.kx-out{position:absolute;left:0;top:.2em}' +
    '.kx-sr{position:absolute;width:1px;height:1px;margin:-1px;padding:0;border:0;overflow:hidden;clip-path:inset(50%);white-space:nowrap}';

  function injectCss() {
    if (document.getElementById('onyx-kinetic-css')) return;
    var s = document.createElement('style');
    s.id = 'onyx-kinetic-css';
    s.textContent = CSS;
    document.head.appendChild(s);
  }

  function reduced() {
    return !!(root.matchMedia && root.matchMedia('(prefers-reduced-motion: reduce)').matches);
  }

  function inner(ch) {
    var i = document.createElement('span');
    i.className = 'kx-i';
    i.textContent = ch === ' ' ? ' ' : ch;
    return i;
  }

  function makeSlot(st, ch) {
    var c = document.createElement('span');
    c.className = 'kx-c';
    c.setAttribute('aria-hidden', 'true');
    if (st.mono && /\d/.test(ch || '')) c.style.minWidth = '1ch';
    if (ch != null) c.appendChild(inner(ch));
    return c;
  }

  function label(st, text) {
    st.text = text;
    st.sr.textContent = text;
    st.el.setAttribute('aria-label', text);
  }

  // Static (non-animated) render of the whole string.
  function paint(st, text) {
    st.el.textContent = '';
    st.el.appendChild(st.sr);
    st.slots = Array.from(text).map(function (ch) { return makeSlot(st, ch); });
    st.slots.forEach(function (c) { st.el.appendChild(c); });
    st.doomed = [];
    label(st, text);
  }

  function mount(el, text, mono) {
    injectCss();
    var sr = document.createElement('span');
    sr.className = 'kx-sr';
    var st = { el: el, sr: sr, mono: mono, slots: [], doomed: [], anims: [], text: '' };
    paint(st, text);
    return st;
  }

  // Finish any running transition instantly: the DOM is already in its end state, so
  // cancelling animations and dropping outgoing leftovers is all that is needed.
  function settle(st) {
    st.anims.forEach(function (a) { a.cancel(); });
    st.anims = [];
    st.doomed.forEach(function (c) { c.remove(); });
    st.doomed = [];
    var out = st.el.querySelectorAll('.kx-out');
    for (var i = 0; i < out.length; i++) out[i].remove();
    var all = st.el.querySelectorAll('.kx-i');
    for (var j = 0; j < all.length; j++) all[j].style.willChange = '';
  }

  function shift(dir, sign) {
    var s = (dir === 'down' ? -1 : 1) * sign;
    return 'translateY(calc(' + 105 * s + '% + ' + 0.2 * s + 'em))';
  }

  function anim(st, node, kf, dur, delay, done) {
    node.style.willChange = 'transform, opacity';
    var a = node.animate(kf, { duration: dur, delay: delay, easing: EASE, fill: 'both' });
    st.anims.push(a);
    a.onfinish = function () {
      node.style.willChange = '';
      var k = st.anims.indexOf(a);
      if (k > -1) st.anims.splice(k, 1);
      if (done) done(); else a.cancel();
    };
  }

  function inKf(dir) {
    return [{ transform: shift(dir, 1), opacity: 0 }, { transform: 'translateY(0)', opacity: 1 }];
  }

  // Replace the content of one slot. ch === null means the slot is leaving (text got shorter).
  function swap(st, slot, ch, dir, dur, delay) {
    var old = slot.lastElementChild;
    var out = [{ transform: 'translateY(0)', opacity: 1 }, { transform: shift(dir, -1), opacity: 0 }];
    if (old) {
      if (ch !== null) old.classList.add('kx-out');
      anim(st, old, out, dur, delay, function () { if (ch === null) slot.remove(); else old.remove(); });
    }
    if (ch !== null) {
      var n = inner(ch);
      slot.appendChild(n);
      anim(st, n, inKf(dir), dur, delay);
    }
  }

  function text(el, newText, opts) {
    opts = opts || {};
    var t = String(newText), st = el._kx;
    if (!st) {
      st = el._kx = mount(el, el.textContent, false);
      if (opts.animate !== true) { paint(st, t); return; }
    } else {
      settle(st);
    }
    if (st.text === t) return;
    if (reduced()) { paint(st, t); return; }

    var dir = opts.direction === 'down' ? 'down' : 'up';
    var dur = opts.duration != null ? opts.duration : 560;
    var stg = opts.stagger != null ? opts.stagger : 22;
    var prev = Array.from(st.text), next = Array.from(t), slots = [], k = 0;

    for (var i = 0; i < Math.max(prev.length, next.length); i++) {
      var slot = st.slots[i];
      if (i >= next.length) { st.doomed.push(slot); swap(st, slot, null, dir, dur, k++ * stg); continue; }
      if (!slot) { slot = makeSlot(st, null); st.el.appendChild(slot); }
      else if (prev[i] === next[i]) { slots.push(slot); continue; }
      slots.push(slot);
      swap(st, slot, next[i], dir, dur, k++ * stg);
    }
    st.slots = slots;
    label(st, t);
  }

  function reveal(el, opts) {
    opts = opts || {};
    var st = el._kx;
    if (!st) st = el._kx = mount(el, el.textContent, false); else settle(st);
    if (reduced()) return;
    var dur = opts.duration != null ? opts.duration : 560;
    var stg = opts.stagger != null ? opts.stagger : 22;
    var delay = opts.delay || 0;
    st.slots.forEach(function (c, i) { anim(st, c.firstChild, inKf('up'), dur, delay + i * stg); });
  }

  function clock(el) {
    var st = null;
    return {
      set: function (str, opts) {
        opts = opts || {};
        str = String(str);
        if (!st) { st = mount(el, str, true); return; }
        settle(st);
        if (str === st.text) return;
        var prev = Array.from(st.text), next = Array.from(str);
        if (prev.length !== next.length || reduced()) { paint(st, str); return; }
        var dir = opts.direction === 'down' ? 'down' : 'up';
        var dur = opts.duration != null ? opts.duration : 420;
        next.forEach(function (ch, i) {
          if (ch === prev[i]) return;
          if (/\d/.test(ch + prev[i])) swap(st, st.slots[i], ch, dir, dur, 0);
          else st.slots[i].firstChild.textContent = ch === ' ' ? ' ' : ch;
        });
        label(st, str);
      },
      destroy: function () {
        if (!st) return;
        settle(st);
        el.textContent = st.text;
        el.removeAttribute('aria-label');
        st = null;
      }
    };
  }

  root.OnyxKinetic = { text: text, reveal: reveal, clock: clock };
})(this);
