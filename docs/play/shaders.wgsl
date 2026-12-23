// Blood of Duty: the GPU programs.
//
// Bodies are not meshes. Each is a set of capsules plus a skull, helmet and plate carrier written
// as distance fields, raymarched inside its bounding box, so a severed arm is the same flesh as the
// arm it came from. Everything else is an instanced primitive. All of it shares one physically
// based light model, lit by the sun, the lamps and a photograph of the arena taken as the game
// loads (see maps.wgsl, which also makes the normal and roughness maps).
//
// A frame: sun shadows; then colour, a small G-buffer and motion for everything solid; occlusion
// and lit air at half size; a resolve that adds contact shadows, reflections and air; clouds;
// temporal anti-aliasing; motion blur and rain; bloom and exposure; then the camera's own look.
//
// The camera needs no matrices: clip space comes straight from the view axes, with reversed depth
// for precision.
diagnostic(off, derivative_uniformity);

struct Uni {
  cam: vec4f, right: vec4f, up: vec4f, fwd: vec4f, sun: vec4f, screen: vec4f,
  lpos: array<vec4f, 4>, lcol: array<vec4f, 4>, misc: vec4f, more: vec4f,
  pcam: vec4f, pright: vec4f, pup: vec4f, pfwd: vec4f, // last frame's camera; pcam.w is the seconds since
  taa: vec4f,  // this frame's offset in clip space, frame number, whether last frame is any use
  dial: vec4f,  // motion blur, whether the light probe is ready, seconds, spare
  full: vec4f,  // the finished picture's size; how much finer it is than what gets shaded, and one over that
  tune: vec4f,  // steps for reflections, contact shadows and air, and taps for soft shadows: the graphics setting
}
struct Vert { p: vec4f, n: vec4f } // p.w is 2 on the bevelled cube
struct Inst { ax: vec4f, ay: vec4f, az: vec4f, pos: vec4f, col: vec4f, mat: vec4f } // the w of each axis is velocity; mat: kind, gloss, glow, view-model flag
struct Man {
  lo: vec4f, hi: vec4f,       // bounds; team; spawn shield
  info: vec4f,                // capsules, seed, ground height, view-model flag
  head: vec4f, hr: vec4f, hf: vec4f,    // head centre (w: 1 helmeted, 2 bare, 3 split open), right (w: 1 + place in last frame's list), forward
  chest: vec4f, cr: vec4f, cu: vec4f,   // chest centre (w: wears a carrier), right, up
  wound: vec4f,               // damage 0..1, freshness of last hit, age if dead, 1 if flayed
  caps: array<vec4f, 40>,     // start and radius, end and material + radius
  holes: array<vec4f, 8>,     // where the skin is gone: a place and a radius
}
struct Decal { pos: vec4f, n: vec4f, info: vec4f }
struct Hud { rect: vec4f, col: vec4f, info: vec4f }
struct Puff { pos: vec4f, col: vec4f, info: vec4f }

@group(0) @binding(0) var<uniform> u: Uni;
@group(0) @binding(1) var smap: texture_depth_2d;
@group(0) @binding(2) var scmp: sampler_comparison;
@group(0) @binding(3) var lin: sampler;
@group(0) @binding(4) var<storage, read> verts: array<Vert>;
@group(0) @binding(5) var<storage, read> insts: array<Inst>;
@group(0) @binding(6) var<storage, read> men: array<Man>;
@group(0) @binding(7) var<storage, read> decals: array<Decal>;
@group(0) @binding(8) var<storage, read> huds: array<Hud>;
@group(0) @binding(9) var texa: texture_2d<f32>;
@group(0) @binding(10) var texb: texture_2d<f32>;
@group(0) @binding(11) var deep: texture_depth_2d;
@group(0) @binding(12) var<storage, read> puffs: array<Puff>;
@group(0) @binding(13) var<storage, read> past: array<Man>;
@group(0) @binding(14) var mirror: texture_cube_array<f32>; // the arena's light, blurrier at each level; dry, then in blood rain
@group(0) @binding(15) var matte: texture_cube_array<f32>;
@group(0) @binding(16) var maps: texture_2d_array<f32>;
@group(0) @binding(17) var wrap: sampler;
@group(0) @binding(18) var gbuf: texture_2d<f32>;
@group(0) @binding(19) var motion: texture_2d<f32>;
@group(0) @binding(20) var texc: texture_2d<f32>;
@group(0) @binding(21) var dust: texture_2d<f32>; // random numbers on a grid, so that noise is one lookup and not a page of sums
@group(0) @binding(22) var smoke: texture_3d<f32>;
@group(0) @binding(23) var stains: texture_2d_array<f32>;
@group(0) @binding(24) var clouds: texture_2d<f32>;
@group(0) @binding(25) var specks: texture_2d<f32>; // blood on the lens
@group(0) @binding(26) var sheet: texture_2d<f32>; // and running down it, behind the menus

const PI = 3.14159265;
const CAPS = 20u;
const TANK = .95; // how far out the things in it drift
// Fixed lamps: strip lights in the two wards, sodium floods on the walls, a lamp in the tank's lid.
const LAMPS = 7;
const LPOS = array<vec4f, 7>(vec4f(-20., 2.75, -12., 12.), vec4f(20., 2.75, 12., 12.), vec4f(14., 5.6, -22.6, 19.), vec4f(-14., 5.6, 22.6, 19.), vec4f(30.6, 5.6, 8., 19.), vec4f(-30.6, 5.6, -8., 19.), vec4f(0., 7.4, 0., 12.));
const LCOL = array<vec3f, 7>(vec3f(4.6, 6., 5.2), vec3f(4.6, 6., 5.2), vec3f(9., 5.2, 2.3), vec3f(9., 5.2, 2.3), vec3f(9., 5.2, 2.3), vec3f(9., 5.2, 2.3), vec3f(3.2, .5, .35));

fn h11(n: f32) -> f32 { return fract(sin(n * 12.9898) * 43758.547); }
fn h21(q: vec2f) -> f32 { var p = fract(q * vec2f(123.34, 456.21)); p += dot(p, p + 45.32); return fract(p.x * p.y); }
fn h31(q: vec3f) -> f32 { var p = fract(q * .1031); p += dot(p, p.zyx + 31.32); return fract((p.x + p.y) * p.z); }
fn noise3(x: vec3f) -> f32 {
  let i = floor(x); var f = fract(x); f = f * f * (3. - 2. * f);
  return textureSampleLevel(smoke, wrap, (i + f + .5) / 64., 0.).r;
}
fn noise2(x: vec2f) -> f32 {
  let i = floor(x); var f = fract(x); f = f * f * (3. - 2. * f);
  return textureSampleLevel(dust, wrap, (i + f + .5) / 256., 0.).r;
}
/// Five sizes of noise at once, added up beforehand into a sheet that repeats every 32.
var<private> coarse: f32 = 0.; // which size of the sheet suits how far away this is
fn fbm2(p: vec2f) -> f32 { return textureSampleLevel(clouds, wrap, p / 32., coarse).r; }
@fragment fn half_fs(i: FullV) -> @location(0) vec4f { return textureSampleLevel(texa, lin, i.uv, 0.); }
fn lap(x: vec2f, n: i32) -> f32 { // noise that repeats every `n`, a power of two
  let i = vec2i(floor(x)); var f = fract(x); f = f * f * (3. - 2. * f); let m = n - 1;
  let a = textureLoad(dust, i & vec2i(m), 0).r; let b = textureLoad(dust, (i + vec2i(1, 0)) & vec2i(m), 0).r; let c = textureLoad(dust, (i + vec2i(0, 1)) & vec2i(m), 0).r; let d = textureLoad(dust, (i + 1) & vec2i(m), 0).r;
  return mix(mix(a, b, f.x), mix(c, d, f.x), f.y);
}
@fragment fn cloud_fs(i: FullV) -> @location(0) vec4f {
  let p = i.uv * 32.; return vec4f(lap(p, 32) * .5 + lap(p * 2. + 9., 64) * .25 + lap(p * 4. + 3., 128) * .125 + lap(p * 8., 256) * .0625 + lap(p * 16., 256) * .03, 0., 0., 1.);
}

fn clip(w: vec3f, vm: f32) -> vec4f {
  let v = w - u.cam.xyz; let d = dot(v, u.fwd.xyz); let near = u.fwd.w;
  var c = vec4f(dot(v, u.right.xyz) / u.right.w + u.taa.x * d, dot(v, u.up.xyz) / u.up.w + u.taa.y * d, near, d);
  if (vm > .5) { c.z = .5 * d + .5 * near; } // the gun in your hands always wins
  return c;
}
/// Where a point is on the screen, and where it was a frame ago.
fn here(w: vec3f) -> vec2f { let v = w - u.cam.xyz; return vec2f(dot(v, u.right.xyz) / u.right.w, -dot(v, u.up.xyz) / u.up.w) / max(dot(v, u.fwd.xyz), .02) * .5 + .5; }
fn before(w: vec3f) -> vec2f { let v = w - u.pcam.xyz; return vec2f(dot(v, u.pright.xyz) / u.pright.w, -dot(v, u.pup.xyz) / u.pup.w) / max(dot(v, u.pfwd.xyz), .02) * .5 + .5; }
/// A different number for every pixel and frame, spread evenly (interleaved gradient noise).
fn ign(p: vec2f) -> f32 { return fract(52.9829189 * fract(dot(p + 5.588238 * (u.taa.z % 64.), vec2f(.06711056, .00583715)))); }
var<private> dither: f32 = .5;
fn sunclip(w: vec3f) -> vec4f {
  let s = u.sun.xyz; let r = normalize(cross(vec3f(0, 1, 0), s)); let t = cross(s, r);
  return vec4f(dot(w, r) / 42., dot(w, t) / 30., .5 - dot(w, s) / 110., 1.);
}
/// Sun shadows, sharp where things touch and softer the farther the shadow has to fall.
fn shadow(w: vec3f, n: vec3f) -> f32 {
  let c = sunclip(w + n * .045); let uv = c.xy * vec2f(.5, -.5) + .5; let sz = f32(textureDimensions(smap).x); let z = c.z - .0007; let spin = dither * 6.2832;
  var far = 0.; var hits = 0.;
  let look = min(i32(u.tune.w), 4); for (var i = 0; i < look; i++) { let r = sqrt((f32(i) + .5) / f32(look)) * 14. / sz; let a = f32(i) * 2.39996 + spin; let d = textureLoad(smap, vec2i(clamp((uv + vec2f(cos(a), sin(a)) * r) * sz, vec2f(0.), vec2f(sz - 1.))), 0); if (d < z) { far += z - d; hits += 1.; } }
  if (hits < .5) { return 1.; }
  let wide = clamp(far / hits * 110. * .030 * sz / 84., 1.1, 15.) / sz; var a = 0.;
  let many = i32(u.tune.w); for (var i = 0; i < many; i++) { let r = sqrt((f32(i) + .5) / f32(many)) * wide; let t = f32(i) * 2.39996 + spin; a += textureSampleCompareLevel(smap, scmp, uv + vec2f(cos(t), sin(t)) * r, z); }
  return a / f32(many);
}
/// Whether a point is under one of the ward roofs.
fn roofed(w: vec3f) -> bool { return abs(abs(w.x) - 20.) < 6.4 && abs(abs(w.z) - 12.) < 5.4 && w.x * w.z > 0. && w.y < 3.4; }

/// The light of the sky from direction `d`, blurred: what rough things reflect.
fn haze(d: vec3f) -> vec3f {
  let s = max(dot(d, u.sun.xyz), 0.);
  let up = mix(vec3f(.185, .165, .150), vec3f(.060, .070, .088), pow(saturate(d.y), .5));
  let c = mix(vec3f(.040, .036, .033), up, smoothstep(-.12, .06, d.y));
  let q = c + vec3f(.62, .34, .18) * (pow(s, 5.) * .30 + pow(s, 30.) * .5);
  return mix(q, dot(q, vec3f(.4, .4, .2)) * vec3f(1.75, .42, .34), u.more.w * .72); // the sky goes with the rain
}
fn sky(d: vec3f) -> vec3f {
  let h = max(d.y, 0.); let q = d.xz / (h + .16); let t = u.cam.w * .012; if (coarse == 0.) { coarse = max(log2(3.2 * u.up.w / u.screen.y / ((h + .16) * (h + .16)) * 32. * 1.3) - 1., 0.); }
  let a = fbm2(q * .7 + t); let b = fbm2(q * 1.9 - t * 1.6 + a * 2.2);
  let thick = smoothstep(.25, .75, a * .55 + b * .6);
  let sun = max(dot(d, u.sun.xyz), 0.);
  var c = mix(vec3f(.27, .235, .21), vec3f(.030, .034, .043), saturate(thick * 1.1 + h * .35));
  c = mix(c, dot(c, vec3f(.4, .4, .2)) * vec3f(1.9, .36, .28), u.more.w * .75);
  c += vec3f(1., .60, .32) * (pow(sun, 6.) * .34 + pow(sun, 60.) * .8) * (1. - thick * .8);
  return mix(haze(vec3f(d.x, .02, d.z)), c, smoothstep(0., .16, h));
}

/// Light arriving from direction `d`, as a surface of this roughness mirrors it. Under a ward roof most of the sky is gone.
fn glare(d: vec3f, rough: f32, open: f32) -> vec3f {
  if (u.dial.y < .5) { return haze(d) * open; }
  let l = rough * (f32(textureNumLevels(mirror)) - 1.); return mix(textureSampleLevel(mirror, lin, d, 0, l).rgb, textureSampleLevel(mirror, lin, d, 1, l).rgb, u.more.w) * PROBE * open;
}
/// Light arriving from everywhere in front of `n`.
fn glow_on(n: vec3f, open: f32) -> vec3f {
  if (u.dial.y < .5) { return mix(vec3f(.0675, .060, .057), vec3f(.20, .225, .26), n.y * .5 + .5); }
  return mix(textureSampleLevel(matte, lin, n, 0, 0.).rgb, textureSampleLevel(matte, lin, n, 1, 0.).rgb, u.more.w) * PROBE * open;
}
const PROBE = 1.5;

/// The maps made in maps.wgsl. Each gives a tilt, a roughness and how far down in a crevice it is.
const CONCRETE = 0; const GLAZE = 1; const PLASTER = 2; const BRUSHED = 3; const RUST = 4; const CLOTH = 5; const LEATHER = 6; const FIBRE = 7; const CREASE = 8;
fn map(k: i32, uv: vec2f, gx: vec2f, gy: vec2f) -> vec4f { let t = textureSampleGrad(maps, wrap, uv, k, gx * u.full.w, gy * u.full.w); return vec4f(t.xy * 2. - 1., t.zw); }
struct Relief { d: vec3f, rough: f32, high: f32 }
/// The same from three sides at once, for shapes with no flat faces. `m` holds the axes the shape was measured along.
fn wrapped(k: i32, p: vec3f, n: vec3f, m: mat3x3f, gx: vec3f, gy: vec3f) -> Relief {
  let q = n * m; var b = pow(abs(q), vec3f(4.)); b /= b.x + b.y + b.z; var o = Relief(vec3f(0.), 0., 0.);
  if (b.x > .04) { let t = map(k, p.zy, gx.zy, gy.zy); o.d += b.x * vec3f(0., t.y, t.x); o.rough += b.x * t.z; o.high += b.x * t.w; }
  if (b.y > .04) { let t = map(k, p.xz, gx.xz, gy.xz); o.d += b.y * vec3f(t.x, 0., t.y); o.rough += b.y * t.z; o.high += b.y * t.w; }
  if (b.z > .04) { let t = map(k, p.xy, gx.xy, gy.xy); o.d += b.z * vec3f(t.xy, 0.); o.rough += b.z * t.z; o.high += b.z * t.w; }
  o.d = m * o.d; return o;
}

/// A surface: colour, normal, roughness, metalness, light it gives off, how much light soaks
/// through it, and how wet it is.
struct Surf { alb: vec3f, n: vec3f, rough: f32, metal: f32, glow: vec3f, sss: f32, wet: f32 }

