// Paints Way2Go's home screen (app/lib/src/screens/home_screen.dart) onto a 2D canvas.
// The hero uses it twice: as the texture of the 3D phone, and on the flat CSS phone that
// shows first and stays when WebGL is missing. Sizes are in Android dp on a 360 x 780 screen.
import { icons, type IconName } from './icons';

export const SCREEN_W = 360;
export const SCREEN_H = 780;

interface Palette {
  bg: string;
  card: string;
  cardHigh: string;
  outline: string;
  text: string;
  muted: string;
  primary: string;
  logoTile: string;
  logoStroke: string;
  two: string;
}

// Material 3 colours from the app's theme (brand.dart), seeded with Way2Go teal.
const dark: Palette = {
  bg: '#0e1514',
  card: '#161d1c',
  cardHigh: '#1f2b29',
  outline: '#3f4947',
  text: '#dde4e2',
  muted: '#bec9c6',
  primary: '#7cf2c9',
  logoTile: '#7cf2c9',
  logoStroke: '#0b4f4a',
  two: '#7cf2c9',
};

const light: Palette = {
  bg: '#f3f7f5',
  card: '#ffffff',
  cardHigh: '#dcefe8',
  outline: '#bfc9c6',
  text: '#0a1f1e',
  muted: '#3c5553',
  primary: '#0b4f4a',
  logoTile: '#0b4f4a',
  logoStroke: '#7cf2c9',
  two: '#12a383',
};

const BODY = 'Roboto, "Segoe UI", system-ui, -apple-system, sans-serif';
const DISPLAY = 'Montserrat, ' + BODY;
const MONO = '"Roboto Mono", ui-monospace, "Cascadia Mono", Consolas, monospace';

const paths = new Map<IconName, Path2D>();
function icon(ctx: CanvasRenderingContext2D, name: IconName, x: number, y: number, size: number, color: string) {
  let path = paths.get(name);
  if (!path) {
    path = new Path2D(icons[name]);
    paths.set(name, path);
  }
  ctx.save();
  ctx.translate(x, y);
  ctx.scale(size / 24, size / 24);
  ctx.fillStyle = color;
  ctx.fill(path);
  ctx.restore();
}

function roundRect(ctx: CanvasRenderingContext2D, x: number, y: number, w: number, h: number, r: number) {
  ctx.beginPath();
  ctx.roundRect(x, y, w, h, r);
}

function text(
  ctx: CanvasRenderingContext2D,
  value: string,
  x: number,
  y: number,
  font: string,
  color: string,
  align: CanvasTextAlign = 'left',
) {
  ctx.font = font;
  ctx.fillStyle = color;
  ctx.textAlign = align;
  ctx.fillText(value, x, y);
}

function logo(ctx: CanvasRenderingContext2D, x: number, y: number, size: number, p: Palette) {
  const s = size / 384;
  ctx.save();
  ctx.translate(x, y);
  ctx.scale(s, s);
  roundRect(ctx, 0, 0, 384, 384, 84);
  ctx.fillStyle = p.logoTile;
  ctx.fill();
  ctx.beginPath();
  ctx.moveTo(75, 112.5);
  ctx.lineTo(133.5, 273);
  ctx.lineTo(192, 160.5);
  ctx.lineTo(250.5, 273);
  ctx.lineTo(309, 112.5);
  ctx.strokeStyle = p.logoStroke;
  ctx.lineWidth = 43.5;
  ctx.lineCap = 'round';
  ctx.lineJoin = 'round';
  ctx.stroke();
  ctx.fillStyle = '#ffffff';
  for (const cx of [75, 309]) {
    ctx.beginPath();
    ctx.arc(cx, 112.5, 27, 0, Math.PI * 2);
    ctx.fill();
  }
  ctx.restore();
}

const devices: { icon: IconName; name: string; ip: string; fp: string }[] = [
  { icon: 'computer', name: 'Studio PC', ip: '192.168.1.20', fp: '3F9A 1C07' },
  { icon: 'laptop', name: 'Work laptop', ip: '192.168.1.34', fp: 'B21E 7D40' },
  { icon: 'phone_android', name: 'Pixel tablet', ip: '192.168.1.41', fp: '58C3 E90A' },
];

/** Upload progress shown in the banner, looping every few seconds. */
export function progressAt(seconds: number): number {
  const cycle = 7;
  const t = (seconds % cycle) / cycle;
  return Math.min(1, t / 0.8);
}

/**
 * Paints the screen at `progress` (0 to 1) into a canvas of any size with the
 * 360 x 780 aspect ratio.
 */
