// The promo film's language. One bundle renders either cut: the language comes from the input props
// (render.mjs passes {lang} from PROMO_LANG), and every caption, label and UI capture is picked from it here.
import {getInputProps} from 'remotion';
import TZH from '../../public/promo-zh/targets.json';
import TEN from '../../public/promo-en/targets.json';
import MZH from '../../public/promo-zh-meta.json';
import MEN from '../../public/promo-en-meta.json';

export type Lang = 'zh' | 'en';
export const LANG: Lang = (getInputProps() as {lang?: string}).lang === 'en' ? 'en' : 'zh';
/** public/ folders of the Windows UI captures and the macOS window capture */
export const UI = `promo-${LANG}`;
export const MAC = LANG === 'zh' ? 'promo-mac' : `promo-mac-${LANG}`;
/** capture target rects (UI px) and the demo files' real sizes */
export const T = (LANG === 'zh' ? TZH : TEN) as Record<string, number[]> & typeof TZH;
export const META = LANG === 'zh' ? MZH : MEN;

const ZH = {
  jpg: '旅行照片.jpg', mp4: '电影.mp4', cantPlay: '无法播放',
  s1: [{title: '一张普通的照片？'}, {title: '表象之下，另有内容。', sub: '照片尾部，藏着一个 ZIP'}, {title: '识破伪装。', sub: '自动识别真实格式与隐藏压缩包'}],
  photoItself: '照片本身', hiddenZip: '藏着的 ZIP', appended: '接在文件尾部',
  s2: {title: '后缀可以伪装，格式不会。', sub: '看似视频，实为加密的 7z'},
  really7z: '其实是 7z 压缩包', renamed: '改了后缀', encrypted: '已加密', really7zDx: 90,
  s3: {title: '打开下一层。', sub: '支持加密压缩包'},
  s4: [{title: '层层深入。', sub: '无需逐层手动解压，直接浏览内层文件'}, {title: '内容，一目了然。', sub: '图片、文档、代码与更多格式'}],
  s5: {title: '即刻预览。', sub: '无需手动解压，直接查看包内文件'},
  s6: {title: 'macOS 和 Windows 都能用。', sub: '同一个文件，两边一样打开'},
  tagline: '不止于解压。',
};
const EN: typeof ZH = {
  jpg: 'Travel Photo.jpg', mp4: 'Movie.mp4', cantPlay: 'Can’t play',
  s1: [{title: 'Just a photo?'}, {title: 'There’s more inside.', sub: 'A ZIP hidden at the end of the photo'}, {title: 'Disguise detected.', sub: 'Finds the real format and hidden archives'}],
  photoItself: 'The photo itself', hiddenZip: 'The hidden ZIP', appended: 'appended at the end',
  s2: {title: 'Extensions lie. Formats don’t.', sub: 'It looks like a video. It’s an encrypted 7z.'},
  really7z: 'Actually a 7z archive', renamed: 'renamed', encrypted: 'encrypted', really7zDx: -10,   // the longer line stays in frame
  s3: {title: 'Open the next layer.', sub: 'Encrypted archives supported'},
  s4: [{title: 'Layer by layer.', sub: 'Browse inner archives without extracting each one'}, {title: 'See it all at a glance.', sub: 'Photos, documents, code and more'}],
  s5: {title: 'Instant preview.', sub: 'View files inside without extracting them'},
  s6: {title: 'Works on macOS and Windows.', sub: 'The same file opens the same on both'},
  tagline: 'More than unzipping.',
};
/** the film's words in its language */
export const TX = LANG === 'zh' ? ZH : EN;
