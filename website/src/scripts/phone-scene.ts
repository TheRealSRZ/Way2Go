// The hero's 3D phone: Way2Go's home screen on the front, the W logo raised on the back,
// and a few files circling it. Loaded on demand by hero.ts, only where WebGL 2 works.
import {
  ACESFilmicToneMapping,
  CanvasTexture,
  CatmullRomCurve3,
  CylinderGeometry,
  DirectionalLight,
  ExtrudeGeometry,
  Group,
  LinearMipmapLinearFilter,
  MathUtils,
  Mesh,
  MeshBasicMaterial,
  MeshPhysicalMaterial,
  MeshStandardMaterial,
  PerspectiveCamera,
  PlaneGeometry,
  PMREMGenerator,
  Scene,
  Shape,
  ShapeGeometry,
  SphereGeometry,
  SRGBColorSpace,
  TubeGeometry,
  Vector3,
  WebGLRenderer,
  type BufferGeometry,
} from 'three';
import { RoomEnvironment } from 'three/addons/environments/RoomEnvironment.js';
import { drawScreen, progressAt, SCREEN_H, SCREEN_W } from './app-screen';

export interface SceneOptions {
  reducedMotion: boolean;
  isDark: () => boolean;
  /** Pixel ratio cap: lower on small screens to keep phones cool. */
  maxPixelRatio: number;
}

export interface PhoneScene {
  /** Redraws the screen, for example after the colour scheme changes. */
  refresh(): void;
  dispose(): void;
}

// Phone size in world units, roughly a 72 x 156 x 8 mm phone.
const SCREEN_WIDTH = 0.7;
const SCREEN_HEIGHT = (SCREEN_WIDTH * SCREEN_H) / SCREEN_W;
const BODY_W = SCREEN_WIDTH + 0.05;
const BODY_H = SCREEN_HEIGHT + 0.07;
const BODY_D = 0.09;
const BODY_R = 0.105;
const BEVEL = 0.022;

const MINT = 0x7cf2c9;

function roundedRect(w: number, h: number, r: number): Shape {
  const s = new Shape();
  const x = -w / 2;
  const y = -h / 2;
  s.moveTo(x + r, y);
  s.lineTo(x + w - r, y);
  s.quadraticCurveTo(x + w, y, x + w, y + r);
  s.lineTo(x + w, y + h - r);
  s.quadraticCurveTo(x + w, y + h, x + w - r, y + h);
  s.lineTo(x + r, y + h);
  s.quadraticCurveTo(x, y + h, x, y + h - r);
  s.lineTo(x, y + r);
  s.quadraticCurveTo(x, y, x + r, y);
  return s;
}

/** A flat rounded rectangle whose UVs run 0 to 1 across its bounds. */
function roundedPlane(w: number, h: number, r: number): BufferGeometry {
  const geo = new ShapeGeometry(roundedRect(w, h, r), 12);
  const pos = geo.attributes.position;
  const uv = geo.attributes.uv;
  for (let i = 0; i < pos.count; i++) {
    uv.setXY(i, pos.getX(i) / w + 0.5, pos.getY(i) / h + 0.5);
  }
  return geo;
}

function extruded(w: number, h: number, r: number, depth: number, bevel: number, segments = 6): BufferGeometry {
  const geo = new ExtrudeGeometry(roundedRect(w - bevel * 2, h - bevel * 2, Math.max(0.001, r - bevel)), {
    depth: depth - bevel * 2,
    bevelEnabled: true,
    bevelThickness: bevel,
    bevelSize: bevel,
    bevelSegments: segments,
    curveSegments: 14,
  });
  geo.translate(0, 0, -(depth - bevel * 2) / 2);
  return geo;
}

