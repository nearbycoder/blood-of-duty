// Blood of Duty: the maps, made once while the game loads.
//
// There are no image files. Each material's normal, roughness and cavity map is worked out here on a
// repeating square and given its mip levels; the light of the arena is photographed into a cube by
// the renderer and blurred here, once for every roughness, for image-based lighting.
struct Job { a: vec4f, right: vec4f, up: vec4f, fwd: vec4f } // a: layer or source, roughness, size, spare
@group(0) @binding(0) var<uniform> job: Job;
@group(0) @binding(1) var lin: sampler;
@group(0) @binding(2) var flat2: texture_2d<f32>;
@group(0) @binding(3) var cube: texture_cube<f32>;
const PI = 3.14159265;

struct V { @builtin(position) pos: vec4f, @location(0) uv: vec2f }
@vertex fn vs(@builtin(vertex_index) i: u32) -> V { let p = vec2f(f32((i << 1u) & 2u), f32(i & 2u)); return V(vec4f(p * 2. - 1., 0., 1.), vec2f(p.x, 1. - p.y)); }

// ---- noise that repeats ----------------------------------------------------------------------

fn hash(q: vec2f) -> f32 { var p = fract(q * vec2f(123.34, 456.21)); p += dot(p, p + 45.32); return fract(p.x * p.y); }
fn around(i: vec2f, n: vec2f) -> vec2f { return i - n * floor(i / n); }
/// Value noise with `n` cells across the square.
fn noise(uv: vec2f, n: vec2f, seed: f32) -> f32 {
  let x = uv * n; let i = floor(x); var f = x - i; f = f * f * f * (f * (f * 6. - 15.) + 10.);
  let a = hash(around(i, n) + seed); let b = hash(around(i + vec2f(1., 0.), n) + seed); let c = hash(around(i + vec2f(0., 1.), n) + seed); let d = hash(around(i + 1., n) + seed);
  return mix(mix(a, b, f.x), mix(c, d, f.x), f.y);
}
fn fbm(uv: vec2f, n: f32, seed: f32) -> f32 { var s = 0.; var a = .5; var k = n; for (var i = 0; i < 5; i++) { s += a * noise(uv, vec2f(k), seed + f32(i) * 7.); a *= .5; k *= 2.; } return s; }
/// Distance to the nearest and second nearest of a scatter of points, in cells.
fn cells(uv: vec2f, n: f32, seed: f32) -> vec2f {
  let x = uv * n; let i = floor(x); let f = x - i; var d = vec2f(9.);
  for (var y = -1; y <= 1; y++) { for (var k = -1; k <= 1; k++) {
    let o = vec2f(f32(k), f32(y)); let c = around(i + o, vec2f(n)) + seed; let q = length(o + vec2f(hash(c), hash(c + 17.3)) - f); if (q < d.x) { d = vec2f(q, d.x); } else if (q < d.y) { d.y = q; }
  } }
  return d;
}
fn scratch(uv: vec2f, n: f32, seed: f32) -> f32 { // thin lines at odd angles, one per cell
  let x = uv * n; let i = floor(x); var s = 0.;
  for (var y = -1; y <= 1; y++) { for (var k = -1; k <= 1; k++) {
    let o = vec2f(f32(k), f32(y)); let c = around(i + o, vec2f(n)) + seed; let a = hash(c) * 6.283; let p = x - i - o - vec2f(hash(c + 3.), hash(c + 5.)); let d = vec2f(cos(a), sin(a)); let l = dot(p, d);
    s = max(s, smoothstep(.018, .0, abs(p.x * d.y - p.y * d.x)) * smoothstep(.75 * hash(c + 9.), .0, abs(l)) * step(.4, hash(c + 11.)));
  } }
  return s;
}

