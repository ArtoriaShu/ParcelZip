// Render every composition to site/src/assets/guide/<id>.mp4 plus a poster frame.
//   npm run render            all clips
//   npm run render -- nested-zh
import {bundle} from '@remotion/bundler';
import {getCompositions, renderMedia, renderStill} from '@remotion/renderer';
import {existsSync, mkdirSync} from 'node:fs';
import path from 'node:path';
import {fileURLToPath} from 'node:url';

const here = path.dirname(fileURLToPath(import.meta.url));
const out = path.resolve(here, process.env.RENDER_OUT || '../src/assets/guide');   // RENDER_OUT=out/test for trial renders
mkdirSync(out, {recursive: true});
const only = process.argv.slice(2);
// Remotion's bundled headless shell does not start on some macOS releases; prefer an installed Chrome.
const MAC_CHROME = '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome';
const browserExecutable = process.env.REMOTION_BROWSER || (existsSync(MAC_CHROME) ? MAC_CHROME : null);
// PROMO_LANG=en renders the English promo (comp promo-en): the language reaches the bundle as an input prop.
const inputProps = process.env.PROMO_LANG ? {lang: process.env.PROMO_LANG} : {};
const serveUrl = await bundle({entryPoint: path.join(here, 'src/index.ts'), publicDir: path.join(here, 'public')});
// Promo shots render in 4K (layout stays 1920×1080, rasterised at 2×) so text stays sharp on Retina screens.
const SCALE = id => (process.env.SCALE ? Number(process.env.SCALE) : id.startsWith('promo-') ? 2 : 1);   // SCALE=1 for quick 1080p previews
const POSTER = {'nested-zh': 280, 'disguise-zh': 262, 'promo-seed-zh': 210, 'promo-zh': 140, 'promo-en': 140};
for (const comp of await getCompositions(serveUrl, {browserExecutable, inputProps})) {
  if (only.length && !only.includes(comp.id)) continue;
  const file = path.join(out, `${comp.id}.mp4`);
  await renderMedia({composition: comp, serveUrl, inputProps, codec: 'h264', crf: 17, scale: SCALE(comp.id), pixelFormat: 'yuv420p', outputLocation: file, browserExecutable, chromiumOptions: {gl: 'angle'},
    // At the default concurrency (6 tabs here) the 6400×3900 UI captures exhaust GPU raster memory and whole layers
    // occasionally go missing from a frame; with two tabs it still happened on frames that switch capture. One tab
    // renders the promo cleanly: two renders compared frame by frame with tools/compare.py.
    concurrency: process.env.CONCURRENCY ? Number(process.env.CONCURRENCY) : comp.id.startsWith('promo-') ? 1 : null});
  await renderStill({composition: comp, serveUrl, inputProps, frame: POSTER[comp.id] ?? comp.durationInFrames - 1, output: path.join(out, `${comp.id}.jpg`), imageFormat: 'jpeg', jpegQuality: 86, scale: SCALE(comp.id), browserExecutable, chromiumOptions: {gl: 'angle'}});
  console.log('rendered', path.relative(process.cwd(), file));
}
