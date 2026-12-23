// The browser's half of Blood of Duty. The game itself (rules, bots, geometry, HUD, sound) is
// Blood, compiled to game.wasm. This file only uploads what the game hands over and draws it.

const PLANE = { men: 6, decals: 7, hud: 8, uniforms: 9, cues: 10, scratch: 11, puffs: 12 };
const MESHES = 6, INST = 24, MAN = 200, CAPS = 20, DECAL = 12, HUD = 12, PUFF = 12, RAIN = 3200;
const INPUTS = 19, SOUNDS = 24, AMBIENCE = 23;
/** The letters the display uses, in the order the game numbers them. */
const LETTERS = "ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.,:!?-+/%'()";
const SHADOW = 3072, SAMPLES = 4, HDR = 'rgba16float', DEPTH = 'depth32float';

/** The compiled game: a handle, and typed-array views of the planes it fills. */
class Game {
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

/** Owns the GPU: pipelines, buffers that grow on demand, and the frame graph. */
class Renderer {
  static async open(canvas, shaderUrl) {
    if (!navigator.gpu) throw new Error('This browser does not support WebGPU');
    const adapter = await navigator.gpu.requestAdapter({ powerPreference: 'high-performance' });
    if (!adapter) throw new Error('No WebGPU graphics adapter is available');
    const device = await adapter.requestDevice();
    const code = await (await fetch(shaderUrl)).text();
    const r = new Renderer(canvas, device);
    await r.build(code);
    return r;
  }
  constructor(canvas, device) {
    this.canvas = canvas;
    this.device = device;
    this.ctx = canvas.getContext('webgpu');
    this.format = navigator.gpu.getPreferredCanvasFormat();
    this.ctx.configure({ device, format: this.format, alphaMode: 'opaque' });
    this.buffers = new Map();
    this.groups = new Map();
    this.size = [0, 0];
    this.flood = 0; // how far blood has run down the screen, for the menus
  }
  async build(code) {
    const d = this.device, module = d.createShaderModule({ code });
    const bad = (await module.getCompilationInfo()).messages.filter((m) => m.type === 'error');
    if (bad.length) throw new Error(bad.map((m) => `shader line ${m.lineNum}: ${m.message}`).join('\n'));
    const over = {
      color: { srcFactor: 'src-alpha', dstFactor: 'one-minus-src-alpha' },
      alpha: { srcFactor: 'one', dstFactor: 'one-minus-src-alpha' },
    };
    const colour = { srcFactor: 'src-alpha', dstFactor: 'one-minus-src-alpha' };
    // The scene's alpha is dryness: wet decals pull it down, bodies push it up, mist leaves it be.
    const wets = { color: colour, alpha: { srcFactor: 'zero', dstFactor: 'one-minus-src-alpha' } };
    const airy = { color: colour, alpha: { srcFactor: 'zero', dstFactor: 'one' } };
    const solid = { color: { srcFactor: 'one', dstFactor: 'zero' }, alpha: { srcFactor: 'one', dstFactor: 'one' } };
    const make = (vs, fs, o = {}) => d.createRenderPipelineAsync({
      layout: 'auto',
      vertex: { module, entryPoint: vs },
      fragment: fs ? { module, entryPoint: fs, targets: [{ format: o.format ?? HDR, blend: o.blend }] } : undefined,
      primitive: { topology: 'triangle-list', cullMode: o.cull ?? 'none' },
      depthStencil: o.depth && { format: DEPTH, depthWriteEnabled: o.write ?? true, depthCompare: o.depth, depthBias: o.bias ?? 0, depthBiasSlopeScale: o.bias ? 1.5 : 0 },
      multisample: { count: o.samples ?? 1, alphaToCoverageEnabled: !!o.a2c },
    });
    const main = { depth: 'greater', samples: SAMPLES };
    const names = ['propShadow', 'manShadow', 'sky', 'prop', 'man', 'decal', 'bright', 'blurx', 'blury', 'post', 'hud', 'puff', 'rain', 'ao', 'resolve'];
    const made = await Promise.all([
      make('prop_shadow', null, { depth: 'less', bias: 1 }),
      make('man_shadow', null, { depth: 'less', bias: 1 }),
      make('full_vs', 'sky_fs', { depth: 'always', write: false, samples: SAMPLES }),
      make('prop_vs', 'prop_fs', main),
      make('man_vs', 'man_fs', { ...main, cull: 'front', a2c: true, blend: solid }),
      make('decal_vs', 'decal_fs', { ...main, write: false, blend: wets }),
      make('full_vs', 'bright_fs'),
      make('full_vs', 'blurx_fs'),
      make('full_vs', 'blury_fs'),
      make('full_vs', 'post_fs', { format: this.format }),
      make('hud_vs', 'hud_fs', { format: this.format, blend: over }),
      make('puff_vs', 'puff_fs', { ...main, write: false, blend: airy }),
      make('rain_vs', 'rain_fs', { ...main, write: false, blend: airy }),
      make('full_vs', 'ao_fs', { format: 'r8unorm' }),
      make('full_vs', 'resolve_fs'),
    ]);
    this.pipe = Object.fromEntries(names.map((n, i) => [n, made[i]]));
    this.linear = d.createSampler({ magFilter: 'linear', minFilter: 'linear', mipmapFilter: 'linear' });
    this.compare = d.createSampler({ magFilter: 'linear', minFilter: 'linear', compare: 'less-equal' });
    this.shadow = this.texture([SHADOW, SHADOW], DEPTH);
    this.upload('uniforms', new Float32Array(64), GPUBufferUsage.UNIFORM);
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
  texture([w, h], format, sampleCount = 1) {
    return this.device.createTexture({ size: [w, h], format, sampleCount, usage: GPUTextureUsage.RENDER_ATTACHMENT | GPUTextureUsage.TEXTURE_BINDING });
  }
  resize(w, h) {
    if (w === this.size[0] && h === this.size[1]) return;
    for (const t of this.targets ?? []) t.destroy();
    this.size = [w, h];
    this.canvas.width = w;
    this.canvas.height = h;
    const q = [Math.max(1, w >> 2), Math.max(1, h >> 2)], half = [Math.max(1, w >> 1), Math.max(1, h >> 1)];
    this.targets = [this.texture([w, h], HDR, SAMPLES), this.texture([w, h], DEPTH, SAMPLES), this.texture([w, h], HDR), this.texture(q, HDR), this.texture(q, HDR), this.texture(half, 'r8unorm'), this.texture([w, h], HDR)];
    [this.colour, this.depth, this.scene, this.glowA, this.glowB, this.shade, this.lit] = this.targets.map((t) => t.createView());
    this.groups.clear();
  }
  /** Writes `data` to the named buffer, making a bigger one if it no longer fits. */
  upload(name, data, usage = GPUBufferUsage.STORAGE) {
    let b = this.buffers.get(name);
    if (!b || b.size < data.byteLength) {
      b?.destroy();
      b = this.device.createBuffer({ size: Math.max(256, usage === GPUBufferUsage.UNIFORM ? data.byteLength : Math.ceil(data.byteLength * 1.5 / 16) * 16), usage: usage | GPUBufferUsage.COPY_DST });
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
  draw(game) {
    const n = { props: [] };
    for (let k = 0; k < MESHES; k++) {
      const v = game.read(k);
      n.props[k] = v.length / INST;
      this.upload(`props${k}`, v);
    }
    for (const [name, size] of [['men', MAN], ['decals', DECAL], ['hud', HUD], ['puffs', PUFF]]) {
      const v = game.read(PLANE[name]);
      n[name] = v.length / size;
      this.upload(name, v);
    }
    const uni = game.read(PLANE.uniforms);
    uni[62] = this.flood;
    this.upload('uniforms', uni, GPUBufferUsage.UNIFORM);

    const enc = this.device.createCommandEncoder();
    const shade = { 1: this.shadowView ??= this.shadow.createView(), 2: this.compare };
    const sh = enc.beginRenderPass({ colorAttachments: [], depthStencilAttachment: { view: this.shadowView, depthClearValue: 1, depthLoadOp: 'clear', depthStoreOp: 'store' } });
    for (let k = 0; k < MESHES; k++) {
      if (!n.props[k]) continue;
      this.bind(sh, 'propShadow', k, { 0: 'uniforms', 4: `mesh${k}`, 5: `props${k}` });
      sh.draw(this.counts[k], n.props[k]);
    }
    if (n.men) {
      this.bind(sh, 'manShadow', '', { 0: 'uniforms', 4: 'mesh1', 6: 'men' });
      sh.draw(this.counts[1], n.men * CAPS);
    }
    sh.end();

    const p = enc.beginRenderPass({
      colorAttachments: [{ view: this.colour, resolveTarget: this.scene, loadOp: 'clear', storeOp: 'discard' }],
      depthStencilAttachment: { view: this.depth, depthClearValue: 0, depthLoadOp: 'clear', depthStoreOp: 'store' },
    });
    this.bind(p, 'sky', '', { 0: 'uniforms' });
    p.draw(3);
    for (let k = 0; k < MESHES; k++) {
      if (!n.props[k]) continue;
      this.bind(p, 'prop', k, { 0: 'uniforms', ...shade, 4: `mesh${k}`, 5: `props${k}` });
      p.draw(this.counts[k], n.props[k]);
    }
    if (n.decals) {
      this.bind(p, 'decal', '', { 0: 'uniforms', ...shade, 7: 'decals' });
      p.draw(6, n.decals);
    }
    if (n.men) {
      this.bind(p, 'man', '', { 0: 'uniforms', ...shade, 4: 'mesh0', 6: 'men' });
      p.draw(this.counts[0], n.men);
    }
    if (n.puffs) {
      this.bind(p, 'puff', '', { 0: 'uniforms', ...shade, 12: 'puffs' });
      p.draw(6, n.puffs);
    }
    this.bind(p, 'rain', '', { 0: 'uniforms' });
    p.draw(6, RAIN);
    p.end();

    const full = (view, pipe, slots, after) => {
      const f = enc.beginRenderPass({ colorAttachments: [{ view, loadOp: 'clear', storeOp: 'store' }] });
      this.bind(f, pipe, '', slots);
      f.draw(3);
      after?.(f);
      f.end();
    };
    full(this.shade, 'ao', { 0: 'uniforms', 11: this.depth });
    full(this.lit, 'resolve', { 0: 'uniforms', 3: this.linear, 9: this.scene, 10: this.shade, 11: this.depth });
    full(this.glowA, 'bright', { 3: this.linear, 9: this.lit });
    full(this.glowB, 'blurx', { 3: this.linear, 9: this.glowA });
    full(this.glowA, 'blury', { 3: this.linear, 9: this.glowB });
    full(this.ctx.getCurrentTexture().createView(), 'post', { 0: 'uniforms', 3: this.linear, 9: this.lit, 10: this.glowA }, (f) => {
      if (!n.hud) return;
      this.bind(f, 'hud', '', { 0: 'uniforms', 3: this.linear, 8: 'hud', 9: this.sheet });
      f.draw(6, n.hud);
    });
    this.device.queue.submit([enc.finish()]);
  }
}

/** What the player is holding down, in the order the game reads it. */
export const idle = () => ({ ahead: 0, side: 0, sprint: 0, crouch: 0, jump: 0, fire: 0, aim: 0, reload: 0, slap: 0, toss: 0, rain: 0, pick: 3, turn: 0, tilt: 0, pad: 0 });

export class Engine {
  static async boot(canvas, { base = './', seed = Date.now(), maxScale = 2 } = {}) {
    const [game, gpu, font] = await Promise.all([Game.load(`${base}game.wasm`, seed), Renderer.open(canvas, `${base}shaders.wgsl`), letters()]);
    gpu.font(font.levels);
    game.widths(font.widths);
    gpu.meshes(Array.from({ length: MESHES }, (_, k) => game.mesh(k)));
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
  frame(dt, input = idle()) {
    const w = Math.max(1, this.canvas.clientWidth), h = Math.max(1, this.canvas.clientHeight);
    const scale = Math.min(devicePixelRatio || 1, this.maxScale) * this.quality, limit = this.device.limits.maxTextureDimension2D;
    this.gpu.resize(Math.min(limit, Math.max(1, Math.round(w * scale))), Math.min(limit, Math.max(1, Math.round(h * scale))));
    // The HUD is laid out on a canvas at least 720 points tall, so it shrinks on small windows.
    const pts = Math.max(1, 720 / h, 1080 / w), i = input;
    this.game.frame([w * pts, h * pts, this.gpu.size[1], i.ahead, i.side, i.sprint, i.crouch, i.jump, i.fire, i.aim, i.reload, i.slap, i.toss, i.rain, i.pick, i.turn, i.tilt, this.paused ? 0 : dt, i.pad]);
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