/// Height (0 to 1) and roughness of each material.
fn made(layer: i32, uv: vec2f) -> vec2f {
  switch layer {
    case 0: { // concrete: aggregate, pits and a skin of cement
      let g = fbm(uv, 24., 1.); let pit = smoothstep(.20, .05, cells(uv, 38., 3.).x) * step(.55, noise(uv, vec2f(38.), 9.)); let stone = cells(uv, 90., 5.);
      return vec2f(g * .55 + (1. - stone.x) * .20 - pit * .55 + .2, .74 + .22 * (g - .5) + pit * .2 - .08 * stone.x);
    }
    case 1: { // glaze: almost flat, dimpled, scratched
      let g = fbm(uv, 6., 2.); let s = scratch(uv, 9., 4.); let chip = smoothstep(.16, .08, cells(uv, 13., 6.).x) * step(.84, noise(uv, vec2f(13.), 8.));
      return vec2f(.5 + g * .16 - s * .05 - chip * .35, .17 + .16 * fbm(uv, 16., 12.) + s * .30 + chip * .5);
    }
    case 2: { // plaster: trowel marks, sand, hairline cracks
      let g = fbm(uv, 12., 3.); let sweep = noise(uv + vec2f(0., .06) * noise(uv, vec2f(4.), 2.), vec2f(5., 26.), 5.); let sand = noise(uv, vec2f(190.), 6.); let c = cells(uv, 6., 11.); let crack = smoothstep(.030, .0, c.y - c.x);
      return vec2f(.35 + g * .35 + sweep * .16 + sand * .12 - crack * .45, .80 + .12 * (sand - .5) + .1 * (g - .5));
    }
    case 3: { // steel, brushed one way
      let b = noise(uv, vec2f(6., 256.), 1.) * .6 + noise(uv, vec2f(16., 512.), 2.) * .4; let s = scratch(uv, 7., 3.); let dent = fbm(uv, 5., 7.);
      return vec2f(.4 + b * .10 + dent * .25 - s * .10, .30 + .18 * b + .16 * (dent - .5) + s * .2);
    }
    case 4: { // rust, in flakes
      let c = cells(uv + (fbm(uv, 9., 2.) - .5) * .05, 22., 1.); let g = fbm(uv, 30., 4.);
      return vec2f(.25 + g * .5 + smoothstep(.0, .22, c.y - c.x) * .25, .90 + .1 * (g - .5));
    }
    case 5: { // cloth: threads over and under
      let x = uv * 64.; let i = floor(x); let f = x - i - .5; let over = (i32(i.x) + i32(i.y)) % 2 == 0; let slub = noise(uv, vec2f(64., 9.), 2.) * .25 + noise(uv, vec2f(9., 64.), 3.) * .25;
      let warp = sqrt(max(1. - 3.6 * f.x * f.x, 0.)) * (.62 + .38 * cos(f.y * PI) * select(-1., 1., over)); let weft = sqrt(max(1. - 3.6 * f.y * f.y, 0.)) * (.62 + .38 * cos(f.x * PI) * select(1., -1., over));
      return vec2f(max(warp, weft) * .8 + slub * .4, .93 - .06 * max(warp, weft));
    }
    case 6: { // leather and moulded grip
      let c = cells(uv, 34., 2.); let d = cells(uv, 11., 8.); let edge = smoothstep(.0, .30, c.y - c.x); return vec2f(.2 + edge * .6 + (1. - d.x) * .12, .58 + .22 * (1. - edge) + .12 * (fbm(uv, 20., 5.) - .5));
    }
    case 7: { // muscle: bundles of fibre running up the square
      let w = uv + vec2f((noise(uv, vec2f(4., 3.), 1.) - .5) * .05, 0.); let big = noise(w, vec2f(18., 2.), 2.); let mid = noise(w, vec2f(46., 5.), 3.); let thin = noise(w, vec2f(120., 9.), 4.); let band = noise(w, vec2f(46., 64.), 6.);
      return vec2f(big * .5 + mid * .32 + thin * .16 + band * .05, .42 + .20 * (1. - mid) + .1 * (thin - .5));
    }
    default: { // creased vinyl and clotted blood
      let c = cells(uv + (fbm(uv, 5., 3.) - .5) * .16, 6., 4.); let g = fbm(uv, 7., 9.); return vec2f(smoothstep(.0, .5, c.y - c.x) * .55 + g * .5, .30 + .24 * fbm(uv, 18., 2.));
    }
  }
}
const DEEP = array<f32, 9>(.010, .006, .010, .0035, .014, .0075, .012, .016, .040); // how tall each one stands, in squares
@fragment fn paint(i: V) -> @location(0) vec4f {
  let k = i32(job.a.x); let e = 1. / job.a.z; let m = made(k, i.uv); let x = made(k, i.uv + vec2f(e, 0.)).x - made(k, i.uv - vec2f(e, 0.)).x; let y = made(k, i.uv + vec2f(0., e)).x - made(k, i.uv - vec2f(0., e)).x;
  let n = normalize(vec3f(-vec2f(x, y) * DEEP[k] / (2. * e), 1.));
  return vec4f(n.xy * .5 + .5, saturate(m.y), saturate(m.x));
}
/// Halves a map. Normals that disagree average out short; the shortfall becomes roughness, so shine does not sparkle far away.
@fragment fn shrink(i: V) -> @location(0) vec4f {
  let c = vec2i(i.pos.xy) * 2; var n = vec3f(0.); var r = 0.; var h = 0.;
  for (var k = 0; k < 4; k++) { let t = textureLoad(flat2, c + vec2i(k & 1, k >> 1), 0); let q = t.xy * 2. - 1.; n += vec3f(q, sqrt(max(1. - dot(q, q), 0.))); r += t.z * t.z; h += t.w; }
  n *= .25; let l = clamp(length(n), .2, 1.); let spread = (1. - l) / l; let u = n / l;
  return vec4f(u.xy * .5 + .5, sqrt(min(r * .25 + spread * .9, 1.)), h * .25);
}

