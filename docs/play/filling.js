// The loading screen: five bags on a blood main, one for each part of the game that has to load.
// It has its own small shader and its own device, so it is up and moving while the big ones compile.
import { Ooze } from './ooze.js';
import { Curtain } from '../show/curtain.js';

const BAGS = 5, SPLATS = 12, FULL = 450, GAP = 1.25;
const STAGES = [
  ['O\u2212', 'Game', 'Drawing off the game'], ['A+', 'Shaders', 'Typing the shaders'], ['B\u2212', 'Pipelines', 'Tapping the graphics card'],
  ['AB+', 'Materials', 'Staining the walls'], ['O+', 'First frame', 'Checking for a pulse'],
];

const code = /* wgsl */`
struct U { size: vec4f, now: vec4f, cam: vec4f, bags: array<vec4f, ${BAGS}>, more: array<vec4f, ${BAGS}>, splats: array<vec4f, ${SPLATS}> }
// size: width over height, one pixel, time, how full everything is. now: lamp, burst, fringe, seed. cam: x, distance, half height, spare.
// bags: level, swing, tilt of the blood, how fast it is pouring. more: swell, twist, when the last drip fell, spare. splats: x, y, radius, age.
@group(0) @binding(0) var<uniform> u: U;
@group(0) @binding(1) var print: texture_2d<f32>;
@group(0) @binding(2) var lin: sampler;
struct V { @builtin(position) pos: vec4f, @location(0) uv: vec2f }
@vertex fn vs(@builtin(vertex_index) i: u32) -> V { let p = vec2f(f32((i << 1u) & 2u), f32(i & 2u)); return V(vec4f(p * 2. - 1., 0., 1.), vec2f(p.x, 1. - p.y)); }
fn h11(x: f32) -> f32 { return fract(sin(x * 127.1 + 3.7) * 43758.5453); }
fn h21(q: vec2f) -> f32 { var p = fract(q * vec2f(123.34, 456.21)); p += dot(p, p + 45.32); return fract(p.x * p.y); }
fn noise(x: vec2f) -> f32 { let i = floor(x); var f = fract(x); f = f * f * (3. - 2. * f); return mix(mix(h21(i), h21(i + vec2f(1., 0.)), f.x), mix(h21(i + vec2f(0., 1.)), h21(i + vec2f(1., 1.)), f.x), f.y); }
fn fbm(p: vec2f) -> f32 { return noise(p) * .55 + noise(p * 2.1 + 7.) * .28 + noise(p * 4.3 + 3.) * .17; }
fn smin(a: f32, b: f32, k: f32) -> f32 { let h = max(k - abs(a - b), 0.) / k; return min(a, b) - h * h * k * .25; }
fn rbox(p: vec2f, b: vec2f, r: f32) -> f32 { let q = abs(p) - b + r; return length(max(q, vec2f(0.))) + min(max(q.x, q.y), 0.) - r; }
fn rod(p: vec3f, a: f32, b: f32, r: f32) -> f32 { return length(vec3f(p.x, p.y - clamp(p.y, a, b), p.z)) - r; }

const HOOK = 1.36; const FLOOR = -1.42; const WALL = -2.4; const W = .40; const H = .56; const DROP = -1.0;
fn home(i: i32) -> vec3f { let k = f32(i - 2); return vec3f(k * ${GAP}, HOOK, -.13 * k * k); }
fn level(i: i32) -> f32 { return -H + .05 + u.bags[i].x * (2. * H - .24); }
/// How far the front of the bag stands out at a point on its face.
fn belly(q: vec2f, i: i32) -> f32 {
  let b = u.bags[i]; let rim = saturate(-rbox(q, vec2f(W, H), .11) / .30); let pillow = sqrt(1. - (1. - rim) * (1. - rim)); let l = level(i);
  let c = vec2f(atan2(q.x, q.y + .05), length(q)); let slack = (noise(vec2f(c.x * 7. + f32(i) * 5., c.y * 2.2)) - .5) * .034 * smoothstep(.20, .52, c.y) + (noise(vec2f(q.x * 9. + q.y * 3., q.y * 3. + f32(i) * 9.)) - .5) * .024;
  let held = smoothstep(l + .24, l - .26, q.y); return ((.052 + .03 * b.x + .125 * held * (.35 + .65 * b.x)) * (1. + u.more[i].x) + slack * (1. - .72 * b.x)) * pillow;
}
struct Hit { d: f32, id: f32 }
fn near(a: Hit, d: f32, id: f32) -> Hit { if (d < a.d) { return Hit(d, id); } return a; }
fn pick(x: f32) -> i32 { return clamp(i32(round(x / ${GAP})) + 2, 0, ${BAGS - 1}); }
fn local(p: vec3f, i: i32) -> vec3f {
  let a = u.bags[i].y; let t = u.more[i].y; var q = p - home(i); q = vec3f(cos(a) * q.x + sin(a) * q.y, -sin(a) * q.x + cos(a) * q.y, q.z);
  return vec3f(cos(t) * q.x - sin(t) * q.z, q.y, sin(t) * q.x + cos(t) * q.z);
}
fn world(v: vec3f, i: i32) -> vec3f {
  let a = u.bags[i].y; let t = u.more[i].y; let q = vec3f(cos(t) * v.x + sin(t) * v.z, v.y, -sin(t) * v.x + cos(t) * v.z);
  return vec3f(cos(a) * q.x - sin(a) * q.y, sin(a) * q.x + cos(a) * q.y, q.z);
}
fn map(p: vec3f) -> Hit {
  let i = pick(p.x); let o = home(i); let q = local(p, i); let c = q - vec3f(0., DROP, 0.);
  // The main itself bends back with the row, and has a collar over every bag.
  let k = p.x / ${GAP}; let m = vec3f(p.x, p.y - HOOK - .06, p.z + .13 * k * k); let collar = max(length(m.yz) - .088, abs(p.x - o.x) - .075);
  var h = Hit(min(min(length(m.yz) - .062, collar), max(length(m.yz) - .102, abs(abs(p.x - o.x) - .062) - .012)), 3.);
  let e = rbox(c.xy, vec2f(W, H), .11); let fat = max((abs(c.z) - belly(c.xy, i)) * .75, e);
  let slot = rbox(c.xy - vec2f(0., H + .012), vec2f(.085, .014), .012);
  let seam = max(max(abs(c.z) - .009 - .002 * sin(c.y * 190.) * step(-.03, e), rbox(c.xy - vec2f(0., .012), vec2f(W + .035, H + .045), .10)), -slot);
  h = near(h, smin(fat, seam, .018), 1.);
  let ports = min(rod(vec3f(abs(c.x) - .11, c.yz), -H - .13, -H, .027), max(rod(vec3f(abs(c.x) - .11, c.yz), -H - .16, -H - .10, .038), -(c.y + H + .17)));
  h = near(h, ports, 4.); h = near(h, rod(c, H - .04, H + .07, .036), 4.);
  h = near(h, rod(q, DROP + H + .05, .0, .021), 2.);
  let clamp_ = length(max(abs(q - vec3f(0., -.20, .008)) - vec3f(.034, .060, .030), vec3f(0.))) - .010; h = near(h, min(clamp_, max(length(q.yz - vec2f(-.185 - .025 * u.bags[i].w, .040)) - .030, abs(q.x) - .018)), 4.);
  // One drop at a time lets go of the left-hand port.
  let age = u.more[i].z; let from_ = o + world(vec3f(-.11, DROP - H - .18, 0.), i); let hang = saturate(age * 1.4 + 1.); let fall = max(age, 0.); let y = from_.y - 4.9 * fall * fall;
  if (y > FLOOR) { let v = p - vec3f(from_.x, y, from_.z); h = near(h, (length(vec3f(v.x, v.y * mix(.85, .55, saturate(fall * 4.)) - max(v.y, 0.) * .25, v.z)) - .024 * hang) * .7, 5.); }
  return h;
}
fn facing(p: vec3f) -> vec3f { let e = vec2f(1., -1.) * .0016; return normalize(e.xyy * map(p + e.xyy).d + e.yyx * map(p + e.yyx).d + e.yxy * map(p + e.yxy).d + e.xxx * map(p + e.xxx).d); }

/// What shiny things see: a long tube overhead, a lit doorway to the left, and red from the floor.
fn room(r: vec3f) -> vec3f {
  let k = u.now.x; var c = mix(vec3f(.040, .010, .009), vec3f(.030, .034, .033), smoothstep(-.4, .5, r.y));
  if (r.y > .02) { let q = r.xz / r.y; c += vec3f(1., .97, .88) * 5.2 * k * smoothstep(.30, .16, abs(q.y - .85)) * smoothstep(3.4, 2.6, abs(q.x)); }
  if (r.x < -.05) { let q = r.yz / -r.x; c += vec3f(.62, .80, .78) * 1.5 * k * smoothstep(.62, .48, abs(q.x - .05)) * smoothstep(.26, .16, abs(q.y - .75)); }
  if (r.x > .05) { let q = r.yz / r.x; c += vec3f(1., .10, .06) * 1.1 * smoothstep(.55, .30, abs(q.x - .1)) * smoothstep(.36, .16, abs(q.y - .35)); }
  return c;
}
/// The tiled wall behind, soft because the bags are what is in focus.
fn wall(p: vec2f) -> vec3f {
  let g = abs(fract(p * vec2f(2.6, 2.6)) - .5); let grout = smoothstep(.455, .49, max(g.x, g.y)); let id = floor(p * 2.6); let grime = fbm(p * 1.3 + 4.);
  var c = vec3f(.30, .325, .29) * (.72 + .34 * h21(id + 3.)) * mix(.38, 1., smoothstep(.25, .62, grime)); c = mix(c, vec3f(.05, .04, .035), grout * .75);
  let run = noise(vec2f(p.x * 5., p.y * .35)) * .6 + noise(vec2f(p.x * 15., p.y * .7 + 5.)) * .4; let old = smoothstep(.55, .72, run + .18 * smoothstep(1.4, -1.2, p.y) - .06); c = mix(c, vec3f(.105, .008, .007), old * .92);
  let hand = smoothstep(.10, -.02, length((p - vec2f(1.9, -.15)) * vec2f(1., .8)) - .30 * noise(p * 5.)); c = mix(c, vec3f(.12, .006, .006), hand * .8);
  let pool = exp(-dot((p - vec2f(0., 1.35)) * vec2f(.34, .72), (p - vec2f(0., 1.35)) * vec2f(.34, .72))); return c * (.05 + 1.25 * pool * u.now.x) * smoothstep(FLOOR - .4, FLOOR + .9, p.y);
}
fn behind(o: vec3f, r: vec3f) -> vec3f {
  if (r.z > -.05) { return room(r) * .5; }
  let p = o + r * ((WALL - o.z) / r.z); if (p.y < FLOOR) { return vec3f(.02, .004, .004); } return wall(p.xy);
}

const SUN = vec3f(-.36, .80, .48);
fn bag(p: vec3f, r: vec3f, n: vec3f) -> vec3f {
  let i = pick(p.x); let b = u.bags[i]; let t = u.size.z; let q = local(p, i) - vec3f(0., DROP, 0.); let rl = local(r + home(i), i); let front = step(0., q.z); let f = f32(i);
  let body = belly(q.xy, i); let deep = max(2. * body, .004); let yb = q.y + rl.y / max(abs(rl.z), .25) * deep; let xb = q.x + rl.x / max(abs(rl.z), .25) * deep;
  let e = rbox(q.xy, vec2f(W, H), .11); let inside = smoothstep(.004, -.012, e);
  let chop = b.w * (.010 * sin(q.x * 31. + t * 13.) + .007 * sin(q.x * 57. - t * 19.)) * exp(-abs(q.x) * 5.); let l = level(i) + b.z * q.x + chop; let lb = level(i) + b.z * xb - chop;
  let wet = smoothstep(-.003, .003, l - q.y) * step(.004, b.x); let wetb = smoothstep(-.003, .003, lb - yb) * step(.004, b.x); let lit = saturate(dot(n, normalize(SUN)));
  // Empty: clear vinyl, streaked where the blood has been.
  let far = behind(p, normalize(r + n * -.10)); let film = smoothstep(.42, .78, noise(vec2f(q.x * 15. + f * 7., q.y * 1.7)) * .7 + noise(vec2f(q.x * 41., q.y * 4. + f)) * .3) * smoothstep(.0, .05, b.x) * smoothstep(H, l, q.y);
  var c = far * vec3f(.80, .82, .79) + vec3f(.050, .053, .049) * (.35 + lit) * u.now.x; c = mix(c, c * vec3f(.85, .07, .05) + vec3f(.10, .003, .002) * u.now.x, film * .88);
  // The stream from the main, breaking up as it falls.
  let sway = .011 * sin(q.y * 11. - t * 7.) + .006 * sin(q.y * 29. + t * 11.) + b.y * (H - q.y) * -.8; let thick = (.012 + .008 * noise(vec2f(q.y * 9. + t * 6., f))) * smoothstep(0., .3, b.w); let sx = q.x - sway; let st = smoothstep(thick, thick * .6, abs(sx)) * step(.02, b.w) * step(l, q.y);
  let sn = clamp(sx / max(thick, .001), -1., 1.); c = mix(c, vec3f(.42, .010, .008) * (.45 + .8 * u.now.x * (1. - sn * sn)) + vec3f(.9) * u.now.x * smoothstep(.28, .0, abs(sn + .42)) * .55, st);
  // Full: thin blood glows and thick blood does not, and slow clouds turn over in it.
  let cloud = fbm(vec2f(q.x * 5. + .6 * sin(q.y * 4. + t * .5 + f), q.y * 4. - t * .22 + f * 3.)); let through = exp(-deep * vec3f(5.5, 58., 66.)); var blood = vec3f(.150, .0034, .0036) * (.16 + 1.05 * lit) * mix(.35, 1.5, smoothstep(.25, .75, cloud)) * (.25 + .85 * u.now.x) + through * vec3f(1.05, .60, .50) * .42 * (.2 + u.now.x);
  blood *= mix(.42, 1.15, smoothstep(-H, l, q.y)); // darker the deeper it goes
  blood += vec3f(.10, .002, .002) * u.now.x * smoothstep(-.12, .0, e) * smoothstep(-.3, -H, q.y); // light comes up through the bottom edge
  for (var k = 0; k < 2; k++) { // bubbles on the way up
    let s = mix(17., 30., f32(k)); let g = vec2f(q.x * s + f * 3. + .25 * sin(q.y * 20. + f32(k)), q.y * s - t * mix(5., 8., f32(k))); let id = floor(g); let h = h21(id + f32(k) * 17.); let o = fract(g) - .5 - (vec2f(h21(id + 5.), h21(id + 9.)) - .5) * .5; let a = (.10 + .20 * h) * step(.80 - .22 * b.w, h) * step(.02, b.w + .15 * step(.95, h));
    let v = length(o); blood += vec3f(.30, .040, .030) * u.now.x * (smoothstep(.07, .0, abs(v - a)) * .55 + smoothstep(a * .5, 0., length(o + a * .4)) * .8) * step(.02, a) * (.4 + b.w);
  }
  let top = vec3f(.30, .011, .009) * (.25 + .95 * u.now.x) * (.75 + .5 * noise(vec2f(xb * 30., t * 2.)));
  c = mix(c, mix(top, blood, wetb), wet * inside); c = mix(c, top * 1.15, wetb * (1. - wet) * inside);
  let foam = smoothstep(.030 + .02 * b.w, 0., abs(q.y - l - .004)) * step(.004, b.x) * inside; let fz = noise(vec2f(q.x * 95. + f, q.y * 95. - t * .6)); c = mix(c, vec3f(.50, .070, .055) * (.3 + u.now.x) * (.6 + .5 * fz), foam * smoothstep(.45 - .25 * b.w, .75, fz) * .85); c += vec3f(.30, .035, .025) * u.now.x * smoothstep(.007, .0, abs(q.y - l)) * step(.004, b.x) * inside;
  // Printed on the vinyl: the label, and how many millilitres.
  if (front > .5) {
    let m = vec2f(q.x / (2. * W) + .5, .5 - q.y / (2. * H)); let ink = textureSampleLevel(print, lin, vec2f((clamp(m.x, .004, .996) + f) / ${BAGS}., m.y), 0.); let hold = step(0., m.x) * step(m.x, 1.) * step(0., m.y) * step(m.y, 1.);
    let mess = smoothstep(.60, .66, fbm(q.xy * 7. + f * 11.) + .16 * noise(q.xy * 40.) - .02); let paper = mix(ink.rgb, ink.rgb * vec3f(.42, .018, .014), mess); c = mix(c, paper / max(ink.a, .01) * (.10 + .80 * lit) * (.12 + u.now.x) * .95, ink.a * hold);
  }
  c = mix(c, vec3f(.20, .205, .19) * (.2 + lit) * u.now.x * .8 + far * .35, smoothstep(-.006, .008, e) * .8); // the welded edge
  let fres = .045 + .955 * pow(1. - saturate(dot(n, -r)), 5.); return c + room(reflect(r, n)) * min(fres * 1.5, .75);
}
fn shade(p: vec3f, r: vec3f, id: f32) -> vec3f {
  let n = facing(p); if (id < 1.5) { return bag(p, r, n); }
  let lit = saturate(dot(n, normalize(SUN))); let i = pick(p.x); let mir = room(reflect(r, n)); let fres = .05 + .95 * pow(1. - saturate(dot(n, -r)), 5.); let k = u.now.x;
  if (id < 2.5) { // tube, with blood going down it
    let q = local(p, i); let w = u.bags[i].w; let slug = max(smoothstep(.30, .55, noise(vec2f(q.y * 7. + u.size.z * 6., f32(i)))) * w, .75 * w); return mix(behind(p, r) * .7 + .05 * k, vec3f(.40, .009, .008) * (.25 + lit) * (.2 + k), .25 + .75 * slug) + mir * (fres + .08);
  }
  if (id < 3.5) { // the main: steel, going rusty, and leaking at the collars
    let a = noise(vec2f(p.x * 3., p.y * 9.)); let rust = smoothstep(.50, .72, fbm(vec2f(p.x * 5., p.y * 13. + p.z * 9.)) + .12 * a); let leak = smoothstep(.56, .62, noise(vec2f(p.x * 21., 2.)) + .35 * smoothstep(.16, .05, abs(p.x - home(i).x)) - .25 * smoothstep(HOOK + .02, HOOK + .13, p.y));
    var c = mir * mix(vec3f(.55, .56, .56), vec3f(.03, .015, .01), rust) + mix(vec3f(.05), vec3f(.16, .055, .022), rust) * (.12 + lit) * k; c = mix(c, vec3f(.22, .006, .006) * (.2 + lit) * (.2 + k) + mir * .10, leak); return c;
  }
  if (id < 4.5) { let q = local(p, i); let port = step(q.y, DROP - H + .02); return mix(vec3f(.50, .49, .43), vec3f(.32, .010, .009), port * .9) * (.10 + .75 * lit) * (.1 + k) + mir * (fres + .03); }
  return vec3f(.42, .009, .008) * (.3 + lit) * (.2 + k) + mir * (fres + .10);
}

/// Rings on the floor under each leak.
fn rings(p: vec2f) -> vec2f {
  var g = vec2f(0.); for (var i = 0; i < ${BAGS}; i++) { let o = home(i) + world(vec3f(-.11, DROP - H - .18, 0.), i); let since = u.more[i].z - sqrt(max(o.y - FLOOR, 0.) / 4.9); if (since < 0. || since > 1.6) { continue; } let v = p - o.xz; let d = length(v); let x = d - since * .62; g += v / max(d, .01) * sin(x * 58.) * exp(-x * x * 160.) * exp(-since * 2.6) * .5; }
  return g;
}
fn scene(uv: vec2f) -> vec3f {
  var o = vec3f(u.cam.x, .10, u.cam.y); let f = vec2f((uv.x - .5) * 2. * u.size.x, (.5 - uv.y) * 2.) * u.cam.z; var r = normalize(vec3f(f.x - u.cam.x * .03, f.y - .035, -1.)); var gain = vec3f(1.); var sum = vec3f(0.);
  for (var b = 0; b < 2; b++) {
    // Everything solid is inside this slab.
    var near_ = (.42 - o.z) / r.z; var far = (-1.05 - o.z) / r.z; if (near_ > far) { let s = near_; near_ = far; far = s; } var t = max(near_, 0.); var id = 0.;
    if (r.y > .0) { far = min(far, (HOOK + .25 - o.y) / r.y); } var ground = 1e4; if (r.y < 0.) { ground = (FLOOR - o.y) / r.y; far = min(far, ground); }
    for (var k = 0; k < 76 && t < far; k++) { let h = map(o + r * t); if (h.d < .0012) { id = h.id; break; } t += min(h.d * .86, .22); }
    if (id > .5) { sum += gain * shade(o + r * t, r, id); return sum; }
    let back = (WALL - o.z) / r.z; if (ground > back && r.z < 0.) { return sum + gain * behind(o, r); }
    if (r.y >= 0.) { return sum + gain * room(r) * .4; }
    if (b == 1) { return sum; }
    // Wet floor. The pool spreads as the bags fill.
    let p = o + r * ground; let tile = abs(fract(p.xz * 1.35 + .2) - .5); let grout = smoothstep(.47, .495, max(tile.x, tile.y)); let edge = fbm(p.xz * 1.15 + 9.) - length((p.xz - vec2f(0., -.1)) * vec2f(.17, .30)) + .06 + .34 * u.size.w; let pool = smoothstep(.20, .225, edge); let lip = smoothstep(.20, .23, edge) * smoothstep(.29, .24, edge);
    let w = rings(p.xz) * (.25 + .75 * pool) + (vec2f(noise(p.xz * 6. + u.size.z * .3), noise(p.xz * 6. + 9. - u.size.z * .3)) - .5) * .035 + (vec2f(noise(p.xz * 40.), noise(p.xz * 40. + 9.)) - .5) * .10 * (1. - pool) - vec2f(0., .30) * lip; let n = normalize(vec3f(w.x, 1., w.y)); let glow = exp(-dot(p.xz * vec2f(.30, .42), p.xz * vec2f(.30, .42))) * u.now.x;
    let dry = vec3f(.135, .14, .13) * (.5 + .6 * fbm(p.xz * 3.)) * (1. - .75 * grout); let c = mix(dry, vec3f(.155, .0045, .0045), pool); sum += c * (.05 + .62 * glow); let fr = mix(.035, .06, pool) + .94 * pow(1. - saturate(dot(n, -r)), 5.); gain = vec3f(fr * mix(1.15, 1.7, pool)); o = p + vec3f(0., .002, 0.); r = normalize(reflect(r, n)); r.y = abs(r.y);
  }
  return sum;
}

// ---- on the glass ------------------------------------------------------------------------------
/// How deep the blood on the screen is: a fringe running down from the top, and whatever has hit it.
fn glass(p: vec2f) -> f32 {
  let k = u.now.z; var d = k * .11 - .035 + .045 * noise(vec2f(p.x * 3.1, 2.)) + .020 * noise(vec2f(p.x * 9., 6.)) - p.y;
  for (var l = 0; l < 2; l++) {
    let w = mix(.118, .053, f32(l)); let c = floor(p.x / w);
    for (var j = -1; j < 2; j++) {
      let id = c + f32(j) + f32(l) * 71.; let h = h11(id); if (h < .22) { continue; } let slow = .5 + .5 * sin(u.size.z * (.16 + .2 * h11(id + 3.)) + h * 40.); let x = (c + f32(j) + .5 + (h11(id + 5.) - .5) * .6) * w + .003 * sin(p.y * 24. + id); let tip = k * (.05 + (.10 + .32 * h * h * h) * mix(.72, 1., slow)) * mix(1.1, .7, f32(l)); let r = w * (.045 + .075 * h11(id + 9.));
      let q = r * (.52 + .55 * smoothstep(tip - .05, tip, p.y)); let e = q - length(vec2f(p.x - x, p.y - min(p.y, tip))); let m = max(.022 - abs(d - e), 0.) / .022; d = max(d, e) + m * m * .0055;
    }
  }
  for (var i = 0; i < ${SPLATS}; i++) {
    let s = u.splats[i]; if (s.z <= 0.) { continue; } let v = p - s.xy; let far = length(v); if (far > s.z * 3.6 && (abs(v.x) > s.z || v.y < 0.)) { continue; }
    let way = v / max(far, 1e-4); let seed = f32(i) * 7.3 + floor(s.x * 90.); let grow = 1. - exp(-s.w * 26.); let spine = noise(way * 2.1 + seed); let hair = noise(way * 5.5 + seed * 2.); let long = pow(hair, 7.); var e = s.z * grow * (.34 + .50 * spine) - far; let tip = s.z * grow * (.5 + 2.1 * long); let arm = s.z * (.035 + .16 * long) * smoothstep(tip, tip * .55, far) * step(.18, long) + (min(tip - far, 0.)); let am = max(s.z * .12 - abs(e - arm), 0.) / (s.z * .12); e = max(e, arm) + am * am * s.z * .03;
    e += (noise(v / s.z * 5. + seed) - .5) * s.z * .10; e = min(e, s.z * .4);
    let polar = vec2f((atan2(v.y, v.x) / 6.2832 + .5) * 17., log(max(far, .001) / s.z) * 3.); let cell = vec2f(floor(polar.x) % 17., floor(polar.y)); let h = h21(cell + seed); let q = fract(polar) - .5 - (vec2f(h21(cell + seed + 3.), h21(cell + seed + 8.)) - .5) * .4; e = max(e, (.34 * h * h * step(.45, h) * smoothstep(3.3, 1.2, far / s.z) * grow - length(q)) * far * .36);
    for (var j = 0; j < 3; j++) { let a = h11(seed + f32(j) * 3.); let x = (a - .5) * s.z * .9; let len = (.15 + .55 * h11(seed + f32(j) * 5.)) * (1. - exp(-s.w * .55)) * min(s.z * 5., .5); e = max(e, s.z * .055 * (.7 + .5 * smoothstep(len * .6, len, v.y)) - length(vec2f(v.x - x, v.y - clamp(v.y, 0., len)))); }
    let m = max(.010 - abs(d - e), 0.) / .010; d = max(d, e) + m * m * .0025;
  }
  return d;
}
@fragment fn fs(i: V) -> @location(0) vec4f {
  let p = vec2f(i.uv.x * u.size.x, i.uv.y); let px = u.size.y; let d = glass(p); var c = vec3f(0.); let on = smoothstep(-px, px, d);
  var g = vec2f(0.); if (d > -.02) { let e = .0016; g = vec2f(glass(p + vec2f(e, 0.)) - d, glass(p + vec2f(0., e)) - d) / e; }
  let lip = 1. - smoothstep(0., .016, d);
  if (on < 1. || d < .010) { c = scene(i.uv + g * lip * on * vec2f(.05 / u.size.x, .05)); }
  c *= 1. - .45 * smoothstep(-.016, .0, d) * (1. - on); // the shadow it throws
  c = c * 1.45; c = c * (2.51 * c + .03) / (c * (2.43 * c + .59) + .14); c = pow(saturate(c), vec3f(1. / 2.2));
  let v = i.uv - .5; c *= 1. - .85 * dot(v, v); c += (h21(i.pos.xy + fract(u.size.z) * 61.) - .5) * .022;
  if (on > 0.) {
    let q = p * vec2f(26., 7.) - vec2f(0., u.size.z * .25); let swell = vec2f(noise(q + vec2f(.05, 0.)) - noise(q), noise(q + vec2f(0., .05)) - noise(q)) / .05; let n = normalize(vec3f(-g * lip * 1.5 - swell * .14, .85)); let r = reflect(vec3f(0., 0., -1.), n); let deep = smoothstep(0., .022, d);
    var b = mix(vec3f(.62, .018, .016), vec3f(.27, .003, .007), deep) * (.42 + .78 * saturate(dot(n, normalize(vec3f(-.40, -.66, .62))))); b += vec3f(1., .93, .88) * (smoothstep(.952, .988, dot(r, normalize(vec3f(-.42, -.66, .62)))) * .70 + smoothstep(.70, .98, dot(r, normalize(vec3f(.70, .05, .70)))) * .09); b *= .35 + .65 * u.now.x;
    c = mix(c, b, on * mix(.80, 1., deep));
  }
  return vec4f(c, 1.);
}`;

