// Story: a video that is really a nested archive (Demo_Pack.mp4 › payload.zip › inner.7z).
(() => {
  const MB = 1024 * 1024;
  const mb = n => (n >= 1024 ? (n / 1024).toFixed(2) + ' GB' : n.toFixed(1) + ' MB');
  const ent = (dir, name, sizeMb, packedMb, o = {}) => ({
    id: 'e-' + dir + name, path: (dir ? dir + '/' : '') + name, normalizedPath: (dir ? dir + '/' : '') + name, name, isDirectory: false,
    size: sizeMb * MB, packedSize: packedMb * MB, formattedSize: mb(sizeMb), formattedPackedSize: mb(packedMb),
    compressionRatio: Math.round(packedMb / sizeMb * 100), formattedRatio: Math.round(packedMb / sizeMb * 100) + '%',
    method: 'Deflate', crc: 'A64047C3', kindLabel: '文件', formattedModified: '2026-12-07 10:16',
    isEncrypted: false, fileType: 'other', isKnownArchive: false, isPotentiallyNestedArchive: false, ...o,
  });
  const folder = (dir, name, n) => ({id: 'd-' + dir + name, path: (dir ? dir + '/' : '') + name, normalizedPath: (dir ? dir + '/' : '') + name, name,
    isDirectory: true, size: 0, packedSize: 0, formattedSize: '—', formattedPackedSize: '—', compressionRatio: null, formattedRatio: '—',
    method: 'Store', crc: '', kindLabel: '文件夹', formattedModified: '2026-12-07 10:16', isEncrypted: false, fileType: 'dir',
    isKnownArchive: false, isPotentiallyNestedArchive: false});
  const jpg = (name, s) => ent('精选原图', name, s, s * 0.985, {kindLabel: 'JPEG 图像', fileType: 'image', method: 'AES-256 Deflate', isEncrypted: true});
  const crumbs = [
    {label: 'Demo_Pack.mp4', frameIndex: 0, directoryPath: '', isArchiveFrame: true, isDisguised: true},
    {label: 'payload.zip', frameIndex: 1, directoryPath: '', isArchiveFrame: true, isDisguised: false},
    {label: 'inner.7z', frameIndex: 2, directoryPath: '', isArchiveFrame: true, isDisguised: false},
    {label: '精选原图', frameIndex: 2, directoryPath: '精选原图', isArchiveFrame: false, isDisguised: false},
  ];
  const base = {isOpen: true, archivePath: 'C:\\Users\\demo\\Downloads\\Demo_Pack.mp4', isEditable: true, canNavigateUp: false,
    canQuickRecursiveUnpack: true, codePage: 'auto', sortColumn: 'name', sortAscending: true, currentDirectoryPath: '', searchQuery: '',
    polyglotBadge: '检测到伪装 ZIP（MP4/MOV 视频）· 偏移 1.45 MB', archiveComment: null, canEditComment: true};
  const S = {
    l1: {...base, windowTitle: 'Demo_Pack.mp4 — ParcelZip', statusSummary: '共 1 个文件 · 781.0 MB', breadcrumbs: crumbs.slice(0, 1),
      directoryTree: {fullPath: '', name: 'Demo_Pack.mp4', totalFileCount: 1, children: []},
      entries: [ent('', 'payload.zip', 781, 779.6, {kindLabel: 'ZIP 压缩包', fileType: 'archive', isKnownArchive: true, method: 'Store'})]},
    l2: {...base, windowTitle: 'payload.zip — ParcelZip', canNavigateUp: true, statusSummary: '共 2 个文件 · 781.0 MB', breadcrumbs: crumbs.slice(0, 2),
      directoryTree: {fullPath: '', name: 'payload.zip', totalFileCount: 2, children: []},
      entries: [ent('', 'inner.7z', 778.2, 776.9, {kindLabel: '7z 压缩包', fileType: 'archive', isKnownArchive: true, method: 'Store'}),
        ent('', 'readme.txt', 0.004, 0.002, {formattedSize: '4 KB', formattedPackedSize: '2 KB', kindLabel: '文本文档', fileType: 'text'})]},
    l3: {...base, windowTitle: 'inner.7z — ParcelZip', canNavigateUp: true, statusSummary: '共 128 个文件 · 2.48 GB', breadcrumbs: crumbs.slice(0, 3),
      directoryTree: {fullPath: '', name: 'inner.7z', totalFileCount: 128, children: [
        {fullPath: '精选原图', name: '精选原图', totalFileCount: 96, children: [{fullPath: '精选原图/RAW 底片', name: 'RAW 底片', totalFileCount: 24, children: []}]},
        {fullPath: '说明文档', name: '说明文档', totalFileCount: 8, children: []}]},
      entries: [folder('', '精选原图', 96), folder('', '说明文档', 8),
        ent('', 'cover_preview.jpg', 2.4, 2.3, {kindLabel: 'JPEG 图像', fileType: 'image'}),
        ent('', 'project_notes.md', 0.014, 0.004, {formattedSize: '14 KB', formattedPackedSize: '4 KB', kindLabel: 'Markdown', fileType: 'text'})]},
  };
  S.l4 = {...S.l3, currentDirectoryPath: '精选原图', breadcrumbs: crumbs, entries: [folder('精选原图', 'RAW 底片', 24),
    jpg('studio_frame_002.jpg', 18.4), jpg('studio_frame_003.jpg', 21.6), jpg('studio_frame_004.jpg', 19.2), jpg('studio_frame_005.jpg', 24.8),
    ent('精选原图', 'notes_metadata.md', 0.014, 0.004, {formattedSize: '14 KB', formattedPackedSize: '4 KB', kindLabel: 'Markdown', fileType: 'text'})]};
  window.__STORY = {states: S};
})();
