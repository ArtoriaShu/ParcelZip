// Story: a normal zip holds a "photo" that is really an encrypted 7z; after the password,
// a folder of mixed files is browsed in place (format badges on the filmstrip, live previews).
(() => {
  const MB = 1024 * 1024;
  const fmt = mb => (mb >= 1024 ? (mb / 1024).toFixed(2) + ' GB' : mb >= 1 ? mb.toFixed(1) + ' MB' : Math.round(mb * 1024) + ' KB');
  const ent = (dir, name, mb, ratio, o = {}) => ({
    id: (dir ? dir + '/' : '') + name, path: (dir ? dir + '/' : '') + name, normalizedPath: (dir ? dir + '/' : '') + name, name, isDirectory: false,
    size: mb * MB, packedSize: mb * MB * ratio, formattedSize: fmt(mb), formattedPackedSize: fmt(mb * ratio),
    compressionRatio: Math.round(ratio * 100), formattedRatio: Math.round(ratio * 100) + '%',
    method: 'Deflate', crc: '9C2E41A7', kindLabel: '文件', formattedModified: '2026-11-28 21:40',
    isEncrypted: false, fileType: 'other', isKnownArchive: false, isPotentiallyNestedArchive: false, ...o,
  });
  const base = {isOpen: true, isEditable: true, canNavigateUp: false, canQuickRecursiveUnpack: false, codePage: 'auto', sortColumn: 'name',
    sortAscending: true, currentDirectoryPath: '', searchQuery: '', polyglotBadge: null, archiveComment: null, canEditComment: true};

  const outer = [
    ent('', '旅行照片.jpg', 1209.6, 0.998, {kindLabel: 'JPEG 图像', fileType: 'image', isPotentiallyNestedArchive: true, method: 'Store'}),
    ent('', '封面.png', 3.1, 0.97, {kindLabel: 'PNG 图像', fileType: 'image'}),
    ent('', '拍摄清单.csv', 0.006, 0.4, {kindLabel: 'CSV 表格', fileType: 'text'}),
    ent('', '说明.txt', 0.002, 0.6, {kindLabel: '文本文档', fileType: 'text'}),
  ];
  const T = '旅行照片.jpg';
  const inner = [
    ent(T, '01_海边日落.jpg', 18.4, 0.985, {kindLabel: 'JPEG 图像', fileType: 'image', isEncrypted: true, method: 'AES-256 LZMA2'}),
    ent(T, '02_山顶云海.jpg', 21.6, 0.985, {kindLabel: 'JPEG 图像', fileType: 'image', isEncrypted: true, method: 'AES-256 LZMA2'}),
    ent(T, '03_古镇夜景.jpg', 19.2, 0.985, {kindLabel: 'JPEG 图像', fileType: 'image', isEncrypted: true, method: 'AES-256 LZMA2'}),
    ent(T, '游记.md', 0.012, 0.35, {kindLabel: 'Markdown', fileType: 'text', isEncrypted: true, method: 'AES-256 LZMA2'}),
    ent(T, 'route.js', 0.004, 0.3, {kindLabel: 'JavaScript', fileType: 'text', isEncrypted: true, method: 'AES-256 LZMA2'}),
    ent(T, '行程安排.csv', 0.003, 0.32, {kindLabel: 'CSV 表格', fileType: 'text', isEncrypted: true, method: 'AES-256 LZMA2'}),
    ent(T, '航拍片段.srt', 0.002, 0.4, {kindLabel: '字幕', fileType: 'subtitle', isEncrypted: true, method: 'AES-256 LZMA2'}),
    ent(T, '签证材料.pdf', 2.6, 0.92, {kindLabel: 'PDF 文档', fileType: 'pdf', isEncrypted: true, method: 'AES-256 LZMA2'}),
    ent(T, '航拍片段.mp4', 486.0, 0.99, {kindLabel: 'MPEG-4 视频', fileType: 'video', isEncrypted: true, method: 'AES-256 LZMA2'}),
  ];
  const S = {
    a1: {...base, archivePath: 'C:\\Users\\demo\\Downloads\\素材合集.zip', windowTitle: '素材合集.zip — ParcelZip', statusSummary: '共 4 个文件 · 1.18 GB',
      breadcrumbs: [{label: '素材合集.zip', frameIndex: 0, directoryPath: '', isArchiveFrame: true, isDisguised: false}],
      directoryTree: {fullPath: '', name: '素材合集.zip', totalFileCount: 4, children: []}, entries: outer},
    b1: {...base, archivePath: 'C:\\Users\\demo\\Downloads\\素材合集.zip', windowTitle: '旅行照片.jpg — ParcelZip', canNavigateUp: true, statusSummary: '共 9 个文件 · 548 MB',
      breadcrumbs: [{label: '素材合集.zip', frameIndex: 0, directoryPath: '', isArchiveFrame: true, isDisguised: false},
        {label: '旅行照片.jpg', frameIndex: 1, directoryPath: '', isArchiveFrame: true, isDisguised: true}],
      directoryTree: {fullPath: '', name: '旅行照片.jpg', totalFileCount: 9, children: []}, entries: inner},
  };

  // 7z signature + header, as the host's hex inspector shows it.
  const hex = [
    '00000000  37 7A BC AF 27 1C 00 04  8B 5E 2F A1 C0 1F 9A 48 |7z..\'....^/....H|',
    '00000010  00 00 00 00 24 00 00 00  00 00 00 00 5D 0E 31 77 |....$.......].1w|',
    '00000020  06 F1 3B 9D 4A 8E 27 C3  91 5E 0B 7D 22 E4 1A 6F |..;.J.\'..^.}"..o|',
    '00000030  B8 44 0C 93 7E 2D A5 18  F0 61 3C 9B 08 D7 54 E2 |.D..~-...a<...T.|',
    '00000040  1D 89 6A C4 33 0F 72 BE  5A 91 E8 26 47 FD 03 B9 |..j.3.r.Z..&G...|',
    '00000050  6E 12 D0 8F 2B 74 C9 05  A3 58 1E E7 90 3D 66 0A |n...+t...X...=f.|',
  ].join('\n') + '\n';
  const TEXT = {
    '游记.md': '# 海边三日\n\n第一天傍晚到了海边，**日落比预报早了十分钟**。\n\n## 路线\n\n- 古镇 → 灯塔 → 观景台\n- 全程步行约 6 公里\n\n> 下次记得带三脚架。\n',
    'route.js': "// Day 2: summit loop, sunrise at 06:12\nexport const route = [\n  { name: '山脚停车场', km: 0 },\n  { name: '观景台', km: 3.4 },\n  { name: '山顶云海', km: 5.8 },\n];\n\nexport function total(stops) {\n  return stops.at(-1).km;\n}\n",
    '行程安排.csv': '日期,地点,交通,备注\n11-26,海边,高铁,看日落\n11-27,山顶,徒步,凌晨出发\n11-28,古镇,大巴,夜景拍摄\n11-29,返程,飞机,整理素材\n',
    '航拍片段.srt': '1\n00:00:01,200 --> 00:00:04,000\n清晨六点，云海开始翻涌。\n\n2\n00:00:04,400 --> 00:00:07,800\n无人机升到三百米，阳光刚好越过山脊。\n',
    '拍摄清单.csv': '镜头,时长\n日落,3 分钟\n',
    '说明.txt': '素材合集说明\n',
  };
  const KIND = {'游记.md': 'markdown', 'route.js': 'text', '行程安排.csv': 'tabular', '航拍片段.srt': 'subtitle', '拍摄清单.csv': 'tabular', '说明.txt': 'text'};
  const leaf = id => id.split('/').pop();
  window.__STORY = {
    states: S,
    notPhotos: ['旅行照片.jpg'],
    preview(id) {
      const n = leaf(id);
      if (id === '旅行照片.jpg') return {kind: 'binary', entryId: id, name: n, hexText: hex, signatureLabel: '7-Zip Archive', inspectedBytes: 96, sizeText: '1.18 GB', kindLabel: 'JPEG 图像', canDrillIn: true};
      if (TEXT[n]) return {kind: KIND[n], entryId: id, name: n, text: TEXT[n], encoding: 'UTF-8', sizeText: '12 KB', kindLabel: ''};
      return null;
    },
    thumb(id) {
      const n = leaf(id);
      if (TEXT[n]) return {entryId: id, snippet: TEXT[n]};
      return null;
    },
  };
})();
