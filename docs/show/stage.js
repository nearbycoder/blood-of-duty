// The live scenes behind the front page: real copies of the game with the camera taken away from
// them, and recordings of a few seconds that can be played at any speed, in either direction.
import { Engine, Game, MESHES, PLANE, SHOW, idle } from '../play/engine.js';

const STILL = Object.values(idle()).slice(0, -1), GAMES = 'play/';
export const mix = (a, b, k) => a + (b - a) * k, clamp = (x, a = 0, b = 1) => Math.min(b, Math.max(a, x));
export const ease = (k) => k * k * (3 - 2 * k), span = (x, a, b) => clamp((x - a) / (b - a));
/** The short way round from one angle to another. */
export const wrap = (a) => Math.atan2(Math.sin(a), Math.cos(a));

/** A camera, `[x, y, z, yaw, pitch, fov]`, as the axes the shaders use. Yaw 0 looks down -z. */
export function axes([, , , yaw, pitch]) {
  const cp = Math.cos(pitch), f = [Math.sin(yaw) * cp, Math.sin(pitch), -Math.cos(yaw) * cp], r = [Math.cos(yaw), 0, Math.sin(yaw)];
  return { f, r, u: [r[1] * f[2] - r[2] * f[1], r[2] * f[0] - r[0] * f[2], r[0] * f[1] - r[1] * f[0]] };
}
/** The point `x` right, `y` up and `z` ahead of a camera. */
export function from(cam, x, y, z) { const { r, u, f } = axes(cam); return [0, 1, 2].map((i) => cam[i] + r[i] * x + u[i] * y + f[i] * z); }
/** The yaw and pitch that look from `a` to `b`. */
export function toward(a, b) { const d = [b[0] - a[0], b[1] - a[1], b[2] - a[2]]; return [Math.atan2(d[0], -d[2]), Math.atan2(d[1], Math.hypot(d[0], d[2]))]; }

/** A few seconds of game, kept whole. Reads like a game, so the renderer cannot tell the difference. */
export class Take {
  constructor(game) {
    this.frames = [];
    this.fixed = Array.from({ length: MESHES }, (_, k) => game.show(SHOW.fixed, k));
    this.props = this.fixed.map((n, k) => game.read(k).slice(0, n)); // the map, which never moves
    this.now = 0;
  }
  keep(game) {
    const f = {};
    for (let k = 0; k < MESHES; k++) f[k] = game.read(k).slice(this.fixed[k]);
    for (const k of [PLANE.men, PLANE.decals, PLANE.uniforms, PLANE.puffs, PLANE.cues]) f[k] = game.read(k).slice();
    this.frames.push(f);
  }
  /** Moves to `k`, from 0 to 1, seen from `cam`. */
  at(k, cam, [w, h, px]) {
    this.now = Math.round(clamp(k) * (this.frames.length - 1));
    const u = this.frames[this.now][PLANE.uniforms], { r, u: up, f } = axes(cam), tan = Math.tan(cam[5] / 2);
    u.set([cam[0], cam[1], cam[2]]); u.set([...r, tan * w / h, ...up, tan, ...f], 4); u.set([px * w / h, px], 20); u.set([w, h], 58);
  }
  read(plane) {
    const f = this.frames[this.now];
    if (plane === PLANE.hud) return new Float32Array(0);
    if (plane >= MESHES) return f[plane];
    const n = this.fixed[plane], all = n + f[plane].length;
    if (this.props[plane].length < all) { const big = new Float32Array(Math.ceil(all * 1.5)); big.set(this.props[plane].subarray(0, n)); this.props[plane] = big; }
    this.props[plane].set(f[plane], n);
    return this.props[plane].subarray(0, all);
  }
}

const breathe = () => new Promise((go) => setTimeout(go));

export class Stage {
  static async open(canvas) {
    const engine = await Engine.boot(canvas, { base: GAMES, maxScale: 1, seed: 11 });
    return new Stage(canvas, engine);
  }
  constructor(canvas, engine) {
    Object.assign(this, { canvas, engine, gpu: engine.gpu, device: engine.device, arena: engine.game, size: [1280, 720, 720] });
    this.cam = [0, 3, 18, 0, 0, 1];
  }
  async another(seed) {
    const game = await Game.load(`${GAMES}game.wasm`, seed);
    game.show(SHOW.clear);
    return game;
  }
  /** Moves a game on by `dt` seconds and draws it from `cam`. */
  play(game, dt, cam) {
    this.size = this.engine.fit();
    this.cam = cam;
    game.photo(...cam);
    game.frame([...this.size, ...STILL, dt, 0]);
    this.engine.speakers?.play(game.read(PLANE.cues));
    this.gpu.draw(game);
  }
  /** Moves a game on without showing it. */
  tick(game, dt) { game.frame([...this.size, ...STILL, dt, 0]); }
  replay(take, k, cam) {
    this.size = this.engine.fit();
    this.cam = cam;
    const was = take.now;
    take.at(k, cam, this.size);
    if (take.now > was) this.engine.speakers?.play(take.read(PLANE.cues));
    this.gpu.draw(take);
  }
  /** The way a point in the window looks, from the last camera. */
  ray(x, y) {
    const { r, u, f } = axes(this.cam), tan = Math.tan(this.cam[5] / 2), a = (x / innerWidth * 2 - 1) * tan * innerWidth / innerHeight, b = (1 - y / innerHeight * 2) * tan;
    const d = [0, 1, 2].map((i) => f[i] + r[i] * a + u[i] * b), l = Math.hypot(...d);
    return d.map((v) => v / l);
  }
  /** What is under a point in the window: how far, the place, and whether it is a soldier. */
  probe(game, x, y) {
    const d = this.ray(x, y), t = game.show(SHOW.probe, this.cam[0], this.cam[1], this.cam[2], ...d), far = Math.abs(t);
    return { man: t < 0, far, at: d.map((v, i) => this.cam[i] + v * far) };
  }
  /** Fires weapon `arm` from a point beside the camera so that it lands where the visitor pointed. */
  shoot(game, arm, x, y, muzzle = from(this.cam, 0.16, -0.14, 0.5)) {
    const hit = this.probe(game, x, y), d = hit.at.map((v, i) => v - muzzle[i]);
    game.show(SHOW.shoot, arm, ...muzzle, ...d);
    return hit;
  }
  /** Records `n` frames. `act(k)` runs before each, and a pause now and then keeps the page moving. */
  async record(seed, cam, n, dt, setup, act = () => {}) {
    const game = await this.another(seed);
    setup(game);
    game.photo(...cam);
    for (let k = 0; k < 30; k++) this.tick(game, 1 / 60);
    const take = new Take(game);
    for (let k = 0; k < n; k++) {
      act(game, k);
      this.tick(game, dt);
      take.keep(game);
      if (k % 6 === 5) await breathe();
    }
    return take;
  }
}
