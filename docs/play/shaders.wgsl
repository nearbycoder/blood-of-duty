// Blood of Duty: the GPU programs.
//
// Three ideas carry the look. Soldiers are not meshes: each is a handful of tapered capsules
// melted together in a distance field and raymarched inside its bounding box, so limbs flow into
// one another like liquid. Everything else is an instanced primitive with a procedural material.
// And the camera needs no matrices: clip space comes straight from the view axes, with reversed
// depth for precision.
diagnostic(off, derivative_uniformity);

struct Uni {
  cam: vec4f, right: vec4f, up: vec4f, fwd: vec4f, sun: vec4f, screen: vec4f,
  lpos: array<vec4f, 4>, lcol: array<vec4f, 4>, misc: vec4f,
}
struct Vert { p: vec4f, n: vec4f }
struct Inst { ax: vec4f, ay: vec4f, az: vec4f, pos: vec4f, col: vec4f, mat: vec4f } // mat: kind, gloss, glow, view-model flag
struct Man { lo: vec4f, hi: vec4f, head: vec4f, face: vec4f, info: vec4f, caps: array<vec4f, 28> }
struct Decal { pos: vec4f, n: vec4f, info: vec4f }
struct Hud { rect: vec4f, col: vec4f, info: vec4f }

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

const ART = vec3f(0.50, 0.006, 0.012);
const VEN = vec3f(0.055, 0.02, 0.40);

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
fn fbm2(p: vec2f) -> f32 { return noise2(p) * .5 + noise2(p * 2.03) * .25 + noise2(p * 4.1) * .125 + noise2(p * 8.3) * .0625; }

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
  let c = sunclip(w + n * .05); let uv = c.xy * vec2f(.5, -.5) + .5; let px = 1.3 / f32(textureDimensions(smap).x);
  var a = 0.;
  for (var y = -1; y <= 1; y++) { for (var x = -1; x <= 1; x++) {
    a += textureSampleCompareLevel(smap, scmp, uv + vec2f(f32(x), f32(y)) * px, c.z - .0011);
  } }
  return a / 9.;
}

fn haze(d: vec3f) -> vec3f {
  let h = max(d.y, 0.); let s = max(dot(d, u.sun.xyz), 0.);
  return mix(vec3f(.62, .17, .09), vec3f(.045, .035, .085), pow(h, .42)) + vec3f(1., .45, .18) * (pow(s, 7.) * .55 + pow(s, 40.) * .5);
}
fn sky(d: vec3f) -> vec3f {
  let h = max(d.y, 0.); let q = d.xz / (h + .12);
  let cl = smoothstep(.42, .75, fbm2(q * 1.3 + u.cam.w * .008));
  let c = mix(haze(d), vec3f(.42, .06, .045) + vec3f(.5, .16, .05) * pow(max(dot(d, u.sun.xyz), 0.), 4.), cl * .75 * smoothstep(0., .18, h));
  return c + vec3f(1., .62, .35) * pow(max(dot(d, u.sun.xyz), 0.), 350.) * 14.;
}

struct Surf { alb: vec3f, n: vec3f, gloss: f32, spec: f32, glow: f32, sss: f32 }

fn light(s: Surf, w: vec3f, ao: f32) -> vec3f {
  let v = normalize(u.cam.xyz - w); let l = u.sun.xyz; let h = normalize(l + v);
  let nl = dot(s.n, l); var sh = 0.; if (nl > -.3) { sh = shadow(w, s.n); }
  let dif = mix(max(nl, 0.), saturate(nl * .6 + .4), s.sss);
  let sun = vec3f(3.1, 1.95, 1.15);
  let amb = mix(vec3f(.15, .085, .08), vec3f(.20, .20, .32), s.n.y * .5 + .5) * ao;
  var c = s.alb * (sun * dif * sh + amb);
  let fr = pow(1. - saturate(dot(s.n, v)), 5.); let pw = exp2(2. + s.gloss * 9.);
  c += sun * sh * step(0., nl) * pow(saturate(dot(s.n, h)), pw) * s.spec * (pw * .04 + .3);
  let r = reflect(-v, s.n);
  c += haze(normalize(vec3f(r.x, abs(r.y) + .02, r.z))) * (s.spec * .13 + fr * s.spec * .75) * s.gloss * ao;
  for (var i = 0; i < 4; i++) {
    let dv = u.lpos[i].xyz - w; let dd = length(dv); let k = saturate(1. - dd / max(u.lcol[i].w, .01));
    if (k <= 0.) { continue; }
    let d = dv / max(dd, .01);
    c += u.lcol[i].rgb * u.lpos[i].w * k * k * (s.alb * saturate(dot(s.n, d) * .8 + .2) + s.spec * pow(saturate(dot(s.n, normalize(d + v))), pw) * .8);
  }
  return c + s.alb * s.glow;
}
fn fog(c: vec3f, w: vec3f) -> vec3f {
  let d = w - u.cam.xyz; let t = length(d); let k = 1. - exp(-max(t - 6., 0.) * .0085);
  return mix(c, haze(normalize(vec3f(d.x, abs(d.y) * .3 + .02 * t, d.z))) * .8, k);
}