fn lobe(n: vec3f, v: vec3f, l: vec3f, rough: f32, f0: vec3f) -> vec3f {
  let h = normalize(l + v); let nl = saturate(dot(n, l)); let nv = abs(dot(n, v)) + 1e-3; let nh = saturate(dot(n, h));
  let a = max(rough * rough, .003); let a2 = a * a; let k = nh * nh * (a2 - 1.) + 1.;
  let f = f0 + (1. - f0) * pow(1. - saturate(dot(v, h)), 5.);
  return f * min(a2 / (k * k) * .25 / mix(2. * nl * nv, nl + nv, a), 40.) * nl * 2.;
}
fn shine(f0: vec3f, rough: f32, nv: f32) -> vec3f { // how much of the sky a surface mirrors
  let r = rough * vec4f(-1., -.0275, -.572, .022) + vec4f(1., .0425, 1.04, -.04);
  let a = min(r.x * r.x, exp2(-9.28 * nv)) * r.x + r.y; let ab = vec2f(-1.04, 1.04) * a + r.zw; return f0 * ab.x + ab.y;
}
/// How much of the last thing lit was sunlight, and how much came from all round: contact shadows and occlusion take from those alone.
var<private> sunny: f32 = 0.; var<private> hazy: f32 = 0.;
fn luma(c: vec3f) -> f32 { return dot(c, vec3f(.2126, .7152, .0722)); }
fn light(s: Surf, w: vec3f, ao: f32) -> vec3f {
  let v = normalize(u.cam.xyz - w); let l = u.sun.xyz; let nl = dot(s.n, l); let nv = saturate(dot(s.n, v));
  var sh = 0.; if (nl > -.35) { sh = shadow(w, s.n); }
  let f0 = mix(vec3f(.04), s.alb, s.metal); let dif = s.alb * (1. - s.metal); let warm = vec3f(1., .22, .14);
  let sun = vec3f(1.95, 1.50, 1.12); let r = reflect(-v, s.n);
  // Flesh lets red light bleed past the edge of shadow.
  let wrap = mix(vec3f(saturate(nl)), saturate((nl + warm * .45) / (1. + warm * .45)), s.sss);
  let open = select(1., .42, roofed(w)); let amb = glow_on(s.n, open); let vis = saturate(ao + pow(nv + ao, exp2(-16. * s.rough - 1.)) - 1.); // crevices do not mirror the sky
  let ab = shine(vec3f(1.), s.rough, nv).x; let more = 1. + f0 * (1. / max(ab, .3) - 1.); // light that bounces twice inside a rough surface
  var amb_all = dif * amb * ao + glare(r, s.rough, open) * shine(f0, s.rough, nv) * more * vis; var sun_all = dif * sun * wrap * sh + sun * sh * lobe(s.n, v, l, s.rough, f0) * more;
  if (s.wet > .01) { // a coat of liquid over whatever it is
    let k = 1. - s.wet * (.10 + .55 * pow(1. - nv, 5.)); sun_all = sun_all * k + s.wet * sun * sh * lobe(s.n, v, l, .13, vec3f(.045)); amb_all = amb_all * k + s.wet * glare(r, .1, open) * shine(vec3f(.045), .1, nv) * vis;
  }
  var c = sun_all + amb_all;
  for (var i = 0; i < 4 + LAMPS; i++) {
    var at: vec4f; var ink: vec3f;
    if (i < 4) { at = vec4f(u.lpos[i].xyz, u.lcol[i].w); ink = u.lcol[i].rgb * u.lpos[i].w; } else { at = LPOS[i - 4]; ink = LCOL[i - 4]; }
    let dv = at.xyz - w; let d2 = dot(dv, dv); if (d2 > at.w * at.w) { continue; }
    let dd = sqrt(d2); let ld = dv / max(dd, .01); var k = 1. - d2 / (at.w * at.w); k = k * k / (d2 * .35 + select(.6, 2.2, i < 4));
    if (i == 4 || i == 5) { if (!roofed(w)) { k *= .15; } } // the wards keep their light in
    let n2 = dot(s.n, ld);
    c += ink * k * 1.7 * (dif * mix(vec3f(saturate(n2)), saturate((n2 + warm * .45) / (1. + warm * .45)), s.sss) + lobe(s.n, v, ld, s.rough, f0) + s.wet * lobe(s.n, v, ld, .15, vec3f(.045)));
  }
  let all = max(luma(c + s.glow), 1e-4); sunny = saturate(luma(sun_all) / all); hazy = saturate(luma(amb_all) / all); return c + s.glow;
}
/// What every solid thing writes: colour (alpha: how little it mirrors), then normal, roughness and metalness, then motion and light shares.
struct Out { @location(0) col: vec4f, @location(1) g: vec4f, @location(2) mv: vec4f }
fn oct(n: vec3f) -> vec2f { let p = n.xy / (abs(n.x) + abs(n.y) + abs(n.z)); return select(p, (1. - abs(p.yx)) * select(vec2f(-1.), vec2f(1.), p >= vec2f(0.)), n.z < 0.); }
fn unoct(p: vec2f) -> vec3f { let e = p * 2. - 1.; var n = vec3f(e, 1. - abs(e.x) - abs(e.y)); let t = max(-n.z, 0.); n.x += select(t, -t, n.x >= 0.); n.y += select(t, -t, n.y >= 0.); return normalize(n); }
fn write(c: vec3f, s: Surf, mv: vec2f) -> Out {
  let coat = smoothstep(.25, .6, s.wet); return Out(vec4f(min(c, vec3f(60.)), 1. - mix(1., max(s.wet, .4), coat)), vec4f(oct(s.n) * .5 + .5, mix(s.rough, .11, coat), s.metal * (1. - coat)), vec4f(mv, sunny, hazy));
}
fn bump(w: vec3f, n: vec3f, amt: f32, f: f32) -> vec3f {
  let e = .35; let q = w * f; let a = noise3(q);
  return normalize(n - amt * (vec3f(noise3(q + vec3f(e, 0, 0)), noise3(q + vec3f(0, e, 0)), noise3(q + vec3f(0, 0, e))) - a) / e);
}
/// Rings where raindrops land, as a tilt for an upward-facing normal.
fn ripples(p: vec2f) -> vec2f {
  var o = vec2f(0.);
  for (var k = 0; k < 2; k++) {
    let q = p * (2.6 + f32(k) * 1.3) + f32(k) * 7.3; let c = floor(q); let h = h21(c + f32(k) * 3.); let t = u.cam.w * 1.25 + h * 9.;
    let f = fract(q) - .5 - (vec2f(h21(c + floor(t) * 1.7), h21(c.yx + floor(t) * 2.3)) - .5) * .5; let r = length(f); let a = fract(t);
    o += f / max(r, .01) * sin((r - a * .45) * 60.) * exp(-abs(r - a * .45) * 26.) * (1. - a);
  }
  return o;
}

// ---- instanced props -------------------------------------------------------------------------

struct PropV {
  @invariant @builtin(position) pos: vec4f, @location(0) w: vec3f, @location(1) n: vec3f, @location(2) o: vec3f,
  @location(3) @interpolate(flat) col: vec4f, @location(4) @interpolate(flat) mat: vec4f, @location(5) @interpolate(flat) size: vec3f, @location(6) @interpolate(flat) vel: vec3f,
  @location(7) @interpolate(flat) ax: vec3f, @location(8) @interpolate(flat) ay: vec3f,
}
fn place(i: Inst, v: Vert, sz: vec3f) -> vec3f {
  var w = i.pos.xyz + i.ax.xyz * v.p.x + i.ay.xyz * v.p.y + i.az.xyz * v.p.z;
  if (v.p.w > 1.5) { // round the edges off by a width that suits the size
    let r = min(min(sz.x, min(sz.y, sz.z)) * .22, .035); let k = r * (v.n.xyz - sign(v.p.xyz));
    w += i.ax.xyz / sz.x * k.x + i.ay.xyz / sz.y * k.y + i.az.xyz / sz.z * k.z;
  }
  return w;
}
@vertex fn prop_vs(@builtin(vertex_index) vi: u32, @builtin(instance_index) ii: u32) -> PropV {
  let i = insts[ii]; let v = verts[vi]; var o: PropV;
  let sz = max(vec3f(length(i.ax.xyz), length(i.ay.xyz), length(i.az.xyz)), vec3f(1e-5));
  o.w = place(i, v, sz); var n = v.n.xyz; if (v.p.w < 1.5) { n /= sz; }
  o.n = i.ax.xyz / sz.x * n.x + i.ay.xyz / sz.y * n.y + i.az.xyz / sz.z * n.z;
  o.o = v.p.xyz; o.col = i.col; o.mat = i.mat; o.size = sz; o.vel = vec3f(i.ax.w, i.ay.w, i.az.w); o.ax = i.ax.xyz / sz.x; o.ay = i.ay.xyz / sz.y; o.pos = clip(o.w, i.mat.w); return o;
}
/// Depth alone, drawn first, so that nothing hidden is ever shaded.
@vertex fn prop_depth(@builtin(vertex_index) vi: u32, @builtin(instance_index) ii: u32) -> @invariant @builtin(position) vec4f {
  let i = insts[ii]; let sz = max(vec3f(length(i.ax.xyz), length(i.ay.xyz), length(i.az.xyz)), vec3f(1e-5)); return clip(place(i, verts[vi], sz), i.mat.w);
}
@fragment fn nothing() {}
@vertex fn prop_shadow(@builtin(vertex_index) vi: u32, @builtin(instance_index) ii: u32) -> @builtin(position) vec4f {
  let i = insts[ii]; if (i.mat.w > .5) { return vec4f(9., 9., 9., 1.); }
  return sunclip(i.pos.xyz + i.ax.xyz * verts[vi].p.x + i.ay.xyz * verts[vi].p.y + i.az.xyz * verts[vi].p.z);
}

fn grout(p: vec2f, w: f32, fw: vec2f) -> f32 {
  let a = abs(fract(p) - .5); let f = fw + .001; let g = smoothstep(.5 - w - f, .5 - w + f, a);
  return max(g.x, g.y) * (1. - smoothstep(.25, .8, max(fw.x, fw.y)));
}
fn bloodmark(e: vec2f, r0: f32, lo: f32, hi: f32) -> bool { // a drop: round below, pointed above
  let r = r0 * (1. - smoothstep(lo, hi, e.y)); return length(vec2f(e.x, min(e.y, 0.))) < r;
}
const ONE = mat3x3f(1., 0., 0., 0., 1., 0., 0., 0., 1.);
const GORE = vec3f(.105, .0062, .0055);
const DRY = vec3f(.050, .009, .007);

