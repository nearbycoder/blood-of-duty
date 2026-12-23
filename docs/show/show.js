// The live front page: which scene is behind each section, how scrolling moves it, and what the
// pointer does there.
import { SHOW } from '../play/engine.js';
import { Ooze } from '../play/ooze.js';
import { Curtain } from './curtain.js';
import { Paper } from './paper.js';
import { Stage, clamp, ease, from, mix, span, toward, wrap } from './stage.js';
import { angle, film } from './takes.js';

const $ = (id) => document.getElementById(id), root = document.documentElement;
const all = (q, on = document) => [...on.querySelectorAll(q)];
/** The same number for the same seed, so scattered letters come home the way they went. */
const chance = (n) => { const x = Math.sin(n * 127.1 + 11.7) * 43758.5453; return x - Math.floor(x); };

/** Splits a heading into letters that can move on their own, and keeps it one phrase to a screen reader. */
function spell(el) {
  const words = el.textContent.trim().split(/\s+/);
  let i = 0;
  el.setAttribute('aria-label', words.join(' '));
  if (!/^H\d$/.test(el.tagName)) el.setAttribute('role', 'text');
  el.replaceChildren(...words.flatMap((w, k) => {
    const word = Object.assign(document.createElement('span'), { className: 'word' });
    word.setAttribute('aria-hidden', 'true');
    for (const c of w) { const l = Object.assign(document.createElement('span'), { className: 'letter', textContent: c }); l.style.setProperty('--i', i++); word.append(l); }
    return k ? [' ', word] : [word];
  }));
  return all('.letter', el);
}

export async function open() {
  const canvas = Object.assign(document.createElement('canvas'), { className: 'stage' });
  canvas.setAttribute('aria-hidden', 'true');
  document.body.prepend(canvas);
  try { await run(canvas); } catch (e) { canvas.remove(); all('.sight, .sack, .curtain, .film').forEach((x) => x.remove()); throw e; }
}