/** What is printed on the bags, side by side. */
function prints() {
  const w = 360, h = 504, c = new OffscreenCanvas(w * BAGS, h).getContext('2d');
  const type = (size, weight = 700, stretch = 'normal') => { c.font = `${weight} ${size}px Archivo, sans-serif`; if ('fontStretch' in c) c.fontStretch = stretch; };
  STAGES.forEach(([group, name], k) => {
    c.save(); c.translate(w * k, 0);
    // Millilitres, up the right-hand side, where the level will reach them.
    c.fillStyle = c.strokeStyle = 'rgb(232 226 212 / .92)'; c.textAlign = 'right'; type(17, 700);
    for (let ml = 50; ml <= 400; ml += 50) {
      const at = (1 - (0.05 + ml / FULL * (1.12 - 0.24)) / 1.12) * h, big = ml % 100 === 0;
      c.fillRect(w - (big ? 62 : 48), at - 1.5, big ? 34 : 20, 3);
      if (big) c.fillText(ml, w - 28, at - 7);
    }
    // The label.
    c.save(); c.translate(148, 292); c.rotate([-0.025, 0.018, -0.012, 0.03, -0.02][k]);
    c.fillStyle = '#e9e1cd'; c.beginPath(); c.roundRect(-96, -128, 192, 256, 7); c.fill();
    c.fillStyle = '#a30a10'; c.beginPath(); c.roundRect(-96, -128, 192, 40, [7, 7, 0, 0]); c.fill();
    c.textAlign = 'left'; c.fillStyle = '#f3ead8'; type(21, 850, 'condensed'); c.fillText('Blood of Duty', -84, -101);
    c.fillStyle = '#17100e'; type(106, 900, 'extra-condensed'); c.fillText(group, -86, 0);
    type(24, 800, 'condensed'); c.fillText(name, -84, 34);
    type(14, 600); c.fillText(`${FULL} ml   Ward 9`, -84, 56);
    let x = -84; for (let i = 0; x < 80; i++) { const t = 1.5 + ((i * 7 + k * 5) % 4) * 1.4; c.fillRect(x, 70, t, 34); x += t + 2 + ((i * 3 + k) % 3); }
    type(12, 600); c.fillText('Shake before use', -84, 119);
    c.restore(); c.restore();
  });
  return c.canvas;
}

