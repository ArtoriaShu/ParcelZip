import {bundle} from '@remotion/bundler';
import {getCompositions, renderStill} from '@remotion/renderer';
import path from 'node:path';
const here = process.cwd(), out = process.env.OUT, id = process.env.ID;
const browserExecutable = '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome';
const serveUrl = await bundle({entryPoint: path.join(here, 'src/index.ts'), publicDir: path.join(here, 'public')});
const inputProps = process.env.PROMO_LANG ? {lang: process.env.PROMO_LANG} : {};
const comp = (await getCompositions(serveUrl, {browserExecutable, inputProps})).find(c => c.id === id);
for (const f of process.argv.slice(2).map(Number)) {
  await renderStill({composition: comp, serveUrl, inputProps, frame: f, chromiumOptions: {gl: process.env.GL || 'angle'}, output: out + '/f' + String(f).padStart(3, '0') + '.jpg', imageFormat: 'jpeg', jpegQuality: 80, scale: Number(process.env.SCALE || 0.5), browserExecutable});
}
console.log('done');