// ---- instanced props -------------------------------------------------------------------------

struct PropV {
  @builtin(position) pos: vec4f, @location(0) w: vec3f, @location(1) n: vec3f, @location(2) o: vec3f,
  @location(3) @interpolate(flat) col: vec4f, @location(4) @interpolate(flat) mat: vec4f, @location(5) @interpolate(flat) size: vec3f,
}
@vertex fn prop_vs(@builtin(vertex_index) vi: u32, @builtin(instance_index) ii: u32) -> PropV {
  let i = insts[ii]; let p = verts[vi].p.xyz; let n = verts[vi].n.xyz; var o: PropV;
  o.w = i.pos.xyz + i.ax.xyz * p.x + i.ay.xyz * p.y + i.az.xyz * p.z;
  let sz = vec3f(length(i.ax.xyz), length(i.ay.xyz), length(i.az.xyz));
  o.n = i.ax.xyz * n.x / (sz.x * sz.x) + i.ay.xyz * n.y / (sz.y * sz.y) + i.az.xyz * n.z / (sz.z * sz.z);
  o.o = p; o.col = i.col; o.mat = i.mat; o.size = sz; o.pos = clip(o.w, i.mat.w); return o;
}
@vertex fn prop_shadow(@builtin(vertex_index) vi: u32, @builtin(instance_index) ii: u32) -> @builtin(position) vec4f {
  let i = insts[ii]; let p = verts[vi].p.xyz;
  if (i.mat.w > .5) { return vec4f(9., 9., 9., 1.); }
  return sunclip(i.pos.xyz + i.ax.xyz * p.x + i.ay.xyz * p.y + i.az.xyz * p.z);
}

fn bump(w: vec3f, n: vec3f, amt: f32, f: f32) -> vec3f {
  let e = .02; let a = noise3(w * f);
  return normalize(n - amt * (vec3f(noise3((w + vec3f(e, 0, 0)) * f), noise3((w + vec3f(0, e, 0)) * f), noise3((w + vec3f(0, 0, e)) * f)) - a) / e / f);
}
fn grout(p: vec2f, w: f32, fw: vec2f) -> f32 {
  let a = abs(fract(p) - .5); let f = fw + .001; let g = smoothstep(.5 - w - f, .5 - w + f, a);
  return max(g.x, g.y) * (1. - smoothstep(.25, .8, max(fw.x, fw.y)));
}
fn bloodmark(e: vec2f, r0: f32, lo: f32, hi: f32) -> bool { // a drop: round below, pointed above
  let r = r0 * (1. - smoothstep(lo, hi, e.y)); return length(vec2f(e.x, min(e.y, 0.))) < r;
}