@fragment fn prop_fs(i: PropV) -> Out {
  let k = i32(i.mat.x + .5); let w = i.w; let t = u.cam.w; dither = ign(i.pos.xy);
  var s = Surf(i.col.rgb, normalize(i.n), 1. - i.mat.y * .8, 0., i.col.rgb * i.mat.z, 0., 0.);
  let an = abs(s.n); let side = an.y < .5; let onx = an.x > an.z;
  let q = select(select(w.xy, w.zy, onx), w.xz, !side); let dx = dpdx(q); let dy = dpdy(q); let fq = abs(dx) + abs(dy); let fine = saturate(1.3 - max(fq.x, fq.y) * 40.);
  coarse = max(log2(max(fq.x, fq.y) * 32.) - 1., 0.); let grime = fbm2(q * .9 + 7.); var ao = 1.;
  // The face's own axes, for the maps; and the shape's, for things that turn.
  let tx = select(vec3f(1., 0., 0.), vec3f(0., 0., 1.), side && onx); let ty = select(vec3f(0., 0., 1.), vec3f(0., 1., 0.), side);
  let lp = i.o * i.size; let lx = dpdx(lp); let ly = dpdy(lp); let own = mat3x3f(i.ax, i.ay, cross(i.ax, i.ay)); let kk = select(1., .5, i.mat.w > .5);
  // Rain runs down walls, and old blood with it.
  // On a wall `along` is the wall's own length; round a curve it carries on without a seam.
  let along = w.x + w.z; let run = noise2(vec2f(along * 7., w.y * .35 + 3.)) * .6 + noise2(vec2f(along * 19., w.y * .8)) * .4;
  let old = smoothstep(.60, .74, fbm2(q * .55 + 17.) + .10 * run * f32(side));
  if (k >= 1 && k <= 6 && side) { ao = mix(.45, 1., smoothstep(0., .9, w.y)); }
  if (k == 1) { // the yard: cracked slabs under standing water
    let g = grout(w.xz / 3., .006, fq / 3.); let slab = h21(floor(w.xz / 3.));
    let grit = noise2(q * 46.) * .5 + noise2(q * 110.) * .5; let crack = 1. - smoothstep(.0, .016, abs(fbm2(q * .8 + 40.) - .47));
    s.alb = vec3f(.155, .148, .138) * (.74 + .42 * slab * .6 + .5 * (grime - .4)) * mix(1., .72 + .55 * grit, fine);
    s.alb = mix(s.alb, s.alb * .22, max(g, crack * .8 * fine));
    s.alb = mix(s.alb, DRY * 1.1, old * .8);
    let a = map(CONCRETE, q * .62, dx * .62, dy * .62); let b = map(CONCRETE, q.yx * .171 + .3, dx.yx * .171, dy.yx * .171); let tl = a.xy * .9 + b.yx * .7;
    s.n = normalize(s.n + tx * tl.x + ty * tl.y); s.rough = a.z * .95 - .06 * grit; s.alb *= .62 + .55 * a.w + .18 * b.w;
    let ring = abs(length(w.xz) - 9.6); s.alb = mix(s.alb, vec3f(.17, .025, .02), (1. - smoothstep(.10, .13, ring)) * .8 * smoothstep(.34, .5, grime + .12 * grit));
    let damp = smoothstep(.30, .52, fbm2(q * .23 + 3.)); var pool = smoothstep(.47, .515, fbm2(q * .23 + 3.) + .05 * (grime - .5) + g * .02);
    if (roofed(w)) { pool *= smoothstep(.62, .70, fbm2(q * .23 + 3.)); }
    s.alb *= 1. - .45 * damp; s.rough = mix(s.rough, .34, damp); s.wet = damp * .35;
    if (pool > .01) {
      var r = vec2f(noise2(q * 3. + t * .4) - .5, noise2(q * 3. - t * .3 + 5.) - .5) * .02; if (!roofed(w)) { r += ripples(w.xz) * .11 * saturate(1.4 - max(fq.x, fq.y) * 14.); }
      s.n = normalize(mix(s.n, vec3f(r.x, 1., r.y), pool)); s.alb = mix(s.alb, s.alb * .35 + DRY * .25 * old, pool); s.rough = mix(s.rough, .9, pool); s.wet = mix(s.wet, 1., pool);
    }
    let red = u.misc.y * (1. - f32(roofed(w)) * .92); let film = red * smoothstep(.62 - red * .42, .80 - red * .30, fbm2(q * 1.3 + 51.) + damp * .22); // what the storm leaves
    s.alb = mix(s.alb, GORE * .8, max(film * .85, pool * red * .9)); s.wet = max(s.wet, film * .8);
  } else if (k == 2) { // slaughterhouse tile
    let g = grout(q * 5., .035, fq * 5.); let id = floor(q * 5.); let h = h21(id);
    s.alb = vec3f(.46, .455, .42) * (.80 + .22 * h) * mix(.42, 1.04, smoothstep(.22, .62, grime));
    s.alb = mix(s.alb, vec3f(.10, .09, .08), step(.955, h)); s.alb = mix(s.alb, vec3f(.055, .035, .03), g);
    s.alb = mix(s.alb, DRY * 1.6, saturate(old * .9 + smoothstep(.55, .75, run) * .5 * f32(side)));
    s.rough = mix(.24 + .4 * smoothstep(.6, .3, grime), .9, g); s.wet = .35 * f32(!side); let a = map(GLAZE, q * .9 + h, dx * .9, dy * .9); let c = fract(q * 5.) - .5; let lip = smoothstep(vec2f(.40), vec2f(.47), abs(c)) * sign(c) * .55 * (1. - saturate(max(fq.x, fq.y) * 9.));
    s.n = normalize(s.n + (vec3f(h21(id + 3.), h21(id + 5.), h21(id + 9.)) - .5) * .035 + tx * (a.x * .8 + lip.x) + ty * (a.y * .8 + lip.y)); s.rough = saturate(s.rough + (a.z - .25) * .8); s.alb *= .82 + .25 * a.w;
  } else if (k == 3) { // plaster coming off brick
    let b = vec2f(q.x * 4. + fract(floor(q.y * 11.) * .5), q.y * 11.); let g = grout(b, .06, fq * vec2f(4., 11.));
    let brick = mix(vec3f(.17, .070, .048) * (.6 + .7 * h21(floor(b))), vec3f(.15, .14, .13), g);
    let off = smoothstep(.555, .575, fbm2(q * .8 + 31.) + .06 * noise2(q * 9.));
    let band = 1. - smoothstep(1.38, 1.40, w.y + .02 * noise2(q * 5.));
    var plaster = mix(vec3f(.36, .34, .30), vec3f(.155, .20, .175), band * smoothstep(.30, .42, fbm2(q * 2.3 + 11.)));
    plaster *= (.55 + .75 * grime) * (.72 + .4 * run); s.alb = mix(plaster, brick, off); s.rough = mix(.62, .92, off);
    s.alb *= 1. - .55 * smoothstep(.52, .80, run) * smoothstep(5., 1., w.y);
    s.alb = mix(s.alb, DRY * 1.3, old * smoothstep(2.8, .6, w.y) * .9);
    let a = map(PLASTER, q * .55, dx * .55, dy * .55); let c = map(CONCRETE, q * 1.4, dx * 1.4, dy * 1.4); let e = .02; let step_ = vec2f(smoothstep(.555, .575, fbm2((q + vec2f(e, 0.)) * .8 + 31.) + .06 * noise2((q + vec2f(e, 0.)) * 9.)), smoothstep(.555, .575, fbm2((q + vec2f(0., e)) * .8 + 31.) + .06 * noise2((q + vec2f(0., e)) * 9.))) - off;
    let tl = mix(a.xy * .9, c.xy * 1.2, off) + step_ * .9 * fine; s.n = normalize(s.n + tx * tl.x + ty * tl.y); s.rough = mix(a.z, .93, off); s.alb *= mix(.68 + .5 * a.w, .6 + .6 * c.w, off); s.wet = .16 * (1. - off);
  } else if (k == 4 || k == 18) { // steel; 18 is a gun's
    let grain = select(q, i.o.xz * i.size.xz * 6. + i.o.yy, k == 18); let brush = noise2(grain * vec2f(4., 140.));
    s.metal = 1.; s.alb = max(s.alb, vec3f(.02)) * (.75 + .4 * brush);
    let a = map(BRUSHED, q * 1.3, dx * 1.3, dy * 1.3); if (k == 4) { s.rough = a.z + .1 * grime; }
    if (k == 4) { let rust = smoothstep(.46, .66, grime + .12 * run); s.alb = mix(s.alb * 1.1, vec3f(.12, .045, .02) * (.6 + .8 * noise2(q * 30.)), rust); s.metal = 1. - rust; let b = map(RUST, q * 1.7, dx * 1.7, dy * 1.7); s.rough = mix(s.rough, b.z, rust); let tl = mix(a.xy * .7, b.xy * 1.3, rust); s.n = normalize(s.n + tx * tl.x + ty * tl.y); s.alb *= mix(1., .5 + .8 * b.w, rust); }
    else { // worn edges, oily flats, spattered
      let e = max(abs(s.n.x) * abs(s.n.y), max(abs(s.n.y) * abs(s.n.z), abs(s.n.x) * abs(s.n.z))); let f = i.o * i.size;
      s.alb = mix(s.alb, vec3f(.42, .41, .39), smoothstep(.80, .93, noise3(f * 60.) * .5 + e)); let m = wrapped(BRUSHED, lp * 9., s.n, own, lx * 9., ly * 9.); s.rough = m.rough + .07 * noise3(f * 90.); s.n = normalize(s.n + m.d * .55 * kk);
      let bl = smoothstep(.60, .68, noise3(f * 26. + i.col.x * 90.)); s.alb = mix(s.alb, GORE, bl); s.metal *= 1. - bl; s.wet = bl;
    }
  } else if (k == 5) { // mortuary cabinets
    let brush = noise2(q * vec2f(3., 110.)); s.metal = .9; s.alb = vec3f(.42, .43, .43) * (.72 + .35 * brush) * mix(.45, 1., smoothstep(.2, .6, grime)); let bm = map(BRUSHED, q * .9, dx * .9, dy * .9); s.rough = bm.z + .05 * grime; s.n = normalize(s.n + (tx * bm.x + ty * bm.y) * .8);
    if (side) {
      let a = select(i.o.xy, i.o.zy, onx); let len = select(i.size.x, i.size.z, onx); let n = max(1., round(len / .72));
      let c = vec2f(fract((a.x + .5) * n) - .5, fract((a.y + .5) * 3.) - .5) * vec2f(len / n, i.size.y / 3.); let half = vec2f(len / n, i.size.y / 3.) * .5 - .035;
      let d = max(abs(c.x) - half.x, abs(c.y) - half.y); let gap = 1. - smoothstep(.0, .012, abs(d)); s.alb *= 1. - gap * .85; s.metal *= 1. - gap;
      let hd = max(abs(c.x) - .11, abs(c.y + .10) - .016); if (hd < 0.) { s.alb = vec3f(.62); s.rough = .22; } else if (hd < .012 || (c.y + .10 < 0. && hd < .035)) { s.alb *= .45; }
      let door = floor(vec2f((a.x + .5) * n, (a.y + .5) * 3.)) + floor(w.xz * .3); let h = h21(door);
      if (max(abs(c.x) - .07, abs(c.y - .11) - .03) < 0.) { s.alb = vec3f(.42, .39, .31); s.metal = 0.; s.rough = .8; }
      let leak = smoothstep(.45, .62, noise2(vec2f(c.x * 26. + h * 40., c.y * 1.6)) * smoothstep(-half.y, half.y, c.y - .02)) * step(.45, h);
      s.alb = mix(s.alb, GORE * .8, leak); s.metal *= 1. - leak; s.wet = leak;
    }
    s.alb = mix(s.alb, DRY * 1.4, old * .8); s.metal *= 1. - old * .8;
  } else if (k == 6) { // ambulance paint, a long way from its last wash
    let dirt = smoothstep(.9, .0, w.y - .5 + .6 * (grime - .5)); let rust = smoothstep(.60, .70, fbm2(q * 1.7 + 5.) + .10 * dirt);
    s.alb = vec3f(.44, .43, .39) * (.62 + .5 * grime) * (.80 + .25 * run); s.rough = .38;
    if (side && abs(w.y - 1.55) < .13) { s.alb = vec3f(.19, .018, .016) * (.7 + .5 * grime); }
    if (side && !onx && i.size.x > 3.) {
      let c = vec2f(i.o.x * i.size.x, w.y); let g = abs(fract(c.x / 2.3) - .5) * 2.3; s.alb *= 1. - .7 * (1. - smoothstep(.0, .018, abs(g - 1.13)));
      let win = max(abs(abs(c.x) - 1.7) - .55, abs(c.y - 2.35) - .28); if (win < 0.) { s.alb = vec3f(.012); s.rough = .08; } else if (win < .05) { s.alb = vec3f(.03); }
      if (bloodmark(c - vec2f(0., 2.18), .20, -.05, .42)) { s.alb = vec3f(.22, .015, .014); }
    }
    s.alb = mix(s.alb, vec3f(.085, .072, .055), dirt * .8); s.alb = mix(s.alb, vec3f(.13, .05, .022), rust); s.rough = mix(s.rough, .92, max(rust, dirt)); { let b = map(RUST, q * 1.4, dx * 1.4, dy * 1.4); let g = map(GLAZE, q * .4, dx * .4, dy * .4); let tl = mix(g.xy * .8, b.xy * 1.2, rust); s.n = normalize(s.n + tx * tl.x + ty * tl.y); s.alb *= mix(1., .5 + .8 * b.w, rust); }
    s.alb = mix(s.alb, DRY * 1.3, old * .9); s.wet = .3 * (1. - rust);
  } else if (k == 7) { // the tank: things hang in it
    let a = atan2(w.z, w.x); let c = vec3f(cos(a), 0., sin(a)); let lvl = 5.55 + .02 * sin(a * 5. + t * 1.6);
    s.rough = .06; s.wet = 1.; s.alb = vec3f(.02);
    if (w.y < lvl) {
      let v = normalize(w - u.cam.xyz); let in1 = w + v * .35; let in2 = w + v * .75;
      let murk = noise3(vec3f(in1.x * 1.4, in1.y * .7 - t * .10, in1.z * 1.4)) * .6 + noise3(vec3f(in2.x * 3., in2.y * 1.6 - t * .17, in2.z * 3.)) * .4;
      var body = 9.;
      for (var j = 0; j < 4; j++) {
        let f = f32(j); let o = f * 1.7 + t * .035; let p = in1 - vec3f(cos(o) * TANK, 2.2 + f * .82 + .12 * sin(t * .3 + f), sin(o) * TANK);
        let lean = p.x * .35 * sin(f * 3.); let b = vec3f(p.x, p.y + lean, p.z);
        body = min(body, length(vec3f(b.x, max(abs(b.y) - .26, 0.), b.z)) - .17); body = min(body, length(b - vec3f(0., .50, 0.)) - .11);
        body = min(body, length(vec3f(abs(b.x) - .22 - .12 * b.y, max(abs(b.y + .1) - .3, 0.), b.z)) - .05);
      }
      let lit = smoothstep(1.2, 6., w.y); let shade = smoothstep(-.03, .13, body);
      s.glow = mix(vec3f(.030, .0015, .001), vec3f(.62, .026, .012), lit * (.15 + murk * .75)) * mix(.05, 1., shade) + vec3f(.10, .012, .008) * (1. - smoothstep(.0, .05, abs(w.y - lvl)));
      let hand = noise2(vec2f(a * 9., w.y * 7.)); s.glow *= .7 + .4 * hand;
    } else { s.glow = vec3f(.10, .022, .016) * (.5 + run); s.alb = vec3f(.05, .012, .01) * smoothstep(.4, .7, run); }
  } else if (k == 10) { // meat: fibres, fat and sinew
    let f = i.o * 3.; let grain = noise3(vec3f(f.x * 9., f.y * 1.6, f.z * 9.) + i.col.x * 40.); let m = wrapped(FIBRE, lp * 6. + i.col.xyz, s.n, own, lx * 6., ly * 6.); s.n = normalize(s.n + m.d * 1.1);
    s.alb = i.col.rgb * (.35 + .5 * grain + .75 * m.high); s.alb = mix(s.alb, vec3f(.50, .36, .22), smoothstep(.64, .74, noise3(f * 2.1 + 7.)) * .75);
    s.alb = mix(s.alb, GORE * .7, smoothstep(.45, .7, noise3(f * 1.3))); s.sss = .8; s.rough = m.rough; s.wet = .75 + .25 * m.high;
  } else if (k == 11) { // blood bag: clear vinyl, half full, labelled
    let o = i.o; let tilt = .42 + .03 * sin(t * 2.4 + w.x * 4.); s.rough = .22; s.wet = 1.; s.sss = 1.;
    let film = noise3(vec3f(o.xy * 5., 1.)); let cr = wrapped(CREASE, lp * 3. + i.col.x, s.n, own, lx * 3., ly * 3.); s.n = normalize(s.n + cr.d * .45);
    if (o.y > tilt) { s.alb = mix(vec3f(.30, .24, .21), GORE * 1.6, smoothstep(.35, .7, film)); } else { s.alb = i.col.rgb * (.55 + .5 * smoothstep(-1., tilt, o.y)); s.glow = i.col.rgb * .10; }
    s.alb = mix(s.alb, vec3f(.36, .31, .28), smoothstep(.86, .93, max(abs(o.x), abs(o.y))) * .8);
    if (abs(o.x) < .50 && o.y > -.42 && o.y < .30 && abs(o.z) > .25) {
      s.alb = vec3f(.52, .49, .42) * (.75 + .4 * film); s.glow = vec3f(0.); s.rough = .6; s.wet = .3;
      let l = vec2f(o.x, o.y); if (l.y > .08 && l.y < .24 && abs(l.x) < .42 && h11(floor(l.x * 46.)) > .5) { s.alb = vec3f(.03); }
      if (l.y < .02 && l.y > -.34 && fract(l.y * 14.) < .32 && l.x > -.42 && l.x < .1 + .3 * h11(floor(l.y * 14.))) { s.alb *= .35; }
      s.alb = mix(s.alb, GORE, smoothstep(.56, .64, noise3(o * 4. + i.col.x * 30.)));
    }
  } else if (k == 12) { // an eye, looking down +z
    let e = normalize(i.o); let d = acos(clamp(e.z, -1., 1.)); let a = atan2(e.y, e.x); let v = noise3(e * 7. + 3.);
    s.alb = mix(vec3f(.66, .60, .52), vec3f(.42, .03, .022), saturate(smoothstep(.0, .05, .045 - abs(v - .5)) * smoothstep(.5, 1.3, d) + smoothstep(1.7, 2.6, d)));
    s.alb = mix(s.alb, i.col.rgb * (.4 + .9 * noise2(vec2f(a * 11., d * 5.))), 1. - smoothstep(.46, .50, d)); if (d < .20) { s.alb = vec3f(.004); }
    s.rough = .3; s.wet = 1.; s.sss = .5;
  } else if (k == 13) { // bone, not clean
    let o = i.o * i.size; let n = noise3(o * 55. + i.col.y * 9.); s.alb = vec3f(.52, .45, .33) * (.68 + .5 * n);
    let bl = smoothstep(.42, .62, noise3(o * 19. + 3.) + .1 * n); s.alb = mix(s.alb, GORE * 1.2, bl * .9); let m = wrapped(LEATHER, lp * 9., s.n, own, lx * 9., ly * 9.); s.n = normalize(s.n + m.d * .5); s.rough = m.rough * .85; s.wet = .35 + .6 * bl; s.sss = .4;
  } else if (k == 14) { // sandbags
    let o = i.o * i.size; let p = vec2f(o.x, o.y + o.z) * 1.; let over = w.xz + w.y * vec2f(.6, .8); let wv = sin(p.x * 420.) * sin(p.y * 420.);
    s.alb = vec3f(.20, .165, .115) * i.col.x * (.62 + .6 * fbm2(over * 2. + i.col.x * 9.)) * mix(1., .80 + .28 * wv, saturate(1.2 - max(fq.x, fq.y) * 260.));
    let m = wrapped(CLOTH, w * 4.2, s.n, ONE, dpdx(w) * 4.2, dpdy(w) * 4.2); let f2 = wrapped(CREASE, w * 1.1, s.n, ONE, dpdx(w) * 1.1, dpdy(w) * 1.1); s.n = normalize(s.n + m.d * 1.1 + f2.d * .55); s.alb *= .55 + .7 * m.high; s.rough = m.rough; ao = mix(.4, 1., saturate(s.n.y * .5 + .75)) * ao; s.wet = .10;
    let soak = smoothstep(.52, .66, fbm2(over * .9 + 21.)); s.alb = mix(s.alb, DRY * 1.7, soak); s.wet += soak * .45;
  } else if (k == 16) { // body bags
    let m = wrapped(CREASE, w * 1.6, s.n, ONE, dpdx(w) * 1.6, dpdy(w) * 1.6); s.n = normalize(s.n + m.d * 1.5); s.alb = vec3f(.018, .019, .021); s.rough = m.rough; s.wet = .5; if (abs(i.o.x) < .05) { s.alb = vec3f(.12); s.metal = 1.; }
    let bl = smoothstep(.58, .66, noise3(w * 5.)); s.alb = mix(s.alb, GORE, bl);
  } else if (k == 17) { // the city beyond: gutted, burnt, mostly dark
    let g = vec2f(q.x / 1.7, q.y / 2.7); let id = floor(g) + floor(i.col.y * 90.); let c = fract(g) - .5; let h = h21(id); s.rough = .95; s.alb = vec3f(.052, .048, .045) * (.35 + 1.1 * grime) * (.6 + .6 * run);
    s.alb *= 1. - .45 * smoothstep(.44, .47, abs(c.y)); // slab edges
    if (side) {
      let soot = noise2(vec2f(q.x * 1.1, id.y * 7.)) * smoothstep(-.1, .5, c.y) * step(.55, h21(id + 5.)); s.alb *= 1. - .85 * soot;
      let chew = (noise2(q * 5.) - .5) * .22 * step(.6, h21(id + 9.)); let e = max(abs(c.x) - .27, abs(c.y + .02) - .27) + chew;
      if (e < 0.) { s.alb = vec3f(.004); let bar = min(abs(c.x), abs(c.y + .08)); if (bar < .018 && h < .6) { s.alb = vec3f(.035); } if (h > .978) { s.glow = vec3f(.80, .42, .16) * .40 * step(.018, bar) * (.6 + .6 * noise2(q * 3.)); } } else if (e < .035) { s.alb *= .5; }
    }
  } else if (k == 19) { // polymer and rubber
    let f = i.o * i.size; let m = wrapped(LEATHER, lp * 14., s.n, own, lx * 14., ly * 14.); s.n = normalize(s.n + m.d * .7 * kk); s.rough = m.rough; s.alb *= (.8 + .4 * noise3(f * 30.)) * (.7 + .45 * m.high);
    let bl = smoothstep(.68, .74, noise3(f * 21. + 5.) + (noise3(f * 90.) - .5) * .16); s.alb = mix(s.alb, GORE * .55, bl); s.wet = bl * .8;
  } else if (k == 20) { // a scrap of skin: one side of it was never meant to be seen
    let inner = i.o.z < 0.; let f = i.o * i.size; let edge = smoothstep(.72, .98, length(i.o.xy) + (noise3(f * 90. + i.col.x) - .5) * .35);
    let pm = wrapped(LEATHER, lp * 15., s.n, own, lx * 15., ly * 15.); s.n = normalize(s.n + pm.d * .5);
    let hide = i.col.rgb * (.72 + .45 * noise3(f * 60.)); s.alb = mix(select(hide, mix(vec3f(.30, .045, .035), vec3f(.44, .30, .19), smoothstep(.55, .8, noise3(f * 75. + 4.)) * .6), inner), GORE * 1.5, saturate(edge * .9 + smoothstep(.50, .64, noise3(f * 42. + 8. + i.o.y)) * .85));
    s.sss = .9; s.rough = .5; s.wet = select(.12, .45, inner || edge > .4);
  } else if (k == 8) { s.alb *= .55 + .8 * grime; s.rough = .9; if (!side && w.y > 1.) { s.wet = .5; } let a = map(CONCRETE, q * .8, dx * .8, dy * .8); s.n = normalize(s.n + (tx * a.x + ty * a.y) * .9); s.rough = a.z; s.alb *= .7 + .45 * a.w; }
  else if (k == 9) { s.wet = i.mat.y; s.sss = .6; }
  if (u.misc.y > .01 && i.mat.w < .5 && k > 1 && k < 20 && k != 7 && k != 17 && k != 9 && k != 12 && !roofed(w)) { // blood rain on everything else: down the sides, pooled on top
    let film = u.misc.y * mix(smoothstep(.40, .56, fbm2(w.xz * 1.9 + 23.)) * .85, smoothstep(.54, .72, run + .12 * noise2(vec2f(along, w.y) * 2.)), smoothstep(.80, .35, an.y)) * .85;
    s.alb = mix(s.alb, GORE * .85, film); s.metal *= 1. - film; s.wet = max(s.wet, film * .8);
  }
  let c = light(s, w, ao); if (i.mat.w > .5) { hazy *= .35; return write(c, s, vec2f(0.)); }
  return write(c, s, here(w) - before(w - i.vel * u.pcam.w));
}

