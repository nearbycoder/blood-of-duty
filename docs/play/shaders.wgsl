// Blood of Duty: the GPU programs.
//
// Bodies are not meshes. Each is a set of capsules plus a skull, helmet and plate carrier written
// as distance fields, raymarched inside its bounding box, so a severed arm is the same flesh as the
// arm it came from. Everything else is an instanced primitive with a procedural, physically based
// material. The camera needs no matrices: clip space comes straight from the view axes, with
// reversed depth for precision. The scene's alpha channel carries dryness (0 is standing liquid),
// which tells the resolve pass where to trace reflections.
diagnostic(off, derivative_uniformity);

struct Uni {
  cam: vec4f, right: vec4f, up: vec4f, fwd: vec4f, sun: vec4f, screen: vec4f,
  lpos: array<vec4f, 4>, lcol: array<vec4f, 4>, misc: vec4f, more: vec4f,
}
struct Vert { p: vec4f, n: vec4f } // p.w is 2 on the bevelled cube
struct Inst { ax: vec4f, ay: vec4f, az: vec4f, pos: vec4f, col: vec4f, mat: vec4f } // mat: kind, gloss, glow, view-model flag
struct Man {
  lo: vec4f, hi: vec4f,       // bounds; team; spawn shield
  info: vec4f,                // capsules, seed, ground height, view-model flag
  head: vec4f, hr: vec4f, hf: vec4f,    // head centre (w: 1 helmeted, 2 bare, 3 split open), right, forward
  chest: vec4f, cr: vec4f, cu: vec4f,   // chest centre (w: wears a carrier), right, up
  wound: vec4f,               // damage 0..1, freshness of last hit, age if dead
  caps: array<vec4f, 40>,     // start and radius, end and material + radius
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
@group(0) @binding(11) var deep: texture_depth_multisampled_2d;
@group(0) @binding(12) var<storage, read> puffs: array<Puff>;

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
  return mix(mix(mix(h31(i), h31(i + vec3f(1, 0, 0)), f.x), mix(h31(i + vec3f(0, 1, 0)), h31(i + vec3f(1, 1, 0)), f.x), f.y),
             mix(mix(h31(i + vec3f(0, 0, 1)), h31(i + vec3f(1, 0, 1)), f.x), mix(h31(i + vec3f(0, 1, 1)), h31(i + vec3f(1, 1, 1)), f.x), f.y), f.z);
}
fn noise2(x: vec2f) -> f32 {
  let i = floor(x); var f = fract(x); f = f * f * (3. - 2. * f);
  return mix(mix(h21(i), h21(i + vec2f(1, 0)), f.x), mix(h21(i + vec2f(0, 1)), h21(i + vec2f(1, 1)), f.x), f.y);
}
fn fbm2(p: vec2f) -> f32 { return noise2(p) * .5 + noise2(p * 2.03 + 9.) * .25 + noise2(p * 4.1 + 3.) * .125 + noise2(p * 8.3) * .0625 + noise2(p * 16.7) * .03; }