@fragment fn prop_fs(i: PropV) -> @location(0) vec4f {
  let k = i32(i.mat.x + .5); let w = i.w;
  var s = Surf(i.col.rgb, normalize(i.n), i.mat.y, .25 + i.mat.y * .6, i.mat.z, 0.);
  let an = abs(s.n); let side = an.y < .5; let onx = an.x > .5;
  let q = select(select(w.xy, w.zy, onx), w.xz, !side); let fq = fwidth(q);
  let grime = fbm2(q * .9 + 7.); var ao = 1.;
  if (k >= 1 && k <= 9 && side) { ao = mix(.55, 1., smoothstep(0., 1.1, w.y)); }
  if (k == 1) { // floor: stained clinical slabs
    let g = grout(q * .5, .012, fq * .5);
    s.alb *= .80 + .22 * h21(floor(q * .5)); s.alb *= mix(.62, 1.08, smoothstep(.2, .7, grime));
    s.alb = mix(s.alb, s.alb * .35, g); s.gloss *= mix(.5, 1.2, grime) * (1. - g);
    let ring = abs(length(w.xz) - 9.6); s.alb = mix(s.alb, vec3f(.55, .05, .05), (1. - smoothstep(.10, .14, ring)) * .75 * step(.3, grime + .1));
  } else if (k == 2) { // glazed tile
    let g = grout(q * 2.5, .03, fq * 2.5); s.alb *= .88 + .16 * h21(floor(q * 2.5));
    s.alb = mix(s.alb, s.alb * .4, g); s.alb *= mix(.6, 1.05, smoothstep(.15, .6, grime)); s.gloss *= 1. - g;
  } else if (k == 3) { // plaster over tile, with a painted band
    let lowr = 1. - smoothstep(1.28, 1.30, w.y); let g = grout(q * 2.5, .03, fq * 2.5) * lowr;
    s.alb = mix(s.alb, vec3f(.40, .52, .50), lowr * .8);
    s.alb = mix(s.alb, vec3f(.50, .05, .05), smoothstep(1.27, 1.29, w.y) * (1. - smoothstep(1.41, 1.43, w.y)));
    s.alb = mix(s.alb, s.alb * .45, g); s.gloss = mix(.12, .75, lowr) * (1. - g);
    s.alb *= mix(.55, 1.06, smoothstep(.2, .62, grime));
    s.alb = mix(s.alb, vec3f(.36, .27, .22), smoothstep(.62, .70, fbm2(q * 1.7 + 31.)) * .7 * (1. - lowr));
  } else if (k == 4) { // steel
    s.alb *= .8 + .3 * noise2(q * vec2f(3., 60.)); s.alb = mix(s.alb, vec3f(.30, .13, .07), smoothstep(.55, .72, grime) * .6);
  } else if (k == 5) { // fridge: lit glass doors racked with bags
    if (side) {
      let a = select(i.o.xy, i.o.zy, onx) * 2.; let n = max(1., round(select(i.size.x, i.size.z, onx) / 1.1));
      let d = vec2f(fract((a.x * .5 + .5) * n) * 2. - 1., a.y);
      s.alb *= mix(1., .5, step(.94, abs(d.x)));
      if (abs(d.x) < .74 && abs(d.y - .05) < .82) {
        let b = vec2f(d.x * 2.6, d.y * 4.2); let bf = fract(b) - .5;
        let bag = 1. - smoothstep(.30, .36, length(bf * vec2f(1.2, 1.)) + .05 * sin(b.y * 9.));
        let bl = select(vec3f(.75, .62, .30), vec3f(.6, .01, .02), h21(floor(b) + floor(w.xz * .3)) > .25);
        s.alb = mix(vec3f(.30, .50, .55), bl, bag); s.glow = .55 + .25 * bag; s.gloss = 1.; s.spec = .9;
      }
    }
    s.alb *= mix(.7, 1.04, smoothstep(.2, .6, grime));
  } else if (k == 6) { // van livery: a stripe and a drop
    let paint = select(ART * 1.2, VEN * 2., i.mat.z > 0.);
    if (side) {
      let d = vec2f(select(i.o.x * i.size.x, i.o.z * i.size.z, onx), w.y - 1.9);
      if (abs(d.y + .62) < .11 || (!onx && i.size.x > 3. && bloodmark(d - vec2f(0., .1), .34, -.1, .75))) { s.alb = paint; }
    }
    s.glow = 0.; s.alb *= mix(.65, 1.04, smoothstep(.2, .6, grime + .25 * smoothstep(.4, 2., w.y)));
  } else if (k == 7) { // the tank: churning blood behind glass
    let a = atan2(w.z, w.x); let t = u.cam.w;
    let f = noise3(vec3f(cos(a) * 2.2, w.y * .8 - t * .5, sin(a) * 2.2)) * .65 + noise3(vec3f(cos(a) * 5., w.y * 2. - t * .9, sin(a) * 5.)) * .35;
    let lvl = 5.35 + .07 * sin(a * 5. + t * 2.);
    let bub = smoothstep(.78, .84, noise3(vec3f(cos(a) * 9., w.y * 5. - t * 2.2, sin(a) * 9.)));
    if (w.y < lvl) { s.alb = mix(vec3f(.25, 0., .01), vec3f(.95, .05, .03), f * 1.2) + bub * .25; s.glow = .5; } else { s.alb = vec3f(.30, .40, .42); s.glow = .1; }
    s.gloss = 1.; s.spec = 1.;
  } else if (k == 10) { // wet flesh
    s.n = bump(w, s.n, .12, 24.); s.alb *= .75 + .5 * noise3(w * 16.); s.sss = .6; s.spec = 1.1;
  } else if (k == 11 || k == 14) { // blood bag: clear plastic, sloshing, labelled
    let o = i.o; let lvl = .62 + .03 * sin(u.cam.w * 3. + w.x * 4.);
    s.sss = .7; s.spec = 1.2; s.glow = max(s.glow, .12);
    if (k == 11 && o.y > lvl) { s.alb = mix(s.alb, vec3f(.80, .74, .70), .75); }
    if (abs(o.x) < .52 && o.y > -.30 && o.y < .34 && abs(o.z) > .25) {
      s.alb = vec3f(.88, .86, .80); s.glow = 0.; s.gloss = .3;
      if (bloodmark(vec2f(o.x, o.y - .02), .17, -.02, .28)) { s.alb = i.col.rgb * 1.1; }
      if (abs(o.y + .24) < .015 || abs(o.y - .30) < .012) { s.alb *= .3; }
    }
  } else if (k == 12) { // eyeball, looking down +z
    let e = normalize(i.o); let d = acos(clamp(e.z, -1., 1.)); let a = atan2(e.y, e.x);
    let vein = smoothstep(.70, .78, noise3(e * 9.)) * smoothstep(.5, 1.6, d);
    s.alb = mix(vec3f(.92, .88, .82), vec3f(.75, .08, .06), saturate(vein * .8 + smoothstep(2.1, 2.9, d)));
    s.alb = mix(s.alb, i.col.rgb * (.6 + .8 * noise2(vec2f(a * 9., d * 6.))), 1. - smoothstep(.50, .54, d));
    if (d < .24) { s.alb = vec3f(.01); }
    s.gloss = 1.; s.spec = 1.3;
  } else if (k == 13) { // bone
    s.alb *= .82 + .3 * noise3(w * 30.); s.sss = .3;
    s.alb = mix(s.alb, vec3f(.40, .03, .03), smoothstep(.56, .70, noise3(w * 11. + 3.)) * .75);
  }
  var c = light(s, w, ao); if (i.mat.w < .5) { c = fog(c, w); }
  return vec4f(c, 1.);
}

