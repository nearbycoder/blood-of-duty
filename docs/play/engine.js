// The browser's half of Blood of Duty. The game itself (rules, bots, geometry, HUD, sound) is
// Blood, compiled to game.wasm. This file only uploads what the game hands over and draws it.

export const PLANE = { men: 6, decals: 7, hud: 8, uniforms: 9, cues: 10, scratch: 11, puffs: 12 };
export const MESHES = 6;
// The versions of each mesh, from the finest to the plainest, as numbers in the game's list.
const LODS = [[0], [1, 6, 7], [2, 8, 9], [3, 10, 11], [4, 12], [5, 13]], BUILDS = 14, PLAIN_BALL = 7;
const INST = 24, MAN = 232, CAPS = 20, DECAL = 12, HUD = 12, PUFF = 12, RAIN = 3200;
const INPUTS = 19, SOUNDS = 24, AMBIENCE = 23;
/** The letters the display uses, in the order the game numbers them. */
const LETTERS = "ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.,:!?-+/%'()";
const SHADOW = 3072, HDR = 'rgba16float', GBUF = 'rgb10a2unorm', DEPTH = 'depth32float', SHADE = 'depth16unorm';

/** What the front page can ask the game to stage, numbered as in show.blood. */
export const SHOW = { post: 0, clear: 1, shoot: 2, probe: 3, sky: 4, bags: 5, gun: 6, count: 7, fixed: 8 };

/** The compiled game: a handle, and typed-array views of the planes it fills. */
export class Game {
  static async load(url, seed) {
    const res = await fetch(url);
    if (!res.ok) throw new Error(`Could not fetch the game module (${res.status})`);
    const { instance } = await WebAssembly.instantiate(await res.arrayBuffer(), {});
    return new Game(instance.exports, seed);
  }
  constructor(x, seed) {
    this.x = x;
    x.__wasm_cjobsctors?.();
    this.h = x.bod_open(seed >>> 0);
    this.inp = x.blood_alloc(INPUTS * 4, 16) >>> 0;
    this.cap = 1 << 20;
    this.buf = x.blood_alloc(this.cap, 16) >>> 0;
    if (!this.inp || !this.buf) throw new Error('The game ran out of memory while starting');
  }
  start() { this.x.bod_start(this.h); }
  frame(input) {
    new Float32Array(this.x.memory.buffer, this.inp, INPUTS).set(input);
    this.x.bod_frame(this.h, this.inp, INPUTS);
  }
  /** A view of one plane, valid until the next call. */
  read(plane) {
    const n = this.x.bod_read(this.h, plane, 0, 0) >>> 0;
    if (n * 4 > this.cap) {
      this.x.blood_free(this.buf, this.cap);
      this.cap = n * 8;
      this.buf = this.x.blood_alloc(this.cap, 16) >>> 0;
      if (!this.buf) throw new Error('The game ran out of memory');
    }
    this.x.bod_read(this.h, plane, this.buf, n);
    return new Float32Array(this.x.memory.buffer, this.buf, n);
  }
  mesh(k) { this.x.bod_mesh(this.h, k); return this.read(PLANE.scratch).slice(); }
  sound(k) { this.x.bod_sound(this.h, k); return this.read(PLANE.scratch).slice(); }
  /** Fixes the camera for a screenshot; a field of view of 0 hands it back. */
  photo(x, y, z, yaw, pitch, fov) { this.x.bod_photo(this.h, x, y, z, yaw, pitch, fov); }
  /** Tells the game how wide each letter is, as a share of a capital's height. */
  widths(list) {
    new Float32Array(this.x.memory.buffer, this.buf, list.length).set(list);
    this.x.bod_font(this.h, this.buf, list.length);
  }
  /** Asks for something from `SHOW`; it takes up to ten numbers. */
  show(verb, ...args) {
    const a = new Float32Array(this.x.memory.buffer, this.inp, 10);
    a.fill(0);
    a.set(args);
    return this.x.bod_show(this.h, verb, this.inp, 10);
  }
  man(i, k) { return this.x.bod_man(this.h, i, k); }
  fact(k) { return this.x.bod_fact(this.h, k); }
  get phase() { return ['menu', 'play', 'over'][this.fact(0)]; }
}

/** Plays the samples the game synthesises, when and where it says to. */
class Speakers {
  constructor(game) {
    const ctx = this.ctx = new AudioContext();
    this.master = new GainNode(ctx, { gain: 0.8 });
    this.master.connect(new DynamicsCompressorNode(ctx, { threshold: -16, ratio: 5, release: 0.16 })).connect(ctx.destination);
    this.sounds = Array.from({ length: SOUNDS }, (_, k) => {
      const v = game.sound(k), b = ctx.createBuffer(1, v.length, 44100);
      b.copyToChannel(v, 0);
      return b;
    });
    this.bed = new GainNode(ctx, { gain: 0 });
    this.bed.connect(this.master);
    const loop = new AudioBufferSourceNode(ctx, { buffer: this.sounds[AMBIENCE], loop: true });
    loop.connect(this.bed);
    loop.start();
    this.live = 0;
  }
  volume(v) { this.master.gain.setTargetAtTime(v, this.ctx.currentTime, 0.03); }
  ambience(v) { this.bed.gain.setTargetAtTime(v, this.ctx.currentTime, 0.5); }
  play(cues) {
    if (this.ctx.state !== 'running') return; // or they would all go off at once later
    for (let i = 0; i < cues.length && this.live < 40; i += 4) {
      const src = new AudioBufferSourceNode(this.ctx, { buffer: this.sounds[cues[i]], playbackRate: cues[i + 3] });
      const gain = new GainNode(this.ctx, { gain: cues[i + 2] * 0.6 }), pan = new StereoPannerNode(this.ctx, { pan: cues[i + 1] });
      src.connect(gain).connect(pan).connect(this.master);
      this.live++;
      src.onended = () => { this.live--; pan.disconnect(); };
      src.start();
    }
  }
}

