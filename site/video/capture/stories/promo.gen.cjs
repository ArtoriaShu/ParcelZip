// Builds the promo story (browser side) from the real demo files made by make-demo.cjs, formatted the way
// the Windows host formats them (ByteCountFormatter.Format, KindLabel = upper-case extension, ClassifyFileType),
// so every number and label in the captured UI is what the real app shows for those files.
const {execFileSync} = require('child_process');
const fs = require('fs');
const path = require('path');

const root = path.resolve(__dirname, '../..');
const {LANG, N, DICT, L} = require('../names.cjs');
const demo = path.join(root, LANG === 'zh' ? 'demo' : `demo-${LANG}`);
// host-side strings (statusSummary, badges) are formatted with L, the way the Windows host's L10n does
const SEVEN = process.env.SEVENZ || path.resolve(root, '../../macos/Resources/Bin/7zz');
const PASSWORD = 'sunset26';

// ParcelZip.Core ByteCountFormatter.Format
const fmt = b => {
  if (b < 1024) return `${b} B`;
  const U = ['B', 'KB', 'MB', 'GB', 'TB']; let v = b, u = 0;
  while (v >= 1024 && u < U.length - 1) { v /= 1024; u++; }
  return v >= 100 ? `${v.toFixed(0)} ${U[u]}` : v >= 10 ? `${v.toFixed(1)} ${U[u]}` : `${v.toFixed(2)} ${U[u]}`;
};
const ext = n => (n.includes('.') ? n.split('.').pop().toLowerCase() : '');
const TYPE = {jpg: 'image', png: 'image', mp4: 'video', pdf: 'pdf', md: 'markdown', srt: 'subtitle', csv: 'tabular', js: 'text'};
const slt = (args) => {
  const out = execFileSync(SEVEN, ['l', '-slt', ...args], {encoding: 'utf8'});
  const items = []; let cur = null;
  for (const line of out.split('\n')) {
    if (line.startsWith('Path = ')) { cur = {Path: line.slice(7)}; items.push(cur); continue; }
    const m = line.match(/^(\w[\w ]*) = (.*)$/); if (m && cur) cur[m[1]] = m[2];
  }
  return items.filter(i => i.Size !== undefined);
};
const entry = (dir, it) => {
  const name = path.basename(it.Path), size = Number(it.Size), packed = Number(it['Packed Size'] || it.Size);
  const ratio = size ? Math.round(packed / size * 100) : 0;
  return {id: (dir ? dir + '/' : '') + name, path: name, normalizedPath: name, name, isDirectory: false, size, packedSize: packed,
    formattedSize: fmt(size), formattedPackedSize: fmt(packed), compressionRatio: ratio, formattedRatio: ratio + '%',
    method: it.Method || 'Store', crc: it.CRC || '', kindLabel: ext(name).toUpperCase(), formattedModified: (it.Modified || '').slice(0, 16),
    isEncrypted: it.Encrypted === '+', fileType: TYPE[ext(name)] || 'other', isKnownArchive: false,
    isPotentiallyNestedArchive: ['mp4', 'jpg', 'png'].includes(ext(name))};
};