fn clip(w: vec3f, vm: f32) -> vec4f {
  let v = w - u.cam.xyz; let d = dot(v, u.fwd.xyz); let near = u.fwd.w;
  var c = vec4f(dot(v, u.right.xyz) / u.right.w, dot(v, u.up.xyz) / u.up.w, near, d);
  if (vm > .5) { c.z = .5 * d + .5 * near; } // the gun in your hands always wins
  return c;
}
fn sunclip(w: vec3f) -> vec4f {
  let s = u.sun.xyz; let r = normalize(cross(vec3f(0, 1, 0), s)); let t = cross(s, r);
  return vec4f(dot(w, r) / 42., dot(w, t) / 30., .5 - dot(w, s) / 110., 1.);
}
fn shadow(w: vec3f, n: vec3f) -> f32 {
  let c = sunclip(w + n * .05); let uv = c.xy * vec2f(.5, -.5) + .5; let px = 1.7 / f32(textureDimensions(smap).x);
  var a = 0.;
  for (var y = -1; y <= 1; y++) { for (var x = -1; x <= 1; x++) {
    a += textureSampleCompareLevel(smap, scmp, uv + vec2f(f32(x), f32(y)) * px, c.z - .0011);
  } }
  return a / 9.;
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
  let h = max(d.y, 0.); let q = d.xz / (h + .16); let t = u.cam.w * .012;
  let a = fbm2(q * .7 + t); let b = fbm2(q * 1.9 - t * 1.6 + a * 2.2);
  let thick = smoothstep(.25, .75, a * .55 + b * .6);
  let sun = max(dot(d, u.sun.xyz), 0.);
  var c = mix(vec3f(.27, .235, .21), vec3f(.030, .034, .043), saturate(thick * 1.1 + h * .35));
  c = mix(c, dot(c, vec3f(.4, .4, .2)) * vec3f(1.9, .36, .28), u.more.w * .75);
  c += vec3f(1., .60, .32) * (pow(sun, 6.) * .34 + pow(sun, 60.) * .8) * (1. - thick * .8);
  return mix(haze(vec3f(d.x, .02, d.z)), c, smoothstep(0., .16, h));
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
fn light(s: Surf, w: vec3f, ao: f32) -> vec3f {
  let v = normalize(u.cam.xyz - w); let l = u.sun.xyz; let nl = dot(s.n, l); let nv = saturate(dot(s.n, v));
  var sh = 0.; if (nl > -.35) { sh = shadow(w, s.n); }
  let f0 = mix(vec3f(.04), s.alb, s.metal); let dif = s.alb * (1. - s.metal); let warm = vec3f(1., .22, .14);
  let sun = vec3f(1.95, 1.50, 1.12); let r = reflect(-v, s.n);
  // Flesh lets red light bleed past the edge of shadow.
  let wrap = mix(vec3f(saturate(nl)), saturate((nl + warm * .45) / (1. + warm * .45)), s.sss);
  let amb = mix(vec3f(.045, .040, .038), vec3f(.135, .150, .175), s.n.y * .5 + .5) * 1.5;
  var c = dif * (sun * wrap * sh + amb * ao);
  c += sun * sh * lobe(s.n, v, l, s.rough, f0) + haze(r) * shine(f0, s.rough, nv) * ao;
  if (s.wet > .01) { c = c * (1. - s.wet * .18) + s.wet * (sun * sh * lobe(s.n, v, l, .13, vec3f(.045)) + haze(r) * shine(vec3f(.045), .1, nv) * ao); }
  for (var i = 0; i < 4 + LAMPS; i++) {
    var at: vec4f; var ink: vec3f;
    if (i < 4) { at = vec4f(u.lpos[i].xyz, u.lcol[i].w); ink = u.lcol[i].rgb * u.lpos[i].w; } else { at = LPOS[i - 4]; ink = LCOL[i - 4]; }
    let dv = at.xyz - w; let d2 = dot(dv, dv); if (d2 > at.w * at.w) { continue; }
    let dd = sqrt(d2); let ld = dv / max(dd, .01); var k = 1. - d2 / (at.w * at.w); k = k * k / (d2 * .35 + select(.6, 2.2, i < 4));
    if (i == 4 || i == 5) { if (!roofed(w)) { k *= .15; } } // the wards keep their light in
    let n2 = dot(s.n, ld);
    c += ink * k * 1.7 * (dif * mix(vec3f(saturate(n2)), saturate((n2 + warm * .45) / (1. + warm * .45)), s.sss) + lobe(s.n, v, ld, s.rough, f0) + s.wet * lobe(s.n, v, ld, .15, vec3f(.045)));
  }
  return c + s.glow;
}
fn fog(c: vec3f, w: vec3f) -> vec3f {
  let d = w - u.cam.xyz; let t = length(d); let low = exp(-max(w.y, 0.) * .10);
  return mix(c, haze(normalize(vec3f(d.x, abs(d.y) * .3 + .04 * t, d.z))) * .82, 1. - exp(-max(t - 3., 0.) * (.006 + .008 * low)));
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
  @builtin(position) pos: vec4f, @location(0) w: vec3f, @location(1) n: vec3f, @location(2) o: vec3f,
  @location(3) @interpolate(flat) col: vec4f, @location(4) @interpolate(flat) mat: vec4f, @location(5) @interpolate(flat) size: vec3f,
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
  o.o = v.p.xyz; o.col = i.col; o.mat = i.mat; o.size = sz; o.pos = clip(o.w, i.mat.w); return o;
}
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
const GORE = vec3f(.105, .0062, .0055);
const DRY = vec3f(.050, .009, .007);

@fragment fn prop_fs(i: PropV) -> @location(0) vec4f {
  let k = i32(i.mat.x + .5); let w = i.w; let t = u.cam.w;
  var s = Surf(i.col.rgb, normalize(i.n), 1. - i.mat.y * .8, 0., i.col.rgb * i.mat.z, 0., 0.);
  let an = abs(s.n); let side = an.y < .5; let onx = an.x > an.z;
  let q = select(select(w.xy, w.zy, onx), w.xz, !side); let fq = fwidth(q); let fine = saturate(1.3 - max(fq.x, fq.y) * 40.);
  let grime = fbm2(q * .9 + 7.); var ao = 1.; var dry = 1.;
  // Rain runs down walls, and old blood with it.
  let run = noise2(vec2f(q.x * 7., q.y * .35 + 3.)) * .6 + noise2(vec2f(q.x * 19., q.y * .8)) * .4;
  let old = smoothstep(.60, .74, fbm2(q * .55 + 17.) + .10 * run * f32(side));
  if (k >= 1 && k <= 6 && side) { ao = mix(.45, 1., smoothstep(0., .9, w.y)); }
  if (k == 1) { // the yard: cracked slabs under standing water
    let g = grout(w.xz / 3., .006, fq / 3.); let slab = h21(floor(w.xz / 3.));
    let grit = noise2(q * 46.) * .5 + noise2(q * 110.) * .5; let crack = 1. - smoothstep(.0, .016, abs(fbm2(q * .8 + 40.) - .47));
    s.alb = vec3f(.155, .148, .138) * (.74 + .42 * slab * .6 + .5 * (grime - .4)) * mix(1., .72 + .55 * grit, fine);
    s.alb = mix(s.alb, s.alb * .22, max(g, crack * .8 * fine));
    s.alb = mix(s.alb, DRY * 1.1, old * .8);
    s.n = bump(w.zyx * 1.13 + w.x * .31, s.n, .10 * fine, 47.); s.rough = .72 - .2 * grit;
    let ring = abs(length(w.xz) - 9.6); s.alb = mix(s.alb, vec3f(.17, .025, .02), (1. - smoothstep(.10, .13, ring)) * .8 * smoothstep(.34, .5, grime + .12 * grit));
    let damp = smoothstep(.30, .52, fbm2(q * .23 + 3.)); var pool = smoothstep(.47, .515, fbm2(q * .23 + 3.) + .05 * (grime - .5) + g * .02);
    if (roofed(w)) { pool *= smoothstep(.62, .70, fbm2(q * .23 + 3.)); }
    s.alb *= 1. - .45 * damp; s.rough = mix(s.rough, .34, damp); s.wet = damp * .35;
    if (pool > .01) {
      var r = vec2f(noise2(q * 3. + t * .4) - .5, noise2(q * 3. - t * .3 + 5.) - .5) * .02; if (!roofed(w)) { r += ripples(w.xz) * .11 * saturate(1.4 - max(fq.x, fq.y) * 14.); }
      s.n = normalize(mix(s.n, vec3f(r.x, 1., r.y), pool)); s.alb = mix(s.alb, s.alb * .35 + DRY * .25 * old, pool); s.rough = mix(s.rough, .9, pool); s.wet = mix(s.wet, 1., pool); dry = 1. - pool;
    }
    let red = u.misc.y * (1. - f32(roofed(w)) * .92); let film = red * smoothstep(.62 - red * .42, .80 - red * .30, fbm2(q * 1.3 + 51.) + damp * .22); // what the storm leaves
    s.alb = mix(s.alb, GORE * .8, max(film * .85, pool * red * .9)); s.wet = max(s.wet, film * .8);
  } else if (k == 2) { // slaughterhouse tile
    let g = grout(q * 5., .035, fq * 5.); let id = floor(q * 5.); let h = h21(id);
    s.alb = vec3f(.46, .455, .42) * (.80 + .22 * h) * mix(.42, 1.04, smoothstep(.22, .62, grime));
    s.alb = mix(s.alb, vec3f(.10, .09, .08), step(.955, h)); s.alb = mix(s.alb, vec3f(.055, .035, .03), g);
    s.alb = mix(s.alb, DRY * 1.6, saturate(old * .9 + smoothstep(.55, .75, run) * .5 * f32(side)));
    s.rough = mix(.24 + .4 * smoothstep(.6, .3, grime), .9, g); s.wet = .35 * f32(!side); s.n = normalize(s.n + (vec3f(h21(id + 3.), h21(id + 5.), h21(id + 9.)) - .5) * .035);
  } else if (k == 3) { // plaster coming off brick
    let b = vec2f(q.x * 4. + fract(floor(q.y * 11.) * .5), q.y * 11.); let g = grout(b, .06, fq * vec2f(4., 11.));
    let brick = mix(vec3f(.17, .070, .048) * (.6 + .7 * h21(floor(b))), vec3f(.15, .14, .13), g);
    let off = smoothstep(.555, .575, fbm2(q * .8 + 31.) + .06 * noise2(q * 9.));
    let band = 1. - smoothstep(1.38, 1.40, w.y + .02 * noise2(q * 5.));
    var plaster = mix(vec3f(.36, .34, .30), vec3f(.155, .20, .175), band * smoothstep(.30, .42, fbm2(q * 2.3 + 11.)));
    plaster *= (.55 + .75 * grime) * (.72 + .4 * run); s.alb = mix(plaster, brick, off); s.rough = mix(.62, .92, off);
    s.alb *= 1. - .55 * smoothstep(.52, .80, run) * smoothstep(5., 1., w.y);
    s.alb = mix(s.alb, DRY * 1.3, old * smoothstep(2.8, .6, w.y) * .9);
    s.n = bump(w, s.n, (.07 + .13 * off) * fine, 24.); s.wet = .16 * (1. - off);
  } else if (k == 4 || k == 18) { // steel; 18 is a gun's
    let own = select(q, i.o.xz * i.size.xz * 6. + i.o.yy, k == 18); let brush = noise2(own * vec2f(4., 140.));
    s.metal = 1.; s.alb = max(s.alb, vec3f(.02)) * (.75 + .4 * brush); s.rough = .30 + .22 * brush + .1 * grime;
    if (k == 4) { let rust = smoothstep(.46, .66, grime + .12 * run); s.alb = mix(s.alb * 1.1, vec3f(.12, .045, .02) * (.6 + .8 * noise2(q * 30.)), rust); s.metal = 1. - rust; s.rough = mix(s.rough, .9, rust); }
    else { // worn edges, oily flats, spattered
      let e = max(abs(s.n.x) * abs(s.n.y), max(abs(s.n.y) * abs(s.n.z), abs(s.n.x) * abs(s.n.z))); let f = i.o * i.size;
      s.alb = mix(s.alb, vec3f(.42, .41, .39), smoothstep(.80, .93, noise3(f * 60.) * .5 + e)); s.rough = .36 + .25 * noise3(f * 90.);
      let bl = smoothstep(.60, .68, noise3(f * 26. + i.col.x * 90.)); s.alb = mix(s.alb, GORE, bl); s.metal *= 1. - bl; s.wet = bl;
    }
  } else if (k == 5) { // mortuary cabinets
    let brush = noise2(q * vec2f(3., 110.)); s.metal = .9; s.alb = vec3f(.42, .43, .43) * (.72 + .35 * brush) * mix(.45, 1., smoothstep(.2, .6, grime)); s.rough = .30 + .2 * brush;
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
    s.alb = mix(s.alb, vec3f(.085, .072, .055), dirt * .8); s.alb = mix(s.alb, vec3f(.13, .05, .022), rust); s.rough = mix(s.rough, .92, max(rust, dirt));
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
    let f = i.o * 3.; let grain = noise3(vec3f(f.x * 9., f.y * 1.6, f.z * 9.) + i.col.x * 40.); s.n = bump(i.o * i.size + i.col.xyz, s.n, .55, 60.);
    s.alb = i.col.rgb * (.45 + 1.1 * grain); s.alb = mix(s.alb, vec3f(.50, .36, .22), smoothstep(.64, .74, noise3(f * 2.1 + 7.)) * .75);
    s.alb = mix(s.alb, GORE * .7, smoothstep(.45, .7, noise3(f * 1.3))); s.sss = .8; s.rough = .5; s.wet = 1.;
  } else if (k == 11) { // blood bag: clear vinyl, half full, labelled
    let o = i.o; let tilt = .42 + .03 * sin(t * 2.4 + w.x * 4.); s.rough = .22; s.wet = 1.; s.sss = 1.;
    let film = noise3(vec3f(o.xy * 5., 1.)); s.n = bump(o * 1.3, s.n, .22, 5.);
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
    let bl = smoothstep(.42, .62, noise3(o * 19. + 3.) + .1 * n); s.alb = mix(s.alb, GORE * 1.2, bl * .9); s.rough = .5; s.wet = .35 + .6 * bl; s.sss = .4;
  } else if (k == 14) { // sandbags
    let o = i.o * i.size; let p = vec2f(o.x, o.y + o.z) * 1.; let wv = sin(p.x * 420.) * sin(p.y * 420.);
    s.alb = vec3f(.20, .165, .115) * i.col.x * (.62 + .6 * fbm2(q * 2. + i.col.x * 9.)) * mix(1., .80 + .28 * wv, saturate(1.2 - max(fq.x, fq.y) * 260.));
    s.n = bump(w, s.n, .35, 9.); s.rough = .95; ao = mix(.4, 1., saturate(s.n.y * .5 + .75)) * ao; s.wet = .10;
    let soak = smoothstep(.52, .66, fbm2(q * .9 + 21.)); s.alb = mix(s.alb, DRY * 1.7, soak); s.wet += soak * .45;
  } else if (k == 16) { // body bags
    s.n = bump(w, s.n, .75, 9.); s.alb = vec3f(.018, .019, .021); s.rough = .34; s.wet = .5; if (abs(i.o.x) < .05) { s.alb = vec3f(.12); s.metal = 1.; }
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
    let f = i.o * i.size; s.rough = .62 + .2 * noise3(f * 160.); s.alb *= .8 + .4 * noise3(f * 30.);
    let bl = smoothstep(.62, .70, noise3(f * 21. + 5.)); s.alb = mix(s.alb, GORE, bl); s.wet = bl;
  } else if (k == 8) { s.alb *= .55 + .8 * grime; s.rough = .9; if (!side && w.y > 1.) { s.wet = .5; } s.n = bump(w, s.n, .04 * fine, 26.); }
  else if (k == 9) { s.wet = i.mat.y; s.sss = .6; }
  if (u.misc.y > .01 && i.mat.w < .5 && k > 1 && k < 20 && k != 7 && k != 17 && k != 9 && k != 12 && !roofed(w)) { // blood rain on everything else: down the sides, pooled on top
    let film = u.misc.y * mix(smoothstep(.40, .56, fbm2(q * 1.9 + 23.)) * .85, smoothstep(.54, .72, run + .12 * grime), f32(side)) * .85;
    s.alb = mix(s.alb, GORE * .85, film); s.metal *= 1. - film; s.wet = max(s.wet, film * .8);
  }
  var c = light(s, w, ao); if (i.mat.w < .5) { c = fog(c, w); }
  return vec4f(c, dry);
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
  d = smin(d, rbox(m - vec3f(.030, .026, .080), vec3f(.026, .006, .008), .006), .014);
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
fn shape(id: u32, p: vec3f) -> f32 {
  var d = 1e5; let n = i32(men[id].info.x); let near = men[id].info.w > .5; let k = select(.045, .016, near); let s = men[id].info.y;
  for (var i = 0; i < n; i++) {
    let b = men[id].caps[i * 2 + 1]; var c = capsule(men[id].caps[i * 2], b, p).x; let m = floor(b.w);
    if (m == 5.) { c += .010 * sin(p.x * 91. + s) * sin(p.y * 83.) * sin(p.z * 97. + s); }
    if (m == 1. && !near) { let a = men[id].caps[i * 2].xyz; let y = length(p - a); c += .0022 * sin(y * 61. + 5. * sin(p.x * 33. + p.z * 29. + s)) * smoothstep(.0, .08, y); }
    if (m == 3. || m == 4.) { d = smin(d, c, .008); } else { d = smin(d, c, k); }
  }
  if (!near) { d += .0035 * sin(p.x * 43. + s) * sin(p.y * 37. - s) * sin(p.z * 41.); }
  let hd = men[id].head;
  if (hd.w > .5) {
    let hr = men[id].hr.xyz; let hf = men[id].hf.xyz; let q = into(p, hd.xyz, hr, cross(hr, hf), hf); let l = length(q - vec3f(0., .02, 0.));
    if (l > .27) { d = min(d, l - .19); } else { d = smin(d, skull(q, hd.w > 2.5), .014); d = min(d, min(eyes(q), teeth(q))); if (hd.w < 1.5) { d = min(d, helmet(q)); } }
  }
  let ch = men[id].chest;
  if (ch.w > .5) {
    let cr = men[id].cr.xyz; let cu = men[id].cu.xyz; let q = into(p, ch.xyz, cr, cu, cross(cu, cr)); let l = length(q + vec3f(0., .06, 0.));
    if (l > .40) { d = min(d, l - .30); } else { d = min(d, carrier(q)); }
  }
  return d;
}
struct ManV { @builtin(position) pos: vec4f, @location(0) w: vec3f, @location(1) @interpolate(flat) id: u32 }
@vertex fn man_vs(@builtin(vertex_index) vi: u32, @builtin(instance_index) ii: u32) -> ManV {
  var o: ManV; o.w = mix(men[ii].lo.xyz, men[ii].hi.xyz, verts[vi].p.xyz + .5); o.id = ii; o.pos = clip(o.w, 0.); return o;
}
struct ManF { @location(0) col: vec4f, @builtin(frag_depth) z: f32 }
@fragment fn man_fs(i: ManV) -> ManF {
  let id = i.id; let lo = men[id].lo; let hi = men[id].hi; let info = men[id].info; let hd = men[id].head; let wound = men[id].wound; let near = info.w > .5;
  let ro = u.cam.xyz; let rd = normalize(i.w - ro); let inv = 1. / rd;
  let a = (lo.xyz - ro) * inv; let b = (hi.xyz - ro) * inv; let mn = min(a, b); let mx = max(a, b);
  var t = max(max(mn.x, max(mn.y, mn.z)), .02); let far = min(mx.x, min(mx.y, mx.z));
  let px = u.up.w * 2. / u.screen.y; var best = 1e5; var bt = t;
  for (var k = 0; k < select(64, 120, near); k++) {
    if (t >= far) { break; }
    let d = shape(id, ro + rd * t); if (d / t < best) { best = d / t; bt = t; }
    if (d < max(.0003, px * t * .2)) { break; }
    t += d * .86;
  }
  let cov = 1. - smoothstep(.2, 1.6, best / px); if (cov < .06) { discard; }
  let p = ro + rd * bt; let e = vec2f(1., -1.) * max(.0012, px * bt * .6);
  var n = normalize(e.xyy * shape(id, p + e.xyy) + e.yyx * shape(id, p + e.yyx) + e.yxy * shape(id, p + e.yxy) + e.xxx * shape(id, p + e.xxx));

  // What is it? Whichever part is closest wins.
  let cr = men[id].cr.xyz; let cu = men[id].cu.xyz; let cf = cross(cu, cr); let seed = info.y; let foe = lo.w > .5; let fine = exp(-bt * .16);
  var m = 0.; var bestd = 1e5; var h = 0.; var ci = 0; var ax = vec3f(0, 1, 0); var root = p;
  for (var k = 0; k < i32(info.x); k++) {
    let c1 = men[id].caps[k * 2 + 1]; let c0 = men[id].caps[k * 2]; let c = capsule(c0, c1, p);
    if (c.x < bestd) { bestd = c.x; h = c.y; m = floor(c1.w); ci = k; root = c0.xyz; ax = normalize(c1.xyz - c0.xyz + vec3f(0., 1e-5, 0.)); }
  }
  var q = vec3f(0.); var g = vec3f(0.);
  if (hd.w > .5) {
    let hr = men[id].hr.xyz; let hf = men[id].hf.xyz; q = into(p, hd.xyz, hr, cross(hr, hf), hf);
    if (length(q) < .3) {
      let sk = skull(q, hd.w > 2.5); if (sk < bestd + .003) { bestd = sk; m = select(10., 11., hd.w > 2.5 && length(q - vec3f(.045, .115, .03)) < .072); ax = cross(hr, hf); root = hd.xyz; }
      let ey = eyes(q); if (ey < bestd) { bestd = ey; m = 8.; } let te = teeth(q); if (te < bestd) { bestd = te; m = 9.; }
      if (hd.w < 1.5) { let he = helmet(q); if (he < bestd) { bestd = he; m = select(6., 12., q.y < .02 && abs(q.x) > .07); } }
    }
  }
  if (men[id].chest.w > .5) { g = into(p, men[id].chest.xyz, cr, cu, cf); if (length(g) < .5) { let c = carrier(g); if (c < bestd) { bestd = c; m = 7.; } } }

  // Coordinates that ride with the body: along the limb, and round it.
  let rel = p - root; let along = dot(rel, ax); let off = rel - ax * along; let loc = vec3f(dot(off, cr), dot(off, cu), dot(off, cf));
  let fib = loc * 150. + (ax.x + ax.y * 1.7) + along * 9. + f32(ci) * 3.7; let body = vec3f(dot(rel, cr), dot(rel, cu), dot(rel, cf)) + f32(ci) * .37 + seed;
  let blood = select(vec3f(.108, .0075, .0062), vec3f(.066, .0055, .0095), foe);
  let rag = (noise3(body * 47.) - .5) * .20 + (noise3(body * 121.) - .5) * .12; // ragged edges for stains and tears
  let wetness = smoothstep(.44, .62, noise3(vec3f(body.x * 11., body.y * 4.5, body.z * 11.)) + rag + wound.x * .28);
  var s = Surf(vec3f(0.), n, .5, 0., vec3f(0.), 0., 0.);
  if (m == 0. || m == 5. || m == 10.) { // muscle: bundles of fibre, tendon near the joints, fascia over it
    let f1 = noise3(fib); let f2 = noise3(fib * vec3f(.33)); let sheet = noise3(body * 13. + 5.);
    s.alb = mix(vec3f(.115, .010, .010), vec3f(.36, .050, .038), f1 * .55 + f2 * .45);
    if (foe) { s.alb = mix(s.alb, vec3f(.10, .045, .070), .62); }
    let sinew = select(max(smoothstep(.13, .0, h), smoothstep(.87, 1., h)), smoothstep(.45, .7, noise3(vec3f(q.x * 60., q.y * 13., q.z * 30.))) * .6, m == 10.);
    s.alb = mix(s.alb, vec3f(.46, .34, .26) * (.6 + .6 * f1), saturate(sinew * .65 * step(m, 4.) + select(0., sinew, m == 10.)));
    s.alb = mix(s.alb, vec3f(.44, .31, .19), smoothstep(.66, .76, sheet) * .7); s.alb = mix(s.alb, select(vec3f(.12, .008, .012), vec3f(.045, .02, .09), foe), smoothstep(.022, .0, abs(noise3(body * 17.) - .5)) * .75);
    let ek = .30; let gx = vec3f(noise3(fib + vec3f(ek, 0, 0)), noise3(fib + vec3f(0, ek, 0)), noise3(fib + vec3f(0, 0, ek))) - f1;
    n = normalize(n - (cr * gx.x + cu * gx.y + cf * gx.z) / ek * .52 * fine - (vec3f(noise3(body * 40. + vec3f(.3, 0, 0)), noise3(body * 40. + vec3f(0, .3, 0)), noise3(body * 40. + vec3f(0, 0, .3))) - noise3(body * 40.)) * .7 * fine);
    if (m == 5.) { s.alb = mix(s.alb * .7, blood * 1.1, .55); s.alb = mix(s.alb, vec3f(.52, .38, .20), smoothstep(.62, .70, noise3(body * 60.)) * .7); }
    s.alb = mix(s.alb, blood, wetness * .80); s.sss = .9; s.rough = .50; s.wet = (.30 + .70 * wetness) * (.45 + .75 * noise3(body * 52.));
    if (m == 10.) { let sock = smoothstep(.026, .014, length(vec2f(abs(q.x) - .031, q.y))) * step(.02, q.z); s.alb *= 1. - .82 * sock; let mouth = smoothstep(.030, .016, abs(q.y + .0745)) * step(abs(q.x), .040) * step(.05, q.z); s.alb = mix(s.alb, blood * .5, mouth); s.alb = mix(s.alb, blood, smoothstep(.45, .6, noise3(vec3f(q.x * 55., q.y * 9., 2. + seed))) * step(q.y, -.0) * .8); }
  } else if (m == 1. || m == 2. || m == 7. || m == 6. || m == 12.) { // cloth, leather, webbing, helmet
    let dark = !foe; var tone = select(vec3f(.27, .255, .215), vec3f(.040, .043, .040), dark); let fold = noise3(vec3f(body.x * 8., body.y * 21., body.z * 8.));
    let weave = sin(body.x * 1500.) * sin(body.y * 1500.);
    if (m == 1.) {
      tone *= .62 + .75 * fold; n = normalize(n - (vec3f(noise3(body * vec3f(9., 24., 9.) + vec3f(.4, 0, 0)), noise3(body * vec3f(9., 24., 9.) + vec3f(0, .4, 0)), noise3(body * vec3f(9., 24., 9.) + vec3f(0, 0, .4))) - fold) * 1.1); s.rough = .95;
      let tear = noise3(body * 9. + 40.) + rag * .7 + wound.x * .16; if (tear > .74) { let f1 = noise3(fib); tone = mix(vec3f(.12, .008, .008), vec3f(.34, .045, .034), f1); if (foe) { tone = mix(tone, vec3f(.09, .04, .06), .5); } s.sss = .8; s.wet = .9; s.rough = .5; } else if (tear > .70) { tone *= .4; }
      let band = f32(ci) ; if (h > .30 && h < .62 && men[id].cr.w > .5 && (band == men[id].cr.w || band == men[id].cu.w)) { tone = select(vec3f(.30, .012, .012), vec3f(.075, .115, .24), foe) * (.6 + .7 * fold); s.wet = 0.; s.sss = 0.; }
    } else if (m == 2.) { tone = vec3f(.030, .024, .020) * (.7 + .7 * fold); s.rough = .55; if (near) { tone *= 1. + .4 * noise3(loc * 300.); } }
    else if (m == 6.) { // helmet cover, stencilled band
      tone *= .75 + .5 * noise3(q * 46.); s.rough = .78; if (abs(q.y - .062) < .011) { tone = select(vec3f(.24, .012, .012), vec3f(.07, .11, .23), foe); }
      let hole = length(q.xy - vec2f(h11(seed) * .1 - .05, .085)); if (hole < .009 && q.z > 0. && wound.x > .4) { tone = vec3f(.004); } if (abs(q.y - .098) < .03 && abs(q.x) < .02 && q.z > .1) { tone = vec3f(.02); s.metal = .8; s.rough = .4; }
    } else if (m == 12.) { tone = vec3f(.022); s.rough = .7; }
    else { let rows = smoothstep(.30, .40, abs(fract(g.y * 26.) - .5)); tone *= (.62 + .5 * rows) * (.8 + .4 * fold); s.rough = .9; if (abs(g.x) < .135 && abs(g.y - .035) < .018 && g.z > .1) { tone = select(vec3f(.26, .012, .012), vec3f(.07, .11, .23), foe); } }
    tone *= 1. + .16 * weave * saturate(fine * 2.6 - 1.5) * step(m, 1.);
    let soak = smoothstep(.50, .66, noise3(body * vec3f(7., 4., 7.) + 11.) + rag + wound.x * .22 + .03 * step(m, 1.)); tone = mix(tone, blood * mix(.35, .75, fold), soak * .90); s.wet = max(s.wet, soak * .42 * noise3(body * 33.) * 1.5);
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
  let d = dot(p - ro, u.fwd.xyz); var o: ManF;
  if (near) { o.z = .5 + .5 * u.fwd.w / d; } else { c = fog(c, p); o.z = u.fwd.w / d; }
  o.z = clamp(o.z, 0., 1.); o.col = vec4f(c, cov); return o;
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
/// How deep the blood lies at `p`, negative where there is none.
fn splat(p: vec2f, seed: f32, wall: f32, age: f32) -> f32 {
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
  if (wall > .5) { for (var i = 0; i < 5; i++) { // and it runs
    let f = f32(i); let x = (h11(seed * 2.1 + f) - .5) * .5; let len = (.15 + .75 * h11(seed + f * 5.)) * saturate(age * (.10 + .2 * h11(f + seed))); let y = clamp(p.y, -len, .05);
    d = max(d, .007 + .009 * smoothstep(-len + .06, -len, p.y) - length(p - vec2f(x + .010 * sin(p.y * 17. + f), y)));
  } }
  return d;
}
@fragment fn decal_fs(i: DecV) -> @location(0) vec4f {
  let wall = f32(abs(i.n.y) < .5); let age = u.cam.w - i.info.z; let pool = i.info.w > .5; let sd = i.info.x; var d: f32; var g: vec2f; let e = .012;
  if (pool) {
    let c = i.uv; d = .70 + .22 * noise2(c * 1.8 + sd) + .07 * noise2(c * 6. + sd) - length(c); g = vec2f(noise2((c + vec2f(e, 0.)) * 6. + sd) - noise2(c * 6. + sd), noise2((c + vec2f(0., e)) * 6. + sd) - noise2(c * 6. + sd)) * .07 / e - c / max(length(c), .01);
  } else { d = splat(i.uv, sd, wall, age); g = vec2f(splat(i.uv + vec2f(e, 0), sd, wall, age) - d, splat(i.uv + vec2f(0, e), sd, wall, age) - d) / e; }
  let aa = fwidth(d) + .002; var a = smoothstep(-aa, aa, d); if (a < .01) { discard; }
  let lip = 1. - smoothstep(0., .05, d); let t = cross(i.n, i.r) * select(1., -1., cross(i.n, i.r).y < 0. && wall > .5); let dried = saturate((age - 8.) / 45.); let thick = smoothstep(0., .13, d);
  var n = normalize(i.n - (i.r * g.x + t * g.y) * lip * .45); n = bump(i.w, n, .05 + .07 * dried, 21.);
  let foe = i.info.y > .5; let fresh = mix(select(vec3f(.125, .0070, .0055), vec3f(.078, .0050, .008), foe), select(vec3f(.078, .0040, .0034), vec3f(.046, .0032, .0052), foe), thick);
  var s = Surf(mix(fresh, vec3f(.040, .008, .006), dried), n, .55, 0., vec3f(0.), .3, mix(1., .25, dried));
  a *= mix(.86, .985, thick); return vec4f(fog(light(s, i.w, 1.), i.w), a);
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
  let r = length(i.uv); if (r > 1.) { discard; }
  let o = i.info.x * 40.; let warp = vec2f(noise2(i.uv * 3.1 + o), noise2(i.uv * 3.1 - o)) - .5; let n = fbm2((i.uv + warp * .7) * i.info.w + o);
  let body = n * 1.45 * (1. - r * r) - i.info.y * .55; let a = smoothstep(.10, .62, body) * i.col.a * smoothstep(0., 1., i.soft); // no hard line where a cloud meets the floor
  if (i.info.z > .5) { let hot = smoothstep(.25, .75, body); return vec4f(mix(vec3f(1.1, .16, .02), vec3f(6., 3.2, 1.2), hot * hot), smoothstep(.08, .34, body) * i.col.a); }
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
@fragment fn rain_fs(i: RainV) -> @location(0) vec4f { return vec4f(mix(vec3f(.62, .66, .72), vec3f(.20, .008, .008), i.red), i.a * sin(i.uv.y * PI) * (1. - abs(i.uv.x * 2. - 1.))); }

// ---- sky, resolve and post -------------------------------------------------------------------

struct FullV { @builtin(position) pos: vec4f, @location(0) uv: vec2f }
@vertex fn full_vs(@builtin(vertex_index) i: u32) -> FullV {
  let p = vec2f(f32((i << 1u) & 2u), f32(i & 2u)); return FullV(vec4f(p * 2. - 1., 0., 1.), vec2f(p.x, 1. - p.y));
}
fn ray(uv: vec2f) -> vec3f { let p = vec2f(uv.x * 2. - 1., 1. - uv.y * 2.); return u.fwd.xyz + u.right.xyz * p.x * u.right.w + u.up.xyz * p.y * u.up.w; }
@fragment fn sky_fs(i: FullV) -> @location(0) vec4f { return vec4f(sky(normalize(ray(i.uv))), 1.); }

/// Distance ahead of the camera at `uv`; the gun in your hands reads as negative, the sky as huge.
fn depth(uv: vec2f) -> f32 {
  let sz = vec2f(textureDimensions(deep)); let z = textureLoad(deep, vec2i(clamp(uv * sz, vec2f(0.), sz - 1.)), 0);
  if (z > .5) { return -u.fwd.w * .5 / max(z - .5, 1e-5); } return u.fwd.w / max(z, 1e-6);
}
fn seen(uv: vec2f, d: f32) -> vec3f { return vec3f((uv.x * 2. - 1.) * u.right.w * d, (1. - uv.y * 2.) * u.up.w * d, d); }
@fragment fn ao_fs(i: FullV) -> @location(0) vec4f {
  let d = depth(i.uv); if (d < 0. || d > 60.) { return vec4f(1.); }
  let px = 1.5 / vec2f(textureDimensions(deep)); let p = seen(i.uv, d);
  let l = depth(i.uv - vec2f(px.x, 0.)); let r = depth(i.uv + vec2f(px.x, 0.)); let a = depth(i.uv - vec2f(0., px.y)); let b = depth(i.uv + vec2f(0., px.y));
  let dx = select(p - seen(i.uv - vec2f(px.x, 0.), l), seen(i.uv + vec2f(px.x, 0.), r) - p, abs(r - d) < abs(l - d));
  let dy = select(p - seen(i.uv - vec2f(0., px.y), a), seen(i.uv + vec2f(0., px.y), b) - p, abs(b - d) < abs(a - d));
  let n = normalize(cross(dx, dy)); let m = select(n, -n, n.z > 0.);
  let rad = min(.60 / d / u.up.w * .5, .22); let j = fract(52.9829189 * fract(dot(floor(i.pos.xy), vec2f(.06711056, .00583715)))); var o = 0.;
  for (var k = 0; k < 12; k++) {
    let f = (f32(k) + j) / 12.; let t = f * 15.1 + j * 6.283; let q = i.uv + vec2f(cos(t) * u.up.w / u.right.w, sin(t)) * rad * f; let e = depth(q); if (e < 0.) { continue; }
    let v = seen(q, e) - p; let vv = dot(v, v); o += max(dot(v, m) - .012 * d * .3, 0.) / (vv + .012) * saturate(1.3 - vv * 1.6) * .19;
  }
  return vec4f(saturate(1. - o * .62), 0., 0., 1.);
}
fn tap(uv: vec2f) -> vec3f { return textureSampleLevel(texa, lin, uv, 0.).rgb; }
/// Glow from the lamps through the wet air between the camera and `d` metres away along `r`.
fn halo(r: vec3f, d: f32) -> vec3f {
  var c = vec3f(0.); let l = length(r); let v = r / l; let far = min(d * l, 70.);
  for (var i = 2; i < LAMPS - 1; i++) { let q = LPOS[i].xyz - u.cam.xyz; let b = dot(q, v); let h = sqrt(max(dot(q, q) - b * b, .06)); c += LCOL[i] * (atan((far - b) / h) + atan(b / h)) / h; }
  return c * .0042;
}
@fragment fn resolve_fs(i: FullV) -> @location(0) vec4f {
  let s = textureSampleLevel(texa, lin, i.uv, 0.); var c = s.rgb; let d = depth(i.uv); let px = 1. / vec2f(textureDimensions(texb)); let r = ray(i.uv);
  let ao = (textureSampleLevel(texb, lin, i.uv + px * vec2f(1., .5), 0.).r + textureSampleLevel(texb, lin, i.uv + px * vec2f(-.5, 1.), 0.).r + textureSampleLevel(texb, lin, i.uv + px * vec2f(-1., -.5), 0.).r + textureSampleLevel(texb, lin, i.uv + px * vec2f(.5, -1.), 0.).r) * .25;
  if (d > 0.) { c *= mix(ao, 1., .12); }
  let wet = saturate(1. - s.a);
  if (wet > .04 && d > 0. && d < 45.) { // trace what the puddle sees
    let w = u.cam.xyz + r * d; let v = normalize(r); var rip = vec2f(noise2(w.xz * 3. + u.cam.w * .4) - .5, noise2(w.xz * 3. - u.cam.w * .3 + 5.) - .5) * .02; if (!roofed(w)) { rip += ripples(w.xz) * .05 * saturate(1.3 - d * .08); }
    let n = normalize(vec3f(rip.x, 1., rip.y)); let o = reflect(v, n); let j = fract(52.9829189 * fract(dot(i.pos.xy, vec2f(.06711056, .00583715)))); var last = 0.; var hit = vec3f(0.); var got = 0.;
    for (var k = 0; k < 26; k++) {
      let t = .08 + pow((f32(k) + j) / 26., 2.2) * 26.; let q = w + o * t - u.cam.xyz; let z = dot(q, u.fwd.xyz); if (z < .1) { break; }
      let uv = vec2f(dot(q, u.right.xyz) / u.right.w, -dot(q, u.up.xyz) / u.up.w) / z * .5 + .5; if (any(uv < vec2f(0.)) || any(uv > vec2f(1.))) { break; }
      let e = depth(uv);
      if (e > 0. && e < z && z - e < .35 + (t - last) * 1.4) {
        var a = last; var b = t; var at = uv;
        for (var m = 0; m < 5; m++) { let h = (a + b) * .5; let g = w + o * h - u.cam.xyz; let gz = dot(g, u.fwd.xyz); at = vec2f(dot(g, u.right.xyz) / u.right.w, -dot(g, u.up.xyz) / u.up.w) / gz * .5 + .5; if (depth(at) < gz) { b = h; } else { a = h; } }
        let edge = smoothstep(vec2f(0.), vec2f(.08), at) * smoothstep(vec2f(0.), vec2f(.08), 1. - at); got = edge.x * edge.y; let sp = px * 1.5; hit = (min(tap(at + sp), vec3f(1.4)) + min(tap(at - sp), vec3f(1.4)) + min(tap(at + sp * vec2f(1., -1.)), vec3f(1.4)) + min(tap(at + sp * vec2f(-1., 1.)), vec3f(1.4))) * .25; break;
      }
      last = t;
    }
    let f = .045 + .955 * pow(1. - saturate(dot(n, -v)), 5.); c += (hit - haze(o)) * got * f * wet * exp(-d * .02);
  }
  return vec4f(max(c, vec3f(0.)) + halo(r, select(d, 60., d < 0.)), 1.);
}
@fragment fn bright_fs(i: FullV) -> @location(0) vec4f {
  let px = 1. / vec2f(textureDimensions(texa)); let m = vec3f(12.);
  let c = (min(tap(i.uv + px), m) + min(tap(i.uv - px), m) + min(tap(i.uv + px * vec2f(1, -1)), m) + min(tap(i.uv + px * vec2f(-1, 1)), m)) * .25;
  return vec4f(c * smoothstep(.75, 2.4, max(c.r, max(c.g, c.b))), 1.);
}
fn blur(uv: vec2f, d: vec2f) -> vec3f {
  var c = tap(uv) * .19; var w = array<f32, 5>(.165, .115, .068, .036, .016);
  for (var k = 0; k < 5; k++) { let o = d * (f32(k) * 1.8 + 1.2); c += (tap(uv + o) + tap(uv - o)) * w[k]; }
  return c;
}
@fragment fn blurx_fs(i: FullV) -> @location(0) vec4f { return vec4f(blur(i.uv, vec2f(1. / f32(textureDimensions(texa).x), 0.)), 1.); }
@fragment fn blury_fs(i: FullV) -> @location(0) vec4f { return vec4f(blur(i.uv, vec2f(0., 1. / f32(textureDimensions(texa).y))), 1.); }

fn film(y: vec3f) -> vec3f { let x = y * 1.12; return saturate((x * (2.51 * x + .03)) / (x * (2.43 * x + .59) + .14)); }
/// Blood flung onto the camera: how thick it is at `p`.
fn lens(p: vec2f, amt: f32, seed: f32) -> f32 {
  var d = 0.; if (amt < .02) { return 0.; }
  for (var i = 0; i < 18; i++) { // mostly specks, a few that run, none over the sights
    let f = f32(i) * 1.7 + seed; let a = h11(f) * 6.283; let c = vec2f(cos(a) * 1.05, sin(a) * .62) * (.42 + .58 * h11(f + 5.7)); let h = h11(f + 2.2);
    let r = (.004 + .050 * h * h * h) * sqrt(amt); let v = p - c; let len = r * 5. * h11(f + 3.) * (1.6 - amt); let run = clamp(v.y, 0., len);
    d = max(d, smoothstep(r, r * .7, length(v - vec2f(0., run)) * (1. + .5 * run / max(len, .001)) + r * .5 * (noise2(p * 40. + f) - .5)));
  }
  return d;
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
@fragment fn post_fs(i: FullV) -> @location(0) vec4f {
  let q = i.uv - .5; let r = dot(q, q); let hurt = u.screen.z; let low = u.screen.w; let asp = q * vec2f(u.screen.x / u.screen.y, 1.); let px = 1. / u.screen.xy;
  let drops = max(lens(asp, saturate(u.more.x * 1.5), floor(u.more.y)), smoothstep(.0, .10, fbm2(asp * 5.6 + 3.) * .62 - .62 + max(hurt, low) * smoothstep(.04, .42, r) * .62));
  let e = .006; let gx = lens(asp + vec2f(e, 0.), saturate(u.more.x * 1.5), floor(u.more.y)) - drops; let uv = i.uv + drops * vec2f(gx, noise2(i.uv * 30.) - .5) * .02; let ca = .0009 + hurt * .005;
  var c = vec3f(tap(uv + q * ca).r, tap(uv).g, tap(uv - q * ca).b);
  let soft = (tap(uv + px * vec2f(1., 0.)) + tap(uv - px * vec2f(1., 0.)) + tap(uv + px * vec2f(0., 1.)) + tap(uv - px * vec2f(0., 1.))) * .25; c = max(c + clamp(c - soft, vec3f(-.25), vec3f(.25)) * .42, vec3f(0.));
  c += textureSampleLevel(texb, lin, uv, 0.).rgb * .42;
  c = pow(film(c), vec3f(1. / 2.2));
  // Grade: pull the colour out of everything that is not blood, cool the shadows, warm the lights.
  let y = dot(c, vec3f(.3, .55, .15)); let red = saturate((c.r - max(c.g, c.b)) * 3.2); c = mix(vec3f(y), c, mix(.72, 1.0, red)); c = mix(c * vec3f(.94, .99, 1.06), c * vec3f(1.05, 1., .94), smoothstep(.1, .7, y));
  c = mix(c, smoothstep(vec3f(0.), vec3f(1.), c), .42); c *= 1. - r * 1.05;
  c = mix(c, c * vec3f(.30, .012, .015) + vec3f(.085, 0., .002), saturate(drops * .93));
  c = mix(c, vec3f(y * .75, y * .10, y * .09), u.misc.x);
  if (u.more.z > .002) {
    let wide = u.screen.x / u.screen.y; let p = vec2f(i.uv.x * wide, i.uv.y); let d = flood(p, u.more.z, wide); let fw = 1.5 / u.screen.y;
    c *= 1. - .45 * u.more.z * smoothstep(-.030, .0, d - .004);
    if (d > -fw) {
      let s = .0025; let g = vec2f(flood(p + vec2f(s, 0.), u.more.z, wide) - d, flood(p + vec2f(0., s), u.more.z, wide) - d) / s; let lip = 1. - smoothstep(0., .011, d);
      let n = normalize(vec3f(-g * lip * 1.5 + (vec2f(noise2(p * vec2f(26., 7.) - vec2f(0., u.cam.w * .10)), noise2(p * vec2f(24., 7.) + 9.)) - .5) * .35, 1.)); let r = reflect(vec3f(0., 0., -1.), n);
      let see = pow(film(tap(i.uv + n.xy * .035)), vec3f(1. / 2.2)); var b = mix(see * vec3f(.60, .03, .03) + vec3f(.10, .0, .002), vec3f(.235, .004, .010), smoothstep(.0, .012, d));
      b *= .62 + .55 * saturate(n.y * -.8 + n.x * -.4 + .55); b += vec3f(1., .90, .84) * (smoothstep(.965, .995, dot(r, normalize(vec3f(-.42, -.62, .66)))) * .85 + smoothstep(.90, .99, dot(r, normalize(vec3f(.70, .10, .70)))) * .10);
      c = mix(c, b, smoothstep(-fw, fw, d));
    }
  }
  c += (h21(i.uv * u.screen.xy + fract(u.cam.w) * 91.) - .5) * .030 * (1.2 - y);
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