/** Draws the font sheet: 8 by 6 square cells at five sizes, so small text stays crisp. */
async function letters() {
  const font = (px) => `800 ${px}px Archivo, 'Arial Narrow', sans-serif`;
  await document.fonts?.load(font(64)).catch(() => {});
  const levels = [], widths = [];
  for (let cell = 128; cell >= 8; cell /= 2) {
    const c = new OffscreenCanvas(cell * 8, cell * 6), x = c.getContext('2d', { willReadFrequently: true });
    x.font = font(cell * 0.9);
    if ('fontStretch' in x) x.fontStretch = 'condensed';
    // Capitals should stand 0.62 of a cell tall whatever font we ended up with.
    const cap = x.measureText('H').actualBoundingBoxAscent || cell * 0.63;
    x.font = font(cell * 0.9 * cell * 0.62 / cap);
    if ('fontStretch' in x) x.fontStretch = 'condensed';
    x.fillStyle = '#fff';
    [...LETTERS].forEach((l, i) => {
      if (cell === 128) widths.push(x.measureText(l).width / (cell * 0.62));
      x.fillText(l, (i % 8 + 0.1) * cell, (Math.floor(i / 8) + 0.8) * cell);
    });
    levels.push(x.getImageData(0, 0, cell * 8, cell * 6));
  }
  return { levels, widths };
}

/** Low-discrepancy numbers: where in a pixel each frame looks. */
const halton = (i, b) => { let f = 1, r = 0; for (; i; i = Math.floor(i / b)) r += (f /= b) * (i % b); return r; };
/** The six ways out of a cube map: right, up and ahead for each face. */
const FACES = [[[0, 0, -1], [0, 1, 0], [1, 0, 0]], [[0, 0, 1], [0, 1, 0], [-1, 0, 0]], [[1, 0, 0], [0, 0, -1], [0, 1, 0]], [[1, 0, 0], [0, 0, 1], [0, -1, 0]], [[1, 0, 0], [0, 1, 0], [0, 0, 1]], [[-1, 0, 0], [0, 1, 0], [0, 0, -1]]];
// The graphics setting, from the quickest to the prettiest. `inner` is how many pixels get shaded for each point of the page, `out` how many
// the finished picture has, and `cost` roughly how long a frame takes next to the middle one. Then how hard each effect works.
export const LOOKS = [
  { inner: 0.5, out: 1, cost: 0.5, steps: [0, 0, 5, 2], sharp: 1, detail: 2.2 },
  { inner: 0.67, out: 1, cost: 0.7, steps: [8, 4, 7, 3], sharp: 2, detail: 1.6 },
  { inner: 0.85, out: 1.25, cost: 1, steps: [12, 6, 9, 4], sharp: 4, detail: 1.2 },
  { inner: 1.1, out: 1.5, cost: 1.4, steps: [18, 8, 12, 5], sharp: 4, detail: 1 },
  { inner: 1.6, out: 2, cost: 2.6, steps: [24, 10, 14, 5], sharp: 8, detail: 0.7 },
];
/** Milliseconds a frame may take on the graphics card. Sixty a second allows sixteen, but a laptop with no fan slows down once it is hot. */
const BUDGET = 8;
/** Whole numbers scattered between 0 and 1, the same way the shaders do it. */
const f32 = Math.fround, frac = (x) => f32(x - Math.floor(x));
function speck2(x, y) { let a = frac(f32(x * 123.34)), b = frac(f32(y * 456.21)); const d = f32(f32(a * f32(a + 45.32)) + f32(b * f32(b + 45.32))); a = f32(a + d); b = f32(b + d); return frac(f32(a * b)); }
function speck3(x, y, z) { let a = frac(f32(x * 0.1031)), b = frac(f32(y * 0.1031)), c = frac(f32(z * 0.1031)); const d = f32(f32(f32(a * f32(c + 31.32)) + f32(b * f32(b + 31.32))) + f32(c * f32(a + 31.32))); a = f32(a + d); b = f32(b + d); c = f32(c + d); return frac(f32(f32(a + b) * c)); }
const DROPS = 18, STAINS = 48, CLOUDS = 1024;
const PROBE = [9, 4, 3], CUBE = 128, MAP = 512, LAYERS = 9;

