// Controllers. Browsers hand over most of them in one agreed layout, and the rest raw; this turns
// either into the same sixteen buttons and two sticks, and lets a player teach it a pad it gets wrong.

/** Our names for the buttons, in the order of the browser's standard layout. */
export const BUTTONS = ['a', 'b', 'x', 'y', 'lb', 'rb', 'lt', 'rt', 'back', 'start', 'ls', 'rs', 'up', 'down', 'left', 'right'];
const STICKS = ['lx', 'ly', 'rx', 'ry'];
const button = (n) => ({ button: n }), axis = (n, sign = 1) => ({ axis: n, sign }), hat = (n, way) => ({ hat: n, way });
const lay = (list, sticks) => Object.fromEntries([...BUTTONS.map((k, n) => [k, typeof list[n] === 'number' ? button(list[n]) : list[n]]), ...STICKS.map((k, n) => [k, axis(sticks[n])])]);
const cross = (n) => [0, 2, 4, 6].map((way) => hat(n, way)); // up, right, down, left, as hats count
const dpad = (n) => { const [u, r, d, l] = cross(n); return [u, d, l, r]; };

/** The best guess at how this pad is wired. */
function wiring(pad) {
  if (pad.mapping === 'standard') return lay(BUTTONS.map((_, n) => n), [0, 1, 2, 3]);
  const id = pad.id.toLowerCase(), axes = pad.axes.length, count = pad.buttons.length;
  if (/054c|54c-/.test(id) || /dualsense|dualshock/.test(id)) return lay([1, 2, 0, 3, 4, 5, 6, 7, 8, 9, 10, 11, ...(count > 17 ? [14, 15, 16, 17] : dpad(9))], [0, 1, 2, 5]);
  if (/045e|45e-|xbox|x-box/.test(id)) {
    if (count >= 15 && axes < 8) return lay([0, 1, 3, 4, 6, 7, axis(4), axis(3), 10, 11, 13, 14, ...dpad(9)], [0, 1, 2, 5]);
    return lay([0, 1, 2, 3, 4, 5, axis(2), axis(5), 6, 7, 9, 10, axis(7, -1), axis(7), axis(6, -1), axis(6)], [0, 1, 3, 4]);
  }
  return lay([0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, ...(count >= 16 ? [12, 13, 14, 15] : dpad(9))], axes >= 6 ? [0, 1, 2, 5] : [0, 1, 2, 3]);
}

/** Round dead zone, so slow diagonals work and a worn stick does not drift. */
function stick(x, y, dead = 0.13) {
  const m = Math.hypot(x, y);
  if (m < dead) return [0, 0, 0];
  const k = Math.min(1, (m - dead) / (0.94 - dead));
  return [x / m * k, y / m * k, k];
}

export class Pads {
  constructor(store = localStorage) {
    this.store = store;
    this.rest = new Map(); // where each pad's axes sat when we first saw it, and which have moved
    this.pad = null;
    this.now = {};
    this.was = {};
    this.quiet = new Set();
    this.left = this.right = [0, 0, 0];
    try { this.taught = JSON.parse(store.getItem('blood-of-duty-pads')) ?? {}; } catch { this.taught = {}; }
  }

  all() { try { return [...(navigator.getGamepads?.() ?? [])].filter((p) => p?.connected); } catch { return []; } }
  get family() { return /054c|54c-|dualsense|dualshock/i.test(this.pad?.id ?? '') ? 'sony' : 'xbox'; }
  get name() { return (this.pad?.id ?? '').replace(/\s*\(.*?\)\s*$/, '').replace(/^[0-9a-f]{1,4}-[0-9a-f]{1,4}-/i, '').trim() || 'Controller'; }

  base(p) {
    let r = this.rest.get(p.index);
    if (r?.id !== p.id || r.axes.length !== p.axes.length) this.rest.set(p.index, r = { id: p.id, axes: [...p.axes], moved: p.axes.map(() => false) });
    p.axes.forEach((v, n) => { if (Math.abs(v - r.axes[n]) > 0.05) r.moved[n] = true; });
    return r;
  }
  wired(p) { const r = this.base(p); return r.wires ??= { ...wiring(p), ...this.taught[p.id] }; }
  /** Is anyone touching this pad? Judged against where it rests, as some devices rest off centre. */
  busy(p) {
    const r = this.base(p), w = this.wired(p);
    return p.buttons.some((b) => b.pressed || b.value > 0.4) || STICKS.some((k) => Math.abs((p.axes[w[k]?.axis] ?? 0) - (r.axes[w[k]?.axis] ?? 0)) > 0.4) || BUTTONS.some((k) => this.read(p, w[k], k) > 0.4);
  }

