// The deaths the front page plays back: who stands where, what hits them and where to watch from.
import { SHOW } from '../play/engine.js';
import { mix, toward } from './stage.js';

const SPOT = [11.6, 0, -3.6], FRAMES = 96;
/** Across the frame, as seen from the sunny side. */
const ACROSS = [0.62, 0, -0.78];
const past = (k, y = 0) => [SPOT[0] + ACROSS[0] * k, y, SPOT[2] + ACROSS[2] * k];
const one = past(-0.72), two = past(0.72);

export const TAKES = {
  // One finger bone, at eye height.
  head: { seed: 4, step: 1 / 120, setup: (g) => g.show(SHOW.post, 0, ...SPOT, 2.35, 0, 0, 20, -1, 0), act: (g, k) => { if (k === 6) g.show(SHOW.shoot, 0, ...past(-9, 1.66), ...ACROSS); } },
  // A heart, at the chest.
  limbs: { seed: 3, step: 1 / 90, setup: (g) => g.show(SHOW.post, 0, ...SPOT, 2.2, 0, 1, 100, -1, 0), act: (g, k) => { if (k === 1) g.show(SHOW.shoot, 2, ...past(-5, 1.25), ACROSS[0], -0.03, ACROSS[2]); } },
  // Nine eyeballs, across the middle.
  split: { seed: 4, step: 1 / 110, setup: (g) => g.show(SHOW.post, 0, ...SPOT, 2.35, 0, 0, 12, -1, 0), act: (g, k) => { if (k === 4) g.show(SHOW.shoot, 1, ...past(-6, 1.02), ...ACROSS); } },
  // A bag to the face, as in the code beside it.
  slap: { seed: 4, step: 1 / 90, setup: (g) => { g.show(SHOW.post, 5, ...one, ...toward(one, two), 0, 100, -1, 0); g.show(SHOW.post, 0, ...two, ...toward(two, one), 0, 60, -1, 0); }, act: (g, k) => { if (k === 14 || k === 22) g.show(SHOW.post, 5, ...one, ...toward(one, two), 0, 100, -1, +(k === 14)); } },
};

/** Where the camera is `k` of the way through: a slow swing round, following the body. `side` pushes the subject across the frame. */
export function angle(kind, k, side = 0) {
  const [a0, a1, r0, r1, h0, h1, y0, y1, drift] = { head: [0.40, 1.15, 2.3, 2.4, 1.72, 1.45, 1.45, 0.75, 0.9], limbs: [1.35, 0.45, 3.4, 3.0, 1.0, 1.7, 1.15, 0.9, 0.3], split: [0.35, 1.10, 2.8, 2.7, 1.4, 1.15, 1.1, 0.75, 0.9], slap: [0.95, 0.50, 3.2, 2.6, 1.5, 1.6, 1.25, 1.1, 0.7] }[kind];
  const a = mix(a0, a1, k), r = mix(r0, r1, k), at = past(drift * k * k, mix(y0, y1, k)), eye = [at[0] + Math.sin(a) * r, mix(h0, h1, k), at[2] + Math.cos(a) * r], [yaw, pitch] = toward(eye, at);
  return [...eye, yaw - side, pitch, 0.95];
}
export function film(stage, kind, seed = TAKES[kind].seed) {
  const { setup, act, step } = TAKES[kind];
  return stage.record(seed, angle(kind, 0.5), FRAMES, step, setup, act);
}
