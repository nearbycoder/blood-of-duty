// Blood on paper. A section of the page gets a thin film of fluid: it can be splashed, smeared with
// the pointer and left to run. The film is a height field on the GPU; each step lets thick blood
// slide down and leaves a stain behind, and a second shader lights whatever is on screen.
const BLOBS = 96, CELL = 2.5; // css pixels per cell
const code = /* wgsl */`
struct U { size: vec4f, brush: vec4f, pull: vec4f, view: vec4f, blobs: array<vec4f, ${BLOBS}> } // size: cells w h, blobs, suck; brush: x y r on; pull: dx dy dt time; view: css w h, top, fade
@group(0) @binding(0) var<uniform> u: U;
@group(0) @binding(1) var film: texture_2d<f32>;
@group(0) @binding(2) var lin: sampler;
struct V { @builtin(position) pos: vec4f, @location(0) uv: vec2f }
@vertex fn vs(@builtin(vertex_index) i: u32) -> V { let p = vec2f(f32((i << 1u) & 2u), f32(i & 2u)); return V(vec4f(p * 2. - 1., 0., 1.), vec2f(p.x, 1. - p.y)); }
fn h21(q: vec2f) -> f32 { var p = fract(q * vec2f(123.34, 456.21)); p += dot(p, p + 45.32); return fract(p.x * p.y); }
fn noise(x: vec2f) -> f32 { let i = floor(x); var f = fract(x); f = f * f * (3. - 2. * f); return mix(mix(h21(i), h21(i + vec2f(1., 0.)), f.x), mix(h21(i + vec2f(0., 1.)), h21(i + vec2f(1., 1.)), f.x), f.y); }
fn at(c: vec2i) -> vec2f { if (c.y < 0) { return vec2f(0.); } return textureLoad(film, clamp(c, vec2i(0), vec2i(u.size.xy) - 1), 0).rg; }
/// How much of a cell slides into the one below in a step. Paper holds a thin film, more in some places than others.
fn slide(h: f32, c: vec2i) -> f32 { let p = vec2f(c); let grip = .16 + .34 * noise(p * vec2f(.16, .012)) + .10 * noise(p * .4); return h * clamp((h - grip) * 1.25, 0., .82); }
@fragment fn step_fs(i: V) -> @location(0) vec4f {
  let c = vec2i(i.pos.xy); let p = vec2f(c) + .5; var s = at(c); var h = s.x;
  let up = at(c - vec2i(0, 1)).x; let l = at(c - vec2i(1, 0)).x; let r = at(c + vec2i(1, 0)).x;
  h += slide(up, c - vec2i(0, 1)) - slide(h, c);
  h += (l + r - 2. * s.x) * .055; // it holds together
  if (u.brush.w > 0.) { // drag it about
    let v = p - u.brush.xy; let k = exp(-dot(v, v) / (u.brush.z * u.brush.z)); let was = textureSampleLevel(film, lin, (p - u.pull.xy * k) / u.size.xy, 0.).rg; h = mix(h, was.x, saturate(k * 1.4)); s.y = max(s.y, was.x * k * .6);
  }
  for (var j = 0; j < i32(u.size.z); j++) {
    let b = u.blobs[j]; let v = p - b.xy; let q = length(v); if (q > b.z * 1.6) { continue; }
    let w = v / max(q, .01); h += b.w * smoothstep(1., .55, q / (b.z * (.74 + .5 * noise(w * 2.6 + b.xy * .13))));
  }
  h = min(h, 1.7) * (1. - u.pull.z * (.055 + u.size.w * 3.2)); if (h < .012) { h = 0.; }
  s.y = max(s.y * (1. - u.pull.z * (.075 + u.size.w * 1.7)), min(h * 1.6, 1.)); if (s.y < .01) { s.y = 0.; }
  return vec4f(h, s.y, 0., 0.);
}
fn film_at(p: vec2f) -> vec2f { return textureSampleLevel(film, lin, p / (u.size.xy * ${CELL}), 0.).rg; }
@fragment fn fs(i: V) -> @location(0) vec4f {
  let p = i.uv * u.view.xy + vec2f(0., u.view.z); let f = film_at(p); if (f.x + f.y < .02) { discard; }
  let e = 2.; let g = vec2f(film_at(p + vec2f(e, 0.)).x - film_at(p - vec2f(e, 0.)).x, film_at(p + vec2f(0., e)).x - film_at(p - vec2f(0., e)).x) / (2. * e);
  let grain = noise(p * .55) * .6 + noise(p * .13) * .4; let wet = smoothstep(.07, .13, f.x); let stain = smoothstep(.30, .52, f.y + (grain - .5) * .30) * .80;
  let n = normalize(vec3f(-g * 13., 1.)); let r = reflect(vec3f(0., 0., -1.), n); let deep = smoothstep(.10, .85, f.x);
  var c = mix(vec3f(.74, .030, .026), vec3f(.36, .006, .012), deep); c *= .70 + .42 * saturate(dot(n, normalize(vec3f(-.40, -.62, .66))));
  c += vec3f(1., .95, .90) * (smoothstep(.955, .992, dot(r, normalize(vec3f(-.42, -.60, .68)))) * .72 + smoothstep(.86, .99, dot(r, normalize(vec3f(.60, .10, .80)))) * .08) * wet;
  let dry = vec3f(.52, .045, .035); let a = max(wet * .97, stain * .72); return vec4f(mix(dry, c, wet) * a, a) * u.view.w;
}`;