// ---- the light of the place ------------------------------------------------------------------

fn way(uv: vec2f) -> vec3f { let p = vec2f(uv.x * 2. - 1., 1. - uv.y * 2.); return normalize(job.fwd.xyz + job.right.xyz * p.x + job.up.xyz * p.y); }
@fragment fn halve(i: V) -> @location(0) vec4f { return vec4f(textureSampleLevel(cube, lin, way(i.uv), 0.).rgb, 1.); }
fn spread(i: u32, n: u32) -> vec2f { return vec2f((f32(i) + .5) / f32(n), f32(reverseBits(i)) * 2.3283064e-10); }
fn basis(n: vec3f) -> mat3x3f { let a = normalize(cross(select(vec3f(0., 1., 0.), vec3f(1., 0., 0.), abs(n.y) > .9), n)); return mat3x3f(a, cross(n, a), n); }
/// What a surface of this roughness mirrors: the scene weighed by the GGX lobe, reading blurrier levels where samples are sparse.
@fragment fn gloss(i: V) -> @location(0) vec4f {
  let n = way(i.uv); let m = basis(n); let a = job.a.y * job.a.y; var c = vec3f(0.); var w = 0.; let N = 96u;
  for (var k = 0u; k < N; k++) {
    let x = spread(k, N); let ct = sqrt((1. - x.y) / (1. + (a * a - 1.) * x.y)); let st = sqrt(1. - ct * ct); let h = m * vec3f(cos(x.x * 2. * PI) * st, sin(x.x * 2. * PI) * st, ct);
    let l = 2. * dot(n, h) * h - n; let nl = dot(n, l); if (nl <= 0.) { continue; }
    let q = ct * ct * (a * a - 1.) + 1.; let pdf = a * a / (PI * q * q) * .25; let lod = max(.5 * log2(6. * job.a.z * job.a.z / (4. * PI * f32(N) * pdf + 1e-4)), 0.);
    c += min(textureSampleLevel(cube, lin, l, lod).rgb, vec3f(20.)) * nl; w += nl;
  }
  return vec4f(c / max(w, 1e-3), 1.);
}
/// The light that falls on a matt surface facing each way.
@fragment fn matt(i: V) -> @location(0) vec4f {
  let m = basis(way(i.uv)); var c = vec3f(0.); let N = 160u;
  for (var k = 0u; k < N; k++) { let x = spread(k, N); let r = sqrt(x.y); c += min(textureSampleLevel(cube, lin, m * vec3f(cos(x.x * 2. * PI) * r, sin(x.x * 2. * PI) * r, sqrt(1. - x.y)), 3.).rgb, vec3f(12.)); }
  return vec4f(c / f32(N), 1.);
}