// ---- soldiers --------------------------------------------------------------------------------

fn smin(a: f32, b: f32, k: f32) -> f32 { let h = max(k - abs(a - b), 0.) / k; return min(a, b) - h * h * k * .25; }
fn body(id: u32, p: vec3f) -> f32 {
  var d = 1e5; let n = i32(men[id].info.x); let s = men[id].info.y; let t = u.cam.w;
  for (var i = 0; i < n; i++) {
    let a = men[id].caps[i * 2]; let b = men[id].caps[i * 2 + 1];
    let pa = p - a.xyz; let ba = b.xyz - a.xyz; let h = saturate(dot(pa, ba) / max(dot(ba, ba), 1e-6));
    d = smin(d, length(pa - ba * h) - mix(a.w, b.w, h), men[id].face.w * -.055 + .085);
  }
  return d + (.0085 - .006 * men[id].face.w) * sin(p.x * 23. + s + t * 1.9) * sin(p.y * 19. - t * 3.1 + s) * sin(p.z * 21. + t * 1.3);
}
struct ManV { @builtin(position) pos: vec4f, @location(0) w: vec3f, @location(1) @interpolate(flat) id: u32 }
@vertex fn man_vs(@builtin(vertex_index) vi: u32, @builtin(instance_index) ii: u32) -> ManV {
  var o: ManV; o.w = mix(men[ii].lo.xyz, men[ii].hi.xyz, verts[vi].p.xyz + .5); o.id = ii; o.pos = clip(o.w, 0.); return o;
}
struct ManF { @location(0) col: vec4f, @builtin(frag_depth) z: f32 }
@fragment fn man_fs(i: ManV) -> ManF {
  let id = i.id; let lo = men[id].lo; let hi = men[id].hi; let info = men[id].info; let face = men[id].face; let head = men[id].head;
  let ro = u.cam.xyz; let rd = normalize(i.w - ro); let inv = 1. / rd;
  let a = (lo.xyz - ro) * inv; let b = (hi.xyz - ro) * inv; let mn = min(a, b); let mx = max(a, b);
  var t = max(max(mn.x, max(mn.y, mn.z)), .02); let far = min(mx.x, min(mx.y, mx.z));
  let px = u.up.w * 2. / u.screen.y; var best = 1e5; var bt = t;
  for (var k = 0; k < 56 + i32(face.w) * 60; k++) {
    if (t >= far) { break; }
    let d = body(id, ro + rd * t);
    if (d / t < best) { best = d / t; bt = t; }
    if (d < max(.0004, px * t * .2)) { break; }
    t += d * .85;
  }
  let cov = 1. - smoothstep(.2, 1.6, best / px);
  if (cov < .06) { discard; }
  let p = ro + rd * bt; let e = vec2f(.004, 0.);
  let n = normalize(vec3f(body(id, p + e.xyy) - body(id, p - e.xyy), body(id, p + e.yxy) - body(id, p - e.yxy), body(id, p + e.yyx) - body(id, p - e.yyx)));
  let foe = lo.w > .5; let base = select(ART, VEN, foe); let time = u.cam.w;
  var s = Surf(vec3f(0.), n, .93, 1.25, .04, .4);
  let flow = noise3(p * vec3f(9., 5., 9.) + vec3f(0., time * .9, info.y));
  let rim = pow(1. - saturate(dot(n, -rd)), 2.5);
  s.alb = base * (.30 + .75 * flow * flow + rim * .8) + select(vec3f(.30, .015, .01), vec3f(.05, .05, .42), foe) * rim * .4;
  if (head.w > 0.) {
    let q = p - head.xyz; let f = face.xyz; let r = normalize(cross(f, vec3f(0, 1, 0))); let up = cross(r, f);
    let l = vec3f(dot(q, r), dot(q, up), dot(q, f));
    // A gauze headband, then two bright eyes under it.
    if (abs(l.y - .085 - .02 * sin(l.x * 14.)) < .034 && length(l.xz) < .24) {
      s.alb = vec3f(.86, .82, .74) * (.8 + .25 * sin(l.y * 420.)); s.gloss = .1; s.spec = .15; s.sss = .2;
      s.alb = mix(s.alb, base * 1.2, smoothstep(.48, .62, noise3(p * 16. + info.y)) * .9);
    }
    let ey = vec2f(abs(l.x) - .072, l.y - .008); let ed = length(ey * vec2f(1., .8 + .6 * step(0., ey.y)));
    if (l.z > .02 && ed < .046) {
      s.alb = select(vec3f(1., .93, .75), vec3f(.75, .95, 1.), foe); s.glow = 1.5; s.gloss = 1.;
      if (length(ey - vec2f(-.012, -.006)) < .016) { s.alb = vec3f(.01); s.glow = 0.; }
    }
  }
  s.alb = mix(s.alb, base * 2.4 + .12, hi.w * .7); s.glow += hi.w * .6;
  var c = light(s, p, mix(.55, 1., saturate((p.y - info.z) * 1.4)));
  c = mix(c, vec3f(.6, .95, 1.) * 1.4, rim * .8 * info.w);
  let d = dot(p - ro, u.fwd.xyz); var o: ManF;
  if (face.w > .5) { o.z = .5 + .5 * u.fwd.w / d; } else { c = fog(c, p); o.z = u.fwd.w / d; }
  o.z = clamp(o.z, 0., 1.); o.col = vec4f(c, cov); return o;
}
// Shadows only need the silhouette, so each capsule casts as a stretched ball.
@vertex fn man_shadow(@builtin(vertex_index) vi: u32, @builtin(instance_index) ii: u32) -> @builtin(position) vec4f {
  let id = ii / 14u; let c = ii % 14u;
  if (c >= u32(men[id].info.x) || men[id].face.w > .5) { return vec4f(9., 9., 9., 1.); }
  let a = men[id].caps[c * 2u]; let b = men[id].caps[c * 2u + 1u]; let p = verts[vi].p.xyz; let ax = b.xyz - a.xyz; let l = length(ax);
  var y = vec3f(0, 1, 0); if (l > 1e-4) { y = ax / l; }
  let x = normalize(cross(y, select(vec3f(1, 0, 0), vec3f(0, 0, 1), abs(y.x) > .8))); let z = cross(x, y); let o = x * p.x + y * p.y + z * p.z;
  if (p.y > 0.) { return sunclip(b.xyz + o * b.w); }
  return sunclip(a.xyz + o * a.w);
}