/** Owns the GPU: pipelines, buffers that grow on demand, and the frame graph. */
class Renderer {
  static async open(canvas, base, step) {
    if (!navigator.gpu) throw new Error('This browser does not support WebGPU');
    const adapter = await navigator.gpu.requestAdapter({ powerPreference: 'high-performance' });
    if (!adapter) throw new Error('No WebGPU graphics adapter is available');
    const light = 'rg11b10ufloat-renderable', device = await adapter.requestDevice({ requiredFeatures: adapter.features.has(light) ? [light] : [] });
    const [code, maps] = await Promise.all(['shaders', 'maps'].map(async (f) => (await fetch(`${base}${f}.wgsl`)).text()));
    step(1, 0.4);
    const r = new Renderer(canvas, device);
    await r.build(code, maps, step);
    return r;
  }
  constructor(canvas, device) {
    this.canvas = canvas;
    this.device = device;
    this.ctx = canvas.getContext('webgpu');
    this.format = navigator.gpu.getPreferredCanvasFormat();
    this.ctx.configure({ device, format: this.format, alphaMode: 'opaque' });
    this.small = device.features.has('rg11b10ufloat-renderable') ? 'rg11b10ufloat' : HDR; // half the memory, where there is no need for alpha
    this.buffers = new Map();
    this.groups = new Map();
    this.size = [0, 0];
    this.full = [0, 0];
    this.flood = 0; // how far blood has run down the screen, for the menus
    this.blur = 1; // how strong motion blur is
    this.tick = 0;
    this.uni = new Float32Array(96);
    this.look = 2;
    this.waits = []; // how long the last few frames took on the graphics card, in milliseconds
    this.asked = 0;
    this.past = new Float32Array(MAN);
    this.pick = new Uint8Array(4096);
    this.copies = new Float32Array(1 << 17);
    this.detail = 1; // how large on screen something has to be before it gets its finest mesh
  }
  async build(code, maps, step) {
    const d = this.device;
    const compile = async (name, text) => {
      const m = d.createShaderModule({ code: text }), bad = (await m.getCompilationInfo()).messages.filter((x) => x.type === 'error');
      if (bad.length) throw new Error(bad.map((x) => `${name} line ${x.lineNum}: ${x.message}`).join('\n'));
      return m;
    };
    const [main, boot] = await Promise.all([compile('shader', code), compile('maps', maps)]);
    step(1, 1);
    const over = { color: { srcFactor: 'src-alpha', dstFactor: 'one-minus-src-alpha' }, alpha: { srcFactor: 'one', dstFactor: 'one-minus-src-alpha' } };
    // Wet decals wear down both the scene's alpha, which is dryness, and the metalness beneath them.
    const wets = { color: over.color, alpha: { srcFactor: 'zero', dstFactor: 'one-minus-src-alpha' } };
    const airy = { color: over.color, alpha: { srcFactor: 'zero', dstFactor: 'one' } };
    const plus = { srcFactor: 'one', dstFactor: 'one' }, sum = { color: plus, alpha: plus };
    const fade = { srcFactor: 'constant', dstFactor: 'one-minus-constant' }, slow = { color: fade, alpha: fade };
    const make = (vs, fs, o = {}) => d.createRenderPipelineAsync({
      layout: 'auto',
      vertex: { module: o.module ?? main, entryPoint: vs },
      fragment: fs ? { module: o.module ?? main, entryPoint: fs, targets: o.targets ?? [{ format: o.format ?? HDR, blend: o.blend }] } : undefined,
      primitive: { topology: 'triangle-list', cullMode: o.cull ?? 'none' },
      depthStencil: o.depth && { format: o.sun ? SHADE : DEPTH, depthWriteEnabled: o.write ?? true, depthCompare: o.depth, depthBias: o.bias ?? 0, depthBiasSlopeScale: o.bias ? 1.5 : 0 },
    });
    const { small } = this, all = [{ format: HDR }, { format: GBUF }, { format: HDR }], solid = { depth: 'greater-equal', targets: all };
    const list = {
      propShadow: make('prop_shadow', null, { depth: 'less', bias: 1, sun: true }),
      manShadow: make('man_shadow', null, { depth: 'less', bias: 1, sun: true }),
      sky: make('full_vs', 'sky_fs', { depth: 'greater-equal', write: false, targets: all }),
      prop: make('prop_vs', 'prop_fs', solid),
      man: make('man_vs', 'man_fs', { ...solid, cull: 'front' }),
      decal: make('decal_vs', 'decal_fs', { depth: 'greater', write: false, targets: [{ format: HDR, blend: wets }, { format: GBUF, blend: wets }, { format: HDR, writeMask: 0 }] }),
      cloud: make('full_vs', 'cloud_fs', { format: 'r16float' }),
      half: make('full_vs', 'half_fs', { format: 'r16float' }),
      stain: make('full_vs', 'stain_fs', { format: 'r16float' }),
      ao: make('full_vs', 'ao_fs', { format: 'r8unorm' }),
      air: make('full_vs', 'air_fs'),
      resolve: make('full_vs', 'resolve_fs', { format: small }),
      puff: make('puff_vs', 'puff_fs', { format: small, blend: airy }),
      taa: make('full_vs', 'taa_fs'),
      tile: make('full_vs', 'tile_fs'),
      moved: make('full_vs', 'moved_fs', { format: small }),
      rain: make('rain_vs', 'rain_fs', { format: small, blend: airy }),
      bright: make('full_vs', 'bright_fs', { format: small }),
      down: make('full_vs', 'down_fs', { format: small }),
      up: make('full_vs', 'up_fs', { format: small, blend: sum }),
      meter: make('full_vs', 'meter_fs', { format: 'r16float', blend: slow }),
      lens: make('lens_vs', 'lens_fs', { format: 'r8unorm', blend: { color: { ...plus, operation: 'max' }, alpha: { ...plus, operation: 'max' } } }),
      flood: make('full_vs', 'flood_fs', { format: 'r16float' }),
      post: make('full_vs', 'post_fs', { format: this.format }),
      hud: make('hud_vs', 'hud_fs', { format: this.format, blend: over }),
      paint: make('vs', 'paint', { module: boot, format: 'rgba8unorm' }),
      shrink: make('vs', 'shrink', { module: boot, format: 'rgba8unorm' }),
      halve: make('vs', 'halve', { module: boot }),
      gloss: make('vs', 'gloss', { module: boot }),
      matt: make('vs', 'matt', { module: boot }),
    };
    let made = 0; const jobs = Object.entries(list);
    this.pipe = Object.fromEntries(await Promise.all(jobs.map(async ([k, v]) => { const p = await v; step(2, ++made / jobs.length); return [k, p]; })));
    this.linear = d.createSampler({ magFilter: 'linear', minFilter: 'linear', mipmapFilter: 'linear' });
    this.repeats = Object.fromEntries([1, 2, 4, 8].map((maxAnisotropy) => [maxAnisotropy, d.createSampler({ addressModeU: 'repeat', addressModeV: 'repeat', addressModeW: 'repeat', magFilter: 'linear', minFilter: 'linear', mipmapFilter: 'linear', maxAnisotropy })]));
    this.scatter();
    this.compare = d.createSampler({ magFilter: 'linear', minFilter: 'linear', compare: 'less-equal' });
    [this.still, this.cast_] = [0, 1].map(() => d.createTexture({ size: [SHADOW, SHADOW], format: SHADE, usage: GPUTextureUsage.RENDER_ATTACHMENT | GPUTextureUsage.TEXTURE_BINDING | GPUTextureUsage.COPY_SRC | GPUTextureUsage.COPY_DST }));
    this.shadow = this.cast_.createView();
    this.iris = this.texture([1, 1], 'r16float').createView();
    this.upload('uniforms', this.uni, GPUBufferUsage.UNIFORM);
    this.paintMaps();
    this.splash();
  }
  /** Uploads the font sheet, one mip level per size. */
  font(levels) {
    const t = this.device.createTexture({ size: [levels[0].width, levels[0].height], format: 'r8unorm', mipLevelCount: levels.length, usage: GPUTextureUsage.TEXTURE_BINDING | GPUTextureUsage.COPY_DST });
    levels.forEach((img, mipLevel) => {
      const ink = new Uint8Array(img.width * img.height);
      for (let i = 0; i < ink.length; i++) ink[i] = img.data[i * 4 + 3];
      this.device.queue.writeTexture({ texture: t, mipLevel }, ink, { bytesPerRow: img.width }, [img.width, img.height]);
    });
    this.sheet = t.createView();
  }
  meshes(list) {
    // Triangles share their corners, so that the graphics card works each one out once instead of six times.
    this.index = list.map((v, k) => {
      const seen = new Map(), order = new Uint32Array(v.length / 8), corners = [];
      for (let i = 0; i < order.length; i++) {
        const c = v.subarray(i * 8, i * 8 + 8), key = Array.from(c, (x) => Math.round(x * 4096)).join();
        if (!seen.has(key)) { seen.set(key, seen.size); corners.push(...c); }
        order[i] = seen.get(key);
      }
      this.upload(`mesh${k}`, new Float32Array(corners));
      this.upload(`index${k}`, order, GPUBufferUsage.INDEX);
      return { count: order.length, buffer: this.buffers.get(`index${k}`) };
    });
  }
  texture([w, h], format, layers = 1, levels = 1) {
    return this.device.createTexture({ size: [w, h, layers], format, mipLevelCount: levels, usage: GPUTextureUsage.RENDER_ATTACHMENT | GPUTextureUsage.TEXTURE_BINDING });
  }