// ---- bodies ----------------------------------------------------------------------------------

fn smin(a: f32, b: f32, k: f32) -> f32 { let h = max(k - abs(a - b), 0.) / k; return min(a, b) - h * h * k * .25; }
fn smax(a: f32, b: f32, k: f32) -> f32 { return -smin(-a, -b, k); }
fn rbox(p: vec3f, b: vec3f, r: f32) -> f32 { let q = abs(p) - b + r; return length(max(q, vec3f(0.))) + min(max(q.x, max(q.y, q.z)), 0.) - r; }
fn ell(p: vec3f, r: vec3f) -> f32 { let a = length(p / r); return a * (a - 1.) / max(length(p / (r * r)), 1e-4); }
fn into(p: vec3f, o: vec3f, r: vec3f, up: vec3f, f: vec3f) -> vec3f { let q = p - o; return vec3f(dot(q, r), dot(q, up), dot(q, f)); }

/// A skinned head: x right, y up, z out of the face. Nothing has lids or lips.
fn skull(q: vec3f, open: bool) -> f32 {
  let m = vec3f(abs(q.x), q.yz);
  var d = smin(ell(q - vec3f(0., .036, -.012), vec3f(.080, .094, .100)), rbox(q - vec3f(0., -.036, .036), vec3f(.047, .060, .050), .034), .045);
  d = smin(d, length(m - vec3f(.050, -.020, .058)) - .019, .022);
  d = smin(d, rbox(q - vec3f(0., -.103, .042), vec3f(.040, .020, .042), .018), .020);
  d = smax(d, -(length((m - vec3f(.031, .000, .094)) * vec3f(1., 1.2, 1.)) - .0225), .010);
  let lid = m - vec3f(.031, .000, .078); d = smin(d, length(vec2f(length(lid.xy * vec2f(.92, 1.25)) - .0195, lid.z + lid.x * .25)) - .0048, .007); // the muscle round the eye
  d = smin(d, rbox(m - vec3f(.027, .026, .079 - max(m.x - .016, 0.) * .85), vec3f(.024, .0055, .0075), .0055), .014);
  d = smax(d, -ell(q - vec3f(0., -.034, .092), vec3f(.012, .019, .018)), .008);
  d = smax(d, -rbox(q - vec3f(0., -.0745, .094), vec3f(.030, .015, .024), .006), .008);
  if (open) { d = smax(d, -(length(q - vec3f(.045, .115, .03)) - .066), .012); d = min(d, length(q - vec3f(.012, .062, .0)) - .060 + .005 * sin(q.x * 190. + 3. * sin(q.z * 120.)) * sin(q.z * 160.)); }
  return d;
}
fn eyes(q: vec3f) -> f32 { return length(vec3f(abs(q.x), q.yz) - vec3f(.031, .000, .0675)) - .0166; }
fn teeth(q: vec3f) -> f32 { return rbox(q - vec3f(0., -.0745, .064), vec3f(.030, .0165, .016), .010) + .0016 * cos(q.x * 700.) * step(.05, q.z); }
fn helmet(q: vec3f) -> f32 {
  let m = vec3f(abs(q.x), q.yz); let cut = .026 + clamp(q.z * .42, -.055, .030);
  var d = smax(ell(q - vec3f(0., .040, -.014), vec3f(.119, .118, .139)), cut - q.y, .008);
  d = min(d, rbox(q - vec3f(0., .098, .114), vec3f(.017, .024, .014), .005)); d = min(d, rbox(m - vec3f(.114, .046, -.004), vec3f(.008, .010, .052), .003));
  return min(d, rbox(m - vec3f(.092, -.014, -.008), vec3f(.017, .036, .028), .015));
}
/// The face that goes over it, while there is one: lids, a nose, a mouth kept shut.
fn face(q: vec3f, open: bool) -> f32 {
  let m = vec3f(abs(q.x), q.yz);
  var d = smin(ell(q - vec3f(0., .036, -.012), vec3f(.0835, .0975, .1035)), rbox(q - vec3f(0., -.037, .036), vec3f(.0505, .063, .053), .037), .045);
  d = smin(d, length(m - vec3f(.049, -.022, .056)) - .0225, .028); d = smin(d, rbox(q - vec3f(0., -.105, .043), vec3f(.030, .018, .044), .017), .024);
  d = smin(d, rbox(m - vec3f(.027, .026, .082 - max(m.x - .016, 0.) * .85), vec3f(.026, .0075, .0085), .0075), .020);
  let nz = q - vec3f(0., .012, .092); let nt = saturate(-nz.y / .040); d = smin(d, length(nz - vec3f(0., -.040, .021) * nt) - mix(.0065, .0105, nt), .012); d = smin(d, length(m - vec3f(.0105, -.030, .101)) - .0062, .007); d = smax(d, -(length(m - vec3f(.0058, -.0375, .108)) - .0030), .003);
  let lip = q - vec3f(0., -.0745 - q.x * q.x * 3., .089 - q.x * q.x * 7.); d = smin(d, length(vec3f(lip.x * .30, (abs(lip.y) - .0058) * 1.1, lip.z)) - .0072, .006); d = smax(d, -(length(vec2f(lip.y, lip.z - .009)) - .0017 - .003 * step(abs(q.x), .0)), .003);
  d = smax(d, -ell(m - vec3f(.031, .000 + (m.x - .031) * .12, .090), vec3f(.0165, .0088, .024)), .0035);
  let ear = m - vec3f(.086, -.004, -.012); d = smin(d, max(ell(ear, vec3f(.010, .031, .019)), -ell(ear - vec3f(.009, .003, .003), vec3f(.007, .020, .010))), .006);
  if (open) { d = smax(d, -(length(q - vec3f(.045, .115, .03)) - .066), .012); }
  return d;
}
fn carrier(q: vec3f) -> f32 {
  let m = vec3f(abs(q.x), q.yz);
  var d = rbox(vec3f(q.x, q.y + .075, abs(q.z) - .112), vec3f(.128, .150, .024), .020);
  d = smin(d, rbox(q + vec3f(0., .130, 0.), vec3f(.166, .070, .105), .040), .012);
  d = min(d, rbox(m - vec3f(.092, .092, 0.), vec3f(.026, .014, .118), .010));
  let x = clamp(round(q.x / .078), -1., 1.) * .078;
  d = min(d, rbox(q - vec3f(x, -.140, .158), vec3f(.033, .058, .024), .010)); d = min(d, rbox(q - vec3f(-.088, .012, .148), vec3f(.020, .045, .016), .006));
  return min(d, rbox(q - vec3f(0., -.03, -.158), vec3f(.095, .115, .030), .018));
}
fn capsule(a: vec4f, b: vec4f, p: vec3f) -> vec2f {
  let pa = p - a.xyz; let ba = b.xyz - a.xyz; let h = saturate(dot(pa, ba) / max(dot(ba, ba), 1e-6));
  return vec2f(length(pa - ba * h) - mix(a.w, fract(b.w), h) * (1. + .20 * sin(h * PI)), h);
}
/// How far inside a hole in the skin `p` is; below zero there is still skin.
fn bare(id: u32, p: vec3f) -> f32 {
  if (men[id].wound.w > .5) { return .05; }
  var b = -1.; let cr = men[id].cr.xyz; let cu = men[id].cu.xyz; let cf = cross(cu, cr);
  for (var left = holed; left != 0u; left &= left - 1u) {
    let i = firstTrailingBit(left); let h = men[id].holes[i]; let o = p - h.xyz; if (dot(o, o) > h.w * h.w * 4.) { continue; }
    let q = vec3f(dot(o, cr), dot(o, cu), dot(o, cf)) / h.w; let f = f32(i) * 2.1 + h.w * 90.;
    b = max(b, h.w * (1. + .20 * sin(q.x * 4.1 + f) * sin(q.y * 3.7 - f) * sin(q.z * 4.3 + 1.) + .13 * sin(q.x * 11. - f) * sin(q.y * 9. + f) - length(q)));
  }
  return b;
}
/// Which limbs (one bit each), head and chest this pixel's ray comes near enough to matter, and where along it.
var<private> limbs: u32 = 0u; var<private> heady = false; var<private> chesty = false; var<private> holed: u32 = 0u;
fn narrow(id: u32, ro: vec3f, rd: vec3f, px: f32, near: bool) -> vec2f {
  var span = vec2f(1e5, -1e5); let slack = select(.070, .036, near);
  for (var i = 0u; i < u32(men[id].info.x); i++) {
    let a = men[id].caps[i * 2u]; let b = men[id].caps[i * 2u + 1u]; let oa = a.xyz - ro; let ba = b.xyz - a.xyz; let ta = dot(oa, rd); let tb = ta + dot(ba, rd);
    let A = oa - rd * ta; let B = ba - rd * (tb - ta); let c = A + B * saturate(-dot(A, B) / max(dot(B, B), 1e-9)); let r = max(a.w, fract(b.w)) * 1.2 + slack + px * max(ta, tb) * 1.7;
    if (dot(c, c) < r * r) { limbs |= 1u << i; span = vec2f(min(span.x, min(ta, tb) - r), max(span.y, max(ta, tb) + r)); }
  }
  let hd = men[id].head; if (hd.w > .5) { let o = hd.xyz - ro; let t = dot(o, rd); let c = o - rd * t; let r = .235 + px * t * 1.7; if (dot(c, c) < r * r) { heady = true; span = vec2f(min(span.x, t - r), max(span.y, t + r)); } }
  let ch = men[id].chest; if (ch.w > .5) { let o = ch.xyz - men[id].cu.xyz * .06 - ro; let t = dot(o, rd); let c = o - rd * t; let r = .32 + px * t * 1.7; if (dot(c, c) < r * r) { chesty = true; span = vec2f(min(span.x, t - r), max(span.y, t + r)); } }
  for (var i = 0u; i < 8u; i++) { let h = men[id].holes[i]; if (h.w <= 0.) { break; } let o = h.xyz - ro; let c = o - rd * dot(o, rd); if (dot(c, c) < (h.w * 2. + .06) * (h.w * 2. + .06)) { holed |= 1u << i; } }
  return span;
}
fn shape(id: u32, p: vec3f) -> f32 {
  var d = 1e5; let near = men[id].info.w > .5; let k = select(.045, .016, near); let s = men[id].info.y;
  for (var left = limbs; left != 0u; left &= left - 1u) {
    let i = firstTrailingBit(left); let b = men[id].caps[i * 2 + 1]; var c = capsule(men[id].caps[i * 2], b, p).x; let m = floor(b.w);
    if (m == 5.) { c += .010 * sin(p.x * 91. + s) * sin(p.y * 83.) * sin(p.z * 97. + s); }
    if (m == 1. && !near) { let a = men[id].caps[i * 2].xyz; let y = length(p - a); c += .0022 * sin(y * 61. + 5. * sin(p.x * 33. + p.z * 29. + s)) * smoothstep(.0, .08, y); }
    if (m == 3. || m == 4.) { d = smin(d, c, .008); } else { d = smin(d, c, k); }
  }
  if (!near) { d += .0035 * sin(p.x * 43. + s) * sin(p.y * 37. - s) * sin(p.z * 41.); }
  let hd = men[id].head; var gone = -1.; var lift = 0.; if (d < .03 || (heady && dot(p - hd.xyz, p - hd.xyz) < .03)) { let e = bare(id, p); gone = smoothstep(-.001, .004, e); lift = exp(-abs(e + .0025) * 260.) * select(.0045, .0020, near); d += select(.0065, .0028, near) * gone - lift; } // the edge curls up
  if (heady) {
    let hr = men[id].hr.xyz; let hf = men[id].hf.xyz; let q = into(p, hd.xyz, hr, cross(hr, hf), hf); let l = length(q - vec3f(0., .02, 0.));
    if (l > .27) { d = min(d, l - .19); } else { d = smin(d, min(skull(q, hd.w > 2.5), face(q, hd.w > 2.5) + .03 * max(gone, 0.) - lift), .014); d = min(d, min(eyes(q), teeth(q))); if (hd.w < 1.5) { d = min(d, helmet(q)); } }
  }
  let ch = men[id].chest;
  if (chesty) {
    let cr = men[id].cr.xyz; let cu = men[id].cu.xyz; let q = into(p, ch.xyz, cr, cu, cross(cu, cr)); let l = length(q + vec3f(0., .06, 0.));
    if (l > .40) { d = min(d, l - .30); } else { d = min(d, carrier(q)); }
  }
  return d;
}
struct ManV { @builtin(position) pos: vec4f, @location(0) w: vec3f, @location(1) @interpolate(flat) id: u32 }
@vertex fn man_vs(@builtin(vertex_index) vi: u32, @builtin(instance_index) ii: u32) -> ManV {
  var o: ManV; o.w = mix(men[ii].lo.xyz, men[ii].hi.xyz, verts[vi].p.xyz + .5); o.id = ii; o.pos = clip(o.w, 0.); return o;
}
struct ManF { @location(0) col: vec4f, @location(1) g: vec4f, @location(2) mv: vec4f, @builtin(frag_depth) z: f32 }
@fragment fn man_fs(i: ManV) -> ManF {
  dither = ign(i.pos.xy); let id = i.id; let lo = men[id].lo; let hi = men[id].hi; let info = men[id].info; let hd = men[id].head; let wound = men[id].wound; let near = info.w > .5;
  let ro = u.cam.xyz; let rd = normalize(i.w - ro); let inv = 1. / rd;
  let a = (lo.xyz - ro) * inv; let b = (hi.xyz - ro) * inv; let mn = min(a, b); let mx = max(a, b);
  let px = u.up.w * 2. / u.screen.y; let span = narrow(id, ro, rd, px, near); var none: ManF; if (span.y < span.x) { discard; return none; } // `discard` alone hides the pixel but carries on working
  var t = max(max(max(mn.x, max(mn.y, mn.z)), .02), span.x); let far = min(min(mx.x, min(mx.y, mx.z)), span.y);
  var best = 1e5; var bt = t;
  for (var k = 0; k < select(96, 120, near); k++) {
    if (t >= far) { break; }
    let d = shape(id, ro + rd * t); if (d / t < best) { best = d / t; bt = t; }
    if (d < max(.00035, px * t * .25)) { break; }
    t += max(d * .86, .0004);
  }
  let cov = 1. - smoothstep(.2, 1.6, (best - .0016 / bt) / px); if (cov < mix(.12, .88, dither)) { discard; return none; } // edges fade by pixels; the next few frames average them
  let p = ro + rd * bt; let e = vec2f(1., -1.) * max(.0012, px * bt * .6);
  var n = normalize(e.xyy * shape(id, p + e.xyy) + e.yyx * shape(id, p + e.yyx) + e.yxy * shape(id, p + e.yxy) + e.xxx * shape(id, p + e.xxx));

  // What is it? Whichever part is closest wins.
  let cr = men[id].cr.xyz; let cu = men[id].cu.xyz; let cf = cross(cu, cr); let seed = info.y; let foe = lo.w > .5; let fine = exp(-bt * .16);
  var m = 0.; var bestd = 1e5; var h = 0.; var ci = 0; var ax = vec3f(0, 1, 0); var root = p;
  for (var left = limbs; left != 0u; left &= left - 1u) {
    let k = i32(firstTrailingBit(left)); let c1 = men[id].caps[k * 2 + 1]; let c0 = men[id].caps[k * 2]; let c = capsule(c0, c1, p);
    if (c.x < bestd) { bestd = c.x; h = c.y; m = floor(c1.w); ci = k; root = c0.xyz; ax = normalize(c1.xyz - c0.xyz + vec3f(0., 1e-5, 0.)); }
  }
  let hole = bare(id, p); var q = vec3f(0.); var g = vec3f(0.);
  if (heady) {
    let hr = men[id].hr.xyz; let hf = men[id].hf.xyz; q = into(p, hd.xyz, hr, cross(hr, hf), hf);
    if (length(q) < .3) {
      let sk = skull(q, hd.w > 2.5); if (sk < bestd + .003) { bestd = sk; m = select(10., 11., hd.w > 2.5 && length(q - vec3f(.045, .115, .03)) < .072); ax = cross(hr, hf); root = hd.xyz; }
      if (men[id].wound.w < .5) { let fa = face(q, hd.w > 2.5) + .03 * smoothstep(-.001, .004, hole); if (fa < bestd) { bestd = fa; m = 14.; ax = cross(hr, hf); root = hd.xyz; } }
      let ey = eyes(q); if (ey < bestd) { bestd = ey; m = 8.; } let te = teeth(q); if (te < bestd) { bestd = te; m = 9.; }
      if (hd.w < 1.5) { let he = helmet(q); if (he < bestd) { bestd = he; m = select(6., 12., q.y < .02 && abs(q.x) > .07); } }
    }
  }
  if (chesty) { g = into(p, men[id].chest.xyz, cr, cu, cf); if (length(g) < .5) { let c = carrier(g); if (c < bestd) { bestd = c; m = 7.; } } }

  // Coordinates that ride with the body: along the limb, and round it.
  let rel = p - root; let along = dot(rel, ax); let off = rel - ax * along; let loc = vec3f(dot(off, cr), dot(off, cu), dot(off, cf));
  let fib = loc * 150. + (ax.x + ax.y * 1.7) + along * 9. + f32(ci) * 3.7; let body = vec3f(dot(rel, cr), dot(rel, cu), dot(rel, cf)) + f32(ci) * .37 + seed;
  // The limb's own frame, so weave and fibre run along it, and how fast that changes from pixel to pixel.
  let lz = normalize(cross(ax, select(cr, cf, abs(dot(ax, cr)) > .8))); var limb = mat3x3f(cross(ax, lz), ax, lz); var lm = vec3f(dot(off, limb[0]), along, dot(off, limb[2])) + f32(ci) * .37 + seed; if (m >= 10. && m != 12.) { limb = mat3x3f(men[id].hr.xyz, ax, men[id].hf.xyz); lm = q + seed; } let sp = px * bt; let gxl = vec3f(sp * .8); let gyl = vec3f(-sp * .8, sp * .8, sp * .8);
  let blood = select(vec3f(.108, .0075, .0062), vec3f(.066, .0055, .0095), foe);
  let rag = (noise3(body * 47.) - .5) * .20 + (noise3(body * 121.) - .5) * .12; // ragged edges for stains and tears
  let wetness = smoothstep(.44, .62, noise3(vec3f(body.x * 11., body.y * 4.5, body.z * 11.)) + rag + wound.x * .28);
  var s = Surf(vec3f(0.), n, .5, 0., vec3f(0.), 0., 0.);
  // Under the cloth there is skin, and under the skin there is meat.
  if (m == 0. && hole < 0.) { m = 13.; }
  if (m == 1.) { if (hole > .010) { m = 0.; } else if (hole > -.004 || noise3(body * 9. + 40.) + rag * .7 + wound.x * .12 > .76) { m = 13.; } }
  if (m >= 13.) {
    var tone = select(vec3f(.36, .235, .185), vec3f(.262, .270, .268), foe) * (.80 + .35 * h11(seed)); let mott = noise3(lm * 26.); let deep = noise3(lm * 9. + 3.);
    tone *= .80 + .38 * mott; tone = mix(tone, tone * select(vec3f(1.10, .70, .64), vec3f(.80, .74, .86), foe), smoothstep(.45, .75, deep) * .7);
    tone = mix(tone, tone * vec3f(.52, .50, .72), smoothstep(.030, .0, abs(noise3(lm * 15. + 9.) - .5)) * .55); // veins
    if (m == 14.) {
      let ey = length(vec2f(abs(q.x) - .031, (q.y + .004) * 1.25)); tone *= mix(vec3f(1.), select(vec3f(.50, .24, .26), vec3f(.34, .27, .38), foe), smoothstep(.034, .016, ey) * step(.03, q.z));
      let ly = q.y + .0745 + q.x * q.x * 3.; tone = mix(tone, tone * select(vec3f(.80, .30, .28), vec3f(.52, .38, .50), foe), smoothstep(.0135, .0105, abs(ly)) * smoothstep(.028, .022, abs(q.x)) * step(.06, q.z)); tone *= 1. - .85 * smoothstep(.0022, .0006, abs(ly)) * smoothstep(.028, .022, abs(q.x)) * step(.06, q.z);
      tone *= 1. - .35 * smoothstep(-.045, -.075, q.y) * smoothstep(.45, .6, noise3(q * 700.)); // stubble
    }
    let pm = wrapped(LEATHER, lm * 34., n, limb, gxl * 34., gyl * 34.); let wr = wrapped(CREASE, lm * 3.2, n, limb, gxl * 3.2, gyl * 3.2); n = normalize(n + pm.d * .30 * fine + wr.d * .28); tone *= .74 + .22 * pm.high + .16 * wr.high;
    // Sore round the edges, and running.
    let sore = smoothstep(-.030, -.002, hole); tone = mix(tone, blood * 1.7, sore * .75); tone = mix(tone, tone * vec3f(.55, .38, .62), smoothstep(-.060, -.018, hole) * (1. - sore) * .8); var run = 0.;
    for (var k = 0; k < 8; k++) { let o = men[id].holes[k]; if (o.w <= 0.) { break; } let w = p - o.xyz; if (w.y > 0. || w.y < -.42) { continue; } let sd = dot(w, cr) - dot(w, cf) * .6; let wv = sd + .006 * sin(w.y * 55. + f32(k)); run = max(run, smoothstep(o.w * .9, o.w * .3, length(vec2f(dot(w, cr), dot(w, cf))) * .6) * smoothstep(.50, .62, noise2(vec2f(wv * 95. + f32(k) * 7., w.y * 2.))) * smoothstep(-.42, -.02, w.y + .22 * h11(floor(wv * 95.) + f32(k)))); }
    let spat = smoothstep(.78, .85, noise3(body * 24.) + rag * .8 + wound.x * .22); let stain = saturate(max(run, spat)); tone = mix(tone, blood, stain * .92);
    s.alb = tone; s.sss = .55; s.rough = mix(.42 + .30 * pm.rough, .4, stain); s.wet = max(.10 + .12 * smoothstep(.5, .7, deep), max(stain, sore) * .85);
  } else if (m == 0. || m == 5. || m == 10.) { // muscle: bundles of fibre, tendon near the joints, fascia over it
    let f1 = noise3(fib); let f2 = noise3(fib * vec3f(.33)); let sheet = noise3(body * 13. + 5.);
    s.alb = mix(vec3f(.115, .010, .010), vec3f(.36, .050, .038), f1 * .55 + f2 * .45);
    if (foe) { s.alb = mix(s.alb, vec3f(.10, .045, .070), .62); }
    let sinew = select(max(smoothstep(.13, .0, h), smoothstep(.87, 1., h)), smoothstep(.45, .7, noise3(vec3f(q.x * 60., q.y * 13., q.z * 30.))) * .6, m == 10.);
    s.alb = mix(s.alb, vec3f(.46, .34, .26) * (.6 + .6 * f1), saturate(sinew * .65 * step(m, 4.) + select(0., sinew, m == 10.)));
    s.alb = mix(s.alb, vec3f(.44, .31, .19), smoothstep(.66, .76, sheet) * .7); s.alb = mix(s.alb, select(vec3f(.12, .008, .012), vec3f(.045, .02, .09), foe), smoothstep(.022, .0, abs(noise3(body * 17.) - .5)) * .75);
    let fm = wrapped(FIBRE, lm * 5.2, n, limb, gxl * 5.2, gyl * 5.2); n = normalize(n + fm.d * 1.25); s.alb *= .50 + .85 * fm.high;
    if (m == 5.) { s.alb = mix(s.alb * .7, blood * 1.1, .55); s.alb = mix(s.alb, vec3f(.52, .38, .20), smoothstep(.62, .70, noise3(body * 60.)) * .7); }
    s.alb = mix(s.alb, blood, wetness * .80); s.sss = .9; s.rough = fm.rough; s.wet = (.30 + .70 * wetness) * (.35 + .5 * noise3(body * 52.) + .35 * fm.high);
    if (m == 10.) { let sock = smoothstep(.026, .014, length(vec2f(abs(q.x) - .031, q.y))) * step(.02, q.z); s.alb *= 1. - .82 * sock; let mouth = smoothstep(.030, .016, abs(q.y + .0745)) * step(abs(q.x), .040) * step(.05, q.z); s.alb = mix(s.alb, blood * .5, mouth); s.alb = mix(s.alb, blood, smoothstep(.45, .6, noise3(vec3f(q.x * 55., q.y * 9., 2. + seed))) * step(q.y, -.0) * .8); }
  } else if (m == 1. || m == 2. || m == 7. || m == 6. || m == 12.) { // cloth, leather, webbing, helmet
    let dark = !foe; var tone = select(vec3f(.27, .255, .215), vec3f(.040, .043, .040), dark); let fold = noise3(vec3f(body.x * 8., body.y * 21., body.z * 8.));
    if (m == 1.) {
      tone *= .62 + .75 * fold; n = normalize(n - (vec3f(noise3(body * vec3f(9., 24., 9.) + vec3f(.4, 0, 0)), noise3(body * vec3f(9., 24., 9.) + vec3f(0, .4, 0)), noise3(body * vec3f(9., 24., 9.) + vec3f(0, 0, .4))) - fold) * 1.1); s.rough = .95;
      tone *= 1. - .6 * smoothstep(-.014, -.004, hole);
      let band = f32(ci) ; if (h > .30 && h < .62 && men[id].cr.w > .5 && (band == men[id].cr.w || band == men[id].cu.w)) { tone = select(vec3f(.30, .012, .012), vec3f(.075, .115, .24), foe) * (.6 + .7 * fold); s.wet = 0.; s.sss = 0.; }
    } else if (m == 2.) { tone = vec3f(.030, .024, .020) * (.7 + .7 * fold); s.rough = .55; if (near) { tone *= 1. + .4 * noise3(loc * 300.); } }
    else if (m == 6.) { // helmet cover, stencilled band
      tone *= .75 + .5 * noise3(q * 46.); s.rough = .78; if (abs(q.y - .062) < .011) { tone = select(vec3f(.24, .012, .012), vec3f(.07, .11, .23), foe); }
      let hole = length(q.xy - vec2f(h11(seed) * .1 - .05, .085)); if (hole < .009 && q.z > 0. && wound.x > .4) { tone = vec3f(.004); } if (abs(q.y - .098) < .03 && abs(q.x) < .02 && q.z > .1) { tone = vec3f(.02); s.metal = .8; s.rough = .4; }
    } else if (m == 12.) { tone = vec3f(.022); s.rough = .7; }
    else { let rows = smoothstep(.30, .40, abs(fract(g.y * 26.) - .5)); tone *= (.62 + .5 * rows) * (.8 + .4 * fold); s.rough = .9; if (abs(g.x) < .135 && abs(g.y - .035) < .018 && g.z > .1) { tone = select(vec3f(.26, .012, .012), vec3f(.07, .11, .23), foe); } }
    if (s.sss < .1) { let hide = m == 2. || m == 12.; let cm = wrapped(select(CLOTH, LEATHER, hide), lm * select(9., 7., hide), n, limb, gxl * 9., gyl * 9.); n = normalize(n + cm.d * select(1.2, .8, hide)); tone *= .55 + .7 * cm.high; if (s.metal < .5) { s.rough = mix(s.rough, cm.rough, .8); } }
    let soak = smoothstep(.60, .76, noise3(body * vec3f(7., 4., 7.) + 11.) + rag + wound.x * .32); tone = mix(tone, blood * mix(.35, .75, fold) * select(1., .55, m == 6.), soak * .90); s.wet = max(s.wet, soak * .42 * noise3(body * 33.) * 1.5);
    s.alb = tone; s.wet = max(s.wet, .16);
  } else if (m == 3.) { let r = sin(along * 150. + sin(body.x * 60.)); s.alb = mix(vec3f(.40, .17, .14), vec3f(.26, .035, .04), .5 + .5 * r); s.alb = mix(s.alb, blood, wetness * .6); s.sss = 1.; s.rough = .4; s.wet = 1.; n = normalize(n - ax * r * .16); }
  else if (m == 4.) { s.alb = mix(vec3f(.55, .47, .34), blood, smoothstep(.35, .65, noise3(body * 38.)) * .8); s.rough = .45; s.wet = .8; s.sss = .4; }
  else if (m == 11.) { s.alb = mix(vec3f(.42, .16, .15), blood, smoothstep(.4, .65, noise3(q * 60.))); s.sss = 1.; s.wet = 1.; s.rough = .4; }
  else if (m == 9.) { let gap = smoothstep(.55, .95, cos(q.x * 700.)); s.alb = mix(vec3f(.50, .43, .27), vec3f(.10, .01, .008), max(gap, max(smoothstep(.008, .014, abs(q.y + .0745)), 1. - smoothstep(.0006, .0022, abs(q.y + .0745))))); s.rough = .35; s.wet = .9; }
  else if (m == 8.) {
    let c = vec3f(sign(q.x) * .031, .000, .0675); let l = normalize(q - c); let look = normalize(vec3f(sin(seed * 5. + u.cam.w * .7) * .10, -.02, 1.)); let ed = acos(clamp(dot(l, look), -1., 1.));
    s.alb = mix(vec3f(.44, .37, .29), vec3f(.26, .014, .012), saturate(smoothstep(.07, .0, abs(noise3(l * 9. + seed) - .5)) * smoothstep(.30, .8, ed) + smoothstep(.55, 1.05, ed)));
    s.alb = mix(s.alb, select(vec3f(.30, .15, .05), vec3f(.30, .42, .50), foe), 1. - smoothstep(.36, .41, ed)); if (ed < .17) { s.alb = vec3f(.003); } s.rough = .2; s.wet = 1.;
  }
  s.n = n; if (wound.y > 0.) { s.alb = mix(s.alb, blood * 1.4, wound.y * .5 * step(.35, noise3(body * 14.))); s.wet = max(s.wet, wound.y); }
  if (wound.z > 0.) { s.alb *= mix(1., .60, saturate(wound.z / 14.)); }
  var c = light(s, p, mix(.42, 1., saturate((p.y - info.z) * 1.2)) * (.72 + .28 * saturate(n.y + .6)));
  let rim = pow(1. - saturate(dot(n, -rd)), 3.); c += vec3f(.5, .8, .9) * rim * hi.w * .7;
  // Where this bit of the body was a frame ago: ride back along the limb, head or chest it belongs to.
  var pw = p; let was = i32(men[id].hr.w) - 1;
  if (was >= 0 && !near) {
    if (m == 6. || (m >= 8. && m != 13.)) { pw = p - hd.xyz + past[was].head.xyz; } else if (m == 7.) { pw = p - men[id].chest.xyz + past[was].chest.xyz; }
    else if (past[was].info.x == info.x) { pw = p - mix(men[id].caps[ci * 2].xyz, men[id].caps[ci * 2 + 1].xyz, h) + mix(past[was].caps[ci * 2].xyz, past[was].caps[ci * 2 + 1].xyz, h); }
  }
  let d = dot(p - ro, u.fwd.xyz); var o: ManF; let w = write(c, s, select(here(p) - before(pw), vec2f(0.), near)); o.col = w.col; o.g = w.g; o.mv = w.mv;
  if (near) { o.mv.w *= .35; o.z = .5 + .5 * u.fwd.w / d; } else { o.z = u.fwd.w / d; }
  o.z = clamp(o.z, 0., 1.); return o;
}
// Shadows only need the silhouette, so each capsule casts as a stretched ball, and the last slot as the head.
@vertex fn man_shadow(@builtin(vertex_index) vi: u32, @builtin(instance_index) ii: u32) -> @builtin(position) vec4f {
  let id = ii / CAPS; let c = ii % CAPS; let p = verts[vi].p.xyz;
  if (men[id].info.w > .5) { return vec4f(9., 9., 9., 1.); }
  if (c == CAPS - 1u && men[id].head.w > .5) { return sunclip(men[id].head.xyz + p * .125); }
  if (c >= u32(men[id].info.x)) { return vec4f(9., 9., 9., 1.); }
  let a = men[id].caps[c * 2u]; let b = men[id].caps[c * 2u + 1u]; let ax = b.xyz - a.xyz; let l = length(ax);
  var y = vec3f(0, 1, 0); if (l > 1e-4) { y = ax / l; }
  let x = normalize(cross(y, select(vec3f(1, 0, 0), vec3f(0, 0, 1), abs(y.x) > .8))); let z = cross(x, y); let o = x * p.x + y * p.y + z * p.z;
  if (p.y > 0.) { return sunclip(b.xyz + o * fract(b.w) * 1.15); }
  return sunclip(a.xyz + o * a.w * 1.15);
}