// ---- splats ----------------------------------------------------------------------------------

fn corner(vi: u32) -> vec2f { return vec2f(select(0., 1., vi == 1u || vi == 2u || vi == 4u), select(0., 1., vi == 2u || vi == 4u || vi == 5u)); }
struct DecV {
  @builtin(position) pos: vec4f, @location(0) w: vec3f, @location(1) uv: vec2f,
  @location(2) @interpolate(flat) n: vec3f, @location(3) @interpolate(flat) r: vec3f, @location(4) @interpolate(flat) info: vec4f,
}
@vertex fn decal_vs(@builtin(vertex_index) vi: u32, @builtin(instance_index) ii: u32) -> DecV {
  let d = decals[ii]; let q = corner(vi) * 2. - 1.; let n = d.n.xyz;
  let r = normalize(cross(n, select(vec3f(0, 1, 0), vec3f(1, 0, 0), abs(n.y) > .9))); let t = cross(n, r);
  let sz = d.pos.w * min(1., .35 + (u.cam.w - d.info.z) * 5.) * .5; var o: DecV;
  o.w = d.pos.xyz + (r * q.x + t * q.y) * sz + n * (.004 + .006 * h11(d.info.x)); o.uv = q; o.n = n; o.r = r; o.info = d.info;
  o.pos = clip(o.w, 0.); return o;
}
fn splat(p: vec2f, seed: f32) -> f32 {
  let r = length(p); let c = p / max(r, 1e-4);
  var d = .40 + .20 * noise2(c * 1.7 + seed) + .24 * pow(noise2(c * 5.5 + seed * 1.7), 2.5) - r;
  for (var i = 0; i < 6; i++) {
    let f = f32(i); let h = h11(seed + f * 3.1) * 6.283; let k = .55 + .38 * h11(seed * 1.3 + f);
    d = max(d, .03 + .075 * h11(seed + f * 7.7) - length(p - vec2f(cos(h), sin(h)) * k));
  }
  return d;
}
@fragment fn decal_fs(i: DecV) -> @location(0) vec4f {
  let d = splat(i.uv, i.info.x); let aa = fwidth(d) + .004; let a = smoothstep(-aa, aa, d);
  if (a < .01) { discard; }
  let e = .02; let g = vec2f(splat(i.uv + vec2f(e, 0), i.info.x) - d, splat(i.uv + vec2f(0, e), i.info.x) - d) / e;
  let age = saturate((u.cam.w - i.info.z) / 25.); let lip = 1. - smoothstep(0., .10, d); let t = cross(i.n, i.r);
  let n = bump(i.w, normalize(i.n - (i.r * g.x + t * g.y) * lip * .55), .05, 9.);
  let s = Surf(select(ART * .62, VEN * .75, i.info.y > .5) * mix(1., .55, age), n, mix(.95, .7, age), mix(1.1, .5, age), 0., .1);
  return vec4f(fog(light(s, i.w, 1.), i.w), a * .96);
}

