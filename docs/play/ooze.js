// Titles made of blood. The letters of a heading become a distance field; a small shader fills it
// with liquid, lights it, and lets it run. The heading itself stays in the page, unseen, for
// screen readers, layout and browsers without WebGPU.
const DRIPS = 26, HOLES = 14;
const code = /* wgsl */`
struct U { size: vec4f, time: vec4f, drips: array<vec4f, ${DRIPS * 2}>, holes: array<vec4f, ${HOLES}> } // size: css px w, h, em, spread; time: now, age
@group(0) @binding(0) var<uniform> u: U;
@group(0) @binding(1) var field: texture_2d<f32>;
@group(0) @binding(2) var lin: sampler;
struct V { @builtin(position) pos: vec4f, @location(0) uv: vec2f }
@vertex fn vs(@builtin(vertex_index) i: u32) -> V { let p = vec2f(f32((i << 1u) & 2u), f32(i & 2u)); return V(vec4f(p * 2. - 1., 0., 1.), vec2f(p.x, 1. - p.y)); }
fn h21(q: vec2f) -> f32 { var p = fract(q * vec2f(123.34, 456.21)); p += dot(p, p + 45.32); return fract(p.x * p.y); }
fn noise(x: vec2f) -> f32 { let i = floor(x); var f = fract(x); f = f * f * (3. - 2. * f); return mix(mix(h21(i), h21(i + vec2f(1., 0.)), f.x), mix(h21(i + vec2f(0., 1.)), h21(i + vec2f(1., 1.)), f.x), f.y); }
/// How far inside the blood a point is, in css pixels.
fn inside(p: vec2f) -> f32 {
  let em = u.size.z; let q = p / em; var d = textureSampleLevel(field, lin, p / u.size.xy, 0.).r;
  d += (noise(q * 9. + vec2f(0., -u.time.x * .12)) - .5) * em * .012;
  let front = (u.time.y * 1.5 - .15 + noise(vec2f(q.x * 5., 1.)) * .5 + noise(vec2f(q.x * 17., 7.)) * .22) * em * 1.1 + u.size.w; // it pours in from the top
  d = min(d, front - p.y);
  for (var i = 0; i < ${DRIPS * 2}; i++) {
    let a = u.drips[i]; if (a.w <= 0. || abs(p.x - a.x) > a.w * 3. + 2.) { continue; }
    let y = clamp(p.y, a.y, a.y + a.z); let k = (y - a.y) / max(a.z, 1.); let bulb = smoothstep(a.z - a.w * 4., a.z, y - a.y);
    let r = a.w * mix(mix(1.15, .50, smoothstep(0., .3, k)), 1., bulb); let e = r - length(vec2f(p.x - a.x, (p.y - y) * .85));
    let s = em * .030; let m = max(s - abs(d - e), 0.) / s; d = max(d, e) + m * m * s * .25;
  }
  for (var i = 0; i < ${HOLES}; i++) { // shot clean through, and closing up again
    let a = u.holes[i]; if (a.z <= 0.) { continue; } let v = p - a.xy; let l = length(v); if (l > a.z * 3.) { continue; }
    let w = v / max(l, .01); d = min(d, l - a.z * (.72 + .62 * noise(w * 2.3 + a.w)));
  }
  return d;
}
@fragment fn fs(i: V) -> @location(0) vec4f {
  let p = i.uv * u.size.xy; let em = u.size.z; let d = inside(p); let px = fwidth(p.x);
  let under = smoothstep(-em * .10, em * .02, inside(p - vec2f(em * .012, em * .035))) * .62; // the shadow it throws on whatever is behind
  if (d < -px) { return vec4f(0., 0., 0., under); }
  let e = max(px, .7); let g = vec2f(inside(p + vec2f(e, 0.)) - d, inside(p + vec2f(0., e)) - d) / e; let R = em * .052; let t = saturate(d / R);
  let q = p / em; let swell = vec2f(noise(q * vec2f(7., 5.) - vec2f(0., u.time.x * .10)), noise(q * vec2f(7., 5.) + vec2f(5., -u.time.x * .10))) - .5;
  let n = normalize(vec3f(-g * (1. - t) * 1.5 + swell * .55, .75)); let r = reflect(vec3f(0., 0., -1.), n);
  let key = dot(r, normalize(vec3f(-.45, -.70, .55))); let side = dot(r, normalize(vec3f(.80, .05, .60)));
  var c = mix(vec3f(.80, .030, .020), vec3f(.53, .008, .012), smoothstep(.15, 1., t)); // thin blood is brighter
  c *= .50 + .75 * saturate(dot(n, normalize(vec3f(-.35, -.75, .62)))); c *= mix(1.12, .74, saturate(i.uv.y));
  c += vec3f(1., .93, .88) * (smoothstep(.945, .985, key) * .80 + smoothstep(.55, .95, key) * .07 + smoothstep(.93, .99, side) * .22);
  let a = smoothstep(-px, px, d); return vec4f(c * a, a + under * (1. - a));
}`;

