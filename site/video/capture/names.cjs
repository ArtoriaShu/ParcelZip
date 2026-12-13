// File names of the promo's demo chain, per film language (PROMO_LANG=zh|en, default zh).
const LANG = process.env.PROMO_LANG || 'zh';
const NAMES = {
  zh: {jpg: '旅行照片.jpg', mp4: '电影.mp4', p1: '01_海边日落.jpg', p2: '02_山顶云海.jpg', p3: '03_古镇夜景.jpg', md: '游记.md', js: 'route.js',
    csv: '行程安排.csv', srt: '航拍片段.srt', clip: '航拍片段.mp4', pdf: '签证材料.pdf'},
  en: {jpg: 'Travel Photo.jpg', mp4: 'Movie.mp4', p1: '01_Beach Sunset.jpg', p2: '02_Sea of Clouds.jpg', p3: '03_Old Town at Night.jpg', md: 'Travel Notes.md',
    js: 'route.js', csv: 'Itinerary.csv', srt: 'Drone Clip.srt', clip: 'Drone Clip.mp4', pdf: 'Visa Checklist.pdf'},
};
if (!NAMES[LANG]) throw new Error(`PROMO_LANG must be one of ${Object.keys(NAMES)}`);
// The app's own string table for that language (keys are the zh-Hans source strings), and a printf-style lookup.
const DICT = JSON.parse(require('fs').readFileSync(require('path').resolve(__dirname,
  `../../../windows/ParcelZip.App/Assets/Localization/${LANG === 'zh' ? 'zh-Hans' : LANG}.json`), 'utf8'));
const L = (key, ...args) => { let i = 0; return (DICT[key] || key).replace(/%[@d]/g, () => String(args[i++])); };
module.exports = {LANG, N: NAMES[LANG], DICT, L};