export class Paper {
  /** Covers `host`, a positioned section. The film sits over its pictures and under its words. */
  constructor(device, host) {
    Object.assign(this, { device, host, queue: [], brush: null, suck: 0, energy: 0 });
    this.bed = Object.assign(document.createElement('div'), { className: 'film' });
    this.bed.setAttribute('aria-hidden', 'true');
    this.canvas = document.createElement('canvas');
    this.bed.append(this.canvas);
    host.prepend(this.bed);
    this.ctx = this.canvas.getContext('webgpu');
    const format = navigator.gpu.getPreferredCanvasFormat(), module = device.createShaderModule({ code });
    this.ctx.configure({ device, format, alphaMode: 'premultiplied' });
    const layout = device.createBindGroupLayout({ entries: [{ binding: 0, visibility: 2, buffer: {} }, { binding: 1, visibility: 2, texture: {} }, { binding: 2, visibility: 2, sampler: {} }] });
    const make = (entryPoint, f) => device.createRenderPipeline({ layout: device.createPipelineLayout({ bindGroupLayouts: [layout] }), vertex: { module, entryPoint: 'vs' }, fragment: { module, entryPoint, targets: [{ format: f }] } });
    this.layout = layout;
    this.flow = make('step_fs', 'rgba16float');
    this.show = make('fs', format);
    this.lin = device.createSampler({ magFilter: 'linear', minFilter: 'linear' });
    this.unis = [0, 1, 2, 3].map(() => device.createBuffer({ size: 64 + BLOBS * 16, usage: GPUBufferUsage.UNIFORM | GPUBufferUsage.COPY_DST }));
    this.data = new Float32Array(16 + BLOBS * 4);
    this.see = new ResizeObserver(() => this.fit());
    this.see.observe(host);
    this.fit();
  }
  fit() {
    const w = Math.ceil(this.host.clientWidth / CELL), h = Math.ceil(this.host.offsetHeight / CELL);
    if (w === this.w && h === this.h) return;
    this.w = w; this.h = h;
    this.film?.forEach((t) => t.destroy());
    this.film = [0, 1].map(() => this.device.createTexture({ size: [w, h], format: 'rgba16float', usage: GPUTextureUsage.TEXTURE_BINDING | GPUTextureUsage.RENDER_ATTACHMENT }));
    this.groups = this.unis.map((buffer) => this.film.map((t) => this.device.createBindGroup({ layout: this.layout, entries: [{ binding: 0, resource: { buffer } }, { binding: 1, resource: t.createView() }, { binding: 2, resource: this.lin }] })));
    this.side = 0;
  }
  /** Adds blood at a point in the section, in css pixels, `late` seconds from now. */
  drop(x, y, r, amount, late = 0) { this.queue.push({ x, y, r, amount, when: performance.now() + late * 1000 }); this.energy = 14; }
  /** A bagful. `vx` and `vy` say which way it was going; still ones spread evenly. */
  splash(x, y, size = 1, vx = 0, vy = 0) {
    const R = 46 * size, speed = Math.hypot(vx, vy), lean = Math.min(1, speed / 1400), way = Math.atan2(vy, vx);
    this.drop(x, y, R, 1.1);
    for (let i = 0; i < 9; i++) { const a = Math.random() * 6.283, d = R * (0.5 + 0.55 * Math.random()); this.drop(x + Math.cos(a) * d, y + Math.sin(a) * d, R * (0.22 + 0.3 * Math.random()), 0.8, 0.02); }
    for (let i = 0; i < 30; i++) {
      // Fingers of spray: each is a string of drops that get smaller as they go.
      const a = lean > 0.15 && Math.random() < 0.4 + lean * 0.5 ? way + (Math.random() - 0.5) * 1.1 : Math.random() * 6.283, far = R * (1.1 + 3.4 * Math.random() ** 2 * (1 + lean)), n = Math.random() < 0.4 ? 4 : 1;
      for (let k = 0; k < n; k++) { const d = far * (1 - k * 0.13); this.drop(x + Math.cos(a) * d, y + Math.sin(a) * d * 0.92, Math.max(2.6, R * (0.045 + 0.10 * Math.random() ** 2) * (n > 1 ? 1 - k * 0.12 : 1.25)), 0.75, d / 2600); }
    }
  }
  draw(dt) {
    const box = this.host.getBoundingClientRect(), vh = innerHeight;
    if (box.bottom < 0 || box.top > vh) return;
    this.energy -= dt;
    if (this.energy < -12 && !this.suck) return; // nothing left to move
    const now = performance.now(), due = [], later = [];
    for (const q of this.queue) (q.when <= now && due.length < BLOBS ? due : later).push(q);
    this.queue = later;
    const enc = this.device.createCommandEncoder(), u = this.data, b = this.brush, STEPS = 3;
    for (let k = 0; k <= STEPS; k++) {
      u.fill(0);
      const last = k === STEPS;
      if (k === 0) due.forEach((q, i) => u.set([q.x / CELL, q.y / CELL, q.r / CELL, q.amount], 16 + i * 4));
      u.set([this.w, this.h, k === 0 ? due.length : 0, this.suck], 0);
      if (b && !last) u.set([b.x / CELL, b.y / CELL, b.r / CELL, 1, b.dx / CELL / STEPS, b.dy / CELL / STEPS], 4);
      u[10] = dt / STEPS; u[11] = now / 1000;
      const top = Math.max(0, -box.top);
      u.set([box.width, vh, Math.min(top, Math.max(0, box.height - vh)), 1], 12);
      this.device.queue.writeBuffer(this.unis[k], 0, u);
      if (last) break;
      const pass = enc.beginRenderPass({ colorAttachments: [{ view: this.film[1 - this.side].createView(), loadOp: 'clear', storeOp: 'store' }] });
      pass.setPipeline(this.flow); pass.setBindGroup(0, this.groups[k][this.side]); pass.draw(3); pass.end();
      this.side = 1 - this.side;
    }
    this.brush = null;
    const d = Math.min(devicePixelRatio || 1, 1.5), w = Math.round(box.width * d), h = Math.round(vh * d);
    if (this.canvas.width !== w || this.canvas.height !== h) { this.canvas.width = w; this.canvas.height = h; }
    const pass = enc.beginRenderPass({ colorAttachments: [{ view: this.ctx.getCurrentTexture().createView(), loadOp: 'clear', storeOp: 'store' }] });
    pass.setPipeline(this.show); pass.setBindGroup(0, this.groups[STEPS][this.side]); pass.draw(3); pass.end();
    this.device.queue.submit([enc.finish()]);
  }
}