export function drawScreen(ctx: CanvasRenderingContext2D, width: number, isDark: boolean, progress: number) {
  const p = isDark ? dark : light;
  const k = width / SCREEN_W;
  ctx.save();
  ctx.setTransform(k, 0, 0, k, 0, 0);
  ctx.textBaseline = 'alphabetic';

  ctx.fillStyle = p.bg;
  ctx.fillRect(0, 0, SCREEN_W, SCREEN_H);

  // Status bar, with the front camera's punch hole.
  ctx.fillStyle = '#000000';
  ctx.beginPath();
  ctx.arc(180, 20, 6.5, 0, Math.PI * 2);
  ctx.fill();
  text(ctx, '10:24', 22, 26, `500 14px ${BODY}`, p.text);
  icon(ctx, 'wifi', 274, 12, 17, p.text);
  icon(ctx, 'signal_cellular_4_bar', 293, 12, 17, p.text);
  icon(ctx, 'battery_full', 311, 12, 18, p.text);
  text(ctx, '84', 342, 26, `500 12px ${BODY}`, p.text, 'right');

  // App bar: logo, wordmark, then the four actions.
  logo(ctx, 16, 54, 28, p);
  text(ctx, 'Way', 54, 76, `700 21px ${DISPLAY}`, p.text);
  const wayW = ctx.measureText('Way').width;
  text(ctx, '2', 54 + wayW, 76, `700 21px ${DISPLAY}`, p.two);
  const twoW = ctx.measureText('2').width;
  text(ctx, 'Go', 54 + wayW + twoW, 76, `700 21px ${DISPLAY}`, p.text);
  const actions: IconName[] = ['qr_code_2', 'refresh', 'history', 'settings'];
  actions.forEach((name, i) => icon(ctx, name, 196 + i * 40, 56, 24, p.muted));

  let y = 108;

  // Banner for the transfer that is running.
  roundRect(ctx, 16, y, 328, 64, 12);
  ctx.fillStyle = p.cardHigh;
  ctx.fill();
  icon(ctx, 'upload', 32, y + 20, 24, p.muted);
  text(ctx, `Sending to Studio PC · ${Math.round(progress * 100)}%`, 72, y + 37, `400 15px ${BODY}`, p.text);
  icon(ctx, 'chevron_right', 312, y + 20, 24, p.muted);
  // A thin bar along the banner's foot, so the motion reads at a glance.
  ctx.save();
  roundRect(ctx, 16, y, 328, 64, 12);
  ctx.clip();
  ctx.fillStyle = p.outline;
  ctx.fillRect(16, y + 61, 328, 3);
  ctx.fillStyle = p.primary;
  ctx.fillRect(16, y + 61, 328 * progress, 3);
  ctx.restore();
  y += 80;

  // "Send to" and the address button.
  text(ctx, 'Send to', 16, y + 26, `500 16px ${BODY}`, p.text);
  icon(ctx, 'dialpad', 210, y + 9, 18, p.primary);
  text(ctx, 'Enter IP address', 344, y + 24, `500 14px ${BODY}`, p.primary, 'right');
  y += 48;

  // Nearby devices.
  const rowH = 72;
  roundRect(ctx, 16, y, 328, rowH * devices.length, 12);
  ctx.fillStyle = p.card;
  ctx.fill();
  if (!isDark) {
    ctx.strokeStyle = p.outline;
    ctx.lineWidth = 0.75;
    ctx.stroke();
  }
  devices.forEach((d, i) => {
    const top = y + i * rowH;
    icon(ctx, d.icon, 32, top + 24, 24, p.muted);
    text(ctx, d.name, 72, top + 32, `400 16px ${BODY}`, p.text);
    text(ctx, `${d.ip} · ${d.fp}`, 72, top + 52, `400 14px ${BODY}`, p.muted);
    icon(ctx, 'send', 312, top + 24, 22, p.muted);
  });
  y += rowH * devices.length + 24;

  // This device.
  roundRect(ctx, 16, y, 328, 272, 12);
  ctx.strokeStyle = p.outline;
  ctx.lineWidth = 1;
  ctx.stroke();
  text(ctx, 'This device', 32, y + 30, `500 14px ${BODY}`, p.text);
  text(ctx, 'My phone', 32, y + 60, `400 22px ${BODY}`, p.text);
  text(ctx, 'Fingerprint', 32, y + 94, `500 12px ${BODY}`, p.text);
  text(ctx, '7E41 0C9B D2A8 3F16', 32, y + 116, `400 14px ${MONO}`, p.text);
  text(ctx, '95E0 4B7C A13D 62F8', 32, y + 136, `400 14px ${MONO}`, p.text);
  text(ctx, 'Received files go to', 32, y + 166, `500 12px ${BODY}`, p.text);
  text(ctx, '/storage/emulated/0/Download/Way2Go', 32, y + 186, `400 13px ${BODY}`, p.text);
  icon(ctx, 'lock_outline', 32, y + 208, 18, p.primary);
  text(ctx, 'w2g-pq1: TLS 1.3 with X25519MLKEM768,', 58, y + 222, `400 12px ${BODY}`, p.text);
  text(ctx, 'Ed25519 + ML-DSA-65 identities', 58, y + 240, `400 12px ${BODY}`, p.text);

  // Gesture bar.
  roundRect(ctx, 130, SCREEN_H - 14, 100, 4, 2);
  ctx.fillStyle = p.muted;
  ctx.globalAlpha = 0.6;
  ctx.fill();
  ctx.restore();
}
