// The front page. Where WebGPU and a real pointer are available, the hero is the game itself with
// bots playing; otherwise it is a recording, or a still for anyone who asked for less motion.
const hero = document.getElementById('hero'), still = hero.querySelector('.scene');
const calm = matchMedia('(prefers-reduced-motion: reduce)').matches, desk = matchMedia('(hover: hover) and (pointer: fine)').matches;

/** Runs `on` and `off` as the hero enters and leaves view. */
const whileSeen = (on, off) => new IntersectionObserver(([e]) => (e.isIntersecting ? on() : off())).observe(hero);

async function live() {
  const [{ Engine, idle }, { Ooze }] = await Promise.all([import('./play/engine.js'), import('./play/ooze.js')]);
  const canvas = Object.assign(document.createElement('canvas'), { className: 'scene' });
  canvas.setAttribute('aria-hidden', 'true');
  still.after(canvas);
  try {
    const engine = await Engine.boot(canvas, { base: 'play/', maxScale: 1 });
    // Let the bots fight for fifteen seconds first, so nobody arrives at a clean floor.
    for (let i = 0; i < 900; i++) engine.game.frame([1280, 720, 720, ...Object.values(idle()).slice(0, -1), 1 / 60, 0]);
    engine.device.lost.then(() => { engine.stop(); canvas.remove(); title.drain(); document.getElementById('live').hidden = true; });
    const title = new Ooze(engine.device, hero.querySelector('h1'), { pour: 0.6 }), bleed = () => { title.draw(); engine.gpu.flood += (0.8 - engine.gpu.flood) * 0.01; };
    let running = false;
    whileSeen(() => { if (!running) { running = true; engine.run(undefined, bleed); } }, () => { running = false; engine.stop(); });
    canvas.classList.add('on');
    document.getElementById('live').hidden = false;
  } catch (e) {
    canvas.remove();
    throw e;
  }
}

function recording() {
  const video = Object.assign(document.createElement('video'), { className: 'scene', src: 'assets/ward.mp4', muted: true, loop: true, playsInline: true });
  video.setAttribute('aria-hidden', 'true');
  video.addEventListener('playing', () => video.classList.add('on'), { once: true });
  still.after(video);
  whileSeen(() => video.play().catch(() => {}), () => video.pause());
}

if (!calm && !navigator.connection?.saveData) {
  if (navigator.gpu && desk) live().catch(recording);
  else recording();
}

// 1, 2 and 3 pick a gun here too, while the guns are on screen.
let armed = false;
new IntersectionObserver(([e]) => { armed = e.isIntersecting; }, { threshold: 0.3 }).observe(document.querySelector('.guns'));
addEventListener('keydown', (e) => {
  if (armed && '123'.includes(e.key) && !e.metaKey && !e.ctrlKey && !e.altKey) document.getElementById(`g${e.key}`).checked = true;
});
