// The browser's half of Blood of Duty. The game itself (rules, bots, geometry, HUD, sound) is
// Blood, compiled to game.wasm. This file only uploads what the game hands over and draws it.

export const PLANE = { men: 6, decals: 7, hud: 8, uniforms: 9, cues: 10, scratch: 11, puffs: 12 };
export const MESHES = 6;
const INST = 24, MAN = 232, CAPS = 20, DECAL = 12, HUD = 12, PUFF = 12, RAIN = 3200;
const INPUTS = 19, SOUNDS = 24, AMBIENCE = 23;
/** The letters the display uses, in the order the game numbers them. */
const LETTERS = "ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.,:!?-+/%'()";
const SHADOW = 3072, HDR = 'rgba16float', GBUF = 'rgb10a2unorm', DEPTH = 'depth32float';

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
    x.__wasm_call_ctors?.();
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
const PROBE = [9, 4, 3], CUBE = 128, MAP = 512, LAYERS = 9;

/** Owns the GPU: pipelines, buffers that grow on demand, and the frame graph. */
class Renderer {
  static async open(canvas, base) {
    if (!navigator.gpu) throw new Error('This browser does not support WebGPU');
    const adapter = await navigator.gpu.requestAdapter({ powerPreference: 'high-performance' });
    if (!adapter) throw new Error('No WebGPU graphics adapter is available');
    const light = 'rg11b10ufloat-renderable', device = await adapter.requestDevice({ requiredFeatures: adapter.features.has(light) ? [light] : [] });
    const [code, maps] = await Promise.all(['shaders', 'maps'].map(async (f) => (await fetch(`${base}${f}.wgsl`)).text()));
    const r = new Renderer(canvas, device);
    await r.build(code, maps);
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
    this.flood = 0; // how far blood has run down the screen, for the menus
    this.blur = 1; // how strong motion blur is
    this.tick = 0;
    this.uni = new Float32Array(88);
    this.past = new Float32Array(MAN);
  }
  async build(code, maps) {
    const d = this.device;
    const compile = async (name, text) => {
      const m = d.createShaderModule({ code: text }), bad = (await m.getCompilationInfo()).messages.filter((x) => x.type === 'error');
      if (bad.length) throw new Error(bad.map((x) => `${name} line ${x.lineNum}: ${x.message}`).join('\n'));
      return m;
    };
    const [main, boot] = await Promise.all([compile('shader', code), compile('maps', maps)]);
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
      depthStencil: o.depth && { format: DEPTH, depthWriteEnabled: o.write ?? true, depthCompare: o.depth, depthBias: o.bias ?? 0, depthBiasSlopeScale: o.bias ? 1.5 : 0 },
    });
    const { small } = this, all = [{ format: HDR }, { format: GBUF }, { format: HDR }], solid = { depth: 'greater-equal', targets: all };
    const list = {
      propShadow: make('prop_shadow', null, { depth: 'less', bias: 1 }),
      manShadow: make('man_shadow', null, { depth: 'less', bias: 1 }),
      sky: make('full_vs', 'sky_fs', { depth: 'greater-equal', write: false, targets: all }),
      early: make('prop_depth', 'nothing', { depth: 'greater', targets: all.map((t) => ({ ...t, writeMask: 0 })) }),
      prop: make('prop_vs', 'prop_fs', solid),
      man: make('man_vs', 'man_fs', { ...solid, cull: 'front' }),
      decal: make('decal_vs', 'decal_fs', { depth: 'greater', write: false, targets: [{ format: HDR, blend: wets }, { format: GBUF, blend: wets }, { format: HDR, writeMask: 0 }] }),
      ao: make('full_vs', 'ao_fs', { format: 'r8unorm' }),
      air: make('full_vs', 'air_fs'),
      resolve: make('full_vs', 'resolve_fs', { format: small }),
      puff: make('puff_vs', 'puff_fs', { format: small, blend: airy }),
      taa: make('full_vs', 'taa_fs'),
      tile: make('full_vs', 'tile_fs'),
      moved: make('full_vs', 'moved_fs', { format: small, depth: 'always', write: false }),
      rain: make('rain_vs', 'rain_fs', { format: small, depth: 'greater', write: false, blend: airy }),
      bright: make('full_vs', 'bright_fs', { format: small }),
      down: make('full_vs', 'down_fs', { format: small }),
      up: make('full_vs', 'up_fs', { format: small, blend: sum }),
      meter: make('full_vs', 'meter_fs', { format: 'r16float', blend: slow }),
      post: make('full_vs', 'post_fs', { format: this.format }),
      hud: make('hud_vs', 'hud_fs', { format: this.format, blend: over }),
      paint: make('vs', 'paint', { module: boot, format: 'rgba8unorm' }),
      shrink: make('vs', 'shrink', { module: boot, format: 'rgba8unorm' }),
      halve: make('vs', 'halve', { module: boot }),
      gloss: make('vs', 'gloss', { module: boot }),
      matt: make('vs', 'matt', { module: boot }),
    };
    this.pipe = Object.fromEntries(await Promise.all(Object.entries(list).map(async ([k, v]) => [k, await v])));
    this.linear = d.createSampler({ magFilter: 'linear', minFilter: 'linear', mipmapFilter: 'linear' });
    this.repeat = d.createSampler({ addressModeU: 'repeat', addressModeV: 'repeat', magFilter: 'linear', minFilter: 'linear', mipmapFilter: 'linear', maxAnisotropy: 8 });
    this.compare = d.createSampler({ magFilter: 'linear', minFilter: 'linear', compare: 'less-equal' });
    this.shadow = this.texture([SHADOW, SHADOW], DEPTH).createView();
    this.iris = this.texture([1, 1], 'r16float').createView();
    this.upload('uniforms', this.uni, GPUBufferUsage.UNIFORM);
    this.paintMaps();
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
    list.forEach((v, k) => this.upload(`mesh${k}`, v));
    this.counts = list.map((v) => v.length / 8);
  }
  texture([w, h], format, layers = 1, levels = 1) {
    return this.device.createTexture({ size: [w, h, layers], format, mipLevelCount: levels, usage: GPUTextureUsage.RENDER_ATTACHMENT | GPUTextureUsage.TEXTURE_BINDING });
  }

  // ---- made once, while the game loads -------------------------------------------------------

  /** One full-target pass that only happens at the start, with its own small set of numbers. */
  once(enc, pipe, view, job, slots) {
    const d = this.device, resources = { ...slots };
    if (job) {
      const b = d.createBuffer({ size: 64, usage: GPUBufferUsage.UNIFORM | GPUBufferUsage.COPY_DST });
      d.queue.writeBuffer(b, 0, new Float32Array(job));
      resources[0] = { buffer: b };
    }
    const p = enc.beginRenderPass({ colorAttachments: [{ view, loadOp: 'clear', storeOp: 'store' }] });
    p.setPipeline(this.pipe[pipe]);
    p.setBindGroup(0, d.createBindGroup({ layout: this.pipe[pipe].getBindGroupLayout(0), entries: Object.entries(resources).map(([binding, resource]) => ({ binding: +binding, resource })) }));
    p.draw(3);
    p.end();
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
  /**
   * Photographs the empty arena and its sky in high dynamic range, in the dry and in blood rain, and
   * blurs the result for every roughness. That is what everything in the game reflects.
   */
  photograph(game) {
    const d = this.device, levels = Math.log2(CUBE) - 1, n = [];
    const cube = (size, layers, mips) => this.texture([size, size], HDR, layers, mips);
    const face = (t, baseArrayLayer, baseMipLevel) => t.createView({ dimension: '2d', baseArrayLayer, arrayLayerCount: 1, baseMipLevel, mipLevelCount: 1 });
    for (let k = 0; k < MESHES; k++) {
      n[k] = game.show(SHOW.fixed, k) / INST;
      this.upload(`props${k}`, game.read(k));
    }
    const blank = cube(1, 12, 1), slots = this.lights(blank.createView({ dimension: 'cube-array' }), blank.createView({ dimension: 'cube-array' }));
    const mirror = cube(CUBE, 12, levels), matte = cube(16, 12, 1), g = this.texture([CUBE, CUBE], GBUF).createView(), mv = this.texture([CUBE, CUBE], HDR).createView(), depth = this.texture([CUBE, CUBE], DEPTH).createView();
    const uni = new Float32Array(88), before = game.read(PLANE.uniforms);
    uni.set(before);
    uni.set([...PROBE, 0]);
    uni.set([CUBE, CUBE, 0, 0], 20);
    uni.fill(0, 24, 40); // no muzzle flashes in the picture
    for (let storm = 0; storm < 2; storm++) {
      const raw = cube(CUBE, 6, levels);
      uni.set([0, 0, 0, storm], 60);
      for (let f = 0; f < 6; f++) {
        const [r, u, a] = FACES[f];
        uni.set([...r, 1, ...u, 1, ...a, 0.05], 4);
        this.upload('uniforms', uni, GPUBufferUsage.UNIFORM);
        const enc = d.createCommandEncoder();
        if (!f) this.shade(enc, n, 0);
        const p = enc.beginRenderPass({
          colorAttachments: [face(raw, f, 0), g, mv].map((view) => ({ view, loadOp: 'clear', storeOp: 'store' })),
          depthStencilAttachment: { view: depth, depthClearValue: 0, depthLoadOp: 'clear', depthStoreOp: 'store' },
        });
        this.bind(p, 'sky', '', { 0: 'uniforms' });
        p.draw(3);
        for (let k = 0; k < MESHES; k++) {
          if (!n[k]) continue;
          this.bind(p, 'prop', `probe${k}`, { 0: 'uniforms', ...slots, 4: `mesh${k}`, 5: `props${k}` });
          p.draw(this.counts[k], n[k]);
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
  lights(mirror, matte) { return { 1: this.shadow, 2: this.compare, 3: this.linear, 14: mirror, 15: matte, 16: this.maps, 17: this.repeat }; }

  // ---- every frame ---------------------------------------------------------------------------

  resize(w, h) {
    if (w === this.size[0] && h === this.size[1]) return;
    for (const t of this.targets ?? []) t.destroy();
    this.size = [w, h];
    this.canvas.width = w;
    this.canvas.height = h;
    this.targets = [];
    const add = (k, format = HDR) => { const t = this.texture([Math.max(1, Math.ceil(w / k)), Math.max(1, Math.ceil(h / k))], format); this.targets.push(t); return t.createView(); };
    Object.assign(this, { scene: add(1), gbuf: add(1, GBUF), motion: add(1), depth: add(1, DEPTH), occlusion: add(2, 'r8unorm'), air: add(2), lit: add(1, this.small), smooth: [add(1), add(1)], tiles: add(16), final: add(1, this.small), bloom: [2, 4, 8, 16, 32, 64].map((k) => add(k, this.small)) });
    this.groups.clear();
    this.fresh = true;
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
  /** The sun's view of things, for shadows. */
  shade(enc, props, men) {
    const p = enc.beginRenderPass({ colorAttachments: [], depthStencilAttachment: { view: this.shadow, depthClearValue: 1, depthLoadOp: 'clear', depthStoreOp: 'store' } });
    for (let k = 0; k < MESHES; k++) {
      if (!props[k]) continue;
      this.bind(p, 'propShadow', k, { 0: 'uniforms', 4: `mesh${k}`, 5: `props${k}` });
      p.draw(this.counts[k], props[k]);
    }
    if (men) {
      this.bind(p, 'manShadow', '', { 0: 'uniforms', 4: 'mesh1', 6: 'men' });
      p.draw(this.counts[1], men * CAPS);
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
    const i = this.tick++ % 16 + 1;
    uni[62] = this.flood;
    uni.set(was, 64);
    uni[67] = fresh ? 0 : dt;
    uni.set([(halton(i, 2) - 0.5) * 2 / this.size[0], (halton(i, 3) - 0.5) * 2 / this.size[1], this.tick % 1024, fresh ? 0 : 1], 80);
    // The shutter stays open for a hundred and fiftieth of a second, whatever the frame rate.
    uni.set([fresh ? 0 : this.blur * (dt ? Math.min(1, 1 / 150 / Math.abs(dt)) : 0.4), this.probe ? 1 : 0, dt, 0], 84);
    this.upload('uniforms', uni, GPUBufferUsage.UNIFORM);
    return fresh;
  }
  draw(game) {
    const n = { props: [] }, fresh = this.aim(game);
    for (let k = 0; k < MESHES; k++) {
      const v = game.read(k);
      n.props[k] = v.length / INST;
      this.upload(`props${k}`, v);
    }
    for (const [name, size] of [['men', MAN], ['decals', DECAL], ['hud', HUD], ['puffs', PUFF]]) {
      const v = game.read(PLANE[name]);
      n[name] = v.length / size;
      if (name === 'men') this.recognise(v, fresh);
      this.upload(name, v);
    }
    const enc = this.device.createCommandEncoder(), clear = (view) => ({ view, loadOp: 'clear', storeOp: 'store' });
    this.shade(enc, n.props, n.men);

    const p = enc.beginRenderPass({
      colorAttachments: [this.scene, this.gbuf, this.motion].map(clear),
      depthStencilAttachment: { view: this.depth, depthClearValue: 0, depthLoadOp: 'clear', depthStoreOp: 'store' },
    });
    for (let k = 0; k < MESHES; k++) {
      if (!n.props[k]) continue;
      this.bind(p, 'early', k, { 0: 'uniforms', 4: `mesh${k}`, 5: `props${k}` });
      p.draw(this.counts[k], n.props[k]);
    }
    for (let k = 0; k < MESHES; k++) {
      if (!n.props[k]) continue;
      this.bind(p, 'prop', k, { 0: 'uniforms', ...this.probe, 4: `mesh${k}`, 5: `props${k}` });
      p.draw(this.counts[k], n.props[k]);
    }
    this.bind(p, 'sky', '', { 0: 'uniforms' });
    p.draw(3);
    if (n.decals) {
      this.bind(p, 'decal', '', { 0: 'uniforms', ...this.probe, 7: 'decals' });
      p.draw(6, n.decals);
    }
    if (n.men) {
      this.bind(p, 'man', '', { 0: 'uniforms', ...this.probe, 4: 'mesh0', 6: 'men', 13: 'past' });
      p.draw(this.counts[0], n.men);
    }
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
    full(this.air, 'air', { 0: 'uniforms', 1: this.shadow, 2: this.compare, 11: this.depth });
    full(this.lit, 'resolve', { 0: 'uniforms', 3: this.linear, 9: this.scene, 10: this.occlusion, 11: this.depth, 14: this.probe[14], 18: this.gbuf, 19: this.motion, 20: this.air }, {
      after: (f) => {
        if (!n.puffs) return;
        this.bind(f, 'puff', '', { 0: 'uniforms', 1: this.shadow, 2: this.compare, 11: this.depth, 12: 'puffs' });
        f.draw(6, n.puffs);
      },
    });
    const even = this.tick % 2, now = this.smooth[even], old = this.smooth[1 - even];
    full(now, 'taa', { 0: 'uniforms', 3: this.linear, 9: this.lit, 10: old, 11: this.depth, 19: this.motion }, { key: even });
    full(this.tiles, 'tile', { 0: 'uniforms', 19: this.motion });
    const m = enc.beginRenderPass({ colorAttachments: [clear(this.final)], depthStencilAttachment: { view: this.depth, depthReadOnly: true } });
    this.bind(m, 'moved', even, { 0: 'uniforms', 3: this.linear, 9: now, 10: this.tiles, 11: this.depth, 19: this.motion });
    m.draw(3);
    this.bind(m, 'rain', '', { 0: 'uniforms' });
    m.draw(6, RAIN);
    m.end();

    const b = this.bloom;
    full(b[0], 'bright', { 3: this.linear, 9: this.final });
    for (let k = 1; k < b.length; k++) full(b[k], 'down', { 3: this.linear, 9: b[k - 1] }, { key: k });
    full(this.iris, 'meter', { 3: this.linear, 9: b[3] }, { keep: !fresh, fade: fresh ? 1 : 0.035 });
    for (let k = b.length - 1; k > 0; k--) full(b[k - 1], 'up', { 3: this.linear, 9: b[k] }, { key: k, keep: true });
    full(this.ctx.getCurrentTexture().createView(), 'post', { 0: 'uniforms', 3: this.linear, 9: this.final, 10: b[0], 20: this.iris }, {
      after: (f) => {
        if (!n.hud) return;
        this.bind(f, 'hud', '', { 0: 'uniforms', 3: this.linear, 8: 'hud', 9: this.sheet });
        f.draw(6, n.hud);
      },
    });
    this.device.queue.submit([enc.finish()]);
  }
}

/** What the player is holding down, in the order the game reads it. */
export const idle = () => ({ ahead: 0, side: 0, sprint: 0, crouch: 0, jump: 0, fire: 0, aim: 0, reload: 0, slap: 0, toss: 0, rain: 0, pick: 3, turn: 0, tilt: 0, pad: 0 });

export class Engine {
  static async boot(canvas, { base = './', seed = Date.now(), maxScale = 2 } = {}) {
    const [game, gpu, font] = await Promise.all([Game.load(`${base}game.wasm`, seed), Renderer.open(canvas, base), letters()]);
    gpu.font(font.levels);
    game.widths(font.widths);
    gpu.meshes(Array.from({ length: MESHES }, (_, k) => game.mesh(k)));
    game.frame([1280, 720, 720, ...Object.values(idle()).slice(0, -1), 0, 0]); // builds the arena, so it can have its picture taken
    gpu.photograph(game);
    return new Engine(canvas, game, gpu, maxScale);
  }
  constructor(canvas, game, gpu, maxScale) {
    Object.assign(this, { canvas, game, gpu, maxScale, quality: 1, paused: false, slow: 0, last: 0 });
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
    const scale = Math.min(devicePixelRatio || 1, this.maxScale) * this.quality, limit = this.device.limits.maxTextureDimension2D;
    this.gpu.resize(Math.min(limit, Math.max(1, Math.round(w * scale))), Math.min(limit, Math.max(1, Math.round(h * scale))));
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
      this.frame(dt, poll(dt));
      after(this.game);
      requestAnimationFrame(step);
    };
    requestAnimationFrame(step);
  }
  stop() { this.stopped = true; }
  /** Drops the resolution when frames keep running late. */
  pace(dt) {
    if (document.hidden || dt > 0.09) return;
    this.slow = dt > 0.021 ? this.slow + 1 : Math.max(0, this.slow - 0.5);
    if (this.slow > 45 && this.quality > 0.4) {
      this.quality *= 0.84;
      this.slow = 0;
    }
  }
}