/** Distance to the nearest zero along each row or column, squared (Felzenszwalb and Huttenlocher). */
function sweep(f, n, stride, start, v, z, out) {
  let k = 0; v[0] = 0; z[0] = -Infinity; z[1] = Infinity;
  const at = (i) => f[start + i * stride];
  for (let q = 1; q < n; q++) {
    let s;
    do { const r = v[k]; s = (at(q) + q * q - at(r) - r * r) / (2 * q - 2 * r); } while (s <= z[k] && --k > -1);
    v[++k] = q; z[k] = s; z[k + 1] = Infinity;
  }
  k = 0;
  for (let q = 0; q < n; q++) { while (z[k + 1] < q) k++; const r = v[k]; out[q] = (q - r) ** 2 + at(r); }
  for (let q = 0; q < n; q++) f[start + q * stride] = out[q];
}
function distances(on, w, h) {
  const f = new Float64Array(w * h).map((_, i) => (on(i) ? 1e12 : 0)), m = Math.max(w, h), v = new Int32Array(m), z = new Float64Array(m + 1), out = new Float64Array(m);
  for (let x = 0; x < w; x++) sweep(f, h, w, x, v, z, out);
  for (let y = 0; y < h; y++) sweep(f, w, 1, y * w, v, z, out);
  return f;
}
const buf = new ArrayBuffer(4), asF = new Float32Array(buf), asI = new Uint32Array(buf);
const half = (x) => { asF[0] = x; const i = asI[0], e = ((i >> 23) & 255) - 112; return e <= 0 ? 0 : ((i >> 16) & 0x8000) | (e << 10) | ((i >> 13) & 1023); };

export class Ooze {
  /** Bleeds `host`, a heading. `pour` is how far below it blood may run, in ems. */
  constructor(device, host, { pour = 0.95 } = {}) {
    Object.assign(this, { device, host, pour, born: performance.now(), calm: matchMedia('(prefers-reduced-motion: reduce)').matches });
    this.canvas = Object.assign(document.createElement('canvas'), { className: 'ooze' });
    this.canvas.setAttribute('aria-hidden', 'true');
    this.ctx = this.canvas.getContext('webgpu');
    const format = navigator.gpu.getPreferredCanvasFormat(), module = device.createShaderModule({ code });
    this.ctx.configure({ device, format, alphaMode: 'premultiplied' });
    this.pipe = device.createRenderPipeline({ layout: 'auto', vertex: { module, entryPoint: 'vs' }, fragment: { module, entryPoint: 'fs', targets: [{ format }] } });
    this.uni = device.createBuffer({ size: 32 + DRIPS * 32 + HOLES * 16, usage: GPUBufferUsage.UNIFORM | GPUBufferUsage.COPY_DST });
    this.lin = device.createSampler({ magFilter: 'linear', minFilter: 'linear' });
    this.data = new Float32Array(8 + DRIPS * 8 + HOLES * 4);
    this.holes = [];
    host.style.position = 'relative';
    this.see = new ResizeObserver(() => this.soak());
    this.see.observe(host);
  }
  /** Puts the plain heading back. */
  drain() { this.see.disconnect(); this.canvas.remove(); this.host.classList.remove('bled'); this.group = null; }
  /** Changes the words and pours them again. */
  say(text) { if (text !== this.host.textContent.trim()) this.host.textContent = text; this.born = performance.now(); this.soak(); }

