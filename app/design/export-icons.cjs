// Run with Node.js, sharp and ImageMagick 7 after editing either SVG.
// The app builds directly from the checked-in platform resources.
const { execFileSync } = require('node:child_process');
const { copyFileSync, mkdirSync, readFileSync } = require('node:fs');
const { resolve } = require('node:path');
const sharp = require('sharp');

const app = resolve(__dirname, '..');
const catalog = resolve(app, 'macos/Runner/Assets.xcassets');
const android = resolve(app, 'android/app/src/main/res/drawable-xxxhdpi');
const icon = readFileSync(resolve(__dirname, 'xuanhui-icon.svg'), 'utf8');
const menu = resolve(app, 'assets/figma/lamp.svg');

function inset(pixels) {
  return { top: pixels, bottom: pixels, left: pixels, right: pixels, background: 'transparent' };
}

async function exportIcons() {
  // iOS masks the full square itself. Supply a single opaque 1024 px master.
  const [defs] = icon.match(/<defs>.*<\/defs>/s);
  const iosIcon = `<svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink"
    width="1024" height="1024" viewBox="0 0 512 512">
    ${defs}<rect width="512" height="512" fill="url(#back)"/><use xlink:href="#lamp"/></svg>`;
  await sharp(Buffer.from(iosIcon), { density: 144 })
    .resize(1024)
    .removeAlpha()
    .png()
    .toFile(resolve(app, 'ios/Runner/Assets.xcassets/AppIcon.appiconset/AppIcon.png'));

  const master = await sharp(Buffer.from(icon), { density: 216 }).png().toBuffer();
  // Retain the existing macOS icon's 1/16 inset on each side.
  for (const size of [16, 32, 64, 128, 256, 512, 1024]) {
    await sharp(master)
      .resize(size * 7 / 8)
      .extend(inset(size / 16))
      .png()
      .toFile(resolve(catalog, `AppIcon.appiconset/app_icon_${size}.png`));
  }
  copyFileSync(menu, resolve(catalog, 'XuanHuiMenu.imageset/xuanhui-menu.svg'));

  execFileSync('magick', [
    'png:-', '-define', 'icon:auto-resize=256,128,64,48,32,24,16',
    resolve(app, 'windows/runner/resources/app_icon.ico'),
  ], { input: master });

  // Android masks the central 72 dp of a 108 dp layer. Keep the full glow
  // outside that window for launcher motion, without the desktop tile.
  mkdirSync(android, { recursive: true });
  const layer = `<svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink"
    width="432" height="432" viewBox="-128 -128 768 768">
    ${defs}<use xlink:href="#lamp"/></svg>`;
  await sharp(Buffer.from(layer), { density: 216 })
    .resize(432)
    .png()
    .toFile(resolve(android, 'xuanhui_foreground.png'));
  // A 60 dp glyph stays inside the adaptive icon safe zone.
  await sharp(menu, { density: 960 })
    .resize(240)
    .extend(inset(96))
    .png()
    .toFile(resolve(android, 'xuanhui_monochrome.png'));
}

exportIcons().catch(error => {
  console.error(error);
  process.exitCode = 1;
});