const near = (a, b, k) => a + (b - a) * k;

export class Filling {
  /** Takes over `host`, the plain loading screen, which stays as it is if this cannot start. */
  constructor(host) {
    Object.assign(this, { host, calm: matchMedia('(prefers-reduced-motion: reduce)').matches, want: Array(BAGS).fill(0), born: performance.now(), tired: 0, scale: 1, splats: [], hurry: false });
    this.bags = STAGES.map((_, i) => ({ level: 0, flow: 0, swing: 0.05 * Math.sin(i * 2.4), spin: 0, tilt: 0, roll: 0, twist: 0.10 * Math.sin(i * 1.7 + 0.6), swell: 0, drip: -0.3 - i * 0.37, full: false }));
    this.words = host.querySelector('#stage');
    this.count = host.querySelector('#ml');
    this.over = new Promise((go) => { this.end = go; });
    this.rush = () => { this.hurry = true; };
    this.nudge = (e) => { const v = Math.max(-40, Math.min(40, e.movementX)), x = this.reach(e.clientX); this.bags.forEach((b, i) => { b.spin += v * 0.0035 * Math.exp(-(((i - 2) * GAP - x) ** 2) * 1.6); }); };
    this.ready = this.open().catch((e) => { console.warn('Plain loading screen:', e); this.end(); });
  }
  async open() {
    const adapter = await navigator.gpu.requestAdapter(), device = this.device = await adapter.requestDevice();
    await Promise.all([document.fonts.load('900 40px Archivo'), document.fonts.load('700 20px Archivo')]);
    const canvas = this.canvas = Object.assign(document.createElement('canvas'), { className: 'bags' }), ctx = this.ctx = canvas.getContext('webgpu');
    canvas.setAttribute('aria-hidden', 'true');
    const format = navigator.gpu.getPreferredCanvasFormat(), module = device.createShaderModule({ code });
    ctx.configure({ device, format, alphaMode: 'opaque' });
    this.pipe = await device.createRenderPipelineAsync({ layout: 'auto', vertex: { module, entryPoint: 'vs' }, fragment: { module, entryPoint: 'fs', targets: [{ format }] } });
    const art = prints(), sheet = device.createTexture({ size: [art.width, art.height], format: 'rgba8unorm-srgb', usage: GPUTextureUsage.TEXTURE_BINDING | GPUTextureUsage.COPY_DST | GPUTextureUsage.RENDER_ATTACHMENT });
    device.queue.copyExternalImageToTexture({ source: art }, { texture: sheet, premultipliedAlpha: true }, [art.width, art.height]);
    this.data = new Float32Array(12 + BAGS * 8 + SPLATS * 4);
    this.uni = device.createBuffer({ size: this.data.byteLength, usage: GPUBufferUsage.UNIFORM | GPUBufferUsage.COPY_DST });
    this.group = device.createBindGroup({ layout: this.pipe.getBindGroupLayout(0), entries: [{ binding: 0, resource: { buffer: this.uni } }, { binding: 1, resource: sheet.createView() }, { binding: 2, resource: device.createSampler({ magFilter: 'linear', minFilter: 'linear' }) }] });
    if (this.gone) return;
    this.host.prepend(canvas);
    this.host.classList.add('live');
    try { this.title = new Ooze(device, this.host.querySelector('#wait'), { pour: 0.45 }); } catch (e) { console.warn('Plain title:', e); }
    if (!this.calm) this.curtain = new Curtain(device);
    this.born = this.last = performance.now();
    addEventListener('pointermove', this.nudge);
    addEventListener('pointerdown', this.rush);
    addEventListener('keydown', this.rush);
    const step = (now) => { if (this.gone) return; this.tick(now); requestAnimationFrame(step); };
    requestAnimationFrame(step);
  }
  /** Part `k` of the loading is `v` done, from 0 to 1. */
  step(k, v) { this.want[k] = Math.max(this.want[k], v); }
  /** Stops and asks for something. */
  say(title, note) {
    if (this.title) this.title.say(title); else this.host.querySelector('#wait').textContent = title;
    this.words.textContent = note;
    this.held = !!note;
  }
  /** Resolves once the last bag is full and blood covers the screen, so that whatever is next can go up behind it. */
  async finish() {
    this.want.fill(1);
    this.held = false;
    await Promise.race([this.ready, new Promise((go) => setTimeout(go, 1500))]);
    if (!this.group || this.calm || document.hidden) { this.close(); return; }
    // A tab in the background draws nothing, and nobody should be stuck behind an animation.
    const bail = setTimeout(() => { this.end(); this.close(); }, 7000);
    await this.over;
    clearTimeout(bail);
  }
  close() {
    this.gone = true;
    this.host.hidden = true;
    this.curtain?.canvas.remove();
    this.title?.drain();
    removeEventListener('pointermove', this.nudge);
    removeEventListener('pointerdown', this.rush);
    removeEventListener('keydown', this.rush);
    this.device?.destroy();
  }

