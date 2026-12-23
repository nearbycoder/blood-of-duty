// The play page: menus, settings, and turning keys and mouse into the game's input.
import { Engine, idle } from './engine.js';

const $ = (id) => document.getElementById(id);
const view = $('view'), menu = $('menu');
const KEYS = { KeyW: 'w', ArrowUp: 'w', KeyS: 's', ArrowDown: 's', KeyA: 'a', ArrowLeft: 'a', KeyD: 'd', ArrowRight: 'd', ShiftLeft: 'sprint', ShiftRight: 'sprint', KeyC: 'crouch', Space: 'jump', KeyR: 'reload', KeyV: 'slap', KeyQ: 'slap', KeyG: 'toss', KeyF: 'rain' };
const held = new Set();
let turn = 0, tilt = 0, gun = 0, pick = 3, active = false, started = false, over = false;

const saved = (() => { try { return JSON.parse(localStorage.getItem('blood-of-duty')) ?? {}; } catch { return {}; } })();
const opts = { sens: 1, vol: 0.8, sharp: '2', invert: false, ...saved };

function fail(e) {
  console.error(e);
  $('load').hidden = menu.hidden = true;
  $('why').textContent = `${e?.message ?? e}.`;
  $('fail').hidden = false;
}

let engine;
try {
  if (!matchMedia('(any-pointer: fine)').matches) throw new Error('This is a mouse and keyboard game, and this looks like a touch device');
  engine = await Engine.boot(view, { maxScale: +opts.sharp });
  $('load').hidden = true;
  show('menu');
  engine.run(poll, watch);
  engine.device.lost.then((info) => { if (info.reason !== 'destroyed') { engine.stop(); fail('The graphics device was lost. Reload the page to carry on'); } });
} catch (e) { fail(e); }
window.addEventListener('error', (e) => { if (e.error instanceof WebAssembly.RuntimeError) { engine?.stop(); fail('The game crashed. Reload the page to start again'); } });

for (const id of ['sens', 'vol', 'sharp']) {
  $(id).value = opts[id];
  $(id).addEventListener('input', () => { opts[id] = id === 'sharp' ? $(id).value : +$(id).value; apply(); });
}
$('invert').checked = opts.invert;
$('invert').addEventListener('input', () => { opts.invert = $('invert').checked; apply(); });
function apply() {
  try { localStorage.setItem('blood-of-duty', JSON.stringify(opts)); } catch { /* private window */ }
  if (!engine) return;
  engine.maxScale = +opts.sharp;
  engine.quality = 1;
  engine.speakers?.volume(opts.vol);
}

function show(mode) {
  active = false;
  held.clear();
  menu.hidden = false;
  const win = engine.game.fact(1) >= engine.game.fact(2);
  $('title').textContent = { menu: 'Blood of Duty', pause: 'Clotted', over: win ? 'Arterial victory' : 'Bled dry' }[mode];
  $('lede').textContent = {
    menu: 'First squad to spill sixty wins. You have eight minutes.',
    pause: 'The match is on hold until you come back.',
    over: `${engine.game.fact(1)} to ${engine.game.fact(2)}. You burst ${engine.game.fact(3)} of them and came apart ${engine.game.fact(4)} times.`,
  }[mode];
  $('go').textContent = { menu: 'Deploy', pause: 'Resume', over: 'Go again' }[mode];
  $('restart').hidden = mode !== 'pause';
  engine.paused = mode === 'pause';
  engine.speakers?.ambience(0.15);
  $('go').focus({ preventScroll: true });
}

async function play(fresh) {
  engine.unmute().volume(opts.vol);
  if (fresh || !started || over) {
    engine.game.start();
    gun = 0;
    pick = 0;
    started = true;
    over = false;
  }
  try {
    // Unadjusted movement skips the desktop's pointer acceleration where the browser allows it.
    await view.requestPointerLock({ unadjustedMovement: true }).catch((e) => { if (e.name === 'NotSupportedError') return view.requestPointerLock(); throw e; });
  } catch {
    // Browsers refuse a lock for a moment after Esc; the next click will work.
    $('lede').textContent = 'Your browser is still letting go of the mouse. Give it a second and press the button again.';
    engine.paused = true;
    $('go').textContent = 'Resume';
  }
}
$('panel').addEventListener('submit', (e) => { e.preventDefault(); play(false); });
$('restart').addEventListener('click', () => play(true));