// ---- blood on things -------------------------------------------------------------------------

fn corner(vi: u32) -> vec2f { return vec2f(select(0., 1., vi == 1u || vi == 2u || vi == 4u), select(0., 1., vi == 2u || vi == 4u || vi == 5u)); }
struct DecV {
  @builtin(position) pos: vec4f, @location(0) w: vec3f, @location(1) uv: vec2f,
  @location(2) @interpolate(flat) n: vec3f, @location(3) @interpolate(flat) r: vec3f, @location(4) @interpolate(flat) info: vec4f,
}
@vertex fn decal_vs(@builtin(vertex_index) vi: u32, @builtin(instance_index) ii: u32) -> DecV {
  let d = decals[ii]; let q = corner(vi) * 2. - 1.; let n = d.n.xyz; let age = u.cam.w - d.info.z;
  var r = normalize(cross(n, select(vec3f(0, 1, 0), vec3f(1, 0, 0), abs(n.y) > .9))); var t = cross(n, r); if (t.y < 0.) { t = -t; r = -r; }
  if (abs(n.y) > .9) { let a = d.info.x * 1.7; let r0 = r; r = r * cos(a) + t * sin(a); t = t * cos(a) - r0 * sin(a); } // floors have no up
  var sz = d.pos.w * min(1., .4 + age * 7.) * .5; if (d.info.w > .5) { sz = d.pos.w * .5 * (1. - .85 * exp(-age * .42)); } var o: DecV;
  o.w = d.pos.xyz + (r * q.x + t * q.y) * sz + n * (.004 + .007 * h11(d.info.x)); o.uv = q; o.n = n; o.r = r; o.info = d.info;
  o.pos = clip(o.w, 0.); return o;
}
/// How deep the blood lies at `p`, negative where there is none. Worked out once for each of a few dozen shapes, and kept in `stains`.
fn splat(p: vec2f, seed: f32) -> f32 {
  let warp = (vec2f(noise2(p * 5. + seed), noise2(p * 5. - seed)) - .5) * .16 + (vec2f(noise2(p * 17. + seed), noise2(p * 17. - seed)) - .5) * .045;
  let v = p + warp; let r = length(p); let c = p / max(r, 1e-4); var d = -1.;
  for (var i = 0; i < 4; i++) { // a few puddles run together
    let f = f32(i); let o = (vec2f(h11(seed + f * 2.3), h11(seed * 1.9 + f)) - .5) * .42; d = max(d, .07 + .17 * h11(seed * 3.1 + f) * h11(f + seed) - length(v - o) * (.8 + .3 * h11(f + seed * 5.)));
  }
  let spine = noise2(c * 15. + seed * 1.7); d = max(d, .12 + .42 * pow(spine, 7.) - r); // hair-thin spines
  let a = atan2(p.y, p.x) / 6.2832 + .5; let l = log(max(r, .02));
  for (var i = 0; i < 3; i++) { // satellites, stretched the way they flew
    let ring = f32(i32(array<i32, 3>(13, 29, 61)[i])); let k = ring * .42; let q = vec2f(a * ring, l * k * .38); let id = vec2f(floor(q.x) % ring, floor(q.y)) + seed; let h = h21(id * 1.37 + f32(i));
    let o = fract(q) - .5 - (vec2f(h21(id + 3.1), h21(id + 7.7)) - .5) * .5; let big = .25 * h * h * smoothstep(1., .55, r) * step(.35, h);
    d = max(d, (big - length(o)) * 6.283 * r / ring);
  }
  return d;
}
@fragment fn stain_fs(i: FullV) -> @location(0) vec4f { return vec4f(splat(i.uv * 2. - 1., u.dial.w), 0., 0., 1.); }
/// On a wall it runs.
fn dribble(p: vec2f, seed: f32, age: f32) -> f32 {
  var d = -1.; if (abs(p.x) > .3 || p.y > .1) { return d; }
  for (var i = 0; i < 5; i++) {
    let f = f32(i); let x = (h11(seed * 2.1 + f) - .5) * .5; let len = (.15 + .75 * h11(seed + f * 5.)) * saturate(age * (.10 + .2 * h11(f + seed))); let y = clamp(p.y, -len, .05);
    d = max(d, .007 + .009 * smoothstep(-len + .06, -len, p.y) - length(p - vec2f(x + .010 * sin(p.y * 17. + f), y)));
  }
  return d;
}
struct DecF { @location(0) col: vec4f, @location(1) g: vec4f, @location(2) mv: vec4f }
@fragment fn decal_fs(i: DecV) -> DecF {
  dither = ign(i.pos.xy);
  let wall = f32(abs(i.n.y) < .5); let age = u.cam.w - i.info.z; let pool = i.info.w > .5; let sd = i.info.x; var d: f32; var g: vec2f; let e = .012;
  if (pool) {
    let c = i.uv; d = .70 + .22 * noise2(c * 1.8 + sd) + .07 * noise2(c * 6. + sd) - length(c); g = vec2f(noise2((c + vec2f(e, 0.)) * 6. + sd) - noise2(c * 6. + sd), noise2((c + vec2f(0., e)) * 6. + sd) - noise2(c * 6. + sd)) * .07 / e - c / max(length(c), .01);
  } else { // its slope, from how it changes between neighbouring pixels
    d = textureSampleLevel(stains, lin, i.uv * .5 + .5, i32(h11(sd) * f32(textureNumLayers(stains))), 0.).r; if (wall > .5) { d = max(d, dribble(i.uv, sd, age)); } let ux = dpdx(i.uv); let uy = dpdy(i.uv); let det = ux.x * uy.y - ux.y * uy.x; let dd = vec2f(dpdx(d), dpdy(d)); g = clamp(vec2f(dd.x * uy.y - dd.y * ux.y, dd.y * ux.x - dd.x * uy.x) / select(det, 1e-9, abs(det) < 1e-9), vec2f(-3.), vec2f(3.)); }
  let aa = fwidth(d) + .002; var a = smoothstep(-aa, aa, d); let q = select(i.w.xy, i.w.xz, wall < .5); let qx = dpdx(q) * 1.3; let qy = dpdy(q) * 1.3; if (a < .01) { discard; return DecF(vec4f(0.), vec4f(0.), vec4f(0.)); }
  let lip = 1. - smoothstep(0., .05, d); let t = cross(i.n, i.r) * select(1., -1., cross(i.n, i.r).y < 0. && wall > .5); let dried = saturate((age - 8.) / 45.); let thick = smoothstep(0., .13, d);
  var n = normalize(i.n - (i.r * g.x + t * g.y) * lip * .45); n = bump(i.w, n, .05 + .07 * dried, 21.);
  let foe = i.info.y > .5; let fresh = mix(select(vec3f(.125, .0070, .0055), vec3f(.078, .0050, .008), foe), select(vec3f(.078, .0040, .0034), vec3f(.046, .0032, .0052), foe), thick);
  var s = Surf(mix(fresh, vec3f(.040, .008, .006), dried), n, .55, 0., vec3f(0.), .3, mix(1., .25, dried));
  a *= mix(.86, .985, thick); { let m = map(CREASE, q * 1.3, qx, qy); s.n = normalize(s.n + (i.r * m.x + t * m.y) * (.10 + .5 * dried)); s.rough = mix(.5, .85, dried); }
  let c = light(s, i.w, 1.); return DecF(vec4f(c, a), vec4f(oct(s.n) * .5 + .5, mix(.10, .55, dried), a), vec4f(0.));
}