async function run(canvas) {
  const stage = await Stage.open(canvas), { device, engine, arena } = stage;
  // Let the bots fight for a while first, so nobody arrives at a clean floor.
  for (let i = 0; i < 700; i++) stage.tick(arena, 1 / 60);
  const range = await stage.another(5);
  const title = new Ooze(device, $('hero').querySelector('h1'), { pour: 0.6 }), curtain = new Curtain(device), paper = new Paper(device, $('bags'));
  const sections = all('[data-scene]').map((el) => ({ el, name: el.dataset.scene }));
  const takes = {}, hero = $('hero');
  let alive = true, sound = false, now = 'hero', shownArm = -1;
  device.lost.then(() => { alive = false; root.classList.remove('alive', 'ready'); title.drain(); canvas.remove(); });

  // ---- the pointer ---------------------------------------------------------------------------

  const sight = Object.assign(document.createElement('div'), { className: 'sight', innerHTML: '<i></i><i></i><i></i><i></i>' });
  const sack = Object.assign(document.createElement('div'), { className: 'sack', innerHTML: '<svg viewBox="0 0 74 104"><path d="M33 0h3v12h-3zM41 0h3v12h-3z" fill="#7b0a10"/><path d="M12 12h50q9 0 9 10v66q0 13-13 13H16Q3 101 3 88V22q0-10 9-10z" fill="#d9cfc2" fill-opacity=".55" stroke="#fff" stroke-opacity=".7" stroke-width="2"/><path d="M6 34q15 7 31 0t31 0v53q0 11-11 11H17Q6 98 6 87z" fill="#a90610"/><path d="M6 34q15 7 31 0t31 0v6q-16 7-31 0T6 41z" fill="#e2303a"/><rect x="20" y="50" width="34" height="30" rx="3" fill="#efe9dc"/><path d="M37 54q8 10 8 15a8 8 0 0 1-16 0q0-5 8-15z" fill="#b3060f"/><path d="M14 20q-4 3-4 12" stroke="#fff" stroke-opacity=".8" stroke-width="3" fill="none" stroke-linecap="round"/></svg>' });
  for (const e of [sight, sack]) { e.setAttribute('aria-hidden', 'true'); document.body.append(e); }
  const p = { x: innerWidth * 0.6, y: innerHeight * 0.45, down: false, over: null, vx: 0, vy: 0, sx: 0, sy: 0, busy: false, wait: 0 };
  const CONTROLS = 'a, button, label, input, pre, .sound';
  addEventListener('pointermove', (e) => { p.vx = mix(p.vx, e.movementX * 60, 0.4); p.vy = mix(p.vy, e.movementY * 60, 0.4); p.x = e.clientX; p.y = e.clientY; p.over = e.target; p.busy = !!e.target.closest?.(CONTROLS); }, { passive: true });
  addEventListener('pointerdown', (e) => { if (e.button || e.target.closest(CONTROLS)) return; p.over = e.target; p.busy = false; p.down = true; p.wait = 0; p.sx = p.x = e.clientX; p.sy = p.y = e.clientY; if (inBags()) splash(); });
  addEventListener('pointerup', () => { if (p.down && inBags() && Math.hypot(p.vx, p.vy) > 900) fling(); p.down = false; });
  addEventListener('blur', () => { p.down = false; });
  document.addEventListener('pointerleave', () => { p.over = null; });
  const inBags = () => !!p.over?.closest?.('.bags');
  let kicked = 0;
  function kick(hit) { sight.classList.add('kick'); sight.classList.toggle('hit', hit); clearTimeout(kicked); kicked = setTimeout(() => sight.classList.remove('kick', 'hit'), 90); }

  // ---- hero ----------------------------------------------------------------------------------

  const line = $('live');
  line.hidden = false;
  let tally = 0;
  function trigger(game, arm, dt, rate, muzzle) {
    if (!p.down || p.busy || inBags()) return false;
    p.wait -= dt;
    if (p.wait > 0) return false;
    p.wait = rate;
    const onTitle = now === 'hero' && title.shoot(p.x, p.y, 1);
    const hit = stage.shoot(game, arm, p.x, p.y, muzzle);
    kick(hit.man || onTitle);
    return true;
  }
  const lean = () => [(p.x / innerWidth - 0.5), (p.y / innerHeight - 0.5)];
  const scenes = {
    hero(k, dt, t) {
      const [mx, my] = lean(), a = 0.45 + 0.26 * Math.sin(t * 0.11) + mx * 0.12, eye = [Math.sin(a) * 18.4, 3.9 - my * 0.8 + k * 1.5, Math.cos(a) * 18.4], [yaw, pitch] = toward(eye, [0, 1.5, 0]);
      arena.show(SHOW.sky, -1);
      stage.play(arena, dt, [...eye, yaw - 0.16, pitch, 0.95]);
      trigger(arena, 0, dt, 0.1);
      const n = arena.show(SHOW.count, 0);
      if (n !== tally) { tally = n; line.textContent = n === 1 ? 'One down. Hold the button.' : `${n} down. You can keep going.`; }
    },
    squads(k, dt, t) {
      const [mx, my] = lean(), cam = [8 + mx * 0.3, 1.38 - my * 0.12, 17, -0.75, -0.03 + my * 0.02, mix(0.86, 0.74, ease(k))];
      stage.cam = cam;
      const d = stage.ray(p.x, p.y), at = cam.slice(0, 3).map((v, i) => v + d[i] * 0.4);
      field(0);
      for (const [i, x] of [[1, -0.85], [6, 0.85]]) {
        const [px, , pz] = from(cam, x, 0, 2.75), [yaw, pitch] = toward([px, 1.35, pz], at);
        range.show(SHOW.post, i, px, 0, pz, yaw, clamp(pitch - 0.16, -0.6, 0.3), 0, 150, 1.1, 3);
      }
      stage.play(range, dt, cam);
      trigger(range, 0, dt, 0.13);
      const wide = clamp(mx * 1.6, -0.5, 0.5);
      stretch(0, 66 + 26 * clamp(0.5 - wide)); stretch(1, 66 + 26 * clamp(0.5 + wide));
    },
    guns(k, dt, t) {
      const arm = clamp(Math.floor(k * 3), 0, 2), cam = [17, 1.5, -0.5, -1.2, -0.02, 0.9];
      stage.cam = cam;
      if (arm !== shownArm) { if (shownArm >= 0 || now === 'guns') gun.spin = 1; shownArm = arm; $(`g${arm + 1}`).checked = true; }
      field(1);
      [[-1.6, 8], [0.5, 7], [2.6, 10]].forEach(([x, z], i) => { const [px, , pz] = from(cam, x, 0, z); range.show(SHOW.post, 5 + i, px, 0, pz, cam[3] + Math.PI, 0, i, 100, 1.4, 0); });
      gun.spin = Math.max(0, gun.spin - dt * 0.85); gun.flash = Math.max(0, gun.flash - dt * 9); gun.kick *= Math.exp(-dt * 11);
      const s = ease(gun.spin), pos = from(cam, mix(0.31, 0.10, s), mix(-0.17, -0.10, s) - gun.kick * 0.02 + 0.004 * Math.sin(t * 1.6), 0.85 - gun.kick * 0.10);
      const d = stage.ray(p.x, p.y), far = cam.slice(0, 3).map((v, i) => v + d[i] * 9), [yaw, pitch] = toward(pos, far), show = wrap(cam[3] - Math.PI / 2 - yaw);
      const turned = yaw + mix(0, show + Math.PI * 2, s), muzzle = [0, 1, 2].map((i) => pos[i] + (far[i] - pos[i]) / 9 * 0.8);
      range.show(SHOW.gun, arm, ...pos, turned, pitch * (1 - s) + gun.kick * 0.16, 0.12 * s, gun.flash);
      stage.play(range, dt, cam);
      if (gun.spin < 0.12 && trigger(range, arm, dt, [0.1, 0.62, 0.8][arm], muzzle)) { gun.flash = 1; gun.kick = [0.5, 1.3, 1.6][arm]; }
    },
    gore(k, dt, t) {
      const n = clamp(Math.floor(k * 3), 0, 2), f = k * 3 - n, take = takes[['head', 'limbs', 'split'][n]], [mx] = lean();
      cards.forEach((c, i) => { c.el.classList.toggle('on', i === n); if (i === n) scatter(c.letters, ease(span(f, 0.24, 0.72)), n); });
      if (!take) { stage.play(arena, dt, [0, 5.5, 16, 0, -0.38, 1]); return; }
      const g = span(f, 0.10, 0.92);
      stage.replay(take, g, angle(['head', 'limbs', 'split'][n], clamp(g + mx * 0.12), 0.10));
    },
    rain(k, dt, t) {
      const [mx, my] = lean(), g = ease(span(k, 0, 0.95)), cam = g < 0.5 ? blend([14, 3.2, 17, -0.7, -0.08, 1], [3, 2.6, 17.5, -0.12, 0, 1.05], g * 2) : blend([3, 2.6, 17.5, -0.12, 0, 1.05], [-14, 2.6, 16.5, 0.75, -0.05, 1], g * 2 - 1);
      cam[3] += mx * 0.12; cam[4] -= my * 0.08;
      arena.show(SHOW.sky, span(k, 0.05, 0.35), cam[0], cam[2]);
      stage.play(arena, dt, cam);
      if (p.down && !p.busy) { p.wait -= dt; if (p.wait <= 0) { p.wait = 2; bags(); } }
    },
    made(k, dt) {
      if (!takes.slap) { arena.show(SHOW.sky, 1, 0, 8); stage.play(arena, dt, [0, 5.5, 16, 0, -0.38, 1]); return; }
      if (clip.playing) { clip.at = Math.min(1, clip.at + dt / 2.6); if (clip.at >= 1) clip.playing = false; $('time').value = clip.at; }
      else if (!clip.held) { clip.at = span(k, 0.42, 0.95); $('time').value = clip.at; }
      stage.replay(takes.slap, clip.at, angle('slap', clip.at, 0.27));
      light(clip.at);
    },
    ward(k, dt, t) {
      const a = -0.35 + 0.18 * Math.sin(t * 0.09) + lean()[0] * 0.1, eye = [Math.sin(a) * 17, 3.4, Math.cos(a) * 17], [yaw, pitch] = toward(eye, [0, 1.7, 0]);
      arena.show(SHOW.sky, 1, 0, 9);
      stage.play(arena, dt, [...eye, yaw + 0.14, pitch, 1]);
      trigger(arena, 0, dt, 0.1);
    },
  };
  const blend = (a, b, k) => a.map((v, i) => mix(v, b[i], ease(k)));
  /** The practice ground is shared: clear it when a different section takes over. */
  let used = -1;
  function field(who) { if (used === who) return; used = who; range.show(SHOW.clear); range.show(SHOW.gun, -1); if (who === 1) gun.spin = 1; }
  const gun = { spin: 1, flash: 0, kick: 0 }, clip = { at: 0, playing: false, held: false };
  const names = all('.squad h2');
  const stretch = (i, v) => { v = v.toFixed(1); if (names[i].dataset.v !== v) { names[i].dataset.v = v; names[i].style.fontStretch = `${v}%`; } };

  // ---- letters that go to pieces ----------------------------------------------------------------

  const cards = all('.gore li').map((el) => ({ el, letters: spell(el.querySelector('h3')) }));
  function scatter(letters, e, seed) {
    if (letters.at === e) return;
    letters.at = e;
    letters.forEach((l, i) => {
      const n = i + seed * 31, a = (chance(n) - 0.5) * 2, b = chance(n + 50), c = (chance(n + 90) - 0.5) * 2, x = (i / letters.length - 0.4) * 60 + a * 34;
      l.style.transform = e ? `translate(${(x * e).toFixed(2)}vw, ${((-46 * b - 12) * e + 92 * e * e * (0.5 + b)).toFixed(2)}vh) rotate(${(c * 260 * e).toFixed(1)}deg) scale(${(1 + (b - 0.35) * e).toFixed(3)})` : '';
    });
  }

  // ---- the bag ------------------------------------------------------------------------------------

  const slam = $('bags').querySelector('h2');
  spell(slam);
  slam.classList.add('away');
  let landed = false, seep = 0;
  function land() {
    if (landed) return;
    landed = true;
    slam.classList.remove('away');
    const box = $('bags').getBoundingClientRect();
    all('.letter', slam).forEach((l, i) => { if (i % 2) return; const r = l.getBoundingClientRect(); setTimeout(() => { const q = l.getBoundingClientRect(), b = $('bags').getBoundingClientRect(); paper.splash(q.left + q.width / 2 - b.left, q.bottom - b.top, 0.25 + 0.3 * Math.random()); }, 260 + i * 26); });
  }
  const local = (x, y) => { const b = $('bags').getBoundingClientRect(); return [x - b.left, y - b.top]; };
  const say = (k) => { if (sound) engine.speakers?.play([k, 0, 0.8, 0.9 + 0.2 * Math.random()]); };
  let slapped = 0;
  function splash() { paper.splash(...local(p.x, p.y), 0.9, p.vx, p.vy); slapped = 1; say(5); }
  function fling() {
    const n = 9, [x, y] = local(p.x, p.y);
    for (let i = 1; i < n; i++) paper.drop(x + p.vx * 0.03 * i, y + p.vy * 0.03 * i + i * i * 2, 7 - i * 0.4, 0.7, i * 0.02);
    setTimeout(() => { paper.splash(x + p.vx * 0.03 * n, y + p.vy * 0.03 * n + 160, 1.5, p.vx, p.vy); say(4); }, 190);
  }
  $('drink').addEventListener('click', () => { paper.suck = 1; paper.energy = 14; say(13); setTimeout(() => { paper.suck = 0; }, 2600); });
  const swing = { a: 0, v: 0 };
  function carry(dt) {
    const on = inBags() && !p.busy;
    sack.classList.toggle('on', on);
    swing.v += (-swing.a * 90 - swing.v * 6 - clamp(p.vx, -2400, 2400) * 0.035) * dt; swing.a += swing.v * dt;
    slapped *= Math.exp(-dt * 9); p.vx *= Math.exp(-dt * 9); p.vy *= Math.exp(-dt * 9);
    if (!on) return;
    sack.style.transform = `translate(${p.x - 37}px, ${p.y - 14}px) rotate(${(swing.a * 1.3).toFixed(3)}rad) scale(${(1 + slapped * 0.35).toFixed(3)}, ${(1 - slapped * 0.3).toFixed(3)})`;
    if (p.down) { const [x, y] = local(p.x, p.y), [sx, sy] = local(p.sx, p.sy); if (p.x !== p.sx || p.y !== p.sy) { paper.brush = { x, y, r: 46, dx: x - sx, dy: y - sy }; paper.energy = 14; if (Math.random() < 0.5) paper.drop(x, y, 16, 0.35); } }
    p.sx = p.x; p.sy = p.y;
  }

  // ---- the weather, the code and the way in -------------------------------------------------------

  const bags = () => { const f = from(stage.cam, 0, 0, 9); arena.show(SHOW.bags, clamp(f[0], -26, 26), clamp(f[2], -19, 19)); };
  $('call').addEventListener('click', bags);
  const code = document.querySelector('.code code');
  code.innerHTML = code.innerHTML.split('\n').map((l) => `<span class="line">${l || ' '}</span>`).join('');
  const lines = all('.line', code), STEPS = [[0, 2, 2], [0.06, 3, 4], [0.11, 5, 7], [0.16, 8, 8], [0.20, 9, 10], [0.25, 11, 11], [0.29, 12, 12], [0.34, 13, 13], [0.92, -1, -1]];
  let lit = null;
  function light(k) {
    const s = STEPS.findLast((q) => k >= q[0]);
    if (s === lit) return;
    lit = s;
    lines.forEach((l, i) => l.classList.toggle('on', i >= s[1] && i <= s[2]));
  }
  $('run').addEventListener('click', () => { clip.at = 0; clip.playing = clip.held = true; });
  $('time').addEventListener('input', (e) => { clip.at = +e.target.value; clip.playing = false; clip.held = true; });
  all('.guns input').forEach((r, i) => r.addEventListener('change', () => { const el = document.querySelector('.guns'); scrollTo({ top: el.offsetTop + (el.offsetHeight - innerHeight) * (i + 0.5) / 3, behavior: 'instant' }); }));
  addEventListener('keydown', (e) => { if (now === 'rain' && e.key.toLowerCase() === 'f' && !e.metaKey && !e.ctrlKey) bags(); });
  const mute = $('sound');
  mute.hidden = false;
  mute.addEventListener('click', () => { sound = !sound; engine.unmute().volume(sound ? 0.7 : 0); mute.textContent = sound ? 'Sound on' : 'Sound off'; mute.setAttribute('aria-pressed', sound); });
  let leaving = null, pour = 0;
  for (const a of all('a.play')) a.addEventListener('click', (e) => { if (e.metaKey || e.ctrlKey || e.shiftKey || leaving) return; e.preventDefault(); leaving = a.href; root.classList.add('pour'); });
  addEventListener('pageshow', (e) => { if (e.persisted) { leaving = null; pour = 0; root.classList.remove('pour'); } });

  // ---- every frame ------------------------------------------------------------------------------

  const figures = all('.why dd').map((el) => ({ el, text: el.textContent, n: parseFloat(el.textContent.replace(/,/g, '')) })).filter((f) => f.n > 0);
  let counted = false;
  function count() {
    if (counted) return;
    counted = true;
    const t0 = performance.now(), tick = () => { const k = clamp((performance.now() - t0) / 1400), v = 1 - (1 - k) ** 4; for (const f of figures) f.el.textContent = k < 1 ? f.text.replace(/[\d,]+/, Math.round(f.n * v).toLocaleString('en')) : f.text; if (k < 1) requestAnimationFrame(tick); };
    tick();
  }
  let last = performance.now();
  function frame(t) {
    if (!alive) return;
    requestAnimationFrame(frame);
    const dt = Math.min((t - last) / 1000, 0.05), vh = innerHeight;
    last = t;
    engine.pace(dt);
    // Whichever scene owns the middle of the window is the one being drawn. Where two meet, the curtain hides the change.
    let at = 0, own = null, k = 0;
    for (const [i, s] of sections.entries()) {
      const b = s.el.getBoundingClientRect();
      if (b.top <= vh / 2 && b.bottom > vh / 2) { own = s; k = clamp(-b.top / Math.max(1, b.height - vh)); }
      if (s.el.nextElementSibling === sections[i + 1]?.el && b.bottom > 0 && b.bottom < vh) at = 2 * (1 - b.bottom / vh);
    }
    const covers = $('bags').getBoundingClientRect(), foot = document.querySelector('footer').getBoundingClientRect();
    if (!own) { // the paper is in the middle; show whatever peeps out past its edge
      const edge = covers.top > 0 ? 'gore' : covers.bottom < vh ? 'rain' : null;
      if (edge) { own = sections.find((s) => s.name === edge); k = edge === 'gore' ? 1 : 0; }
    }
    if (own) { now = own.name; scenes[own.name](k, dt, t / 1000); } else now = 'bags';
    if (covers.top < vh * 0.55 && covers.bottom > 0) land();
    if (covers.top < vh && covers.top > -vh * 0.5 && (seep -= dt) < 0) { seep = 0.07; paper.drop(Math.random() * covers.width, 3, 5 + 13 * Math.random() ** 3, 0.5); }
    if (covers.top < vh && covers.bottom > 0) { carry(dt); paper.draw(dt); } else sack.classList.remove('on');
    if (hero.getBoundingClientRect().bottom > 0) title.draw();
    if (now === 'made' && k > 0.02) count();
    const aim = !['bags', 'gore', 'made'].includes(now) && !!p.over && !p.busy && !inBags() && !leaving;
    sight.classList.toggle('on', aim);
    if (aim) sight.style.transform = `translate(${p.x}px, ${p.y}px)`;
    if (leaving) { pour = Math.min(1, pour + dt * 1.5); at = Math.max(at, pour); if (pour >= 1) { const to = leaving; leaving = null; location.href = to; } }
    curtain.draw(at);
  }
  root.classList.add('ready');
  requestAnimationFrame((t) => { last = t; frame(t); });
  // The deaths are filmed while people read the top of the page.
  for (const kind of ['head', 'limbs', 'split', 'slap']) takes[kind] = await film(stage, kind);
}