  // ---- made once, while the game loads -------------------------------------------------------

  /** One full-target pass that only happens at the start, with its own small set of numbers. */
  once(enc, pipe, view, job, slots) {
    const d = this.device, resources = { ...slots };
    if (job) {
      const b = d.createBuffer({ size: Math.max(64, job.length * 4), usage: GPUBufferUsage.UNIFORM | GPUBufferUsage.COPY_DST });
      d.queue.writeBuffer(b, 0, new Float32Array(job));
      resources[0] = { buffer: b };
    }
    const p = enc.beginRenderPass({ colorAttachments: [{ view, loadOp: 'clear', storeOp: 'store' }] });
    p.setPipeline(this.pipe[pipe]);
    p.setBindGroup(0, d.createBindGroup({ layout: this.pipe[pipe].getBindGroupLayout(0), entries: Object.entries(resources).map(([binding, resource]) => ({ binding: +binding, resource })) }));
    p.draw(3);
    p.end();
  }
  /** The random numbers behind all the noise. The grid is centred on nought, where the arena is. */
  scatter() {
    const d = this.device, use = GPUTextureUsage.TEXTURE_BINDING | GPUTextureUsage.COPY_DST, flat = new Uint8Array(256 * 256), deep = new Uint8Array(64 ** 3), mid = (i, n) => (i < n / 2 ? i : i - n);
    for (let y = 0, i = 0; y < 256; y++) for (let x = 0; x < 256; x++) flat[i++] = speck2(mid(x, 256), mid(y, 256)) * 255 + 0.5;
    for (let z = 0, i = 0; z < 64; z++) for (let y = 0; y < 64; y++) for (let x = 0; x < 64; x++) deep[i++] = speck3(mid(x, 64), mid(y, 64), mid(z, 64)) * 255 + 0.5;
    const dust = d.createTexture({ size: [256, 256], format: 'r8unorm', usage: use }), smoke = d.createTexture({ size: [64, 64, 64], dimension: '3d', format: 'r8unorm', usage: use });
    d.queue.writeTexture({ texture: dust }, flat, { bytesPerRow: 256 }, [256, 256]);
    d.queue.writeTexture({ texture: smoke }, deep, { bytesPerRow: 64, rowsPerImage: 64 }, [64, 64, 64]);
    const levels = Math.log2(CLOUDS) - 1, t = this.texture([CLOUDS, CLOUDS], 'r16float', 1, levels), enc = d.createCommandEncoder(), at = (baseMipLevel) => t.createView({ baseMipLevel, mipLevelCount: 1 });
    this.noise = { 21: dust.createView(), 22: smoke.createView() };
    this.clouds = t.createView();
    this.once(enc, 'cloud', at(0), null, { 21: this.noise[21] });
    for (let l = 1; l < levels; l++) this.once(enc, 'half', at(l), null, { 3: this.linear, 9: at(l - 1) });
    d.queue.submit([enc.finish()]);
  }
  /** Normal, roughness and cavity maps for every material, with mip levels. */
  paintMaps() {
    const levels = Math.log2(MAP) + 1, t = this.texture([MAP, MAP], 'rgba8unorm', LAYERS, levels), enc = this.device.createCommandEncoder();
    const at = (baseArrayLayer, baseMipLevel) => t.createView({ dimension: '2d', baseArrayLayer, arrayLayerCount: 1, baseMipLevel, mipLevelCount: 1 });
    for (let k = 0; k < LAYERS; k++) {
      this.once(enc, 'paint', at(k, 0), [k, 0, MAP, 0, ...Array(12).fill(0)], {});
      for (let l = 1; l < levels; l++) this.once(enc, 'shrink', at(k, l), null, { 2: at(k, l - 1) });
    }
    this.device.queue.submit([enc.finish()]);
    this.maps = t.createView({ dimension: '2d-array' });
  }
  /** The shapes blood makes where it lands. */
  splash() {
    const t = this.texture([256, 256], 'r16float', STAINS), enc = this.device.createCommandEncoder(), job = new Float32Array(96);
    for (let k = 0; k < STAINS; k++) {
      job[87] = k * 3.71 + 0.5;
      this.once(enc, 'stain', t.createView({ dimension: '2d', baseArrayLayer: k, arrayLayerCount: 1 }), job, { 17: this.repeats[1], 21: this.noise[21] });
    }
    this.device.queue.submit([enc.finish()]);
    this.stains = t.createView({ dimension: '2d-array' });
  }
  /**
   * Photographs the empty arena and its sky in high dynamic range, in the dry and in blood rain, and
   * blurs the result for every roughness. That is what everything in the game reflects.
   */
  photograph(game) {
    const d = this.device, levels = Math.log2(CUBE) - 1, n = [];
    this.fixed = [];
    const cube = (size, layers, mips) => this.texture([size, size], HDR, layers, mips);
    const face = (t, baseArrayLayer, baseMipLevel) => t.createView({ dimension: '2d', baseArrayLayer, arrayLayerCount: 1, baseMipLevel, mipLevelCount: 1 });
    for (let k = 0; k < MESHES; k++) {
      n[k] = (this.fixed[k] = game.show(SHOW.fixed, k)) / INST;
      this.upload(`props${k}`, game.read(k));
    }
    const blank = cube(1, 12, 1), slots = this.lights(blank.createView({ dimension: 'cube-array' }), blank.createView({ dimension: 'cube-array' }));
    const mirror = cube(CUBE, 12, levels), matte = cube(16, 12, 1), g = this.texture([CUBE, CUBE], GBUF).createView(), mv = this.texture([CUBE, CUBE], HDR).createView(), depth = this.texture([CUBE, CUBE], DEPTH).createView();
    const uni = new Float32Array(96), before = game.read(PLANE.uniforms);
    uni.set(before);
    uni.set([...PROBE, 0]);
    uni.set([CUBE, CUBE, 0, 0], 20);
    uni.fill(0, 24, 40); // no muzzle flashes in the picture
    uni.set([CUBE, CUBE, 1, 1, 0, 0, 14, 5], 88);
    for (let storm = 0; storm < 2; storm++) {
      const raw = cube(CUBE, 6, levels);
      uni.set([0, 0, 0, storm], 60);
      for (let f = 0; f < 6; f++) {
        const [r, u, a] = FACES[f];
        uni.set([...r, 1, ...u, 1, ...a, 0.05], 4);
        this.upload('uniforms', uni, GPUBufferUsage.UNIFORM);
        const enc = d.createCommandEncoder();
        if (!f && !storm) { // the map's shadows, once and for all
          const p = enc.beginRenderPass({ colorAttachments: [], depthStencilAttachment: { view: this.still.createView(), depthClearValue: 1, depthLoadOp: 'clear', depthStoreOp: 'store' } });
          for (let k = 0; k < MESHES; k++) if (n[k]) { this.bind(p, 'propShadow', `still${k}`, { 0: 'uniforms', 4: `mesh${k}`, 5: `props${k}` }); this.put(p, k, n[k]); }
          p.end();
          enc.copyTextureToTexture({ texture: this.still }, { texture: this.cast_ }, [SHADOW, SHADOW]);
        }
        const p = enc.beginRenderPass({
          colorAttachments: [face(raw, f, 0), g, mv].map((view) => ({ view, loadOp: 'clear', storeOp: 'store' })),
          depthStencilAttachment: { view: depth, depthClearValue: 0, depthLoadOp: 'clear', depthStoreOp: 'store' },
        });
        this.bind(p, 'sky', '', { 0: 'uniforms', 17: this.repeats[1], 24: this.clouds });
        p.draw(3);
        for (let k = 0; k < MESHES; k++) {
          if (!n[k]) continue;
          this.bind(p, 'prop', `probe${k}`, { 0: 'uniforms', ...slots, 4: `mesh${k}`, 5: `props${k}`, 24: this.clouds });
          this.put(p, k, n[k]);
        }
        p.end();
        d.queue.submit([enc.finish()]);
      }
      const enc = d.createCommandEncoder();
      const go = (pipe, to, f, rough, from) => { const [r, u, a] = FACES[f]; this.once(enc, pipe, to, [storm, rough, CUBE, 0, ...r, 0, ...u, 0, ...a, 0], { 1: this.linear, 3: from }); };
      const only = (l) => raw.createView({ dimension: 'cube', baseMipLevel: l, mipLevelCount: 1 }), whole = raw.createView({ dimension: 'cube' });
      for (let l = 1; l < levels; l++) for (let f = 0; f < 6; f++) go('halve', face(raw, f, l), f, 0, only(l - 1));
      for (let f = 0; f < 6; f++) {
        go('halve', face(mirror, storm * 6 + f, 0), f, 0, only(0));
        for (let l = 1; l < levels; l++) go('gloss', face(mirror, storm * 6 + f, l), f, l / (levels - 1), whole);
        go('matt', face(matte, storm * 6 + f, 0), f, 0, whole);
      }
      d.queue.submit([enc.finish()]);
    }
    this.groups.clear();
    this.probe = this.lights(mirror.createView({ dimension: 'cube-array' }), matte.createView({ dimension: 'cube-array' }));
  }
  /** What everything that gets lit needs to see. */
  lights(mirror, matte) { return { 1: this.shadow, 2: this.compare, 3: this.linear, 14: mirror, 15: matte, 16: this.maps, 17: this.repeats[LOOKS[this.look].sharp], ...this.noise }; }

