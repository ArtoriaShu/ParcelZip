/*
 * ParcelZip code highlighting entry point.
 *
 * Shared by the Windows WebUI (loaded next to highlight.min.js) and the macOS app (evaluated in
 * JavaScriptCore), so both platforms pick the same language for a file and emit the same tokens.
 * Returns null whenever a file should stay plain text: unknown language, or too large to
 * highlight without slowing the preview down.
 */
(function (root) {
  'use strict';

  /** Above this many characters the preview stays plain text (keeps large files instant). */
  var MAX_CHARS = 256 * 1024;

  /** Extensions highlight.js has no alias for, mapped to the closest bundled language. */
  var EXTENSION_LANGUAGES = {
    m: 'objectivec',
    csproj: 'xml', vbproj: 'xml', fsproj: 'xml', vcxproj: 'xml', props: 'xml', targets: 'xml',
    resx: 'xml', xaml: 'xml', xib: 'xml', storyboard: 'xml', nuspec: 'xml', manifest: 'xml',
    config: 'xml', xsd: 'xml', svg: 'xml', plist: 'xml', vue: 'xml', svelte: 'xml',
    cfg: 'ini', conf: 'ini', properties: 'ini', editorconfig: 'ini', npmrc: 'ini', toml: 'ini',
    jsonc: 'json', json5: 'json', webmanifest: 'json', geojson: 'json', har: 'json',
    zsh: 'bash', bash: 'bash', ksh: 'bash', command: 'bash',
    gemspec: 'ruby', podspec: 'ruby', rake: 'ruby',
    gql: 'graphql', psql: 'sql', mysql: 'sql',
    htm: 'xml', xhtml: 'xml'
  };

  /** Whole file names (no extension) that still have a clear language. */
  var FILE_NAME_LANGUAGES = {
    makefile: 'makefile', gnumakefile: 'makefile',
    gemfile: 'ruby', rakefile: 'ruby', podfile: 'ruby', fastfile: 'ruby', brewfile: 'ruby',
    '.bashrc': 'bash', '.zshrc': 'bash', '.profile': 'bash', '.bash_profile': 'bash',
    '.gitconfig': 'ini', '.editorconfig': 'ini'
  };

  function hljsInstance() {
    return root.hljs || (typeof hljs !== 'undefined' ? hljs : null); // eslint-disable-line no-undef
  }

  function languageFor(fileName) {
    var engine = hljsInstance();
    if (!engine || !fileName) return null;
    var base = String(fileName).split(/[\\/]/).pop().toLowerCase();
    if (FILE_NAME_LANGUAGES[base]) return FILE_NAME_LANGUAGES[base];
    var dot = base.lastIndexOf('.');
    if (dot <= 0 || dot === base.length - 1) return null;
    var ext = base.slice(dot + 1);
    var mapped = EXTENSION_LANGUAGES[ext];
    if (mapped && engine.getLanguage(mapped)) return mapped;
    var lang = engine.getLanguage(ext);
    if (!lang || ext === 'txt' || ext === 'text' || ext === 'plaintext') return null;
    // Resolve aliases (js → javascript) to the registered name.
    var names = engine.listLanguages();
    for (var i = 0; i < names.length; i++) {
      if (engine.getLanguage(names[i]) === lang) return names[i];
    }
    return ext;
  }

  /**
   * @returns {{language: string, html: string} | null} highlight.js HTML (`<span class="hljs-…">`
   *   around tokens, everything else escaped), or null to keep the text plain.
   */
  function highlight(code, fileName) {
    var engine = hljsInstance();
    if (!engine) return null;
    var text = String(code == null ? '' : code);
    if (text.length === 0 || text.length > MAX_CHARS) return null;
    var language = languageFor(fileName);
    if (!language) return null;
    try {
      return { language: language, html: engine.highlight(text, { language: language, ignoreIllegals: true }).value };
    } catch (e) {
      return null;
    }
  }

  // ---------------------------------------------------------------------------------------------
  // Filmstrip "All files" thumbnails: a format badge on every tile and, for text / code, a snapshot
  // of the first lines. Both apps call these so the badge colours and the layout are identical.

  /** Badge colours (white text). Media badges use a neutral glass instead (see badgeFor). */
  var BADGE_GROUPS = [
    ['#B8860B', 'js mjs cjs jsx'], ['#3178C6', 'ts mts cts tsx'], ['#F05138', 'swift'],
    ['#3572A5', 'py pyi'], ['#B07219', 'java groovy gradle'], ['#7F52FF', 'kt kts'],
    ['#007D9C', 'go'], ['#B7410E', 'rs'], ['#555555', 'c h'], ['#C41E5B', 'cpp cc cxx hpp hxx hh'],
    ['#178600', 'cs csx fs fsx vb'], ['#2F6FD6', 'm mm'], ['#CC342D', 'rb gemspec podspec rake'],
    ['#5B5FA8', 'php'], ['#3B8C1A', 'sh bash zsh fish ksh command ps1 psm1 bat cmd'],
    ['#008C85', 'dart'], ['#C77700', 'sql psql mysql'], ['#E34C26', 'html htm xhtml'],
    ['#563D7C', 'css scss sass less'], ['#2F9A6C', 'vue svelte astro'],
    ['#5F6B7A', 'json jsonc json5 jsonl ndjson'], ['#0060AC', 'xml plist xaml csproj props targets xsd xsl xslt resx storyboard xib'],
    ['#CB171E', 'yaml yml'], ['#6E6E73', 'toml ini cfg conf env properties editorconfig'],
    ['#3B6FD4', 'md markdown mdx rst adoc tex'], ['#1F8A4C', 'csv tsv'],
    ['#8E8E93', 'txt text log nfo out err srt ass vtt lrc diff patch'],
    ['#D93025', 'pdf'], ['#2B579A', 'doc docx odt pages rtf'], ['#217346', 'xls xlsx ods numbers'],
    ['#D24726', 'ppt pptx odp key'], ['#6B4FBB', 'epub mobi azw3 ttf otf woff woff2 ttc'],
    ['#8E6B3E', 'zip zipx 7z rar tar gz tgz bz2 tbz2 xz txz zst tzst lz4 lzma cab iso dmg cbz cbr cb7 cbt lzh arj wim apk ipa jar'],
    ['#4A5568', 'exe msi dll app pkg deb rpm appimage bin']
  ];
  var BADGE_COLORS = {};
  BADGE_GROUPS.forEach(function (g) { g[1].split(' ').forEach(function (e) { BADGE_COLORS[e] = g[0]; }); });

  var MEDIA_EXTENSIONS = {};
  ('jpg jpeg png gif webp bmp tif tiff heic heif avif svg svgz ico icns psd tga jxl ' +
   'cr2 cr3 nef arw dng raf orf rw2 pef srw ' +
   'mp4 m4v mov mkv avi webm wmv flv mpg mpeg ts3 3gp ' +
   'mp3 m4a wav flac aac ogg oga opus aiff aif wma').split(' ').forEach(function (e) { MEDIA_EXTENSIONS[e] = true; });

  /** Short labels for extension-less files whose name tells the language. */
  var NAME_BADGES = { makefile: 'MAKE', gnumakefile: 'MAKE', gemfile: 'RB', rakefile: 'RB', podfile: 'RB',
    fastfile: 'RB', brewfile: 'RB', dockerfile: 'DOCK' };

  /**
   * @param {string} fileName
   * @param {boolean} [isText] the app treats the file as text (README, LICENSE… get "TXT")
   * @returns {{label: string, color: string|null, media: boolean} | null} null: no badge
   */
  function badgeFor(fileName, isText) {
    var base = String(fileName || '').split(/[\\/]/).pop();
    var lower = base.toLowerCase();
    var dot = lower.lastIndexOf('.');
    var ext = dot > 0 && dot < lower.length - 1 ? lower.slice(dot + 1) : '';
    if (!ext) {
      if (NAME_BADGES[lower]) return { label: NAME_BADGES[lower], color: '#6E6E73', media: false };
      return isText ? { label: 'TXT', color: BADGE_COLORS.txt, media: false } : null;
    }
    var label = ext.toUpperCase();
    if (label.length > 5) label = label.slice(0, 4);
    if (MEDIA_EXTENSIONS[ext]) return { label: label, color: null, media: true };
    return { label: label, color: BADGE_COLORS[ext] || '#6E6E73', media: false };
  }

  /**
   * Thumbnail geometry shared by both apps, in points / CSS px for a square tile of `side`: text
   * inset, the badge (a frosted pill with a colour dot, 3.5 from the bottom-left corner) and the
   * text box above it.
   */
  function thumbnailMetrics(side) {
    return {
      inset: 4, textBottom: 15, width: side - 8, height: side - 19,
      badgeInset: 3.5, badgeHeight: 11, badgeFont: 6.8, badgeDot: 4, badgeGap: 2.5, badgePadLeft: 3, badgePadRight: 4
    };
  }

  /** Width of a string in monospace cells: CJK / full-width characters take two. */
  function cells(str) {
    var n = 0;
    for (var i = 0; i < str.length; i++) {
      var c = str.charCodeAt(i);
      n += (c >= 0x1100 && (c <= 0x115F || (c >= 0x2E80 && c <= 0xA4CF) || (c >= 0xAC00 && c <= 0xD7A3) ||
        (c >= 0xF900 && c <= 0xFAFF) || (c >= 0xFE30 && c <= 0xFE4F) || (c >= 0xFF00 && c <= 0xFF60) ||
        (c >= 0xFFE0 && c <= 0xFFE6))) ? 2 : 1;
    }
    return n;
  }

  /** Cuts a string to at most `max` cells. */
  function clip(str, max) {
    var out = '';
    for (var i = 0; i < str.length; i++) {
      if (cells(out + str[i]) > max) break;
      out += str[i];
    }
    return out;
  }

  /** Greedy word wrap to `width` cells; words (and CJK runs) longer than a line are split. */
  function wrap(lines, width) {
    var out = [];
    lines.forEach(function (line) {
      var current = '';
      line.split(/(\s+)/).forEach(function (part) {
        if (!part) return;
        if (/^\s+$/.test(part)) { if (current) current += ' '; return; }
        while (cells(part) > width) {
          var room = width - cells(current);
          if (room <= 0) { out.push(current.replace(/\s+$/, '')); current = ''; room = width; }
          var head = clip(part, room);
          if (!head) head = part[0];
          current += head;
          part = part.slice(head.length);
          out.push(current.replace(/\s+$/, ''));
          current = '';
        }
        if (cells(current + part) > width && current.trim()) { out.push(current.replace(/\s+$/, '')); current = ''; }
        current += part;
      });
      out.push(current.replace(/\s+$/, ''));
    });
    return out;
  }

  /**
   * First lines of a text file laid out for a filmstrip tile. Code keeps its line breaks and
   * shrinks to the shape of the file; a short note (up to 4 lines) is word-wrapped so it is set
   * as large as the tile allows and can be read at a glance ("release notes").
   * @returns {{lines: string[], fontSize: number, lineHeight: number}}
   */
  function thumbnailLayout(text, width, height) {
    var LINE = 1.3, CELL = 0.62, MAX = 9, MIN = 3.2;
    var all = String(text == null ? '' : text).replace(/\r\n?/g, '\n').replace(/\t/g, '  ').split('\n');
    while (all.length && all[0].trim() === '') all.shift();
    var lines = all.slice(0, 16).map(function (l) { return clip(l.replace(/\s+$/, ''), 48); });
    while (lines.length && lines[lines.length - 1] === '') lines.pop();
    if (!lines.length) return { lines: [], fontSize: MAX, lineHeight: LINE };
    var size = function (ls, widthCells) {
      return Math.min(width / (Math.max(4, widthCells) * CELL), height / (ls.length * LINE), MAX);
    };
    var longest = 0;
    for (var i = 0; i < lines.length; i++) longest = Math.max(longest, cells(lines[i]));
    var best = { lines: lines, size: size(lines, Math.min(30, longest)) };
    if (lines.length <= 4) {
      for (var w = longest - 1; w >= 4; w--) {
        var wrapped = wrap(lines, w);
        if (wrapped.length > 8) break;
        var candidate = size(wrapped, w);
        if (candidate > best.size + 0.05) best = { lines: wrapped, size: candidate };
      }
    }
    var fontSize = Math.max(MIN, Math.floor(best.size * 10) / 10);
    var fit = Math.max(1, Math.floor(height / (fontSize * LINE)));
    return { lines: best.lines.slice(0, fit), fontSize: fontSize, lineHeight: LINE };
  }

  root.ParcelHighlight = {
    languageFor: languageFor, highlight: highlight, maxChars: MAX_CHARS,
    badgeFor: badgeFor, thumbnailMetrics: thumbnailMetrics, thumbnailLayout: thumbnailLayout
  };
})(typeof window !== 'undefined' ? window : this);