document.addEventListener('pointerlockchange', () => {
  if (document.pointerLockElement === view) {
    menu.hidden = true;
    active = true;
    engine.paused = false;
    engine.speakers.ambience(0.5);
  } else if (started) show(over ? 'over' : 'pause');
});

document.addEventListener('mousemove', (e) => {
  if (!active) return;
  // A few browsers report one wild jump when the pointer locks.
  if (Math.abs(e.movementX) > 400 || Math.abs(e.movementY) > 400) return;
  turn += e.movementX * 0.0022 * opts.sens;
  tilt -= e.movementY * 0.0022 * opts.sens * (opts.invert ? -1 : 1);
});
document.addEventListener('mousedown', (e) => { if (active) { e.preventDefault(); held.add(['fire', 'slap', 'aim'][e.button]); } });
document.addEventListener('mouseup', (e) => held.delete(['fire', 'slap', 'aim'][e.button]));
document.addEventListener('contextmenu', (e) => { if (active) e.preventDefault(); });
let notch = 0;
document.addEventListener('wheel', (e) => {
  if (!active || e.timeStamp - notch < 180) return;
  notch = e.timeStamp;
  choose((gun + (e.deltaY > 0 ? 1 : 2)) % 3);
}, { passive: true });
document.addEventListener('keydown', (e) => {
  if (!active) return;
  if (e.code in KEYS || e.code === 'Tab') e.preventDefault();
  if (KEYS[e.code]) held.add(KEYS[e.code]);
  if (/^Digit[123]$/.test(e.code)) choose(+e.code[5] - 1);
});
document.addEventListener('keyup', (e) => held.delete(KEYS[e.code]));
window.addEventListener('blur', () => held.clear());
function choose(k) { gun = pick = k; }

const pads = { x: 0, y: 0 };
function poll(dt) {
  const i = idle();
  if (!active) return i;
  const on = (k) => (held.has(k) ? 1 : 0);
  i.ahead = on('w') - on('s');
  i.side = on('d') - on('a');
  for (const k of ['sprint', 'crouch', 'jump', 'fire', 'aim', 'reload', 'slap', 'toss', 'rain']) i[k] = on(k);
  const pad = navigator.getGamepads?.().find((p) => p?.connected && p.mapping === 'standard');
  if (pad) {
    const dead = (v) => (Math.abs(v) < 0.16 ? 0 : v), b = (n) => pad.buttons[n].value > 0.3;
    i.side += dead(pad.axes[0]);
    i.ahead -= dead(pad.axes[1]);
    turn += dead(pad.axes[2]) ** 3 * 4.4 * dt * opts.sens;
    tilt -= dead(pad.axes[3]) ** 3 * 3 * dt * opts.sens * (opts.invert ? -1 : 1);
    for (const [k, n] of [['jump', 0], ['crouch', 1], ['reload', 2], ['toss', 4], ['slap', 5], ['aim', 6], ['fire', 7], ['sprint', 10], ['rain', 12]]) if (b(n)) i[k] = 1;
    if (b(3) && !pads.y) choose((gun + 1) % 3);
    pads.y = b(3);
  }
  i.turn = turn;
  i.tilt = tilt;
  i.pick = pick;
  turn = tilt = 0;
  pick = 3;
  return i;
}

function watch(game) {
  if (!over && started && game.phase === 'over') {
    over = true;
    // Leave the scoreboard up for a moment before the menu covers it.
    setTimeout(() => { if (over) document.pointerLockElement ? document.exitPointerLock() : show('over'); }, 6000);
  }
}