  // ---- every frame ---------------------------------------------------------------------------

  /** Sets how hard to work, as one of `LOOKS`. */
  work(k) {
    this.look = k;
    this.detail = LOOKS[k].detail;
    if (this.probe) this.probe[17] = this.repeats[LOOKS[k].sharp];
    this.groups.clear();
  }
  /** `w` by `h` pixels get shaded, and `W` by `H` shown. */
  resize(w, h, W = w, H = h) {
    if (w === this.size[0] && h === this.size[1] && W === this.full[0] && H === this.full[1]) return;
    for (const t of this.targets ?? []) t.destroy();
    this.size = [w, h];
    this.full = [W, H];
    this.canvas.width = W;
    this.canvas.height = H;
    this.targets = [];
    const add = (k, format = HDR, [x, y] = this.size) => { const t = this.texture([Math.max(1, Math.ceil(x / k)), Math.max(1, Math.ceil(y / k))], format); this.targets.push(t); return t.createView(); };
    Object.assign(this, { scene: add(1), gbuf: add(1, GBUF), motion: add(1), depth: add(1, DEPTH), occlusion: add(2, 'r8unorm'), air: add(2), lit: add(1, this.small), smooth: [add(1, HDR, this.full), add(1, HDR, this.full)], tiles: add(16), specks: add(2, 'r8unorm', this.full), run: add(2, 'r16float', this.full), final: add(1, this.small, this.full), bloom: [2, 4, 8, 16, 32, 64].map((k) => add(k, this.small, this.full)) });
    this.groups.clear();
    this.fresh = this.wiped = true;
  }
  /** Writes `data` to the named buffer, making a bigger one if it no longer fits. */
  upload(name, data, usage = GPUBufferUsage.STORAGE) {
    let b = this.buffers.get(name);
    if (!b || b.size < data.byteLength) {
      b?.destroy();
      b = this.device.createBuffer({ size: Math.max(usage === GPUBufferUsage.UNIFORM ? 0 : MAN * 4, usage === GPUBufferUsage.UNIFORM ? data.byteLength : Math.ceil(data.byteLength * 1.5 / 16) * 16), usage: usage | GPUBufferUsage.COPY_DST });
      this.buffers.set(name, b);
      this.groups.clear();
    }
    if (data.byteLength) this.device.queue.writeBuffer(b, 0, data.buffer, data.byteOffset, data.byteLength);
  }
  bind(pass, pipe, key, slots) {
    pass.setPipeline(this.pipe[pipe]);
    const id = pipe + key;
    let g = this.groups.get(id);
    if (!g) {
      const entries = Object.entries(slots).map(([binding, v]) => ({ binding: +binding, resource: typeof v === 'string' ? { buffer: this.buffers.get(v) } : v }));
      g = this.device.createBindGroup({ layout: this.pipe[pipe].getBindGroupLayout(0), entries });
      this.groups.set(id, g);
    }
    pass.setBindGroup(0, g);
  }
  /** Draws `n` copies of version `k` of a mesh, starting from copy `first`. */
  put(pass, k, n, first = 0) {
    pass.setIndexBuffer(this.index[k].buffer, 'uint32');
    pass.drawIndexed(this.index[k].count, n, 0, 0, first);
  }
  /** Sorts out what the camera can see, and how finely it needs drawing. Leaves runs of copies in one buffer. */
  gather(game) {
    const u = this.uni, [cx, cy, cz] = u, [rx, ry, rz, tx, ux, uy, uz, ty, fx, fy, fz] = u.subarray(4), sx = Math.hypot(1, tx), sy = Math.hypot(1, ty), half = this.size[1] / 2 / ty;
    let used = 0;
    this.seen = [];
    this.cast = [];
    for (let k = 0; k < MESHES; k++) {
      const v = game.read(k), n = v.length / INST, fixed = this.fixed[k] / INST, size = k ? (k === 4 ? 1.7 : 1) : 0.25, top = LODS[k].length - 1, count = [0, 0, 0];
      if (this.pick.length < n) this.pick = new Uint8Array(n * 2);
      for (let i = 0, o = 0; i < n; i++, o += INST) {
        if (v[o + 23] > 0.5) { this.pick[i] = 0; count[0]++; continue; } // in the player's hands
        const x = v[o + 12] - cx, y = v[o + 13] - cy, z = v[o + 14] - cz, d = x * fx + y * fy + z * fz;
        const r = Math.sqrt((v[o] ** 2 + v[o + 1] ** 2 + v[o + 2] ** 2 + v[o + 4] ** 2 + v[o + 5] ** 2 + v[o + 6] ** 2 + v[o + 8] ** 2 + v[o + 9] ** 2 + v[o + 10] ** 2) * size);
        const px = r / Math.max(d, 0.05) * half;
        if (d < -r || Math.abs(x * rx + y * ry + z * rz) > d * tx + r * sx || Math.abs(x * ux + y * uy + z * uz) > d * ty + r * sy || px < 0.6) { this.pick[i] = 9; continue; }
        const l = Math.min(top, px > 110 * this.detail ? 0 : px > 30 * this.detail ? 1 : 2);
        this.pick[i] = l;
        count[l]++;
      }
      const loose = n - fixed, need = (used + count[0] + count[1] + count[2] + loose) * INST;
      if (this.copies.length < need) { const more = new Float32Array(need * 2); more.set(this.copies); this.copies = more; }
      const at = [used, used + count[0], used + count[0] + count[1]], to = this.copies;
      count.forEach((c, l) => { if (c) this.seen.push([k, LODS[k][l], c, at[l]]); });
      used += count[0] + count[1] + count[2];
      for (let i = 0, o = 0; i < n; i++, o += INST) {
        if (this.pick[i] > 2) continue;
        const w = at[this.pick[i]]++ * INST;
        for (let q = 0; q < INST; q++) to[w + q] = v[o + q];
      }
      // Whatever is not part of the map throws a shadow that has to be drawn afresh.
      const first = used;
      for (let i = fixed, o = fixed * INST; i < n; i++, o += INST) {
        if (v[o + 23] > 0.5) continue;
        for (let q = 0, w = used * INST; q < INST; q++) to[w + q] = v[o + q];
        used++;
      }
      if (used > first) this.cast.push([k, LODS[k][Math.min(1, top)], used - first, first]);
    }
    this.upload('copies', this.copies.subarray(0, used * INST));
  }
  /** The sun's view of things, for shadows. */
  shade(enc, men) {
    enc.copyTextureToTexture({ texture: this.still }, { texture: this.cast_ }, [SHADOW, SHADOW]); // the map's own never change
    const p = enc.beginRenderPass({ colorAttachments: [], depthStencilAttachment: { view: this.shadow, depthLoadOp: 'load', depthStoreOp: 'store' } });
    for (const [, k, n, first] of this.cast) {
      this.bind(p, 'propShadow', k, { 0: 'uniforms', 4: `mesh${k}`, 5: 'copies' });
      this.put(p, k, n, first);
    }
    if (men) {
      this.bind(p, 'manShadow', '', { 0: 'uniforms', 4: `mesh${PLAIN_BALL}`, 6: 'men' });
      this.put(p, PLAIN_BALL, men * CAPS);
    }
    p.end();
  }
  /** Finds each body in last frame's list, so the shader can tell how it moved. */
  recognise(men, fresh) {
    const past = this.past, key = (v, i) => v[i + 9] * 4 + v[i + 3], seen = new Map();
    if (!fresh) for (let i = 0; i < past.length; i += MAN) { const k = key(past, i); if (!seen.has(k)) seen.set(k, []); seen.get(k).push(i); }
    for (let i = 0; i < men.length; i += MAN) {
      let best = -1, far = 1;
      for (const j of seen.get(key(men, i)) ?? []) {
        const d = Math.hypot(men[i + 24] - past[j + 24], men[i + 25] - past[j + 25], men[i + 26] - past[j + 26]);
        if (d < far) { far = d; best = j; }
      }
      men[i + 19] = best / MAN + 1 | 0;
      if (best < 0) men[i + 19] = 0;
    }
    if (past.length) this.upload('past', past);
    this.past = men.slice();
  }
  /** This frame's camera and last frame's, and the part of a pixel to look through. */
  aim(game) {
    const uni = this.uni, was = uni.slice(0, 16);
    uni.set(game.read(PLANE.uniforms));
    const dt = uni[3] - was[3], jump = Math.hypot(uni[0] - was[0], uni[1] - was[1], uni[2] - was[2]) > 2.5 || uni[12] * was[12] + uni[13] * was[13] + uni[14] * was[14] < 0.75 || Math.abs(uni[11] / was[11] - 1) > 0.25;
    const fresh = this.fresh || this.source !== game || jump || Math.abs(dt) > 0.25;
    this.fresh = false;
    this.source = game;
    if (fresh) was.set(uni.subarray(0, 16));
    const i = this.tick++ % 32 + 1, big = this.full[1] / this.size[1];
    uni[62] = this.flood;
    uni.set(was, 64);
    uni[67] = fresh ? 0 : dt;
    uni.set([(halton(i, 2) - 0.5) * 2 / this.size[0], (halton(i, 3) - 0.5) * 2 / this.size[1], this.tick % 1024, fresh ? 0 : 1], 80);
    // The shutter stays open for a hundred and fiftieth of a second, whatever the frame rate.
    uni.set([fresh ? 0 : this.blur * (dt ? Math.min(1, 1 / 150 / Math.abs(dt)) : 0.4), this.probe ? 1 : 0, dt, 0, ...this.full, big, 1 / big, ...LOOKS[this.look].steps], 84);
    uni.set(this.size, 20);
    this.upload('uniforms', uni, GPUBufferUsage.UNIFORM);
    return fresh;
  }
  draw(game) {
    const n = {}, fresh = this.aim(game);
    this.gather(game);
    for (const [name, size] of [['men', MAN], ['decals', DECAL], ['hud', HUD], ['puffs', PUFF]]) {
      const v = game.read(PLANE[name]);
      n[name] = v.length / size;
      if (name === 'men') this.recognise(v, fresh);
      this.upload(name, v);
    }
    const dust = { 17: this.repeats[1], 21: this.noise[21] }; // what anything made of noise needs
    const enc = this.device.createCommandEncoder(), clear = (view) => ({ view, loadOp: 'clear', storeOp: 'store' });
    if (fresh || this.look > 2 || this.tick % 2) this.shade(enc, n.men); // on the quicker levels, shadows move every other frame

    const p = enc.beginRenderPass({
      colorAttachments: [this.scene, this.gbuf, this.motion].map(clear),
      depthStencilAttachment: { view: this.depth, depthClearValue: 0, depthLoadOp: 'clear', depthStoreOp: 'store' },
    });
    const parts = {
      props: () => {
        for (const [, k, c, first] of this.seen) {
          this.bind(p, 'prop', k, { 0: 'uniforms', ...this.probe, 24: this.clouds, 4: `mesh${k}`, 5: 'copies' });
          this.put(p, k, c, first);
        }
      },
      men: () => {
        if (!n.men) return;
        this.bind(p, 'man', '', { 0: 'uniforms', ...this.probe, 4: 'mesh0', 6: 'men', 13: 'past' });
        this.put(p, 0, n.men);
      },
      sky: () => { this.bind(p, 'sky', '', { 0: 'uniforms', 17: this.repeats[1], 24: this.clouds }); p.draw(3); },
      decals: () => {
        if (!n.decals) return;
        this.bind(p, 'decal', '', { 0: 'uniforms', ...this.probe, 7: 'decals', 23: this.stains });
        p.draw(6, n.decals);
      },
    };
    // Sky and stains come last, so that nothing already covered up gets shaded.
    for (const k of ['props', 'men', 'sky', 'decals']) parts[k]();
    p.end();

    const full = (view, pipe, slots, { key = '', keep = false, after, fade } = {}) => {
      const f = enc.beginRenderPass({ colorAttachments: [{ view, loadOp: keep ? 'load' : 'clear', storeOp: 'store' }] });
      this.bind(f, pipe, key, slots);
      if (fade) f.setBlendConstant([fade, fade, fade, fade]);
      f.draw(3);
      after?.(f);
      f.end();
    };
    full(this.occlusion, 'ao', { 0: 'uniforms', 11: this.depth, 18: this.gbuf });
    full(this.air, 'air', { 0: 'uniforms', 1: this.shadow, 2: this.compare, 11: this.depth, ...dust });
    full(this.lit, 'resolve', { 0: 'uniforms', 3: this.linear, 9: this.scene, 10: this.occlusion, 11: this.depth, 14: this.probe[14], 18: this.gbuf, 19: this.motion, 20: this.air }, {
      after: (f) => {
        if (!n.puffs) return;
        this.bind(f, 'puff', '', { 0: 'uniforms', 1: this.shadow, 2: this.compare, 11: this.depth, 12: 'puffs', ...dust, 24: this.clouds });
        f.draw(6, n.puffs);
      },
    });
    const even = this.tick % 2, now = this.smooth[even], old = this.smooth[1 - even];
    full(now, 'taa', { 0: 'uniforms', 3: this.linear, 9: this.lit, 10: old, 11: this.depth, 19: this.motion }, { key: even });
    full(this.tiles, 'tile', { 0: 'uniforms', 19: this.motion });
    const m = enc.beginRenderPass({ colorAttachments: [clear(this.final)] });
    this.bind(m, 'moved', even, { 0: 'uniforms', 3: this.linear, 9: now, 10: this.tiles, 11: this.depth, 19: this.motion });
    m.draw(3);
    this.bind(m, 'rain', '', { 0: 'uniforms', 11: this.depth });
    m.draw(6, game.read(PLANE.uniforms)[63] > 0.02 ? RAIN : 1500);
    m.end();

    // Blood on the lens, which most of the time there is none of.
    const messy = this.uni[60] * 1.5 > 0.02, runny = this.uni[62] > 0.002;
    if (messy || this.wiped) {
      const f = enc.beginRenderPass({ colorAttachments: [clear(this.specks)] });
      if (messy) { this.bind(f, 'lens', '', { 0: 'uniforms', 17: this.repeats[1], 21: this.noise[21] }); f.draw(6, DROPS); }
      f.end();
      this.wiped = messy;
    }
    if (runny) full(this.run, 'flood', { 0: 'uniforms', 17: this.repeats[1], 21: this.noise[21] });

    const b = this.bloom;
    full(b[0], 'bright', { 3: this.linear, 9: this.final });
    for (let k = 1; k < b.length; k++) full(b[k], 'down', { 3: this.linear, 9: b[k - 1] }, { key: k });
    full(this.iris, 'meter', { 3: this.linear, 9: b[3] }, { keep: !fresh, fade: fresh ? 1 : 0.035 });
    for (let k = b.length - 1; k > 0; k--) full(b[k - 1], 'up', { 3: this.linear, 9: b[k] }, { key: k, keep: true });
    full(this.ctx.getCurrentTexture().createView(), 'post', { 0: 'uniforms', 3: this.linear, 9: this.final, 10: b[0], 20: this.iris, ...dust, 24: this.clouds, 25: this.specks, 26: this.run }, {
      after: (f) => {
        if (!n.hud) return;
        this.bind(f, 'hud', '', { 0: 'uniforms', 3: this.linear, 8: 'hud', 9: this.sheet, ...dust });
        f.draw(6, n.hud);
      },
    });
    this.device.queue.submit([enc.finish()]);
    const sent = performance.now(), { waits } = this;
    if (sent - this.asked < 250) return;
    this.asked = sent;
    this.device.queue.onSubmittedWorkDone().then(() => { waits.push(performance.now() - sent); if (waits.length > 24) waits.shift(); }, () => {});
  }
}

