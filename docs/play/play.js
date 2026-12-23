// The play page: menus, settings, and turning keys, mouse and controller into the game's input.
import { Engine, idle } from './engine.js';
import { Pads, BUTTONS } from './pads.js';
import { drawing, glyph } from './padart.js';
import { Ooze } from './ooze.js';
import { Filling } from './filling.js';

const $ = (id) => document.getElementById(id);
const view = $('view'), menu = $('menu');
const KEYS = { KeyW: 'w', ArrowUp: 'w', KeyS: 's', ArrowDown: 's', KeyA: 'a', ArrowLeft: 'a', KeyD: 'd', ArrowRight: 'd', ShiftLeft: 'sprint', ShiftRight: 'sprint', KeyC: 'crouch', Space: 'jump', KeyR: 'reload', KeyV: 'slap', KeyQ: 'slap', KeyG: 'toss', KeyF: 'rain' };
const PAD = { a: 'jump', x: 'reload', lb: 'slap', rs: 'slap', rb: 'toss', lt: 'aim', rt: 'fire', up: 'rain' };
const held = new Set(), pads = new Pads();
// `thumbs` is true while the controller is what the player last used.
let turn = 0, tilt = 0, gun = 0, pick = 3, active = false, started = false, over = false, thumbs = false;
let sprint = false, crouch = false, push = 0, wizard = null, engine, ooze;

const saved = (() => { try { return JSON.parse(localStorage.getItem('blood-of-duty')) ?? {}; } catch { return {}; } })();
const opts = { sens: 1, stick: 1, vol: 0.8, level: 3, auto: true, blur: true, invert: false, rumble: true, ...saved };

const bags = new Filling($('load'));

function fail(e) {
  console.error(e);
  bags.close();
  $('load').hidden = menu.hidden = true;
  $('why').textContent = `${e?.message ?? e}.`;
  $('fail').hidden = false;
}

try {
  if (!matchMedia('(any-pointer: fine)').matches) await controller();
  engine = await Engine.boot(view, { level: opts.auto ? null : opts.level - 1, step: (k, v) => bags.step(k, v) });
  try { ooze = new Ooze(engine.device, $('title')); } catch (e) { console.warn('Plain title:', e); }
  await bags.finish();
  show('menu');
  engine.run(poll, watch);
  engine.device.lost.then((info) => { if (info.reason !== 'destroyed') { engine.stop(); fail('The graphics device was lost. Reload the page to carry on'); } });
} catch (e) { fail(e); }
window.addEventListener('error', (e) => { if (e.error instanceof WebAssembly.RuntimeError) { engine?.stop(); fail('The game crashed. Reload the page to start again'); } });

/** With no mouse, the game needs a controller before it is worth starting. */
function controller() {
  bags.say('No mouse here', 'Connect a controller and press any button on it.');
  $('back').hidden = false;
  return new Promise((go) => { const look = () => (pads.all().length ? (bags.say('Filling the bags', ''), $('back').hidden = true, go()) : setTimeout(look, 200)); look(); });
}

for (const id of ['sens', 'stick', 'vol', 'level']) {
  $(id).value = opts[id];
  $(id).addEventListener('input', () => { opts[id] = +$(id).value; if (id === 'level') $('auto').checked = opts.auto = false; apply(); });
}
for (const id of ['blur', 'invert', 'rumble', 'auto']) {
  $(id).checked = opts[id];
  $(id).addEventListener('input', () => { opts[id] = $(id).checked; apply(); if (id === 'auto' && opts.auto) engine?.measure(); });
}
function apply() {
  for (const e of menu.querySelectorAll('input[type=range]')) e.style.setProperty('--at', `${(e.value - e.min) / (e.max - e.min) * 100}%`);
  try { localStorage.setItem('blood-of-duty', JSON.stringify(opts)); } catch { /* private window */ }
  if (!engine) return;
  engine.auto = opts.auto;
  if (!opts.auto && engine.level !== opts.level - 1) engine.level = opts.level - 1;
  engine.motionBlur = opts.blur;
  engine.speakers?.volume(opts.vol);
}

