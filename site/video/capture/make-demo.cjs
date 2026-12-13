// Build the promo's real demo file chain, so every screen in the film is what ParcelZip really shows:
//   旅行照片.jpg  = a real JPEG + an appended ZIP (图种)
//     └ 电影.mp4  = an encrypted 7z renamed to .mp4 (password: sunset26, names encrypted too)
//         └ photos, notes, code, a table, subtitles, a PDF and a real video
//   node capture/make-demo.cjs   → demo/旅行照片.jpg (and demo/src/ with the inner files)
//   PROMO_LANG=en node capture/make-demo.cjs   → demo-en/Travel Photo.jpg, the same chain with English names and text
const {chromium} = require('playwright-core');
const {execFileSync} = require('child_process');
const fs = require('fs');
const path = require('path');

const root = path.resolve(__dirname, '..');
const {LANG, N} = require('./names.cjs');
const out = path.join(root, LANG === 'zh' ? 'demo' : `demo-${LANG}`);
const src = path.join(out, 'src');
const SEVEN = process.env.SEVENZ || path.resolve(root, '../../macos/Resources/Bin/7zz');
const PASSWORD = 'sunset26';
fs.rmSync(out, {recursive: true, force: true});
fs.mkdirSync(src, {recursive: true});

const PHOTO = `(seed, w, h, palette) => {
  const c = document.createElement('canvas'); c.width = w; c.height = h; const g = c.getContext('2d');
  const [a, b, d, e] = palette;
  const sky = g.createLinearGradient(0, 0, 0, h); sky.addColorStop(0, a); sky.addColorStop(0.45, b); sky.addColorStop(0.64, d); sky.addColorStop(0.68, e); sky.addColorStop(1, a);
  g.fillStyle = sky; g.fillRect(0, 0, w, h);
  let r = seed * 9301 + 49297; const rnd = () => ((r = (r * 9301 + 49297) % 233280) / 233280);
  const sx = w * (0.55 + rnd() * 0.2), sy = h * 0.58, sr = h * 0.13;
  const sun = g.createRadialGradient(sx, sy, 0, sx, sy, sr); sun.addColorStop(0, '#FFF3D6'); sun.addColorStop(0.4, '#FFD08A'); sun.addColorStop(1, 'rgba(255,190,120,0)');
  g.fillStyle = sun; g.beginPath(); g.arc(sx, sy, sr, 0, 7); g.fill();
  g.fillStyle = a; g.beginPath(); g.moveTo(0, h * 0.66);
  for (let x = 0; x <= w; x += w / 9) g.lineTo(x, h * (0.52 + rnd() * 0.14)); g.lineTo(w, h); g.lineTo(0, h); g.fill();
  const img = g.getImageData(0, 0, w, h);   // film grain, so the JPEG has realistic weight
  for (let i = 0; i < img.data.length; i += 4) { const n = (rnd() - 0.5) * 22; img.data[i] += n; img.data[i + 1] += n; img.data[i + 2] += n; }
  g.putImageData(img, 0, 0);
  return c.toDataURL('image/jpeg', 0.93);
}`;
const PALETTES = [['#2B2350', '#B9506A', '#F08A55', '#FFD29A'], ['#0F3B3A', '#3F8F87', '#9FD3C2', '#F4E7C5'], ['#1B1E3A', '#5B4B8A', '#D9577A', '#FFC27A'], ['#16233B', '#4C6FB0', '#E7A27C', '#F5E6E8']];