/** What the player is holding down, in the order the game reads it. */
export const idle = () => ({ ahead: 0, side: 0, sprint: 0, crouch: 0, jump: 0, fire: 0, aim: 0, reload: 0, slap: 0, toss: 0, rain: 0, pick: 3, turn: 0, tilt: 0, pad: 0 });

export class Engine {
  /**
   * `step(k, v)`, if given, hears how far along each of the five parts of loading is, from 0 to 1. `level` is how hard to work, from 0 to 4;
   * leave it out and the engine finds out for itself, and keeps an eye on it. `most` caps the picture's pixels to each point of the page.
   */
  static async boot(canvas, { base = './', seed = Date.now(), level = null, most = 2, step = null } = {}) {
    const tell = step ?? (() => {}), load = async () => { const g = await Game.load(`${base}game.wasm`, seed); tell(0, 1); return g; };
    const [game, gpu, font] = await Promise.all([load(), Renderer.open(canvas, base, tell), letters()]);
    gpu.font(font.levels);
    game.widths(font.widths);
    gpu.meshes(Array.from({ length: BUILDS }, (_, k) => game.mesh(k)));
    game.frame([1280, 720, 720, ...Object.values(idle()).slice(0, -1), 0, 0]); // builds the arena, so it can have its picture taken
    gpu.photograph(game);
    const engine = new Engine(canvas, game, gpu, most);
    if (step) { // wait for the graphics card too, so that the first thing anyone sees does not stutter
      await gpu.device.queue.onSubmittedWorkDone();
      step(3, 1);
    }
    if (level === null) await engine.measure(); else { engine.level = level; engine.auto = false; }
    engine.frame(0);
    if (step) {
      await gpu.device.queue.onSubmittedWorkDone();
      step(4, 1);
    }
    return engine;
  }
  constructor(canvas, game, gpu, most) {
    Object.assign(this, { canvas, game, gpu, most, auto: true, squeeze: 1, late: 0, falls: 0, barred: [], since: 0, idle: 0, fps: 60, paused: false, last: 0 });
    this.device = gpu.device;
  }
  /** Browsers only allow sound after a click, so the page calls this from one. */
  unmute() {
    this.speakers ??= new Speakers(this.game);
    this.speakers.ctx.resume();
    return this.speakers;
  }
  get motionBlur() { return this.gpu.blur > 0; }
  set motionBlur(on) { this.gpu.blur = on ? 1 : 0; }
  /** Matches the picture to the canvas. Returns the display's size in points, and the picture's height. */
  fit() {
    const w = Math.max(1, this.canvas.clientWidth), h = Math.max(1, this.canvas.clientHeight);
    const look = LOOKS[this.level], out = Math.min(devicePixelRatio || 1, look.out, this.most), inner = Math.min(out, look.inner) * this.squeeze, limit = this.device.limits.maxTextureDimension2D;
    const px = (v, k) => Math.min(limit, Math.max(1, Math.round(v * k)));
    this.gpu.resize(px(w, inner), px(h, inner), px(w, out), px(h, out));
    // The HUD is laid out on a canvas at least 720 points tall, so it shrinks on small windows.
    const pts = Math.max(1, 720 / h, 1080 / w);
    return [w * pts, h * pts, this.gpu.size[1]];
  }
  frame(dt, input = idle()) {
    const i = input;
    this.game.frame([...this.fit(), i.ahead, i.side, i.sprint, i.crouch, i.jump, i.fire, i.aim, i.reload, i.slap, i.toss, i.rain, i.pick, i.turn, i.tilt, this.paused ? 0 : dt, i.pad]);
    this.speakers?.play(this.game.read(PLANE.cues));
    this.gpu.draw(this.game);
  }
  /** Runs until `stop()`. `poll` supplies input; `after` sees the game once per frame. */
  run(poll = idle, after = () => {}) {
    this.stopped = false;
    this.last = performance.now();
    const step = (now) => {
      if (this.stopped) return;
      const dt = Math.min((now - this.last) / 1000, 0.1);
      this.last = now;
      this.pace(dt);
      const input = poll(dt);
      if (!this.paused || ++this.idle % 4 === 0) this.frame(dt, input); // nothing moves while paused, so there is no hurry
      after(this.game);
      requestAnimationFrame(step);
    };
    requestAnimationFrame(step);
  }
  stop() { this.stopped = true; }
  /** How hard to work, from 0 for the quickest to 4 for the prettiest. */
  get level() { return this.gpu.look; }
  set level(k) {
    this.gpu.work(k);
    this.squeeze = 1;
    this.late = 0;
    this.gpu.waits = [];
    this.since = performance.now();
  }
  /** Finds the prettiest level this computer can keep up, by drawing a few frames and timing them. */
  async measure() {
    const lap = async (n) => { const t = performance.now(); for (let i = 0; i < n; i++) this.frame(0); await this.device.queue.onSubmittedWorkDone(); return (performance.now() - t) / n; };
    this.level = 2;
    await lap(2);
    // A resting graphics chip needs a moment to get up to speed.
    const until = performance.now() + 120;
    let ms = await lap(3);
    while (performance.now() < until) ms = await lap(4);
    ms = Math.min(ms, await lap(4));
    let best = 0;
    LOOKS.forEach((l, k) => { if (ms * l.cost / LOOKS[2].cost < BUDGET) best = k; });
    this.level = best;
    return ms;
  }
  /** Keeps the game smooth: works less hard when frames run late, and harder again when there is plenty of time to spare. */
  pace(dt) {
    if (document.hidden || dt > 0.25 || dt <= 0) return;
    this.fps += (1 / dt - this.fps) * Math.min(1, dt * 2);
    const now = performance.now();
    if (!this.auto || now - this.since < 1500) return; // changing level makes for a slow frame or two of its own
    this.late = Math.max(0, this.late + (dt > 0.0205 ? Math.min(dt, 0.05) : -dt * 0.6));
    // Frames can also come thick and fast but long after the player moved, if the graphics card has a queue of them.
    const { waits } = this.gpu, behind = waits.length > 5 && waits.slice(-6).sort((a, b) => a - b)[2] > 26;
    if (this.late > 0.7 || behind) {
      const k = this.level;
      this.barred[k] = now + 45000 * 2 ** this.falls++; // and do not try that one again for a while
      if (k) this.level = k - 1;
      else { const q = Math.max(0.55, this.squeeze * 0.85); this.level = 0; this.squeeze = q; }
      return;
    }
    if (waits.length < 24 || this.late > 0.1) return;
    const k = this.level, ms = waits.slice().sort((a, b) => a - b)[12];
    if (this.squeeze < 1 ? ms < BUDGET * 0.6 : k < 4 && now > (this.barred[k + 1] ?? 0) && ms * LOOKS[k + 1].cost / LOOKS[k].cost < BUDGET) this.level = this.squeeze < 1 ? 0 : k + 1;
  }
}