// ---- sky and post ----------------------------------------------------------------------------

struct FullV { @builtin(position) pos: vec4f, @location(0) uv: vec2f }
@vertex fn full_vs(@builtin(vertex_index) i: u32) -> FullV {
  let p = vec2f(f32((i << 1u) & 2u), f32(i & 2u)); return FullV(vec4f(p * 2. - 1., 0., 1.), vec2f(p.x, 1. - p.y));
}
@fragment fn sky_fs(i: FullV) -> @location(0) vec4f {
  let p = vec2f(i.uv.x * 2. - 1., 1. - i.uv.y * 2.);
  return vec4f(sky(normalize(u.fwd.xyz + u.right.xyz * p.x * u.right.w + u.up.xyz * p.y * u.up.w)), 1.);
}
fn tap(uv: vec2f) -> vec3f { return textureSampleLevel(texa, lin, uv, 0.).rgb; }
@fragment fn bright_fs(i: FullV) -> @location(0) vec4f {
  let px = 1. / vec2f(textureDimensions(texa)); let m = vec3f(12.);
  let c = (min(tap(i.uv + px), m) + min(tap(i.uv - px), m) + min(tap(i.uv + px * vec2f(1, -1)), m) + min(tap(i.uv + px * vec2f(-1, 1)), m)) * .25;
  return vec4f(c * smoothstep(.9, 2.2, max(c.r, max(c.g, c.b))), 1.);
}
fn blur(uv: vec2f, d: vec2f) -> vec3f {
  var c = tap(uv) * .19; var w = array<f32, 5>(.165, .115, .068, .036, .016);
  for (var k = 0; k < 5; k++) { let o = d * (f32(k) * 1.6 + 1.2); c += (tap(uv + o) + tap(uv - o)) * w[k]; }
  return c;
}
@fragment fn blurx_fs(i: FullV) -> @location(0) vec4f { return vec4f(blur(i.uv, vec2f(1. / f32(textureDimensions(texa).x), 0.)), 1.); }
@fragment fn blury_fs(i: FullV) -> @location(0) vec4f { return vec4f(blur(i.uv, vec2f(0., 1. / f32(textureDimensions(texa).y))), 1.); }

