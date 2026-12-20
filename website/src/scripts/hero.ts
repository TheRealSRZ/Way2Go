// Hero visual. A flat phone drawn with CSS and a 2D canvas shows at once; where WebGL 2
// works, the 3D phone (phone-scene.ts, with three.js) loads after the page and fades in
// over it. Without WebGL, with Save-Data on, or if anything fails, the flat phone stays.
import { drawScreen, progressAt, SCREEN_H, SCREEN_W } from './app-screen';

const root = document.querySelector<HTMLElement>('[data-hero]');
if (root) init(root);

function init(container: HTMLElement) {
  const motion = window.matchMedia('(prefers-reduced-motion: reduce)');
  const scheme = window.matchMedia('(prefers-color-scheme: dark)');
  const reducedMotion = motion.matches;
  const isDark = () => scheme.matches;
  const hero = container.closest<HTMLElement>('.hero') ?? container;

  // ---- Flat phone ---------------------------------------------------------------------
  const flat = container.querySelector<HTMLCanvasElement>('.phone-flat canvas');
  const flatCtx = flat?.getContext('2d');
  let flatTimer = 0;
  const paintFlat = () => {
    if (!flat || !flatCtx) return;
    const progress = reducedMotion ? 0.64 : progressAt(performance.now() / 1000);
    drawScreen(flatCtx, flat.width, isDark(), progress);
  };
  if (flat && flatCtx) {
    const ratio = Math.min(window.devicePixelRatio || 1, 2);
    flat.width = Math.round(SCREEN_W * ratio * 0.9);
    flat.height = Math.round((flat.width * SCREEN_H) / SCREEN_W);
    paintFlat();
    if (!reducedMotion) {
      let onScreen = true;
      new IntersectionObserver(([e]) => (onScreen = e.isIntersecting)).observe(flat);
      flatTimer = window.setInterval(() => onScreen && !document.hidden && paintFlat(), 120);
    }
    // Tilt toward the pointer.
    if (!reducedMotion) {
      hero.addEventListener('pointermove', (e) => {
        const r = hero.getBoundingClientRect();
        container.style.setProperty('--tilt-x', (((e.clientX - r.left) / r.width) * 2 - 1).toFixed(3));
        container.style.setProperty('--tilt-y', (((e.clientY - r.top) / r.height) * 2 - 1).toFixed(3));
      });
      hero.addEventListener('pointerleave', () => {
        container.style.setProperty('--tilt-x', '0');
        container.style.setProperty('--tilt-y', '0');
      });
    }
  }

  scheme.addEventListener('change', paintFlat);

  // The wordmark on the screen uses Montserrat: repaint once it has loaded.
  document.fonts?.load('700 21px Montserrat').then(paintFlat, () => {});

  // ---- 3D phone -----------------------------------------------------------------------
  const nav = navigator as Navigator & { connection?: { saveData?: boolean } };
  if (nav.connection?.saveData || !hasWebGL2()) return;

  const start = () => {
    import('./phone-scene')
      .then(async ({ mountPhone }) => {
        await document.fonts?.ready;
        const canvas = document.createElement('canvas');
        canvas.className = 'hero-canvas';
        canvas.setAttribute('aria-hidden', 'true');
        container.append(canvas);
        const small = window.matchMedia('(max-width: 720px)').matches;
        const scene = mountPhone(container, canvas, {
          reducedMotion,
          isDark,
          maxPixelRatio: small ? 1.5 : 2,
        });
        scheme.addEventListener('change', () => scene.refresh());
        requestAnimationFrame(() => {
          container.classList.add('is-3d');
          window.clearInterval(flatTimer);
        });
      })
      .catch(() => {
        // Keep the flat phone.
        container.querySelector('.hero-canvas')?.remove();
        container.classList.remove('is-3d');
      });
  };

  // Load after the page has settled, so the 3D work never delays the text, and only once
  // the phone is near the screen (on phones it sits below the headline).
  const idle = (cb: () => void) =>
    'requestIdleCallback' in window ? window.requestIdleCallback(cb, { timeout: 1500 }) : setTimeout(cb, 300);
  const whenNear = () => {
    const io = new IntersectionObserver(
      (entries) => {
        if (entries.some((e) => e.isIntersecting)) {
          io.disconnect();
          idle(start);
        }
      },
      { rootMargin: '300px 0px' },
    );
    io.observe(container);
  };
  if (document.readyState === 'complete') whenNear();
  else window.addEventListener('load', whenNear, { once: true });
}

function hasWebGL2(): boolean {
  try {
    const c = document.createElement('canvas');
    const gl = c.getContext('webgl2', { failIfMajorPerformanceCaveat: true });
    if (!gl) return false;
    gl.getExtension('WEBGL_lose_context')?.loseContext();
    return true;
  } catch {
    return false;
  }
}