function show(mode, why) {
  active = false;
  held.clear();
  menu.hidden = false;
  $('hush').hidden = true;
  document.body.classList.remove('playing');
  if (document.pointerLockElement) document.exitPointerLock();
  const win = engine.game.fact(1) >= engine.game.fact(2);
  const title = { menu: 'Blood of Duty', pause: 'Clotted', over: win ? 'Arterial victory' : 'Bled dry' }[mode];
  if (ooze) ooze.say(title); else $('title').textContent = title;
  $('lede').textContent = why ?? {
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

/** Hands control to the player, with or without the mouse. */
function enter() {
  menu.hidden = true;
  active = true;
  sprint = crouch = false;
  pads.mute();
  engine.paused = false;
  engine.speakers.ambience(0.5);
  document.body.classList.add('playing');
  document.activeElement?.blur?.();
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
  if (thumbs) return enter();
  try { await grab(); } catch {
    // Browsers refuse a lock for a moment after Esc; the next click will work.
    engine.paused = true;
    $('lede').textContent = 'Your browser is still letting go of the mouse. Give it a second and press the button again.';
    $('go').textContent = 'Resume';
  }
}
/** Takes the mouse. Unadjusted movement skips the desktop's pointer acceleration where the browser allows it. */
const grab = () => view.requestPointerLock({ unadjustedMovement: true })?.catch((e) => { if (e.name === 'NotSupportedError') return view.requestPointerLock(); throw e; });

// A real click or Enter on these means the mouse and keyboard are back in use; a controller's is made by us.
for (const id of ['go', 'restart']) $(id).addEventListener('click', (e) => { if (e.isTrusted) device(false); });
$('panel').addEventListener('submit', (e) => { e.preventDefault(); play(false); });
$('restart').addEventListener('click', () => play(true));

document.addEventListener('pointerlockchange', () => {
  if (document.pointerLockElement === view) enter();
  else if (started && active) show(over ? 'over' : 'pause');
});

/** Swaps the controls on show for whatever the player is using. */
function device(pad) {
  if (thumbs === pad) return;
  thumbs = pad;
  document.body.classList.toggle('pad', pad);
  if (!pad) { sprint = crouch = false; return; }
  held.clear();
  pads.mute();
  fresh = true;
  dress();
}

/** Draws the controller that is actually in the player's hands. */
let dressed = '';
function dress() {
  $('which').textContent = pads.name;
  if (dressed === pads.family) return;
  dressed = pads.family;
  $('art').innerHTML = drawing(dressed);
  $('keys').innerHTML = `<span>${glyph(dressed, 'a')} Select</span><span>${glyph(dressed, 'b')} Back</span>`;
}
/** Lights up whatever is held, so anyone can see at a glance that their controller works. */
function glow() {
  for (const e of $('art').querySelectorAll('[data-b]')) e.classList.toggle('on', pads.held(e.dataset.b));
  for (const [k, [x, y, m]] of [['ls', pads.left], ['rs', pads.right]]) $('art').querySelector(`[data-s=${k}]`)?.setAttribute('transform', `translate(${x * 9 * !!m} ${y * 9 * !!m})`);
}

// The menu's right-hand side shows the controls or the settings.
const tabs = [...menu.querySelectorAll('[data-tab]')];
function tab(name) {
  for (const t of tabs) { t.setAttribute('aria-expanded', t.dataset.tab === name); $(t.dataset.tab).hidden = t.dataset.tab !== name; }
}
for (const t of tabs) for (const kind of ['click', 'focus']) t.addEventListener(kind, () => { if (!wizard) tab(t.dataset.tab); });
tab('controls');

// Browsers only allow sound after a click or a key, and a controller button may not count as one.
for (const kind of ['pointerdown', 'keydown']) document.addEventListener(kind, () => { if (engine?.speakers && engine.speakers.ctx.state !== 'running') engine.speakers.ctx.resume(); }, true);

document.addEventListener('mousemove', (e) => {
  if (!active || document.pointerLockElement !== view) return;
  // A few browsers report one wild jump when the pointer locks.
  if (Math.abs(e.movementX) > 400 || Math.abs(e.movementY) > 400) return;
  if (thumbs && Math.abs(e.movementX) + Math.abs(e.movementY) < 6) return; // a nudged desk is not a change of mind
  device(false);
  turn += e.movementX * 0.0022 * opts.sens;
  tilt -= e.movementY * 0.0022 * opts.sens * (opts.invert ? -1 : 1);
});
document.addEventListener('mousedown', (e) => {
  if (!active) return;
  e.preventDefault();
  if (document.pointerLockElement !== view) { grab()?.catch(() => {}); return; }
  held.add(['fire', 'slap', 'aim'][e.button]);
});
document.addEventListener('mouseup', (e) => held.delete(['fire', 'slap', 'aim'][e.button]));
document.addEventListener('contextmenu', (e) => { if (active) e.preventDefault(); });
let notch = 0;
document.addEventListener('wheel', (e) => {
  if (!active || e.timeStamp - notch < 180) return;
  notch = e.timeStamp;
  choose((gun + (e.deltaY > 0 ? 1 : 2)) % 3);
}, { passive: true });
document.addEventListener('keydown', (e) => {
  if (wizard) { if (e.code === 'Escape') { e.preventDefault(); teach(true); } return; }
  if (!active) return;
  if (e.code === 'Escape') { show(over ? 'over' : 'pause'); return; }
  if (e.code in KEYS || e.code === 'Tab') e.preventDefault();
  if (KEYS[e.code]) { held.add(KEYS[e.code]); device(false); }
  if (/^Digit[123]$/.test(e.code)) choose(+e.code[5] - 1);
});
document.addEventListener('keyup', (e) => held.delete(KEYS[e.code]));
// A window without focus gets no controller input, so do not leave the player standing there.
window.addEventListener('blur', () => { held.clear(); if (active && thumbs) show(over ? 'over' : 'pause'); });
function choose(k) { gun = pick = k; }

function poll(dt) {
  const was = pads.pad, touched = pads.poll();
  if (touched) device(true);
  if (pads.pad && pads.family !== dressed && thumbs) dress();
  // Blood runs down the screen while the menu is up, and drains away when it goes.
  const want = menu.hidden ? 0 : 1;
  engine.gpu.flood += (want - engine.gpu.flood) * (1 - Math.exp(-dt * (want ? 1.1 : 5)));
  if (!menu.hidden) { ooze?.draw(); if (thumbs) glow(); }
  if (was && !pads.pad && thumbs && active) show(over ? 'over' : 'pause', 'The controller went to sleep or came unplugged. Wake it up, or carry on with a mouse and keyboard.');
  if (wizard) { lesson(); return idle(); }
  if (!active) { if (pads.pad) browse(dt); return idle(); }
  if (pads.hit('start')) { show(over ? 'over' : 'pause'); return idle(); }

  const i = idle(), on = (k) => (held.has(k) ? 1 : 0);
  i.ahead = on('w') - on('s');
  i.side = on('d') - on('a');
  for (const k of ['sprint', 'crouch', 'jump', 'fire', 'aim', 'reload', 'slap', 'toss', 'rain']) i[k] = on(k);
  if (thumbs && pads.pad) {
    const [mx, my, go] = pads.left, [lx, ly, far] = pads.right;
    i.side += mx;
    i.ahead -= my;
    for (const [b, k] of Object.entries(PAD)) if (pads.held(b)) i[k] = 1;
    // Sprint and crouch stay on until something ends them.
    if (pads.hit('ls')) { sprint = true; crouch = false; }
    if (go < 0.4 || my > -0.25 || i.aim || i.fire) sprint = false;
    if (pads.hit('b')) { crouch = !crouch; sprint = false; }
    if (i.jump) crouch = false;
    if (sprint) i.sprint = 1;
    if (crouch) i.crouch = 1;
    if (pads.hit('y') || pads.hit('right')) choose((gun + 1) % 3);
    if (pads.hit('left')) choose((gun + 2) % 3);
    // Gentle near the middle, quick at the rim, and quicker still if you hold it there.
    push = far > 0.93 && !i.aim ? Math.min(1, push + dt * 3) : 0;
    const speed = far ** 0.9 * dt * opts.stick;
    turn += lx * speed * (3.3 + 2.4 * push);
    tilt -= ly * speed * 2.3 * (opts.invert ? -1 : 1);
    i.pad = pads.family === 'sony' ? 2 : 1;
    if (opts.rumble) pads.shake(engine.game.fact(6));
  }
  engine.speakers.ambience(0.5 + 0.5 * engine.game.fact(7)); // the storm roars
  i.turn = turn;
  i.tilt = tilt;
  i.pick = pick;
  turn = tilt = 0;
  pick = 3;
  $('hush').hidden = !thumbs || engine.speakers.ctx.state === 'running';
  return i;
}

/** Moves round the menu with the d-pad or left stick. */
let wait = 0, fresh = false;
function browse(dt) {
  if (fresh && (pads.left[2] || BUTTONS.some((k) => pads.now[k]))) return; // picking a controller up is not a choice
  fresh = false;
  const [x, y, m] = pads.left, far = m > 0.6;
  const dx = pads.held('right') || (far && x > 0.7) ? 1 : pads.held('left') || (far && x < -0.7) ? -1 : 0;
  const dy = pads.held('down') || (far && y > 0.7) ? 1 : pads.held('up') || (far && y < -0.7) ? -1 : 0;
  const seen = (box) => [...box.querySelectorAll('button, a, input, select')].filter((e) => e.offsetParent);
  const nav = seen($('nav')), side = seen(menu.querySelector('.side:not([hidden])')), it = document.activeElement, off = side.includes(it), items = off ? side : nav, at = items.indexOf(it);
  if (!dx && !dy) { wait = 0; browse.again = false; }
  else if ((wait -= dt) <= 0) {
    const slide = off && dx && it.type === 'range', list = off && dx && it.tagName === 'SELECT';
    wait = slide && it.step < 1 ? 0.07 : browse.again ? 0.14 : 0.36;
    browse.again = true;
    if (slide) { it.value = +it.value + dx * +it.step * (it.step < 1 ? 2 : 1); it.dispatchEvent(new Event('input')); }
    else if (list) { it.selectedIndex = Math.min(it.options.length - 1, Math.max(0, it.selectedIndex + dx)); it.dispatchEvent(new Event('input')); }
    else if (dy) { const to = items[at < 0 ? 0 : (at + dy + items.length) % items.length]; to?.focus(); to?.scrollIntoView({ block: 'nearest' }); }
    else if (dx > 0 && !off) side[0]?.focus();
    else if (dx < 0 && off) home();
  }
  if (pads.hit('a')) { if (it?.dataset?.tab) side[0]?.focus(); else (at < 0 ? $('go') : it).click(); }
  else if (pads.hit('b') && off) home();
  else if (pads.hit('start') || (pads.hit('b') && started && !over)) $('go').click();
}
/** Back from the right-hand side to the item that opened it. */
function home() { (tabs.find((t) => t.getAttribute('aria-expanded') === 'true') ?? $('go')).focus(); }

// ---- teaching the game an unusual controller ---------------------------------------------------

const ASKS = [
  ['a', 'Press the bottom face button'], ['b', 'Press the right face button'], ['x', 'Press the left face button'], ['y', 'Press the top face button'],
  ['lb', 'Press the left bumper'], ['rb', 'Press the right bumper'], ['lt', 'Pull the left trigger'], ['rt', 'Pull the right trigger'],
  ['start', 'Press the start or menu button'], ['ls', 'Click the left stick in'], ['rs', 'Click the right stick in'],
  ['up', 'Press up on the d-pad'], ['down', 'Press down on the d-pad'], ['left', 'Press left on the d-pad'], ['right', 'Press right on the d-pad'],
  ['lx', 'Push the left stick right'], ['ly', 'Pull the left stick down'], ['rx', 'Push the right stick right'], ['ry', 'Pull the right stick down'],
];
function teach(stop) {
  wizard = stop ? null : { step: 0, wires: {}, ear: pads.listen() };
  $('teach').hidden = !wizard;
  $('controls').hidden = !!wizard;
  $('panel').inert = !!wizard;
  if (wizard) ask(); else { tab('controls'); $('map').focus(); }
}
function ask() { $('ask').textContent = ASKS[wizard.step][1]; $('count').textContent = `${wizard.step + 1} of ${ASKS.length}`; }
function next() { if (++wizard.step < ASKS.length) ask(); else { pads.teach(wizard.wires); teach(true); } }
function lesson() {
  const got = wizard.ear.next().value, k = ASKS[wizard.step][0];
  if (!got) return;
  if (!BUTTONS.includes(k) && !('axis' in got)) return; // a stick has to be a stick
  wizard.wires[k] = got;
  next();
}
$('map').addEventListener('click', () => { if (pads.pad) teach(false); });
$('skip').addEventListener('click', next);
$('stop').addEventListener('click', () => teach(true));
$('forget').addEventListener('click', () => { pads.teach(null); teach(true); });

let told = 0;
function watch(game) {
  if (!menu.hidden && !$('settings').hidden && (told = (told + 1) % 20) === 0) { // show what the engine settled on, and how it is doing
    if (opts.auto && +$('level').value !== engine.level + 1) { $('level').value = opts.level = engine.level + 1; apply(); }
    $('rate').textContent = `${Math.round(engine.fps)} frames a second`;
  }
  if (!over && started && game.phase === 'over') {
    over = true;
    // Leave the scoreboard up for a moment before the menu covers it.
    setTimeout(() => { if (over && active) show('over'); }, 6000);
  }
}
apply();