fn film(y: vec3f) -> vec3f { let x = y * .60; return saturate((x * (2.51 * x + .03)) / (x * (2.43 * x + .59) + .14)); }
@fragment fn post_fs(i: FullV) -> @location(0) vec4f {
  let q = i.uv - .5; let r = dot(q, q); let hurt = u.screen.z; let low = u.screen.w; let asp = q * vec2f(u.screen.x / u.screen.y, 1.);
  // Blood on the lens bends what is behind it.
  let edge = smoothstep(.10, .52, r + .10 * fbm2(asp * 5.)); let goo = max(hurt, low) * edge * .8;
  let lens = smoothstep(.45, .62, fbm2(asp * 7. + 3.) + goo * .55 - .12) * step(.02, goo);
  let uv = i.uv + lens * (vec2f(noise2(i.uv * 40.), noise2(i.uv * 40. + 9.)) - .5) * .03; let ca = .0012 + hurt * .006;
  var c = vec3f(tap(uv + q * ca).r, tap(uv).g, tap(uv - q * ca).b) + textureSampleLevel(texb, lin, uv, 0.).rgb * .55;
  c = pow(film(c), vec3f(1. / 2.2)); c = mix(c, smoothstep(vec3f(0.), vec3f(1.), c), .55);
  c *= 1. - r * .95;
  c = mix(c, c * vec3f(.55, .02, .03) + vec3f(.20, 0., .005), saturate(lens * .85 + goo * .5));
  c = mix(c, vec3f(dot(c, vec3f(.3, .5, .2))) * vec3f(1., .55, .5), u.misc.x);
  c += (h21(i.uv * u.screen.xy + fract(u.cam.w) * 91.) - .5) * .022;
  return vec4f(c * (1. - u.misc.y), 1.);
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
fn cell(c: vec2i, hi: u32, lo: u32) -> f32 {
  if (c.x < 0 || c.y < 0 || c.x > 4 || c.y > 6) { return 0.; }
  let b = u32(c.y * 5 + c.x); if (b < 20u) { return f32((hi >> (19u - b)) & 1u); } return f32((lo >> (34u - b)) & 1u);
}
@fragment fn hud_fs(i: HudV) -> @location(0) vec4f {
  let k = i32(i.info.x + .5); var c = i.col; let t = u.cam.w; let p = (i.uv - .5) * i.size;
  let fu = fwidth(i.uv); // one pixel, in quad units
  if (k == 1) { // a letter: soft-threshold the bitmap so it clots
    let g = i.uv * vec2f(6., 8.) - 1.; let b = floor(g); var f = g - b; f = f * f * (3. - 2. * f);
    let q = vec2i(b); let hi = u32(i.info.y); let lo = u32(i.info.z);
    let v = mix(mix(cell(q, hi, lo), cell(q + vec2i(1, 0), hi, lo), f.x), mix(cell(q + vec2i(0, 1), hi, lo), cell(q + vec2i(1, 1), hi, lo), f.x), f.y);
    let w = fu.y * 8. * .7 + .02; c.a *= smoothstep(.36 - w, .36 + w, v);
  } else if (k == 2) { // your blood, in a bag
    let r = 16.; let e = abs(p) - i.size * .5 + 4. + r; let d = length(max(e, vec2f(0.))) + min(max(e.x, e.y), 0.) - r;
    let lvl = 1. - i.info.y + .012 * sin(i.uv.x * 11. + t * 3.5) + .008 * sin(i.uv.x * 23. - t * 5.);
    var o = vec4f(.75, .72, .70, .22);
    if (i.uv.y > lvl) { o = vec4f(c.rgb * (.65 + .5 * i.uv.x + .25 * (1. - smoothstep(0., .02, abs(i.uv.y - lvl)))) + smoothstep(.83, .88, noise2(vec2f(i.uv.x * 9., i.uv.y * 14. + t * 1.4))) * .2, .95); }
    o = vec4f(o.rgb + (1. - smoothstep(0., .10, abs(i.uv.x - .16))) * .18, o.a); o = mix(o, vec4f(.93, .88, .84, .95), smoothstep(-3.4, -2.2, d));
    o.a *= 1. - smoothstep(-.8, .6, d); c = o;
  } else if (k == 3) { // ring
    c.a *= 1. - smoothstep(-.7, .7, abs(length(p) - i.size.x * .5 + i.info.y + 1.) - i.info.y);
  } else if (k == 4) { // disc
    c.a *= 1. - smoothstep(-1., .6, length(p) - i.size.x * .5 + 1.);
  } else if (k == 5) { // drop
    let g = i.uv - vec2f(.5, .62); let d = .34 * (1. - smoothstep(-.05, .62, -g.y)) - length(vec2f(g.x, max(g.y, 0.)));
    c.a *= smoothstep(-fu.y, fu.y, d); c = vec4f(c.rgb + (1. - smoothstep(.02, .10, length(i.uv - vec2f(.38, .60)))) * .35, c.a);
  } else if (k == 6) { // panel fading to one side
    c.a *= select(i.uv.x, 1. - i.uv.x, i.info.y > 0.);
  } else if (k == 7) { // hit marker
    let a = min(abs(p.x - p.y), abs(p.x + p.y)) * .707; let r = length(p);
    c.a *= (1. - smoothstep(.8, 1.9, a)) * step(i.size.x * .20, r) * step(r, i.size.x * .5);
  } else if (k == 8) { // blood running down from the top edge
    let x = i.uv.x * i.size.x / 26.; let a = floor(x); let f = fract(x) - .5;
    let l = (.25 + .7 * h11(a + 3.)) * saturate(.35 + .65 * h11(a + 1.) + .03 * sin(t + a));
    let w = .5 * (1. - .35 * smoothstep(l - .25, l, i.uv.y)); let e = vec2f(f * 26., max(0., (i.uv.y - l) * i.size.y));
    let d = min(length(e) - w * 24., i.uv.y * i.size.y - 10.);
    c = vec4f(c.rgb * (.8 + .5 * (1. - smoothstep(1., 5., abs(f * 26. + 3.)))), c.a * (1. - smoothstep(-1., 1., d)));
  }
  return c;
}
