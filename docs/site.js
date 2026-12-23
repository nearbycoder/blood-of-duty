// The front page. With WebGPU, a mouse and a reasonably wide window it is made of the game itself:
// one canvas behind the page, a different scene for each section, and most of it can be shot.
// Everyone else gets the same words over a recording, or a still if they asked for less motion.
const $ = (id) => document.getElementById(id), root = document.documentElement;
const calm = matchMedia('(prefers-reduced-motion: reduce)').matches, desk = matchMedia('(hover: hover) and (pointer: fine) and (min-width: 900px)').matches;
const hero = $('hero'), still = hero.querySelector('.scene');

function recording() {
  const video = Object.assign(document.createElement('video'), { className: 'scene', src: 'assets/ward.mp4', muted: true, loop: true, playsInline: true });
  video.setAttribute('aria-hidden', 'true');
  video.addEventListener('playing', () => video.classList.add('on'), { once: true });
  still.after(video);
  new IntersectionObserver(([e]) => (e.isIntersecting ? video.play().catch(() => {}) : video.pause())).observe(hero);
}

if (!calm && !navigator.connection?.saveData) {
  if (navigator.gpu && desk) {
    root.classList.add('alive');
    import('./show/show.js').then((m) => m.open()).catch((e) => { console.warn('Showing the still page:', e); root.classList.remove('alive', 'ready'); recording(); });
  } else recording();
}

// 1, 2 and 3 pick a gun here too, while the guns are on screen.
let armed = false;
new IntersectionObserver(([e]) => { armed = e.isIntersecting; }, { threshold: 0.2 }).observe(document.querySelector('.guns'));
addEventListener('keydown', (e) => {
  if (!armed || !'123'.includes(e.key) || e.metaKey || e.ctrlKey || e.altKey) return;
  const radio = $(`g${e.key}`);
  radio.checked = true;
  radio.dispatchEvent(new Event('change', { bubbles: true }));
});