// ---- mist, smoke and rain --------------------------------------------------------------------

struct PuffV { @builtin(position) pos: vec4f, @location(0) uv: vec2f, @location(1) @interpolate(flat) col: vec4f, @location(2) @interpolate(flat) info: vec4f, @location(3) lit: vec3f, @location(4) soft: f32 }
@vertex fn puff_vs(@builtin(vertex_index) vi: u32, @builtin(instance_index) ii: u32) -> PuffV {
  let f = puffs[ii]; let q = corner(vi) * 2. - 1.; let a = f.info.x * 6.283 + f.info.y * .6; let c = cos(a); let s = sin(a); var o: PuffV;
  let w = f.pos.xyz + (u.right.xyz * (q.x * c - q.y * s) + u.up.xyz * (q.x * s + q.y * c)) * f.pos.w; o.pos = clip(w, 0.); o.uv = q; o.col = f.col; o.info = f.info; o.soft = w.y / max(f.pos.w * .35, .02);
  var l = vec3f(.30, .30, .32) + vec3f(1., .8, .6) * .35 * shadow(f.pos.xyz, vec3f(0., 1., 0.));
  for (var i = 0; i < 4; i++) { let d = length(u.lpos[i].xyz - f.pos.xyz); let k = saturate(1. - d / max(u.lcol[i].w, .01)); l += u.lcol[i].rgb * u.lpos[i].w * k * k * .45; }
  for (var i = 0; i < LAMPS; i++) { let d = length(LPOS[i].xyz - f.pos.xyz); let k = saturate(1. - d / LPOS[i].w); l += LCOL[i] * k * k * .10; }
  o.lit = min(l, vec3f(1.5)); o.col.a *= smoothstep(.3, 1.6, dot(f.pos.xyz - u.cam.xyz, u.fwd.xyz)); return o;
}
@fragment fn puff_fs(i: PuffV) -> @location(0) vec4f {
  let r = length(i.uv); if (r > 1.) { discard; return vec4f(0.); }
  let o = i.info.x * 40.; let warp = vec2f(noise2(i.uv * 3.1 + o), noise2(i.uv * 3.1 - o)) - .5; let n = fbm2((i.uv + warp * .7) * i.info.w + o);
  let near = saturate((depth(i.pos.xy / u.screen.xy) - 1. / i.pos.w) / .3);
  let body = n * 1.45 * (1. - r * r) - i.info.y * .55; let a = smoothstep(.10, .62, body) * i.col.a * smoothstep(0., 1., i.soft) * near; // no hard line where a cloud meets something
  if (i.info.z > .5) { let hot = smoothstep(.25, .75, body); return vec4f(mix(vec3f(1.3, .17, .02), vec3f(11., 5.4, 1.8), hot * hot), smoothstep(.08, .34, body) * i.col.a * near); }
  return vec4f(i.col.rgb * i.lit * (.45 + .9 * n), a);
}
struct RainV { @builtin(position) pos: vec4f, @location(0) uv: vec2f, @location(1) a: f32, @location(2) red: f32 }
@vertex fn rain_vs(@builtin(vertex_index) vi: u32, @builtin(instance_index) ii: u32) -> RainV {
  let f = f32(ii); let q = corner(vi); let box = 26.; let h = vec3f(h11(f), h11(f + 7.3), h11(f + 19.1));
  let speed = 15. + 5. * h.y; var p = vec3f(h.x * box, h.y * 14. - u.cam.w * speed, h.z * box); let o0 = u.cam.xyz - vec3f(box, 11., box) * .5;
  p = o0 + fract((p - o0) / vec3f(box, 14., box)) * vec3f(box, 14., box); let fall = vec3f(.045, 1., .02) * .55;
  let v = normalize(p - u.cam.xyz); let side = normalize(cross(v, fall)); let o_red = u.more.w * step(h11(f + 3.7), .25 + u.more.w); let w = p + side * (q.x - .5) * mix(.009, .017, o_red) + fall * (q.y - .5) * mix(1., .75, o_red); var o: RainV; o.red = o_red;
  o.pos = clip(w, 0.); o.uv = q; let d = length(p - u.cam.xyz); o.a = smoothstep(.8, 2.5, d) * smoothstep(13., 6., d) * mix(.15, .75, o_red);
  if (ii >= 1500u && u.more.w < .02) { o.pos = vec4f(9., 9., 9., 1.); }
  if (p.y < .05 || roofed(p)) { o.a = 0.; } return o;
}
@fragment fn rain_fs(i: RainV) -> @location(0) vec4f {
  let z = depth(i.pos.xy / u.full.xy); if (z < 1. / i.pos.w) { discard; return vec4f(0.); } return vec4f(mix(vec3f(.62, .66, .72), vec3f(.20, .008, .008), i.red), i.a * sin(i.uv.y * PI) * (1. - abs(i.uv.x * 2. - 1.))); }

// ---- sky, resolve and post -------------------------------------------------------------------

struct FullV { @builtin(position) pos: vec4f, @location(0) uv: vec2f }
@vertex fn full_vs(@builtin(vertex_index) i: u32) -> FullV {
  let p = vec2f(f32((i << 1u) & 2u), f32(i & 2u)); return FullV(vec4f(p * 2. - 1., 0., 1.), vec2f(p.x, 1. - p.y));
}
fn ray(uv: vec2f) -> vec3f { let p = vec2f(uv.x * 2. - 1., 1. - uv.y * 2.); return u.fwd.xyz + u.right.xyz * p.x * u.right.w + u.up.xyz * p.y * u.up.w; }
@fragment fn sky_fs(i: FullV) -> Out { let r = ray(i.uv - u.taa.xy * vec2f(.5, -.5)); return Out(vec4f(sky(normalize(r)), 1.), vec4f(.5, .5, 1., 0.), vec4f(here(u.cam.xyz + r * 900.) - before(u.cam.xyz + r * 900. ), 0., 0.)); }