  read(p, wire, k) {
    if (!wire) return 0;
    if ('button' in wire) { const b = p.buttons[wire.button]; return b ? Math.max(b.value, +b.pressed) : 0; }
    if ('hat' in wire) { // eight ways round from -1 to 1, and out of range when let go
      const v = p.axes[wire.hat], r = this.base(p); if (v === undefined || !r.moved[wire.hat] || v > 1.05 || v < -1.05) return 0;
      const way = Math.round((v + 1) * 3.5); return [way - wire.way, way - wire.way + 8, way - wire.way - 8].some((d) => Math.abs(d) <= 1) ? 1 : 0;
    }
    const v = (p.axes[wire.axis] ?? 0) * wire.sign;
    if (STICKS.includes(k)) return v;
    // A trigger or d-pad on an axis. Triggers rest at one end, and some report 0 until first touched.
    const r = this.base(p); if (!r.moved[wire.axis]) return 0;
    const rest = r.axes[wire.axis] * wire.sign;
    return ['lt', 'rt'].includes(k) || rest < -0.5 ? (v + 1) / 2 : Math.max(0, v);
  }

  /** Call once a frame. Returns true if a pad is in use right now. */
  poll() {
    const pads = this.all(); this.was = this.now;
    const live = pads.find((p) => p.index !== this.pad?.index && this.busy(p)); // whichever was touched last wins
    const held = pads.find((p) => p.index === this.pad?.index && p.id === this.pad.id);
    const p = held && this.busy(held) ? held : live ?? held ?? null;
    if (p?.index !== this.pad?.index || p?.id !== this.pad?.id) this.was = {};
    this.pad = p; this.now = {};
    if (!p) { this.left = this.right = [0, 0, 0]; return false; }
    const touched = this.busy(p), w = this.wired(p);
    for (const k of BUTTONS) this.now[k] = this.read(p, w[k], k) > (this.was[k] ? 0.22 : 0.34);
    for (const k of this.quiet) if (!this.now[k]) this.quiet.delete(k);
    this.left = stick(this.read(p, w.lx, 'lx'), this.read(p, w.ly, 'ly'));
    this.right = stick(this.read(p, w.rx, 'rx'), this.read(p, w.ry, 'ry'));
    return touched;
  }
  held(k) { return !!this.now[k] && !this.quiet.has(k); }
  hit(k) { return this.held(k) && !this.was[k]; }
  /** Ignores whatever is held right now until it is let go. */
  mute() { this.quiet = new Set(BUTTONS.filter((k) => this.now[k])); }

  /** Shakes the pad, if it can. `s` runs from 0 to 1. */
  shake(s) {
    const t = performance.now(), m = this.pad?.vibrationActuator;
    if (s < 0.08 || t < (this.next ?? 0) || !m?.playEffect) return;
    this.next = t + 70;
    m.playEffect('dual-rumble', { duration: 110, strongMagnitude: Math.min(1, s * s), weakMagnitude: Math.min(1, s * 0.7) })?.catch?.(() => {});
  }

  /** What has just been pressed or pushed on the pad, as a wire. Everything must be let go between answers. */
  *listen() {
    let ready = false;
    for (;;) {
      const p = this.pad; let got = null;
      if (p) {
        const r = this.base(p), n = p.buttons.findIndex((b) => b.pressed || b.value > 0.6);
        const a = p.axes.findIndex((v, k) => r.moved[k] && Math.abs(v - (Math.abs(r.axes[k]) > 1.05 ? 9 : r.axes[k])) > 0.6 && Math.abs(v) <= 1.05);
        if (n >= 0) got = button(n);
        else if (a >= 0) got = Math.abs(r.axes[a]) > 1.05 ? hat(a, Math.round((p.axes[a] + 1) * 3.5)) : axis(a, Math.sign(p.axes[a] - r.axes[a]));
      }
      if (!got) { ready = true; yield null; } else if (ready) { ready = false; yield got; } else yield null;
    }
  }
  teach(wires) {
    if (!this.pad) return;
    if (wires) this.taught[this.pad.id] = wires; else delete this.taught[this.pad.id];
    this.base(this.pad).wires = null;
    try { this.store.setItem('blood-of-duty-pads', JSON.stringify(this.taught)); } catch { /* private window */ }
  }
}
