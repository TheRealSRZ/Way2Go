// Renders the PNG and ICO app icons from the SVG masters in docs/brand.
//
// Run from the repository root after changing a master:
//   npm install --no-save playwright && npx playwright install chromium   (once)
//   node tool/brand/render.js
// ImageMagick (`magick` or `convert`) builds the Windows .ico.

const { chromium } = require('playwright');
const { execFileSync } = require('child_process');
const fs = require('fs');
const path = require('path');

const root = path.resolve(__dirname, '..', '..');
const brand = (name) => path.join(root, 'docs', 'brand', name);

async function render(page, svgFile, size, out, inset = 0) {
  const svg = fs.readFileSync(svgFile).toString('base64');
  const inner = Math.round(size * (1 - 2 * inset));
  const offset = Math.round((size - inner) / 2);
  await page.setViewportSize({ width: size, height: size });
  await page.setContent(
    `<html><body style="margin:0;background:transparent">` +
      `<img src="data:image/svg+xml;base64,${svg}" ` +
      `style="position:absolute;left:${offset}px;top:${offset}px;width:${inner}px;height:${inner}px">` +
      `</body></html>`,
  );
  await page.locator('img').evaluate((img) => img.decode());
  fs.mkdirSync(path.dirname(out), { recursive: true });
  await page.screenshot({ path: out, omitBackground: true });
}

(async () => {
  const browser = await chromium.launch();
  const page = await browser.newPage();

  // Android launcher icon for Android 7 and older; newer versions use the adaptive icon in
  // res/mipmap-anydpi-v26, drawn from vector drawables.
  const res = path.join(root, 'app', 'android', 'app', 'src', 'main', 'res');
  const densities = { mdpi: 48, hdpi: 72, xhdpi: 96, xxhdpi: 144, xxxhdpi: 192 };
  for (const [density, size] of Object.entries(densities)) {
    await render(page, brand('icon.svg'), size, path.join(res, `mipmap-${density}`, 'ic_launcher.png'), 1 / 24);
  }

  // In-app logo, at Flutter's resolution variants of a 48 px base.
  const assets = path.join(root, 'app', 'assets', 'brand');
  const scales = { '': 1, '2.0x': 2, '3.0x': 3, '4.0x': 4 };
  for (const [dir, scale] of Object.entries(scales)) {
    await render(page, brand('icon.svg'), 48 * scale, path.join(assets, dir, 'logo.png'));
    await render(page, brand('icon-on-dark.svg'), 48 * scale, path.join(assets, dir, 'logo_on_dark.png'));
  }

  // Windows .ico, one crisp rendering per size.
  const tmp = fs.mkdtempSync(path.join(require('os').tmpdir(), 'way2go-ico-'));
  const sizes = [16, 20, 24, 32, 40, 48, 64, 128, 256];
  const pngs = [];
  for (const size of sizes) {
    const file = path.join(tmp, `${size}.png`);
    await render(page, brand('icon.svg'), size, file);
    pngs.push(file);
  }
  const ico = path.join(root, 'app', 'windows', 'runner', 'resources', 'app_icon.ico');
  let magick = 'magick';
  try {
    execFileSync(magick, ['-version'], { stdio: 'ignore' });
  } catch {
    magick = 'convert';
  }
  execFileSync(magick, [...pngs, ico]);

  // Website.
  const site = path.join(root, 'website', 'public');
  fs.copyFileSync(brand('icon.svg'), path.join(site, 'favicon.svg'));
  fs.copyFileSync(brand('icon.svg'), path.join(site, 'logo.svg'));
  fs.copyFileSync(brand('icon-on-dark.svg'), path.join(site, 'logo-on-dark.svg'));
  await render(page, brand('icon-square.svg'), 180, path.join(site, 'apple-touch-icon.png'));
  await render(page, brand('icon.svg'), 512, path.join(site, 'icon-512.png'));

  await browser.close();
  fs.rmSync(tmp, { recursive: true, force: true });
})();