/// Distance ahead of the camera at `uv`; the gun in your hands reads as negative, the sky as huge.
fn depth(uv: vec2f) -> f32 {
  let sz = vec2f(textureDimensions(deep)); let z = textureLoad(deep, vec2i(clamp(uv * sz, vec2f(0.), sz - 1.)), 0);
  if (z > .5) { return -u.fwd.w * .5 / max(z - .5, 1e-5); } return u.fwd.w / max(z, 1e-6);
}
fn seen(uv: vec2f, d: f32) -> vec3f { return vec3f((uv.x * 2. - 1.) * u.right.w * d, (1. - uv.y * 2.) * u.up.w * d, d); }
fn eye(n: vec3f) -> vec3f { return vec3f(dot(n, u.right.xyz), dot(n, u.up.xyz), dot(n, u.fwd.xyz)); }
/// Ground-truth ambient occlusion: how much of the sky the nearest things on screen hide, found by looking along the horizon in two slices.
@fragment fn ao_fs(i: FullV) -> @location(0) vec4f {
  let d = depth(i.uv); if (d < 0. || d > 70.) { return vec4f(1.); }
  let sz = vec2f(textureDimensions(deep)); let p = seen(i.uv, d); let v = normalize(-p); let n = eye(unoct(textureLoad(gbuf, vec2i(i.uv * sz), 0).xy)); let j = ign(i.pos.xy); let j2 = fract(j * 7.13 + .31);
  let rad = min(.75 / d / u.up.w * .5, .24); let wide = u.up.w / u.right.w; var all = 0.;
  for (var s = 0; s < 2; s++) {
    let phi = (f32(s) + j) * PI * .5; let dir = vec2f(cos(phi), sin(phi)); let plane = vec3f(dir.x, dir.y, 0.); // y up
    let ax = normalize(cross(plane, v)); let pn = n - ax * dot(n, ax); let len = max(length(pn), 1e-4); let tang = plane - v * dot(plane, v);
    let gam = sign(dot(tang, pn)) * acos(clamp(dot(pn, v) / len, -1., 1.)); var h = vec2f(-1.);
    for (var side = 0; side < 2; side++) {
      let sg = select(-1., 1., side == 1); var best = -1.;
      for (var k = 0; k < 5; k++) {
        let f = (f32(k) + j2 + .15) / 5.; let q = i.uv + dir * vec2f(wide, -1.) * sg * rad * f * f; let e = depth(q); if (e < 0.) { continue; }
        let o = seen(q, e) - p; let l = length(o); best = max(best, mix(dot(o, v) / max(l, 1e-4), -1., saturate(l / .9 - .15) * saturate(l / .9 - .15)));
      }
      h[side] = acos(clamp(best, -1., 1.)) * sg;
    }
    let h0 = gam + clamp(h.x - gam, -PI * .5, PI * .5); let h1 = gam + clamp(h.y - gam, -PI * .5, PI * .5);
    all += len * .25 * ((cos(gam) + 2. * h0 * sin(gam) - cos(2. * h0 - gam)) + (cos(gam) + 2. * h1 * sin(gam) - cos(2. * h1 - gam)));
  }
  return vec4f(saturate(pow(saturate(all * .5), 1.25)), 0., 0., 1.);
}
/// The air: light scattered into the eye on the way to each surface, and (alpha) how much of the surface still gets through. Walked in steps through the sun's shadows, so beams show.
@fragment fn air_fs(i: FullV) -> @location(0) vec4f {
  let d0 = depth(i.uv); if (d0 < 0.) { return vec4f(0., 0., 0., 1.); }
  let r = ray(i.uv); let l = length(r); let v = r / l; let open_sky = d0 > 300.; let far = min(d0 * l, 62.); let N = i32(u.tune.z); let j = ign(i.pos.xy + 31.); let s = dot(v, u.sun.xyz); let g = .66;
  let phase = .080 * (1. - g * g) / pow(1. + g * g - 2. * g * s, 1.5) + .016; let sun = vec3f(1.95, 1.50, 1.12) * mix(vec3f(1.), vec3f(.66, .20, .16), u.more.w);
  var beam = vec3f(0.); var thin = 1.; var gone = 1.; var was = 0.;
  for (var k = 0; k < N; k++) {
    let t = pow((f32(k) + j) / f32(N), 1.7) * far; let w = u.cam.xyz + v * t; let dt = t - was; was = t; let low = exp(-max(w.y, 0.) * .10) + 1.5 * exp(-max(w.y, 0.) * .9) * (.5 + .8 * noise2(w.xz * .35 + u.cam.w * .1));
    let out = (.0026 + .0032 * low) * step(3., t); gone *= exp(-out * dt); thin *= exp(-(.012 + .014 * low) * dt);
    let c = sunclip(w); let uv = c.xy * vec2f(.5, -.5) + .5; if (all(abs(c.xy) < vec2f(1.))) { beam += sun * phase * thin * (.16 + .30 * low) * dt * textureSampleCompareLevel(smap, scmp, uv, c.z - .001) * .115; }
  }
  let v2 = u.cam.xyz + v * min(d0 * l, 70.) - u.cam.xyz; let hue = haze(normalize(vec3f(v2.x, abs(v2.y) * .3 + .04 * length(v2), v2.z))) * mix(.72, .30, u.more.w);
  let T = select(gone, 1., open_sky); return vec4f(hue * (1. - T) + beam * select(1., .45, open_sky), T);
}
fn tap(uv: vec2f) -> vec3f { return textureSampleLevel(texa, lin, uv, 0.).rgb; }
/// Glow from the lamps through the wet air between the camera and `d` metres away along `r`.
fn halo(r: vec3f, d: f32) -> vec3f {
  var c = vec3f(0.); let l = length(r); let v = r / l; let far = min(d * l, 70.);
  for (var i = 2; i < LAMPS - 1; i++) { let q = LPOS[i].xyz - u.cam.xyz; let b = dot(q, v); let h = sqrt(max(dot(q, q) - b * b, .06)); c += LCOL[i] * (atan((far - b) / h) + atan(b / h)) / h; }
  return c * .0042;
}
/// Follows a ray across the depth buffer. Returns where it landed and how much to trust it.
fn trace(w: vec3f, o: vec3f, j: f32, steps: i32, reach: f32) -> vec3f {
  var last = 0.;
  for (var k = 0; k < steps; k++) {
    let t = .06 + pow((f32(k) + j) / f32(steps), 2.2) * reach; let q = w + o * t - u.cam.xyz; let z = dot(q, u.fwd.xyz); if (z < .1) { break; }
    let uv = vec2f(dot(q, u.right.xyz) / u.right.w, -dot(q, u.up.xyz) / u.up.w) / z * .5 + .5; if (any(uv < vec2f(0.)) || any(uv > vec2f(1.))) { break; }
    let e = depth(uv);
    if (e > 0. && e < z && z - e < .35 + (t - last) * 1.4) {
      var a = last; var b = t; var at = uv;
      for (var m = 0; m < 5; m++) { let h = (a + b) * .5; let g = w + o * h - u.cam.xyz; let gz = dot(g, u.fwd.xyz); at = vec2f(dot(g, u.right.xyz) / u.right.w, -dot(g, u.up.xyz) / u.up.w) / gz * .5 + .5; if (depth(at) < gz) { b = h; } else { a = h; } }
      let edge = smoothstep(vec2f(0.), vec2f(.08), at) * smoothstep(vec2f(0.), vec2f(.08), 1. - at); return vec3f(at, edge.x * edge.y);
    }
    last = t;
  }
  return vec3f(0.);
}
@fragment fn resolve_fs(i: FullV) -> @location(0) vec4f {
  let at = vec2i(i.pos.xy); let s = textureLoad(texa, at, 0); var c = s.rgb; let d = depth(i.uv); let r = ray(i.uv - u.taa.xy * vec2f(.5, -.5)); let px = 1. / vec2f(textureDimensions(texb)); let j = ign(i.pos.xy);
  let air = textureSampleLevel(texc, lin, i.uv + (vec2f(j, fract(j * 5.7)) - .5) * px * 1.5, 0.); if (d > 300. || d < 0.) { if (d < 0.) { return vec4f(c, 1.); } return vec4f(c + air.rgb + halo(r, 60.), 1.); }
  let g = textureLoad(gbuf, at, 0); let share = textureLoad(motion, at, 0).zw; let n = unoct(g.xy); let w = u.cam.xyz + r * d; let v = normalize(r);
  // Occlusion takes light from the sky, and lets a little of the surface's own colour bounce back.
  let ao = (textureSampleLevel(texb, lin, i.uv + px * vec2f(1., .5), 0.).r + textureSampleLevel(texb, lin, i.uv + px * vec2f(-.5, 1.), 0.).r + textureSampleLevel(texb, lin, i.uv + px * vec2f(-1., -.5), 0.).r + textureSampleLevel(texb, lin, i.uv + px * vec2f(.5, -1.), 0.).r) * .25;
  // Contact shadows: the last hand's breadth, too fine for the shadow map.
  var touch = 1.;
  let near_ = i32(u.tune.y); if (near_ > 0 && share.x > .02 && dot(n, u.sun.xyz) > 0. && d < 40.) {
    let reach = clamp(.10 + d * .022, .12, .50); let base = w + n * (.004 + d * .0011);
    for (var k = 0; k < near_; k++) {
      let q = base + u.sun.xyz * reach * (f32(k) + j) / f32(near_) - u.cam.xyz; let z = dot(q, u.fwd.xyz); let uv = vec2f(dot(q, u.right.xyz) / u.right.w, -dot(q, u.up.xyz) / u.up.w) / z * .5 + .5; let e = depth(uv);
      if (e > 0. && z - e > .004 + d * .0012 && z - e < reach * .55) { touch = smoothstep(.5, 1., (f32(k) + j) / f32(near_)) * .6; break; }
    }
  }
  c *= 1. - share.x * (1. - touch) - share.y * (1. - ao) * .92;
  // Reflections, blurred by roughness: one ray a frame, scattered the way the surface scatters, and averaged over time.
  let coat = 1. - s.a; let f0 = mix(.045, .55, g.w); let nv = saturate(dot(n, -v)); let much = shine(vec3f(f0), g.z, nv).x * coat * smoothstep(.62, .38, g.z);
  if (u.tune.x > .5 && much > .012 && d < 48.) {
    let j2 = fract(j * 13.7 + .37); let a = g.z * g.z; let ct = sqrt((1. - j2 * .85) / (1. + (a * a - 1.) * j2 * .85)); let st = sqrt(max(1. - ct * ct, 0.)); let tx = normalize(cross(select(vec3f(0., 1., 0.), vec3f(1., 0., 0.), abs(n.y) > .9), n)); let ty = cross(n, tx);
    let h = normalize(tx * cos(j * 6.2832) * st + ty * sin(j * 6.2832) * st + n * ct); var o = reflect(v, h); if (dot(o, n) < .02) { o = reflect(v, n); }
    let hit = trace(w + n * .01, o, j, i32(u.tune.x), 26.);
    if (hit.z > 0.) { let sp = 1.2 / u.screen.xy; let hc = min((tap(hit.xy + sp) + tap(hit.xy - sp) + tap(hit.xy + sp * vec2f(1., -1.)) + tap(hit.xy + sp * vec2f(-1., 1.))) * .25, vec3f(2.5)); c += (hc - glare(o, g.z, select(1., .42, roofed(w)))) * hit.z * much * exp(-d * .02); }
  }
  return vec4f(max(c, vec3f(0.)) * air.a + air.rgb + halo(r, d), 1.);
}

// ---- over time -------------------------------------------------------------------------------

fn ycc(c: vec3f) -> vec3f { return vec3f(dot(c, vec3f(.25, .5, .25)), c.r * .5 - c.b * .5, dot(c, vec3f(-.25, .5, -.25))); }
fn unycc(c: vec3f) -> vec3f { return vec3f(c.x + c.y - c.z, c.x + c.z, c.x - c.y - c.z); }
fn calm(c: vec3f) -> vec3f { return c / (1. + max(c.r, max(c.g, c.b))); } // so one bright pixel cannot outvote its neighbours
fn uncalm(c: vec3f) -> vec3f { return c / max(1. - max(c.r, max(c.g, c.b)), 1e-3); }
/// The last frame at `uv`, with a filter that keeps it sharp however often it is read back (Catmull-Rom in five taps).
fn recall(uv: vec2f) -> vec3f {
  let sz = u.full.xy; let p = uv * sz; let c = floor(p - .5) + .5; let f = p - c; let w0 = f * (-.5 + f * (1. - .5 * f)); let w1 = 1. + f * f * (-2.5 + 1.5 * f); let w2 = f * (.5 + f * (2. - 1.5 * f)); let w3 = f * f * (-.5 + .5 * f);
  let w12 = w1 + w2; let t0 = (c - 1.) / sz; let t3 = (c + 2.) / sz; let t12 = (c + w2 / w12) / sz; var o = vec4f(0.);
  o += vec4f(calm(textureSampleLevel(texb, lin, vec2f(t12.x, t0.y), 0.).rgb), 1.) * w12.x * w0.y; o += vec4f(calm(textureSampleLevel(texb, lin, vec2f(t0.x, t12.y), 0.).rgb), 1.) * w0.x * w12.y;
  o += vec4f(calm(textureSampleLevel(texb, lin, t12, 0.).rgb), 1.) * w12.x * w12.y; o += vec4f(calm(textureSampleLevel(texb, lin, vec2f(t3.x, t12.y), 0.).rgb), 1.) * w3.x * w12.y; o += vec4f(calm(textureSampleLevel(texb, lin, vec2f(t12.x, t3.y), 0.).rgb), 1.) * w12.x * w3.y;
  return max(o.rgb / o.a, vec3f(0.));
}
/// Temporal anti-aliasing, and enlarging. The camera shifts by part of a pixel each frame; this lays the frames over one another, following
/// whatever moved. With enough of them there is more detail than any one frame has, so far fewer pixels need shading than the picture ends up with.
@fragment fn taa_fs(i: FullV) -> @location(0) vec4f {
  // Where this pixel falls among the ones that were shaded, allowing for this frame's shift.
  let p = i.uv * u.screen.xy + u.taa.xy * vec2f(.5, -.5) * u.screen.xy; let at = clamp(vec2i(p), vec2i(0), vec2i(u.screen.xy) - 1); let top = vec2i(u.screen.xy) - 1; var m1 = vec3f(0.); var m2 = vec3f(0.); var lo = vec3f(9.); var hi = vec3f(-9.); var near = 0.; var who = at; var now = vec3f(0.); var sum = 0.; var sure = 0.;
  for (var y = -1; y <= 1; y++) { for (var x = -1; x <= 1; x++) {
    let q = clamp(at + vec2i(x, y), vec2i(0), top); let s = calm(textureLoad(texa, q, 0).rgb); let v = vec2f(at + vec2i(x, y)) + .5 - p; let k = exp(-2.3 * dot(v, v)); now += s * k; sum += k; sure = max(sure, exp(-1.1 * dot(v, v) * u.full.z * u.full.z)); let c = ycc(s); m1 += c; m2 += c * c; lo = min(lo, c); hi = max(hi, c); let z = textureLoad(deep, q, 0); if (z > near) { near = z; who = q; }
  } }
  now /= sum; if (u.taa.w < .5) { return vec4f(uncalm(now), 1.); }
  let mv = textureLoad(motion, who, 0).xy; let uv = i.uv - mv; if (any(uv < vec2f(0.)) || any(uv > vec2f(1.))) { return vec4f(uncalm(now), 1.); }
  m1 /= 9.; let sd = sqrt(max(m2 / 9. - m1 * m1, vec3f(0.))); let speed = length(mv * u.screen.xy); let a = max(lo, m1 - sd * 1.25); let b = min(hi, m1 + sd * 1.25);
  let old = ycc(recall(uv)); let mid = (a + b) * .5; let half = (b - a) * .5 + 1e-4; let o = old - mid; let k = max(abs(o.x) / half.x, max(abs(o.y) / half.y, abs(o.z) / half.z)); let held = select(old, mid + o / k, k > 1.);
  return vec4f(uncalm(clamp(unycc(mix(held, ycc(now), mix(.075, .20, saturate(speed / 24.)) * mix(.35, 1., sure))), vec3f(0.), vec3f(.999))), 1.);
}
/// The fastest thing in each block of the screen, so blur can spill past the edge of what is moving.
@fragment fn tile_fs(i: FullV) -> @location(0) vec4f {
  let c = vec2i(i.pos.xy) * 16; let top = vec2i(textureDimensions(motion)) - 1; var b = vec2f(0.); var l = 0.;
  for (var y = 0; y < 4; y++) { for (var x = 0; x < 4; x++) { let m = textureLoad(motion, min(c + vec2i(x, y) * 4 + 2, top), 0).xy * u.screen.xy; if (dot(m, m) > l) { l = dot(m, m); b = m; } } }
  return vec4f(b, 0., 1.);
}
/// Motion blur: gathers along the path of the fastest thing nearby, counting only what would really have smeared over this pixel.
@fragment fn moved_fs(i: FullV) -> @location(0) vec4f {
  let own = tap(i.uv); if (u.dial.x < .01) { return vec4f(own, 1.); }
  let at = i.uv * u.screen.xy; let t = vec2i(at) / 16; let top = vec2i(textureDimensions(texb)) - 1; var v = vec2f(0.);
  for (var y = -1; y <= 1; y++) { for (var x = -1; x <= 1; x++) { let m = textureLoad(texb, clamp(t + vec2i(x, y), vec2i(0), top), 0).xy; if (dot(m, m) > dot(v, v)) { v = m; } } }
  v *= u.dial.x; let l = length(v); if (l < 1.) { return vec4f(own, 1.); } v *= min(1., u.screen.y * .035 / l); let far = min(l, u.screen.y * .035);
  let j = ign(i.pos.xy + 11.) - .5; let many = select(10, 6, u.tune.w < 3.5); let z0 = depth(i.uv); let mine = length(textureLoad(motion, vec2i(at), 0).xy * u.screen.xy) * u.dial.x; var c = own; var w = 1.;
  for (var k = 0; k < many; k++) {
    let f = (f32(k) + .5 + j) / f32(many) * 2. - 1.; let q = clamp(at + v * f * .5, vec2f(0.), u.screen.xy - 1.); let z = depth(q / u.screen.xy); let s = length(textureLoad(motion, vec2i(q), 0).xy * u.screen.xy) * u.dial.x; let off = abs(f) * far * .5;
    let front = saturate(1. - (z - z0) / (.04 * abs(z0) + .05)); let back = saturate(1. - (z0 - z) / (.04 * abs(z0) + .05)); let k2 = select(1., 0., z < 0. || z0 < 0.) * (front * smoothstep(off * .8, off * 1.2 + .5, s) + back * smoothstep(off * .8, off * 1.2 + .5, mine)); c += tap(q / u.screen.xy) * k2; w += k2;
  }
  return vec4f(c / w, 1.);
}

// ---- lens and film ---------------------------------------------------------------------------