(async () => {
  const browser = await chromium.launch({executablePath: '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome', headless: true});
  const page = await browser.newPage();
  const jpeg = async (file, seed, w, h, pal) => {
    const url = await page.evaluate(`(${PHOTO})(${seed}, ${w}, ${h}, ${JSON.stringify(pal)})`);
    fs.writeFileSync(file, Buffer.from(url.split(',')[1], 'base64'));
  };
  await jpeg(path.join(out, 'cover.jpg'), 7, 4032, 3024, PALETTES[0]);
  await jpeg(path.join(src, N.p1), 11, 4032, 2688, PALETTES[0]);
  await jpeg(path.join(src, N.p2), 23, 4032, 2688, PALETTES[1]);
  await jpeg(path.join(src, N.p3), 37, 4032, 2688, PALETTES[2]);
  await page.setContent(LANG === 'zh'
    ? `<html><body style="font:16px -apple-system,'PingFang SC',sans-serif;padding:48px"><h1>签证材料清单</h1><ol><li>护照原件及复印件</li><li>近 6 个月银行流水</li><li>往返机票预订单</li><li>酒店预订确认函</li></ol><p>出发日期：2026-11-26　返程：2026-11-29</p></body></html>`
    : `<html><body style="font:16px -apple-system,sans-serif;padding:48px"><h1>Visa checklist</h1><ol><li>Passport and a copy</li><li>Bank statements, last 6 months</li><li>Return flight booking</li><li>Hotel confirmation</li></ol><p>Depart: 2026-11-26　Return: 2026-11-29</p></body></html>`);
  await page.pdf({path: path.join(src, N.pdf), format: 'A4'});
  await browser.close();

  const text = LANG === 'zh' ? {
    '游记.md': '# 海边三日\n\n第一天傍晚到了海边，**日落比预报早了十分钟**。\n\n## 路线\n\n- 古镇 → 灯塔 → 观景台\n- 全程步行约 6 公里\n\n> 下次记得带三脚架。\n',
    'route.js': "// Day 2: summit loop, sunrise at 06:12\nexport const route = [\n  { name: '山脚停车场', km: 0 },\n  { name: '观景台', km: 3.4 },\n  { name: '山顶云海', km: 5.8 },\n];\n\nexport function total(stops) {\n  return stops.at(-1).km;\n}\n",
    '行程安排.csv': '日期,地点,交通,备注\n11-26,海边,高铁,看日落\n11-27,山顶,徒步,凌晨出发\n11-28,古镇,大巴,夜景拍摄\n11-29,返程,飞机,整理素材\n',
    '航拍片段.srt': '1\n00:00:01,200 --> 00:00:04,000\n清晨六点，云海开始翻涌。\n\n2\n00:00:04,400 --> 00:00:07,800\n无人机升到三百米，阳光刚好越过山脊。\n',
  } : {
    [N.md]: '# Three Days by the Sea\n\nWe reached the coast at dusk. **The sun set ten minutes earlier than forecast.**\n\n## Route\n\n- Old town → lighthouse → lookout\n- About 6 km on foot\n\n> Bring the tripod next time.\n',
    [N.js]: "// Day 2: summit loop, sunrise at 06:12\nexport const route = [\n  { name: 'Trailhead parking', km: 0 },\n  { name: 'Lookout', km: 3.4 },\n  { name: 'Summit', km: 5.8 },\n];\n\nexport function total(stops) {\n  return stops.at(-1).km;\n}\n",
    [N.csv]: 'Date,Place,Travel,Notes\n11-26,Coast,Train,Sunset\n11-27,Summit,Hike,Leave before dawn\n11-28,Old town,Bus,Night shots\n11-29,Home,Flight,Sort footage\n',
    [N.srt]: '1\n00:00:01,200 --> 00:00:04,000\nSix in the morning, the clouds start to roll.\n\n2\n00:00:04,400 --> 00:00:07,800\nThe drone climbs to 300 m as the sun clears the ridge.\n',
  };
  for (const [n, t] of Object.entries(text)) fs.writeFileSync(path.join(src, n), t);
  fs.copyFileSync(path.join(root, `../src/assets/guide/nested-${LANG}.mp4`), path.join(src, N.clip));

  // encrypted 7z (names encrypted too) → renamed to .mp4 → stored in a ZIP → appended to a JPEG
  const files = fs.readdirSync(src);
  execFileSync(SEVEN, ['a', '-t7z', '-ms=off', '-mhe=on', `-p${PASSWORD}`, path.join(out, 'inner.7z'), ...files], {cwd: src, stdio: 'ignore'});
  fs.renameSync(path.join(out, 'inner.7z'), path.join(out, N.mp4));
  execFileSync(SEVEN, ['a', '-tzip', '-mx0', path.join(out, 'payload.zip'), N.mp4], {cwd: out, stdio: 'ignore'});
  fs.writeFileSync(path.join(out, N.jpg), Buffer.concat([fs.readFileSync(path.join(out, 'cover.jpg')), fs.readFileSync(path.join(out, 'payload.zip'))]));
  const mb = f => (fs.statSync(path.join(out, f)).size / 1048576).toFixed(2) + ' MB';
  console.log({cover: mb('cover.jpg'), mp4: mb(N.mp4), payload: mb('payload.zip'), total: mb(N.jpg)});
})();