/** The W of the logo as a rounded tube, sized `width` across, facing -z. */
function logoW(width: number): Group {
  const group = new Group();
  const s = width / 234;
  // The logo's path in its 384-unit artboard; x is flipped because we view it from behind.
  const pts = [
    [75, 112.5],
    [133.5, 273],
    [192, 160.5],
    [250.5, 273],
    [309, 112.5],
  ].map(([x, y]) => new Vector3(-(x - 192) * s, -(y - 192) * s, 0));
  const radius = (43.5 / 2) * s;
  const mint = new MeshPhysicalMaterial({
    color: MINT,
    emissive: MINT,
    emissiveIntensity: 0.18,
    roughness: 0.3,
    metalness: 0.1,
    clearcoat: 0.6,
    clearcoatRoughness: 0.2,
    envMapIntensity: 0.55,
  });
  for (let i = 0; i < pts.length - 1; i++) {
    const curve = new CatmullRomCurve3([pts[i], pts[i + 1]]);
    group.add(new Mesh(new TubeGeometry(curve, 1, radius, 20, false), mint));
  }
  const joint = new SphereGeometry(radius, 24, 16);
  pts.forEach((p) => {
    const m = new Mesh(joint, mint);
    m.position.copy(p);
    group.add(m);
  });
  const white = new MeshPhysicalMaterial({ color: 0xffffff, roughness: 0.25, clearcoat: 0.6, envMapIntensity: 0.7 });
  const dot = new SphereGeometry(27 * s, 24, 16);
  for (const p of [pts[0], pts[4]]) {
    const m = new Mesh(dot, white);
    m.position.copy(p);
    m.position.z -= radius * 0.5;
    group.add(m);
  }
  // Raised, not round: flatten it against the back.
  group.scale.z = 0.45;
  return group;
}

/** A small file card with a folded corner and its type written on it. */
function fileTexture(label: string, color: string): CanvasTexture {
  const c = document.createElement('canvas');
  c.width = 160;
  c.height = 200;
  const ctx = c.getContext('2d')!;
  const fold = 44;
  ctx.fillStyle = '#f3f7f5';
  ctx.beginPath();
  ctx.moveTo(14, 8);
  ctx.lineTo(146 - fold, 8);
  ctx.lineTo(146, 8 + fold);
  ctx.lineTo(146, 186);
  ctx.quadraticCurveTo(146, 192, 140, 192);
  ctx.lineTo(20, 192);
  ctx.quadraticCurveTo(14, 192, 14, 186);
  ctx.closePath();
  ctx.fill();
  ctx.fillStyle = '#cfe0da';
  ctx.beginPath();
  ctx.moveTo(146 - fold, 8);
  ctx.lineTo(146 - fold, 8 + fold);
  ctx.lineTo(146, 8 + fold);
  ctx.closePath();
  ctx.fill();
  ctx.fillStyle = color;
  ctx.beginPath();
  ctx.roundRect(30, 120, 100, 44, 10);
  ctx.fill();
  ctx.fillStyle = '#ffffff';
  ctx.font = '700 26px Montserrat, system-ui, sans-serif';
  ctx.textAlign = 'center';
  ctx.fillText(label, 80, 152);
  ctx.fillStyle = '#b5c7c2';
  for (const [y, w] of [
    [54, 70],
    [74, 96],
    [94, 82],
  ]) {
    ctx.fillRect(30, y, w, 8);
  }
  const tex = new CanvasTexture(c);
  tex.colorSpace = SRGBColorSpace;
  tex.anisotropy = 4;
  return tex;
}

function shadowTexture(): CanvasTexture {
  const c = document.createElement('canvas');
  c.width = c.height = 128;
  const ctx = c.getContext('2d')!;
  const g = ctx.createRadialGradient(64, 64, 0, 64, 64, 64);
  g.addColorStop(0, 'rgba(0,0,0,0.55)');
  g.addColorStop(0.5, 'rgba(0,0,0,0.22)');
  g.addColorStop(1, 'rgba(0,0,0,0)');
  ctx.fillStyle = g;
  ctx.fillRect(0, 0, 128, 128);
  return new CanvasTexture(c);
}

const easeOutCubic = (t: number) => 1 - Math.pow(1 - t, 3);

