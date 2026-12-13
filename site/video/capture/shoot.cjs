// Capture the real Windows UI (windows/ParcelZip.App/WebUI) for the tutorial clips.
// The UI runs in Chrome; harness.js stands in for the WebView2 host and stories/<name>.js holds the demo data.
//   node capture/shoot.cjs <story>   → public/<story>-zh/*.png + targets.json   (stories: nested, disguise, seed, promo)
//   DSF=4 node capture/shoot.cjs seed  → 4× captures for the 4K promo
//   DSF=4 PROMO_LANG=en node capture/shoot.cjs promo  → public/promo-en/ (demo-en/ from make-demo.cjs first)
const {chromium} = require('playwright-core');
const fs = require('fs');
const os = require('os');
const path = require('path');

const name = process.argv[2] || 'nested';
const repo = path.resolve(__dirname, '../../..');
const LANG = process.env.PROMO_LANG || 'zh';   // PROMO_LANG=en → public/<story>-en/ (stories that read names.cjs)
const out = path.resolve(__dirname, `../public/${name}-${LANG}`);
const W = 1600, H = 975;  // CSS px of the captured window
const DSF = Number(process.env.DSF || 2);  // device pixels per CSS px (4 for 4K promo close-ups)
const CHROME = process.env.CHROME || '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome';

// Stage the WebUI with the shared highlight.js vendor files, like the app build does.
const ui = fs.mkdtempSync(path.join(os.tmpdir(), 'pz-webui-'));
fs.cpSync(path.join(repo, 'windows/ParcelZip.App/WebUI'), ui, {recursive: true});
fs.mkdirSync(path.join(ui, 'vendor'), {recursive: true});
for (const f of fs.readdirSync(path.join(repo, 'shared/vendor/highlight'))) fs.copyFileSync(path.join(repo, 'shared/vendor/highlight', f), path.join(ui, 'vendor', f));
fs.copyFileSync(path.join(__dirname, 'harness.js'), path.join(ui, 'harness.js'));
// A story is either static data (stories/<name>.js) or generated from real files (stories/<name>.gen.cjs).
const gen = path.join(__dirname, `stories/${name}.gen.cjs`);
if (fs.existsSync(gen)) fs.writeFileSync(path.join(ui, 'story.js'), require(gen)());
else fs.copyFileSync(path.join(__dirname, `stories/${name}.js`), path.join(ui, 'story.js'));
const html = fs.readFileSync(path.join(ui, 'index.html'), 'utf8');
fs.writeFileSync(path.join(ui, 'harness.html'), html.replace('<script src="vendor/highlight.min.js">',
  '<script src="story.js"></script>\n  <script src="harness.js"></script>\n  <script src="vendor/highlight.min.js">'));
fs.mkdirSync(out, {recursive: true});

(async () => {
  const browser = await chromium.launch({executablePath: CHROME, headless: true});
  const page = await browser.newPage({viewport: {width: W, height: H}, deviceScaleFactor: DSF, reducedMotion: 'reduce'});
  page.on('pageerror', e => console.log('pageerror', e.message));
  const targets = {};
  const ctx = {
    page, W, H, targets,
    box: async (key, loc) => { const b = await loc.boundingBox(); targets[key] = b && [Math.round(b.x + b.width / 2), Math.round(b.y + b.height / 2)]; },
    rect: async (key, loc) => { const b = await loc.boundingBox(); targets[key] = b && [Math.round(b.x), Math.round(b.y), Math.round(b.width), Math.round(b.height)]; },
    shot: async (file, wait = 900) => { await page.waitForTimeout(wait); await page.screenshot({path: path.join(out, file + '.png')}); console.log('shot', file); },
    load: async s => { await page.goto('file://' + path.join(ui, 'harness.html') + '?s=' + s); await page.waitForTimeout(900); },
    row: text => page.locator('.file-row', {hasText: text}).first(),
  };
  await require(`./stories/${name}.cjs`)(ctx);
  fs.writeFileSync(path.join(out, 'targets.json'), JSON.stringify({width: W, height: H, ...targets}, null, 1));
  console.log(targets);
  // the promo's floating cards are the real filmstrip tiles, cropped from the same capture
  if (targets['inner.film']) {
    const [x, y, w, h] = targets['inner.film'];
    await page.goto('file://' + path.join(out, 'inner.png'));
    const crop = await page.evaluate(async ([x, y, w, h, d]) => {
      const i = document.querySelector('img'); await i.decode();
      const c = document.createElement('canvas'); c.width = w * d; c.height = h * d;
      c.getContext('2d').drawImage(i, x * d, y * d, w * d, h * d, 0, 0, w * d, h * d);
      return c.toDataURL('image/png');
    }, [x, y, w, h, DSF]);
    fs.writeFileSync(path.join(out, 'film.png'), Buffer.from(crop.split(',')[1], 'base64'));
  }
  await browser.close();
  fs.rmSync(ui, {recursive: true, force: true});
})();
