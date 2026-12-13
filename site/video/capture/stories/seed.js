// Story: a photo with an archive appended (图种). 旅行照片.jpg shows as a normal JPEG, but ParcelZip
// finds a ZIP after the image data; the ZIP holds 电影.mp4, which is really a renamed 7z (next shot).
(() => {
  const MB = 1024 * 1024;
  const mp4 = {id: '电影.mp4', path: '电影.mp4', normalizedPath: '电影.mp4', name: '电影.mp4', isDirectory: false,
    size: 781.3 * MB, packedSize: 781.3 * MB, formattedSize: '781.3 MB', formattedPackedSize: '781.3 MB', compressionRatio: 100, formattedRatio: '100%',
    method: 'Store', crc: '5D0E3177', kindLabel: 'MPEG-4 视频', formattedModified: '2026-11-28 21:40', isEncrypted: false, fileType: 'video',
    isKnownArchive: false, isPotentiallyNestedArchive: true};
  const s1 = {isOpen: true, isEditable: true, canNavigateUp: false, canQuickRecursiveUnpack: true, codePage: 'auto', sortColumn: 'name', sortAscending: true,
    currentDirectoryPath: '', searchQuery: '', archiveComment: null, canEditComment: true,
    archivePath: 'C:\\Users\\demo\\Downloads\\旅行照片.jpg', windowTitle: '旅行照片.jpg — ParcelZip', statusSummary: '共 1 个文件 · 781.3 MB',
    polyglotBadge: '检测到伪装 ZIP（JPEG 图片）· 偏移 2.1 MB',
    breadcrumbs: [{label: '旅行照片.jpg', frameIndex: 0, directoryPath: '', isArchiveFrame: true, isDisguised: true}],
    directoryTree: {fullPath: '', name: '旅行照片.jpg', totalFileCount: 1, children: []}, entries: [mp4]};
  window.__STORY = {states: {s1}};
})();