  /** Puts a hole through the blood at a point in the window. Returns false if there is only air there. */
  shoot(x, y, size = 1) {
    if (!this.ink) return false;
    const box = this.canvas.getBoundingClientRect(), em = this.data[2], px = x - box.left, py = y - box.top, { W, H, s, on } = this.ink;
    const c = Math.round(px * s), r = Math.round(py * s);
    if (c < 0 || r < 0 || c >= W || r >= H || !on(r * W + c)) return false;
    this.holes.push({ x: px, y: py, r: em * 0.05 * size * (0.8 + 0.5 * Math.random()), born: performance.now(), seed: Math.random() * 90 });
    if (this.holes.length > HOLES) this.holes.shift();
    // And it runs from the wound.
    const age = (performance.now() - this.born) / 1000;
    this.drips[Math.floor(Math.random() * this.drips.length)] = { x: px, y: py + em * 0.04, r: em * 0.02, max: em * (0.2 + 0.3 * Math.random()), span: 2.4, off: 0, from: age - 0.5 };
    return true;
  }

  /** Rebuilds the distance field from where the browser put each word. */
  soak() {
    const box = this.host.getBoundingClientRect(); if (!box.width) return;
    const style = getComputedStyle(this.host), em = parseFloat(style.fontSize), pad = em * 0.22, w = Math.ceil(box.width + pad * 2), h = Math.ceil(box.height + pad + em * this.pour);
    const key = [this.host.textContent, w, h, em].join(); if (key === this.key) return; this.key = key;
    const s = Math.min(1.5, 1600 / w), W = Math.ceil(w * s), H = Math.ceil(h * s), c = new OffscreenCanvas(W, H).getContext('2d', { willReadFrequently: true });
    c.scale(s, s); c.fillStyle = '#fff'; c.textBaseline = 'alphabetic';
    c.font = `${style.fontWeight} ${em}px ${style.fontFamily}`;
    if ('fontStretch' in c) c.fontStretch = 'extra-condensed';
    if ('letterSpacing' in c) c.letterSpacing = style.letterSpacing;
    const walk = document.createTreeWalker(this.host, NodeFilter.SHOW_TEXT), range = document.createRange();
    for (let node; (node = walk.nextNode());) for (const m of node.data.matchAll(/\S+/g)) {
      range.setStart(node, m.index); range.setEnd(node, m.index + m[0].length);
      const r = range.getBoundingClientRect(), t = style.textTransform === 'uppercase' ? m[0].toUpperCase() : m[0], f = c.measureText(t);
      // Centre the font's own box on the line, then stretch the word to exactly the width the page gave it.
      const base = r.top - box.top + pad + (r.height + f.fontBoundingBoxAscent - f.fontBoundingBoxDescent) / 2;
      c.save(); c.translate(r.left - box.left + pad, base); c.scale(r.width / f.width, 1); c.fillText(t, 0, 0); c.restore();
    }
    const img = c.getImageData(0, 0, W, H).data, on = (i) => img[i * 4 + 3] > 127;
    this.ink = { W, H, s, on };
    const into = distances(on, W, H), out = distances((i) => !on(i), W, H), data = new Uint16Array(W * H);
    for (let i = 0; i < data.length; i++) {
      const a = img[i * 4 + 3], edge = a > 2 && a < 253 ? (a / 255 - 0.5) : null;
      data[i] = half((edge ?? (Math.sqrt(into[i]) - Math.sqrt(out[i])) + (edge === null ? (on(i) ? -0.5 : 0.5) : 0)) / s);
    }
    this.field?.destroy();
    this.field = this.device.createTexture({ size: [W, H], format: 'r16float', usage: GPUTextureUsage.TEXTURE_BINDING | GPUTextureUsage.COPY_DST });
    this.device.queue.writeTexture({ texture: this.field }, data, { bytesPerRow: W * 2 }, [W, H]);
    this.group = this.device.createBindGroup({ layout: this.pipe.getBindGroupLayout(0), entries: [{ binding: 0, resource: { buffer: this.uni } }, { binding: 1, resource: this.field.createView() }, { binding: 2, resource: this.lin }] });

    // Blood hangs from undersides: the lowest ink in each column.
    const under = [];
    for (let x = Math.round(pad * s); x < W - pad * s; x += 2) for (let y = H - 2; y > 0; y--) if (on(y * W + x)) { under.push([x / s, y / s]); break; }
    this.drips = [];
    for (let i = 0; i < DRIPS && under.length; i++) {
      const p = under[Math.floor((i + Math.random()) / DRIPS * under.length)], big = Math.random() ** 2.2;
      this.drips.push({ x: p[0], y: p[1] - em * 0.05, r: em * (0.010 + 0.017 * Math.random()), max: em * this.pour * (0.10 + 0.72 * big), span: 7 + 9 * Math.random(), off: Math.random() * 0.8 });
    }
    const d = Math.min(devicePixelRatio || 1, 2);
    this.canvas.width = Math.round(w * d); this.canvas.height = Math.round(h * d);
    Object.assign(this.canvas.style, { position: 'absolute', left: `${-pad}px`, top: `${-pad}px`, width: `${w}px`, height: `${h}px`, pointerEvents: 'none' });
    this.data.set([w, h, em, pad]);
    if (this.canvas.parentNode !== this.host) this.host.append(this.canvas);
    this.host.classList.add('bled');
    if (this.calm) this.draw();
  }
  draw(now = performance.now()) {
    if (!this.group || (this.calm && this.still === this.key)) return;
    this.still = this.key;
    const u = this.data, age = this.calm ? 30 : (now - this.born) / 1000, em = u[2]; u[4] = this.calm ? 0 : now / 1000; u[5] = age; u.fill(0, 8);
    this.drips.forEach((p, i) => {
      const t = Math.max(0, age - 0.5 - (p.from ?? 0)) / p.span - p.off * 0.35, k = this.calm ? 0.8 : t < 0 ? 0 : t % 1.25;
      if (k <= 0) return;
      const grow = Math.min(1, k) ** 0.65, back = k > 1 ? 1 - 0.55 * Math.sin((k - 1) / 0.25 * Math.PI / 2) : 1;
      u.set([p.x, p.y, p.max * (t >= 1.25 && !this.calm ? 0.45 + 0.55 * grow : grow) * back, p.r * (0.7 + 0.45 * Math.min(1, k))], 8 + i * 8);
      if (k > 1) { const f = (k - 1) * p.span; u.set([p.x, p.y + p.max + 900 * f * f, em * 0.02, p.r * 0.95], 12 + i * 8); } // one lets go
    });
    this.holes = this.holes.filter((q) => now - q.born < 6000);
    this.holes.forEach((q, i) => {
      const t = (now - q.born) / 1000, open = Math.min(1, t / 0.05), shut = Math.max(0, (t - 0.7) / 5.3);
      u.set([q.x, q.y, q.r * open * (1 - shut * shut * (3 - 2 * shut)), q.seed], 8 + DRIPS * 8 + i * 4);
    });
    this.device.queue.writeBuffer(this.uni, 0, u);
    const enc = this.device.createCommandEncoder(), pass = enc.beginRenderPass({ colorAttachments: [{ view: this.ctx.getCurrentTexture().createView(), loadOp: 'clear', storeOp: 'store' }] });
    pass.setPipeline(this.pipe); pass.setBindGroup(0, this.group); pass.draw(3); pass.end();
    this.device.queue.submit([enc.finish()]);
  }
}