export function mountPhone(container: HTMLElement, canvas: HTMLCanvasElement, opts: SceneOptions): PhoneScene {
  const renderer = new WebGLRenderer({ canvas, antialias: true, alpha: true, powerPreference: 'low-power' });
  renderer.setPixelRatio(Math.min(window.devicePixelRatio || 1, opts.maxPixelRatio));
  renderer.outputColorSpace = SRGBColorSpace;
  renderer.toneMapping = ACESFilmicToneMapping;
  renderer.toneMappingExposure = 1.05;

  const scene = new Scene();
  const pmrem = new PMREMGenerator(renderer);
  const envTarget = pmrem.fromScene(new RoomEnvironment(), 0.04);
  scene.environment = envTarget.texture;
  scene.environmentIntensity = 0.85;
  pmrem.dispose();

  const camera = new PerspectiveCamera(28, 1, 0.1, 50);
  camera.position.set(0, 0.05, 4.6);

  // A mint rim light from behind, and a soft key from the upper left.
  const rim = new DirectionalLight(MINT, 2.4);
  rim.position.set(2.5, 1.5, -3);
  const key = new DirectionalLight(0xffffff, 0.9);
  key.position.set(-2, 3, 4);
  scene.add(rim, key);

  const rig = new Group(); // floats and follows the pointer
  const phone = new Group(); // spins
  rig.add(phone);
  scene.add(rig);

  // Body: frosted teal back, polished teal frame.
  const back = new MeshPhysicalMaterial({
    // A shade under the brand teal: the lights lift it back to brand teal (#0b4f4a) on screen.
    color: 0x063a36,
    roughness: 0.5,
    metalness: 0,
    specularIntensity: 0.35,
    envMapIntensity: 0.6,
  });
  const frame = new MeshStandardMaterial({ color: 0x14625b, roughness: 0.22, metalness: 0.85 });
  phone.add(new Mesh(extruded(BODY_W, BODY_H, BODY_R, BODY_D, BEVEL), [back, frame]));

  // Front glass: black bezel, then the screen, which glows and also reflects the room.
  const bezel = new Mesh(
    roundedPlane(BODY_W - 0.012, BODY_H - 0.012, BODY_R - 0.006),
    new MeshStandardMaterial({ color: 0x030606, roughness: 0.08, metalness: 0 }),
  );
  bezel.position.z = BODY_D / 2 + 0.0008;
  phone.add(bezel);

  const screenCanvas = document.createElement('canvas');
  const texWidth = Math.min(900, Math.round(SCREEN_W * 2.5 * Math.min(1, opts.maxPixelRatio / 2)));
  screenCanvas.width = texWidth;
  screenCanvas.height = Math.round((texWidth * SCREEN_H) / SCREEN_W);
  const screenCtx = screenCanvas.getContext('2d')!;
  const screenTex = new CanvasTexture(screenCanvas);
  screenTex.colorSpace = SRGBColorSpace;
  screenTex.anisotropy = renderer.capabilities.getMaxAnisotropy();
  screenTex.minFilter = LinearMipmapLinearFilter;
  const screen = new Mesh(
    roundedPlane(SCREEN_WIDTH, SCREEN_HEIGHT, 0.075),
    new MeshPhysicalMaterial({
      color: 0x000000,
      emissive: 0xffffff,
      emissiveMap: screenTex,
      emissiveIntensity: 1,
      roughness: 0.05,
      metalness: 0,
      specularIntensity: 0.5,
      // The screen's own light is already in display colours.
      toneMapped: false,
    }),
  );
  screen.position.z = BODY_D / 2 + 0.0016;
  phone.add(screen);

  // Side keys.
  const keyMat = frame;
  const keyGeo = (len: number) => extruded(0.018, len, 0.008, 0.03, 0.006, 3);
  const power = new Mesh(keyGeo(0.13), keyMat);
  power.position.set(BODY_W / 2 + 0.003, 0.3, 0);
  const volume = new Mesh(keyGeo(0.24), keyMat);
  volume.position.set(BODY_W / 2 + 0.003, 0.05, 0);
  phone.add(power, volume);

  // Back: camera island and the raised W.
  const island = new Mesh(
    extruded(0.3, 0.13, 0.06, 0.03, 0.01, 4),
    new MeshPhysicalMaterial({ color: 0x08302d, roughness: 0.15, metalness: 0.4, clearcoat: 1 }),
  );
  island.position.set(0.12, BODY_H / 2 - 0.13, -BODY_D / 2 - 0.006);
  phone.add(island);
  const lensGeo = new CylinderGeometry(0.036, 0.036, 0.012, 32);
  lensGeo.rotateX(Math.PI / 2);
  const lensMat = new MeshPhysicalMaterial({ color: 0x050505, roughness: 0.05, metalness: 0.2, clearcoat: 1 });
  for (const x of [0.2, 0.1]) {
    const lens = new Mesh(lensGeo, lensMat);
    lens.position.set(x, BODY_H / 2 - 0.13, -BODY_D / 2 - 0.024);
    phone.add(lens);
  }
  const w = logoW(0.36);
  w.position.set(0, -0.05, -BODY_D / 2 - 0.004);
  phone.add(w);

  // Files circling the phone, like transfers on their way.
  const files = [
    { label: 'PDF', color: '#0b4f4a', radius: 0.68, speed: 0.32, phase: 0.9, y: 0.5, tilt: 0.25 },
    { label: 'JPG', color: '#12a383', radius: 0.74, speed: 0.32, phase: 3.0, y: -0.15, tilt: -0.2 },
    { label: 'MP4', color: '#0b4f4a', radius: 0.7, speed: 0.32, phase: 5.1, y: -0.6, tilt: 0.15 },
  ].map((f) => {
    const mesh = new Mesh(
      new PlaneGeometry(0.2, 0.25),
      new MeshBasicMaterial({ map: fileTexture(f.label, f.color), transparent: true, toneMapped: false }),
    );
    rig.add(mesh);
    return { ...f, mesh };
  });

  const shadow = new Mesh(
    new PlaneGeometry(1.4, 0.5),
    new MeshBasicMaterial({ map: shadowTexture(), transparent: true, depthWrite: false, opacity: 0.8 }),
  );
  shadow.rotation.x = -Math.PI / 2;
  shadow.position.y = -BODY_H / 2 - 0.16;
  scene.add(shadow);

  // ---- Interaction -------------------------------------------------------------------
  const pointer = { x: 0, y: 0 }; // -1..1 across the hero
  const tilt = { x: 0, y: 0 };
  let spin = opts.reducedMotion ? 0 : -Math.PI; // intro: start on the back, turn to the front
  let spinVelocity = 0;
  let dragging = false;
  let lastDragX = 0;
  let lastInput = -Infinity;
  // -1: the intro waits for the second frame, so shader compiling on the first can't
  // eat into it. -2: no intro (over, cut short by a drag, or reduced motion).
  let introStart = opts.reducedMotion ? -2 : -1;
  let frames = 0;

  const hero = container.closest('.hero') ?? container;
  const onPointerMove = (e: PointerEvent) => {
    // Tilting with the pointer is parallax, so reduced motion leaves it out.
    const r = hero.getBoundingClientRect();
    if (!opts.reducedMotion) pointer.x = MathUtils.clamp(((e.clientX - r.left) / r.width) * 2 - 1, -1, 1);
    if (!opts.reducedMotion) pointer.y = MathUtils.clamp(((e.clientY - r.top) / r.height) * 2 - 1, -1, 1);
    if (dragging) {
      const dx = e.clientX - lastDragX;
      lastDragX = e.clientX;
      spin += dx * 0.012;
      spinVelocity = dx * 0.012;
      lastInput = performance.now();
    }
    wake();
  };
  const onPointerDown = (e: PointerEvent) => {
    dragging = true;
    introStart = -2; // a drag ends the intro
    lastDragX = e.clientX;
    spinVelocity = 0;
    canvas.setPointerCapture(e.pointerId);
    container.classList.add('is-dragging');
    wake();
  };
  const onPointerUp = (e: PointerEvent) => {
    dragging = false;
    lastInput = performance.now();
    if (canvas.hasPointerCapture(e.pointerId)) canvas.releasePointerCapture(e.pointerId);
    container.classList.remove('is-dragging');
    if (opts.reducedMotion) spinVelocity = 0;
  };
  const onLeave = () => {
    pointer.x = 0;
    pointer.y = 0;
  };
  hero.addEventListener('pointermove', onPointerMove as EventListener);
  hero.addEventListener('pointerleave', onLeave);
  canvas.addEventListener('pointerdown', onPointerDown);
  canvas.addEventListener('pointerup', onPointerUp);
  canvas.addEventListener('pointercancel', onPointerUp);

  // ---- Screen texture ---------------------------------------------------------------
  let shownPercent = -1;
  const paintScreen = (seconds: number, force = false) => {
    const progress = opts.reducedMotion ? 0.64 : progressAt(seconds);
    const percent = Math.round(progress * 100);
    if (!force && percent === shownPercent) return;
    shownPercent = percent;
    drawScreen(screenCtx, screenCanvas.width, opts.isDark(), progress);
    screenTex.needsUpdate = true;
  };
  paintScreen(0, true);

  // ---- Size ---------------------------------------------------------------------------
  const resize = () => {
    const { width, height } = container.getBoundingClientRect();
    if (!width || !height) return;
    renderer.setSize(width, height, false);
    camera.aspect = width / height;
    // Keep the whole phone and its orbit in view on narrow, tall boxes.
    const fitW = 1.9 / camera.aspect;
    const fitH = 1.95;
    const fit = Math.max(fitW, fitH);
    camera.position.z = fit / (2 * Math.tan(MathUtils.degToRad(camera.fov / 2)));
    camera.updateProjectionMatrix();
    wake();
  };
  const ro = new ResizeObserver(resize);
  ro.observe(container);

  // ---- Loop ---------------------------------------------------------------------------
  let visible = true;
  let frame_ = 0;
  let last = performance.now();
  const start = last;

  const render = (now: number) => {
    frame_ = 0;
    const dt = Math.min(0.05, (now - last) / 1000);
    last = now;
    const t = (now - start) / 1000;
    const still = opts.reducedMotion;

    if (introStart === -1 && frames++ > 0) introStart = now;
    if (introStart >= 0) {
      const k = Math.min(1, (now - introStart) / 1800);
      spin = -Math.PI * (1 - easeOutCubic(k));
      if (k >= 1) introStart = -2;
    } else if (!dragging && introStart === -2) {
      // Inertia, then settle back to the nearest front-facing turn.
      spin += spinVelocity;
      spinVelocity *= still ? 0 : Math.pow(0.04, dt);
      if (!still && Math.abs(spinVelocity) < 0.002 && now - lastInput > 1200) {
        const target = Math.round(spin / (Math.PI * 2)) * Math.PI * 2;
        spin += (target - spin) * (1 - Math.pow(0.02, dt));
      }
    }

    tilt.x += (pointer.y * 0.18 - tilt.x) * (1 - Math.pow(0.002, dt));
    tilt.y += (pointer.x * 0.35 - tilt.y) * (1 - Math.pow(0.002, dt));
    const sway = still ? 0 : Math.sin(t * 0.55) * 0.16;
    phone.rotation.y = -0.38 + sway + tilt.y + spin;
    phone.rotation.x = 0.06 + tilt.x;
    phone.rotation.z = still ? 0.04 : 0.04 + Math.sin(t * 0.4) * 0.02;
    rig.position.y = still ? 0 : Math.sin(t * 0.9) * 0.035;
    shadow.scale.setScalar(1 - rig.position.y * 0.8);

    for (const f of files) {
      const a = (still ? 0 : t * f.speed) + f.phase;
      f.mesh.position.set(Math.cos(a) * f.radius, f.y + Math.sin(a * 2) * 0.04, Math.sin(a) * f.radius * 0.7);
      f.mesh.rotation.set(0, -a * 0.5 + 0.4, f.tilt);
      // Fade files as they pass behind the phone.
      const m = f.mesh.material as MeshBasicMaterial;
      m.opacity = MathUtils.clamp(0.8 + Math.sin(a) * 0.4, 0.4, 1);
    }

    paintScreen(t);
    renderer.render(scene, camera);

    const settling = !still && Math.abs(spin - Math.round(spin / (Math.PI * 2)) * Math.PI * 2) > 0.001;
    const moving = !still || dragging || introStart !== -2 || Math.abs(spinVelocity) > 0.0005 || settling ||
      Math.abs(pointer.y * 0.18 - tilt.x) > 0.001 || Math.abs(pointer.x * 0.35 - tilt.y) > 0.001;
    if (visible && !document.hidden && moving) frame_ = requestAnimationFrame(render);
  };

  function wake() {
    if (!frame_ && visible && !document.hidden) {
      last = performance.now();
      frame_ = requestAnimationFrame(render);
    }
  }

  const io = new IntersectionObserver(([entry]) => {
    visible = entry.isIntersecting;
    if (visible) wake();
  });
  io.observe(container);
  const onVisibility = () => wake();
  document.addEventListener('visibilitychange', onVisibility);

  resize();
  // Draw one frame now, so the canvas is ready before it fades in.
  render(performance.now());

  return {
    refresh() {
      paintScreen((performance.now() - start) / 1000, true);
      wake();
      if (opts.reducedMotion) render(performance.now());
    },
    dispose() {
      cancelAnimationFrame(frame_);
      ro.disconnect();
      io.disconnect();
      document.removeEventListener('visibilitychange', onVisibility);
      hero.removeEventListener('pointermove', onPointerMove as EventListener);
      hero.removeEventListener('pointerleave', onLeave);
      scene.traverse((o) => {
        if (o instanceof Mesh) {
          o.geometry.dispose();
          const mats = Array.isArray(o.material) ? o.material : [o.material];
          mats.forEach((m) => {
            (m as MeshBasicMaterial).map?.dispose();
            m.dispose();
          });
        }
      });
      screenTex.dispose();
      envTarget.dispose();
      renderer.dispose();
    },
  };
}