  /** Where a point in the window is along the row of bags. */
  reach(x) { return (x / innerWidth * 2 - 1) * innerWidth / innerHeight * 0.42 * (this.far ?? 4.4) + (this.pan ?? 0); }
  splat(x, y, r) { this.splats.push({ x, y, r, born: this.time }); if (this.splats.length > SPLATS) this.splats.shift(); }

  tick(now) {
    const dt = Math.min(0.05, (now - this.last) / 1000), age = (now - this.born) / 1000; this.time = age;
    // Compiling the game's shaders can hog the graphics card, so give way when frames run late.
    this.tired = now - this.last > 24 ? this.tired + 1 : Math.max(0, this.tired - 0.4); this.last = now;
    if (this.tired > 7 && this.scale > 0.45) { this.scale *= 0.8; this.tired = 0; }
    const aspect = innerWidth / innerHeight, pace = this.hurry ? 6 : 1;
    let busy = this.bags.findIndex((b) => !b.full); if (busy < 0) busy = BAGS - 1;

    this.bags.forEach((b, i) => {
      // Each fills as its part of the game arrives, but never so fast that nobody sees it.
      const start = this.hurry || i === 0 || this.bags[i - 1].level > 0.45, to = start ? this.want[i] : 0, was = b.level;
      b.level = this.calm ? this.want[i] : Math.min(to, b.level + dt * pace * 2.1 * (0.35 + 0.65 * Math.sin(Math.PI * Math.min(1, b.level * 0.86 + 0.14))));
      const pouring = b.level > was + 1e-5 || (start && !b.full && !this.held);
      b.flow = near(b.flow, pouring ? 1 : 0, 1 - Math.exp(-dt * 9));
      if (!b.full && b.level > 0.999) {
        b.full = true; b.swell = 0.16; b.spin += (i % 2 ? -1 : 1) * 0.9;
        if (!this.calm) { const x = 0.5 * aspect + ((i - 2) * GAP - (this.pan ?? 0)) / (this.far ?? 4.4) / 0.84; this.splat(Math.min(aspect - 0.06, Math.max(0.06, x + 0.1 * Math.sin(i * 9))), 0.30 + 0.22 * Math.abs(Math.sin(i * 5.1 + 1)), 0.045 + 0.02 * (i % 3)); }
      }
      if (this.calm) return;
      const push = b.flow * 0.32 * Math.sin(age * 9 + i * 2) + 0.05 * Math.sin(age * 0.9 + i * 1.3), acc = -11 * b.swing - 1.1 * b.spin + push;
      b.spin += acc * dt; b.swing += b.spin * dt;
      b.roll += (-60 * (b.tilt + b.swing * 1.25) - 2.6 * b.roll) * dt; b.tilt += b.roll * dt;
      b.swell = this.burst ? 0.10 + 1.0 * Math.min(1, this.burst / 0.32) ** 2 : near(b.swell, 0, 1 - Math.exp(-dt * 5));
      b.drip += dt; if (b.drip > 2.3 + 0.35 * i) b.drip = -0.7;
    });
    const total = this.bags.reduce((s, b) => s + b.level, 0) / BAGS;

    if (!this.calm && total > 0.9995 && !this.burst) this.burst = 1e-3;
    if (this.burst) {
      this.burst += dt * (this.hurry ? 1.8 : 1);
      const n = Math.floor((this.burst - 0.22) / 0.035); // and then they go
      if (!this.shot) this.shot = 0;
      while (this.shot < Math.min(n, SPLATS)) { const k = this.shot++, i = [2, 1, 3, 0, 4][k % 5], x = 0.5 * aspect + ((i - 2) * GAP - this.pan) / this.far / 0.84; this.splat(x + 0.12 * Math.sin(k * 5.3), 0.42 + 0.16 * Math.sin(k * 3.7), 0.13 + 0.10 * Math.abs(Math.sin(k * 2.1 + 1))); }
      const at = Math.max(0, this.burst - 0.34) * 1.75;
      this.curtain.draw(at < 1 ? Math.max(0.021, at) : Math.min(1.979, 1 + (at - 1) * 0.75));
      if (at >= 1) { // covered: let the menu up behind it, and run off the bottom
        if (!this.canvas.hidden) { this.canvas.hidden = true; this.host.classList.add('done'); this.end(); }
        if (at >= 2.3) this.close();
        return;
      }
    }

    // Narrow windows cannot hold the row, so they follow the bag that is filling.
    this.far = Math.min(5.4, Math.max(4.35, 3.15 / (0.42 * aspect)));
    const room = Math.max(0, 2.95 - 0.42 * aspect * this.far); this.pan = near(this.pan ?? 0, Math.min(room, Math.max(-room, (busy - 2) * GAP)), this.calm ? 1 : 1 - Math.exp(-dt * 3));
    const lamp = this.calm ? 1 : age < 0.75 ? [0, 0.8, 0.12, 0.05, 1, 0.35, 0.9][Math.floor(age / 0.11)] ?? 1 : 1 - 0.05 * (Math.sin(age * 41) > 0.93 ? 1 : 0);

    const d = Math.min(devicePixelRatio || 1, 1.15) * this.scale, w = Math.max(1, Math.round(innerWidth * d)), h = Math.max(1, Math.round(innerHeight * d));
    if (this.canvas.width !== w || this.canvas.height !== h) { this.canvas.width = w; this.canvas.height = h; }
    const u = this.data; u.fill(0);
    u.set([aspect, 1 / h, this.calm ? 0 : age, total, lamp, this.burst ?? 0, (this.calm ? 1 : 1 - Math.exp(-age * 1.1)) * (0.55 + 0.6 * total), 0, this.pan, this.far, 0.42, 0]);
    this.bags.forEach((b, i) => { u.set([b.level, b.swing, b.tilt, b.flow], 12 + i * 4); u.set([b.swell, b.twist + 0.05 * Math.sin(this.calm ? 0 : age * 0.7 + i), b.drip, 0], 12 + BAGS * 4 + i * 4); });
    this.splats.forEach((s, i) => u.set([s.x, s.y, s.r, age - s.born], 12 + BAGS * 8 + i * 4));
    this.device.queue.writeBuffer(this.uni, 0, u);
    const enc = this.device.createCommandEncoder(), pass = enc.beginRenderPass({ colorAttachments: [{ view: this.ctx.getCurrentTexture().createView(), loadOp: 'clear', storeOp: 'store' }] });
    pass.setPipeline(this.pipe); pass.setBindGroup(0, this.group); pass.draw(3); pass.end();
    this.device.queue.submit([enc.finish()]);
    this.title?.draw(now);
    if (!this.held) {
      this.count.textContent = Math.round(total * FULL * BAGS).toLocaleString('en');
      if (this.words.textContent !== STAGES[busy][2]) this.words.textContent = STAGES[busy][2];
    }
  }
}