module.exports = () => {
  const jpg = path.join(demo, N.jpg);
  const total = fs.statSync(jpg).size, offset = fs.statSync(path.join(demo, 'cover.jpg')).size;
  // the host sorts by name with StrCmpLogicalW (case-insensitive, numbers by value); the zh film keeps its approved order
  const byName = (a, b) => a.name.localeCompare(b.name, 'en', {numeric: true, sensitivity: 'base'});
  const sorted = list => (LANG === 'zh' ? list : list.sort(byName));
  const outer = sorted(slt([jpg]).map(it => entry('', it)));
  const inner = sorted(slt([`-p${PASSWORD}`, path.join(demo, N.mp4)]).map(it => entry(N.mp4, it)));
  const innerTotal = inner.reduce((s, e) => s + e.size, 0);
  const base = {isOpen: true, isEditable: true, codePage: 'auto', sortColumn: 'name', sortAscending: true, currentDirectoryPath: '', searchQuery: '',
    archiveComment: null, canEditComment: true, archivePath: 'C:\\Users\\demo\\Downloads\\' + N.jpg};
  // en: the app's "%d files" reads "1 files" for one file; the film shows the singular
  const files = (n, size) => (LANG === 'en' && n === 1 ? `1 file · ${size}` : L('共 %d 个文件 · %@', n, size));
  const states = {
    outer: {...base, canNavigateUp: false, canQuickRecursiveUnpack: true, windowTitle: N.jpg + ' — ParcelZip',
      statusSummary: files(outer.length, fmt(outer.reduce((s, e) => s + e.size, 0))),
      polyglotBadge: L('检测到伪装 %@（%@）· 偏移 %@', 'ZIP', L('JPEG 图片'), fmt(offset)),
      breadcrumbs: [{label: N.jpg, frameIndex: 0, directoryPath: '', isArchiveFrame: true, isDisguised: true}],
      directoryTree: {fullPath: '', name: N.jpg, totalFileCount: outer.length, children: []}, entries: outer},
    inner: {...base, canNavigateUp: true, canQuickRecursiveUnpack: false, windowTitle: N.mp4 + ' — ParcelZip',
      statusSummary: files(inner.length, fmt(innerTotal)), polyglotBadge: L('检测到伪装后缀 %@', '7z'),
      breadcrumbs: [{label: N.jpg, frameIndex: 0, directoryPath: '', isArchiveFrame: true, isDisguised: true},
        {label: N.mp4, frameIndex: 1, directoryPath: '', isArchiveFrame: true, isDisguised: true}],
      directoryTree: {fullPath: '', name: N.mp4, totalFileCount: inner.length, children: []}, entries: inner},
  };
  const text = {};
  for (const n of fs.readdirSync(path.join(demo, 'src'))) if (['md', 'js', 'csv', 'srt'].includes(ext(n))) text[n] = fs.readFileSync(path.join(demo, 'src', n), 'utf8');
  const meta = {total: fmt(total), offset: fmt(offset), zip: fmt(total - offset), mp4: outer[0] && outer[0].formattedSize};
  fs.writeFileSync(path.join(root, `public/promo-${LANG}-meta.json`), JSON.stringify(meta, null, 1));
  return `// Generated by stories/promo.gen.cjs from demo/ — do not edit.
(() => {
  const STATES = ${JSON.stringify(states)};
  window.__I18N = ${LANG === 'zh' ? 'null' : JSON.stringify({lang: LANG, strings: DICT})};
  const TEXT = ${JSON.stringify(text)};
  const SRC = 'file://${path.join(demo, 'src')}/';
  const KIND = {md: 'markdown', js: 'text', csv: 'tabular', srt: 'subtitle'};
  const leaf = id => id.split('/').pop();
  const ext = n => n.split('.').pop().toLowerCase();
  window.__STORY = {
    states: STATES,
    preview(id) {
      const n = leaf(id), e = ext(n);
      if (id === ${JSON.stringify(N.mp4)}) return {kind: 'video', entryId: id, name: n, url: 'file://${path.join(demo, N.mp4)}', sizeText: '${meta.mp4}', kindLabel: 'MP4', canDrillIn: true};
      if (e === 'jpg') return {kind: 'image', entryId: id, name: n, url: SRC + encodeURIComponent(n), kindLabel: 'JPG', width: 4032, height: 2688};
      if (e === 'mp4') return {kind: 'video', entryId: id, name: n, url: SRC + encodeURIComponent(n), kindLabel: 'MP4'};
      if (TEXT[n]) return {kind: KIND[e], entryId: id, name: n, text: TEXT[n], encoding: 'UTF-8', kindLabel: e.toUpperCase()};
      return null;
    },
    thumb(id) {
      const n = leaf(id), e = ext(n);
      if (id.startsWith(${JSON.stringify(N.mp4 + '/')}) && e === 'jpg') return {entryId: id, url: SRC + encodeURIComponent(n)};
      if (TEXT[n]) return {entryId: id, snippet: TEXT[n]};
      return null;
    },
    notPhotos: ['.jpg', '.png'],
  };
})();
`;
};
