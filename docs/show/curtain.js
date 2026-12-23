// A sheet of blood that pours down the whole window and off the bottom of it. Scrolling drives it,
// so it wipes one scene away and leaves the next. `at` runs from 0 (dry) through 1 (covered) to 2.
const code = /* wgsl */`
struct U { v: vec4f } // width over height, progress, time, one pixel
@group(0) @binding(0) var<uniform> u: U;
struct V { @builtin(position) pos: vec4f, @location(0) uv: vec2f }
@vertex fn vs(@builtin(vertex_index) i: u32) -> V { let p = vec2f(f32((i << 1u) & 2u), f32(i & 2u)); return V(vec4f(p * 2. - 1., 0., 1.), vec2f(p.x, 1. - p.y)); }
fn h11(x: f32) -> f32 { return fract(sin(x * 127.1 + 3.7) * 43758.5453); }
fn h21(q: vec2f) -> f32 { var p = fract(q * vec2f(123.34, 456.21)); p += dot(p, p + 45.32); return fract(p.x * p.y); }
fn noise(x: vec2f) -> f32 { let i = floor(x); var f = fract(x); f = f * f * (3. - 2. * f); return mix(mix(h21(i), h21(i + vec2f(1., 0.)), f.x), mix(h21(i + vec2f(0., 1.)), h21(i + vec2f(1., 1.)), f.x), f.y); }
/// The lowest edge of a sheet that has fallen by k, with fingers running ahead of it.
fn edge(p: vec2f, k: f32, seed: f32) -> f32 {
  var y = k * 1.95 - .62 + .16 * noise(vec2f(p.x * 2.3, seed)) + .07 * noise(vec2f(p.x * 7., seed + 4.)); var d = y - p.y;
  for (var l = 0; l < 2; l++) {
    let w = mix(.13, .061, f32(l)); let c = floor(p.x / w);
    for (var j = -1; j < 2; j++) {
      let id = c + f32(j) + seed * 13. + f32(l) * 71.; let h = h11(id); let x = (c + f32(j) + .5 + (h11(id + 5.) - .5) * .6) * w; let tip = y + (.05 + .38 * h * h) * smoothstep(0., .25, k); let r = w * (.10 + .14 * h11(id + 9.));
      let rr = r * (.62 + .50 * smoothstep(tip - .09, tip, p.y)); let e = rr - length(vec2f(p.x - x, p.y - min(p.y, tip))); let m = max(.035 - abs(d - e), 0.) / .035; d = max(d, e) + m * m * .009;
    }
  }
  return d;
}
fn sheet(p: vec2f) -> f32 { return min(edge(p, saturate(u.v.y), 1.), -edge(p, saturate(u.v.y - 1.), 7.)); }
@fragment fn fs(i: V) -> @location(0) vec4f {
  let p = vec2f(i.uv.x * u.v.x, i.uv.y); let d = sheet(p); let fw = u.v.w; let shade = smoothstep(-.05, .01, d) * .5; if (d < -.05) { discard; }
  let e = .0022; let g = vec2f(sheet(p + vec2f(e, 0.)) - d, sheet(p + vec2f(0., e)) - d) / e; let lip = 1. - smoothstep(0., .026, d); let run = u.v.y * 1.6 + u.v.z * .05;
  // Folds in the sheet, stretched along the way it falls.
  let a = vec2f(p.x * 9., p.y * 1.3 - run * 1.5); let b = vec2f(p.x * 27., p.y * 2.6 - run * 3.1); let s = .03;
  let fold = vec2f(noise(a + vec2f(s, 0.)) - noise(a), noise(a + vec2f(0., s)) - noise(a)) / s * vec2f(.62, .30) + vec2f(noise(b + vec2f(s, 0.)) - noise(b), noise(b + vec2f(0., s)) - noise(b)) / s * vec2f(.22, .12);
  let n = normalize(vec3f(-g * lip * 1.5 - fold * .62, 1.)); let r = reflect(vec3f(0., 0., -1.), n);
  var c = mix(vec3f(.60, .012, .014), vec3f(.30, .003, .008), smoothstep(0., .05, d)); c *= .46 + .74 * saturate(dot(n, normalize(vec3f(-.45, -.60, .60)))); c *= .62 + .7 * noise(a * .6 + 3.);
  c += vec3f(1., .92, .87) * (smoothstep(.950, .990, dot(r, normalize(vec3f(-.42, -.62, .66)))) * .60 + smoothstep(.80, .99, dot(r, normalize(vec3f(.55, -.15, .80)))) * .055);
  let full = smoothstep(-fw, fw, d); return vec4f(c * full, full + shade * (1. - full));
}`;

export class Curtain {
  constructor(device) {
    this.device = device;
    this.canvas = Object.assign(document.createElement('canvas'), { className: 'curtain' });
    this.canvas.setAttribute('aria-hidden', 'true');
    this.canvas.hidden = true;
    document.body.append(this.canvas);
    this.ctx = this.canvas.getContext('webgpu');
    const format = navigator.gpu.getPreferredCanvasFormat(), module = device.createShaderModule({ code });
    this.ctx.configure({ device, format, alphaMode: 'premultiplied' });
    this.pipe = device.createRenderPipeline({ layout: 'auto', vertex: { module, entryPoint: 'vs' }, fragment: { module, entryPoint: 'fs', targets: [{ format }] } });
    this.uni = device.createBuffer({ size: 16, usage: GPUBufferUsage.UNIFORM | GPUBufferUsage.COPY_DST });
    this.group = device.createBindGroup({ layout: this.pipe.getBindGroupLayout(0), entries: [{ binding: 0, resource: { buffer: this.uni } }] });
  }
  draw(at) {
    const on = at > 0.02 && at < 1.98;
    if (this.canvas.hidden === on) this.canvas.hidden = !on;
    if (!on) return;
    const w = Math.round(innerWidth), h = Math.round(innerHeight);
    if (this.canvas.width !== w || this.canvas.height !== h) { this.canvas.width = w; this.canvas.height = h; }
    this.device.queue.writeBuffer(this.uni, 0, new Float32Array([w / h, at, performance.now() / 1000, 1 / h]));
    const enc = this.device.createCommandEncoder(), pass = enc.beginRenderPass({ colorAttachments: [{ view: this.ctx.getCurrentTexture().createView(), loadOp: 'clear', storeOp: 'store' }] });
    pass.setPipeline(this.pipe); pass.setBindGroup(0, this.group); pass.draw(3); pass.end();
    this.device.queue.submit([enc.finish()]);
  }
}