/// Bloom, first step: halves the picture and tames lone bright pixels.
@fragment fn bright_fs(i: FullV) -> @location(0) vec4f {
  let px = 1. / vec2f(textureDimensions(texa)); var c = vec3f(0.); var w = 0.;
  for (var y = -1; y <= 1; y++) { for (var x = -1; x <= 1; x++) { let t = min(tap(i.uv + vec2f(f32(x), f32(y)) * px * 1.5), vec3f(24.)); let k = 1. / (1. + luma(t)); c += t * k; w += k; } }
  return vec4f(c / w, 1.);
}
@fragment fn down_fs(i: FullV) -> @location(0) vec4f {
  let p = 1. / vec2f(textureDimensions(texa)); var c = tap(i.uv) * .125; c += (tap(i.uv + p * vec2f(-1., -1.)) + tap(i.uv + p * vec2f(1., -1.)) + tap(i.uv + p * vec2f(-1., 1.)) + tap(i.uv + p)) * .125;
  c += (tap(i.uv + p * vec2f(-2., 0.)) + tap(i.uv + p * vec2f(2., 0.)) + tap(i.uv + p * vec2f(0., -2.)) + tap(i.uv + p * vec2f(0., 2.))) * .0625; c += (tap(i.uv + p * vec2f(-2., -2.)) + tap(i.uv + p * vec2f(2., -2.)) + tap(i.uv + p * vec2f(-2., 2.)) + tap(i.uv + p * 2.)) * .03125; return vec4f(c, 1.);
}
@fragment fn up_fs(i: FullV) -> @location(0) vec4f {
  let p = 1. / vec2f(textureDimensions(texa)); var c = tap(i.uv) * .25; c += (tap(i.uv + p * vec2f(1., 0.)) + tap(i.uv - p * vec2f(1., 0.)) + tap(i.uv + p * vec2f(0., 1.)) + tap(i.uv - p * vec2f(0., 1.))) * .125;
  c += (tap(i.uv + p) + tap(i.uv - p) + tap(i.uv + p * vec2f(1., -1.)) + tap(i.uv + p * vec2f(-1., 1.))) * .0625; return vec4f(c, 1.);
}
/// How far to open the iris: an average of the picture's brightness, weighted to the middle, followed slowly.
@fragment fn meter_fs(i: FullV) -> @location(0) vec4f {
  var s = 0.; var w = 0.; for (var y = 0; y < 8; y++) { for (var x = 0; x < 12; x++) { let p = (vec2f(f32(x), f32(y)) + .5) / vec2f(12., 8.); let k = exp(-3. * dot(p - .5, p - .5)); s += log2(max(luma(tap(p)), .002)) * k; w += k; } }
  return vec4f(clamp(pow(.085 / exp2(s / w), .55), .72, 1.55), 0., 0., 1.);
}

/// Filmic tone mapping (AgX, with a little more punch). Bright colours fade towards white as they would on film, instead of clipping to pure red or yellow. Ready for the screen.
fn film(y: vec3f) -> vec3f {
  let x = saturate((log2(max(mat3x3f(.842479062253094, .0423282422610123, .0423756549057051, .0784335999999992, .878468636469772, .0784336, .0792237451477643, .0791661274605434, .879142973793104) * y, vec3f(1e-6))) + 12.47393) / 16.5); let a = x * x; let b = a * a;
  var c = 15.5 * b * a - 40.14 * b * x + 31.96 * b - 6.868 * a * x + .4298 * a + .1191 * x - .00232; c = pow(max(c, vec3f(0.)), vec3f(1.52)) * 1.10; c = max(luma(c) + (c - luma(c)) * 1.36, vec3f(0.));
  return saturate(mat3x3f(1.19687900512017, -.0528968517574562, -.0529716355144438, -.0980208811401368, 1.15190312990417, -.0980434501171241, -.0990297440797205, -.0989611768448433, 1.15107367264116) * c);
}
/// Blood flung onto the camera: mostly specks, a few that run, none over the sights. Each is drawn as its own small patch, on a smaller picture.
const DROPS = 18;
struct LensV { @builtin(position) pos: vec4f, @location(0) v: vec2f, @location(1) p: vec2f, @location(2) @interpolate(flat) f: f32, @location(3) @interpolate(flat) r: f32, @location(4) @interpolate(flat) len: f32 }
@vertex fn lens_vs(@builtin(vertex_index) vi: u32, @builtin(instance_index) ii: u32) -> LensV {
  let amt = saturate(u.more.x * 1.5); let f = f32(ii) * 1.7 + floor(u.more.y); let a = h11(f) * 6.283; let c = vec2f(cos(a) * 1.05, sin(a) * .62) * (.42 + .58 * h11(f + 5.7)); let h = h11(f + 2.2);
  let r = (.004 + .050 * h * h * h) * sqrt(amt); let len = r * 5. * h11(f + 3.) * (1.6 - amt); let q = corner(vi); let v = vec2f((q.x * 2. - 1.) * r * 1.4, mix(-r * 1.4, len + r * 1.4, q.y)); let p = c + v; let e = p / vec2f(u.screen.x / u.screen.y, 1.);
  return LensV(vec4f(e.x * 2., -e.y * 2., 0., 1.), v, p, f, r, len);
}
@fragment fn lens_fs(i: LensV) -> @location(0) vec4f {
  let run = clamp(i.v.y, 0., i.len); return vec4f(smoothstep(i.r, i.r * .7, length(i.v - vec2f(0., run)) * (1. + .5 * run / max(i.len, .001)) + i.r * .5 * (noise2(i.p * 40. + i.f) - .5)));
}
/// Blood running down the screen behind the menus: how far inside it `p` is. `p.y` runs down.
fn flood(p: vec2f, f: f32, wide: f32) -> f32 {
  let t = u.cam.w; var d = f * (.012 + .040 * noise2(vec2f(p.x * 3.1, t * .06)) + .018 * noise2(vec2f(p.x * 11., 4.))) * 1.3 - p.y;
  for (var layer = 0; layer < 2; layer++) {
    let l = f32(layer); let w = mix(.098, .047, l); let c = floor(p.x / w);
    for (var j = -1; j < 2; j++) {
      let id = c + f32(j); let h = h11(id * 1.71 + l * 31.7); let x = (id + .5 + (h11(id + 3.3) - .5) * .7) * w; let side = smoothstep(.42, .80, x / wide);
      let late = smoothstep(h * .55, 1., f); let len = late * (.03 + h * h * mix(.16, .74, side) * mix(1., .55, l)) * (1. + .05 * sin(t * .23 + id));
      let r = w * (.055 + .12 * h11(id + 9.1)); let y = clamp(p.y, -.1, len); let bead = fract(t * (.035 + .05 * h) + h * 7.) * (len + .1);
      let rr = r * (.55 + .55 * smoothstep(len - .05, len, p.y) + .45 * exp(-pow((p.y - bead) / .022, 2.))) * smoothstep(0., .05, len);
      let dd = rr - length(vec2f(p.x - x - .006 * sin(p.y * 13. + id * 5.) * smoothstep(0., .2, p.y), (p.y - y) * .8)); let k = max(.022 - abs(d - dd), 0.) / .022; d = max(d, dd) + k * k * .0055;
    }
  }
  return d;
}
@fragment fn flood_fs(i: FullV) -> @location(0) vec4f { let wide = u.screen.x / u.screen.y; return vec4f(flood(vec2f(i.uv.x * wide, i.uv.y), u.more.z, wide), 0., 0., 1.); }
fn runs(p: vec2f, wide: f32) -> f32 { return textureSampleLevel(sheet, lin, vec2f(p.x / wide, p.y), 0.).r; }
const EXPOSE = 1.9;
@fragment fn post_fs(i: FullV) -> @location(0) vec4f {
  let q = i.uv - .5; let r = dot(q, q); let hurt = u.screen.z; let low = u.screen.w; let asp = q * vec2f(u.screen.x / u.screen.y, 1.); let px = 1. / u.full.xy;
  let drops = max(textureSampleLevel(specks, lin, i.uv, 0.).r, smoothstep(.0, .10, fbm2(asp * 5.6 + 3.) * .62 - .62 + max(hurt, low) * smoothstep(.04, .42, r) * .62));
  let e = .006; let gx = textureSampleLevel(specks, lin, i.uv + vec2f(e * u.screen.y / u.screen.x, 0.), 0.).r - drops; let uv = i.uv + drops * vec2f(gx, noise2(i.uv * 30.) - .5) * .02; let ca = .0009 + hurt * .005;
  var c = vec3f(tap(uv + q * ca).r, tap(uv).g, tap(uv - q * ca).b);
  let soft = (tap(uv + px * vec2f(1., 0.)) + tap(uv - px * vec2f(1., 0.)) + tap(uv + px * vec2f(0., 1.)) + tap(uv - px * vec2f(0., 1.))) * .25; c = max(c + clamp(c - soft, vec3f(-.25), vec3f(.25)) * .42, vec3f(0.));
  let iris = textureLoad(texc, vec2i(0), 0).r; c = film(mix(c, textureSampleLevel(texb, lin, uv, 0.).rgb * .2, .085) * iris * EXPOSE);
  // Grade: pull the colour out of everything that is not blood, cool the shadows, warm the lights.
  let y = dot(c, vec3f(.3, .55, .15)); let red = saturate((c.r - max(c.g, c.b)) * 3.2); c = mix(vec3f(y), c, mix(.72, 1.0, red)); c = mix(c * vec3f(.94, .99, 1.06), c * vec3f(1.05, 1., .94), smoothstep(.1, .7, y));
  c = mix(c, smoothstep(vec3f(0.), vec3f(1.), c), .42); c *= 1. - r * 1.05;
  c = mix(c, c * vec3f(.30, .012, .015) + vec3f(.085, 0., .002), saturate(drops * .93));
  c = mix(c, vec3f(y * .75, y * .10, y * .09), u.misc.x);
  if (u.more.z > .002) {
    let wide = u.screen.x / u.screen.y; let p = vec2f(i.uv.x * wide, i.uv.y); let d = runs(p, wide); let fw = 1.5 / u.full.y;
    c *= 1. - .45 * u.more.z * smoothstep(-.030, .0, d - .004);
    if (d > -fw) {
      let s = .0025; let g = vec2f(runs(p + vec2f(s, 0.), wide) - d, runs(p + vec2f(0., s), wide) - d) / s; let lip = 1. - smoothstep(0., .011, d);
      let n = normalize(vec3f(-g * lip * 1.5 + (vec2f(noise2(p * vec2f(26., 7.) - vec2f(0., u.cam.w * .10)), noise2(p * vec2f(24., 7.) + 9.)) - .5) * .35, 1.)); let r = reflect(vec3f(0., 0., -1.), n);
      let see = film(tap(i.uv + n.xy * .035) * iris * EXPOSE); var b = mix(see * vec3f(.60, .03, .03) + vec3f(.10, .0, .002), vec3f(.235, .004, .010), smoothstep(.0, .012, d));
      b *= .62 + .55 * saturate(n.y * -.8 + n.x * -.4 + .55); b += vec3f(1., .90, .84) * (smoothstep(.965, .995, dot(r, normalize(vec3f(-.42, -.62, .66)))) * .85 + smoothstep(.90, .99, dot(r, normalize(vec3f(.70, .10, .70)))) * .10);
      c = mix(c, b, smoothstep(-fw, fw, d));
    }
  }
  c += (h21(i.pos.xy + fract(u.cam.w) * 91.) - .5) * .030 * (1.2 - y);
  return vec4f(c, 1.);
}

// ---- heads-up display ------------------------------------------------------------------------

struct HudV {
  @builtin(position) pos: vec4f, @location(0) uv: vec2f,
  @location(1) @interpolate(flat) col: vec4f, @location(2) @interpolate(flat) info: vec4f, @location(3) @interpolate(flat) size: vec2f,
}
@vertex fn hud_vs(@builtin(vertex_index) vi: u32, @builtin(instance_index) ii: u32) -> HudV {
  let h = huds[ii]; let q = corner(vi); let p = h.rect.xy + q * h.rect.zw;
  return HudV(vec4f(p.x / u.misc.z * 2. - 1., 1. - p.y / u.misc.w * 2., 0., 1.), q, h.col, h.info, h.rect.zw);
}
@fragment fn hud_fs(i: HudV) -> @location(0) vec4f {
  let k = i32(i.info.x + .5); var c = i.col; let t = u.cam.w; let p = (i.uv - .5) * i.size; let fu = fwidth(i.uv);
  let cell = (vec2f(i.info.y % 8., floor(i.info.y / 8.)) + clamp(i.uv, vec2f(.004), vec2f(.996))) / vec2f(8., 6.); let ink = textureSample(texa, lin, cell).r;
  if (k == 1) { c.a *= ink; // a letter from the font sheet
  } else if (k == 2) { // your blood, in a bag
    let r = 13.; let e = abs(p) - i.size * .5 + 4. + r; let d = length(max(e, vec2f(0.))) + min(max(e.x, e.y), 0.) - r; let lvl = 1. - i.info.y + .010 * sin(i.uv.x * 11. + t * 3.5);
    var o = vec4f(.55, .50, .46, .16); let film = noise2(i.uv * vec2f(5., 8.));
    if (i.uv.y > lvl) { o = vec4f(vec3f(.36, .008, .010) * (.55 + .5 * smoothstep(1., lvl, i.uv.y) + .25 * film) + vec3f(.35, .05, .04) * (1. - smoothstep(0., .025, abs(i.uv.y - lvl))), .95); } else { o = mix(o, vec4f(.30, .01, .01, .6), smoothstep(.55, .75, film)); }
    o = vec4f(o.rgb + (1. - smoothstep(0., .07, abs(i.uv.x - .15))) * .22 + (1. - smoothstep(0., .03, abs(i.uv.x - .86))) * .10, o.a); o = mix(o, vec4f(.62, .56, .52, .9), smoothstep(-2.4, -1.4, d)); o.a *= 1. - smoothstep(-.8, .6, d); c = o;
  } else if (k == 3) { c.a *= 1. - smoothstep(-.7, .7, abs(length(p) - i.size.x * .5 + i.info.y + 1.) - i.info.y); // ring
  } else if (k == 4) { c.a *= 1. - smoothstep(-1., .6, length(p) - i.size.x * .5 + 1.); // disc
  } else if (k == 5) { // drop
    let g = i.uv - vec2f(.5, .62); let d = .34 * (1. - smoothstep(-.05, .62, -g.y)) - length(vec2f(g.x, max(g.y, 0.))); c.a *= smoothstep(-fu.y, fu.y, d);
  } else if (k == 6) { c.a *= pow(select(i.uv.x, 1. - i.uv.x, i.info.y > 0.), 1.4); // panel fading to one side
  } else if (k == 7) { // hit marker
    let a = min(abs(p.x - p.y), abs(p.x + p.y)) * .707; let r = length(p); c.a *= (1. - smoothstep(.6, 1.6, a)) * step(i.size.x * .20, r) * step(r, i.size.x * .5);
  } else if (k == 10) { // a button: rounded, lit from above
    let r = i.info.y; let e = abs(p) - i.size * .5 + r; let d = length(max(e, vec2f(0.))) + min(max(e.x, e.y), 0.) - r;
    c = vec4f(c.rgb * mix(1.12, .72, i.uv.y) + (1. - smoothstep(.6, 2.2, abs(d + 1.6))) * smoothstep(.55, .0, i.uv.y) * .28 * i.info.z, c.a * (1. - smoothstep(-.8, .4, d)));
  } else if (k == 11) { // cross, circle, square, triangle
    let q = p / i.size.x; let line = .085; var d = min(abs(q.x - q.y), abs(q.x + q.y)) * .707 + max(length(q) - .56, 0.) * 4.; let m = i32(i.info.y + .5);
    if (m == 1) { d = abs(length(q) - .42); } else if (m == 2) { d = abs(max(abs(q.x), abs(q.y)) - .38); } else if (m == 3) { let f = vec2f(q.x, q.y - .08); d = abs(max(abs(f.x) * .866 - f.y * .5, f.y) - .25); }
    c.a *= 1. - smoothstep(line - fu.x, line + fu.x, d);
  } else if (k == 12) { // the d-pad, up lit
    let q = abs(p) / i.size.x; let d = max(min(q.x, q.y) - .16, max(q.x, q.y) - .48); c = vec4f(select(c.rgb * .38, vec3f(.86, .07, .06), p.y < -i.size.y * .15), c.a * (1. - smoothstep(-fu.x, fu.x, d)));
  } else if (k == 9) { let d = max(abs(p.x) * 1.5 + p.y * .8, -p.y) - i.size.y * .36; c.a *= 1. - smoothstep(-.7, .7, d); } // marker over a friend
  return c;
}
