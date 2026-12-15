(() => {
  'use strict';

  // =========================================================================
  // 1. RPC Bridge & i18n
  // =========================================================================
  let reqCounter = 0;
  const pendingRequests = new Map();
  let i18nStrings = {};
  let currentLang = 'zh-Hans';

  function hasWebViewBridge() {
    return !!(window.chrome && window.chrome.webview && typeof window.chrome.webview.postMessage === 'function');
  }

  function invokeHost(method, params = {}) {
    if (!hasWebViewBridge()) {
      console.warn('[ParcelZip] WebView2 bridge unavailable for:', method, params);
      return Promise.reject(new Error('WebView2 bridge unavailable'));
    }
    const id = ++reqCounter;
    return new Promise((resolve, reject) => {
      pendingRequests.set(id, { resolve, reject });
      window.chrome.webview.postMessage(JSON.stringify({ id, method, params }));
    });
  }

  function t(key, ...args) {
    let tpl = (i18nStrings && Object.prototype.hasOwnProperty.call(i18nStrings, key))
      ? i18nStrings[key]
      : key;
    if (!args.length) return tpl;

    let argIndex = 0;
    return tpl.replace(/%(?:(\d+)\$)?(?:ll|l|h)?(?:\.(\d+))?([@dufs%])/g, (match, pos, prec, spec) => {
      if (spec === '%') return '%';
      const idx = pos ? parseInt(pos, 10) - 1 : argIndex++;
      if (idx < 0 || idx >= args.length) return match;
      const val = args[idx];
      if (spec === 'f') {
        const digits = prec !== undefined ? parseInt(prec, 10) : 2;
        const num = Number(val);
        return Number.isFinite(num) ? num.toFixed(digits) : String(val ?? '');
      }
      return val === undefined || val === null ? '' : String(val);
    });
  }

  function applyStaticI18n() {
    if (currentLang) document.documentElement.lang = currentLang;
    document.querySelectorAll('[data-i18n]').forEach((el) => {
      const key = el.getAttribute('data-i18n');
      // Labels that setStableLabel already drives (zoom %, 渲染/源码) keep their live text.
      if (key && !el.dataset.stableKey) el.textContent = t(key);
    });
    // Tooltips + accessible names. Shortcuts stay language-neutral and are appended.
    document.querySelectorAll('[data-i18n-title]').forEach((el) => {
      const label = t(el.getAttribute('data-i18n-title'));
      const shortcut = el.getAttribute('data-shortcut');
      el.title = shortcut ? `${label} (${shortcut})` : label;
      // Icon-only controls get the label as their accessible name; buttons with
      // visible text keep that text as their name (WCAG 2.5.3 label-in-name).
      if ((el.tagName === 'BUTTON' || el.tagName === 'SELECT') && !el.textContent.trim()) {
        el.setAttribute('aria-label', label);
      }
    });
    // Symbol-only buttons (−, +, ✕) have visible text that is not a name; label them explicitly.
    document.querySelectorAll('[data-i18n-aria]').forEach((el) => {
      el.setAttribute('aria-label', t(el.getAttribute('data-i18n-aria')));
    });
    const searchInput = dom.searchInput;
    if (searchInput) {
      searchInput.placeholder = t('筛选文件名… (⌘F)').replace('⌘', 'Ctrl+');
    }
    renderWelcomeRecentStrip();
    const recentDd = document.getElementById('recent-dropdown');
    if (recentDd && !recentDd.classList.contains('hidden')) renderRecentDropdown();
  }

  // =========================================================================
  // 2. Utilities & Escaping
  // =========================================================================
  function escapeHtml(str) {
    return String(str ?? '')
      .replace(/&/g, '&amp;')
      .replace(/</g, '&lt;')
      .replace(/>/g, '&gt;')
      .replace(/"/g, '&quot;')
      .replace(/'/g, '&#39;');
  }

  function formatBytes(bytes) {
    const n = Number(bytes);
    if (!Number.isFinite(n) || n < 0) return '0 B';
    if (n < 1024) return `${Math.round(n)} B`;
    const units = ['B', 'KB', 'MB', 'GB', 'TB', 'PB'];
    let v = n;
    let u = 0;
    while (v >= 1024 && u < units.length - 1) {
      v /= 1024;
      u++;
    }
    return v >= 100 ? `${v.toFixed(0)} ${units[u]}` : v >= 10 ? `${v.toFixed(1)} ${units[u]}` : `${v.toFixed(2)} ${units[u]}`;
  }

  function getFileExtension(name) {
    if (!name) return '';
    const idx = name.lastIndexOf('.');
    return idx > 0 ? name.slice(idx + 1).toLowerCase() : '';
  }

  function getFileStem(name) {
    if (!name) return '';
    const idx = name.lastIndexOf('.');
    return idx > 0 ? name.slice(0, idx) : name;
  }

  function fileBaseName(path) {
    if (!path) return '';
    const norm = String(path).replace(/\\/g, '/').replace(/\/+$/, '');
    const idx = norm.lastIndexOf('/');
    return idx >= 0 ? norm.slice(idx + 1) : norm;
  }

  function debounce(fn, ms) {
    let timer = null;
    const wrapped = (...args) => {
      clearTimeout(timer);
      timer = setTimeout(() => {
        timer = null;
        fn(...args);
      }, ms);
    };
    wrapped.cancel = () => {
      if (timer !== null) {
        clearTimeout(timer);
        timer = null;
      }
    };
    return wrapped;
  }

  const MAX_VISIBLE_TOASTS = 3;
  const reducedMotionQuery = window.matchMedia('(prefers-reduced-motion: reduce)');

  function dismissToast(el) {
    if (!el || el.classList.contains('leaving')) return;
    el.classList.add('leaving');
    setTimeout(() => el.remove(), reducedMotionQuery.matches ? 0 : 180);
  }

  /** Name of the archive being browsed (the innermost one when nested), never the window title. */
  function currentArchiveLabel(st) {
    const arcs = (st.breadcrumbs || []).filter((c) => c.isArchiveFrame);
    const current = arcs[arcs.length - 1];
    if (current && current.label) return current.label;
    const fromPath = String(st.archivePath || '').split(/[\\/]/).pop();
    return fromPath || st.windowTitle || 'ParcelZip';
  }

  function showToast(message) {
    if (!message) return;
    const el = document.createElement('div');
    el.className = 'toast-pill';
    el.textContent = message;
    positionFloatingStack();
    dom.toastContainer.appendChild(el);
    const live = [...dom.toastContainer.children].filter((c) => !c.classList.contains('leaving'));
    live.slice(0, Math.max(0, live.length - MAX_VISIBLE_TOASTS)).forEach(dismissToast);
    requestAnimationFrame(() => el.classList.add('show'));
    setTimeout(() => dismissToast(el), 3200);
  }

  // Plays an element's `.is-leaving` exit animation, then hides it. Calling
  // revealAnimated() on the same element before the exit finishes cancels the
  // pending hide (and its onHidden callback), so rapid close→open is safe.
  const EXIT_ANIMATION_MS = 240;
  function hideAnimated(el, onHidden) {
    if (!el) return;
    if (el.classList.contains('hidden')) {
      el.classList.remove('is-leaving');
      if (onHidden) onHidden();
      return;
    }
    const token = (el._leaveToken = (el._leaveToken || 0) + 1);
    const finish = () => {
      if (el._leaveToken !== token) return;
      el.classList.remove('is-leaving');
      el.classList.add('hidden');
      if (onHidden) onHidden();
    };
    if (reducedMotionQuery.matches) {
      finish();
      return;
    }
    el.classList.add('is-leaving');
    setTimeout(finish, EXIT_ANIMATION_MS);
  }

  function revealAnimated(el) {
    if (!el) return;
    el._leaveToken = (el._leaveToken || 0) + 1;
    el.classList.remove('is-leaving', 'hidden');
  }

  function isHiddenOrLeaving(el) {
    return el.classList.contains('hidden') || el.classList.contains('is-leaving');
  }

  // =========================================================================
  // 3. Application State
  // =========================================================================
  const appState = {
    archive: {
      isOpen: false,
      windowTitle: 'ParcelZip',
      isEditable: false,
      canNavigateUp: false,
      canQuickRecursiveUnpack: false,
      codePage: 'auto',
      sortColumn: 'name',
      sortAscending: true,
      currentDirectoryPath: '',
      polyglotBadge: null,
      statusSummary: '',
      breadcrumbs: [],
      directoryTree: null,
      entries: []
    },
    settings: {
      theme: 'light',
      appLanguage: 'system',
      doubleClickArchiveAction: 'open_ui',
      explorerMenuStyle: 'submenu',
      detectDisguisedInExplorerMenu: true,
      skipMacJunkOnExtract: true,
      extractConflictPolicy: 'keep_both',
      revealInExplorerAfterExtract: true,
      showSidebarByDefault: true,
      showPreviewInspectorByDefault: true,
      defaultPreviewWidthFraction: 0.40
    },
    maximized: false,
    sidebarVisible: true,
    previewVisible: true,
    sidebarWidth: 224,
    previewFraction: 0.32,
    activePreset: '40',
    expandedDirs: new Set(['']),
    selectedIds: new Set(),
    primarySelectedId: null,
    lastClickedIndex: -1,
    previewData: null,
    previewGeneration: null,
    previewImageSize: null,
    previewRawMode: false,
    previewReqSeq: 0,
    thumbCache: new Map(), // entryId -> image url, or { snippet } for text / code tiles
    thumbPx: new Map(),    // entryId -> highest requested maxSize px already cached
    thumbFailed: new Set(), // entryIds skipped/uncacheable in current listing
    thumbLocked: new Set(), // encrypted entryIds waiting for a password (retried once one is known)
    thumbGen: 0,
    lightboxOpen: false,
    activeModal: null, // { type, onClose }
    dragOutLock: false,
    isNativeDraggingOut: false,
    suppressDragClickUntil: 0
  };

  // =========================================================================
  // 4. DOM References
  // =========================================================================
  const dom = {
    titlebar: document.getElementById('titlebar'),
    breadcrumbs: document.getElementById('breadcrumbs'),
    polyglotBadgeBtn: document.getElementById('polyglot-badge-btn'),
    polyglotBadgeText: document.getElementById('polyglot-badge-text'),
    disguisePopover: document.getElementById('disguise-popover'),
    btnExtractTo: document.getElementById('btn-extract-to'),
    wsBody: document.querySelector('.ws-body'),
    statusCommentBtn: document.getElementById('status-comment-btn'),
    btnThemeToggle: document.getElementById('btn-theme-toggle'),
    iconThemeSun: document.getElementById('icon-theme-sun'),
    iconThemeMoon: document.getElementById('icon-theme-moon'),
    btnSettings: document.getElementById('btn-settings'),
    winMin: document.getElementById('win-min'),
    winMax: document.getElementById('win-max'),
    winMaxIcon: document.getElementById('win-max-icon'),
    winRestoreIcon: document.getElementById('win-restore-icon'),
    winClose: document.getElementById('win-close'),

    toolbar: document.getElementById('toolbar'),
    btnToggleSidebar: document.getElementById('btn-toggle-sidebar'),
    btnNavUp: document.getElementById('btn-nav-up'),
    btnOpen: document.getElementById('btn-open'),
    btnNew: document.getElementById('btn-new'),
    btnExtractPrimary: document.getElementById('btn-extract-primary'),
    btnExtractMenu: document.getElementById('btn-extract-menu'),
    extractDropdown: document.getElementById('extract-dropdown'),
    menuExtractRecursive: document.getElementById('menu-extract-recursive'),
    menuExtractSelected: document.getElementById('menu-extract-selected'),
    btnAddFiles: document.getElementById('btn-add-files'),
    btnDeleteEntries: document.getElementById('btn-delete-entries'),
    btnTest: document.getElementById('btn-test'),
    btnRepair: document.getElementById('btn-repair'),
    searchInput: document.getElementById('search-input'),
    btnSearchClear: document.getElementById('btn-search-clear'),
    codepageSelect: document.getElementById('codepage-select'),
    layoutPresets: document.getElementById('layout-presets'),
    btnTogglePreview: document.getElementById('btn-toggle-preview'),

    welcomeView: document.getElementById('welcome-view'),
    welcomeOpenBtn: document.getElementById('welcome-open-btn'),
    welcomeNewBtn: document.getElementById('welcome-new-btn'),
    welcomeRepairBtn: document.getElementById('welcome-repair-btn'),

    workspace: document.getElementById('workspace'),
    sidebarPane: document.getElementById('sidebar-pane'),
    recursiveBanner: document.getElementById('recursive-banner'),
    nestedBanner: document.getElementById('nested-banner'),
    nestedBannerTitle: document.getElementById('nested-banner-title'),
    btnNestedOpen: document.getElementById('btn-nested-open'),
    btnNestedExtractAll: document.getElementById('btn-nested-extract-all'),
    btnQuickRecursive: document.getElementById('btn-quick-recursive'),
    dirTree: document.getElementById('dir-tree'),
    splitterLeft: document.getElementById('splitter-left'),
    filelistPane: document.getElementById('filelist-pane'),
    filelistHeader: document.getElementById('filelist-header'),
    filelistBody: document.getElementById('filelist-body'),
    filelistEmpty: document.getElementById('filelist-empty'),
    filelistEmptyText: document.getElementById('filelist-empty-text'),
    splitterRight: document.getElementById('splitter-right'),

    previewPane: document.getElementById('preview-pane'),
    previewTitle: document.getElementById('preview-title'),
    previewSubtitle: document.getElementById('preview-subtitle'),
    btnPreviewPrev: document.getElementById('btn-preview-prev'),
    btnPreviewNext: document.getElementById('btn-preview-next'),
    previewZoomControls: document.getElementById('preview-zoom-controls'),
    btnZoomOut: document.getElementById('btn-zoom-out'),
    btnZoomReset: document.getElementById('btn-zoom-reset'),
    btnZoomIn: document.getElementById('btn-zoom-in'),
    btnPreviewModeToggle: document.getElementById('btn-preview-mode-toggle'),
    btnPreviewCopy: document.getElementById('btn-preview-copy'),
    btnPreviewLightbox: document.getElementById('btn-preview-lightbox'),
    btnPreviewExternal: document.getElementById('btn-preview-external'),
    btnPreviewExtract: document.getElementById('btn-preview-extract'),
    previewStage: document.getElementById('preview-stage'),
    filmstripBar: document.getElementById('filmstrip-bar'),
    filmstripTrack: document.getElementById('filmstrip-track'),
    previewMetadataFooter: document.getElementById('preview-metadata-footer'),

    statusSummary: document.getElementById('status-summary'),
    statusSelection: document.getElementById('status-selection'),
    statusEditablePill: document.getElementById('status-editable-pill'),

    progressBanner: document.getElementById('progress-banner'),
    progressTitle: document.getElementById('progress-title'),
    progressSpeed: document.getElementById('progress-speed'),
    progressEta: document.getElementById('progress-eta'),
    progressPct: document.getElementById('progress-pct'),
    progressFill: document.getElementById('progress-fill'),
    progressItem: document.getElementById('progress-item'),
    btnProgressCancel: document.getElementById('btn-progress-cancel'),

    toastContainer: document.getElementById('toast-container'),
    contextMenu: document.getElementById('context-menu'),

    lightbox: document.getElementById('lightbox'),
    lightboxName: document.getElementById('lightbox-name'),
    lightboxCounter: document.getElementById('lightbox-counter'),
    lightboxMeta: document.getElementById('lightbox-meta'),
    lightboxZoomControls: document.getElementById('lightbox-zoom-controls'),
    lbZoomOut: document.getElementById('lb-zoom-out'),
    lbZoomReset: document.getElementById('lb-zoom-reset'),
    lbZoomIn: document.getElementById('lb-zoom-in'),
    lbModeToggle: document.getElementById('lb-mode-toggle'),
    lbExternal: document.getElementById('lb-external'),
    lbExtract: document.getElementById('lb-extract'),
    lbClose: document.getElementById('lb-close'),
    lbPrev: document.getElementById('lb-prev'),
    lbNext: document.getElementById('lb-next'),
    lightboxStage: document.getElementById('lightbox-stage'),
    lightboxFilmstripBar: document.getElementById('lightbox-filmstrip-bar'),
    lightboxFilmstripTrack: document.getElementById('lightbox-filmstrip-track'),

    modalBackdrop: document.getElementById('modal-backdrop'),
    modalContainer: document.getElementById('modal-container')
  };

  // =========================================================================
  // 5. Theme Management (Pure macOS White Default + Graphite Dark)
  // =========================================================================
  const darkMediaQuery = window.matchMedia('(prefers-color-scheme: dark)');

  let themeBooted = false;
  function resolveEffectiveTheme(pref) {
    if (pref === 'dark') return 'dark';
    if (pref === 'light') return 'light';
    return darkMediaQuery.matches ? 'dark' : 'light';
  }

  let themeTransitionTimer = null;
  function applyTheme(pref) {
    const mode = pref || 'light';
    appState.settings.theme = mode;
    const effective = resolveEffectiveTheme(mode);
    const root = document.documentElement;
    // Cross-fade only real theme flips after boot (init applies the saved theme
    // instantly, so a dark-mode user never sees a light→dark flash on launch).
    if (themeBooted && root.getAttribute('data-theme') !== effective && !reducedMotionQuery.matches) {
      root.classList.add('theme-transition');
      clearTimeout(themeTransitionTimer);
      themeTransitionTimer = setTimeout(() => root.classList.remove('theme-transition'), 380);
    }
    root.setAttribute('data-theme', effective);
    const isDark = effective === 'dark';
    dom.iconThemeSun.classList.toggle('hidden', !isDark);
    dom.iconThemeMoon.classList.toggle('hidden', isDark);
  }

  darkMediaQuery.addEventListener('change', (e) => {
    if (appState.settings.theme === 'system') {
      applyTheme('system');
      // The native title bar does not follow the page; tell the host to repaint it.
      if (hasWebViewBridge()) invokeHost('syncChromeTheme', { theme: e.matches ? 'dark' : 'light', dark: !!e.matches }).catch(() => {});
    }
  });

  // =========================================================================
  // 6. SVG File Icons
  // =========================================================================
  function getEntryIconSvg(entry) {
    const ft = entry.isDirectory ? 'dir' : (entry.fileType || 'other');
    switch (ft) {
      case 'dir':
        return `<svg class="file-icon" viewBox="0 0 20 20" fill="none"><path d="M2.5 5.5A1.75 1.75 0 0 1 4.25 3.75H8l1.6 1.75h6.15A1.75 1.75 0 0 1 17.5 7.25v7.5a1.75 1.75 0 0 1-1.75 1.75H4.25A1.75 1.75 0 0 1 2.5 14.75V5.5Z" fill="#3B9EFF" fill-opacity="0.22" stroke="#007AFF" stroke-width="1.4" stroke-linejoin="round"/></svg>`;
      case 'image':
        return `<svg class="file-icon" viewBox="0 0 20 20" fill="none"><rect x="2.75" y="3.5" width="14.5" height="13" rx="2.5" fill="#34C759" fill-opacity="0.14" stroke="#248A3D" stroke-width="1.35"/><circle cx="7.25" cy="7.75" r="1.4" fill="#248A3D"/><path d="M3.5 14.5L7.6 10.6L10.8 13.5L13.3 11.2L16.5 14.5" stroke="#248A3D" stroke-width="1.35" stroke-linecap="round" stroke-linejoin="round"/></svg>`;
      case 'video':
        return `<svg class="file-icon" viewBox="0 0 20 20" fill="none"><rect x="2.75" y="4" width="14.5" height="12" rx="2.5" fill="#AF52DE" fill-opacity="0.14" stroke="#9B30D9" stroke-width="1.35"/><path d="M8.5 7.5L13 10L8.5 12.5V7.5Z" fill="#9B30D9"/></svg>`;
      case 'audio':
        return `<svg class="file-icon" viewBox="0 0 20 20" fill="none"><path d="M8 14.2V5.5L15.5 4V12.7" stroke="#FF2D55" stroke-width="1.4" stroke-linecap="round" stroke-linejoin="round"/><circle cx="6.2" cy="14.5" r="2" fill="#FF2D55" fill-opacity="0.2" stroke="#FF2D55" stroke-width="1.35"/><circle cx="13.7" cy="13" r="2" fill="#FF2D55" fill-opacity="0.2" stroke="#FF2D55" stroke-width="1.35"/></svg>`;
      case 'pdf':
        return `<svg class="file-icon" viewBox="0 0 20 20" fill="none"><path d="M5 2.75h6.5L15.5 6.75V16A1.25 1.25 0 0 1 14.25 17.25H5.75A1.25 1.25 0 0 1 4.5 16V4A1.25 1.25 0 0 1 5.75 2.75Z" fill="#FF3B30" fill-opacity="0.13" stroke="#D70015" stroke-width="1.35" stroke-linejoin="round"/><path d="M7 11.5h6M7 14h4" stroke="#D70015" stroke-width="1.3" stroke-linecap="round"/></svg>`;
      case 'markdown':
      case 'text':
        return `<svg class="file-icon" viewBox="0 0 20 20" fill="none"><path d="M5.5 2.75h6L15.5 6.75V16A1.25 1.25 0 0 1 14.25 17.25H5.75A1.25 1.25 0 0 1 4.5 16V4A1.25 1.25 0 0 1 5.75 2.75Z" fill="#5856D6" fill-opacity="0.12" stroke="#5856D6" stroke-width="1.35" stroke-linejoin="round"/><path d="M7.2 9.5h5.6M7.2 12.2h5.6M7.2 14.8h3.4" stroke="#5856D6" stroke-width="1.25" stroke-linecap="round"/></svg>`;
      case 'subtitle':
        return `<svg class="file-icon" viewBox="0 0 20 20" fill="none"><rect x="2.75" y="4.25" width="14.5" height="11.5" rx="2.5" fill="#007AFF" fill-opacity="0.12" stroke="#007AFF" stroke-width="1.35"/><path d="M5.75 9.5H11M12.75 9.5H14.25M5.75 12.5H8.5M10.25 12.5H14.25" stroke="#007AFF" stroke-width="1.4" stroke-linecap="round"/></svg>`;
      case 'archive':
        return `<svg class="file-icon" viewBox="0 0 20 20" fill="none"><rect x="3" y="3.5" width="14" height="13" rx="2.6" fill="#FF9500" fill-opacity="0.15" stroke="#C25E00" stroke-width="1.35"/><path d="M10 3.5V10.5" stroke="#C25E00" stroke-width="1.4" stroke-dasharray="1.8 1.8"/><rect x="8.1" y="9.8" width="3.8" height="3.2" rx="0.9" fill="#C25E00"/></svg>`;
      default:
        return `<svg class="file-icon" viewBox="0 0 20 20" fill="none"><path d="M5.75 2.75h5.75L15.5 6.75V16A1.25 1.25 0 0 1 14.25 17.25H5.75A1.25 1.25 0 0 1 4.5 16V4A1.25 1.25 0 0 1 5.75 2.75Z" fill="var(--bg-pill)" stroke="var(--text-tertiary)" stroke-width="1.35" stroke-linejoin="round"/></svg>`;
    }
  }

  // =========================================================================
  // 7. Layout, Splitters & Presets
  // =========================================================================
  // Script-driven motion uses the macOS PZMotion curves so both apps move alike:
  // smooth = .smooth(duration: 0.34), snappy = .snappy(duration: 0.26).
  const MOTION = {
    smooth: { duration: 340, easing: 'cubic-bezier(0.32, 0.72, 0, 1)' },
    snappy: { duration: 260, easing: 'cubic-bezier(0.2, 0.9, 0.25, 1)' },
  };
  function motionAllowed() {
    try { return !window.matchMedia('(prefers-reduced-motion: reduce)').matches; } catch { return true; }
  }
  // Panes open and close by animating their width, like the macOS split view: the content keeps its
  // full width and slides with the pane edge, and the divider line travels with that edge.
  const PANE_EASE = MOTION.smooth.easing;
  const PANE_MS = MOTION.smooth.duration;

  function paneMotionAllowed() {
    if (document.getElementById('workspace')?.classList.contains('hidden')) return false;
    return motionAllowed();
  }

  function paneWidthNow(pane) {
    return pane.classList.contains('hidden') ? 0 : pane.getBoundingClientRect().width;
  }

  function stopPaneAnimation(pane) {
    pane._pzAnim?.cancel();
    pane._pzSplitAnim?.cancel();
    pane._pzAnim = null;
    pane._pzSplitAnim = null;
    pane.classList.remove('pane-animating', 'pane-sliding');
    pane.style.removeProperty('--pane-w');
  }

  function capturePaneMotion(pane, splitter) {
    const wasShown = pane._pzShown ?? !pane.classList.contains('hidden');
    return {
      wasShown,
      width: paneWidthNow(pane),
      contentWidth: pane.style.getPropertyValue('--pane-w'),
      opacity: pane._pzSplitAnim ? Number(getComputedStyle(splitter).opacity) : (wasShown ? 1 : 0),
    };
  }

  function setPaneShown(pane, splitter, visible) {
    stopPaneAnimation(pane);
    pane._pzShown = visible;
    pane.classList.toggle('hidden', !visible);
    splitter.classList.toggle('hidden', !visible);
  }

  function isPaneAnimating() {
    return !!(dom.previewPane?._pzAnim || dom.sidebarPane?._pzAnim);
  }

  function animatePane(pane, splitter, visible, from, toWidth) {
    if (Math.abs(toWidth - from.width) < 1) return;

    pane.classList.remove('hidden');
    splitter.classList.remove('hidden');
    pane.classList.add('pane-animating');
    if (visible !== from.wasShown || from.contentWidth) {
      const contentWidth = visible ? `${toWidth}px` : from.contentWidth || `${from.width}px`;
      pane.style.setProperty('--pane-w', contentWidth);
      pane.classList.add('pane-sliding');
      // Reversing mid-flight continues from the current divider opacity.
      pane._pzSplitAnim = splitter.animate(
        [{ opacity: from.opacity }, { opacity: visible ? 1 : 0 }],
        { duration: PANE_MS, easing: visible ? 'cubic-bezier(0, 0, 0.2, 1)' : 'cubic-bezier(0.6, 0, 1, 1)', fill: 'forwards' });
    }
    const anim = pane.animate(
      [{ width: `${from.width}px` }, { width: `${toWidth}px` }],
      { duration: PANE_MS, easing: PANE_EASE, fill: 'forwards' });
    pane._pzAnim = anim;
    anim.onfinish = () => {
      if (pane._pzAnim !== anim) return;
      setPaneShown(pane, splitter, visible);
      if (pane === dom.previewPane && !visible) pauseHiddenPreview();
      if (!isPaneAnimating()) {
        finishPaneGridSlide();
      }
    };
  }

  let paneGridSlideCleanup = null;
  function finishPaneGridSlide() {
    if (paneGridSlideCleanup) {
      paneGridSlideCleanup();
      paneGridSlideCleanup = null;
    }
    if (browserView.mode === 'grid') {
      renderFileList();
    }
  }

  function captureGridLocalRects() {
    const body = dom.filelistBody;
    const rects = new Map();
    if (browserView.mode !== 'grid' || !body) return rects;
    const bodyRect = body.getBoundingClientRect();
    for (const row of body.querySelectorAll('.file-row[data-mode="grid"]')) {
      if (!row.dataset.id) continue;
      const r = row.getBoundingClientRect();
      rects.set(row.dataset.id, { x: r.left - bodyRect.left, y: r.top - bodyRect.top });
    }
    return rects;
  }

  function computeTargetGridClientWidth(widths) {
    const body = dom.filelistBody;
    const wsRect = dom.workspace.getBoundingClientRect();
    const padL = appState.sidebarVisible ? 0 : 8;
    const padR = 8;
    const sideTotal = appState.sidebarVisible ? (widths[0] + SPLITTER_WIDTH) : 0;
    const prevTotal = appState.previewVisible ? (widths[1] + SPLITTER_WIDTH) : 0;
    const scrollbarW = Math.max(0, body.offsetWidth - body.clientWidth);
    // 2px accounts for #ws-panel's 1px left + 1px right border.
    return Math.max(120, wsRect.width - padL - padR - sideTotal - 2 - prevTotal - scrollbarW);
  }

  function startSimultaneousGridSlide(beforeRects, targetClientWidth) {
    if (paneGridSlideCleanup) { paneGridSlideCleanup(); paneGridSlideCleanup = null; }
    if (browserView.mode !== 'grid' || !beforeRects.size) return;
    const body = dom.filelistBody;
    const targetCols = Math.max(1, Math.floor((targetClientWidth - 12) / (browserView.side + 22)));
    const cs = getComputedStyle(body);
    const padX = (parseFloat(cs.paddingLeft) || 0) + (parseFloat(cs.paddingRight) || 0);
    const colGap = parseFloat(cs.columnGap) || 0;
    const colPx = Math.max(40, (targetClientWidth - padX - Math.max(0, targetCols - 1) * colGap) / targetCols);

    // Lock track widths to the final target pixels so cards never rubber-band stretch/squish
    // while the sidebar or preview pane slides over 220ms.
    body.style.overflowX = 'hidden';
    body.style.gridTemplateColumns = `repeat(${targetCols}, ${colPx.toFixed(2)}px)`;
    renderFileList({ overrideWidth: targetClientWidth });

    const nextBodyRect = body.getBoundingClientRect();
    const animated = [];
    for (const row of body.querySelectorAll('.file-row[data-mode="grid"]')) {
      const prev = beforeRects.get(row.dataset.id);
      if (!prev) {
        row.style.transition = 'none';
        row.style.opacity = '0';
        row.style.transform = 'scale(0.96)';
        animated.push({ row, fade: true });
        continue;
      }
      const r = row.getBoundingClientRect();
      const dx = prev.x - (r.left - nextBodyRect.left);
      const dy = prev.y - (r.top - nextBodyRect.top);
      if (Math.abs(dx) < 0.5 && Math.abs(dy) < 0.5) continue;
      row.style.transition = 'none';
      if (Math.abs(dy) >= 20 || Math.abs(dx) >= colPx * 0.55) {
        // Card wrapped onto a different row or shifted across a neighbor's column: fade-settle
        // cleanly in its new slot instead of crossing over neighboring cards mid-flight.
        const nudgeY = Math.abs(dy) >= 20 ? (dy > 0 ? 8 : -8) : 0;
        row.style.opacity = '0';
        row.style.transform = `translate3d(0, ${nudgeY}px, 0) scale(0.97)`;
        animated.push({ row, fade: true });
      } else {
        row.style.transform = `translate3d(${dx.toFixed(1)}px, 0, 0)`;
        animated.push({ row, fade: false });
      }
    }

    if (animated.length) {
      void body.offsetWidth;
      for (const item of animated) {
        item.row.style.transition = item.fade
          ? `transform ${PANE_MS}ms ${PANE_EASE}, opacity ${PANE_MS}ms ${PANE_EASE}`
          : `transform ${PANE_MS}ms ${PANE_EASE}`;
        item.row.style.transform = '';
        if (item.fade) item.row.style.opacity = '';
      }
    }

    const cleanup = () => {
      clearTimeout(safetyTimer);
      body.style.gridTemplateColumns = '';
      body.style.overflowX = '';
      for (const item of animated) {
        item.row.style.transition = '';
        item.row.style.transform = '';
        item.row.style.opacity = '';
      }
      if (paneGridSlideCleanup === cleanup) paneGridSlideCleanup = null;
    };
    const safetyTimer = setTimeout(cleanup, PANE_MS + 80);
    paneGridSlideCleanup = cleanup;
  }

  // The preview width is a share of the workspace, but never more than what is left once the
  // sidebar and the file list's minimum width have their room; otherwise it runs past the window.
  const FILE_LIST_MIN_WIDTH = 240;
  // Preview share of the panel body, same bounds as the macOS split view.
  const PREVIEW_MIN = 0.20;
  const PREVIEW_MAX = 0.76;
  const clampPreviewFraction = (f) => Math.max(PREVIEW_MIN, Math.min(PREVIEW_MAX, f));
  const SPLITTER_WIDTH = 5;
  // The preview's share is measured against the panel body that holds the list and the preview.
  function panelBodyWidth() {
    const body = dom.wsBody?.getBoundingClientRect().width;
    if (body) return body;
    const ws = dom.workspace.getBoundingClientRect().width || window.innerWidth;
    return ws - (appState.sidebarVisible ? appState.sidebarWidth + SPLITTER_WIDTH : 0);
  }

  function previewPercentToApply() {
    const ws = panelBodyWidth();
    const room = ws - FILE_LIST_MIN_WIDTH - SPLITTER_WIDTH;
    const frac = Math.min(appState.previewFraction, Math.max(PREVIEW_MIN, room / Math.max(1, ws)));
    return Math.round(frac * 1000) / 10;
  }

  function pauseHiddenPreview() {
    dom.previewStage.querySelectorAll('video, audio').forEach(media => media.pause());
  }

  function togglePreviewPane() {
    if (browserView.mode === 'gallery') { switchView('grid', true); return; }
    appState.previewVisible = !appState.previewVisible;
    if (browserView.mode === 'grid') saveViewPref('preview', appState.previewVisible);
    // Do not reload or flash a spinner when the exact same entry is already rendered in the stage.
    const sameLoaded = appState.previewData?.entryId === appState.primarySelectedId &&
      appState.previewGeneration === appState.archive.listingGeneration &&
      dom.previewStage.children.length > 0;
    if (appState.previewVisible && appState.primarySelectedId && !sameLoaded) {
      loadEntryPreview(appState.primarySelectedId);
    }
    updatePaneVisibility({ animate: true });
  }

  function updatePaneVisibility(opts = {}) {
    const animate = !!opts.animate && paneMotionAllowed();
    const panes = [
      [dom.sidebarPane, dom.splitterLeft, appState.sidebarVisible],
      [dom.previewPane, dom.splitterRight, appState.previewVisible],
    ];
    const from = animate ? panes.map(([pane, splitter]) => capturePaneMotion(pane, splitter)) : null;
    const beforeGridRects = (animate && browserView.mode === 'grid') ? captureGridLocalRects() : null;

    dom.btnToggleSidebar.classList.toggle('active', appState.sidebarVisible);
    dom.btnTogglePreview.classList.toggle('active', appState.previewVisible);
    document.getElementById('app')?.classList.toggle('sidebar-collapsed', !appState.sidebarVisible);

    dom.sidebarPane.style.width = `${appState.sidebarWidth}px`;
    dom.previewPane.style.width = `${previewPercentToApply()}%`;

    for (const [pane, splitter, visible] of panes) {
      if (!animate && pane._pzAnim && visible === pane._pzShown) continue;
      // When animating a pane closed, keep it mounted until animatePane's onfinish hides it so
      // we never flash display:none (which resets scroll positions and reloads iframes).
      if (animate && !visible && from && panes.some(([p]) => p === pane)) {
        const idx = panes.findIndex(([p]) => p === pane);
        if (from[idx]?.wasShown) {
          stopPaneAnimation(pane);
          pane._pzShown = false;
          continue;
        }
      }
      setPaneShown(pane, splitter, visible);
    }
    if (from) {
      // Measure final widths before animating either pane (a closing pane targets 0).
      const widths = panes.map(([pane, , visible]) => (visible ? paneWidthNow(pane) : 0));
      const anyMoving = widths.some((w, i) => Math.abs(w - from[i].width) >= 1);
      if (anyMoving && beforeGridRects && beforeGridRects.size) {
        startSimultaneousGridSlide(beforeGridRects, computeTargetGridClientWidth(widths));
      }
      panes.forEach(([pane, splitter, visible], i) => animatePane(pane, splitter, visible, from[i], widths[i]));
    }

    if (!appState.previewVisible && !dom.previewPane._pzAnim) pauseHiddenPreview();
    dom.layoutPresets.querySelectorAll('.seg-btn').forEach((btn) => {
      btn.classList.toggle('active', btn.dataset.preset === appState.activePreset);
    });

    if (appState.previewVisible && appState.archive.isOpen) {
      scheduleFilmstripRender(false);
    } else if (browserView.mode === 'grid') {
      scheduleVisibleThumbnailLoad();
    } else if (!appState.previewVisible && !appState.lightboxOpen) {
      cancelPendingThumbnails();
    }
  }

  // Widths the user dragged to (or picked from a preset) survive restarts.
  function saveLayout() {
    try { localStorage.setItem('pz-layout', JSON.stringify({ sidebar: appState.sidebarWidth, preview: appState.previewFraction })); } catch { }
  }
  function readLayout() {
    try { return JSON.parse(localStorage.getItem('pz-layout') || 'null'); } catch { return null; }
  }
  // 0.38 and 0.32 were older built-in defaults, so upgrade them smoothly to the roomier 0.40 standard width.
  function defaultPreviewFraction() {
    const f = Number(appState.settings.defaultPreviewWidthFraction);
    return (Math.abs(f - 0.38) < 1e-6 || Math.abs(f - 0.32) < 1e-6) ? 0.40 : f;
  }
  function restoreLayout() {
    try {
      const v = readLayout();
      if (!v) return;
      if (Number.isFinite(v.preview)) {
        const p = Math.abs(v.preview - 0.32) < 1e-6 ? 0.40 : v.preview;
        appState.previewFraction = clampPreviewFraction(p);
      }
      if (Number.isFinite(v.sidebar)) { appState.sidebarWidth = Math.max(160, Math.min(420, v.sidebar)); dom.sidebarPane.style.width = `${appState.sidebarWidth}px`; }
      updatePaneVisibility();
    } catch { }
  }

  function applyLayoutPreset(preset) {
    appState.activePreset = preset;
    if (preset === '26') {
      appState.previewVisible = true;
      appState.previewFraction = 0.26;
    } else if (preset === '40') {
      appState.previewVisible = true;
      appState.previewFraction = 0.40;
    } else if (preset === '55') {
      appState.previewVisible = true;
      appState.previewFraction = 0.55;
    } else if (preset === '72') {
      appState.previewVisible = true;
      appState.previewFraction = 0.72;
    } else if (preset === 'focus') {
      appState.sidebarVisible = false;
      appState.previewVisible = true;
      appState.previewFraction = PREVIEW_MAX;
    }
    updatePaneVisibility({ animate: true });
  }

  function setupSplitters() {
    let dragging = null; // 'left' | 'right'
    let startX = 0;
    let startWidth = 0;

    function onMouseMove(e) {
      if (!dragging) return;
      if (dragging === 'left') {
        const nextW = Math.max(160, Math.min(420, startWidth + (e.clientX - startX)));
        appState.sidebarWidth = nextW;
        dom.sidebarPane.style.width = `${nextW}px`;
      } else if (dragging === 'right') {
        const dx = startX - e.clientX;
        const bodyWidth = panelBodyWidth();
        const maxPx = Math.min(bodyWidth * PREVIEW_MAX, bodyWidth - FILE_LIST_MIN_WIDTH - SPLITTER_WIDTH);
        const nextPx = Math.max(260, Math.min(maxPx, startWidth + dx));
        appState.previewFraction = clampPreviewFraction(nextPx / Math.max(1, bodyWidth));
        appState.activePreset = '';
        dom.previewPane.style.width = `${(appState.previewFraction * 100).toFixed(2)}%`;
        dom.layoutPresets.querySelectorAll('.seg-btn').forEach((b) => b.classList.remove('active'));
      }
    }

    function onMouseUp() {
      if (!dragging) return;
      saveLayout();
      dom.splitterLeft.classList.remove('dragging');
      dom.splitterRight.classList.remove('dragging');
      document.body.style.cursor = '';
      dragging = null;
      window.removeEventListener('mousemove', onMouseMove);
      window.removeEventListener('mouseup', onMouseUp);
    }

    [dom.splitterLeft, dom.splitterRight].forEach((el) => {
      el.addEventListener('mousedown', (e) => {
        e.preventDefault();
        dragging = el.dataset.splitter;
        startX = e.clientX;
        startWidth = dragging === 'left'
          ? dom.sidebarPane.getBoundingClientRect().width
          : dom.previewPane.getBoundingClientRect().width;
        el.classList.add('dragging');
        document.body.style.cursor = 'col-resize';
        window.addEventListener('mousemove', onMouseMove);
        window.addEventListener('mouseup', onMouseUp);
      });
    });

    // Responsive column compaction on filelist pane
    if (typeof ResizeObserver !== 'undefined') {
      const ro = new ResizeObserver((entries) => {
        for (const ent of entries) {
          const w = ent.contentRect.width;
          dom.filelistPane.classList.toggle('compact', w < 360);
          dom.filelistPane.classList.toggle('medium', w >= 360 && w < 520);
          dom.filelistPane.classList.toggle('snug', w >= 520 && w < 680);
          applyColumnVisibility();
          requestAnimationFrame(fitBreadcrumbs);
        }
        positionFloatingStack();
      });
      ro.observe(dom.filelistPane);
    }
    window.addEventListener('resize', positionFloatingStack);
    // Re-fit the preview share when the window gets narrower or wider (no animation while resizing).
    let refitFrame = 0;
    window.addEventListener('resize', () => {
      cancelAnimationFrame(refitFrame);
      refitFrame = requestAnimationFrame(() => {
        if (appState.previewVisible) dom.previewPane.style.width = `${previewPercentToApply()}%`;
      });
    });
  }

  // Toasts and the task card centre on the file list column while an archive is open
  // (the whole window on the welcome screen). The observer above fires on every frame of a
  // pane slide or splitter drag, so the stack follows the column as it moves.
  function positionFloatingStack() {
    const stack = document.getElementById('floating-stack');
    if (!stack) return;
    const workspaceShown = !document.getElementById('workspace')?.classList.contains('hidden');
    const anchor = dom.workspace.classList.contains('gallery') ? dom.previewPane : dom.filelistPane;
    const r = workspaceShown ? anchor.getBoundingClientRect() : null;
    if (r && r.width > 0) {
      const vw = window.innerWidth || 800;
      const maxW = Math.min(vw - 32, Math.max(260, Math.round(r.width - 24)));
      const half = Math.ceil(maxW / 2);
      const center = Math.max(half + 16, Math.min(vw - half - 16, Math.round(r.left + r.width / 2)));
      stack.style.left = `${center}px`;
      stack.style.setProperty('--float-max', `${maxW}px`);
    } else {
      stack.style.left = '';
      stack.style.removeProperty('--float-max');
    }
  }

  // =========================================================================
  // 8. State Rendering (Titlebar, Breadcrumbs, Sidebar Tree, File List, Status)
  // =========================================================================
  // Keep manual overrides private to the current document, never store archive paths.
  const browserView = { mode: 'list', overrides: new Map(), positions: new Map(), offsets: new Map(), listPreview: true };
  function viewPref(key, fallback) {
    try { return localStorage.getItem('pz-view-' + key) ?? fallback; } catch { return fallback; }
  }
  function saveViewPref(key, value) {
    try { localStorage.setItem('pz-view-' + key, String(value)); } catch {}
  }
  function preferredLayout(key, entries) {
    if (browserView.overrides.has(key)) return browserView.overrides.get(key);
    const policy = viewPref('policy', 'auto');
    if (policy === 'list' || policy === 'grid') return policy;
    if (policy === 'last') return viewPref('last', 'list');
    let files = 0, images = 0;
    for (const entry of entries) {
      if (entry.isDirectory) continue;
      files++;
      if (entry.fileType === 'image') images++;
    }
    return files >= 4 && images * 10 >= files * 7 ? 'grid' : 'list';
  }

  let lastDirKey = '';
  let entryPositions = new Map();
  const fileRowHeight = 40; // keep in sync with .file-row and .file-group-header height in design.css
  const LIST_TOP_PADDING = 4;
  const fileRowOverscan = 10;
  let renderedRows = { entries: null, first: -1, end: -1, columns: 1, mode: 'list', side: 128 };
  let fileListUpdate = 0;

  function getThumbCached(id) {
    if (!appState.thumbCache.has(id)) return undefined;
    const val = appState.thumbCache.get(id);
    // True LRU promotion on read
    appState.thumbCache.delete(id);
    appState.thumbCache.set(id, val);
    return val;
  }

  // A listing owns its own page cache. Never merge a late page into a new sort,
  // search or archive, even if the two listings have identical row IDs.
  let detailCache = null;

  function entryAt(index) {
    if (detailCache && index != null) {
      const start = index - index % detailCache.size;
      const page = detailCache.pages.get(start);
      if (page?.[index - start]) return page[index - start];
    }
    return appState.archive.entries?.[index];
  }

  function findArchiveEntry(id) {
    return entryAt(entryPositions.get(id));
  }

  function requestDetails(index) {
    const cache = detailCache;
    if (!cache || index == null) return;
    const start = index - index % cache.size;
    if (cache.pages.has(start)) {
      const page = cache.pages.get(start);
      cache.pages.delete(start);
      cache.pages.set(start, page);
      return;
    }
    if (cache.pending.has(start)) return cache.pending.get(start);
    const request = invokeHost('listingPage', {id: cache.id, start}).then(page => {
      if (cache !== detailCache || !page) return;
      cache.pages.set(start, page);
      if (cache.pages.size > 8) cache.pages.delete(cache.pages.keys().next().value);
      if (renderedRows.mode === 'list' && start < renderedRows.end && start + cache.size > renderedRows.first) {
        renderedRows.entries = null;
        scheduleFileListUpdate();
      }
    }).catch(handleHostError).finally(() => cache.pending.delete(start));
    cache.pending.set(start, request);
    return request;
  }

  let pendingListing = null;

  function receiveListingChunk({id, offset, entries}) {
    if (offset === 0) pendingListing = {id, entries: []};
    if (pendingListing?.id !== id || pendingListing.entries.length !== offset) return;
    // Expand the sparse index as each chunk arrives, before publishing the list.
    for (const entry of entries) {
      entry.name ??= entry.id;
      entry.normalizedPath ??= entry.id;
      entry.path ??= entry.id;
      entry.isDirectory ??= false;
      entry.isEncrypted ??= false;
      entry.isKnownArchive ??= false;
      entry.isPotentiallyNestedArchive ??= false;
    }
    pendingListing.entries.push(...entries);
  }

  function handleStateUpdate(newState) {
    if (!newState) return;
    if (newState.listingId) {
      const {listingId, listingCount, pageSize, ...state} = newState;
      if (pendingListing?.id !== listingId || pendingListing.entries.length !== listingCount) return;
      newState = {...state, entries: pendingListing.entries};
      detailCache = {id: listingId, size: pageSize, pages: new Map(), pending: new Map()};
      pendingListing = null;
    } else if (Object.hasOwn(newState, 'entries')) {
      detailCache = null;
      pendingListing = null;
    }
    const oldScope = appState.archive.imageScope || 0;
    const changedListing = Object.hasOwn(newState, 'listingGeneration') &&
      appState.archive.listingGeneration !== newState.listingGeneration;
    const previousPosition = { ids: [...appState.selectedIds], primary: appState.primarySelectedId,
      anchor: appState.archive.entries?.[appState.lastClickedIndex]?.id, y: dom.filelistBody.scrollTop };
    const prevOpen = appState.archive.isOpen;
    const oldDirectory = appState.archive.currentDirectoryPath;
    const oldArchivePath = appState.archive.archivePath;
    const anchor = appState.archive.entries?.[appState.lastClickedIndex]?.id;
    appState.archive = { ...appState.archive, ...newState };
    const st = appState.archive;
    document.getElementById('solid-control').classList.toggle('hidden', !st.isSolid);
    if (changedListing) {
      browserView.customDirectory = false;
      document.getElementById('solid-thumbs').checked = false;
      cancelPendingThumbnails();
      appState.thumbCache.clear();
      appState.thumbPx.clear();
      appState.thumbFailed.clear();
      appState.thumbLocked.clear();
      renderedRows.entries = null;
    }
    document.getElementById('image-scope').value = st.imageScope || 0;
    document.getElementById('view-toggle').classList.toggle('active', !!st.imageScope);
    if (st.isOpen && !st.isNested && st.archivePath && oldArchivePath !== st.archivePath && viewPref('remember', '1') === '1') {
      saveViewPref('recent', JSON.stringify([st.archivePath, ...recentPaths().filter(p => p !== st.archivePath)].slice(0, 10)));
      const tsMap = recentTimes();
      tsMap[st.archivePath] = Date.now();
      saveViewPref('recentTs', JSON.stringify(tsMap));
      renderWelcomeRecentStrip();
    }
    const archiveChanged = oldArchivePath !== st.archivePath;
    const directoryChanged = archiveChanged || oldDirectory !== st.currentDirectoryPath;
    if (archiveChangedForTabs(oldArchivePath, st, oldDirectory)) {
      typeView.tab = 'all';
      typeView.collapsed.clear();
      typeView.layoutFor = null;
    }
    if (Object.hasOwn(newState, 'entries')) {
      st.entries = arrangeEntries(newState.entries);
      if (typeView.tab !== 'all' && !st.entries.length && typeView.hostEntries.length) {
        typeView.tab = 'all';
        st.entries = arrangeEntries(typeView.hostEntries);
      }
      entryPositions = new Map();
      (st.entries || []).forEach((entry, index) => {
        if (!entryPositions.has(entry.id)) entryPositions.set(entry.id, index);
      });
      appState.lastClickedIndex = directoryChanged ? -1 : (entryPositions.get(anchor) ?? -1);
    }
    const scopeChanged = oldScope !== (st.imageScope || 0);
    if (archiveChanged) {
      appState.selectedIds.clear();
      if (typeof sendSearch?.cancel === 'function') sendSearch.cancel();
    }
    if (Object.hasOwn(newState, 'searchQuery') && dom.searchInput) {
      const hostQuery = String(st.searchQuery || '');
      if (archiveChanged || (!hostQuery && dom.searchInput.value && document.activeElement !== dom.searchInput)) {
        dom.searchInput.value = hostQuery;
        document.getElementById('search-box')?.classList.toggle('open', !!hostQuery);
      }
    }

    document.title = st.windowTitle || 'ParcelZip';

    // Toggle Welcome vs Workspace
    dom.welcomeView.classList.toggle('hidden', !!st.isOpen);
    dom.toolbar.classList.toggle('hidden', !st.isOpen);
    dom.workspace.classList.toggle('hidden', !st.isOpen);

    // Apply default pane visibility when transitioning from closed -> open
    if (!prevOpen && st.isOpen) {
      appState.sidebarVisible = appState.settings.showSidebarByDefault !== false;
      appState.previewVisible = appState.settings.showPreviewInspectorByDefault !== false;
      const frac = defaultPreviewFraction();
      if (Number.isFinite(frac) && frac >= PREVIEW_MIN && frac <= PREVIEW_MAX) {
        appState.previewFraction = frac;
      }
      // A width the user dragged to wins over the default.
      const saved = readLayout();
      if (saved && Number.isFinite(saved.preview)) appState.previewFraction = clampPreviewFraction(saved.preview);
      updatePaneVisibility();
    }

    renderBreadcrumbs();
    renderPolyglotBadge();
    renderSidebarRecent();
    renderTypeTabs();
    renderCommentButton();
    renderToolbarStates();

    // Directory change detection -> refresh filmstrip & prune stale selection
    const crumbSig = (st.breadcrumbs || []).map((b) => `${b.frameIndex}:${b.label}`).join('/');
    const dirKey = `${st.archivePath || ''}|${crumbSig}|${st.currentDirectoryPath || ''}`;
    if (lastDirKey && (lastDirKey !== dirKey || scopeChanged)) {
      browserView.positions.set(lastDirKey + '|' + oldScope, previousPosition);
    }
    if (dirKey !== lastDirKey) {
      lastDirKey = dirKey;
      if (!prevOpen || (archiveChanged && !st.isNested && browserView.outerPath !== st.archivePath)) {
        browserView.overrides.clear();
        browserView.positions.clear();
        browserView.outerPath = st.archivePath;
        browserView.offsets.clear();
      }
      switchView(preferredLayout(dirKey, st.entries || []), false);
      // Keep thumbCache / thumbPx across folder switches within the same archive listing so
      // clicking into a subfolder and returning renders thumbnails immediately without reloading.
      cancelPendingThumbnails();
      // Expand ancestors of current directory in tree
      if (st.currentDirectoryPath) {
        const parts = st.currentDirectoryPath.split('/').filter(Boolean);
        let acc = '';
        for (const p of parts) {
          acc = acc ? `${acc}/${p}` : p;
          appState.expandedDirs.add(acc);
        }
      }
    }

    if (directoryChanged || Object.hasOwn(newState, 'directoryTree')) renderSidebarTree();
    for (const id of Array.from(appState.selectedIds)) {
      if (!entryPositions.has(id)) appState.selectedIds.delete(id);
    }
    if (appState.primarySelectedId && (archiveChanged || !entryPositions.has(appState.primarySelectedId))) {
      appState.primarySelectedId = null;
      clearPreview();
      if (appState.lightboxOpen) closeLightbox();
    }

    // The gallery hides the scroll container. WebView2 ignores scrollTop writes
    // while it is hidden, so reset only after switching to the new layout.
    const restorePosition = directoryChanged || scopeChanged;
    if (restorePosition) dom.filelistBody.scrollTop = 0;
    renderFileList();
    renderFilmstrip();
    const position = restorePosition
      ? browserView.positions.get(dirKey + '|' + (st.imageScope || 0))
      : undefined;
    if (position) {
      appState.selectedIds = new Set(position.ids.filter(id => entryPositions.has(id)));
      appState.primarySelectedId = appState.selectedIds.has(position.primary) ? position.primary : null;
      dom.filelistBody.scrollTop = position.y;
      appState.lastClickedIndex = entryPositions.get(position.anchor) ?? entryPositions.get(appState.primarySelectedId) ?? -1;
      renderFileList();
      if (appState.primarySelectedId) loadEntryPreview(appState.primarySelectedId);
    }
    chooseGalleryEntry();
    const restoredId = archiveChanged ? newState.restoredEntryId : null;
    if (!position?.ids.length && restoredId && entryPositions.has(restoredId)) {
      selectSingleEntry(restoredId, entryPositions.get(restoredId));
      scrollEntryRowIntoView(restoredId);
      return;
    }
    if (appState.lightboxOpen) {
      renderLightboxFilmstrip();
      updateLightboxHeader();
    }
    updateSelectionUI();
  }

  function renderBreadcrumbs() {
    const st = appState.archive;
    const container = dom.breadcrumbs;
    container.innerHTML = '';

    // Title bar: the archive you are in, plus the layer when nested.
    const titleEl = document.getElementById('titlebar-title');
    if (titleEl) {
      const arcs = (st.breadcrumbs || []).filter(c => c.isArchiveFrame);
      titleEl.textContent = !st.isOpen
        ? 'ParcelZip'
        : currentArchiveLabel(st) + (arcs.length > 1 ? ` (${t('第 %d 层', arcs.length)})` : '');
    }

    if (!st.isOpen || !Array.isArray(st.breadcrumbs) || st.breadcrumbs.length === 0) {
      const span = document.createElement('span');
      span.className = 'crumb-title-only';
      span.textContent = st.windowTitle || 'ParcelZip';
      span.setAttribute('data-drag-region', 'true');
      container.appendChild(span);
      lastCrumbKeys = new Set();
      return;
    }

    // Segments that were not on screen before slide in from the leading edge (macOS breadcrumb transition).
    const prevKeys = lastCrumbKeys;
    lastCrumbKeys = new Set();
    const entering = [];
    st.breadcrumbs.forEach((crumb, idx) => {
      const key = `${crumb.frameIndex ?? 0}|${crumb.isArchiveFrame ? 'A' : 'D'}|${crumb.directoryPath ?? ''}|${crumb.label ?? ''}`;
      lastCrumbKeys.add(key);
      const isNew = prevKeys.size > 0 && !prevKeys.has(key);
      if (idx > 0) {
        const sep = document.createElement('span');
        sep.className = 'crumb-sep';
        sep.innerHTML = '<svg viewBox="0 0 16 16" fill="none" aria-hidden="true"><path d="m6 3.5 4.5 4.5L6 12.5" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round"/></svg>';
        container.appendChild(sep);
        if (isNew) entering.push(sep);
      }

      const btn = document.createElement('button');
      btn.type = 'button';
      btn.className = 'crumb-btn';
      if (crumb.isArchiveFrame) btn.classList.add('is-archive');
      if (crumb.isDisguised) btn.classList.add('is-disguised');
      if (idx === st.breadcrumbs.length - 1) btn.classList.add('is-current');
      btn.title = crumb.label || '';

      if (crumb.isArchiveFrame) {
        btn.innerHTML = `<svg class="icon-xs" viewBox="0 0 16 16" fill="none"><rect x="1.75" y="2.5" width="12.5" height="3.5" rx="1" fill="currentColor" fill-opacity="0.18" stroke="currentColor" stroke-width="1.3"/><path d="M2.75 6v6a1.5 1.5 0 0 0 1.5 1.5h7.5a1.5 1.5 0 0 0 1.5-1.5V6" fill="currentColor" fill-opacity="0.18" stroke="currentColor" stroke-width="1.3" stroke-linejoin="round"/><path d="M6.4 8.75h3.2" stroke="currentColor" stroke-width="1.3" stroke-linecap="round"/></svg><span class="crumb-label">${escapeHtml(crumb.label)}</span>`;
      } else {
        btn.innerHTML = `<span class="crumb-label">${escapeHtml(crumb.label)}</span>`;
      }

      btn.addEventListener('click', () => {
        invokeHost('navigateBreadcrumb', {
          frameIndex: crumb.frameIndex ?? 0,
          directoryPath: crumb.directoryPath ?? ''
        }).catch(handleHostError);
      });
      container.appendChild(btn);
      if (isNew) entering.push(btn);
    });
    fitBreadcrumbs();
    if (motionAllowed()) {
      entering.forEach(el => el.animate(
        [{ opacity: 0, transform: 'translateX(-8px)' }, { opacity: 1, transform: 'translateX(0)' }], MOTION.snappy));
    }
  }
  let lastCrumbKeys = new Set();

  // Keep first and last crumbs whole; fold the middle ones into a "…" menu until the trail fits.
  function closeCrumbMenu() { document.querySelectorAll('.crumb-menu').forEach(m => m.remove()); }
  function fitBreadcrumbs() {
    const c = dom.breadcrumbs;
    if (!c) return;
    closeCrumbMenu();
    c.querySelectorAll('.crumb-more-wrap').forEach(e => e.remove());
    c.querySelectorAll('.crumb-hidden').forEach(e => e.classList.remove('crumb-hidden'));
    c.classList.remove('tight');
    const crumbs = [...c.querySelectorAll(':scope > .crumb-btn')];
    if (c.scrollWidth <= c.clientWidth + 1) return;
    if (crumbs.length < 3) { c.classList.add('tight'); return; }
    const wrap = document.createElement('span');
    wrap.className = 'crumb-more-wrap';
    wrap.innerHTML = '<button type="button" class="crumb-btn crumb-more" aria-haspopup="menu">…</button><span class="crumb-sep">›</span>';
    crumbs[0].nextElementSibling.after(wrap);
    const hidden = [];
    for (let i = 1; i < crumbs.length - 1 && c.scrollWidth > c.clientWidth + 1; i++) {
      crumbs[i].classList.add('crumb-hidden');
      crumbs[i].nextElementSibling?.classList.add('crumb-hidden');
      hidden.push(crumbs[i]);
    }
    if (c.scrollWidth > c.clientWidth + 1) c.classList.add('tight');
    const more = wrap.querySelector('.crumb-more');
    more.title = hidden.map(h => h.title).join(' › ');
    more.addEventListener('click', (e) => {
      e.stopPropagation();
      if (document.querySelector('.crumb-menu')) { closeCrumbMenu(); return; }
      const r = more.getBoundingClientRect();
      const menu = document.createElement('div');
      menu.className = 'dropdown-menu crumb-menu';
      menu.setAttribute('role', 'menu');
      menu.style.left = `${Math.round(r.left)}px`;
      menu.style.top = `${Math.round(r.bottom + 5)}px`;
      hidden.forEach(h => {
        const item = document.createElement('button');
        item.type = 'button';
        item.className = 'dropdown-item';
        item.setAttribute('role', 'menuitem');
        item.innerHTML = `<span class="dropdown-title">${escapeHtml(h.title)}</span>`;
        item.addEventListener('click', () => { closeCrumbMenu(); h.click(); });
        menu.appendChild(item);
      });
      document.body.appendChild(menu);
      positionFixedMenu(menu, r, false);
      setTimeout(() => document.addEventListener('click', closeCrumbMenu, { once: true }), 0);
    });
  }

  // A disguised archive opens and extracts like any other, so the flag only explains what was
  // found; saving a clean standard copy is a secondary action inside its popover.
  function renderPolyglotBadge() {
    const badge = appState.archive.polyglotBadge;
    if (appState.archive.isOpen && badge) {
      dom.polyglotBadgeText.textContent = t('伪装');
      dom.polyglotBadgeBtn.title = badge;
      dom.polyglotBadgeBtn.classList.remove('hidden');
      if (!dom.disguisePopover.classList.contains('hidden')) renderDisguisePopover();
    } else {
      dom.polyglotBadgeBtn.classList.add('hidden');
      closeDisguisePopover();
    }
  }

  function renderDisguisePopover() {
    const st = appState.archive;
    const info = st.polyglot || {};
    const type = info.archiveType || st.archiveType || '';
    const path = st.archivePath || '';
    const dot = path.lastIndexOf('.');
    const ext = dot > Math.max(path.lastIndexOf('\\'), path.lastIndexOf('/')) ? path.slice(dot) : '';
    const facts = [[t('真实格式'), type]];
    if (info.container) facts.push([t('伪装外壳'), info.container]);
    else if (ext) facts.push([t('文件扩展名'), ext]);
    if (info.offset > 0 && info.offsetText) facts.push([t('前置数据'), info.offsetText]);
    if (info.trailingText) facts.push([t('尾部冗余'), info.trailingText]);
    dom.disguisePopover.innerHTML = `
      <div class="dp-head">
        <span class="dp-icon" aria-hidden="true">${dom.polyglotBadgeBtn.querySelector('svg')?.outerHTML || ''}</span>
        <div class="dp-text">
          <div class="dp-title">${escapeHtml(t('这是一个伪装的 %@ 压缩包', type))}</div>
          <div class="dp-sub">${escapeHtml(t('ParcelZip 可以直接浏览和解压，不需要任何处理。'))}</div>
        </div>
        <button type="button" class="dp-close" data-dp="close" aria-label="${escapeHtml(t('关闭'))}">
          <svg viewBox="0 0 16 16" fill="none" aria-hidden="true"><path d="M4 4l8 8M12 4l-8 8" stroke="currentColor" stroke-width="1.5" stroke-linecap="round"/></svg>
        </button>
      </div>
      <div class="dp-facts" style="--n:${facts.length}">${facts.map(([k, v]) => `<div><span>${escapeHtml(k)}</span><b>${escapeHtml(v)}</b></div>`).join('')}</div>
      <div class="dp-foot">
        <span>${escapeHtml(t('要发给没装 ParcelZip 的人？'))}</span>
        <button type="button" class="dp-save" data-dp="save">
          <svg viewBox="0 0 16 16" fill="none" aria-hidden="true"><path d="M3.5 3.6c0-.6.5-1.1 1.1-1.1h6l2.4 2.4v7.5c0 .6-.5 1.1-1.1 1.1H4.6c-.6 0-1.1-.5-1.1-1.1z" stroke="currentColor" stroke-width="1.3" stroke-linejoin="round"/><path d="M5.6 2.5v3h4.4v-3M5.6 13.5V10h4.8v3.5" stroke="currentColor" stroke-width="1.3" stroke-linejoin="round"/></svg>
          ${escapeHtml(t('另存为标准压缩包…'))}
        </button>
      </div>`;
    dom.disguisePopover.querySelector('[data-dp="close"]').addEventListener('click', closeDisguisePopover);
    dom.disguisePopover.querySelector('[data-dp="save"]').addEventListener('click', () => {
      closeDisguisePopover();
      openRepairModal();
    });
  }

  function toggleDisguisePopover(e) {
    if (e) e.stopPropagation();
    const willOpen = dom.disguisePopover.classList.contains('hidden');
    closeAllPopovers();
    if (!willOpen) return;
    renderDisguisePopover();
    dom.disguisePopover.classList.remove('hidden');
    const br = dom.polyglotBadgeBtn.getBoundingClientRect();
    const popW = dom.disguisePopover.offsetWidth || 456;
    const minLeft = 12;
    const maxLeft = Math.max(minLeft, window.innerWidth - popW - 12);
    const idealLeft = br.left + br.width / 2 - 38;
    const clampedLeft = Math.max(minLeft, Math.min(maxLeft, Math.round(idealLeft)));
    dom.disguisePopover.style.left = `${clampedLeft - br.left}px`;
    dom.disguisePopover.style.setProperty('--dp-arrow-x', `${Math.round(br.left + br.width / 2 - clampedLeft)}px`);
    dom.polyglotBadgeBtn.setAttribute('aria-expanded', 'true');
    dom.polyglotBadgeBtn.classList.add('active');
  }

  function closeDisguisePopover() {
    if (!dom.disguisePopover || dom.disguisePopover.classList.contains('hidden')) return;
    dom.disguisePopover.classList.add('hidden');
    dom.polyglotBadgeBtn.setAttribute('aria-expanded', 'false');
    dom.polyglotBadgeBtn.classList.remove('active');
  }

  function renderCommentButton() {
    const st = appState.archive;
    const hasComment = !!(st.isOpen && st.archiveComment);
    const canEdit = !!(st.isOpen && st.canEditComment);
    const btn = dom.statusCommentBtn;
    if (!btn) return;
    btn.classList.toggle('hidden', !hasComment && !canEdit);
    btn.classList.toggle('has-comment', hasComment);
    const label = hasComment ? t('查看压缩包注释') : t('为当前 ZIP 添加注释');
    btn.title = label;
    btn.setAttribute('aria-label', label);
  }

  // ZIP comments are stored as UTF-8 with CRLF line endings.
  function zipCommentByteLength(text) {
    const lineBreaks = (text.match(/\n/g) || []).length;
    return new TextEncoder().encode(text).length + lineBreaks;
  }

  const ZIP_COMMENT_MAX_BYTES = 65535;

  function openCommentModal() {
    const st = appState.archive;
    if (!st.isOpen || (!st.archiveComment && !st.canEditComment)) return;
    const original = st.archiveComment || '';
    const editable = !!st.canEditComment;
    const title = editable ? t('编辑压缩包注释') : t('压缩包注释');
    const body = editable
      ? `<textarea id="comment-text" class="form-textarea mono" rows="12" spellcheck="false"></textarea>
         <div class="comment-meta-row">
           <span class="form-hint">${escapeHtml(t('以 UTF-8 编码保存，留空则删除注释。'))}</span>
           <span id="comment-bytes" class="form-hint"></span>
         </div>`
      : `<pre id="comment-view" class="comment-view"></pre>
         <div class="form-hint">${escapeHtml(t('注释内容来自压缩包作者，其中的链接不会自动打开，请谨慎访问。'))}</div>`;
    showModal('comment', 'modal-wide', `
      <div class="modal-header">
        <h2 class="modal-title">${escapeHtml(title)}</h2>
        <button class="modal-close" type="button" data-close="1">✕</button>
      </div>
      <div class="modal-body" style="display:flex;flex-direction:column;gap:10px">
        <div class="form-hint" title="${escapeHtml(st.archivePath || '')}">${escapeHtml(fileBaseName(st.archivePath || ''))}</div>
        ${body}
      </div>
      <div class="modal-footer">
        <button id="comment-copy" class="btn btn-secondary" type="button" style="margin-right:auto">${escapeHtml(t('复制注释'))}</button>
        ${editable
          ? `<button class="btn btn-secondary" type="button" data-close="1">${escapeHtml(t('取消'))}</button>
             <button id="comment-save" class="btn btn-primary" type="button">${escapeHtml(t('保存'))}</button>`
          : `<button class="btn btn-primary" type="button" data-close="1">${escapeHtml(t('完成'))}</button>`}
      </div>
    `);
    dom.modalContainer.querySelectorAll('[data-close="1"]').forEach((b) => b.addEventListener('click', () => closeModal()));
    const currentText = () => (editable ? document.getElementById('comment-text').value : original);
    document.getElementById('comment-copy').addEventListener('click', () => {
      invokeHost('copyText', { text: currentText() }).then(() => showToast(t('已复制文本'))).catch(handleHostError);
    });
    if (!editable) {
      // Plain text only: comments often carry advertising links, which must never become clickable.
      document.getElementById('comment-view').textContent = original;
      return;
    }
    const textEl = document.getElementById('comment-text');
    const bytesEl = document.getElementById('comment-bytes');
    const saveBtn = document.getElementById('comment-save');
    textEl.value = original;
    const sync = () => {
      const bytes = zipCommentByteLength(textEl.value);
      const over = bytes > ZIP_COMMENT_MAX_BYTES;
      bytesEl.textContent = t('%d / %d 字节', bytes, ZIP_COMMENT_MAX_BYTES);
      bytesEl.classList.toggle('is-over', over);
      saveBtn.disabled = over || textEl.value === original;
    };
    textEl.addEventListener('input', sync);
    sync();
    setTimeout(() => textEl.focus(), 30);
    saveBtn.addEventListener('click', async () => {
      saveBtn.disabled = true;
      const modalRef = appState.activeModal;
      try {
        await invokeHost('saveArchiveComment', { comment: textEl.value });
        if (appState.activeModal === modalRef) closeModal(false);
      } catch (e) {
        handleHostError(e);
        sync();
      }
    });
  }

  function renderToolbarStates() {
    const st = appState.archive;
    dom.btnNavUp.disabled = !st.canNavigateUp;
    dom.btnAddFiles.disabled = !st.isEditable;
    dom.btnAddFiles.title = st.isEditable
      ? t('添加文件到当前压缩包')
      : t('此格式、嵌套层或伪装包为只读');
    if (dom.btnDeleteEntries) {
      dom.btnDeleteEntries.disabled = !st.isEditable || appState.selectedIds.size === 0;
    }

    if (dom.codepageSelect.value !== (st.codePage || 'auto')) {
      dom.codepageSelect.value = st.codePage || 'auto';
    }

    // An archive whose root holds exactly one inner archive gets the same
    // inline banner as macOS; the sidebar shortcut covers deeper folders.
    const nestedCandidates = st.canQuickRecursiveUnpack && !st.currentDirectoryPath
      ? (st.entries || []).filter((e) => !e.isDirectory && (e.isKnownArchive || e.isPotentiallyNestedArchive))
      : [];
    const nested = nestedCandidates.length === 1 ? nestedCandidates[0] : null;
    if (dom.nestedBanner) {
      dom.nestedBanner.classList.toggle('hidden', !nested);
      if (nested) {
        dom.nestedBanner.dataset.entryId = nested.id;
        dom.nestedBannerTitle.textContent = t('此压缩包内含另一个压缩包：%@（%@）', nested.name, nested.formattedSize || (nested.size == null ? '' : formatBytes(nested.size)));
      }
    }
    dom.recursiveBanner.classList.toggle('hidden', !st.canQuickRecursiveUnpack || !!nested);
    dom.menuExtractRecursive.classList.toggle('hidden', !st.canQuickRecursiveUnpack);
    dom.menuExtractSelected.disabled = appState.selectedIds.size === 0;

    // Sort indicators
    dom.filelistHeader.querySelectorAll('.col-header').forEach((btn) => {
      const col = btn.dataset.sort;
      const ind = btn.querySelector('.sort-indicator');
      if (ind) {
        const active = col === st.sortColumn;
        ind.classList.toggle('is-active', active);
        ind.classList.toggle('is-desc', active && !st.sortAscending);
        if (!ind.firstChild) ind.innerHTML = '<svg viewBox="0 0 16 16" fill="none" aria-hidden="true"><path d="m4.5 10 3.5-3.5 3.5 3.5" stroke="currentColor" stroke-width="1.7" stroke-linecap="round" stroke-linejoin="round"/></svg>';
      }
    });
  }

  function renderSidebarTree() {
    const root = appState.archive.directoryTree;
    const container = dom.dirTree;
    const prevActive = container.querySelector('.tree-row.active');
    const prevActiveTop = prevActive ? prevActive.offsetTop : null;
    const toggle = pendingTreeToggle;
    pendingTreeToggle = null;
    container.innerHTML = '';
    if (!root) return;

    const currentDir = appState.archive.currentDirectoryPath || '';
    const frag = document.createDocumentFragment();

    // Archives opened on the way here (disguised video > outer zip > ...) sit above the current one.
    // Archive nodes carry the ParcelZip mark (theme-aware); a disguised one adds a small tag after its name.
    const ARCHIVE_ICON = `<svg class="logo-light" viewBox="0 0 392 440"><use href="#pz-logo-light"/></svg><svg class="logo-dark" viewBox="0 0 392 440"><use href="#pz-logo-dark"/></svg>`;
    const DISGUISED_ICON = ARCHIVE_ICON;
    const FOLDER_ICON = `<svg viewBox="0 0 24 24"><path class="folder-back" d="M2.5 6.5A2 2 0 0 1 4.5 4.5h4.2l2 2.2h8.8a2 2 0 0 1 2 2V17.5a2 2 0 0 1-2 2h-15a2 2 0 0 1-2-2z"/><path class="folder-front" d="M2.5 9.4h19v8.1a2 2 0 0 1-2 2h-15a2 2 0 0 1-2-2z"/></svg>`;
    const disguiseTag = `<span class="tree-flag">${escapeHtml(t('伪装'))}</span>`;
    const archiveCrumbs = (appState.archive.breadcrumbs || []).filter(c => c.isArchiveFrame);
    const ancestors = archiveCrumbs.slice(0, -1);
    const currentFrame = archiveCrumbs[archiveCrumbs.length - 1];
    ancestors.forEach((crumb, depth) => {
      const row = document.createElement('div');
      row.className = 'tree-row tree-ancestor';
      row.tabIndex = 0;
      row.style.paddingLeft = `${8 + Math.min(depth, 7) * 14}px`;
      row.setAttribute('role', 'treeitem');
      row.setAttribute('aria-expanded', 'true');
      row.innerHTML = `<span class="tree-caret expanded"><svg width="10" height="10" viewBox="0 0 10 10" fill="none"><path d="M3.2 2L6.8 5L3.2 8" stroke="currentColor" stroke-width="1.4" stroke-linecap="round" stroke-linejoin="round"/></svg></span>`
        + `<span class="tree-icon${crumb.isDisguised ? ' is-disguised' : ''}">${crumb.isDisguised ? DISGUISED_ICON : ARCHIVE_ICON}</span>`
        + `<span class="tree-label" title="${escapeHtml(crumb.label || '')}">${escapeHtml(crumb.label || '')}</span>${crumb.isDisguised ? disguiseTag : ''}<span class="tree-count"></span>`;
      row.addEventListener('click', () => {
        invokeHost('navigateBreadcrumb', { frameIndex: crumb.frameIndex ?? 0, directoryPath: '' }).catch(handleHostError);
      });
      frag.appendChild(row);
    });

    function buildNode(node, depth) {
      const hasChildren = Array.isArray(node.children) && node.children.length > 0;
      const isExpanded = appState.expandedDirs.has(node.fullPath);

      const row = document.createElement('div');
      row.className = 'tree-row';
      row.tabIndex = 0;
      if ((node.fullPath || '') === currentDir) row.classList.add('active');
      row.style.paddingLeft = `${8 + Math.min(depth, 7) * 14}px`;
      row.dataset.path = node.fullPath || '';
      row.dataset.depth = String(depth);
      row.dataset.hasChildren = hasChildren ? '1' : '0';
      row.setAttribute('role', 'treeitem');
      row.setAttribute('aria-expanded', String(isExpanded));

      const caret = document.createElement('span');
      caret.className = 'tree-caret' + (hasChildren ? (isExpanded ? ' expanded' : '') : ' leaf');
      caret.innerHTML = `<svg width="10" height="10" viewBox="0 0 10 10" fill="none"><path d="M3.2 2L6.8 5L3.2 8" stroke="currentColor" stroke-width="1.4" stroke-linecap="round" stroke-linejoin="round"/></svg>`;
      if (hasChildren) {
        caret.addEventListener('click', (e) => {
          e.stopPropagation();
          if (appState.expandedDirs.has(node.fullPath)) {
            collapseTreeNode(row, node.fullPath);
          } else {
            appState.expandedDirs.add(node.fullPath);
            pendingTreeToggle = { path: node.fullPath, expanding: true };
            renderSidebarTree();
          }
        });
      }

      const icon = document.createElement('span');
      const isRoot = node === root;
      const rootDisguised = isRoot && !!currentFrame?.isDisguised;
      icon.className = 'tree-icon' + (rootDisguised ? ' is-disguised' : '');
      icon.innerHTML = isRoot ? (rootDisguised ? DISGUISED_ICON : ARCHIVE_ICON) : FOLDER_ICON;
      icon.classList.toggle('is-archive', isRoot);

      const label = document.createElement('span');
      label.className = 'tree-label';
      label.textContent = node.name || '/';
      label.title = node.fullPath || node.name || '/';

      const count = document.createElement('span');
      count.className = 'tree-count';
      count.textContent = node.totalFileCount > 0 ? String(node.totalFileCount) : '';

      row.append(caret, icon, label);
      if (rootDisguised) row.insertAdjacentHTML('beforeend', disguiseTag);
      row.append(count);
      row.addEventListener('click', () => {
        if (hasChildren && !appState.expandedDirs.has(node.fullPath)) {
          appState.expandedDirs.add(node.fullPath);
          pendingTreeToggle = { path: node.fullPath, expanding: true };
        }
        invokeHost('navigateDirectory', { path: node.fullPath || '' }).catch(handleHostError);
      });

      frag.appendChild(row);

      if (hasChildren && isExpanded) {
        for (const child of node.children) {
          buildNode(child, depth + 1);
        }
      }
    }

    buildNode(root, ancestors.length);
    container.appendChild(frag);
    animateTreeRender(container, prevActiveTop, toggle);
  }

  // ---- Sidebar tree motion (mirrors SidebarTreeView on macOS) -------------------------------
  // The selection highlight slides to the new row (matchedGeometryEffect), rows of a folder being
  // opened or closed fade and drift by 6px while the rows below follow, and the caret rotates.
  let pendingTreeToggle = null;
  let treeCollapseAnims = [];

  function treeDescendantRows(row) {
    const depth = Number(row.dataset.depth);
    const rows = [];
    for (let el = row.nextElementSibling; el && Number(el.dataset.depth) > depth; el = el.nextElementSibling) rows.push(el);
    return rows;
  }

  function animateTreeRender(container, prevActiveTop, toggle) {
    if (!motionAllowed()) return;
    const active = container.querySelector('.tree-row.active');
    if (active && prevActiveTop !== null && prevActiveTop !== active.offsetTop) {
      active.animate(
        [{ transform: `translateY(${prevActiveTop - active.offsetTop}px)` }, { transform: 'translateY(0)' }],
        { ...MOTION.snappy, pseudoElement: '::before' });
    }
    if (!toggle) return;
    const row = [...container.querySelectorAll('.tree-row[data-path]')].find(r => r.dataset.path === toggle.path);
    if (!row) return;
    row.querySelector('.tree-caret')?.animate(
      [{ transform: 'rotate(0deg)' }, { transform: 'rotate(90deg)' }], MOTION.smooth);
    const rows = treeDescendantRows(row);
    if (rows.length === 0 || rows.length > 80) return;
    rows.forEach(r => r.animate(
      [{ height: '0px', opacity: 0, transform: 'translateY(-6px)', overflow: 'hidden' },
       { height: `${r.offsetHeight}px`, opacity: 1, transform: 'translateY(0)', overflow: 'hidden' }],
      MOTION.smooth));
  }

  function collapseTreeNode(row, path) {
    const rows = treeDescendantRows(row);
    const finish = () => {
      treeCollapseAnims = [];
      appState.expandedDirs.delete(path);
      renderSidebarTree();
    };
    treeCollapseAnims.forEach(a => a.cancel());
    if (!motionAllowed() || rows.length === 0 || rows.length > 80) { finish(); return; }
    row.querySelector('.tree-caret')?.animate(
      [{ transform: 'rotate(90deg)' }, { transform: 'rotate(0deg)' }], { ...MOTION.smooth, fill: 'forwards' });
    const anims = rows.map(r => r.animate(
      [{ height: `${r.offsetHeight}px`, opacity: 1, transform: 'translateY(0)', overflow: 'hidden' },
       { height: '0px', opacity: 0, transform: 'translateY(-6px)', overflow: 'hidden' }],
      { ...MOTION.smooth, fill: 'forwards' }));
    treeCollapseAnims = anims;
    anims[0].finished.then(() => { if (treeCollapseAnims === anims) finish(); }).catch(() => {});
  }

  function gridPixels() {
    return Math.min(512, Math.ceil(browserView.side * (window.devicePixelRatio || 1) / 128) * 128);
  }

  function gridMetrics(overrideWidth) {
    const grid = browserView.mode === 'grid';
    const w = typeof overrideWidth === 'number' && overrideWidth > 0 ? overrideWidth : dom.filelistBody.clientWidth;
    const columns = grid ? Math.max(1, Math.floor((w - 12) / (browserView.side + 22))) : 1;
    return { grid, columns, height: grid ? browserView.side + 54 : fileRowHeight };
  }

  function chooseGalleryEntry() {
    if (browserView.mode !== 'gallery' || (appState.primarySelectedId && !findArchiveEntry(appState.primarySelectedId)?.isDirectory)) return;
    const selected = [...appState.selectedIds].map(findArchiveEntry).find(e => e && !e.isDirectory);
    if (selected) {
      appState.primarySelectedId = selected.id;
      loadEntryPreview(selected.id);
      return;
    }
    const first = appState.archive.entries?.find(e => !e.isDirectory);
    if (first) selectSingleEntry(first.id, entryPositions.get(first.id));
    else clearPreview();
  }

  function switchView(mode, manual) {
    if (paneGridSlideCleanup) { paneGridSlideCleanup(); paneGridSlideCleanup = null; }
    const offsetKey = lastDirKey + '|' + (appState.archive.imageScope || 0) + '|';
    const changing = browserView.mode !== mode;
    if (manual && changing && browserView.mode !== 'gallery') {
      browserView.offsets.set(offsetKey + browserView.mode, dom.filelistBody.scrollTop);
    }
    if (manual) {
      browserView.overrides.set(lastDirKey, mode);
      saveViewPref('last', mode);
    }
    if (browserView.mode === 'list') browserView.listPreview = appState.previewVisible;
    const enteringGrid = mode === 'grid' && changing;
    browserView.mode = mode;
    renderTypeTabs();
    const gallery = mode === 'gallery';
    appState.previewVisible = mode === 'list' ? browserView.listPreview : gallery || viewPref('preview', 'false') === 'true';
    dom.workspace.classList.toggle('gallery', gallery);
    // Gallery is pure CSS (the list column and splitter collapse, the preview fills the row).
    // The preview pane never moves in the DOM, so PDF / Markdown / HTML iframes keep their
    // document and scroll position across view switches.
    if (manual) chooseGalleryEntry();
    dom.filelistBody.classList.toggle('icon-grid', mode === 'grid');
    document.querySelectorAll('[data-view]').forEach(b => b.setAttribute('aria-pressed', b.dataset.view === mode));
    document.querySelectorAll('[data-px]').forEach(b => b.setAttribute('aria-pressed', Number(b.dataset.px) === browserView.side));
    renderedRows.entries = null;
    updatePaneVisibility();
    if (manual) {
      if (changing && mode !== 'gallery') {
        dom.filelistBody.scrollTop = browserView.offsets.get(offsetKey + mode) || 0;
      }
      if (appState.primarySelectedId && !gallery) {
        scrollEntryRowIntoView(appState.primarySelectedId);
      } else {
        renderFileList();
      }
      if (enteringGrid && gridPixels() > 128) {
        // Keep cached lower-res thumbnails visible immediately; quietly sharpen only entries
        // whose cached pixel size is smaller than gridPixels().
        requestAnimationFrame(() => {
          if (browserView.mode !== 'grid') return;
          scheduleVisibleThumbnailLoad(true);
        });
      }
      const sameLoaded = appState.previewData?.entryId === appState.primarySelectedId &&
        appState.previewGeneration === appState.archive.listingGeneration &&
        dom.previewStage.children.length > 0;
      if (appState.previewVisible && appState.primarySelectedId && !sameLoaded) {
        loadEntryPreview(appState.primarySelectedId);
      }
    }
  }

  function recentPaths() {
    try { return JSON.parse(viewPref('recent','[]')).filter(p => typeof p === 'string'); }
    catch { return []; }
  }

  function recentTimes() {
    try {
      const raw = JSON.parse(viewPref('recentTs', '{}'));
      return raw && typeof raw === 'object' ? raw : {};
    } catch { return {}; }
  }

  function formatRecentTime(ts) {
    if (!ts || !Number.isFinite(ts)) return '';
    const d = new Date(ts);
    const now = new Date();
    const startOfDay = x => new Date(x.getFullYear(), x.getMonth(), x.getDate()).getTime();
    const dayDiff = Math.round((startOfDay(d) - startOfDay(now)) / 86400000);
    const loc = currentLang || undefined;
    try {
      if (dayDiff === 0 || dayDiff === -1) {
        return new Intl.RelativeTimeFormat(loc, { numeric: 'auto' }).format(dayDiff, 'day');
      }
      const sameYear = d.getFullYear() === now.getFullYear();
      return new Intl.DateTimeFormat(loc, sameYear ? { month: 'short', day: 'numeric' } : { year: 'numeric', month: 'short', day: 'numeric' }).format(d);
    } catch { return ''; }
  }

  function renderSidebarRecent() {
    const box = document.getElementById('sidebar-recent');
    if (!box) return;
    const current = appState.archive.isNested ? null : appState.archive.archivePath;
    const remember = viewPref('remember', '1') === '1';
    const allPaths = remember ? recentPaths() : [];
    const others = current ? allPaths.filter(p => p !== current) : allPaths;
    const paths = (others.length ? others : allPaths).slice(0, 5);
    box.classList.toggle('hidden', !paths.length);
    if (!paths.length) { box.replaceChildren(); return; }
    const folded = viewPref('recentFolded', '0') === '1';
    box.classList.toggle('folded', folded);
    const tsMap = recentTimes();
    const logoSvg = `<svg class="recent-logo logo-light" viewBox="0 0 392 440" aria-hidden="true"><use href="#pz-logo-light"/></svg><svg class="recent-logo logo-dark" viewBox="0 0 392 440" aria-hidden="true"><use href="#pz-logo-dark"/></svg>`;
    box.innerHTML = `<button type="button" class="sidebar-recent-title" id="sidebar-recent-toggle" aria-expanded="${!folded}"><svg class="pane-caret" viewBox="0 0 10 10" fill="none" aria-hidden="true"><path d="M2.5 6.2 5 3.7l2.5 2.5" stroke="currentColor" stroke-width="1.3" stroke-linecap="round" stroke-linejoin="round"/></svg><span>${escapeHtml(t('最近打开'))}</span><span class="sidebar-recent-count">${paths.length}</span></button><div class="sidebar-recent-wrap"><div class="sidebar-recent-list">` + paths.map((path, i) => {
      const idx = Math.max(path.lastIndexOf('\\'), path.lastIndexOf('/'));
      const name = idx >= 0 ? path.slice(idx + 1) : path;
      const isCur = path === current;
      const timeText = formatRecentTime(tsMap[path]);
      return `<button type="button" class="sidebar-recent-item${isCur ? ' is-current' : ''}" data-recent="${i}" title="${escapeHtml(path)}">${logoSvg}<span class="sidebar-recent-name">${escapeHtml(name)}</span>${timeText ? `<span class="sidebar-recent-time">${escapeHtml(timeText)}</span>` : ''}</button>`;
    }).join('') + `</div></div>`;
    box.querySelector('#sidebar-recent-toggle')?.addEventListener('click', () => {
      const next = !box.classList.contains('folded');
      box.classList.toggle('folded', next);
      saveViewPref('recentFolded', next ? '1' : '0');
      box.querySelector('#sidebar-recent-toggle')?.setAttribute('aria-expanded', String(!next));
    });
    box.querySelectorAll('[data-recent]').forEach((b) => b.addEventListener('click', () => {
      const target = paths[Number(b.dataset.recent)];
      if (target && target !== current) {
        invokeHost('openArchivePath', { path: target }).catch(handleHostError);
      }
    }));
  }

  function renderWelcomeRecentStrip() {
    renderSidebarRecent();
    const splitCard = document.getElementById('welcome-split-card');
    const splitList = document.getElementById('welcome-split-list');
    const classicCard = document.querySelector('#welcome-view .welcome-card');
    const features = document.querySelector('#welcome-view .welcome-features');
    if (!splitCard || !splitList || !classicCard || !features) return;

    const remember = viewPref('remember', '1') === '1';
    const showOnWelcome = viewPref('welcomeRecent', '1') === '1';
    const paths = remember ? recentPaths().slice(0, 8) : [];
    const showSplit = remember && showOnWelcome && paths.length > 0;

    splitCard.classList.toggle('hidden', !showSplit);
    classicCard.classList.toggle('hidden', showSplit);
    features.classList.toggle('hidden', showSplit);

    if (!showSplit) {
      splitList.innerHTML = '';
      return;
    }

    const countEl = document.getElementById('welcome-split-count');
    if (countEl) countEl.textContent = String(paths.length);

    const mediaRe = /\.(mp4|m4v|mov|mkv|avi|webm|jpg|jpeg|png|gif|webp)$/i;
    const logoSvg = `<svg class="welcome-rec-logo logo-light" viewBox="0 0 392 440" aria-hidden="true"><use href="#pz-logo-light"/></svg><svg class="welcome-rec-logo logo-dark" viewBox="0 0 392 440" aria-hidden="true"><use href="#pz-logo-dark"/></svg>`;

    splitList.innerHTML = paths.map((path, i) => {
      const idx = Math.max(path.lastIndexOf('\\'), path.lastIndexOf('/'));
      const name = idx >= 0 ? path.slice(idx + 1) : path;
      const dir = idx > 0 ? path.slice(0, idx) : '';
      const isMedia = mediaRe.test(name);
      const ext = getFileExtension(name).toUpperCase().slice(0, 5);
      const flagHtml = isMedia ? `<span class="welcome-rec-flag">${escapeHtml(t('伪装'))}</span>` : '';
      const extHtml = ext ? `<span class="welcome-rec-ext">${escapeHtml(ext)}</span>` : '';
      return `<div class="welcome-rec-row" data-reopen="${i}" title="${escapeHtml(path)}">
        <span class="welcome-rec-ic ${isMedia ? 'is-media' : ''}">${logoSvg}</span>
        <div class="welcome-rec-meta">
          <div class="welcome-rec-name"><span>${escapeHtml(name)}</span>${flagHtml}</div>
          <div class="welcome-rec-dir">${escapeHtml(dir)}</div>
        </div>
        ${extHtml}
        <button type="button" class="welcome-rec-rm" data-forget="${i}" aria-label="${escapeHtml(t('移除记录'))}">×</button>
      </div>`;
    }).join('');

    splitList.querySelectorAll('[data-reopen]').forEach((row) => {
      row.onclick = () => invokeHost('openArchivePath', { path: paths[Number(row.dataset.reopen)] }).catch(handleHostError);
    });
    splitList.querySelectorAll('[data-forget]').forEach((b) => {
      b.onclick = (e) => {
        e.stopPropagation();
        const all = recentPaths();
        const target = paths[Number(b.dataset.forget)];
        saveViewPref('recent', JSON.stringify(all.filter(p => p !== target)));
        renderWelcomeRecentStrip();
      };
    });
  }

  function closeRecentDropdown() {
    const dd = document.getElementById('recent-dropdown');
    const btn = document.getElementById('btn-recent');
    if (dd) dd.classList.add('hidden');
    if (btn) {
      btn.setAttribute('aria-expanded', 'false');
      btn.classList.remove('active');
    }
  }

  function renderRecentDropdown() {
    const dd = document.getElementById('recent-dropdown');
    if (!dd) return;
    const remember = viewPref('remember', '1') === '1';
    const showOnWelcome = viewPref('welcomeRecent', '1') === '1';
    const paths = remember ? recentPaths() : [];
    const checkSvg = `<svg class="recent-dd-chk" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="2.1" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M3.5 8.5 6.5 11.5 12.5 4.8"/></svg>`;
    const fileSvg = `<svg class="recent-dd-chk recent-dd-file-ico" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M4.5 2h4.6L12.5 5.4V13a1 1 0 0 1-1 1h-7a1 1 0 0 1-1-1V3a1 1 0 0 1 1-1z"/><path d="M9 2v3.5h3.5"/></svg>`;
    const emptyChk = `<span class="recent-dd-chk"></span>`;

    let html = `
      <button type="button" class="dropdown-item recent-dd-toggle" data-recent-act="remember" role="menuitemcheckbox" aria-checked="${remember ? 'true' : 'false'}">
        ${remember ? checkSvg : emptyChk}
        <span class="dropdown-title">${escapeHtml(t('记录最近打开'))}</span>
      </button>`;
    if (remember) {
      html += `
      <button type="button" class="dropdown-item recent-dd-toggle" data-recent-act="welcome" role="menuitemcheckbox" aria-checked="${showOnWelcome ? 'true' : 'false'}">
        ${showOnWelcome ? checkSvg : emptyChk}
        <span class="dropdown-title">${escapeHtml(t('在欢迎页显示最近打开'))}</span>
      </button>`;
      if (paths.length) {
        html += `<div class="dropdown-sep"></div>`;
        html += paths.map((path, i) => {
          const idx = Math.max(path.lastIndexOf('\\'), path.lastIndexOf('/'));
          const name = idx >= 0 ? path.slice(idx + 1) : path;
          const dir = idx > 0 ? path.slice(0, idx) : '';
          return `<div class="dropdown-item recent-dd-file" data-reopen="${i}" role="menuitem" title="${escapeHtml(path)}">
            ${fileSvg}
            <div class="recent-dd-meta">
              <span class="recent-dd-name">${escapeHtml(name)}</span>
              ${dir ? `<span class="recent-dd-dir">${escapeHtml(dir)}</span>` : ''}
            </div>
            <button type="button" class="recent-dd-rm" data-forget="${i}" aria-label="${escapeHtml(t('移除记录'))}">×</button>
          </div>`;
        }).join('');
      }
      html += `<div class="dropdown-sep"></div>
      <button type="button" class="dropdown-item recent-dd-clear" data-recent-act="clear" role="menuitem" ${paths.length ? '' : 'disabled'}>
        ${emptyChk}
        <span class="dropdown-title">${escapeHtml(t('清空记录'))}</span>
      </button>`;
    }
    dd.innerHTML = html;

    dd.querySelector('[data-recent-act="remember"]')?.addEventListener('click', (e) => {
      e.stopPropagation();
      const next = !remember;
      saveViewPref('remember', next ? '1' : '0');
      if (!next) {
        saveViewPref('recent', '[]');
        saveViewPref('recentTs', '{}');
      }
      renderWelcomeRecentStrip();
      renderSidebarRecent();
      renderRecentDropdown();
    });
    dd.querySelector('[data-recent-act="welcome"]')?.addEventListener('click', (e) => {
      e.stopPropagation();
      saveViewPref('welcomeRecent', !showOnWelcome ? '1' : '0');
      renderWelcomeRecentStrip();
      renderRecentDropdown();
    });
    dd.querySelector('[data-recent-act="clear"]')?.addEventListener('click', (e) => {
      e.stopPropagation();
      saveViewPref('recent', '[]');
      saveViewPref('recentTs', '{}');
      renderWelcomeRecentStrip();
      renderSidebarRecent();
      renderRecentDropdown();
    });
    dd.querySelectorAll('[data-reopen]').forEach((row) => {
      row.addEventListener('click', () => {
        closeRecentDropdown();
        invokeHost('openArchivePath', { path: paths[Number(row.dataset.reopen)] }).catch(handleHostError);
      });
    });
    dd.querySelectorAll('[data-forget]').forEach((b) => {
      b.addEventListener('click', (e) => {
        e.stopPropagation();
        paths.splice(Number(b.dataset.forget), 1);
        saveViewPref('recent', JSON.stringify(paths));
        renderWelcomeRecentStrip();
        renderRecentDropdown();
      });
    });
  }

  function recentDialog(e) {
    if (e) e.stopPropagation();
    const dd = document.getElementById('recent-dropdown');
    const btn = document.getElementById('btn-recent');
    if (!dd || !btn) return;
    const willOpen = dd.classList.contains('hidden');
    closeAllPopovers();
    if (willOpen) {
      renderRecentDropdown();
      dd.classList.remove('hidden');
      positionFixedMenu(dd, btn.getBoundingClientRect(), false);
      btn.setAttribute('aria-expanded', 'true');
      btn.classList.add('active');
    }
  }

  function advancedSearch() {
    const label = key => escapeHtml(t(key));
    showModal('findFiles', 'modal-wide', `
      <div class="modal-header">
        <h2 class="modal-title">${label('高级搜索')}</h2>
        <button class="modal-close" type="button" data-close="1" aria-label="${label('关闭')}">✕</button>
      </div>
      <div class="modal-body">
        <form id="advanced-form">
          <select name="scope">${['当前目录', '整个压缩包', '包含内层包'].map((key, i) => `<option value="${i}" ${i === 1 ? 'selected' : ''}>${label(key)}</option>`).join('')}</select>
          <input name="query" placeholder="${label('查找文件名')}">
          <input name="ext" placeholder="${label('扩展名')}">
          <input name="minMB" type="number" min="0" step="any" placeholder="${label('最小大小 (MB)')}">
          <label>${label('修改于此日期之后')}<input name="since" type="date"></label>
          <button type="submit" class="btn btn-primary">${label('搜索')}</button>
        </form>
        <p id="search-summary"></p><div id="search-hits"></div>
      </div>
      <div class="modal-footer"><button id="find-close" type="button" class="btn btn-secondary">${label('关闭')}</button></div>`,
      () => invokeHost('stopSearch').catch(() => {}));
    const form = document.getElementById('advanced-form');
    const summary = document.getElementById('search-summary');
    const results = document.getElementById('search-hits');
    dom.modalContainer.querySelectorAll('[data-close="1"]').forEach((b) => b.addEventListener('click', () => closeModal()));
    document.getElementById('find-close').onclick = () => closeModal();
    form.onsubmit = async e => {
      e.preventDefault();
      const values = Object.fromEntries(new FormData(form));
      values.scope = Number(values.scope);
      const submit = form.querySelector('button[type="submit"]');
      submit.disabled = true;
      results.replaceChildren();
      summary.textContent = t('搜索中…');
      try {
        const data = await invokeHost('findFiles', values);
        if (!form.isConnected) return;
        const messages = [t('找到 %d 项', data.hits.length)];
        if (data.timedOut) messages.push(t('搜索超时，已保留找到的结果'));
        if (data.partial) messages.push(t('跳过加密包 %d · 读取失败 %d · 达到限制 %d', data.encrypted, data.failed, data.limited));
        summary.textContent = messages.join(' · ');
        data.hits.forEach((path, index) => {
          const b = document.createElement('button');
          b.type = 'button';
          b.className = 'path-result';
          b.textContent = path.join('  ›  ');
          b.onclick = async () => {
            closeModal(false);
            try {
              const id = await invokeHost('locateFile', { index });
              if (id && entryPositions.has(id)) {
                selectSingleEntry(id, entryPositions.get(id));
                scrollEntryRowIntoView(id);
              }
            } catch (err) { handleHostError(err); }
          };
          results.append(b);
        });
      } catch (err) {
        if (form.isConnected) summary.textContent = err.message;
      } finally {
        if (submit.isConnected) submit.disabled = false;
      }
    };
  }

  let liveProgress = null;
  function bindJobs() {
    const panel = document.getElementById('job-panel');
    const list = document.getElementById('job-list');
    let poll;
    const states = { skipped:'已跳过', password:'等待密码', queued:'排队中', running:'处理中', failed:'失败', cancelled:'已取消', done:'完成' };
    const refresh = async () => {
      clearTimeout(poll);
      if (!panel.matches(':popover-open')) return;
      try {
        const jobs = await invokeHost('browserJobs');
        if (!panel.matches(':popover-open')) return;
        const rows = Array.isArray(jobs) ? jobs : [];
        if (liveProgress && !rows.some(row => ['queued', 'running', 'password'].includes(row.state))) rows.unshift({ name: liveProgress.title, state: 'running' });
        const frag = document.createDocumentFragment();
        if (rows.length === 0) {
          const empty = document.createElement('div');
          empty.className = 'job-empty-hint';
          empty.textContent = t('暂无任务记录');
          frag.append(empty);
        } else {
          rows.forEach(row => {
            const line = document.createElement('div');
            line.className = 'view-line';
            const text = document.createElement('span');
            let state = row.error || t(states[row.state]);
            const fraction = row.id ? row.fraction : liveProgress?.fraction;
            if (row.state === 'running' && fraction != null && fraction >= 0) {
              state = fraction >= 1 ? t('正在完成写入…') : Math.round(fraction * 100) + '%';
            }
            text.textContent = row.name + ' · ' + state;
            line.append(text);
            const actions = document.createElement('span');
            actions.className = 'job-row-actions';
            const button = (label, method, params) => {
              const b = document.createElement('button');
              b.type = 'button';
              b.textContent = t(label);
              b.onclick = () => {
                b.blur();
                invokeHost(method, params).then(refresh).catch(handleHostError);
              };
              actions.append(b);
            };
            if (row.output) button('定位', 'revealInExplorer', { path: row.output });
            if (row.state === 'failed' && row.canRetry) button('重试', 'retryJob', { id: row.id });
            if (['running', 'queued', 'password'].includes(row.state)) button('取消', row.id ? 'stopJob' : 'cancelTask', { id: row.id });
            if (actions.childNodes.length) line.append(actions);
            frag.append(line);
          });
        }
        if (!list.contains(document.activeElement)) list.replaceChildren(frag);
        if (panel.matches(':popover-open')) poll = setTimeout(refresh, 650);
      } catch (e) { handleHostError(e); }
    };
    document.getElementById('jobs-clear').onclick = () => {
      invokeHost('clearJobs').then(refresh).catch(handleHostError);
    };
    const all = document.getElementById('job-extract');
    const picked = document.getElementById('job-picked');
    let summaryRevision = 0;
    const showSpace = async () => {
      const revision = ++summaryRevision;
      all.classList.add('hidden');
      picked.classList.add('hidden');
      try {
        const s = await invokeHost('spaceSummary');
        const lines = [s.directory, t('本层预计大小')+' '+s.size];
        if (appState.selectedIds.size) {
          const size = await invokeHost('selectedSize', {entryIds: [...appState.selectedIds]});
          lines.push(t('所选预计大小') + ' ' + size);
        }
        if (revision !== summaryRevision) return;
        lines.push(t('目标盘可用')+' '+s.available,t('临时空间估算')+' '+s.temporaryEstimate,t('临时盘可用')+' '+s.temporary);
        if (s.recursive) lines.push(t('仅含一个内层包时会逐层展开，最终大小未知'));
        if (s.insufficient) lines.push(t('空间可能不足'));
        all.classList.toggle('hidden', !browserView.customDirectory);
        picked.classList.toggle('hidden', !browserView.customDirectory || !appState.selectedIds.size);
        picked.textContent = t('提取所选（%d）', appState.selectedIds.size);
        document.getElementById('job-space').textContent = lines.join('\n');
      } catch(e) { handleHostError(e); }
    };
    document.getElementById('choose-job-dir').onclick = async () => {
      try {
        if (await invokeHost('chooseTaskFolder')) {
          browserView.customDirectory = true;
          await showSpace();
        }
      } catch (err) { handleHostError(err); }
    };
    const extract = selected => {
      panel.hidePopover();
      invokeHost('extractToTaskFolder', {selected, entryIds: selected ? [...appState.selectedIds] : []}).catch(handleHostError);
    };
    all.onclick = () => extract(false);
    picked.onclick = () => extract(true);
    panel.ontoggle = () => {
      clearTimeout(poll);
      if (!panel.matches(':popover-open')) return;
      refresh();
      showSpace();
    };
  }

  function bindViewControls() {
    const recentBtn = document.getElementById('btn-recent');
    if (recentBtn) recentBtn.onclick = recentDialog;
    document.getElementById('welcome-split-open-btn')?.addEventListener('click', () => document.getElementById('welcome-open-btn')?.click());
    document.getElementById('welcome-split-new-btn')?.addEventListener('click', () => document.getElementById('welcome-new-btn')?.click());
    document.getElementById('welcome-split-repair-btn')?.addEventListener('click', () => document.getElementById('welcome-repair-btn')?.click());
    document.getElementById('welcome-split-clear')?.addEventListener('click', () => {
      saveViewPref('recent', '[]');
      renderWelcomeRecentStrip();
    });
    renderWelcomeRecentStrip();
    document.getElementById('advanced-search').onclick = () => {
      document.getElementById('view-panel').hidePopover();
      advancedSearch();
    };

    document.getElementById('solid-thumbs').onchange = async event => {
      const enabled = event.target.checked;
      cancelPendingThumbnails();
      if (enabled) appState.thumbFailed.clear();
      try {
        await invokeHost('solidThumbnails', {enabled});
        if (enabled) scheduleVisibleThumbnailLoad(true);
      } catch (err) { handleHostError(err); }
    };
    document.getElementById('image-scope').onchange = e => invokeHost('setImageScope', {scope:Number(e.target.value)}).catch(handleHostError);
    document.getElementById('gallery-rotate').onclick = () => {
      if (inlineZoomCtrl) inlineZoomCtrl.rotateBy(90);
    };
    const detailsBtn = document.getElementById('gallery-details');
    const syncDetailsBtn = () => {
      const shown = !dom.workspace.classList.contains('hide-gallery-details');
      detailsBtn?.classList.toggle('active', shown);
      detailsBtn?.setAttribute('aria-pressed', String(shown));
    };
    syncDetailsBtn();
    detailsBtn.onclick = () => {
      dom.workspace.classList.toggle('hide-gallery-details');
      syncDetailsBtn();
    };
    const toggle = document.getElementById('view-toggle');
    const panel = document.getElementById('view-panel');
    panel.addEventListener('beforetoggle', (ev) => {
      if (ev.newState !== 'open') return;
      const rect = toggle.getBoundingClientRect();
      const panelW = Math.min(308, window.innerWidth - 16);
      panel.style.top = `${Math.max(8, Math.min(window.innerHeight - 120, Math.round(rect.bottom + 6)))}px`;
      panel.style.left = `${Math.max(8, Math.min(window.innerWidth - panelW - 8, Math.round(rect.right - panelW)))}px`;
    });
    panel.ontoggle = event => toggle.setAttribute('aria-expanded', event.newState === 'open');
    panel.addEventListener('keydown', e => {
      if (e.key === 'Escape') {
        e.preventDefault();
        panel.hidePopover();
        toggle.focus();
      }
      e.stopPropagation();
    });
    const policy = document.getElementById('layout-policy');
    policy.value = viewPref('policy', 'auto');
    policy.onchange = () => {
      saveViewPref('policy', policy.value);
      browserView.overrides.clear();
      switchView(preferredLayout(lastDirKey, appState.archive.entries || []), true);
    };
    const scale = document.getElementById('tile-scale');
    const scaleRow = panel.querySelector('.vp-scale-row');
    const scalePresets = [64, 128, 192, 256];
    scale.value = viewPref('side', '128');
    browserView.side = scale.valueAsNumber;
    let lastGridPixels = gridPixels();
    let scaleAnimRaf = 0;
    let gridFlipCleanup = null;

    const syncSliderVisual = (px) => {
      const min = Number(scale.min) || 64;
      const max = Number(scale.max) || 256;
      const pct = Math.max(0, Math.min(100, ((px - min) / (max - min)) * 100));
      scale.style.setProperty('--slider-pct', pct.toFixed(2) + '%');
    };
    const syncScalePresets = (px) => {
      const matchIdx = scalePresets.indexOf(Math.round(px));
      document.querySelectorAll('[data-px]').forEach(b => b.setAttribute('aria-pressed', String(Number(b.dataset.px) === Math.round(px))));
      if (scaleRow) {
        if (matchIdx >= 0) {
          scaleRow.style.setProperty('--scale-idx', String(matchIdx));
          scaleRow.style.setProperty('--scale-on', '1');
        } else {
          scaleRow.style.setProperty('--scale-on', '0');
        }
      }
    };
    syncSliderVisual(browserView.side);
    syncScalePresets(browserView.side);

    const saveSideDebounced = debounce((val) => saveViewPref('side', val), 160);
    const upgradeGridThumbsDebounced = debounce(() => {
      const nextPx = gridPixels();
      if (nextPx === lastGridPixels) return;
      lastGridPixels = nextPx;
      // Keep cached thumbnails visible; scheduleVisibleThumbnailLoad upgrades only entries
      // whose cached pixel size is smaller than nextPx.
      if (browserView.mode === 'grid') scheduleVisibleThumbnailLoad();
    }, 180);

    const applyGridSide = (targetPx, { flip = false } = {}) => {
      if (paneGridSlideCleanup) { paneGridSlideCleanup(); paneGridSlideCleanup = null; }
      browserView.side = targetPx;
      saveSideDebounced(browserView.side);
      if (browserView.mode !== 'grid') {
        lastGridPixels = gridPixels();
        switchView('grid', true);
        return;
      }
      if (gridFlipCleanup) { gridFlipCleanup(); gridFlipCleanup = null; }
      const body = dom.filelistBody;
      const beforeRects = new Map();
      if (flip && paneMotionAllowed()) {
        for (const row of body.querySelectorAll('.file-row[data-mode="grid"]')) {
          if (row.dataset.id) beforeRects.set(row.dataset.id, row.getBoundingClientRect());
        }
      }
      renderFileList();
      if (flip && beforeRects.size) {
        const animated = [];
        for (const row of body.querySelectorAll('.file-row[data-mode="grid"]')) {
          const prev = beforeRects.get(row.dataset.id);
          if (!prev) {
            row.classList.add('grid-enter');
            animated.push({ row, enter: true });
            continue;
          }
          const next = row.getBoundingClientRect();
          if (!next.width || !next.height) continue;
          const dx = prev.left - next.left;
          const dy = prev.top - next.top;
          const sx = prev.width / next.width;
          const sy = prev.height / next.height;
          if (Math.abs(dx) < 0.5 && Math.abs(dy) < 0.5 && Math.abs(sx - 1) < 0.01 && Math.abs(sy - 1) < 0.01) continue;
          row.style.transformOrigin = 'top left';
          row.style.transition = 'none';
          row.style.transform = `translate3d(${dx.toFixed(1)}px, ${dy.toFixed(1)}px, 0) scale(${sx.toFixed(3)}, ${sy.toFixed(3)})`;
          animated.push({ row, enter: false });
        }
        if (animated.length) {
          void body.offsetWidth;
          for (const item of animated) {
            if (!item.enter) {
              item.row.style.transition = 'transform 240ms cubic-bezier(0.2, 0, 0, 1)';
              item.row.style.transform = '';
            }
          }
          const cleanup = () => {
            clearTimeout(timer);
            for (const item of animated) {
              item.row.classList.remove('grid-enter');
              item.row.style.transition = '';
              item.row.style.transform = '';
              item.row.style.transformOrigin = '';
            }
            if (gridFlipCleanup === cleanup) gridFlipCleanup = null;
          };
          const timer = setTimeout(cleanup, 270);
          gridFlipCleanup = cleanup;
        }
      }
      upgradeGridThumbsDebounced();
    };

    scale.oninput = () => {
      if (scaleAnimRaf) { cancelAnimationFrame(scaleAnimRaf); scaleAnimRaf = 0; }
      const val = scale.valueAsNumber;
      syncSliderVisual(val);
      syncScalePresets(val);
      applyGridSide(val, { flip: false });
    };
    panel.querySelectorAll('[data-px]').forEach(b => b.onclick = () => {
      const targetPx = Number(b.dataset.px);
      if (scaleAnimRaf) { cancelAnimationFrame(scaleAnimRaf); scaleAnimRaf = 0; }
      const startPx = scale.valueAsNumber;
      syncScalePresets(targetPx);
      applyGridSide(targetPx, { flip: true });
      if (!paneMotionAllowed() || startPx === targetPx) {
        scale.value = String(targetPx);
        syncSliderVisual(targetPx);
        return;
      }
      const t0 = performance.now();
      const dur = 220;
      const tick = (now) => {
        const p = Math.min(1, (now - t0) / dur);
        const eased = 1 - Math.pow(1 - p, 3);
        const cur = startPx + (targetPx - startPx) * eased;
        scale.value = String(Math.round(cur));
        syncSliderVisual(cur);
        if (p < 1) scaleAnimRaf = requestAnimationFrame(tick);
        else { scaleAnimRaf = 0; scale.value = String(targetPx); syncSliderVisual(targetPx); }
      };
      scaleAnimRaf = requestAnimationFrame(tick);
    });
    panel.querySelectorAll('[data-group]').forEach(b => b.onclick = () => setGroupMode(b.dataset.group));
    renderGroupControls();
    panel.querySelectorAll('[data-col]').forEach(b => b.onclick = () => toggleListColumn(b.dataset.col));
    applyColumnVisibility();
    document.querySelectorAll('.view-seg [data-view]').forEach(b => b.onclick = () => {
      switchView(b.dataset.view, true);
      dom.filelistBody.focus();
    });
    panel.querySelectorAll('[data-view]').forEach(b => b.onclick = () => {
      switchView(b.dataset.view, true);
      panel.hidePopover();
      dom.filelistBody.focus();
    });
    dom.filelistBody.addEventListener('pointerdown', beginGridSelection);
  }

  function beginGridSelection(event) {
    if (browserView.mode !== 'grid' || event.button || event.target.closest('.file-row')) return;
    const body = dom.filelistBody, bounds = body.getBoundingClientRect();
    if (event.clientX >= bounds.left + body.clientWidth) return;
    const initial = new Set(event.ctrlKey ? appState.selectedIds : []);
    const entries = appState.archive.entries;
    const box = document.createElement('div');
    box.className = 'grid-marquee';
    document.body.append(box);
    body.setPointerCapture(event.pointerId);
    const start = event.clientY + body.scrollTop;
    let dragged = false;
    let raf = 0;
    function move(e) {
      cancelAnimationFrame(raf);
      if (appState.archive.entries !== entries) return;
      if (!dragged && Math.hypot(e.clientX - event.clientX, e.clientY - event.clientY) < 4) return;
      dragged = true;
      const { columns, height } = gridMetrics();
      const x = Math.max(bounds.left, Math.min(bounds.right, e.clientX));
      const y = Math.max(bounds.top, Math.min(bounds.bottom, e.clientY));
      const dir = y < bounds.top + 16 ? -1 : y > bounds.bottom - 16 ? 1 : 0;
      const maxScroll = Math.max(0, body.scrollHeight - body.clientHeight);
      if ((dir < 0 && body.scrollTop > 0) || (dir > 0 && body.scrollTop < maxScroll)) {
        body.scrollTop += 10 * dir;
        raf = requestAnimationFrame(() => move(e));
      }
      const left = Math.min(event.clientX, x), right = Math.max(event.clientX, x);
      const top = Math.min(start - body.scrollTop, y), bottom = Math.max(start - body.scrollTop, y);
      Object.assign(box.style, {
        left: left + 'px',
        top: Math.max(top, bounds.top) + 'px',
        width: (right - left) + 'px',
        height: Math.max(0, Math.min(bounds.bottom, bottom) - Math.max(top, bounds.top)) + 'px'
      });
      const width = (body.clientWidth - 12) / columns;
      const contentTop = top - bounds.top + body.scrollTop - LIST_TOP_PADDING;
      const contentBottom = bottom - bounds.top + body.scrollTop - LIST_TOP_PADDING;
      const ids = new Set(initial);
      if (contentBottom > 0) {
        const rStart = Math.max(0, Math.floor(contentTop / height));
        const rEnd = Math.max(0, Math.floor(contentBottom / height));
        for (let r = rStart; r <= rEnd; r++) {
          const rowTopY = r * height + 4;
          const rowBotY = (r + 1) * height - 4;
          if (rowBotY <= contentTop || rowTopY >= contentBottom) continue;
          for (let c = 0; c < columns; c++) {
            const entry = entries[r * columns + c], edge = bounds.left + 6 + c * width;
            if (entry && edge + 4 < right && edge + width - 4 > left) ids.add(entry.id);
          }
        }
      }
      appState.selectedIds = ids;
      appState.primarySelectedId = ids.values().next().value || null;
      appState.lastClickedIndex = entryPositions.get(appState.primarySelectedId) ?? -1;
      updateSelectionUI();
    }
    body.addEventListener('pointermove', move);
    body.addEventListener('lostpointercapture', () => {
      cancelAnimationFrame(raf);
      body.removeEventListener('pointermove', move);
      box.remove();
      if (!dragged && !event.ctrlKey && appState.selectedIds.size > 0) {
        appState.selectedIds.clear();
        appState.primarySelectedId = null;
        appState.lastClickedIndex = -1;
        updateSelectionUI();
        clearPreview();
        return;
      }
      if (appState.primarySelectedId) loadEntryPreview(appState.primarySelectedId);
      else clearPreview();
    }, { once: true });
  }

  // Document-style file icon (page with a folded corner and a coloured extension label).
  const PAPER_COLORS = {
    pdf: '#E5483D', office: '#3B7BE0', tabular: '#2FA05A', markdown: '#7D8BA3', html: '#E0662B',
    subtitle: '#E08A1E', video: '#8A5CF0', audio: '#E0457B', image: '#26A17B', font: '#6E6E73',
    archive: '#F26B2A', text: '#7D8BA3', other: '#8E929B'
  };
  const PAPER_EXT_COLORS = {
    js: '#E5A72A', mjs: '#E5A72A', ts: '#3B7BE0', tsx: '#3B7BE0', py: '#3B7BE0', json: '#E5A72A',
    xls: '#2FA05A', xlsx: '#2FA05A', csv: '#2FA05A', ppt: '#E0662B', pptx: '#E0662B', doc: '#3B7BE0', docx: '#3B7BE0'
  };
  function paperIconSvg(entry) {
    const ext = getFileExtension(entry.name || '').toLowerCase();
    const color = PAPER_EXT_COLORS[ext] || PAPER_COLORS[entry.fileType] || PAPER_COLORS.other;
    const label = escapeHtml(ext.toUpperCase().slice(0, 4));
    const w = label.length >= 4 ? 20 : label.length === 3 ? 18 : 14;
    return `<svg class="file-icon paper-icon" viewBox="0 0 26 32" aria-hidden="true">
      <path class="paper-page" d="M3.5 1h13l8 8v19.5a2.5 2.5 0 0 1-2.5 2.5H3.5A2.5 2.5 0 0 1 1 28.5v-25A2.5 2.5 0 0 1 3.5 1z"/>
      <path class="paper-fold" d="M16.5 1v5.5a2.5 2.5 0 0 0 2.5 2.5h5.5"/>
      ${label ? `<rect x="${(26 - w) / 2 - 1}" y="18" width="${w}" height="9.5" rx="2.4" fill="${color}"/>
      <text x="${13 - 1}" y="25" text-anchor="middle" font-size="${label.length >= 4 ? 5.6 : 6.6}" font-weight="700" fill="#fff" font-family="Segoe UI, Arial, sans-serif">${label}</text>`
      : `<path d="M6 19h12M6 23h9" stroke="${color}" stroke-width="1.6" stroke-linecap="round"/>`}
    </svg>`;
  }
  const FOLDER_SOLID_SVG = `<svg class="file-icon folder-solid" viewBox="0 0 24 24" aria-hidden="true"><path class="folder-back" d="M2.5 6.5A2 2 0 0 1 4.5 4.5h4.2l2 2.2h8.8a2 2 0 0 1 2 2V17.5a2 2 0 0 1-2 2h-15a2 2 0 0 1-2-2z"/><path class="folder-front" d="M2.5 9.4h19v8.1a2 2 0 0 1-2 2h-15a2 2 0 0 1-2-2z"/></svg>`;
  const ROW_VIDEO_PLAY_SVG = `<span class="row-thumb-play" aria-hidden="true"><svg viewBox="0 0 16 16" fill="currentColor"><path d="M5.5 3.8v8.4l7-4.2z"/></svg></span>`;
  function listIconHtml(entry) {
    if (entry.isDirectory) return FOLDER_SOLID_SVG;
    if (entry.fileType === 'image' || entry.fileType === 'video') {
      const cached = getThumbCached(entry.id);
      const url = typeof cached === 'string' ? cached : (cached && cached.url) || null;
      const play = entry.fileType === 'video' ? ROW_VIDEO_PLAY_SVG : '';
      return `<span class="row-thumb${entry.fileType === 'video' ? ' is-video' : ''}" data-thumb="1">${url ? `<img src="${escapeHtml(url)}" alt="" decoding="async">${play}` : paperIconSvg(entry)}</span>`;
    }
    return paperIconSvg(entry);
  }
  function shortModified(text) {
    const m = /^(\d{4})-(\d{2})-(\d{2})(?: (\d{2}):(\d{2}))?$/.exec(text || '');
    if (!m) return text || '—';
    const d = new Date(+m[1], +m[2] - 1, +m[3], +(m[4] || 0), +(m[5] || 0));
    const sameYear = d.getFullYear() === new Date().getFullYear();
    if (!sameYear) return `${+m[1]}/${+m[2]}/${+m[3]}`;
    try {
      return new Intl.DateTimeFormat(currentLang || undefined, { month: 'short', day: 'numeric' }).format(d);
    } catch { return text; }
  }

  function ratioRing(ratio) {
    if (typeof ratio !== 'number' || !Number.isFinite(ratio)) return '';
    const c = 2 * Math.PI * 4.2;
    const filled = Math.max(0, Math.min(1, ratio / 100)) * c;
    return `<svg class="ratio-ring" viewBox="0 0 12 12" aria-hidden="true"><circle cx="6" cy="6" r="4.2"/><circle class="ratio-fill" cx="6" cy="6" r="4.2" stroke-dasharray="${filled.toFixed(2)} ${c.toFixed(2)}"/></svg>`;
  }

  function ratioCellHtml(entry) {
    if (entry.isDirectory || typeof entry.compressionRatio !== 'number' || !Number.isFinite(entry.compressionRatio)) {
      return `<span class="ratio-dash">${escapeHtml(entry.formattedRatio || '—')}</span>`;
    }
    const good = entry.compressionRatio <= 60;
    return `<span class="ratio-pill${good ? ' is-good' : ''}">${ratioRing(entry.compressionRatio)}<span>${escapeHtml(entry.formattedRatio || '—')}</span></span>`;
  }

  function createFileRowElement(entry, index, total, grid) {
    const row = document.createElement('div');
    row.className = 'file-row' + (entry.isDirectory ? ' is-dir' : '');
    const selected = appState.selectedIds.has(entry.id);
    if (selected) row.classList.add('selected');
    row.id = `file-row-${index}`;
    row.dataset.id = entry.id;
    row.dataset.index = String(index);
    row.dataset.mode = grid ? 'grid' : 'list';
    row.setAttribute('role', 'option');
    row.setAttribute('aria-selected', String(selected));
    row.setAttribute('aria-posinset', String(index + 1));
    row.setAttribute('aria-setsize', String(total));

    const lockBadge = entry.isEncrypted
      ? `<svg class="icon-xs file-badge-lock" viewBox="0 0 16 16" fill="none" title="${escapeHtml(t('已加密'))}"><rect x="3.5" y="7" width="9" height="6.5" rx="1.6" stroke="currentColor" stroke-width="1.35"/><path d="M5.5 7V5.2a2.5 2.5 0 0 1 5 0V7" stroke="currentColor" stroke-width="1.35"/></svg>`
      : '';
    const nestedBadge = entry.isKnownArchive
      ? `<span class="file-badge-nested">${escapeHtml(t('归档'))}</span>`
      : '';

    row.title = entry.normalizedPath || entry.name;
    row.innerHTML = grid ? `
      <div class="tile-face">${getEntryIconSvg(entry)}</div>
      <div class="tile-name">${lockBadge}${escapeHtml(entry.name)} ${nestedBadge}</div>` : `
      <div class="file-cell file-cell-name">
        <span class="file-ext">${entry.isDirectory ? '' : escapeHtml(getFileExtension(entry.name || '').toUpperCase().slice(0, 4))}</span>
        ${listIconHtml(entry)}
        <span class="file-name-text" title="${escapeHtml(entry.name)}">${escapeHtml(entry.name)}</span>
        ${lockBadge}
        ${nestedBadge}
      </div>
      <div class="file-cell file-cell-num cell-size">${escapeHtml(entry.formattedSize || '—')}</div>
      <div class="file-cell file-cell-num cell-ratio"${entry.isDirectory ? '' : ` title="${escapeHtml(t('压缩后：%@', entry.formattedPackedSize || '—'))}"`}>${ratioCellHtml(entry)}</div>
      <div class="file-cell file-cell-meta cell-kind">${escapeHtml(entry.kindLabel || '')}</div>
      <div class="file-cell file-cell-meta cell-modified" title="${escapeHtml(entry.formattedModified || '')}">${escapeHtml(shortModified(entry.formattedModified))}</div>
    `;

    const content = grid && getThumbCached(entry.id);
    if (content) fillFilmstripTile(row.querySelector('.tile-face'), entry, content);
    return row;
  }

  // =========================================================================
  // List column visibility (Display menu pills + column header context menu)
  // =========================================================================
  const LIST_COL_KEYS = ['ext', 'size', 'ratio', 'modified'];
  const listCols = (() => {
    const defaults = { ext: true, size: true, ratio: true, modified: true };
    try {
      const parsed = JSON.parse(viewPref('cols', ''));
      if (parsed && typeof parsed === 'object') {
        for (const k of LIST_COL_KEYS) {
          if (typeof parsed[k] === 'boolean') defaults[k] = parsed[k];
        }
      }
    } catch { }
    return defaults;
  })();

  function listColLabel(key) {
    return ({ ext: t('类型'), size: t('原始大小'), ratio: t('压缩率'), modified: t('修改时间') })[key] || key;
  }

  function applyColumnVisibility() {
    if (!dom.filelistPane) return;
    document.querySelectorAll('#view-panel [data-col]').forEach(b => {
      b.setAttribute('aria-pressed', String(!!listCols[b.dataset.col]));
    });
    const isCompact = dom.filelistPane.classList.contains('compact');
    const isMedium = dom.filelistPane.classList.contains('medium');
    const showExt = !!listCols.ext;
    const showSize = !!listCols.size;
    const showRatio = !!listCols.ratio && !isCompact;
    const showModified = !!listCols.modified && !isCompact && !isMedium;

    dom.filelistPane.classList.toggle('hide-col-ext', !showExt);
    dom.filelistPane.classList.toggle('hide-col-size', !showSize);
    dom.filelistPane.classList.toggle('hide-col-ratio', !showRatio);
    dom.filelistPane.classList.toggle('hide-col-modified', !showModified);

    const tracks = [isCompact ? 'minmax(120px, 1fr)' : 'minmax(140px, 1fr)'];
    if (showSize) tracks.push('76px');
    if (showRatio) tracks.push('64px');
    if (showModified) tracks.push('72px');
    dom.filelistPane.style.setProperty('--list-cols', tracks.join(' '));
  }

  function toggleListColumn(key) {
    if (!LIST_COL_KEYS.includes(key)) return;
    listCols[key] = !listCols[key];
    saveViewPref('cols', JSON.stringify(listCols));
    applyColumnVisibility();
  }

  function openColumnContextMenu(x, y) {
    const returnFocus = contextMenuReturnTarget();
    closeDropdowns();
    dom.contextMenu.innerHTML = '';
    for (const key of LIST_COL_KEYS) {
      const btn = document.createElement('button');
      btn.type = 'button';
      btn.setAttribute('role', 'menuitemcheckbox');
      btn.setAttribute('aria-checked', String(!!listCols[key]));
      btn.tabIndex = -1;
      btn.className = 'ctx-item';
      const mark = listCols[key] ? '✓' : '';
      btn.innerHTML = `<span>${escapeHtml(listColLabel(key))}</span><span class="ctx-shortcut">${mark}</span>`;
      btn.addEventListener('click', () => {
        closeContextMenu(true);
        toggleListColumn(key);
      });
      dom.contextMenu.appendChild(btn);
    }
    presentContextMenu(x, y, returnFocus);
  }

  // =========================================================================
  // Type tabs and grouping. The host sends entries in its sort order; the list
  // view can narrow them to one kind (tabs) and partition them by kind (groups).
  // Group headers take one row slot each so the fixed-height virtualization holds.
  // Paged listings (very large folders) fetch rows by host index, so they stay flat.
  // =========================================================================
  const TYPE_GROUPS = ['dir', 'image', 'media', 'doc', 'archive', 'other'].map(key => ({ key }));
  // Literal t() calls keep these keys visible to the localization check.
  const typeLabel = key => ({
    all: t('全部'), dir: t('文件夹'), image: t('图片'), media: t('媒体'),
    doc: t('文档'), archive: t('压缩包'), other: t('其他')
  })[key] || key;
  const TYPE_TABS = ['all', 'dir', 'image', 'media', 'doc', 'archive', 'other'];
  const typeView = {
    tab: 'all',
    group: viewPref('group', 'type') === 'none' ? 'none' : 'type',
    collapsed: new Set(),
    hostEntries: null,
    layoutFor: null,
    layout: null
  };

  function entryTypeGroup(entry) {
    if (entry.isDirectory) return 'dir';
    switch (entry.fileType) {
      case 'image': return 'image';
      case 'video': case 'audio': case 'subtitle': return 'media';
      case 'pdf': case 'font': case 'office': case 'markdown': case 'tabular': case 'html': case 'text': return 'doc';
      case 'archive': return 'archive';
      default: return entry.isKnownArchive ? 'archive' : 'other';
    }
  }

  function arrangeEntries(hostEntries) {
    typeView.hostEntries = hostEntries || [];
    if (detailCache) return typeView.hostEntries;
    let list = typeView.tab === 'all' ? typeView.hostEntries : typeView.hostEntries.filter(e => entryTypeGroup(e) === typeView.tab);
    if (typeView.group === 'type' && typeView.tab === 'all') {
      const buckets = new Map(TYPE_GROUPS.map(g => [g.key, []]));
      for (const e of list) buckets.get(entryTypeGroup(e)).push(e);
      list = TYPE_GROUPS.flatMap(g => buckets.get(g.key));
    }
    return list;
  }

  // Slot layout for the grouped list: slot >= 0 is an entry index, slot < 0 a group header.
  // Entries in collapsed groups get slotOf[i] = -1 and are omitted from slots.
  function listLayout(entries, grid) {
    if (grid || detailCache || typeView.group !== 'type' || typeView.tab !== 'all' || !entries.length) return null;
    if (typeView.layoutFor === entries) return typeView.layout;
    const slots = [];
    const slotOf = new Int32Array(entries.length).fill(-1);
    const counts = new Map();
    for (const e of entries) {
      const g = entryTypeGroup(e);
      counts.set(g, (counts.get(g) || 0) + 1);
    }
    let current = null;
    entries.forEach((e, i) => {
      const g = entryTypeGroup(e);
      if (g !== current) {
        current = g;
        slots.push(-(TYPE_GROUPS.findIndex(x => x.key === g) + 1));
      }
      if (!typeView.collapsed.has(g)) {
        slotOf[i] = slots.length;
        slots.push(i);
      }
    });
    typeView.layoutFor = entries;
    typeView.layout = { slots, slotOf, counts };
    return typeView.layout;
  }

  let groupAnimCleanup = null;
  function cancelGroupAnim() {
    if (groupAnimCleanup) {
      const fn = groupAnimCleanup;
      groupAnimCleanup = null;
      fn(true);
    }
  }

  function collectGroupSiblingRows(hdr) {
    const rows = [];
    let node = hdr?.nextElementSibling;
    while (node && node.classList.contains('file-row')) {
      rows.push(node);
      node = node.nextElementSibling;
    }
    return rows;
  }

  function toggleTypeGroupCollapsed(key) {
    cancelGroupAnim();
    const collapsing = !typeView.collapsed.has(key);
    const body = dom.filelistBody;

    if (!paneMotionAllowed()) {
      if (collapsing) typeView.collapsed.add(key);
      else typeView.collapsed.delete(key);
      typeView.layoutFor = null;
      renderedRows.entries = null;
      renderFileList();
      return;
    }

    if (collapsing) {
      const hdr = body.querySelector(`.file-group-header[data-group-key="${key}"]`);
      const rows = collectGroupSiblingRows(hdr);
      if (!hdr || !rows.length) {
        typeView.collapsed.add(key);
        typeView.layoutFor = null;
        renderedRows.entries = null;
        renderFileList();
        return;
      }
      hdr.classList.add('collapsed');
      hdr.setAttribute('aria-expanded', 'false');
      const wrap = document.createElement('div');
      wrap.className = 'group-anim-wrap';
      const inner = document.createElement('div');
      inner.className = 'group-anim-inner';
      wrap.appendChild(inner);
      hdr.after(wrap);
      for (const r of rows) inner.appendChild(r);
      const startH = Math.min(wrap.scrollHeight, body.clientHeight + 80);
      wrap.style.height = `${startH}px`;
      wrap.style.opacity = '1';
      inner.style.transform = 'translateY(0)';
      void wrap.offsetHeight;
      wrap.style.height = '0px';
      wrap.style.opacity = '0';
      inner.style.transform = 'translateY(-6px)';

      let done = false;
      const finish = (aborted = false) => {
        if (done) return;
        done = true;
        clearTimeout(timer);
        wrap.removeEventListener('transitionend', onEnd);
        if (groupAnimCleanup === finish) groupAnimCleanup = null;
        typeView.collapsed.add(key);
        typeView.layoutFor = null;
        renderedRows.entries = null;
        if (!aborted) renderFileList();
      };
      const onEnd = (ev) => { if (ev.target === wrap && ev.propertyName === 'height') finish(false); };
      wrap.addEventListener('transitionend', onEnd);
      const timer = setTimeout(() => finish(false), 240);
      groupAnimCleanup = finish;
      return;
    }

    // Expanding: render the newly visible rows, then glide them open from height 0 -> targetH.
    typeView.collapsed.delete(key);
    typeView.layoutFor = null;
    renderedRows.entries = null;
    renderFileList();

    const hdr = body.querySelector(`.file-group-header[data-group-key="${key}"]`);
    const rows = collectGroupSiblingRows(hdr);
    if (!hdr || !rows.length) return;
    const caret = hdr.querySelector('.group-caret');
    if (caret) {
      caret.style.transition = 'none';
      caret.style.transform = 'rotate(-90deg)';
    }
    const wrap = document.createElement('div');
    wrap.className = 'group-anim-wrap';
    const inner = document.createElement('div');
    inner.className = 'group-anim-inner';
    wrap.appendChild(inner);
    hdr.after(wrap);
    for (const r of rows) inner.appendChild(r);

    const targetH = Math.min(wrap.scrollHeight, body.clientHeight + 80);
    wrap.style.transition = 'none';
    inner.style.transition = 'none';
    wrap.style.height = '0px';
    wrap.style.opacity = '0';
    inner.style.transform = 'translateY(-6px)';
    void wrap.offsetHeight;

    if (caret) {
      caret.style.transition = '';
      caret.style.transform = '';
    }
    wrap.style.transition = '';
    inner.style.transition = '';
    wrap.style.height = `${targetH}px`;
    wrap.style.opacity = '1';
    inner.style.transform = 'translateY(0)';

    let done = false;
    const finish = () => {
      if (done) return;
      done = true;
      clearTimeout(timer);
      wrap.removeEventListener('transitionend', onEnd);
      if (groupAnimCleanup === finish) groupAnimCleanup = null;
      if (wrap.parentNode) {
        const frag = document.createDocumentFragment();
        while (inner.firstChild) frag.appendChild(inner.firstChild);
        wrap.replaceWith(frag);
      }
    };
    const onEnd = (ev) => { if (ev.target === wrap && ev.propertyName === 'height') finish(); };
    wrap.addEventListener('transitionend', onEnd);
    const timer = setTimeout(finish, 250);
    groupAnimCleanup = finish;
  }

  function nextVisibleEntryIndex(entries, currentIdx, key, columns, pageStep) {
    if (!entries.length) return -1;
    const grid = browserView.mode === 'grid';
    const layout = listLayout(entries, grid);
    if (!layout) {
      if (key === 'Home') return 0;
      if (key === 'End') return entries.length - 1;
      if (currentIdx < 0) return (key === 'ArrowDown' || key === 'ArrowRight' || key === 'PageDown') ? 0 : entries.length - 1;
      const deltaMap = { ArrowDown: columns, ArrowUp: -columns, ArrowRight: 1, ArrowLeft: -1, PageDown: pageStep, PageUp: -pageStep };
      return Math.max(0, Math.min(entries.length - 1, currentIdx + (deltaMap[key] || 0)));
    }
    const visible = layout.slots.filter(s => s >= 0);
    if (!visible.length) return -1;
    if (key === 'Home') return visible[0];
    if (key === 'End') return visible[visible.length - 1];
    const forward = key === 'ArrowDown' || key === 'ArrowRight' || key === 'PageDown';
    const pos = visible.indexOf(currentIdx);
    if (pos < 0) {
      if (currentIdx < 0) return forward ? visible[0] : visible[visible.length - 1];
      if (forward) return visible.find(i => i > currentIdx) ?? visible[visible.length - 1];
      for (let k = visible.length - 1; k >= 0; k--) if (visible[k] < currentIdx) return visible[k];
      return visible[0];
    }
    const deltaMap = { ArrowDown: 1, ArrowUp: -1, ArrowRight: 1, ArrowLeft: -1, PageDown: pageStep, PageUp: -pageStep };
    const nextPos = Math.max(0, Math.min(visible.length - 1, pos + (deltaMap[key] || 0)));
    return visible[nextPos];
  }

  function createGroupHeaderElement(groupIndex, layout) {
    const g = TYPE_GROUPS[groupIndex];
    const collapsed = typeView.collapsed.has(g.key);
    const el = document.createElement('div');
    el.className = `file-group-header group-${g.key}${collapsed ? ' collapsed' : ''}`;
    el.dataset.groupKey = g.key;
    el.setAttribute('role', 'button');
    el.setAttribute('aria-expanded', String(!collapsed));
    const caret = `<svg class="group-caret" viewBox="0 0 12 12" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="m3 4.5 3 3 3-3"/></svg>`;
    el.innerHTML = `${caret}${getEntryIconSvg(g.key === 'dir' ? { isDirectory: true, fileType: 'dir', name: '' } : groupSampleEntry(g.key))}<span class="group-name">${escapeHtml(typeLabel(g.key))}</span><span class="group-count">${layout.counts.get(g.key) || 0}</span>`;
    return el;
  }

  function groupSampleEntry(key) {
    const type = { image: 'image', media: 'video', doc: 'text', archive: 'archive', other: 'other' }[key] || 'other';
    return { isDirectory: false, fileType: type, name: key === 'archive' ? 'a.zip' : '', isKnownArchive: key === 'archive' };
  }

  function renderTypeTabs() {
    const box = document.getElementById('type-tabs');
    if (!box) return;
    const host = typeView.hostEntries || [];
    if (!appState.archive.isOpen || detailCache || browserView.mode === 'gallery' || !host.length) {
      box.classList.add('hidden');
      return;
    }
    const counts = { all: host.length, dir: 0, image: 0, media: 0, doc: 0, archive: 0, other: 0 };
    for (const e of host) {
      const g = entryTypeGroup(e);
      if (g in counts) counts[g]++;
    }
    const tabs = TYPE_TABS.filter(k => k === 'all' || counts[k] > 0);
    box.classList.remove('hidden');
    box.innerHTML = tabs.map(k => `<button type="button" class="type-tab${typeView.tab === k ? ' active' : ''}" data-tab="${k}" aria-pressed="${typeView.tab === k}">${escapeHtml(typeLabel(k))}<span>${counts[k]}</span></button>`).join('');
    box.querySelectorAll('[data-tab]').forEach(b => b.addEventListener('click', () => setTypeTab(b.dataset.tab)));
  }

  function renderGroupControls() {
    document.querySelectorAll('[data-group]').forEach(b => b.setAttribute('aria-pressed', String(b.dataset.group === typeView.group)));
  }

  function setTypeTab(tab) {
    if (typeView.tab === tab) return;
    typeView.tab = tab;
    applyArrangement();
  }

  function setGroupMode(mode) {
    typeView.group = mode === 'none' ? 'none' : 'type';
    saveViewPref('group', typeView.group);
    renderGroupControls();
    applyArrangement();
  }

  function applyArrangement() {
    if (!typeView.hostEntries) return;
    if (paneGridSlideCleanup) { paneGridSlideCleanup(); paneGridSlideCleanup = null; }
    const st = appState.archive;
    st.entries = arrangeEntries(typeView.hostEntries);
    entryPositions = new Map();
    st.entries.forEach((entry, index) => { if (!entryPositions.has(entry.id)) entryPositions.set(entry.id, index); });
    for (const id of Array.from(appState.selectedIds)) if (!entryPositions.has(id)) appState.selectedIds.delete(id);
    if (appState.primarySelectedId && !entryPositions.has(appState.primarySelectedId)) {
      appState.primarySelectedId = appState.selectedIds.values().next().value || null;
      if (appState.primarySelectedId) loadEntryPreview(appState.primarySelectedId);
      else clearPreview();
    }
    appState.lastClickedIndex = entryPositions.get(appState.primarySelectedId) ?? -1;
    renderedRows.entries = null;
    dom.filelistBody.scrollTop = 0;
    renderTypeTabs();
    renderFileList();
    renderFilmstrip();
    updateSelectionUI();
  }

  // Row-slot position of an entry index in the current list (headers included).
  function entrySlot(index) {
    const layout = listLayout(appState.archive.entries || [], browserView.mode === 'grid');
    return layout ? layout.slotOf[index] : index;
  }

  function archiveChangedForTabs(oldArchivePath, st, oldDirectory) {
    return oldArchivePath !== st.archivePath || oldDirectory !== st.currentDirectoryPath;
  }

  function renderFileList(opts) {
    cancelGroupAnim();
    const entries = appState.archive.entries || [];
    const body = dom.filelistBody;
    const { grid, columns, height } = gridMetrics(opts?.overrideWidth);
    const layout = listLayout(entries, grid);
    const units = layout ? layout.slots.length : entries.length;
    const visible = Math.ceil(body.clientHeight / height);
    const effectiveScroll = Math.max(0, body.scrollTop - LIST_TOP_PADDING);
    const top = Math.min(Math.floor(effectiveScroll / height), Math.max(0, Math.ceil(units / columns) - visible));
    const margin = grid ? 1 : fileRowOverscan;
    const first = Math.max(0, top - margin) * columns;
    const end = Math.min(units, (top + visible + margin + 1) * columns);
    const modeKey = grid ? 'grid' : 'list';
    if (!grid && detailCache) {
      const size = detailCache.size;
      for (let i = first - first % size; i < end; i += size) requestDetails(i);
    }
    if (renderedRows.entries === entries && renderedRows.first === first && renderedRows.end === end &&
        renderedRows.columns === columns && renderedRows.mode === modeKey && (!grid || renderedRows.side === browserView.side)) {
      return;
    }

    if (grid) {
      body.style.setProperty('--cols', columns);
      body.style.setProperty('--tile', browserView.side + 'px');
      // Fast-path: when the exact same grid slice is already mounted (e.g. only --cols or --tile changed),
      // avoid detaching/re-attaching DOM nodes so WebView2 never flashes decoded thumbnail images.
      if (renderedRows.entries === entries && renderedRows.mode === modeKey &&
          renderedRows.first === first && renderedRows.end === end && entries.length > 0 && body.children.length > 0) {
        const expectedTopSpacer = first > 0;
        const expectedBottomSpacer = (units - end) > 0;
        const firstChildSpacer = body.firstElementChild?.getAttribute('aria-hidden') === 'true';
        const lastChildSpacer = body.lastElementChild?.getAttribute('aria-hidden') === 'true';
        if (expectedTopSpacer === firstChildSpacer && expectedBottomSpacer === lastChildSpacer) {
          if (firstChildSpacer) body.firstElementChild.style.height = `${Math.ceil(first / columns) * height}px`;
          if (lastChildSpacer) body.lastElementChild.style.height = `${Math.ceil((units - end) / columns) * height}px`;
          renderedRows = { entries, first, end, columns, mode: modeKey, side: browserView.side };
          return;
        }
      }
    }

    if (!entries.length) {
      renderedRows = { entries, first: 0, end: 0, columns, mode: modeKey, side: browserView.side };
      body.replaceChildren();
      body.classList.add('hidden');
      dom.filelistEmpty.classList.remove('hidden');
      const query = dom.searchInput.value.trim();
      dom.filelistEmptyText.textContent = query
        ? t('没有与「%@」匹配的项目', query)
        : t('此文件夹为空');
      return;
    }

    body.classList.remove('hidden');
    dom.filelistEmpty.classList.add('hidden');

    // Reuse existing DOM nodes for overlapping rows (O3) so scrolling eliminates GC churn and grid flicker.
    const canReuse = renderedRows.entries === entries && renderedRows.mode === modeKey;
    const existingById = new Map();
    if (canReuse) {
      for (const node of body.children) {
        if (node.dataset && node.dataset.id) existingById.set(node.dataset.id, node);
      }
    }
    renderedRows = { entries, first, end, columns, mode: modeKey, side: browserView.side };

    const frag = document.createDocumentFragment();
    function addSpacer(rows) {
      if (!rows) return;
      const spacer = document.createElement('div');
      spacer.setAttribute('aria-hidden', 'true');
      spacer.style.gridColumn = '1 / -1';
      spacer.style.height = `${Math.ceil(rows / columns) * height}px`;
      frag.appendChild(spacer);
    }
    addSpacer(first);
    for (let unit = first; unit < end; unit++) {
      const index = layout ? layout.slots[unit] : unit;
      if (index < 0) {
        frag.appendChild(createGroupHeaderElement(-index - 1, layout));
        continue;
      }
      const entry = entryAt(index);
      let row = existingById.get(entry.id);
      if (row) {
        const selected = appState.selectedIds.has(entry.id);
        row.id = `file-row-${index}`;
        row.dataset.index = String(index);
        row.classList.toggle('selected', selected);
        row.setAttribute('aria-selected', String(selected));
        row.setAttribute('aria-posinset', String(index + 1));
      } else {
        row = createFileRowElement(entry, index, entries.length, grid);
      }
      frag.appendChild(row);
    }

    addSpacer(units - end);
    body.replaceChildren(frag);
    if (grid || body.querySelector('.row-thumb:not(:has(img))')) scheduleVisibleThumbnailLoad();
  }

  function scheduleFileListUpdate() {
    if (fileListUpdate) return;
    fileListUpdate = requestAnimationFrame(() => {
      fileListUpdate = 0;
      renderFileList();
    });
  }

  function triggerDragOut() {
    if (appState.dragOutLock || appState.isNativeDraggingOut) return;
    const ids = Array.from(appState.selectedIds);
    if (!ids.length) return;
    appState.dragOutLock = true;
    appState.isNativeDraggingOut = true;
    document.body.classList.remove('is-file-dragover');
    invokeHost('dragOutEntries', { entryIds: ids })
      .then((res) => {
        if (!res || !res.started) appState.isNativeDraggingOut = false;
      })
      .catch((err) => {
        appState.isNativeDraggingOut = false;
        handleHostError(err);
      })
      .finally(() => {
        setTimeout(() => { appState.dragOutLock = false; }, 120);
      });
  }

  function triggerDirectoryDragOut(dirPath) {
    if (appState.dragOutLock || appState.isNativeDraggingOut) return;
    appState.dragOutLock = true;
    appState.isNativeDraggingOut = true;
    document.body.classList.remove('is-file-dragover');
    invokeHost('dragOutDirectory', { path: dirPath || '' })
      .then((res) => {
        if (!res || !res.started) appState.isNativeDraggingOut = false;
      })
      .catch((err) => {
        appState.isNativeDraggingOut = false;
        handleHostError(err);
      })
      .finally(() => {
        setTimeout(() => { appState.dragOutLock = false; }, 120);
      });
  }

  function handleRowClick(e, entry, index) {
    const entries = appState.archive.entries || [];
    if (e.shiftKey && appState.lastClickedIndex >= 0 && appState.lastClickedIndex < entries.length) {
      const start = Math.min(appState.lastClickedIndex, index);
      const end = Math.max(appState.lastClickedIndex, index);
      const layout = listLayout(entries, browserView.mode === 'grid');
      if (!e.ctrlKey && !e.metaKey) appState.selectedIds.clear();
      for (let i = start; i <= end; i++) {
        if (layout && layout.slotOf[i] < 0) continue;
        appState.selectedIds.add(entries[i].id);
      }
      appState.primarySelectedId = entry.id;
    } else if (e.ctrlKey || e.metaKey) {
      if (appState.selectedIds.has(entry.id)) {
        appState.selectedIds.delete(entry.id);
        if (appState.primarySelectedId === entry.id) {
          appState.primarySelectedId = Array.from(appState.selectedIds).pop() || null;
        }
      } else {
        appState.selectedIds.add(entry.id);
        appState.primarySelectedId = entry.id;
      }
      appState.lastClickedIndex = index;
    } else {
      selectSingleEntry(entry.id, index, true);
      return;
    }

    updateSelectionUI();
    if (appState.primarySelectedId) {
      loadEntryPreview(appState.primarySelectedId);
    } else {
      clearPreview();
    }
  }

  function selectSingleEntry(entryId, index, shouldPreview = true, options = {}) {
    appState.selectedIds.clear();
    appState.selectedIds.add(entryId);
    appState.primarySelectedId = entryId;
    appState.lastClickedIndex = index;
    updateSelectionUI(options);
    if (shouldPreview) {
      loadEntryPreview(entryId);
    }
  }

  function handleRowDoubleClick(entry) {
    if (!entry) return;
    if (entry.isDirectory) {
      invokeHost('navigateDirectory', { path: entry.normalizedPath || entry.path }).catch(handleHostError);
      return;
    }
    if (entry.isKnownArchive || entry.isPotentiallyNestedArchive) {
      drillIntoEntry(entry.id, { fallbackToPreview: true });
      return;
    }
    openLightbox();
  }

  // macOS handleDoubleClick / drillIntoNestedArchive: the host extracts the entry and only opens it
  // when it really is an archive. A double-clicked photo or video that is not one falls back to the
  // full preview; an explicit "open inner archive" says it is not a nested archive.
  async function drillIntoEntry(entryId, { fallbackToPreview = false } = {}) {
    try {
      const res = await invokeHost('drillIntoEntry', { entryId });
      if (!res || !res.notArchive) return;
      if (fallbackToPreview && appState.primarySelectedId === entryId) {
        // The password may have just been entered for the drill: drop a stale lock card so the
        // preview reloads with it.
        if (appState.previewData?.kind === 'locked') appState.previewData = null;
        openLightbox();
      } else if (!fallbackToPreview) {
        showToast(t('「%@」不是有效的嵌套压缩包', res.name || ''));
      }
    } catch (err) {
      handleHostError(err);
    }
  }

  function updateSelectionUI(options = {}) {
    dom.workspace.classList.toggle('multi-select', appState.selectedIds.size > 1);
    const fromFilmstrip = !!options.fromFilmstrip;
    dom.filelistBody.querySelectorAll('.file-row').forEach((row) => {
      const sel = appState.selectedIds.has(row.dataset.id);
      row.classList.toggle('selected', sel);
      row.setAttribute('aria-selected', String(sel));
    });
    const activeIdx = entryPositions.get(appState.primarySelectedId);
    if (activeIdx !== undefined) {
      dom.filelistBody.setAttribute('aria-activedescendant', `file-row-${activeIdx}`);
    } else {
      dom.filelistBody.removeAttribute('aria-activedescendant');
    }

    syncFilmstripSelection(!fromFilmstrip);

    const picked = document.getElementById('extract-picked');
    picked.classList.toggle('hidden', !appState.selectedIds.size);
    picked.textContent = t('提取所选（%d）', appState.selectedIds.size);

    dom.menuExtractSelected.disabled = appState.selectedIds.size === 0;
    const canDelete = !!appState.archive.isEditable && appState.selectedIds.size > 0;
    if (dom.btnDeleteEntries) {
      dom.btnDeleteEntries.disabled = !canDelete;
    }
    const selDel = document.getElementById('btn-sel-delete');
    if (selDel) selDel.disabled = !canDelete;
    renderStatusBar();
  }

  // Counts roll in when they change, like .contentTransition(.numericText()) on macOS.
  function setRollingText(el, text) {
    if (el.textContent === text) return;
    const had = el.textContent !== '' && !el.classList.contains('hidden');
    el.textContent = text;
    if (had && motionAllowed()) {
      el.animate([{ opacity: 0, transform: 'translateY(5px)' }, { opacity: 1, transform: 'translateY(0)' }], MOTION.snappy);
    }
  }

  let selectionSizeTimer;
  let selectionSizeRevision = 0;

  function renderStatusBar() {
    clearTimeout(selectionSizeTimer);
    const revision = ++selectionSizeRevision;
    const st = appState.archive;
    setRollingText(dom.statusSummary, st.isOpen
      ? (st.statusSummary || t('共 %d 项', (st.entries || []).length))
      : 'ParcelZip');

    if (st.isOpen && appState.selectedIds.size > 0) {
      let totalSize = 0;
      for (const id of appState.selectedIds) {
        const e = findArchiveEntry(id);
        if (e?.isDirectory) {
          totalSize = null;
          selectionSizeTimer = setTimeout(async () => {
            const entryIds = [...appState.selectedIds];
            try {
              const size = await invokeHost('selectedSize', {entryIds});
              if (revision === selectionSizeRevision) {
                setRollingText(dom.statusSelection, t('已选 %d 项（%@）', entryIds.length, size));
              }
            } catch { /* Keep the unknown-size marker if the window closes. */ }
          }, 100);
          break;
        }
        if (e && !e.isDirectory) {
          if (typeof e.size !== 'number') {
            totalSize = null;
            break;
          }
          totalSize += e.size;
        }
      }
      setRollingText(dom.statusSelection, t('已选 %d 项（%@）', appState.selectedIds.size, totalSize === null ? '—' : formatBytes(totalSize)));
      dom.statusSelection.classList.remove('hidden');
    } else {
      dom.statusSelection.classList.add('hidden');
    }

    renderSidebarFooter();
  }

  // macOS SidebarTreeView.archiveSummaryFooter: format, ZIP64, nested read-only / editable, package size.
  function renderSidebarFooter() {
    const st = appState.archive;
    const footer = document.getElementById('sidebar-footer');
    if (!footer) return;
    footer.classList.toggle('hidden', !st.isOpen || !st.archiveType);
    if (!st.isOpen) return;
    document.getElementById('sb-type').textContent = st.archiveType || '';
    document.getElementById('sb-zip64').classList.toggle('hidden', !st.isZip64);
    const pill = dom.statusEditablePill;
    pill.classList.remove('pz-badge-orange', 'pz-badge-green');
    if (st.isNested) {
      pill.innerHTML = `<svg viewBox="0 0 16 16" fill="currentColor" aria-hidden="true"><path d="M4.5 7V5.5a3.5 3.5 0 0 1 7 0V7h.25A1.75 1.75 0 0 1 13.5 8.75v4.5A1.75 1.75 0 0 1 11.75 15h-7.5A1.75 1.75 0 0 1 2.5 13.25v-4.5A1.75 1.75 0 0 1 4.25 7h.25Zm1.5 0h4V5.5a2 2 0 0 0-4 0V7Z"/></svg>${escapeHtml(t('嵌套只读'))}`;
      pill.classList.add('pz-badge-orange');
      pill.classList.remove('hidden');
    } else if (st.isEditable) {
      pill.innerHTML = `<svg viewBox="0 0 16 16" fill="currentColor" aria-hidden="true"><path d="M11.3 1.7a1.7 1.7 0 0 1 2.4 2.4l-8.1 8.1-3.1.7.7-3.1 8.1-8.1Z"/></svg>${escapeHtml(t('可编辑'))}`;
      pill.classList.add('pz-badge-green');
      pill.classList.remove('hidden');
    } else {
      pill.classList.add('hidden');
    }
    document.getElementById('sb-size').textContent = st.physicalSizeText ? t('包体积：%@', st.physicalSizeText) : '';
  }

  // =========================================================================
  // 9. Image Zoom / Pan Controller (Shared by Preview Pane & Lightbox)
  // =========================================================================
  // A label that always takes the width of its widest variant, so switching it (Fit ↔ 100%,
  // Start ↔ Running…) never nudges the controls next to it.
  const ZOOM_LABEL_VARIANTS = () => [t('适应'), '800%'];
  function setStableLabel(el, text, variants = []) {
    if (!el) return;
    const all = [...new Set([text, ...variants])];
    const key = all.join('\u0001');
    if (el.dataset.stableKey !== key) {
      el.dataset.stableKey = key;
      el.innerHTML = `<span class="pz-stable"><span class="pz-stable-text"></span>${all
        .map((v) => `<span class="pz-stable-ghost" aria-hidden="true">${escapeHtml(v)}</span>`).join('')}</span>`;
    }
    el.querySelector('.pz-stable-text').textContent = text;
  }

  const ZOOM_MIN = 0.1;
  const ZOOM_MAX = 8.0;
  const ZOOM_STEP = 1.25;

  class ImageZoomController {
    constructor(viewportEl, imgEl, labelEl) {
      this.viewport = viewportEl;
      this.img = imgEl;
      this.labelEl = labelEl;
      this.mode = 'fit'; // 'fit' | 'zoom'
      this.scale = 1;
      this.rotation = 0;
      this.panX = 0;
      this.panY = 0;
      this.isPanning = false;
      this.startX = 0;
      this.startY = 0;
      this._panFrame = 0;
      this._onWheel = this._onWheel.bind(this);
      this._onDblClick = this._onDblClick.bind(this);
      this._onMouseDown = this._onMouseDown.bind(this);
      this._onMouseMove = this._onMouseMove.bind(this);
      this._onMouseUp = this._onMouseUp.bind(this);

      viewportEl.addEventListener('wheel', this._onWheel, { passive: false });
      viewportEl.addEventListener('dblclick', this._onDblClick);
      viewportEl.addEventListener('mousedown', this._onMouseDown);
      this.update();
    }

    getFitScale() {
      const sideways = this.rotation % 180 !== 0;
      const natW = (sideways ? this.img.naturalHeight : this.img.naturalWidth) || 1;
      const natH = (sideways ? this.img.naturalWidth : this.img.naturalHeight) || 1;
      const rect = this.viewport.getBoundingClientRect();
      const availW = Math.max(1, rect.width - 24);
      const availH = Math.max(1, rect.height - 24);
      return Math.min(1, availW / natW, availH / natH);
    }

    rotateBy(deg) {
      this.rotation = (this.rotation + deg + 360) % 360;
      this.panX = 0;
      this.panY = 0;
      this.update();
    }

    setFit() {
      this.mode = 'fit';
      this.scale = 1;
      this.panX = 0;
      this.panY = 0;
      this.update();
    }

    // Size of the image on screen at `scale`, accounting for a quarter-turn rotation.
    _displaySize(scale) {
      const sideways = this.rotation % 180 !== 0;
      const w = (sideways ? this.img.naturalHeight : this.img.naturalWidth) || 1;
      const h = (sideways ? this.img.naturalWidth : this.img.naturalHeight) || 1;
      return { w: w * scale, h: h * scale };
    }

    // Keep the picture on screen: a larger-than-viewport image cannot be dragged past its edges,
    // a smaller one cannot leave the viewport.
    _clampPan() {
      const rect = this.viewport.getBoundingClientRect();
      const { w, h } = this._displaySize(this.scale);
      const maxX = Math.abs(w - rect.width) / 2;
      const maxY = Math.abs(h - rect.height) / 2;
      this.panX = Math.max(-maxX, Math.min(maxX, this.panX));
      this.panY = Math.max(-maxY, Math.min(maxY, this.panY));
    }

    // Zoom to `nextScale`, keeping the image point under (clientX, clientY) fixed; without a
    // point the viewport centre is the anchor. Range 0.1–8.0, same as the macOS viewer.
    setZoom(nextScale, clientX, clientY) {
      const prevScale = this.mode === 'fit' ? this.getFitScale() : this.scale;
      if (this.mode === 'fit') { this.panX = 0; this.panY = 0; }
      const scale = Math.max(ZOOM_MIN, Math.min(ZOOM_MAX, nextScale));
      if (Number.isFinite(clientX) && Number.isFinite(clientY) && prevScale > 0) {
        const rect = this.viewport.getBoundingClientRect();
        const dx = clientX - (rect.left + rect.width / 2);
        const dy = clientY - (rect.top + rect.height / 2);
        const k = scale / prevScale;
        this.panX = dx - (dx - this.panX) * k;
        this.panY = dy - (dy - this.panY) * k;
      } else if (prevScale > 0) {
        const k = scale / prevScale;
        this.panX *= k;
        this.panY *= k;
      }
      this.mode = 'zoom';
      this.scale = scale;
      this._clampPan();
      this.update();
    }

    stepZoom(factor, clientX, clientY) {
      const base = this.mode === 'fit' ? this.getFitScale() : this.scale;
      this.setZoom(base * factor, clientX, clientY);
    }

    toggleFitOneToOne() {
      if (this.mode === 'fit') {
        this.panX = 0;
        this.panY = 0;
        this.setZoom(1.0);
      } else {
        this.setFit();
      }
    }

    update() {
      const rot = this.rotation ? ` rotate(${this.rotation}deg)` : '';
      this.img.classList.toggle('sideways', this.rotation % 180 !== 0);
      if (this.mode === 'fit') {
        this.viewport.classList.remove('zoomed', 'panning');
        if (this.rotation % 180 !== 0) {
          const rect = this.viewport.getBoundingClientRect();
          const curW = this.img.offsetWidth || 1;
          const curH = this.img.offsetHeight || 1;
          const fit = Math.min(1, (Math.max(1, rect.width - 24)) / curH, (Math.max(1, rect.height - 24)) / curW);
          this.img.style.transform = `scale(${fit})${rot}`;
        } else {
          this.img.style.transform = rot.trim();
        }
        setStableLabel(this.labelEl, t('适应'), ZOOM_LABEL_VARIANTS());
      } else {
        this.viewport.classList.add('zoomed');
        this.img.style.transform = `translate3d(${this.panX}px, ${this.panY}px, 0) scale(${this.scale})${rot}`;
        setStableLabel(this.labelEl, `${Math.round(this.scale * 100)}%`, ZOOM_LABEL_VARIANTS());
      }
    }

    _onWheel(e) {
      e.preventDefault();
      // Lines/pages → pixels so mouse wheels and precision touchpads zoom at a similar rate.
      const unit = e.deltaMode === 1 ? 16 : e.deltaMode === 2 ? this.viewport.clientHeight || 400 : 1;
      const delta = Math.max(-300, Math.min(300, e.deltaY * unit));
      if (!delta) return;
      this.stepZoom(Math.exp(-delta * 0.002), e.clientX, e.clientY);
    }

    _onDblClick(e) {
      e.preventDefault();
      this.toggleFitOneToOne();
    }

    _onMouseDown(e) {
      if (e.button !== 0 || this.mode !== 'zoom') return;
      e.preventDefault();
      this.isPanning = true;
      this.startX = e.clientX - this.panX;
      this.startY = e.clientY - this.panY;
      this.viewport.classList.add('panning');
      window.addEventListener('mousemove', this._onMouseMove);
      window.addEventListener('mouseup', this._onMouseUp);
    }

    _onMouseMove(e) {
      if (!this.isPanning) return;
      this.panX = e.clientX - this.startX;
      this.panY = e.clientY - this.startY;
      this._clampPan();
      // Coalesce mousemove bursts into one transform write per frame.
      if (!this._panFrame) {
        this._panFrame = requestAnimationFrame(() => {
          this._panFrame = 0;
          if (this.mode === 'zoom') this.update();
        });
      }
    }

    _onMouseUp() {
      if (this._panFrame) { cancelAnimationFrame(this._panFrame); this._panFrame = 0; }
      if (this.isPanning && this.mode === 'zoom') this.update();
      this.isPanning = false;
      this.viewport.classList.remove('panning');
      window.removeEventListener('mousemove', this._onMouseMove);
      window.removeEventListener('mouseup', this._onMouseUp);
    }

    destroy() {
      if (this._panFrame) { cancelAnimationFrame(this._panFrame); this._panFrame = 0; }
      this.viewport.removeEventListener('wheel', this._onWheel);
      this.viewport.removeEventListener('dblclick', this._onDblClick);
      this.viewport.removeEventListener('mousedown', this._onMouseDown);
      window.removeEventListener('mousemove', this._onMouseMove);
      window.removeEventListener('mouseup', this._onMouseUp);
    }
  }

  let inlineZoomCtrl = null;
  let lightboxZoomCtrl = null;

  // +/= zoom in, - zoom out (×/÷1.25), 0 back to fit. Returns true when the key was handled.
  function lightboxZoomKey(e) {
    const ctrl = lightboxZoomCtrl;
    if (!ctrl || !ctrl.img?.isConnected) return false;
    if (e.key === '+' || e.key === '=' || e.code === 'NumpadAdd') { ctrl.stepZoom(ZOOM_STEP); return true; }
    if (e.key === '-' || e.key === '_' || e.code === 'NumpadSubtract') { ctrl.stepZoom(1 / ZOOM_STEP); return true; }
    if (e.key === '0' || e.code === 'Numpad0') { ctrl.setFit(); return true; }
    return false;
  }

  // =========================================================================
  // 10. Rich Preview Renderers (Subtitle / Markdown / Code / Media / Image)
  // =========================================================================
  function releaseMediaElements(container) {
    if (!container) return;
    container.querySelectorAll('video, audio').forEach((media) => {
      try {
        media.pause();
        media.removeAttribute('src');
        media.load();
      } catch {}
    });
    container.querySelectorAll('iframe').forEach((frame) => {
      try {
        frame.src = 'about:blank';
      } catch {}
    });
  }

  // Splits highlight.js output into per-line HTML. A token can span lines (block comments,
  // template strings), so spans still open at a line break are closed there and reopened on the
  // next line; every line stays well-formed on its own.
  function splitHighlightedLines(html) {
    const lines = [];
    const open = [];
    let current = '';
    const re = /(<span[^>]*>)|(<\/span>)|(\n)|([^<\n]+)/g;
    let m;
    while ((m = re.exec(html)) !== null) {
      if (m[1]) { open.push(m[1]); current += m[1]; }
      else if (m[2]) { open.pop(); current += m[2]; }
      else if (m[3]) {
        lines.push(current + '</span>'.repeat(open.length));
        current = open.join('');
      } else { current += m[4]; }
    }
    lines.push(current + '</span>'.repeat(open.length));
    return lines;
  }

  // Code and text previews: line numbers, plus syntax colours when the file type is known
  // (shared/vendor/highlight/parcel-highlight.js, the same entry point the macOS app runs).
  function renderCodeTableHtml(text, fileName = '') {
    const source = String(text ?? '').replace(/\r\n?/g, '\n');
    const highlighted = window.ParcelHighlight ? window.ParcelHighlight.highlight(source, fileName) : null;
    const lines = highlighted ? splitHighlightedLines(highlighted.html) : source.split('\n').map(escapeHtml);
    // The preview byte limit still allows hundreds of thousands of short lines.
    // Keep those out of WebView2's per-row table layout and accessibility tree.
    const blockSize = lines.length > 4096 ? 256 : 1;
    const rows = [];
    for (let i = 0; i < lines.length; i += blockSize) {
      const count = Math.min(blockSize, lines.length - i);
      const numbers = count === 1 ? i + 1 : Array.from({ length: count }, (_, j) => i + j + 1).join('\n');
      const body = count === 1 ? lines[i] : lines.slice(i, i + count).join('\n');
      if (blockSize > 1) {
        const trailingBreak = !lines[i + count - 1] ? '\n' : '';
        rows.push(`<div class="code-slice" style="--slice-h:${count * 21}px"><div class="code-line-num">${numbers}</div><div class="code-line-text">${body}${trailingBreak}</div></div>`);
        continue;
      }
      rows.push(`<tr><td class="code-line-num">${numbers}</td><td class="code-line-text">${body}</td></tr>`);
    }
    const lang = highlighted ? ` data-language="${escapeHtml(highlighted.language)}"` : '';
    // Fixed gutter width from the digit count, so the viewer's background can paint the gutter down
    // to the bottom of the pane (as on macOS) instead of stopping after the last line.
    const gutter = Math.max(44, Math.ceil(String(lines.length).length * 7.5 + 22));
    if (blockSize > 1) {
      // Account for wide CJK glyphs (2ch) and tabs (4ch) so horizontal scroll width doesn't jump.
      let width = 0, cur = 0;
      for (let i = 0; i < source.length; i++) {
        const ch = source.charCodeAt(i);
        if (ch === 10) {
          if (cur > width) width = cur;
          cur = 0;
        } else if (ch === 9) {
          cur += 4;
        } else {
          cur += ch > 0x2E7F ? 2 : 1;
        }
      }
      if (cur > width) width = cur;
      return `<div class="text-viewer${highlighted ? ' is-highlighted' : ''}"${lang} style="--gutter-w:${gutter}px"><div class="code-table code-blocks" style="min-width:calc(${width}ch + var(--gutter-w) + 28px)">${rows.join('')}</div></div>`;
    }
    const tableClass = 'code-table';
    return `<div class="text-viewer${highlighted ? ' is-highlighted' : ''}"${lang} style="--gutter-w:${gutter}px"><table class="${tableClass}"><tbody>${rows.join('')}</tbody></table></div>`;
  }

  function renderSubtitleRichHtml(text, fileName) {
    const ext = getFileExtension(fileName);
    const raw = String(text ?? '').replace(/\r\n/g, '\n');
    const lines = raw.split('\n');
    const metaChips = [];
    const cues = [];

    const isLyrics = ext === 'lrc' || ext === 'krc' || ext === 'trc' || ext === 'yrc';
    if (isLyrics) {
      const metaLabelMap = { ti: t('标题'), ar: t('艺术家'), al: t('专辑'), by: t('制作'), offset: t('偏移') };
      const metaRe = /^\[([a-zA-Z]+):([^\]]*)\]$/;
      const tsRe = /\[(\d{1,3}:\d{2}(?:[.:]\d{1,3})?)\]/g;

      for (const line of lines) {
        const trimmed = line.trim();
        if (!trimmed) continue;
        const mm = trimmed.match(metaRe);
        if (mm && !/^\d+$/.test(mm[1])) {
          const key = mm[1].toLowerCase();
          const val = mm[2].trim();
          if (val) metaChips.push({ k: metaLabelMap[key] || mm[1].toUpperCase(), v: val });
          continue;
        }
        const timestamps = [];
        let m;
        tsRe.lastIndex = 0;
        while ((m = tsRe.exec(trimmed)) !== null) {
          timestamps.push(m[1]);
        }
        const body = trimmed.replace(tsRe, '').trim();
        if (timestamps.length > 0 || body) {
          cues.push({ timestamps, text: body });
        }
      }
    } else if (ext === 'ass' || ext === 'ssa') {
      for (const line of lines) {
        const trimmed = line.trim();
        if (!trimmed) continue;
        if (/^(Title|Original Script|PlayResX|PlayResY):/i.test(trimmed)) {
          const idx = trimmed.indexOf(':');
          metaChips.push({ k: trimmed.slice(0, idx).trim(), v: trimmed.slice(idx + 1).trim() });
          continue;
        }
        if (/^Dialogue:/i.test(trimmed)) {
          const rest = trimmed.slice(trimmed.indexOf(':') + 1).trim();
          const parts = rest.split(',');
          if (parts.length >= 10) {
            const start = parts[1].trim();
            const end = parts[2].trim();
            const style = parts[3].trim();
            const actor = parts[4].trim();
            const dialogue = parts.slice(9).join(',')
              .replace(/\{[^}]*\}/g, '')
              .replace(/\\N|\\n/g, '\n')
              .replace(/\\h/g, ' ')
              .trim();
            if (dialogue) {
              cues.push({
                timestamps: [`${start} → ${end}`],
                actor: actor || (style && style !== 'Default' ? style : ''),
                text: dialogue
              });
            }
          }
        }
      }
    } else {
      // SRT / VTT / SBV / SUB
      const cleanedRaw = raw.replace(/^\uFEFF/, '');
      const blocks = cleanedRaw.split(/\n[ \t]*\n+/);
      const timeRangeRe = /(\d{1,2}:\d{2}:\d{2}[.,]\d{1,3}|\d{1,2}:\d{2}[.,]\d{1,3})\s*(?:-->|,)\s*(\d{1,2}:\d{2}:\d{2}[.,]\d{1,3}|\d{1,2}:\d{2}[.,]\d{1,3})/;
      for (const block of blocks) {
        const bLines = block.split('\n').map((l) => l.trim()).filter(Boolean);
        if (!bLines.length) continue;
        if (bLines[0].startsWith('WEBVTT')) {
          metaChips.push({ k: t('格式'), v: 'WebVTT' });
          continue;
        }
        if (bLines[0].startsWith('NOTE') || bLines[0] === 'STYLE' || bLines[0] === 'REGION') {
          continue;
        }
        let tsIdx = bLines.findIndex((l) => timeRangeRe.test(l));
        if (tsIdx >= 0) {
          const m = bLines[tsIdx].match(timeRangeRe);
          const body = bLines.slice(tsIdx + 1).join('\n').replace(/<[^>]+>/g, '');
          cues.push({ timestamps: [`${m[1]} → ${m[2]}`], text: body });
        } else {
          // Generic fallback line highlighting
          for (const bl of bLines) {
            const singleTs = bl.match(/^(\{[^}]+\}|\[[^\]]+\])\s*(.*)$/);
            if (singleTs) {
              cues.push({ timestamps: [singleTs[1]], text: singleTs[2] });
            } else if (!/^\d+$/.test(bl)) {
              cues.push({ timestamps: [], text: bl });
            }
          }
        }
      }
    }

    if (!cues.length && !metaChips.length) {
      return renderCodeTableHtml(raw, fileName);
    }

    const metaHtml = metaChips.length
      ? `<div class="sub-meta-bar">${metaChips.map((c) => `<span class="sub-meta-chip"><strong>${escapeHtml(c.k)}</strong> ${escapeHtml(c.v)}</span>`).join('')}</div>`
      : '';

    const cuesHtml = cues.map((cue, index) => {
      const timestamps = escapeHtml(cue.timestamps.join(' '));
      if (isLyrics) {
        const timeHtml = timestamps ? `<span class="sub-time">${timestamps}</span>` : '';
        return `<div class="sub-cue-row">${timeHtml}<div class="sub-text">${escapeHtml(cue.text || '♪')}</div></div>`;
      }
      const actorHtml = cue.actor ? `<span class="sub-actor-pill">${escapeHtml(cue.actor)}</span>` : '';
      return `<div class="sub-cue-card"><span class="sub-cue-number">${index + 1}</span><div class="sub-cue-header"><span class="sub-time">${timestamps}</span>${actorHtml}</div><div class="sub-text">${escapeHtml(cue.text)}</div></div>`;
    }).join('');

    return `<div class="subtitle-viewer">${metaHtml}<div class="sub-cue-list${isLyrics ? ' sub-lyrics-list' : ''}">${cuesHtml}</div></div>`;
  }

  function renderMarkdownSafeHtml(mdText) {
    const src = String(mdText ?? '').replace(/\r\n/g, '\n');
    const lines = src.split('\n');
    const out = [];
    let i = 0;

    function formatInline(raw) {
      // Split by inline code first so code spans are never transformed
      const parts = raw.split(/(`[^`]+`)/g);
      return parts.map((part) => {
        if (part.startsWith('`') && part.endsWith('`') && part.length >= 2) {
          return `<code>${escapeHtml(part.slice(1, -1))}</code>`;
        }
        let s = escapeHtml(part);
        // Safe links [label](url) — protect rendered <a> tags with placeholders so URLs containing
        // underscores, asterisks, or tildes are never corrupted by inline emphasis regexes below.
        const applyEmphasis = (str) => str
          .replace(/\*\*\*([^*]+)\*\*\*/g, '<strong><em>$1</em></strong>')
          .replace(/\*\*([^*]+)\*\*/g, '<strong>$1</strong>')
          .replace(/__([^_]+)__/g, '<strong>$1</strong>')
          .replace(/\*([^*\n]+)\*/g, '<em>$1</em>')
          .replace(/~~([^~]+)~~/g, '<del>$1</del>');
        const linkPlaceholders = [];
        s = s.replace(/\[([^\]]+)\]\(([^)\s]+)\)/g, (_, label, url) => {
          const decodedUrl = url.replace(/&amp;/g, '&').replace(/&#39;/g, "'");
          if (/^(https?:|mailto:)/i.test(decodedUrl)) {
            const token = `\u0000LINK${linkPlaceholders.length}\u0000`;
            linkPlaceholders.push(`<a href="${escapeHtml(decodedUrl)}" target="_blank" rel="noopener noreferrer">${applyEmphasis(label)}</a>`);
            return token;
          }
          return `${applyEmphasis(label)} (${url})`;
        });
        s = applyEmphasis(s);
        if (linkPlaceholders.length > 0) {
          s = s.replace(/\u0000LINK(\d+)\u0000/g, (_, idx) => linkPlaceholders[Number(idx)] || '');
        }
        return s;
      }).join('');
    }

    while (i < lines.length) {
      const line = lines[i];

      // Fenced code block (accepts c++, c#, ts title="foo", etc.)
      const fenceMatch = line.match(/^```([^\n]*)$/);
      if (fenceMatch) {
        const lang = fenceMatch[1].trim().split(/\s+/)[0] || '';
        const codeLines = [];
        i++;
        while (i < lines.length && !/^```\s*$/.test(lines[i])) {
          codeLines.push(lines[i]);
          i++;
        }
        i++; // skip closing fence
        out.push(`<pre><code${lang ? ` data-lang="${escapeHtml(lang)}"` : ''}>${escapeHtml(codeLines.join('\n'))}</code></pre>`);
        continue;
      }

      // Blank line
      if (!line.trim()) {
        i++;
        continue;
      }

      // Horizontal rule
      if (/^(\*{3,}|-{3,}|_{3,})\s*$/.test(line.trim())) {
        out.push('<hr />');
        i++;
        continue;
      }

      // Heading (also safely consumes empty "# " lines)
      const heading = line.match(/^(#{1,6})\s+(.*)$/);
      if (heading) {
        const level = heading[1].length;
        const headingText = heading[2].replace(/\s*#+\s*$/, '').trim();
        if (headingText) {
          out.push(`<h${level}>${formatInline(headingText)}</h${level}>`);
        }
        i++;
        continue;
      }

      // Blockquote
      if (/^>\s?/.test(line)) {
        const qLines = [];
        while (i < lines.length && /^>\s?/.test(lines[i])) {
          qLines.push(lines[i].replace(/^>\s?/, ''));
          i++;
        }
        out.push(`<blockquote><p>${qLines.map(formatInline).join('<br />')}</p></blockquote>`);
        continue;
      }

      // Table
      if (line.includes('|') && i + 1 < lines.length && /^\s*\|?\s*:?-{3,}:?\s*(\|\s*:?-{3,}:?\s*)+\|?\s*$/.test(lines[i + 1])) {
        const splitRow = (r) => r.trim().replace(/^\||\|$/g, '').split('|').map((c) => c.trim());
        const headers = splitRow(line);
        i += 2;
        const bodyRows = [];
        while (i < lines.length && lines[i].includes('|') && lines[i].trim()) {
          bodyRows.push(splitRow(lines[i]));
          i++;
        }
        const ths = headers.map((h) => `<th>${formatInline(h)}</th>`).join('');
        const trs = bodyRows.map((row) => `<tr>${row.map((c) => `<td>${formatInline(c)}</td>`).join('')}</tr>`).join('');
        out.push(`<div class="md-table-wrap"><table><thead><tr>${ths}</tr></thead><tbody>${trs}</tbody></table></div>`);
        continue;
      }

      // Unordered list
      if (/^\s*[-*+]\s+/.test(line)) {
        const items = [];
        while (i < lines.length && /^\s*[-*+]\s+/.test(lines[i])) {
          let itemText = lines[i].replace(/^\s*[-*+]\s+/, '');
          const task = itemText.match(/^\[([ xX])\]\s+(.*)$/);
          if (task) {
            const checked = task[1].toLowerCase() === 'x';
            items.push(`<li style="list-style:none;margin-left:-1.1em"><input type="checkbox" disabled${checked ? ' checked' : ''} />${formatInline(task[2])}</li>`);
          } else {
            items.push(`<li>${formatInline(itemText)}</li>`);
          }
          i++;
        }
        out.push(`<ul>${items.join('')}</ul>`);
        continue;
      }

      // Ordered list
      if (/^\s*\d+\.\s+/.test(line)) {
        const items = [];
        while (i < lines.length && /^\s*\d+\.\s+/.test(lines[i])) {
          items.push(`<li>${formatInline(lines[i].replace(/^\s*\d+\.\s+/, ''))}</li>`);
          i++;
        }
        out.push(`<ol>${items.join('')}</ol>`);
        continue;
      }

      // Paragraph (with guaranteed forward-progress guard so malformed syntax can never infinite-loop)
      const pLines = [];
      while (
        i < lines.length &&
        lines[i].trim() &&
        !/^(#{1,6}\s|```|>\s?|\s*[-*+]\s+|\s*\d+\.\s+|(\*{3,}|-{3,}|_{3,})\s*$)/.test(lines[i])
      ) {
        pLines.push(lines[i]);
        i++;
      }
      if (pLines.length === 0) {
        out.push(`<p>${formatInline(lines[i])}</p>`);
        i++;
      } else {
        out.push(`<p>${pLines.map(formatInline).join('<br />')}</p>`);
      }
    }

    return `<div class="markdown-viewer">${out.join('\n')}</div>`;
  }

  // =========================================================================
  // 11. Preview Loading, Metadata Footer & Stage Rendering
  // =========================================================================
  function renderPreviewMetadataFooter(entry, resolution = null, cameraModel = null) {
    const footer = dom.previewMetadataFooter;
    if (!footer) return;
    if (!entry) {
      footer.classList.add('hidden');
      footer.innerHTML = '';
      return;
    }

    const rows = [];
    if (entry.fileType === 'image') {
      if (resolution && resolution.width > 0 && resolution.height > 0) {
        const wStr = Number(resolution.width).toLocaleString();
        const hStr = Number(resolution.height).toLocaleString();
        const resText = t('%d × %d 像素', wStr, hStr);
        const fullText = cameraModel ? `${resText} · ${cameraModel}` : resText;
        rows.push({
          label: t('分辨率'),
          valueHtml: escapeHtml(fullText)
        });
      } else {
        rows.push({
          label: t('分辨率'),
          valueHtml: '<span class="meta-footer-muted">—</span>'
        });
      }
    } else {
      const ext = getFileExtension(entry.name || '');
      const fmtText = entry.isDirectory ? t('文件夹') : (ext ? ext.toUpperCase() : '—');
      rows.push({
        label: t('格式'),
        valueHtml: fmtText === '—' ? '<span class="meta-footer-muted">—</span>' : escapeHtml(fmtText)
      });
    }

    if (!entry.isDirectory) {
      const sizeText = entry.formattedSize || (typeof entry.size === 'number' ? formatBytes(entry.size) : '—');
      rows.push({
        label: t('原始大小'),
        valueHtml: sizeText === '—' ? '<span class="meta-footer-muted">—</span>' : escapeHtml(sizeText + (entry.size >= 1024 ? ' (' + (entry.exactBytes ?? entry.size) + ' B)' : ''))
      });
      const packedText = entry.formattedPackedSize || (typeof entry.packedSize === 'number' ? formatBytes(entry.packedSize) : '—');
      const ratioHtml = (entry.compressionRatio !== null && entry.compressionRatio !== undefined)
        ? `<span class="meta-footer-muted">(${escapeHtml(entry.compressionRatio)}%)</span>`
        : '';
      rows.push({
        label: t('压缩后'),
        valueHtml: packedText === '—' ? '<span class="meta-footer-muted">—</span>' : `${escapeHtml(packedText)}${ratioHtml}`
      });
    } else {
      rows.push({ label: t('原始大小'), valueHtml: '<span class="meta-footer-muted">—</span>' });
      rows.push({ label: t('压缩后'), valueHtml: '<span class="meta-footer-muted">—</span>' });
    }

    rows.push({
      label: t('方式'),
      valueHtml: entry.method ? escapeHtml(entry.method) : '<span class="meta-footer-muted">—</span>'
    });

    rows.push({
      label: 'CRC32',
      valueHtml: entry.crc
        ? `<span class="meta-footer-mono">${escapeHtml(entry.crc)}</span>`
        : '<span class="meta-footer-muted">—</span>'
    });

    const lockHtml = entry.isEncrypted
      ? `<span class="meta-footer-lock" title="${escapeHtml(t('加密'))}"><svg width="12" height="12" viewBox="0 0 16 16" fill="none"><rect x="3.2" y="7.2" width="9.6" height="6.6" rx="1.6" stroke="currentColor" stroke-width="1.4"/><path d="M5.2 7.2V5.2a2.8 2.8 0 0 1 5.6 0v2" stroke="currentColor" stroke-width="1.4"/></svg></span>`
      : '';

    const PROP_ICONS = {
      [t('分辨率')]: '<rect x="2.5" y="3" width="11" height="10" rx="2"/><circle cx="6" cy="6.6" r="1"/><path d="m3 11.6 3.2-2.8 2.2 1.8 1.6-1.3 3 2.4"/>',
      [t('格式')]: '<path d="M9 2.5H4.8a1.3 1.3 0 0 0-1.3 1.3v8.4a1.3 1.3 0 0 0 1.3 1.3h6.4a1.3 1.3 0 0 0 1.3-1.3V6z"/><path d="M9 2.5V6h3.5"/>',
      [t('原始大小')]: '<path d="M3 13V8M6.3 13V5M9.7 13V7M13 13V3"/>',
      [t('压缩后')]: '<circle cx="8" cy="8" r="5"/><path d="M8 3a5 5 0 0 1 5 5H8z" fill="currentColor" stroke="none"/>',
      [t('方式')]: '<path d="m8 2.5 5.5 3L8 8.5l-5.5-3z"/><path d="m2.5 8.3 5.5 3 5.5-3"/><path d="m2.5 11 5.5 3 5.5-3"/>',
      'CRC32': '<path d="M3 6h10M3 10h10M6.5 2.5l-1 11M10.5 2.5l-1 11"/>'
    };
    const gridHtml = rows.map((r) => {
      const glyph = PROP_ICONS[r.label];
      const icon = glyph ? `<svg class="meta-icon" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.3" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">${glyph}</svg>` : '';
      return `<span class="meta-footer-label">${escapeHtml(r.label)}</span><span class="meta-footer-value">${icon}<span class="meta-footer-text">${r.valueHtml}</span></span>`;
    }).join('');

    footer.innerHTML = `
      <div class="meta-footer-header">
        <span class="meta-footer-filename" title="${escapeHtml(entry.name || '')}">${escapeHtml(t('属性'))}</span>
        ${lockHtml}
      </div>
      <div class="meta-footer-grid">${gridHtml}</div>
    `;
    footer.classList.remove('hidden');
  }

  function clearPreview() {
    appState.previewReqSeq++;
    dom.previewStage.querySelector('.preview-loading-pill')?.remove();
    dom.lightboxStage?.querySelector('.preview-loading-pill')?.remove();
    if (inlineZoomCtrl) {
      inlineZoomCtrl.destroy();
      inlineZoomCtrl = null;
    }
    releaseMediaElements(dom.previewStage);
    releasePreviewFontFace();
    appState.previewData = null;
    appState.previewImageSize = null;
    renderPreviewMetadataFooter(null);
    dom.previewTitle.textContent = t('快速预览');
    dom.previewSubtitle.textContent = '';
    dom.previewZoomControls.classList.add('hidden');
    document.getElementById('gallery-rotate')?.classList.add('hidden');
    dom.btnPreviewModeToggle.classList.add('hidden');
    dom.btnPreviewCopy.classList.add('hidden');
    dom.btnPreviewLightbox.classList.add('hidden');
    dom.btnPreviewExternal.classList.add('hidden');
    dom.btnPreviewExtract.classList.add('hidden');

    dom.previewStage.innerHTML = `
      <div class="preview-placeholder">
        <svg class="placeholder-icon" viewBox="0 0 48 48" fill="none">
          <rect x="7" y="9" width="34" height="30" rx="6" stroke="currentColor" stroke-width="1.8"/>
          <circle cx="18" cy="19" r="3" stroke="currentColor" stroke-width="1.7"/>
          <path d="M10 33L19 24L26 30L31 25L38 32" stroke="currentColor" stroke-width="1.7" stroke-linecap="round" stroke-linejoin="round"/>
        </svg>
        <p class="placeholder-title">${escapeHtml(t('选中任意文件即可预览'))}</p>
        <p class="placeholder-sub">${escapeHtml(t('按 ↑↓ 切换文件，按空格键快速查看'))}</p>
      </div>
    `;
  }

  async function loadEntryPreview(entryId, force = false, unlock = false) {
    if (!appState.previewVisible && !appState.lightboxOpen && !force && !unlock) {
      if (appState.previewData?.entryId !== entryId || appState.previewGeneration !== appState.archive.listingGeneration) clearPreview();
      return;
    }
    const reqSeq = ++appState.previewReqSeq;
    const listing = detailCache;
    const pending = requestDetails(entryPositions.get(entryId));
    if (pending) {
      await pending;
      if (reqSeq !== appState.previewReqSeq || listing !== detailCache) return;
    }
    const entry = findArchiveEntry(entryId);
    if (!entry) {
      clearPreview();
      return;
    }

    if (entry.isDirectory) {
      dom.previewStage.querySelector('.preview-loading-pill')?.remove();
      if (inlineZoomCtrl) { inlineZoomCtrl.destroy(); inlineZoomCtrl = null; }
      releaseMediaElements(dom.previewStage);
      releasePreviewFontFace();
      appState.previewData = null;
      appState.previewImageSize = null;
      renderPreviewMetadataFooter(entry, null);
      dom.previewTitle.textContent = entry.name;
      dom.previewSubtitle.textContent = entry.kindLabel || t('文件夹');
      dom.previewZoomControls.classList.add('hidden');
    document.getElementById('gallery-rotate')?.classList.add('hidden');
      dom.btnPreviewModeToggle.classList.add('hidden');
      dom.btnPreviewCopy.classList.add('hidden');
      dom.btnPreviewLightbox.classList.add('hidden');
      dom.btnPreviewExternal.classList.add('hidden');
      dom.btnPreviewExtract.classList.remove('hidden');

      dom.previewStage.innerHTML = `
        <div class="preview-card">
          <div class="preview-card-icon">
            <svg width="28" height="28" viewBox="0 0 20 20" fill="none"><path d="M2.5 5.5A1.75 1.75 0 0 1 4.25 3.75H8l1.6 1.75h6.15A1.75 1.75 0 0 1 17.5 7.25v7.5a1.75 1.75 0 0 1-1.75 1.75H4.25A1.75 1.75 0 0 1 2.5 14.75V5.5Z" fill="currentColor" fill-opacity="0.18" stroke="currentColor" stroke-width="1.4" stroke-linejoin="round"/></svg>
          </div>
          <h3 class="preview-card-title">${escapeHtml(entry.name)}</h3>
          <p class="preview-card-desc">${escapeHtml(t('文件夹'))}</p>
          <div class="preview-card-actions">
            <button id="preview-enter-dir" class="btn btn-primary btn-sm" type="button">${escapeHtml(t('进入此文件夹'))}</button>
            <button id="preview-extract-dir" class="btn btn-secondary btn-sm" type="button">${escapeHtml(t('提取到…'))}</button>
          </div>
        </div>
      `;
      dom.previewStage.querySelector('#preview-enter-dir')?.addEventListener('click', () => {
        invokeHost('navigateDirectory', { path: entry.normalizedPath || entry.path }).catch(handleHostError);
      });
      dom.previewStage.querySelector('#preview-extract-dir')?.addEventListener('click', () => {
        invokeHost('extractEntries', { entryIds: [entry.id] }).catch(handleHostError);
      });
      return;
    }

    const generation = appState.archive.listingGeneration;
    appState.previewRawMode = false;
    const hadPreviousPreview = !!appState.previewData;
    const keepResolution = hadPreviousPreview && entry.fileType === 'image' && appState.previewData?.kind === 'image'
      ? appState.previewImageSize
      : null;
    if (!keepResolution) appState.previewImageSize = null;
    renderPreviewMetadataFooter(entry, keepResolution);
    dom.previewTitle.textContent = entry.name;
    dom.previewSubtitle.textContent = [entry.kindLabel, entry.formattedSize].filter(Boolean).join(' · ');
    pauseHiddenPreview();

    // Stale-while-revalidate: keep current preview visible during fast switches;
    // only show a subtle loading indicator if extraction takes > 150ms.
    let slowTimer = null;
    const clearLoadingTimer = () => {
      if (slowTimer) { clearTimeout(slowTimer); slowTimer = null; }
    };
    const clearLoadingOverlays = () => {
      clearLoadingTimer();
      dom.previewStage.querySelector('.preview-loading-pill')?.remove();
      dom.lightboxStage?.querySelector('.preview-loading-pill')?.remove();
    };
    if (!hadPreviousPreview) {
      if (inlineZoomCtrl) { inlineZoomCtrl.destroy(); inlineZoomCtrl = null; }
      releaseMediaElements(dom.previewStage);
      dom.previewStage.innerHTML = `<div class="preview-loading"><div class="spinner"></div><span>${escapeHtml(t('正在加载预览…'))}</span></div>`;
      if (appState.lightboxOpen) {
        if (lightboxZoomCtrl) { lightboxZoomCtrl.destroy(); lightboxZoomCtrl = null; }
        releaseMediaElements(dom.lightboxStage);
        dom.lightboxStage.innerHTML = `<div class="preview-loading" style="color:#fff"><div class="spinner"></div><span>${escapeHtml(t('正在加载预览…'))}</span></div>`;
      }
    } else {
      slowTimer = setTimeout(() => {
        if (reqSeq !== appState.previewReqSeq) return;
        if (!dom.previewStage.querySelector('.preview-loading-pill')) {
          const pill = document.createElement('div');
          pill.className = 'preview-loading-pill';
          pill.innerHTML = `<div class="spinner spinner-sm"></div><span>${escapeHtml(t('正在加载预览…'))}</span>`;
          dom.previewStage.appendChild(pill);
        }
        if (appState.lightboxOpen && dom.lightboxStage && !dom.lightboxStage.querySelector('.preview-loading-pill')) {
          const pill = document.createElement('div');
          pill.className = 'preview-loading-pill dark';
          pill.innerHTML = `<div class="spinner spinner-sm"></div><span>${escapeHtml(t('正在加载预览…'))}</span>`;
          dom.lightboxStage.appendChild(pill);
        }
      }, 150);
    }

    try {
      const data = await invokeHost('loadPreview', { entryId, force, unlock });
      if (reqSeq !== appState.previewReqSeq) {
        clearLoadingTimer();
        return; // stale — do not disturb newer request's loading overlay
      }
      clearLoadingOverlays();
      if (!data) {
        clearPreview();
        return;
      }
      if (inlineZoomCtrl) { inlineZoomCtrl.destroy(); inlineZoomCtrl = null; }
      releaseMediaElements(dom.previewStage);
      appState.previewData = data;
      appState.previewGeneration = generation;
      // A password just became known (encrypted entry previewed): thumbnails that were
      // waiting for it load now, like the macOS filmstrip reloading on a new session password.
      if (data.kind !== 'locked' && entry.isEncrypted && appState.thumbLocked.size > 0) {
        appState.thumbLocked.clear();
        lastThumbRequestSig = '';
        scheduleVisibleThumbnailLoad(true);
      }
      renderPreviewContent(data, dom.previewStage, false);
      if (appState.lightboxOpen) {
        if (lightboxZoomCtrl) { lightboxZoomCtrl.destroy(); lightboxZoomCtrl = null; }
        releaseMediaElements(dom.lightboxStage);
        renderLightboxContent(data);
      }
    } catch (err) {
      if (reqSeq !== appState.previewReqSeq) {
        clearLoadingTimer();
        return;
      }
      clearLoadingOverlays();
      if (inlineZoomCtrl) { inlineZoomCtrl.destroy(); inlineZoomCtrl = null; }
      releaseMediaElements(dom.previewStage);
      if (appState.lightboxOpen) {
        if (lightboxZoomCtrl) { lightboxZoomCtrl.destroy(); lightboxZoomCtrl = null; }
        releaseMediaElements(dom.lightboxStage);
      }
      appState.previewData = null;
      dom.previewZoomControls.classList.add('hidden');
    document.getElementById('gallery-rotate')?.classList.add('hidden');
      dom.btnPreviewModeToggle.classList.add('hidden');
      dom.btnPreviewCopy.classList.add('hidden');
      dom.btnPreviewLightbox.classList.add('hidden');
      dom.btnPreviewExternal.classList.remove('hidden');
      dom.btnPreviewExtract.classList.remove('hidden');

      const errCardHtml = `
        <div class="preview-card">
          <div class="preview-card-icon" style="color:var(--warning);background:var(--warning-bg)">
            <svg width="26" height="26" viewBox="0 0 20 20" fill="none"><rect x="4" y="9" width="12" height="8" rx="2" stroke="currentColor" stroke-width="1.5"/><path d="M6.5 9V6.5a3.5 3.5 0 0 1 7 0V9" stroke="currentColor" stroke-width="1.5"/></svg>
          </div>
          <h3 class="preview-card-title">${escapeHtml(entry.name)}</h3>
          <p class="preview-card-desc">${escapeHtml(err.message || t('无法预览此文件'))}</p>
          <div class="preview-card-actions">
            <button data-act="retry" class="btn btn-primary btn-sm" type="button">${escapeHtml(t('重试'))}</button>
            <button data-act="ext" class="btn btn-secondary btn-sm" type="button">${escapeHtml(t('提取到…'))}</button>
          </div>
        </div>
      `;
      const bindErrCard = (stage) => {
        stage.innerHTML = errCardHtml;
        stage.querySelector('[data-act="retry"]')?.addEventListener('click', () => loadEntryPreview(entryId, force));
        stage.querySelector('[data-act="ext"]')?.addEventListener('click', () => {
          invokeHost('extractEntries', { entryIds: [entryId] }).catch(handleHostError);
        });
      };
      bindErrCard(dom.previewStage);
      if (appState.lightboxOpen) {
        dom.lightboxZoomControls.classList.add('hidden');
        dom.lbModeToggle?.classList.add('hidden');
        bindErrCard(dom.lightboxStage);
      }
    }
  }

  function parseTabularRows(text, isTsv, maxRows = 300, maxCols = 40) {
    const delim = isTsv ? '\t' : ',';
    const rows = [];
    let row = [];
    let field = '';
    let inQuotes = false;
    let totalRows = 0;
    let truncated = false;

    const pushField = () => {
      if (row.length < maxCols) row.push(field);
      field = '';
    };
    const pushRow = () => {
      pushField();
      if (row.some((c) => c.length > 0) || row.length > 1) {
        totalRows++;
        if (rows.length <= maxRows) rows.push(row);
        else truncated = true;
      }
      row = [];
    };

    for (let i = 0; i < text.length; i++) {
      const ch = text[i];
      if (inQuotes) {
        if (ch === '"') {
          if (i + 1 < text.length && text[i + 1] === '"') {
            field += '"';
            i++;
          } else {
            inQuotes = false;
          }
        } else {
          field += ch;
        }
      } else {
        if (ch === '"' && field.length === 0) inQuotes = true;
        else if (ch === delim) pushField();
        else if (ch === '\r') {
          if (i + 1 < text.length && text[i + 1] === '\n') i++;
          pushRow();
        } else if (ch === '\n') pushRow();
        else field += ch;
      }
    }
    if (field.length > 0 || row.length > 0) pushRow();
    return {
      headers: rows[0] || [],
      body: rows.slice(1),
      totalRowCount: Math.max(0, totalRows - 1),
      truncated
    };
  }

  function renderTabularHtml(text, fileName) {
    const isTsv = getFileExtension(fileName) === 'tsv';
    const parsed = parseTabularRows(text || '', isTsv);
    const cols = Math.max(parsed.headers.length, ...parsed.body.map((r) => r.length), 0);
    const headerCells = Array.from({ length: cols }, (_, c) => `<th>${escapeHtml(parsed.headers[c] || '—')}</th>`).join('');
    const bodyRows = parsed.body.map((r, idx) => {
      const cells = Array.from({ length: cols }, (_, c) => `<td>${escapeHtml(r[c] ?? '')}</td>`).join('');
      return `<tr><td class="sheet-row-num">${idx + 1}</td>${cells}</tr>`;
    }).join('');
    return `
      <div class="office-viewer">
        <div class="office-banner">
          <div><span class="office-badge">${isTsv ? 'TSV' : 'CSV'}</span> ${escapeHtml(t('%d 列 · %d 行', cols, parsed.totalRowCount))}${parsed.truncated ? ` · ${escapeHtml(t('（仅展示前 300 行）'))}` : ''}</div>
        </div>
        <div class="sheet-panel">
          <div class="office-table-wrap">
            <table class="office-table spreadsheet-table">
              <thead><tr><th class="sheet-row-num">#</th>${headerCells}</tr></thead>
              <tbody>${bodyRows}</tbody>
            </table>
          </div>
        </div>
      </div>
    `;
  }

  function buildSandboxedHtmlSrcdoc(rawHtml) {
    const csp = '<meta http-equiv="Content-Security-Policy" content="default-src \'none\'; base-uri \'none\'; form-action \'none\'; style-src \'unsafe-inline\'; img-src data:; font-src data:;">';
    const cleaned = String(rawHtml || '')
      .replace(/<script\b[\s\S]*?<\/script>/gi, '')
      .replace(/<link\b[^>]*>/gi, '')
      .replace(/<meta\b[^>]*http-equiv\s*=\s*["']?refresh["']?[^>]*>/gi, '');
    return `<!DOCTYPE html><html><head><meta charset="utf-8">${csp}<style>body{font-family:system-ui,-apple-system,sans-serif;padding:16px;line-height:1.6;}</style></head><body>${cleaned}</body></html>`;
  }

  let fontPreviewCounter = 0;
  let activePreviewFontFace = null;
  let activePreviewFontUrl = '';
  let activePreviewFontFamily = '';
  function releasePreviewFontFace() {
    fontPreviewCounter++;
    if (activePreviewFontFace) {
      try { document.fonts.delete(activePreviewFontFace); } catch {}
      activePreviewFontFace = null;
    }
    activePreviewFontUrl = '';
    activePreviewFontFamily = '';
  }
  function renderFontStage(targetStage, data) {
    const sampleDefault = t('The quick brown fox jumps over the lazy dog. 0123456789\n敏捷的棕色狐狸跳过懒狗 · 素纸墨线包裹');
    const fontUrl = String(data.url || '');
    let family = activePreviewFontFamily;
    if (fontUrl !== activePreviewFontUrl || !family) {
      releasePreviewFontFace();
      family = `ParcelZipPreviewFont_${++fontPreviewCounter}`;
      activePreviewFontUrl = fontUrl;
      activePreviewFontFamily = family;
      if (fontUrl.startsWith('https://parcelzip.preview/') && typeof FontFace === 'function') {
        try {
          const ff = new FontFace(family, `url("${fontUrl.replace(/["\\]/g, '')}")`);
          const currentCount = fontPreviewCounter;
          ff.load().then((loaded) => {
            if (currentCount !== fontPreviewCounter) return;
            if (activePreviewFontFace) {
              try { document.fonts.delete(activePreviewFontFace); } catch {}
            }
            activePreviewFontFace = loaded;
            document.fonts.add(loaded);
          }).catch(() => {});
        } catch { }
      }
    }
    targetStage.innerHTML = `
      <div class="font-viewer">
        <div>
          <div class="preview-card-title" style="margin-bottom:4px">${escapeHtml(data.name || '')}</div>
          <div class="form-hint">${escapeHtml([data.kindLabel, data.sizeText].filter(Boolean).join(' · '))}</div>
        </div>
        <input class="form-input font-sample-input" type="text" value="${escapeHtml(sampleDefault.replace(/\n/g, ' · '))}" placeholder="${escapeHtml(t('输入自定义预览文字…'))}" />
        <div class="font-specimens">
          ${[14, 20, 28, 40].map((px) => `
            <div class="font-specimen-card">
              <div class="font-specimen-size">${px} px</div>
              <div class="font-specimen-text" style="font-family:'${family}',sans-serif;font-size:${px}px">${escapeHtml(sampleDefault).replace(/\n/g, '<br/>')}</div>
            </div>
          `).join('')}
          <div class="font-specimen-card">
            <div class="font-specimen-size">${escapeHtml(t('字符集'))}</div>
            <div class="font-specimen-text" style="font-family:'${family}',sans-serif;font-size:17px">ABCDEFGHIJKLMNOPQRSTUVWXYZ<br/>abcdefghijklmnopqrstuvwxyz<br/>0123456789 !@#$%^&amp;*()_+-=[]{}|;:'&quot;,.&lt;&gt;?/</div>
          </div>
        </div>
      </div>
    `;
    const input = targetStage.querySelector('.font-sample-input');
    input?.addEventListener('input', () => {
      const val = input.value || sampleDefault;
      targetStage.querySelectorAll('.font-specimens .font-specimen-card:not(:last-child) .font-specimen-text').forEach((el) => {
        el.textContent = val;
      });
    });
  }

  function renderPreviewContent(data, targetStage, isLightbox) {
    if (!isLightbox) {
      if (inlineZoomCtrl) { inlineZoomCtrl.destroy(); inlineZoomCtrl = null; }
    } else {
      if (lightboxZoomCtrl) { lightboxZoomCtrl.destroy(); lightboxZoomCtrl = null; }
    }
    releaseMediaElements(targetStage);

    const kind = data.kind || 'binary';
    if (!isLightbox && kind !== 'font') {
      releasePreviewFontFace();
    }
    const metaParts = [];
    if (data.width && data.height) metaParts.push(`${data.width} × ${data.height}`);
    if (data.formatSummary) metaParts.push(data.formatSummary);
    if (data.sizeText) metaParts.push(data.sizeText);
    if (data.kindLabel) metaParts.push(data.kindLabel);
    if (data.encoding) metaParts.push(data.encoding);

    const hasToggle = kind === 'markdown' || kind === 'subtitle' || kind === 'tabular' || kind === 'html' || (kind === 'office' && !!data.hasRawSource) || (kind === 'binary' && !!data.hexText);
    const toggleLabel = kind === 'binary'
      ? (appState.previewRawMode ? t('返回快速预览') : t('十六进制查看'))
      : (appState.previewRawMode ? t('切换为渲染视图') : t('切换为源码视图'));

    if (!isLightbox) {
      dom.previewTitle.textContent = data.name || '';
      dom.previewSubtitle.textContent = metaParts.join(' · ');

      dom.previewZoomControls.classList.toggle('hidden', kind !== 'image');
      document.getElementById('gallery-rotate')?.classList.toggle('hidden', kind !== 'image');
      dom.btnPreviewModeToggle.classList.toggle('hidden', !hasToggle);
      if (hasToggle) {
        // Icon like the macOS inspector: </> shows the source, the page glyph returns to the rendered view.
        dom.btnPreviewModeToggle.innerHTML = appState.previewRawMode
          ? '<svg class="icon-xs" viewBox="0 0 16 16" fill="none" aria-hidden="true"><path d="M4.5 2.5h4.6l2.9 2.9v7.1a1 1 0 0 1-1 1H4.5a1 1 0 0 1-1-1v-9a1 1 0 0 1 1-1Z" stroke="currentColor" stroke-width="1.35" stroke-linejoin="round"/><path d="M5.8 8.2h4.4M5.8 10.7h3" stroke="currentColor" stroke-width="1.3" stroke-linecap="round"/></svg>'
          : '<svg class="icon-xs" viewBox="0 0 16 16" fill="none" aria-hidden="true"><path d="m5.5 4.5-3.5 3.5 3.5 3.5M10.5 4.5 14 8l-3.5 3.5M9.2 3 6.8 13" stroke="currentColor" stroke-width="1.4" stroke-linecap="round" stroke-linejoin="round"/></svg>';
        dom.btnPreviewModeToggle.setAttribute('aria-label', toggleLabel);
        dom.btnPreviewModeToggle.title = toggleLabel;
      }
      const isTextBased = kind === 'text' || kind === 'markdown' || kind === 'subtitle' || kind === 'tabular' || kind === 'html' || kind === 'office' || (kind === 'binary' && !!data.hexText);
      dom.btnPreviewCopy.classList.toggle('hidden', !isTextBased);
      dom.btnPreviewLightbox.classList.toggle('hidden', kind === 'archive' || kind === 'tooLarge' || kind === 'locked');
      dom.btnPreviewExternal.classList.remove('hidden');
      dom.btnPreviewExtract.classList.remove('hidden');

      const currentEntry = findArchiveEntry(data.entryId);
      if (currentEntry && appState.primarySelectedId === data.entryId) {
        const res = (data.width && data.height) ? { width: data.width, height: data.height } : appState.previewImageSize;
        renderPreviewMetadataFooter(currentEntry, res, data.cameraModel || null);
      }
    } else {
      dom.lightboxMeta.textContent = metaParts.join(' · ');
      dom.lightboxZoomControls.classList.toggle('hidden', kind !== 'image');
      if (dom.lbModeToggle) {
        dom.lbModeToggle.classList.toggle('hidden', !hasToggle);
        if (hasToggle) {
          const lbVariants = kind === 'binary' ? [t('卡片'), 'HEX'] : [t('渲染'), t('源码')];
          setStableLabel(dom.lbModeToggle, kind === 'binary'
            ? (appState.previewRawMode ? t('卡片') : 'HEX')
            : (appState.previewRawMode ? t('渲染') : t('源码')), lbVariants);
        }
      }
    }

    if (kind === 'locked') {
      // macOS "加密文件预览" card: the password dialog opens only when the user asks for it.
      targetStage.innerHTML = `
        <div class="preview-card preview-locked">
          <div class="preview-lock-badge" aria-hidden="true">
            <svg width="24" height="24" viewBox="0 0 24 24" fill="currentColor"><path d="M7 10V7.5a5 5 0 0 1 10 0V10h.5A2.5 2.5 0 0 1 20 12.5v7A2.5 2.5 0 0 1 17.5 22h-11A2.5 2.5 0 0 1 4 19.5v-7A2.5 2.5 0 0 1 6.5 10H7Zm2 0h6V7.5a3 3 0 0 0-6 0V10Z"/></svg>
          </div>
          <h3 class="preview-card-title">${escapeHtml(t('加密文件预览'))}</h3>
          <p class="preview-card-desc">${escapeHtml(t('输入密码后即可在包内直接上下翻图、预览文本或视频。'))}</p>
          <div class="preview-card-actions">
            <button class="btn btn-primary" data-act="unlock" type="button">${escapeHtml(t('输入密码解锁预览'))}</button>
          </div>
        </div>
      `;
      targetStage.querySelector('[data-act="unlock"]')?.addEventListener('click', () => {
        loadEntryPreview(data.entryId, false, true);
      });
      return;
    }

    if (kind === 'tooLarge') {
      targetStage.innerHTML = `
        <div class="preview-card">
          <div class="preview-card-icon" style="color:var(--accent);background:var(--accent-tint)">
            <svg width="26" height="26" viewBox="0 0 20 20" fill="none"><path d="M5.75 2.75h5.75L15.5 6.75V16A1.25 1.25 0 0 1 14.25 17.25H5.75A1.25 1.25 0 0 1 4.5 16V4A1.25 1.25 0 0 1 5.75 2.75Z" stroke="currentColor" stroke-width="1.4" stroke-linejoin="round"/></svg>
          </div>
          <h3 class="preview-card-title">${escapeHtml(data.name || '')}</h3>
          <p class="preview-card-desc">${escapeHtml(t('文件体积为 %@，为避免占用临时空间与等待，默认不自动提取预览。', data.sizeText || ''))}</p>
          <p class="preview-card-desc" style="color:${data.diskSufficient === false ? 'var(--danger)' : 'var(--text-secondary)'}">${escapeHtml(t('临时盘可用：%@', data.availableText || ''))}</p>
          <div class="preview-card-actions" style="flex-wrap:wrap;justify-content:center">
            ${data.canDrillIn ? `<button class="btn btn-primary btn-sm" data-act="drill" type="button" ${data.diskSufficient === false ? 'disabled' : ''}>${escapeHtml(t('打开内层压缩包'))}</button>` : ''}
            <button class="btn ${data.canDrillIn ? 'btn-secondary' : 'btn-primary'} btn-sm" data-act="force" type="button" ${data.diskSufficient === false ? 'disabled' : ''}>${escapeHtml(t('提取并预览'))}</button>
            <button class="btn btn-secondary btn-sm" data-act="extract" type="button">${escapeHtml(t('提取到…'))}</button>
          </div>
        </div>
      `;
      targetStage.querySelector('[data-act="drill"]')?.addEventListener('click', () => {
        if (isLightbox) closeLightbox();
        drillIntoEntry(data.entryId);
      });
      targetStage.querySelector('[data-act="force"]')?.addEventListener('click', () => {
        loadEntryPreview(data.entryId, true);
      });
      targetStage.querySelector('[data-act="extract"]')?.addEventListener('click', () => {
        invokeHost('extractEntries', { entryIds: [data.entryId] }).catch(handleHostError);
      });
      return;
    }

    if (kind === 'image' && data.url) {
      const vp = document.createElement('div');
      vp.className = 'image-viewport';
      const img = document.createElement('img');
      img.className = 'preview-img';
      img.alt = data.name || '';
      img.src = data.url;
      img.addEventListener('load', () => {
        if (appState.previewData?.entryId !== data.entryId || !img.isConnected) return;
        const w = data.width || img.naturalWidth;
        const h = data.height || img.naturalHeight;
        if (w && h) {
          const dimText = `${w} × ${h}`;
          const updated = [data.isRaw ? 'RAW' : null, dimText, data.sizeText, data.kindLabel].filter(Boolean).join(' · ');
          if (!isLightbox) {
            dom.previewSubtitle.textContent = updated;
            appState.previewImageSize = { width: w, height: h };
            const currentEntry = findArchiveEntry(data.entryId);
            if (currentEntry && appState.primarySelectedId === data.entryId) {
              renderPreviewMetadataFooter(currentEntry, appState.previewImageSize, data.cameraModel || null);
            }
          } else {
            dom.lightboxMeta.textContent = updated;
          }
        }
      });
      img.addEventListener('error', () => {
        if (appState.previewData?.entryId !== data.entryId || !img.isConnected) return;
        if (!isLightbox) {
          if (inlineZoomCtrl) { inlineZoomCtrl.destroy(); inlineZoomCtrl = null; }
          dom.previewZoomControls.classList.add('hidden');
    document.getElementById('gallery-rotate')?.classList.add('hidden');
        } else {
          if (lightboxZoomCtrl) { lightboxZoomCtrl.destroy(); lightboxZoomCtrl = null; }
          dom.lightboxZoomControls.classList.add('hidden');
        }
        targetStage.innerHTML = `
          <div class="preview-card">
            <div class="preview-card-icon">
              <svg width="26" height="26" viewBox="0 0 20 20" fill="none"><rect x="3" y="4" width="14" height="12" rx="2" stroke="currentColor" stroke-width="1.4"/><circle cx="7.5" cy="8.5" r="1.4" fill="currentColor"/><path d="M4 14l3.5-3.5 3 2.5 2.5-2 3 3" stroke="currentColor" stroke-width="1.4" stroke-linecap="round" stroke-linejoin="round"/></svg>
            </div>
            <h3 class="preview-card-title">${escapeHtml(data.name || '')}</h3>
            <p class="preview-card-desc">${escapeHtml(t('无法预览此文件'))}</p>
            <div class="preview-card-actions">
              <button class="btn btn-primary btn-sm" data-act="external" type="button">${escapeHtml(t('使用外部应用打开'))}</button>
              <button class="btn btn-secondary btn-sm" data-act="extract" type="button">${escapeHtml(t('提取到…'))}</button>
            </div>
          </div>
        `;
        targetStage.querySelector('[data-act="external"]')?.addEventListener('click', () => {
          invokeHost('openExternal', { entryId: data.entryId }).catch(handleHostError);
        });
        targetStage.querySelector('[data-act="extract"]')?.addEventListener('click', () => {
          invokeHost('extractEntries', { entryIds: [data.entryId] }).catch(handleHostError);
        });
      });
      vp.appendChild(img);
      // Crossfade: the image currently on screen stays put until the next one
      // has decoded, then the two dissolve into each other (no blank frame).
      const stageChildren = [...targetStage.children].reverse();
      const visiblePrev = reducedMotionQuery.matches ? null : stageChildren.find((c) =>
        c.classList.contains('image-viewport') && (!c.classList.contains('is-incoming') || c.classList.contains('is-ready')));
      stageChildren.forEach((c) => { if (c !== visiblePrev) c.remove(); });
      targetStage.appendChild(vp);
      if (visiblePrev) {
        visiblePrev.classList.remove('is-incoming', 'is-ready');
        visiblePrev.classList.add('is-outgoing');
        vp.classList.add('is-incoming');
        const reveal = () => {
          if (!vp.isConnected) return;
          vp.classList.add('is-ready');
          visiblePrev.classList.add('is-gone');
          setTimeout(() => visiblePrev.remove(), 260);
        };
        (typeof img.decode === 'function' ? img.decode() : Promise.resolve()).then(reveal, reveal);
      }

      const ctrl = new ImageZoomController(vp, img, isLightbox ? dom.lbZoomReset : dom.btnZoomReset);
      if (isLightbox) lightboxZoomCtrl = ctrl;
      else inlineZoomCtrl = ctrl;
      return;
    }

    if (kind === 'video' && data.url) {
      targetStage.innerHTML = `<video class="preview-video" controls playsinline preload="metadata" src="${escapeHtml(data.url)}"></video>`;
      const vid = targetStage.querySelector('video');
      vid?.addEventListener('error', () => {
        if (appState.previewData?.entryId !== data.entryId || !vid.isConnected) return;
        targetStage.innerHTML = `
          <div class="preview-card">
            <h3 class="preview-card-title">${escapeHtml(data.name || '')}</h3>
            <p class="preview-card-desc">${escapeHtml(t('系统内置播放器暂不支持此媒体格式或编码，请使用默认应用打开。'))}</p>
            <div class="preview-card-actions">
              ${data.canDrillIn ? `<button class="btn btn-primary btn-sm" data-act="drill" type="button">${escapeHtml(t('打开内层压缩包'))}</button>` : ''}
              <button class="btn ${data.canDrillIn ? 'btn-secondary' : 'btn-primary'} btn-sm" data-act="external" type="button">${escapeHtml(t('使用外部应用打开'))}</button>
              <button class="btn btn-secondary btn-sm" data-act="extract" type="button">${escapeHtml(t('提取到…'))}</button>
            </div>
          </div>
        `;
        targetStage.querySelector('[data-act="drill"]')?.addEventListener('click', () => {
          if (isLightbox) closeLightbox();
          drillIntoEntry(data.entryId);
        });
        targetStage.querySelector('[data-act="external"]')?.addEventListener('click', () => {
          invokeHost('openExternal', { entryId: data.entryId }).catch(handleHostError);
        });
        targetStage.querySelector('[data-act="extract"]')?.addEventListener('click', () => {
          invokeHost('extractEntries', { entryIds: [data.entryId] }).catch(handleHostError);
        });
      });
      return;
    }

    if (kind === 'audio' && data.url) {
      targetStage.innerHTML = `
        <div class="audio-card">
          <div class="audio-art">
            <svg width="30" height="30" viewBox="0 0 24 24" fill="none">
              <path d="M9 17.5V6.5L19 4.5V15.5" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round"/>
              <circle cx="6.5" cy="17.5" r="2.5" stroke="currentColor" stroke-width="1.8"/>
              <circle cx="16.5" cy="15.5" r="2.5" stroke="currentColor" stroke-width="1.8"/>
            </svg>
          </div>
          <div class="preview-card-title">${escapeHtml(data.name || '')}</div>
          <div class="preview-card-desc">${escapeHtml(data.sizeText || '')}</div>
          <audio controls preload="metadata" src="${escapeHtml(data.url)}"></audio>
        </div>
      `;
      const aud = targetStage.querySelector('audio');
      aud?.addEventListener('error', () => {
        if (appState.previewData?.entryId !== data.entryId || !aud.isConnected) return;
        targetStage.innerHTML = `
          <div class="preview-card">
            <h3 class="preview-card-title">${escapeHtml(data.name || '')}</h3>
            <p class="preview-card-desc">${escapeHtml(t('系统内置播放器暂不支持此媒体格式或编码，请使用默认应用打开。'))}</p>
            <div class="preview-card-actions">
              <button class="btn btn-primary btn-sm" data-act="external" type="button">${escapeHtml(t('使用外部应用打开'))}</button>
              <button class="btn btn-secondary btn-sm" data-act="extract" type="button">${escapeHtml(t('提取到…'))}</button>
            </div>
          </div>
        `;
        targetStage.querySelector('[data-act="external"]')?.addEventListener('click', () => {
          invokeHost('openExternal', { entryId: data.entryId }).catch(handleHostError);
        });
        targetStage.querySelector('[data-act="extract"]')?.addEventListener('click', () => {
          invokeHost('extractEntries', { entryIds: [data.entryId] }).catch(handleHostError);
        });
      });
      return;
    }

    if (kind === 'pdf' && data.url) {
      const pdfUrl = data.url.includes('#') ? data.url : `${data.url}#toolbar=1`;
      targetStage.innerHTML = `<iframe class="preview-pdf" src="${escapeHtml(pdfUrl)}" title="${escapeHtml(data.name || 'PDF')}"></iframe>`;
      return;
    }

    if (kind === 'font' && data.url) {
      renderFontStage(targetStage, data);
      return;
    }

    if (kind === 'office') {
      if (appState.previewRawMode && data.hasRawSource && data.text) {
        targetStage.innerHTML = renderCodeTableHtml(data.text, data.name);
        return;
      }
      targetStage.innerHTML = `
        <div class="office-viewer" data-entry-id="${escapeHtml(data.entryId || '')}">
          <div class="office-banner">
            <div><span class="office-badge">${escapeHtml(data.formatSummary || data.kindLabel || 'DOC')}</span></div>
            <div>${escapeHtml(data.sizeText || '')}</div>
          </div>
          <div class="office-scroll">${data.html || ''}</div>
        </div>
      `;
      const sheetsRoot = targetStage.querySelector('.office-sheets');
      if (sheetsRoot) {
        const isLazy = !!data.lazySheets || sheetsRoot.dataset.lazySheets === '1';
        if (typeof data._activeSheetIdx !== 'string') data._activeSheetIdx = '0';
        if (isLazy) {
          if (!data._loadedSheets) {
            const firstPanel = sheetsRoot.querySelector('.sheet-panel[data-sheet-panel="0"]');
            data._loadedSheets = {
              '0': {
                html: firstPanel ? firstPanel.innerHTML : '',
                text: typeof data.text === 'string' ? data.text : ''
              }
            };
          }
          if (!data._pendingSheets) data._pendingSheets = {};
          if (!data._failedSheets) data._failedSheets = {};
        }

        const getMatchingStages = () => {
          return [dom.previewStage, dom.lightboxStage].filter((st) => {
            if (!st) return false;
            const viewer = st.querySelector('.office-viewer');
            return !!viewer && viewer.dataset.entryId === (data.entryId || '');
          });
        };

        const applySheetView = (stage, idxStr) => {
          stage.querySelectorAll('.sheet-tab').forEach((b) => {
            const bIdx = b.dataset.sheetIdx;
            b.classList.toggle('active', bIdx === idxStr);
            if (isLazy && data._loadedSheets[bIdx]) {
              b.dataset.sheetLoaded = '1';
            }
          });
          stage.querySelectorAll('.sheet-panel').forEach((p) => {
            const pIdx = p.dataset.sheetPanel;
            const isActive = pIdx === idxStr;
            p.classList.toggle('hidden', !isActive);
            if (!isLazy || !isActive) return;
            const cached = data._loadedSheets[pIdx];
            if (cached) {
              if (p.dataset.sheetLoaded !== '1') {
                p.innerHTML = cached.html;
                p.dataset.sheetLoaded = '1';
              }
            } else if (data._pendingSheets[pIdx]) {
              if (!p.querySelector('.preview-loading')) {
                p.innerHTML = `<div class="preview-loading" style="padding:32px 16px"><div class="spinner spinner-sm"></div><span>${escapeHtml(t('正在加载预览…'))}</span></div>`;
              }
            } else if (data._failedSheets[pIdx]) {
              p.innerHTML = `<div class="office-muted" style="padding:16px;display:flex;align-items:center;gap:10px"><span>${escapeHtml(data._failedSheets[pIdx])}</span><button type="button" class="btn btn-secondary btn-sm" data-sheet-retry="${escapeHtml(pIdx)}">${escapeHtml(t('重试'))}</button></div>`;
              p.querySelector('[data-sheet-retry]')?.addEventListener('click', () => {
                delete data._failedSheets[pIdx];
                activateSheet(pIdx, true);
              });
            }
          });
        };

        const ensureSheetLoaded = (idxStr) => {
          if (!isLazy || data._loadedSheets[idxStr] || data._pendingSheets[idxStr]) return;
          const sheetIndex = parseInt(idxStr, 10);
          if (!Number.isInteger(sheetIndex) || sheetIndex < 0) return;

          delete data._failedSheets[idxStr];
          const req = invokeHost('loadOfficeSheet', { entryId: data.entryId, sheetIndex })
            .then((res) => {
              delete data._pendingSheets[idxStr];
              if (appState.previewData !== data) return;
              if (!res || typeof res.html !== 'string') {
                data._failedSheets[idxStr] = t('无法预览此文件');
              } else {
                data._loadedSheets[idxStr] = {
                  html: res.html,
                  text: typeof res.text === 'string' ? res.text : ''
                };
                if (data._activeSheetIdx === idxStr) {
                  data.text = data._loadedSheets[idxStr].text;
                }
              }
              getMatchingStages().forEach((st) => applySheetView(st, data._activeSheetIdx));
            })
            .catch((err) => {
              delete data._pendingSheets[idxStr];
              if (appState.previewData !== data) return;
              data._failedSheets[idxStr] = (err && err.message) ? err.message : t('无法预览此文件');
              getMatchingStages().forEach((st) => applySheetView(st, data._activeSheetIdx));
            });

          data._pendingSheets[idxStr] = req;
        };

        const activateSheet = (idxStr, forceReload = false) => {
          data._activeSheetIdx = idxStr;
          if (isLazy) {
            if (data._loadedSheets[idxStr]) {
              data.text = data._loadedSheets[idxStr].text;
            } else if (forceReload || !data._failedSheets[idxStr]) {
              ensureSheetLoaded(idxStr);
            }
          }
          getMatchingStages().forEach((st) => applySheetView(st, idxStr));
        };

        // Sync initial view (preserves active tab & loaded sheets across preview pane / lightbox)
        applySheetView(targetStage, data._activeSheetIdx);
        if (isLazy && !data._loadedSheets[data._activeSheetIdx] && !data._pendingSheets[data._activeSheetIdx] && !data._failedSheets[data._activeSheetIdx]) {
          ensureSheetLoaded(data._activeSheetIdx);
          applySheetView(targetStage, data._activeSheetIdx);
        }

        // Interactive multi-sheet switching for XLSX / ODS
        targetStage.querySelectorAll('.sheet-tab').forEach((tab) => {
          tab.addEventListener('click', () => {
            const idx = tab.dataset.sheetIdx;
            if (idx === undefined) return;
            activateSheet(idx, false);
          });
        });
      }
      return;
    }

    if (kind === 'tabular') {
      targetStage.innerHTML = appState.previewRawMode
        ? renderCodeTableHtml(data.text || '', data.name || '')
        : renderTabularHtml(data.text || '', data.name || '');
      return;
    }

    if (kind === 'html') {
      if (appState.previewRawMode) {
        targetStage.innerHTML = renderCodeTableHtml(data.text || '', data.name || '');
      } else {
        const frame = document.createElement('iframe');
        frame.className = 'preview-html-frame';
        frame.setAttribute('sandbox', '');
        frame.title = data.name || 'HTML';
        frame.srcdoc = buildSandboxedHtmlSrcdoc(data.text || '');
        targetStage.innerHTML = '';
        targetStage.appendChild(frame);
      }
      return;
    }

    if (kind === 'markdown') {
      targetStage.innerHTML = appState.previewRawMode
        ? renderCodeTableHtml(data.text || '', data.name || '')
        : renderMarkdownSafeHtml(data.text || '');
      return;
    }

    if (kind === 'subtitle') {
      targetStage.innerHTML = appState.previewRawMode
        ? renderCodeTableHtml(data.text || '', data.name || '')
        : renderSubtitleRichHtml(data.text || '', data.name || '');
      return;
    }

    if (kind === 'text') {
      targetStage.innerHTML = renderCodeTableHtml(data.text || '', data.name || '');
      return;
    }

    if (kind === 'archive') {
      targetStage.innerHTML = `
        <div class="preview-card">
          <div class="preview-card-icon" style="color:var(--warning);background:var(--warning-bg)">
            <svg width="28" height="28" viewBox="0 0 20 20" fill="none"><rect x="3" y="3.5" width="14" height="13" rx="2.6" stroke="currentColor" stroke-width="1.45"/><path d="M10 3.5V10.5" stroke="currentColor" stroke-width="1.45" stroke-dasharray="1.8 1.8"/><rect x="8.1" y="9.8" width="3.8" height="3.2" rx="0.9" fill="currentColor"/></svg>
          </div>
          <h3 class="preview-card-title">${escapeHtml(data.name || '')}</h3>
          <p class="preview-card-desc">${escapeHtml([data.kindLabel, data.sizeText].filter(Boolean).join(' · '))}</p>
          <p class="preview-card-desc">${escapeHtml(t('可以打开内层压缩包浏览，或将所有层级逐层解压到原目录。'))}</p>
          <div class="preview-card-actions">
            <button class="btn btn-primary btn-sm" data-act="drill" type="button">${escapeHtml(t('打开内层压缩包'))}</button>
            <button class="btn btn-secondary btn-sm" data-act="extract" type="button">${escapeHtml(t('提取到…'))}</button>
          </div>
        </div>
      `;
      targetStage.querySelector('[data-act="drill"]')?.addEventListener('click', () => {
        if (isLightbox) closeLightbox();
        drillIntoEntry(data.entryId);
      });
      targetStage.querySelector('[data-act="extract"]')?.addEventListener('click', () => {
        invokeHost('extractEntries', { entryIds: [data.entryId] }).catch(handleHostError);
      });
      return;
    }

    // Binary / Unsupported (with toggleable Hex Inspector)
    if (appState.previewRawMode && data.hexText) {
      targetStage.innerHTML = `
        <div class="hex-viewer">
          <div class="office-banner">
            <div><span class="office-badge">HEX</span> ${escapeHtml(data.signatureLabel || 'Binary')}</div>
            <div>${escapeHtml(formatBytes(data.inspectedBytes || 0))} / ${escapeHtml(data.sizeText || '')}</div>
          </div>
          <pre class="hex-pre">${escapeHtml(data.hexText)}</pre>
        </div>
      `;
      return;
    }

    targetStage.innerHTML = `
      <div class="preview-card">
        <div class="preview-card-icon">
          <svg width="26" height="26" viewBox="0 0 20 20" fill="none"><path d="M5.75 2.75h5.75L15.5 6.75V16A1.25 1.25 0 0 1 14.25 17.25H5.75A1.25 1.25 0 0 1 4.5 16V4A1.25 1.25 0 0 1 5.75 2.75Z" stroke="currentColor" stroke-width="1.4" stroke-linejoin="round"/></svg>
        </div>
        <h3 class="preview-card-title">${escapeHtml(data.name || '')}</h3>
        <p class="preview-card-desc">${escapeHtml([data.signatureLabel, data.kindLabel, data.sizeText].filter(Boolean).join(' · '))}</p>
        <div class="preview-card-actions" style="flex-wrap:wrap;justify-content:center">
          ${data.canDrillIn ? `<button class="btn btn-primary btn-sm" data-act="drill" type="button">${escapeHtml(t('打开内层压缩包'))}</button>` : ''}
          ${data.hexText ? `<button class="btn btn-secondary btn-sm" data-act="hex" type="button">${escapeHtml(t('十六进制查看'))}</button>` : ''}
          <button class="btn ${data.canDrillIn ? 'btn-secondary' : 'btn-primary'} btn-sm" data-act="external" type="button">${escapeHtml(t('使用外部应用打开'))}</button>
          <button class="btn btn-secondary btn-sm" data-act="extract" type="button">${escapeHtml(t('提取到…'))}</button>
        </div>
      </div>
    `;
    targetStage.querySelector('[data-act="drill"]')?.addEventListener('click', () => {
      if (isLightbox) closeLightbox();
      drillIntoEntry(data.entryId);
    });
    targetStage.querySelector('[data-act="hex"]')?.addEventListener('click', () => {
      appState.previewRawMode = true;
      renderPreviewContent(data, dom.previewStage, false);
      if (appState.lightboxOpen) renderLightboxContent(data);
    });
    targetStage.querySelector('[data-act="external"]')?.addEventListener('click', () => {
      invokeHost('openExternal', { entryId: data.entryId }).catch(handleHostError);
    });
    targetStage.querySelector('[data-act="extract"]')?.addEventListener('click', () => {
      invokeHost('extractEntries', { entryIds: [data.entryId] }).catch(handleHostError);
    });
  }

  // =========================================================================
  // 12. Bottom Image Filmstrip (Virtualized + Visible-Range Thumbnail Loader)
  // =========================================================================
  // Tile metrics match the macOS filmstrip (50pt tiles, 6pt spacing, 10pt side padding).
  const FILMSTRIP_THUMB_SIZE = 50;
  const FILMSTRIP_THUMB_GAP = 6;
  const FILMSTRIP_PAD = 10;
  const FILMSTRIP_THUMB_STRIDE = FILMSTRIP_THUMB_SIZE + FILMSTRIP_THUMB_GAP;
  const FILMSTRIP_DOM_OVERSCAN = 8;
  const FILMSTRIP_LOAD_OVERSCAN = 6;
  const FILMSTRIP_THUMB_BATCH_SIZE = 8;
  const FILMSTRIP_THUMB_MAX_PX = 160;

  let filmstripModel = {
    entriesRef: null,
    dirKey: '',
    images: [],
    positions: new Map()
  };
  const mainFilmstripState = { first: -1, end: -1, imagesRef: null, rafId: 0 };
  const lightboxFilmstripState = { first: -1, end: -1, imagesRef: null, rafId: 0 };
  let thumbLoadTimer = null;
  let lastThumbRequestSig = '';
  let thumbRequestInFlight = false;

  // Settings → General / preview "…" menu: 'all' (default: every file, with content snapshots and format
  // badges) or 'images'.
  const filmstripShowsAllFiles = () => appState.settings.filmstripContent !== 'images';

  function syncFilmstripModel() {
    const entries = appState.archive.entries || [];
    const allFiles = filmstripShowsAllFiles();
    if (filmstripModel.entriesRef === entries && filmstripModel.dirKey === lastDirKey && filmstripModel.allFiles === allFiles) {
      return filmstripModel;
    }
    const dirChanged = filmstripModel.dirKey !== lastDirKey;
    const images = [];
    const positions = new Map();
    for (let i = 0; i < entries.length; i++) {
      const e = entries[i];
      if (!e.isDirectory && (allFiles || e.fileType === 'image')) {
        positions.set(e.id, images.length);
        images.push(e);
      }
    }
    filmstripModel = { entriesRef: entries, dirKey: lastDirKey, allFiles, images, positions };
    mainFilmstripState.first = -1;
    mainFilmstripState.end = -1;
    mainFilmstripState.imagesRef = null;
    lightboxFilmstripState.first = -1;
    lightboxFilmstripState.end = -1;
    lightboxFilmstripState.imagesRef = null;
    if (dirChanged) {
      if (dom.filmstripTrack) dom.filmstripTrack.scrollLeft = 0;
      if (dom.lightboxFilmstripTrack) dom.lightboxFilmstripTrack.scrollLeft = 0;
      lastThumbRequestSig = '';
    }
    return filmstripModel;
  }

  function computeFilmstripWindow(track, count) {
    if (count <= 0) {
      return { visibleFirst: 0, visibleEnd: 0, renderFirst: 0, renderEnd: 0 };
    }
    const viewWidth = Math.max(track?.clientWidth || 0, FILMSTRIP_THUMB_STRIDE * 4);
    const totalWidth = Math.max(0, count * FILMSTRIP_THUMB_STRIDE - FILMSTRIP_THUMB_GAP) + FILMSTRIP_PAD * 2;
    const maxScroll = Math.max(0, totalWidth - viewWidth);
    const scrollLeft = Math.max(0, Math.min(track?.scrollLeft || 0, maxScroll));
    const visibleFirst = Math.max(0, Math.floor((scrollLeft - FILMSTRIP_PAD) / FILMSTRIP_THUMB_STRIDE));
    const visibleCount = Math.max(1, Math.ceil(viewWidth / FILMSTRIP_THUMB_STRIDE) + 1);
    const visibleEnd = Math.min(count, visibleFirst + visibleCount);
    const renderFirst = Math.max(0, visibleFirst - FILMSTRIP_DOM_OVERSCAN);
    const renderEnd = Math.min(count, visibleEnd + FILMSTRIP_DOM_OVERSCAN);
    return { visibleFirst, visibleEnd, renderFirst, renderEnd };
  }

  function createFilmstripSpacer(widthPx) {
    const spacer = document.createElement('div');
    spacer.setAttribute('aria-hidden', 'true');
    spacer.style.width = `${widthPx}px`;
    spacer.style.height = '1px';
    spacer.style.flex = '0 0 auto';
    spacer.style.pointerEvents = 'none';
    return spacer;
  }

  const FILMSTRIP_TEXT_TYPES = new Set(['text', 'markdown', 'subtitle', 'tabular', 'html']);

  /**
   * Tile content: an image URL, a `{ snippet }` text snapshot (first lines, coloured like the
   * preview), or nothing yet. In "All files" mode every tile also carries its format badge; the
   * layout and badge colours come from shared/vendor/highlight/parcel-highlight.js, like macOS.
   */
  function fillFilmstripTile(btn, entry, content) {
    const allFiles = filmstripShowsAllFiles();
    const P = window.ParcelHighlight;
    const children = [];
    const duration = content?.duration;
    if (duration) content = content.url;
    const isSnippet = !!(content && typeof content === 'object' && typeof content.snippet === 'string');
    btn.classList.toggle('film-thumb-text', isSnippet);
    if (isSnippet) {
      const snap = document.createElement('span');
      snap.className = 'film-snippet';
      if (P) {
        const metrics = P.thumbnailMetrics(btn.classList.contains('tile-face') ? browserView.side : FILMSTRIP_THUMB_SIZE);
        const layout = P.thumbnailLayout(content.snippet, metrics.width, metrics.height);
        const joined = layout.lines.join('\n');
        const highlighted = joined ? P.highlight(joined, entry.name) : null;
        snap.style.fontSize = `${layout.fontSize}px`;
        snap.innerHTML = highlighted ? highlighted.html : escapeHtml(joined);
      } else {
        snap.style.fontSize = '8px';
        snap.textContent = content.snippet.split(/\r?\n/).slice(0, 10).join('\n');
      }
      children.push(snap);
    } else if (typeof content === 'string') {
      const im = document.createElement('img');
      im.src = content;
      im.alt = entry.name;
      im.decoding = 'async';
      if (duration && btn.classList.contains('tile-face')) {
        const box = document.createElement('div');
        box.className = 'tile-media-box';
        const badge = document.createElement('span');
        badge.className = 'tile-duration';
        badge.textContent = duration;
        box.append(im, badge);
        children.push(box);
      } else {
        children.push(im);
      }
    } else if (!allFiles) {
      const ph = document.createElement('span');
      ph.className = 'film-thumb-placeholder';
      ph.textContent = (getFileExtension(entry.name) || 'IMG').toUpperCase().slice(0, 4);
      children.push(ph);
    }
    const badge = allFiles && P ? P.badgeFor(entry.name, FILMSTRIP_TEXT_TYPES.has(entry.fileType)) : null;
    btn.classList.toggle('has-badge', !!badge);
    if (badge) {
      // Frosted pill: neutral material, the type colour only in the dot (media files get a grey dot).
      const b = document.createElement('span');
      b.className = 'film-badge';
      const dot = document.createElement('i');
      dot.style.background = badge.color || '#8E8E93';
      b.append(dot, badge.label);
      children.push(b);
    }
    btn.replaceChildren(...children);
  }

  function createFilmstripThumbButton(imgEntry, imgIndex, totalCount) {
    const btn = document.createElement('button');
    btn.type = 'button';
    btn.className = 'film-thumb' + (imgEntry.fileType !== 'image' ? ' film-thumb-doc' : '')
      + (imgEntry.id === appState.primarySelectedId ? ' active' : '');
    btn.dataset.id = imgEntry.id;
    btn.dataset.imgIndex = String(imgIndex);
    btn.setAttribute('aria-posinset', String(imgIndex + 1));
    btn.setAttribute('aria-setsize', String(totalCount));
    btn.title = imgEntry.name;

    fillFilmstripTile(btn, imgEntry, getThumbCached(imgEntry.id));

    btn.addEventListener('click', () => {
      const idx = entryPositions.get(imgEntry.id) ?? -1;
      if (idx >= 0) {
        selectSingleEntry(imgEntry.id, idx, true, { fromFilmstrip: true });
        scrollEntryRowIntoView(imgEntry.id);
        if (appState.lightboxOpen) updateLightboxHeader();
      }
    });
    return btn;
  }

  function renderVirtualFilmstripTrack(bar, track, trackState, forceRender = false) {
    if (!bar || !track) return false;
    const { images } = syncFilmstripModel();
    if (images.length < 2) {
      trackState.first = -1;
      trackState.end = -1;
      trackState.imagesRef = null;
      bar.classList.add('hidden');
      track.replaceChildren();
      return false;
    }

    bar.classList.remove('hidden');
    const win = computeFilmstripWindow(track, images.length);
    if (!forceRender &&
        trackState.imagesRef === images &&
        trackState.first === win.renderFirst &&
        trackState.end === win.renderEnd) {
      track.querySelectorAll('.film-thumb').forEach((thumb) => {
        thumb.classList.toggle('active', thumb.dataset.id === appState.primarySelectedId);
      });
      return true;
    }

    trackState.imagesRef = images;
    trackState.first = win.renderFirst;
    trackState.end = win.renderEnd;

    const frag = document.createDocumentFragment();
    if (win.renderFirst > 0) {
      frag.appendChild(createFilmstripSpacer(win.renderFirst * FILMSTRIP_THUMB_STRIDE - FILMSTRIP_THUMB_GAP));
    }
    for (let i = win.renderFirst; i < win.renderEnd; i++) {
      frag.appendChild(createFilmstripThumbButton(images[i], i, images.length));
    }
    if (win.renderEnd < images.length) {
      frag.appendChild(createFilmstripSpacer((images.length - win.renderEnd) * FILMSTRIP_THUMB_STRIDE - FILMSTRIP_THUMB_GAP));
    }
    track.replaceChildren(frag);
    updateFilmstripFade(track);
    return true;
  }

  function updateFilmstripFade(track) {
    if (!track) return;
    const overflow = track.scrollWidth > track.clientWidth + 2;
    const atStart = track.scrollLeft <= 2;
    const atEnd = track.scrollLeft + track.clientWidth >= track.scrollWidth - 2;
    track.classList.remove('fade-l', 'fade-r', 'fade-lr');
    if (!overflow) return;
    if (!atStart && !atEnd) track.classList.add('fade-lr');
    else if (!atEnd) track.classList.add('fade-r');
    else if (!atStart) track.classList.add('fade-l');
  }

  function ensureFilmstripIndexVisible(bar, track, trackState, imgIdx, center = false) {
    if (!bar || !track || imgIdx === undefined || imgIdx < 0) return;
    const { images } = syncFilmstripModel();
    if (images.length < 2 || imgIdx >= images.length) return;

    const viewWidth = track.clientWidth;
    if (viewWidth > 0) {
      const left = FILMSTRIP_PAD + imgIdx * FILMSTRIP_THUMB_STRIDE;
      const right = left + FILMSTRIP_THUMB_SIZE;
      const totalWidth = Math.max(0, images.length * FILMSTRIP_THUMB_STRIDE - FILMSTRIP_THUMB_GAP) + FILMSTRIP_PAD * 2;
      const maxScroll = Math.max(0, totalWidth - viewWidth);
      if (center) {
        track.scrollLeft = Math.max(0, Math.min(maxScroll, left - (viewWidth - FILMSTRIP_THUMB_SIZE) / 2));
      } else {
        const pad = 6;
        const viewLeft = track.scrollLeft;
        const viewRight = viewLeft + viewWidth;
        if (left < viewLeft + pad) {
          track.scrollLeft = Math.max(0, left - pad);
        } else if (right > viewRight - pad) {
          track.scrollLeft = Math.min(maxScroll, Math.max(0, right - viewWidth + pad));
        }
      }
    }
    renderVirtualFilmstripTrack(bar, track, trackState, false);
  }

  function syncFilmstripSelection(scrollIntoView = true) {
    const { images, positions } = syncFilmstripModel();
    if (images.length < 2) return;
    const imgIdx = positions.get(appState.primarySelectedId);

    if (scrollIntoView && imgIdx !== undefined) {
      if (appState.previewVisible) {
        ensureFilmstripIndexVisible(dom.filmstripBar, dom.filmstripTrack, mainFilmstripState, imgIdx, false);
      }
      if (appState.lightboxOpen) {
        ensureFilmstripIndexVisible(dom.lightboxFilmstripBar, dom.lightboxFilmstripTrack, lightboxFilmstripState, imgIdx, false);
      }
    } else {
      dom.filmstripTrack?.querySelectorAll('.film-thumb').forEach((thumb) => {
        thumb.classList.toggle('active', thumb.dataset.id === appState.primarySelectedId);
      });
      dom.lightboxFilmstripTrack?.querySelectorAll('.film-thumb').forEach((thumb) => {
        thumb.classList.toggle('active', thumb.dataset.id === appState.primarySelectedId);
      });
    }

    if (scrollIntoView && imgIdx !== undefined) {
      scheduleVisibleThumbnailLoad(false);
    }
  }

  function scheduleFilmstripRender(isLightbox) {
    const state = isLightbox ? lightboxFilmstripState : mainFilmstripState;
    if (state.rafId) return;
    state.rafId = requestAnimationFrame(() => {
      state.rafId = 0;
      if (isLightbox) {
        if (!appState.lightboxOpen) return;
        renderVirtualFilmstripTrack(dom.lightboxFilmstripBar, dom.lightboxFilmstripTrack, lightboxFilmstripState, false);
      } else {
        if (!appState.previewVisible) return;
        renderVirtualFilmstripTrack(dom.filmstripBar, dom.filmstripTrack, mainFilmstripState, false);
      }
      scheduleVisibleThumbnailLoad(false);
    });
  }

  function cancelPendingThumbnails() {
    if (thumbLoadTimer) {
      clearTimeout(thumbLoadTimer);
      thumbLoadTimer = null;
    }
    appState.thumbGen++;
    lastThumbRequestSig = '';
    if (thumbRequestInFlight) {
      thumbRequestInFlight = false;
      invokeHost('preloadThumbnails', { entryIds: [] }).catch(() => {});
    }
  }

  function needsThumbLoad(id, requiredPx) {
    if (appState.thumbFailed.has(id) || appState.thumbLocked.has(id)) return false;
    if (!appState.thumbCache.has(id)) return true;
    const cached = appState.thumbCache.get(id);
    if (cached && typeof cached === 'object' && typeof cached.snippet === 'string') return false;
    return (appState.thumbPx.get(id) || 0) < requiredPx;
  }

  function collectVisibleUncachedThumbIds(track, images) {
    const { visibleFirst, visibleEnd } = computeFilmstripWindow(track, images.length);
    const orderedIds = [];
    for (let i = visibleFirst; i < visibleEnd; i++) {
      const id = images[i].id;
      if (needsThumbLoad(id, FILMSTRIP_THUMB_MAX_PX)) orderedIds.push(id);
    }
    for (let d = 1; d <= FILMSTRIP_LOAD_OVERSCAN; d++) {
      const rightIdx = visibleEnd - 1 + d;
      if (rightIdx < images.length) {
        const id = images[rightIdx].id;
        if (needsThumbLoad(id, FILMSTRIP_THUMB_MAX_PX)) orderedIds.push(id);
      }
      const leftIdx = visibleFirst - d;
      if (leftIdx >= 0) {
        const id = images[leftIdx].id;
        if (needsThumbLoad(id, FILMSTRIP_THUMB_MAX_PX)) orderedIds.push(id);
      }
    }
    return orderedIds;
  }

  function scheduleVisibleThumbnailLoad(immediate = false) {
    if (appState.archive.isSolid && !document.getElementById('solid-thumbs').checked) return;
    if (thumbLoadTimer) {
      clearTimeout(thumbLoadTimer);
      thumbLoadTimer = null;
    }

    const run = () => {
      thumbLoadTimer = null;
      const { images } = syncFilmstripModel();
      const grid = browserView.mode === 'grid' && !appState.lightboxOpen;
      const listThumbs = browserView.mode === 'list' && !appState.lightboxOpen;
      let activeTrack = null;
      if (appState.lightboxOpen && dom.lightboxFilmstripTrack && !dom.lightboxFilmstripBar?.classList.contains('hidden')) {
        activeTrack = dom.lightboxFilmstripTrack;
      } else if (appState.previewVisible && dom.filmstripTrack && !dom.filmstripBar?.classList.contains('hidden')) {
        activeTrack = dom.filmstripTrack;
      }

      if (!activeTrack && !grid && !listThumbs) {
        cancelPendingThumbnails();
        return;
      }

      const wanted = new Set(activeTrack ? collectVisibleUncachedThumbIds(activeTrack, images) : []);
      const rowReqPx = grid ? gridPixels() : FILMSTRIP_THUMB_MAX_PX;
      if (grid || listThumbs) {
        const rows = dom.filelistBody.querySelectorAll(grid ? '.file-row:not(.is-dir)' : '.file-row .row-thumb');
        for (const node of rows) {
          const id = (grid ? node : node.closest('.file-row')).dataset.id;
          if (needsThumbLoad(id, rowReqPx)) wanted.add(id);
        }
      }
      const selected = appState.primarySelectedId;
      const orderedIds = wanted.delete(selected) ? [selected, ...wanted] : [...wanted];
      if (orderedIds.length === 0) {
        if (thumbRequestInFlight) cancelPendingThumbnails();
        lastThumbRequestSig = '';
        return;
      }

      const sig = `${lastDirKey}\x01${orderedIds.join('\0')}`;
      if (sig === lastThumbRequestSig && thumbRequestInFlight) return;

      lastThumbRequestSig = sig;
      const gen = ++appState.thumbGen;
      loadFilmstripThumbnailWindow(orderedIds, gen);
    };

    if (immediate) run();
    else thumbLoadTimer = setTimeout(run, 50);
  }

  function applyLoadedThumbnail(entryId, content) {
    const entry = findArchiveEntry(entryId);
    if (!entry) return;
    const face = dom.filelistBody.querySelector(`.file-row[data-id="${CSS.escape(entryId)}"] .tile-face`);
    if (face) fillFilmstripTile(face, entry, content);
    const rowThumb = dom.filelistBody.querySelector(`.file-row[data-id="${CSS.escape(entryId)}"] .row-thumb`);
    const thumbUrl = typeof content === 'string' ? content : content?.url;
    if (rowThumb && typeof thumbUrl === 'string' && rowThumb.querySelector('img')?.getAttribute('src') !== thumbUrl) {
      const img = document.createElement('img');
      img.src = thumbUrl;
      img.alt = '';
      img.decoding = 'async';
      rowThumb.replaceChildren(img);
      if (entry.fileType === 'video') rowThumb.insertAdjacentHTML('beforeend', ROW_VIDEO_PLAY_SVG);
    }
    [dom.filmstripTrack, dom.lightboxFilmstripTrack].forEach((trk) => {
      const thumbBtn = trk?.querySelector(`.film-thumb[data-id="${CSS.escape(entryId)}"]`);
      if (!thumbBtn) return;
      if (typeof content === 'string' && thumbBtn.querySelector('img')?.getAttribute('src') === content) return;
      fillFilmstripTile(thumbBtn, entry, content);
    });
  }

  async function loadFilmstripThumbnailWindow(ids, gen) {
    thumbRequestInFlight = true;
    try {
      for (let i = 0; i < ids.length; i += FILMSTRIP_THUMB_BATCH_SIZE) {
        if (gen !== appState.thumbGen) return;
        const chunk = ids.slice(i, i + FILMSTRIP_THUMB_BATCH_SIZE);
        const reqMaxSize = browserView.mode === 'grid' ? gridPixels() : FILMSTRIP_THUMB_MAX_PX;
        const res = await invokeHost('preloadThumbnails', {
          entryIds: chunk,
          maxSize: reqMaxSize,
          allFiles: browserView.mode === 'grid' || filmstripShowsAllFiles()
        });
        if (gen !== appState.thumbGen) return;
        const items = (res && Array.isArray(res.items)) ? res.items : [];
        for (const item of items) {
          if (!item || !item.entryId) continue;
          // Text and code come back as their first characters (drawn as a snapshot), the rest as images.
          const content = typeof item.snippet === 'string' ? { snippet: item.snippet } : item.duration ? item : item.url;
          if (!content) continue;
          appState.thumbFailed.delete(item.entryId);
          appState.thumbCache.set(item.entryId, content);
          appState.thumbPx.set(item.entryId, Math.max(reqMaxSize, appState.thumbPx.get(item.entryId) || 0));
          if (appState.thumbCache.size > 2048) {
            const oldestKey = appState.thumbCache.keys().next().value;
            appState.thumbCache.delete(oldestKey);
            appState.thumbPx.delete(oldestKey);
          }
          applyLoadedThumbnail(item.entryId, content);
        }
        const skippedIds = (res && Array.isArray(res.skippedIds)) ? res.skippedIds : [];
        for (const sid of skippedIds) {
          if (sid && !appState.thumbCache.has(sid)) appState.thumbFailed.add(sid);
        }
        const lockedIds = (res && Array.isArray(res.lockedIds)) ? res.lockedIds : [];
        for (const lid of lockedIds) {
          if (lid && !appState.thumbCache.has(lid)) appState.thumbLocked.add(lid);
        }
      }
    } catch {
      // Ignore transient/cancelled thumbnail errors
    } finally {
      if (gen === appState.thumbGen) {
        thumbRequestInFlight = false;
        lastThumbRequestSig = '';
      }
    }
  }

  // The filmstrip content setting changed: rebuild both strips (preview pane and full-window).
  function refreshFilmstripForSetting() {
    lastThumbRequestSig = '';
    if (appState.previewVisible && appState.archive.isOpen) renderFilmstrip();
    if (appState.lightboxOpen && dom.lightboxFilmstripTrack) {
      renderVirtualFilmstripTrack(dom.lightboxFilmstripBar, dom.lightboxFilmstripTrack, lightboxFilmstripState, true);
    }
  }

  function renderFilmstrip() {
    const shown = renderVirtualFilmstripTrack(dom.filmstripBar, dom.filmstripTrack, mainFilmstripState, false);
    if (browserView.mode === 'grid') { scheduleVisibleThumbnailLoad(); return; }
    if (!shown) {
      cancelPendingThumbnails();
      return;
    }
    if (appState.previewVisible) {
      scheduleVisibleThumbnailLoad(true);
    }
  }

  function scrollEntryRowIntoView(entryId) {
    const index = entryPositions.get(entryId);
    if (index === undefined) return;
    const body = dom.filelistBody;
    const entries = appState.archive.entries || [];
    const { grid, columns, height } = gridMetrics();
    let layout = listLayout(entries, grid);
    if (layout && layout.slotOf[index] < 0 && entries[index]) {
      typeView.collapsed.delete(entryTypeGroup(entries[index]));
      typeView.layoutFor = null;
      renderedRows.entries = null;
      layout = listLayout(entries, grid);
    }
    const unit = layout ? layout.slotOf[index] : index;
    if (unit < 0) return;
    const total = layout ? layout.slots.length : entries.length;
    const rowTop = Math.floor(unit / columns) * height + 4;
    // The first entry of a group also brings its header into view.
    const targetTop = unit <= 1 ? 0 : (layout && layout.slots[unit - 1] < 0 ? rowTop - height : rowTop);
    const targetBottom = unit === total - 1 ? rowTop + height + 4 : rowTop + height;
    if (targetTop < body.scrollTop) body.scrollTop = targetTop;
    else if (targetBottom > body.scrollTop + body.clientHeight)
      body.scrollTop = targetBottom - body.clientHeight;
    renderFileList();
  }

  // =========================================================================
  // 13. Full-Window Spacebar Lightbox
  // =========================================================================
  let lightboxFilesCache = { entriesRef: null, dirKey: '', list: [], positions: new Map() };
  function getLightboxCandidateData() {
    const current = findArchiveEntry(appState.primarySelectedId);
    if (current && current.fileType === 'image') {
      const { images, positions } = syncFilmstripModel();
      if (images.length > 0) return { list: images, positions };
    }
    const entries = appState.archive.entries || [];
    if (lightboxFilesCache.entriesRef !== entries || lightboxFilesCache.dirKey !== lastDirKey) {
      const list = [];
      const positions = new Map();
      for (let i = 0; i < entries.length; i++) {
        if (!entries[i].isDirectory) {
          positions.set(entries[i].id, list.length);
          list.push(entries[i]);
        }
      }
      lightboxFilesCache = { entriesRef: entries, dirKey: lastDirKey, list, positions };
    }
    return { list: lightboxFilesCache.list, positions: lightboxFilesCache.positions };
  }

  function renderLightboxFilmstrip() {
    if (!dom.lightboxFilmstripBar || !dom.lightboxFilmstripTrack) return;
    const shown = renderVirtualFilmstripTrack(dom.lightboxFilmstripBar, dom.lightboxFilmstripTrack, lightboxFilmstripState, false);
    if (shown && appState.lightboxOpen) {
      scheduleVisibleThumbnailLoad(true);
    }
  }

  let lightboxPrevFocus = null;
  let modalPrevFocus = null;

  function trapFocusInContainer(container, e) {
    if (e.key !== 'Tab' || !container) return;
    const focusables = [...container.querySelectorAll('button, [href], input, select, textarea, summary, [tabindex]:not([tabindex="-1"])')]
      .filter((n) => !n.disabled && n.offsetParent !== null && !n.classList.contains('hidden'));
    if (!focusables.length) return;
    const first = focusables[0];
    const last = focusables[focusables.length - 1];
    if (!container.contains(document.activeElement)) {
      e.preventDefault();
      first.focus();
    } else if (e.shiftKey && document.activeElement === first) {
      e.preventDefault();
      last.focus();
    } else if (!e.shiftKey && document.activeElement === last) {
      e.preventDefault();
      first.focus();
    }
  }

  function openLightbox() {
    if (!appState.archive.isOpen || !appState.primarySelectedId) return;
    const entry = findArchiveEntry(appState.primarySelectedId);
    if (!entry || entry.isDirectory) return;

    closeAllPopovers();
    pauseHiddenPreview();
    lightboxPrevFocus = document.activeElement;
    appState.lightboxOpen = true;
    document.body.classList.add('lightbox-open');
    revealAnimated(dom.lightbox);
    updateLightboxHeader();
    const { images, positions } = syncFilmstripModel();
    const activeImgIdx = positions.get(appState.primarySelectedId);
    if (images.length >= 2) {
      dom.lightboxFilmstripBar?.classList.remove('hidden');
      if (activeImgIdx !== undefined) {
        ensureFilmstripIndexVisible(dom.lightboxFilmstripBar, dom.lightboxFilmstripTrack, lightboxFilmstripState, activeImgIdx, true);
      } else {
        renderVirtualFilmstripTrack(dom.lightboxFilmstripBar, dom.lightboxFilmstripTrack, lightboxFilmstripState, false);
      }
      scheduleVisibleThumbnailLoad(true);
    } else {
      renderVirtualFilmstripTrack(dom.lightboxFilmstripBar, dom.lightboxFilmstripTrack, lightboxFilmstripState, false);
    }

    if (appState.previewData && appState.previewData.entryId === entry.id) {
      renderLightboxContent(appState.previewData);
    } else {
      dom.lightboxStage.innerHTML = `<div class="preview-loading" style="color:#fff"><div class="spinner"></div><span>${escapeHtml(t('正在加载预览…'))}</span></div>`;
      loadEntryPreview(entry.id);
    }
    requestAnimationFrame(() => dom.lbClose?.focus({ preventScroll: true }));
  }

  function renderLightboxContent(data) {
    updateLightboxHeader();
    renderPreviewContent(data, dom.lightboxStage, true);
  }

  function updateLightboxHeader() {
    const { list, positions } = getLightboxCandidateData();
    const idx = positions.get(appState.primarySelectedId) ?? -1;
    const cur = idx >= 0 ? list[idx] : null;
    dom.lightboxName.textContent = cur ? cur.name : '';
    dom.lightboxCounter.textContent = idx >= 0 ? `${idx + 1} / ${list.length}` : '';
    dom.lbPrev.classList.toggle('hidden', list.length <= 1);
    dom.lbNext.classList.toggle('hidden', list.length <= 1);
  }

  function stepPreviewEntry(delta) {
    const entries = appState.archive.entries || [];
    if (!entries.length) return;
    const cur = entryPositions.get(appState.primarySelectedId) ?? -1;
    let idx;
    if (browserView.mode === 'list') {
      idx = nextVisibleEntryIndex(entries, cur, delta > 0 ? 'ArrowDown' : 'ArrowUp', 1, 1);
      if (idx < 0) return;
    } else if (cur < 0) {
      idx = delta > 0 ? 0 : entries.length - 1;
    } else {
      idx = Math.max(0, Math.min(entries.length - 1, cur + delta));
    }
    const target = entries[idx];
    selectSingleEntry(target.id, idx, true);
    scrollEntryRowIntoView(target.id);
  }

  function stepLightbox(delta) {
    const { list, positions } = getLightboxCandidateData();
    if (list.length <= 1) return;
    const idx = positions.get(appState.primarySelectedId) ?? -1;
    const nextIdx = idx < 0 ? 0 : (idx + delta + list.length) % list.length;
    const nextEntry = list[nextIdx];
    const fullIdx = entryPositions.get(nextEntry.id) ?? -1;
    selectSingleEntry(nextEntry.id, fullIdx, true);
    scrollEntryRowIntoView(nextEntry.id);
    if (appState.lightboxOpen) updateLightboxHeader();
  }

  function closeLightbox() {
    if (!appState.lightboxOpen) return;
    appState.lightboxOpen = false;
    document.body.classList.remove('lightbox-open');
    if (lightboxZoomCtrl) {
      lightboxZoomCtrl.destroy();
      lightboxZoomCtrl = null;
    }
    releaseMediaElements(dom.lightboxStage);
    hideAnimated(dom.lightbox, () => {
      dom.lightboxStage.innerHTML = '';
    });
    const prev = lightboxPrevFocus;
    lightboxPrevFocus = null;
    if (prev && prev.isConnected && typeof prev.focus === 'function') {
      try { prev.focus({ preventScroll: true }); } catch {}
    }
    if (browserView.mode === 'grid') {
      scrollEntryRowIntoView(appState.primarySelectedId);
      scheduleVisibleThumbnailLoad();
    } else if (appState.previewVisible && appState.archive.isOpen) {
      scheduleFilmstripRender(false);
    } else {
      cancelPendingThumbnails();
    }
  }

  // =========================================================================
  // 14. Right-Click Context Menu
  // =========================================================================
  let contextMenuReturnFocus = null;
  let contextMenuScrollTop = 0;
  function closeContextMenu(restoreFocus = false) {
    if (dom.contextMenu.classList.contains('hidden')) return;
    const hadFocus = dom.contextMenu.contains(document.activeElement);
    dom.contextMenu.classList.add('hidden');
    dom.contextMenu.innerHTML = '';
    const back = contextMenuReturnFocus;
    contextMenuReturnFocus = null;
    // Keyboard dismissal hands focus back to where the menu was opened from.
    if ((restoreFocus || hadFocus) && back && back.isConnected) {
      try { back.focus({ preventScroll: true }); } catch { }
    }
  }

  function contextMenuItems() {
    return Array.from(dom.contextMenu.querySelectorAll('.ctx-item:not(:disabled)'));
  }

  function focusContextMenuItem(index) {
    const items = contextMenuItems();
    if (!items.length) return;
    const n = items.length;
    const target = items[((index % n) + n) % n];
    for (const it of dom.contextMenu.querySelectorAll('.ctx-item')) it.tabIndex = -1;
    target.tabIndex = 0;
    try { target.focus({ preventScroll: true }); } catch { }
  }

  // Roving tabindex: arrows cycle, Home/End jump, Enter/Space activate, Esc/Tab close.
  function onContextMenuKeyDown(e) {
    const items = contextMenuItems();
    const current = items.indexOf(document.activeElement);
    switch (e.key) {
      case 'ArrowDown': focusContextMenuItem(current + 1); break;
      case 'ArrowUp': focusContextMenuItem(current < 0 ? -1 : current - 1); break;
      case 'Home': focusContextMenuItem(0); break;
      case 'End': focusContextMenuItem(-1); break;
      case 'Enter':
      case ' ':
        if (current >= 0) items[current].click();
        break;
      case 'Escape':
      case 'Tab':
        closeContextMenu(true);
        break;
      default: return;
    }
    e.preventDefault();
    e.stopPropagation();
  }

  // Shared by the row menu and the column-header menu: remember focus, place, focus first item.
  function presentContextMenu(x, y, returnFocus) {
    contextMenuReturnFocus = returnFocus;
    contextMenuScrollTop = dom.filelistBody.scrollTop;
    dom.contextMenu.classList.remove('hidden');
    // Layout size, not getBoundingClientRect(): the open animation starts scaled down, which
    // would under-measure the menu and let it end up flush against the window edge.
    const menuWidth = dom.contextMenu.offsetWidth;
    const menuHeight = dom.contextMenu.offsetHeight;
    const left = Math.min(x, window.innerWidth - menuWidth - 8);
    const top = Math.min(y, window.innerHeight - menuHeight - 8);
    dom.contextMenu.style.left = `${Math.max(8, left)}px`;
    dom.contextMenu.style.top = `${Math.max(8, top)}px`;
    focusContextMenuItem(0);
  }

  function contextMenuReturnTarget() {
    return dom.contextMenu.contains(document.activeElement) ? contextMenuReturnFocus : document.activeElement;
  }

  // Shift+F10 / the Menu key: open the menu for the focused selection, anchored to its row.
  function openContextMenuFromKeyboard() {
    const id = appState.primarySelectedId || appState.selectedIds.values().next().value;
    const index = id === undefined ? undefined : entryPositions.get(id);
    const entry = index === undefined ? null : (appState.archive.entries || [])[index];
    if (!entry) return false;
    if (!appState.selectedIds.has(entry.id)) selectSingleEntry(entry.id, index, true);
    scrollEntryRowIntoView(entry.id);
    const row = document.getElementById(`file-row-${index}`);
    const r = (row || dom.filelistBody).getBoundingClientRect();
    openContextMenu(Math.round(r.left + Math.min(48, r.width / 2)), Math.round(row ? r.bottom - 4 : r.top + 8), entry);
    return true;
  }

  function openContextMenu(x, y, entry) {
    const returnFocus = contextMenuReturnTarget();
    closeDropdowns();
    const selIds = Array.from(appState.selectedIds);
    const single = selIds.length === 1;
    const isEditable = !!appState.archive.isEditable;

    const items = [];
    if (single && !entry.isDirectory && (appState.archive.imageScope === 2 || appState.archive.searchQuery)) {
      items.push({
        label: t('在原目录中显示'),
        action: async () => {
          try {
            const id = await invokeHost('showInOriginalFolder', { id: entry.id });
            if (!entryPositions.has(id)) return;
            selectSingleEntry(id, entryPositions.get(id));
            scrollEntryRowIntoView(id);
          } catch (err) { handleHostError(err); }
        }
      });
    }
    if (single && entry.isDirectory) {
      items.push({
        label: t('进入此文件夹'),
        shortcut: 'Enter',
        action: () => invokeHost('navigateDirectory', { path: entry.normalizedPath || entry.path }).catch(handleHostError)
      });
    } else if (single && (entry.isKnownArchive || entry.isPotentiallyNestedArchive)) {
      items.push({
        label: t('打开内层压缩包'),
        shortcut: 'Enter',
        action: () => drillIntoEntry(entry.id)
      });
    } else if (single) {
      items.push({
        label: t('全窗口预览'),
        shortcut: 'Space',
        action: () => openLightbox()
      });
    }

    items.push({
      label: t('提取选中项到…'),
      action: () => invokeHost('extractEntries', { entryIds: selIds }).catch(handleHostError)
    });
    if (single && !entry.isDirectory) {
      items.push({
        label: t('使用外部应用打开'),
        action: () => invokeHost('openExternal', { entryId: entry.id }).catch(handleHostError)
      });
    }

    items.push({ sep: true });

    items.push({
      label: t('重命名…'),
      shortcut: 'F2',
      disabled: !isEditable || !single,
      action: () => openRenameModal(entry)
    });
    items.push({
      label: t('从压缩包删除'),
      shortcut: 'Del',
      danger: true,
      disabled: !isEditable || selIds.length === 0,
      action: () => openDeleteConfirmModal(selIds)
    });

    items.push({ sep: true });
    items.push({
      label: t('复制路径'),
      action: () => {
        const text = (appState.archive.entries || [])
          .filter((e) => appState.selectedIds.has(e.id))
          .map((e) => e.path || e.normalizedPath || e.name)
          .join('\n');
        invokeHost('copyText', { text }).then(() => showToast(t('复制路径'))).catch(handleHostError);
      }
    });

    dom.contextMenu.innerHTML = '';
    for (const item of items) {
      if (item.sep) {
        const sep = document.createElement('div');
        sep.className = 'ctx-sep';
        dom.contextMenu.appendChild(sep);
        continue;
      }
      const btn = document.createElement('button');
      btn.type = 'button';
      btn.setAttribute('role', 'menuitem');
      btn.tabIndex = -1;
      btn.className = 'ctx-item' + (item.danger ? ' danger' : '');
      btn.disabled = !!item.disabled;
      btn.innerHTML = `<span>${escapeHtml(item.label)}</span>${item.shortcut ? `<span class="ctx-shortcut">${escapeHtml(item.shortcut)}</span>` : ''}`;
      btn.addEventListener('click', () => {
        closeContextMenu(true);
        item.action();
      });
      dom.contextMenu.appendChild(btn);
    }

    presentContextMenu(x, y, returnFocus);
  }

  // =========================================================================
  // 15. Progress Overlay
  // =========================================================================
  function handleProgressUpdate(data) {
    liveProgress = data;
    const dot = document.getElementById('strip-job-dot');
    if (dot) dot.classList.toggle('hidden', !data);
    if (!data) {
      hideAnimated(dom.progressBanner);
      return;
    }
    if (isHiddenOrLeaving(dom.progressBanner)) {
      positionFloatingStack();
      revealAnimated(dom.progressBanner);
    }
    dom.progressTitle.textContent = data.title || t('正在处理数据…');
    dom.progressItem.textContent = data.currentItem || '';
    dom.progressSpeed.textContent = data.speedText || '';
    dom.progressEta.textContent = data.etaText || '';

    const frac = typeof data.fraction === 'number' ? data.fraction : -1;
    if (frac >= 0 && frac <= 1) {
      dom.progressFill.classList.remove('indeterminate');
      dom.progressFill.style.width = `${Math.round(frac * 100)}%`;
      dom.progressPct.textContent = `${Math.round(frac * 100)}%`;
    } else {
      dom.progressFill.classList.add('indeterminate');
      dom.progressPct.textContent = '';
    }
  }

  // =========================================================================
  // 16. Modal Infrastructure & All Modals
  // =========================================================================
  function showModal(type, sizeClass, html, onClose) {
    closeAllPopovers();
    // Cleanly settle any previously active modal (e.g. pending password TCS) before replacing
    // Remember where focus was only when no dialog is up yet; a dialog replacing another must not
    // overwrite it with a node inside the outgoing dialog.
    if (!appState.activeModal) modalPrevFocus = document.activeElement;
    if (appState.activeModal && typeof appState.activeModal.onClose === 'function') {
      const prevClose = appState.activeModal.onClose;
      appState.activeModal = null;
      try { prevClose(); } catch { }
    }
    appState.activeModal = { type, onClose };
    document.body.classList.add('modal-open');
    // Like macOS, the task card does not show behind the password dialog.
    document.body.classList.toggle('password-prompt-open', type === 'password');
    dom.modalContainer.className = 'modal-dialog' + (sizeClass ? ` ${sizeClass}` : '');
    dom.modalContainer.inert = false;
    dom.modalContainer.innerHTML = html;
    dom.modalBackdrop.classList.remove('shake');
    revealAnimated(dom.modalBackdrop);
    requestAnimationFrame(() => {
      if (!appState.activeModal) return;
      const target = dom.modalContainer.querySelector('[autofocus], input:not([type="hidden"]):not(:disabled), select:not(:disabled), textarea:not(:disabled), button:not(:disabled)');
      if (target && !dom.modalContainer.contains(document.activeElement)) {
        try { target.focus({ preventScroll: true }); } catch {}
      }
    });
  }

  function shakeModal() {
    if (reducedMotionQuery.matches) return;
    dom.modalBackdrop.classList.remove('shake');
    void dom.modalBackdrop.offsetWidth;
    dom.modalBackdrop.classList.add('shake');
    setTimeout(() => dom.modalBackdrop.classList.remove('shake'), 400);
  }

  function closeModal(invokeCancelCallback = true) {
    const active = appState.activeModal;
    appState.activeModal = null;
    document.body.classList.remove('modal-open', 'password-prompt-open');
    // Keep the outgoing dialog on screen for its exit animation, but make it
    // inert immediately so no stray keypress or click can reach it.
    if (dom.modalContainer.contains(document.activeElement)) document.activeElement.blur();
    dom.modalContainer.inert = true;
    hideAnimated(dom.modalBackdrop, () => {
      dom.modalContainer.innerHTML = '';
      dom.modalContainer.inert = false;
    });
    const prev = modalPrevFocus;
    modalPrevFocus = null;
    if (prev && prev.isConnected && typeof prev.focus === 'function') {
      try { prev.focus({ preventScroll: true }); } catch {}
    }
    if (invokeCancelCallback && active && typeof active.onClose === 'function') {
      active.onClose();
    }
  }

  // --- 16.1 Password Modal ---
  function openPasswordModal(payload = {}) {
    const requestId = payload.requestId || '';
    const title = payload.title || t('输入压缩包密码');
    const subtitle = payload.subtitle || t('此压缩包已加密，请输入密码。');
    const isRetry = !!payload.isRetry;
    const showReuse = !!payload.showSessionReuseOption;
    const showSkip = !!payload.showSkipButton;
    const retryMessage = t('密码验证未通过，请检查大小写后重试。');
    let settled = false;
    let verifying = false;

    const send = (opts) => invokeHost('submitPassword', {
      requestId,
      password: opts.password || '',
      rememberForSession: !!opts.rememberForSession,
      skipped: !!opts.skipped,
      cancelled: !!opts.cancelled
    });
    const respond = (opts) => {
      if (settled) return;
      settled = true;
      if (appState.activeModal === modal) closeModal(false);
      send(opts).catch(handleHostError);
    };

    // Mirrors macOS PasswordPromptSheet: lock tile + title, red banner on retry, field with an eye
    // toggle, one hint line, then [Skip] … [Cancel] [OK] with OK disabled until something is typed.
    const EYE = '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.7" stroke-linecap="round" stroke-linejoin="round"><path d="M2.5 12S6 5.5 12 5.5 21.5 12 21.5 12 18 18.5 12 18.5 2.5 12 2.5 12Z"/><circle cx="12" cy="12" r="3"/></svg>';
    const EYE_OFF = '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.7" stroke-linecap="round" stroke-linejoin="round"><path d="M3 3l18 18"/><path d="M10.6 5.6A9.7 9.7 0 0 1 12 5.5c6 0 9.5 6.5 9.5 6.5a17 17 0 0 1-2.9 3.7M6.6 6.6A16.6 16.6 0 0 0 2.5 12s3.5 6.5 9.5 6.5a9.2 9.2 0 0 0 4.4-1.1"/><path d="M9.9 9.9a3 3 0 0 0 4.2 4.2"/></svg>';
    showModal('password', 'modal-sm pw-sheet', `
      <form id="pw-form" class="pw-sheet-body${isRetry ? ' is-retry' : ''}" novalidate>
        <div class="pw-head">
          <span class="pw-lock" aria-hidden="true"><svg viewBox="0 0 24 24" fill="currentColor"><path d="M7 10V7.5a5 5 0 0 1 10 0V10h.5A2.5 2.5 0 0 1 20 12.5v7A2.5 2.5 0 0 1 17.5 22h-11A2.5 2.5 0 0 1 4 19.5v-7A2.5 2.5 0 0 1 6.5 10H7Zm2 0h6V7.5a3 3 0 0 0-6 0V10Z"/></svg></span>
          <div class="pw-titles">
            <h2 class="pw-title">${escapeHtml(title)}</h2>
            <div class="pw-subtitle">${escapeHtml(subtitle)}</div>
          </div>
        </div>
        <div class="pw-error${isRetry ? '' : ' hidden'}" role="alert"><svg viewBox="0 0 16 16" fill="currentColor" aria-hidden="true"><path d="M7.13 1.5a1 1 0 0 1 1.74 0l6.5 11.5A1 1 0 0 1 14.5 14.5h-13a1 1 0 0 1-.87-1.5l6.5-11.5ZM8 5.25a.75.75 0 0 0-.75.75v3.5a.75.75 0 0 0 1.5 0V6A.75.75 0 0 0 8 5.25Zm0 7.5a.9.9 0 1 0 0-1.8.9.9 0 0 0 0 1.8Z"/></svg><span>${escapeHtml(retryMessage)}</span></div>
        <div class="pw-field-row">
          <input id="pw-input" class="form-input" type="password" autocomplete="off" spellcheck="false" placeholder="${escapeHtml(t('请输入密码'))}" />
          <button id="pw-eye" class="pw-eye" type="button" title="${escapeHtml(t('显示密码'))}" aria-label="${escapeHtml(t('显示密码'))}">${EYE}</button>
        </div>
        ${showReuse ? `
          <label class="checkbox-row pw-reuse">
            <input id="pw-reuse" type="checkbox" checked />
            <span>${escapeHtml(t('本次批量任务会话内复用此密码（不持久化保存）'))}</span>
          </label>
        ` : `<div class="pw-hint">${escapeHtml(t('ParcelZip 不保存密码本，密码仅在当前打开会话的内存中临时使用。'))}</div>`}
        <div class="pw-actions">
          ${showSkip ? `<button id="pw-skip" class="btn btn-secondary" type="button">${escapeHtml(t('跳过此包'))}</button>` : ''}
          <span class="pw-spacer"></span>
          <button class="btn btn-secondary" type="button" data-close="1">${escapeHtml(showSkip ? t('取消全部') : t('取消'))}</button>
          <button id="pw-ok" class="btn btn-primary" type="submit" disabled>${escapeHtml(t('确定'))}</button>
        </div>
      </form>
    `, () => respond({ cancelled: true }));

    const modal = appState.activeModal;
    modal.passwordRequestId = requestId;
    const pwForm = document.getElementById('pw-form');
    const pwInput = document.getElementById('pw-input');
    const pwEye = document.getElementById('pw-eye');
    const pwReuse = document.getElementById('pw-reuse');
    const pwOk = document.getElementById('pw-ok');
    const pwError = pwForm.querySelector('.pw-error');

    pwInput.addEventListener('input', () => { pwOk.disabled = pwInput.value.length === 0; });
    const setPasswordVisible = (visible) => {
      pwInput.type = visible ? 'text' : 'password';
      pwEye.innerHTML = visible ? EYE_OFF : EYE;
      const label = visible ? t('隐藏密码') : t('显示密码');
      pwEye.title = label;
      pwEye.setAttribute('aria-label', label);
    };
    pwEye.addEventListener('click', () => {
      setPasswordVisible(pwInput.type !== 'text');
      pwInput.focus();
    });

    dom.modalContainer.querySelectorAll('[data-close="1"]').forEach((el) => {
      el.addEventListener('click', () => respond({ cancelled: true }));
    });
    const pwSkip = document.getElementById('pw-skip');
    pwSkip?.addEventListener('click', () => {
      respond({ skipped: true, cancelled: false });
    });
    pwForm.addEventListener('submit', async (e) => {
      e.preventDefault();
      if (!pwInput.value || verifying || settled) return;
      const opts = { password: pwInput.value, rememberForSession: pwReuse?.checked };
      verifying = true;
      pwInput.value = '';
      setPasswordVisible(false);
      pwInput.disabled = pwEye.disabled = pwOk.disabled = true;
      if (pwReuse) pwReuse.disabled = true;
      if (pwSkip) pwSkip.disabled = true;
      pwOk.textContent = t('正在验证密码…');
      pwError.classList.add('hidden');
      let result;
      try { result = await send(opts); }
      catch (err) { result = { status: 'error', message: err.message }; }
      if (!result || typeof result !== 'object') result = { status: 'error', message: retryMessage };
      if (appState.activeModal !== modal || settled) return;
      if (result.status === 'accepted' || result.status === 'cancelled') {
        settled = true;
        closeModal(false);
        return;
      }
      verifying = false;
      pwInput.disabled = pwEye.disabled = false;
      if (pwReuse) pwReuse.disabled = false;
      if (pwSkip) pwSkip.disabled = false;
      pwOk.textContent = t('确定');
      pwError.querySelector('span').textContent = result.message || retryMessage;
      pwError.classList.remove('hidden');
      pwForm.classList.add('is-retry');
      pwInput.focus();
      if (result.status === 'retry') shakePasswordField();
    });

    function shakePasswordField() {
      if (reducedMotionQuery.matches) return;
      pwInput.animate([
        { transform: 'translateX(0)' }, { transform: 'translateX(-7px)' }, { transform: 'translateX(6px)' },
        { transform: 'translateX(-4px)' }, { transform: 'translateX(2px)' }, { transform: 'translateX(0)' }
      ], { duration: 420, delay: 180, easing: 'linear' });
    }
    if (isRetry) shakePasswordField();
    setTimeout(() => pwInput.focus(), 30);
  }

  // --- 16.2 Create Archive Modal ---
  function openCreateModal(payload = {}) {
    let sources = Array.isArray(payload.initialSources) ? [...payload.initialSources] : [];
    const defaultDir = payload.defaultOutputDir || '';
    const defaultName = payload.defaultName || (sources.length ? getFileStem(fileBaseName(sources[0])) : 'Archive');

    showModal('create', 'modal-wide', `
      <div class="modal-header">
        <h2 class="modal-title">${escapeHtml(t('创建新压缩包'))}</h2>
        <button class="modal-close" type="button" data-close="1">✕</button>
      </div>
      <div class="modal-body">
        <div class="form-group">
          <div style="display:flex;align-items:center;justify-content:space-between;gap:8px">
            <span class="form-label" id="create-sources-label">${escapeHtml(t('待打包文件（%d 项）', sources.length))}</span>
            <div style="display:flex;gap:6px">
              <button id="create-add-files" class="btn btn-secondary btn-xs" type="button">${escapeHtml(t('添加文件或文件夹…'))}</button>
              <button id="create-add-folder" class="btn btn-secondary btn-xs" type="button">${escapeHtml(t('选择目录…'))}</button>
            </div>
          </div>
          <div id="create-source-list" class="source-list"></div>
        </div>

        <div class="form-row">
          <div class="form-group">
            <label class="form-label" for="create-name">${escapeHtml(t('压缩包名称'))}</label>
            <input id="create-name" class="form-input" type="text" value="${escapeHtml(defaultName)}" />
          </div>
          <div class="form-group">
            <label class="form-label" for="create-format">${escapeHtml(t('格式'))}</label>
            <select id="create-format" class="form-select">
              <option value="zip">ZIP (.zip)</option>
              <option value="7z">7-Zip (.7z)</option>
              <option value="tar">TAR (.tar)</option>
              <option value="tar.gz">TAR.GZ (.tar.gz)</option>
              <option value="tar.bz2">TAR.BZ2 (.tar.bz2)</option>
              <option value="tar.xz">TAR.XZ (.tar.xz)</option>
            </select>
          </div>
        </div>

        <div class="form-group">
          <label class="form-label" for="create-outdir">${escapeHtml(t('输出位置与格式'))}</label>
          <div class="input-with-btn">
            <input id="create-outdir" class="form-input" type="text" value="${escapeHtml(defaultDir)}" placeholder="${escapeHtml(t('选择目录…'))}" />
            <button id="create-pick-dir" class="btn btn-secondary btn-sm" type="button">${escapeHtml(t('更改…'))}</button>
          </div>
        </div>

        <div class="form-row">
          <div class="form-group">
            <label class="form-label" for="create-level">${escapeHtml(t('压缩级别'))}</label>
            <select id="create-level" class="form-select">
              <option value="0">${escapeHtml(t('仅存储（不压缩，适合图片和视频）'))}</option>
              <option value="1">${escapeHtml(t('最快速度'))}</option>
              <option value="3">${escapeHtml(t('快速'))}</option>
              <option value="5" selected>${escapeHtml(t('标准'))}</option>
              <option value="7">${escapeHtml(t('高压缩率'))}</option>
              <option value="9">${escapeHtml(t('最高压缩率'))}</option>
            </select>
          </div>
          <div class="form-group" id="create-split-group">
            <label class="form-label" for="create-split">${escapeHtml(t('每卷大小 (MB)'))}</label>
            <input id="create-split" class="form-input" type="number" min="0" step="1" placeholder="${escapeHtml(t('0 = 不分卷'))}" />
          </div>
        </div>

        <div id="create-enc-section" class="card-box" style="display:flex;flex-direction:column;gap:10px">
          <div class="form-row">
            <div class="form-group">
              <label class="form-label" for="create-pw">${escapeHtml(t('输入密码'))}</label>
              <input id="create-pw" class="form-input" type="password" autocomplete="off" placeholder="${escapeHtml(t('无密码请留空'))}" />
            </div>
            <div class="form-group">
              <label class="form-label" for="create-pw2">${escapeHtml(t('确认密码'))}</label>
              <input id="create-pw2" class="form-input" type="password" autocomplete="off" placeholder="${escapeHtml(t('无密码请留空'))}" />
            </div>
          </div>
          <label class="checkbox-row" id="create-aes-row">
            <input id="create-aes" type="checkbox" checked />
            <span>${escapeHtml(t('使用强加密 AES-256（取消则使用兼容 ZipCrypto）'))}</span>
          </label>
          <label class="checkbox-row hidden" id="create-mhe-row">
            <input id="create-mhe" type="checkbox" />
            <span>${escapeHtml(t('同时加密文件名（-mhe=on）'))}</span>
          </label>
        </div>

        <div id="create-sfx-section" class="hidden" style="display:flex;flex-direction:column;gap:4px">
          <label class="checkbox-row">
            <input id="create-sfx" type="checkbox" />
            <span>${escapeHtml(t('创建自解压程序（.exe，适用于 Windows）'))}</span>
          </label>
          <div id="create-sfx-hint" class="form-hint hidden">${escapeHtml(t('接收方无需安装解压软件，双击即可选择位置解压。自解压包不支持分卷，且未签名的 .exe 可能触发 Windows SmartScreen 提示。'))}</div>
        </div>

        <div id="create-comment-section" class="form-group hidden">
          <label class="form-label" for="create-comment">${escapeHtml(t('压缩包注释（可选）'))}</label>
          <textarea id="create-comment" class="form-textarea" rows="3" spellcheck="false"></textarea>
          <div id="create-comment-split-hint" class="form-hint hidden">${escapeHtml(t('分卷压缩包暂不支持写入注释。'))}</div>
        </div>

        <label class="checkbox-row">
          <input id="create-macjunk" type="checkbox" checked />
          <span>${escapeHtml(t('排除 macOS 元数据文件（.DS_Store / __MACOSX）'))}</span>
        </label>

        <div id="create-error" class="alert alert-danger hidden"></div>
      </div>
      <div class="modal-footer">
        <button class="btn btn-secondary" type="button" data-close="1">${escapeHtml(t('取消'))}</button>
        <button id="create-submit" class="btn btn-primary" type="button">${escapeHtml(t('开始压缩'))}</button>
      </div>
    `);

    const listEl = document.getElementById('create-source-list');
    const countLabel = document.getElementById('create-sources-label');
    const formatSel = document.getElementById('create-format');
    const encSection = document.getElementById('create-enc-section');
    const aesRow = document.getElementById('create-aes-row');
    const mheRow = document.getElementById('create-mhe-row');
    const splitGroup = document.getElementById('create-split-group');
    const errBox = document.getElementById('create-error');
    const sfxSection = document.getElementById('create-sfx-section');
    const sfxCheck = document.getElementById('create-sfx');
    const sfxHint = document.getElementById('create-sfx-hint');
    const commentSection = document.getElementById('create-comment-section');
    const commentInput = document.getElementById('create-comment');
    const commentSplitHint = document.getElementById('create-comment-split-hint');
    const splitInput = document.getElementById('create-split');

    function renderSources() {
      countLabel.textContent = t('待打包文件（%d 项）', sources.length);
      if (!sources.length) {
        listEl.innerHTML = `<div class="source-item" style="color:var(--text-tertiary)">${escapeHtml(t('点击右上角添加需要压缩的文件或文件夹'))}</div>`;
        return;
      }
      listEl.innerHTML = sources.map((p, idx) => `
        <div class="source-item">
          <span class="source-path" title="${escapeHtml(p)}">${escapeHtml(p)}</span>
          <button class="source-remove" data-rm="${idx}" type="button" aria-label="Remove">×</button>
        </div>
      `).join('');
      listEl.querySelectorAll('[data-rm]').forEach((b) => {
        b.addEventListener('click', () => {
          sources.splice(Number(b.dataset.rm), 1);
          renderSources();
        });
      });
    }

    function syncFormatOptions() {
      const fmt = formatSel.value;
      const supportsEnc = fmt === 'zip' || fmt === '7z';
      const supportsSplit = fmt === 'zip' || fmt === '7z' || fmt === 'tar';
      const sfx = fmt === '7z' && sfxCheck.checked;
      const splitOn = (parseInt(splitInput.value, 10) || 0) > 0;
      encSection.classList.toggle('hidden', !supportsEnc);
      aesRow.classList.toggle('hidden', fmt !== 'zip');
      mheRow.classList.toggle('hidden', fmt !== '7z');
      splitGroup.classList.toggle('hidden', !supportsSplit || sfx);
      sfxSection.classList.toggle('hidden', fmt !== '7z');
      sfxHint.classList.toggle('hidden', !sfx);
      commentSection.classList.toggle('hidden', fmt !== 'zip');
      commentInput.classList.toggle('hidden', splitOn);
      commentSplitHint.classList.toggle('hidden', !splitOn);
    }

    renderSources();
    syncFormatOptions();
    formatSel.addEventListener('change', syncFormatOptions);
    sfxCheck.addEventListener('change', syncFormatOptions);
    splitInput.addEventListener('input', syncFormatOptions);

    const createModalRef = appState.activeModal;
    async function addPicked(folder) {
      try {
        const res = await invokeHost('pickFilesForCreate', { folder });
        if (appState.activeModal !== createModalRef) return;
        const picked = (res && Array.isArray(res.paths)) ? res.paths : [];
        for (const p of picked) {
          if (p && !sources.includes(p)) sources.push(p);
        }
        if (picked.length) {
          const outInput = document.getElementById('create-outdir');
          if (outInput && !outInput.value.trim()) {
            const first = picked[0].replace(/\\/g, '/');
            const dir = first.slice(0, first.lastIndexOf('/'));
            if (dir) outInput.value = picked[0].includes('\\') ? dir.replace(/\//g, '\\') : dir;
          }
          const nameInput = document.getElementById('create-name');
          if (nameInput && (!nameInput.value.trim() || nameInput.value === 'Archive')) {
            nameInput.value = getFileStem(fileBaseName(picked[0])) || 'Archive';
          }
        }
        renderSources();
      } catch (e) {
        if (appState.activeModal === createModalRef) handleHostError(e);
      }
    }

    document.getElementById('create-add-files').addEventListener('click', () => addPicked(false));
    document.getElementById('create-add-folder').addEventListener('click', () => addPicked(true));
    document.getElementById('create-pick-dir').addEventListener('click', async () => {
      try {
        const res = await invokeHost('pickFolder');
        if (appState.activeModal !== createModalRef) return;
        const outInput = document.getElementById('create-outdir');
        if (res && res.path && outInput) outInput.value = res.path;
      } catch (e) { if (appState.activeModal === createModalRef) handleHostError(e); }
    });

    dom.modalContainer.querySelectorAll('[data-close="1"]').forEach((b) => b.addEventListener('click', () => closeModal()));

    document.getElementById('create-submit').addEventListener('click', async () => {
      errBox.classList.add('hidden');
      const name = document.getElementById('create-name').value.trim();
      const outputDir = document.getElementById('create-outdir').value.trim();
      const format = formatSel.value;
      const rawLevel = parseInt(document.getElementById('create-level').value, 10);
      const level = Number.isNaN(rawLevel) ? 5 : rawLevel;
      const pw = document.getElementById('create-pw').value;
      const pw2 = document.getElementById('create-pw2').value;
      const selfExtracting = format === '7z' && sfxCheck.checked;
      const splitRaw = parseInt(splitInput.value, 10);
      const splitVolumeSizeMB = !selfExtracting && Number.isFinite(splitRaw) && splitRaw > 0 ? splitRaw : null;
      const comment = format === 'zip' && !splitVolumeSizeMB && commentInput.value.trim() ? commentInput.value : null;

      if (!sources.length) {
        errBox.textContent = t('请选择要压缩的文件。');
        errBox.classList.remove('hidden');
        return;
      }
      if (comment && zipCommentByteLength(comment) > ZIP_COMMENT_MAX_BYTES) {
        errBox.textContent = t('注释过长：ZIP 注释最多 %d 字节（UTF-8 编码后）。', ZIP_COMMENT_MAX_BYTES);
        errBox.classList.remove('hidden');
        return;
      }
      if (!name || !outputDir) {
        errBox.textContent = t('请填写压缩包名称并选择输出位置。');
        errBox.classList.remove('hidden');
        return;
      }
      if ((format === 'zip' || format === '7z') && pw !== pw2) {
        errBox.textContent = t('两次输入的密码不一致');
        errBox.classList.remove('hidden');
        return;
      }

      const submitBtn = document.getElementById('create-submit');
      const modalRef = appState.activeModal;
      submitBtn.disabled = true;
      try {
        const res = await invokeHost('createArchive', {
          sources,
          outputDir,
          name,
          format,
          level,
          password: pw || null,
          useAes256: document.getElementById('create-aes').checked,
          encryptFileNames: document.getElementById('create-mhe').checked,
          splitVolumeSizeMB,
          excludeMacJunk: document.getElementById('create-macjunk').checked,
          selfExtracting,
          comment
        });
        if (appState.activeModal === modalRef) closeModal(false);
        if (res && res.createdPath) {
          showToast(t('已创建压缩包：%@', fileBaseName(res.createdPath)));
        }
      } catch (err) {
        if (appState.activeModal === modalRef) {
          errBox.textContent = err.message || String(err);
          errBox.classList.remove('hidden');
          submitBtn.disabled = false;
        }
      }
    });
  }

  // --- 16.3 Dual-Mode Repair Modal ---
  async function openRepairModal(payload = {}) {
    showModal('repair', 'modal-wide', `
      <div class="modal-header">
        <h2 class="modal-title">${escapeHtml(t('压缩包修复与伪装剥离'))}</h2>
        <button class="modal-close" type="button" data-close="1">✕</button>
      </div>
      <div class="modal-body" id="repair-body">
        <div class="preview-loading" style="padding:28px"><div class="spinner"></div><span>${escapeHtml(t('正在解析压缩包结构…'))}</span></div>
      </div>
      <div class="modal-footer" id="repair-footer">
        <button class="btn btn-secondary" type="button" data-close="1">${escapeHtml(t('关闭'))}</button>
      </div>
    `);
    dom.modalContainer.querySelectorAll('[data-close="1"]').forEach((b) => b.addEventListener('click', () => closeModal()));

    const modalRef = appState.activeModal;
    let defaults;
    try {
      defaults = await invokeHost('getRepairDefaults', { sourcePath: payload.sourcePath || null });
    } catch (err) {
      if (appState.activeModal !== modalRef) return;
      const body = document.getElementById('repair-body');
      if (body) body.innerHTML = `<div class="alert alert-danger">${escapeHtml(err.message || String(err))}</div>`;
      return;
    }

    if (appState.activeModal !== modalRef) return;
    if (!defaults || !defaults.sourcePath) {
      closeModal(false);
      return;
    }

    let mode = 'strip';
    let stripOut = defaults.defaultStripOut || '';
    let salvageDir = defaults.defaultSalvageDir || '';
    let repairPassword = '';
    let lastReport = null;

    function buildDetectionBanner(det) {
      if (!det) {
        return `<div class="alert">${escapeHtml(t('标准压缩包结构'))}</div>`;
      }
      if (det.isDisguised || (det.payloadOffset && det.payloadOffset > 0) || (det.trailingGarbageBytes && det.trailingGarbageBytes > 0)) {
        const items = [];
        if (det.archiveType) items.push(t('格式：%@', det.archiveType));
        if (det.disguiseContainer) items.push(t('伪装外壳：%@', det.disguiseContainer));
        if (det.payloadOffset > 0) items.push(t('前置偏移：%@', formatBytes(det.payloadOffset)));
        if (det.trailingGarbageBytes > 0) items.push(t('尾部冗余：%@', formatBytes(det.trailingGarbageBytes)));
        return `
          <div class="alert alert-warning">
            <div style="font-weight:600;margin-bottom:4px">${escapeHtml(t('检测到伪装 / 偏移结构'))}</div>
            <div>${escapeHtml(items.join(' · '))}</div>
          </div>
        `;
      }
      return `<div class="alert alert-success">${escapeHtml(t('标准压缩包结构'))}${det.archiveType ? ` · ${escapeHtml(det.archiveType)}` : ''}</div>`;
    }

    function renderRepairForm() {
      const body = document.getElementById('repair-body');
      const footer = document.getElementById('repair-footer');
      if (!body || !footer) return;

      body.innerHTML = `
        <div class="card-box">
          <div class="form-label">${escapeHtml(defaults.displayName || fileBaseName(defaults.sourcePath))}</div>
          <div class="form-hint" style="word-break:break-all;margin-top:2px">${escapeHtml(defaults.sourcePath)}</div>
        </div>

        ${buildDetectionBanner(defaults.detection)}

        <div class="form-group">
          <span class="form-label">${escapeHtml(t('选择修复模式'))}</span>
          <div class="radio-cards">
            <label class="radio-card ${mode === 'strip' ? 'selected' : ''}" data-mode="strip">
              <input type="radio" name="repair-mode" value="strip" ${mode === 'strip' ? 'checked' : ''} />
              <div>
                <div class="radio-card-title">${escapeHtml(t('修复压缩包结构'))}</div>
                <div class="radio-card-desc">${escapeHtml(t('移除压缩包前附加的视频或图片数据及尾部多余字节，校正 ZIP 中央目录，另存为标准压缩包'))}</div>
              </div>
            </label>
            <label class="radio-card ${mode === 'salvage' ? 'selected' : ''}" data-mode="salvage">
              <input type="radio" name="repair-mode" value="salvage" ${mode === 'salvage' ? 'checked' : ''} />
              <div>
                <div class="radio-card-title">${escapeHtml(t('残缺或损坏包抢救提取'))}</div>
                <div class="radio-card-desc">${escapeHtml(t('针对下载不完整或局部 CRC 损坏的压缩包，跳过坏块尽量抢救所有完好文件并生成损坏报告'))}</div>
              </div>
            </label>
          </div>
        </div>

        <div class="form-group">
          <label class="form-label" for="repair-out">${escapeHtml(mode === 'strip' ? t('另存为标准压缩包') : t('抢救提取目标文件夹'))}</label>
          <div class="input-with-btn">
            <input id="repair-out" class="form-input" type="text" value="${escapeHtml(mode === 'strip' ? stripOut : salvageDir)}" />
            <button id="repair-pick-out" class="btn btn-secondary btn-sm" type="button">${escapeHtml(t('更改…'))}</button>
          </div>
        </div>

        <div class="form-group">
          <label class="form-label" for="repair-pw">${escapeHtml(t('解压密码（如压缩包已加密，用于抢救或修复后 CRC 校验）'))}</label>
          <input id="repair-pw" class="form-input" type="password" autocomplete="off" value="${escapeHtml(repairPassword)}" placeholder="${escapeHtml(t('无密码请留空'))}" />
        </div>

        <div id="repair-error" class="alert alert-danger hidden"></div>
      `;

      footer.innerHTML = `
        <span class="form-hint" style="margin-right:auto">${escapeHtml(t('不会修改或破坏原始文件。'))}</span>
        <button class="btn btn-secondary" type="button" data-close="1">${escapeHtml(t('取消'))}</button>
        <button id="repair-run-btn" class="btn btn-primary" type="button">${escapeHtml(t('开始修复'))}</button>
      `;

      body.querySelectorAll('input[name="repair-mode"]').forEach((radio) => {
        radio.addEventListener('change', () => {
          if (!radio.checked || radio.value === mode) return;
          const outInput = document.getElementById('repair-out');
          const pwInput = document.getElementById('repair-pw');
          if (outInput) {
            if (mode === 'strip') stripOut = outInput.value;
            else salvageDir = outInput.value;
          }
          if (pwInput) repairPassword = pwInput.value;
          mode = radio.value;
          renderRepairForm();
        });
      });

      document.getElementById('repair-pick-out').addEventListener('click', async () => {
        try {
          if (mode === 'strip') {
            const res = await invokeHost('pickSaveFile', {
              suggestedName: fileBaseName(stripOut) || `repaired.${defaults.defaultExt || 'zip'}`,
              ext: defaults.defaultExt || 'zip'
            });
            if (res && res.path) {
              stripOut = res.path;
              document.getElementById('repair-out').value = res.path;
            }
          } else {
            const res = await invokeHost('pickFolder');
            if (res && res.path) {
              salvageDir = res.path;
              document.getElementById('repair-out').value = res.path;
            }
          }
        } catch (e) { handleHostError(e); }
      });

      footer.querySelector('[data-close="1"]').addEventListener('click', () => closeModal());
      document.getElementById('repair-run-btn').addEventListener('click', async () => {
        const outputPath = document.getElementById('repair-out').value.trim();
        const password = document.getElementById('repair-pw').value || null;
        const errEl = document.getElementById('repair-error');
        errEl.classList.add('hidden');
        if (!outputPath) {
          errEl.textContent = t('请选择不同于原压缩包的保存位置。');
          errEl.classList.remove('hidden');
          return;
        }
        const runBtn = document.getElementById('repair-run-btn');
        const repairModalRef = appState.activeModal;
        runBtn.disabled = true;
        setStableLabel(runBtn, t('正在执行修复…'), [t('开始修复')]);
        try {
          lastReport = await invokeHost('runRepair', {
            sourcePath: defaults.sourcePath,
            mode,
            outputPath,
            password
          });
          if (appState.activeModal !== repairModalRef) return;
          renderRepairResult(lastReport, password);
        } catch (err) {
          if (appState.activeModal !== repairModalRef) return;
          errEl.textContent = err.message || String(err);
          errEl.classList.remove('hidden');
          runBtn.disabled = false;
          setStableLabel(runBtn, t('开始修复'), [t('正在执行修复…')]);
        }
      });
    }

    function formatRepairReportText(rep) {
      const lines = [
        t('ParcelZip 修复报告'),
        `Source: ${defaults.sourcePath}`,
        `Output: ${rep.outputPath || ''}`,
        `Status: ${rep.succeeded ? 'OK' : 'FAILED'}`,
        `Summary: ${rep.summary || ''}`
      ];
      if (rep.strippedPrefixBytes) lines.push(`Stripped Prefix: ${rep.strippedPrefixBytes} bytes`);
      if (rep.strippedTrailingBytes) lines.push(`Stripped Trailing: ${rep.strippedTrailingBytes} bytes`);
      if (rep.salvagedFileCount) lines.push(`Salvaged Files: ${rep.salvagedFileCount}`);
      if (Array.isArray(rep.damagedEntries) && rep.damagedEntries.length) {
        lines.push('Damaged Entries:');
        for (const d of rep.damagedEntries) {
          lines.push(`  - ${d.path}: ${d.reason}`);
        }
      }
      return lines.join('\n');
    }

    function renderRepairResult(rep, password) {
      const body = document.getElementById('repair-body');
      const footer = document.getElementById('repair-footer');
      if (!body || !footer) return;

      const damaged = Array.isArray(rep.damagedEntries) ? rep.damagedEntries : [];
      const isStrip = mode === 'strip' || rep.mode === 'strip';

      body.innerHTML = `
        <div class="alert ${rep.succeeded ? 'alert-success' : 'alert-danger'}">
          <div style="font-weight:600;margin-bottom:3px">${escapeHtml(rep.succeeded ? t('已修复') : t('结构修复未完成'))}</div>
          <div>${escapeHtml(rep.summary || '')}</div>
        </div>

        <div class="stats-grid">
          ${isStrip ? `
            <div class="stat-tile">
              <div class="stat-label">${escapeHtml(t('已剥离前置伪装'))}</div>
              <div class="stat-value">${escapeHtml(formatBytes(rep.strippedPrefixBytes || 0))}</div>
            </div>
            <div class="stat-tile">
              <div class="stat-label">${escapeHtml(t('已剥离尾部冗余'))}</div>
              <div class="stat-value">${escapeHtml(formatBytes(rep.strippedTrailingBytes || 0))}</div>
            </div>
          ` : `
            <div class="stat-tile">
              <div class="stat-label">${escapeHtml(t('成功抢救文件'))}</div>
              <div class="stat-value">${escapeHtml(String(rep.salvagedFileCount || 0))}</div>
            </div>
            <div class="stat-tile">
              <div class="stat-label">${escapeHtml(t('损坏/跳过条目'))}</div>
              <div class="stat-value">${escapeHtml(String(damaged.length))}</div>
            </div>
          `}
        </div>

        <div class="card-box">
          <div class="form-label">${escapeHtml(t('输出路径：%@', ''))}</div>
          <div class="form-hint" style="word-break:break-all;margin-top:2px;user-select:text">${escapeHtml(rep.outputPath || '')}</div>
        </div>

        <div id="repair-verify-box" class="hidden"></div>

        ${damaged.length > 0 ? `
          <div class="form-group">
            <span class="form-label">${escapeHtml(t('损坏条目（%d）：', damaged.length))}</span>
            <div class="report-list">
              ${damaged.map((d) => `
                <div class="report-row">
                  <span style="overflow:hidden;text-overflow:ellipsis;white-space:nowrap" title="${escapeHtml(d.path)}">${escapeHtml(d.path)}</span>
                  <span style="color:var(--danger);flex-shrink:0">${escapeHtml(d.reason || '')}</span>
                </div>
              `).join('')}
            </div>
          </div>
        ` : ''}
      `;

      footer.innerHTML = `
        <button id="rep-copy" class="btn btn-ghost" type="button">${escapeHtml(t('复制报告'))}</button>
        ${rep.outputPath ? `<button id="rep-reveal" class="btn btn-secondary" type="button">${escapeHtml(t('在资源管理器中显示'))}</button>` : ''}
        ${isStrip && rep.succeeded && rep.outputPath ? `<button id="rep-verify" class="btn btn-secondary" type="button">${escapeHtml(t('校验完整性'))}</button>` : ''}
        ${isStrip && rep.succeeded && rep.outputPath ? `<button id="rep-open" class="btn btn-primary" type="button">${escapeHtml(t('打开修复包'))}</button>` : ''}
        <button class="btn btn-secondary" type="button" data-close="1">${escapeHtml(t('关闭'))}</button>
      `;

      footer.querySelector('[data-close="1"]').addEventListener('click', () => closeModal());
      document.getElementById('rep-copy')?.addEventListener('click', () => {
        invokeHost('copyText', { text: formatRepairReportText(rep) })
          .then(() => showToast(t('已复制报告')))
          .catch(handleHostError);
      });
      document.getElementById('rep-reveal')?.addEventListener('click', () => {
        invokeHost('revealInExplorer', { path: rep.outputPath }).catch(handleHostError);
      });
      document.getElementById('rep-open')?.addEventListener('click', () => {
        closeModal(false);
        invokeHost('openArchivePath', { path: rep.outputPath }).catch(handleHostError);
      });
      document.getElementById('rep-verify')?.addEventListener('click', async (e) => {
        const btn = e.currentTarget;
        const vBox = document.getElementById('repair-verify-box');
        btn.disabled = true;
        vBox.className = 'alert';
        vBox.textContent = t('正在校验修复包完整性…');
        try {
          const vRep = await invokeHost('verifyRepairedArchive', { path: rep.outputPath, password });
          if (vRep && vRep.passed) {
            vBox.className = 'alert alert-success';
            vBox.textContent = t('全量 CRC 完整性校验通过：共 %d 个文件（%@），耗时 %.2f 秒',
              vRep.testedFilesCount || 0,
              vRep.formattedTotalSize || formatBytes(vRep.totalUncompressedBytes || 0),
              vRep.durationSeconds || 0);
          } else {
            vBox.className = 'alert alert-danger';
            vBox.textContent = (vRep && vRep.rawSummary) || t('未通过');
          }
        } catch (err) {
          vBox.className = 'alert alert-danger';
          vBox.textContent = err.message || String(err);
        } finally {
          btn.disabled = false;
        }
      });
    }

    renderRepairForm();
  }

  // --- 16.4 Settings Modal ---
  async function openSettingsModal() {
    let activeTab = 'explorer';
    let settingsData = { ...appState.settings };
    let shellStatus = { isEnabled: false, statusMessage: '' };
    // 'modern' | 'classic' | 'none' | 'unknown' — the flat (top-level) layout only exists in the classic menu.
    let integrationMode = 'unknown';
    const refreshIntegrationMode = async () => {
      try {
        const res = await invokeHost('integrationState');
        integrationMode = (res && res.explorer && res.explorer.mode) || 'unknown';
      } catch { integrationMode = 'unknown'; }
    };
    let assocPanel = null;
    const destroyAssocPanel = () => {
      if (assocPanel) { assocPanel.destroy(); assocPanel = null; }
    };

    showModal('settings', 'modal-wide modal-settings', `
      <div class="modal-header">
        <h2 class="modal-title">${escapeHtml(t('设置'))}</h2>
        <button class="modal-close" type="button" data-close="1">✕</button>
      </div>
      <div class="modal-body" id="settings-body">
        <div class="preview-loading" style="padding:24px"><div class="spinner"></div></div>
      </div>
      <div class="modal-footer">
        <button class="btn btn-primary" type="button" data-close="1">${escapeHtml(t('完成'))}</button>
      </div>
    `, destroyAssocPanel);
    dom.modalContainer.querySelectorAll('[data-close="1"]').forEach((b) => b.addEventListener('click', () => closeModal()));

    const settingsModalRef = appState.activeModal;
    try {
      const res = await invokeHost('getSettings');
      if (appState.activeModal !== settingsModalRef) return;
      if (res && res.settings) {
        settingsData = { ...settingsData, ...res.settings };
        appState.settings = { ...appState.settings, ...res.settings };
      }
      if (res && res.shellStatus) shellStatus = res.shellStatus;
    } catch {}
    if (appState.activeModal !== settingsModalRef) return;
    await refreshIntegrationMode();
    if (appState.activeModal !== settingsModalRef) return;

    async function patchSettings(partial) {
      settingsData = { ...settingsData, ...partial };
      appState.settings = { ...appState.settings, ...partial };
      if (partial.theme) applyTheme(partial.theme);
      try {
        const res = await invokeHost('updateSettings', partial);
        if (res && res.settings) {
          settingsData = { ...settingsData, ...res.settings };
          appState.settings = { ...appState.settings, ...res.settings };
          if (res.settings.theme) applyTheme(res.settings.theme);
        }
        if (res && res.i18n && res.i18n.strings) {
          currentLang = res.i18n.lang || currentLang;
          i18nStrings = res.i18n.strings;
          applyStaticI18n();
          renderSettingsBody();
        }
      } catch (e) {
        handleHostError(e);
      }
    }

    function renderSettingsBody() {
      const body = document.getElementById('settings-body');
      if (!body) return;
      destroyAssocPanel();

      const pctWidth = Math.round((settingsData.defaultPreviewWidthFraction || 0.40) * 100);
      const curTheme = settingsData.theme || 'light';
      const flatUnavailable = integrationMode === 'modern';
      const menuStyleFlat = settingsData.explorerMenuStyle === 'flat';

      body.innerHTML = `
        <div class="modal-tabs">
          <button class="modal-tab-btn ${activeTab === 'explorer' ? 'active' : ''}" data-tab="explorer" type="button">${escapeHtml(t('资源管理器右键'))}</button>
          <button class="modal-tab-btn ${activeTab === 'assoc' ? 'active' : ''}" data-tab="assoc" type="button">${escapeHtml(t('文件关联'))}</button>
          <button class="modal-tab-btn ${activeTab === 'general' ? 'active' : ''}" data-tab="general" type="button">${escapeHtml(t('常规与解压'))}</button>
        </div>

        ${activeTab === 'assoc' ? `
          <div id="set-assoc-panel"></div>
        ` : activeTab === 'explorer' ? `
          <div class="card-box" style="display:flex;flex-direction:column;gap:10px">
            <div style="display:flex;align-items:center;justify-content:space-between;gap:10px">
              <div style="display:flex;align-items:center;gap:8px">
                <span class="status-dot ${shellStatus.isEnabled ? 'ok' : 'skip'}"></span>
                <strong>${escapeHtml(shellStatus.isEnabled ? t('Windows 资源管理器右键菜单已启用') : t('尚未注册资源管理器右键扩展。'))}</strong>
              </div>
              <button id="set-shell-refresh" class="btn btn-ghost btn-xs" type="button">${escapeHtml(t('刷新状态'))}</button>
            </div>
            ${!shellStatus.isEnabled && shellStatus.statusMessage ? `<div class="form-hint">${escapeHtml(shellStatus.statusMessage)}</div>` : ''}
            <div style="display:flex;gap:8px;flex-wrap:wrap">
              ${shellStatus.isEnabled
                ? `<button id="set-shell-disable" class="btn btn-secondary btn-sm" type="button">${escapeHtml(t('卸载右键菜单'))}</button>`
                : `<button id="set-shell-enable" class="btn btn-primary btn-sm" type="button">${escapeHtml(t('启用右键菜单'))}</button>`}
            </div>
          </div>

          <div class="form-group">
            <span class="form-label">${escapeHtml(t('右键菜单风格'))}</span>
            <div class="radio-cards">
              <label class="radio-card ${!menuStyleFlat ? 'selected' : ''}" data-style="submenu">
                <input type="radio" name="menu-style" value="submenu" ${!menuStyleFlat ? 'checked' : ''} />
                <div>
                  <div class="radio-card-title">${escapeHtml(t('收进一个子菜单（推荐）'))}</div>
                </div>
              </label>
              <label class="radio-card ${menuStyleFlat ? 'selected' : ''} ${flatUnavailable ? 'disabled' : ''}" data-style="flat" ${flatUnavailable ? 'aria-disabled="true"' : ''}>
                <input type="radio" name="menu-style" value="flat" ${menuStyleFlat ? 'checked' : ''} ${flatUnavailable ? 'disabled' : ''} />
                <div>
                  <div class="radio-card-title">${escapeHtml(t('在顶层显示常用操作'))}</div>
                </div>
              </label>
            </div>
            ${flatUnavailable ? `<div class="form-hint">${escapeHtml(t('该布局仅在经典右键菜单中生效。'))}</div>` : ''}
          </div>

          <div class="card-box">
            <label class="checkbox-row">
              <input id="set-detect-disguised" type="checkbox" ${settingsData.detectDisguisedInExplorerMenu !== false ? 'checked' : ''} />
              <span><strong>${escapeHtml(t('在右键菜单中识别伪装成视频或图片的压缩包'))}</strong></span>
            </label>
            <div class="form-hint" style="margin-top:6px;padding-left:23px">
              ${escapeHtml(t('检查 .mp4、.jpg、.png 等文件末尾的数据，发现隐藏的压缩包时在右键菜单中显示解压和浏览选项。'))}
            </div>
          </div>
        ` : `
          <div class="form-group">
            <button id="check-release" class="btn btn-secondary btn-sm">${escapeHtml(t('检查更新'))}</button>
            <div id="release-info" aria-live="polite"></div>
          </div>
          <div class="form-row">
            <div class="form-group">
              <span class="form-label">${escapeHtml(t('主题模式'))}</span>
              <div class="segmented-control" id="set-theme-seg" style="width:100%">
                <button class="seg-btn ${curTheme === 'system' ? 'active' : ''}" style="flex:1" data-theme-val="system" type="button">${escapeHtml(t('跟随系统外观'))}</button>
                <button class="seg-btn ${curTheme === 'light' ? 'active' : ''}" style="flex:1" data-theme-val="light" type="button">${escapeHtml(t('浅色'))}</button>
                <button class="seg-btn ${curTheme === 'dark' ? 'active' : ''}" style="flex:1" data-theme-val="dark" type="button">${escapeHtml(t('深色'))}</button>
              </div>
            </div>
            <div class="form-group">
              <label class="form-label" for="set-lang">${escapeHtml(t('界面语言'))}</label>
              <select id="set-lang" class="form-select">
                <option value="system" ${settingsData.appLanguage === 'system' ? 'selected' : ''}>${escapeHtml(t('跟随系统'))}</option>
                <option value="zh-Hans" ${settingsData.appLanguage === 'zh-Hans' ? 'selected' : ''}>简体中文</option>
                <option value="zh-Hant" ${settingsData.appLanguage === 'zh-Hant' ? 'selected' : ''}>繁體中文</option>
                <option value="en" ${settingsData.appLanguage === 'en' ? 'selected' : ''}>English</option>
                <option value="ja" ${settingsData.appLanguage === 'ja' ? 'selected' : ''}>日本語</option>
                <option value="ko" ${settingsData.appLanguage === 'ko' ? 'selected' : ''}>한국어</option>
                <option value="de" ${settingsData.appLanguage === 'de' ? 'selected' : ''}>Deutsch</option>
                <option value="fr" ${settingsData.appLanguage === 'fr' ? 'selected' : ''}>Français</option>
                <option value="es" ${settingsData.appLanguage === 'es' ? 'selected' : ''}>Español</option>
              </select>
            </div>
          </div>

          <div class="form-group">
            <label class="form-label" for="set-double-click">${escapeHtml(t('双击压缩包时'))}</label>
            <select id="set-double-click" class="form-select">
              <option value="open_ui" ${(settingsData.doubleClickArchiveAction || 'open_ui') === 'open_ui' ? 'selected' : ''}>${escapeHtml(t('打开软件界面浏览'))}</option>
              <option value="smart_extract" ${settingsData.doubleClickArchiveAction === 'smart_extract' ? 'selected' : ''}>${escapeHtml(t('直接智能解压'))}</option>
              <option value="extract_to_folder" ${settingsData.doubleClickArchiveAction === 'extract_to_folder' ? 'selected' : ''}>${escapeHtml(t('直接解压到同名文件夹'))}</option>
            </select>
            <div class="form-hint" style="margin-top:4px">${escapeHtml(t('控制从资源管理器双击压缩包时的默认行为；右键菜单中的「浏览与预览」始终会打开软件界面。'))}</div>
          </div>

          <div class="form-group">
            <label class="form-label" for="set-conflict">${escapeHtml(t('遇到同名文件或文件夹时'))}</label>
            <select id="set-conflict" class="form-select">
              <option value="keep_both" ${settingsData.extractConflictPolicy === 'keep_both' ? 'selected' : ''}>${escapeHtml(t('保留两者（自动重命名）'))}</option>
              <option value="skip" ${settingsData.extractConflictPolicy === 'skip' ? 'selected' : ''}>${escapeHtml(t('跳过已存在文件'))}</option>
              <option value="overwrite" ${settingsData.extractConflictPolicy === 'overwrite' ? 'selected' : ''}>${escapeHtml(t('替换已存在文件'))}</option>
            </select>
          </div>

          <div class="card-box" style="display:flex;flex-direction:column;gap:9px">
            <label class="checkbox-row">
              <input id="set-skip-junk" type="checkbox" ${settingsData.skipMacJunkOnExtract !== false ? 'checked' : ''} />
              <span>${escapeHtml(t('解压时自动跳过 __MACOSX 和 .DS_Store'))}</span>
            </label>
            <label class="checkbox-row">
              <input id="set-reveal" type="checkbox" ${settingsData.revealInExplorerAfterExtract !== false ? 'checked' : ''} />
              <span>${escapeHtml(t('解压完成后在资源管理器中显示结果'))}</span>
            </label>
            <label class="checkbox-row">
              <input id="set-show-sidebar" type="checkbox" ${settingsData.showSidebarByDefault !== false ? 'checked' : ''} />
              <span>${escapeHtml(t('打开压缩包时默认显示左侧目录树'))}</span>
            </label>
            <label class="checkbox-row">
              <input id="set-show-preview" type="checkbox" ${settingsData.showPreviewInspectorByDefault !== false ? 'checked' : ''} />
              <span>${escapeHtml(t('打开压缩包时默认显示右侧快速预览面板'))}</span>
            </label>
            <div class="form-group" style="margin-top:4px">
              <span class="form-label">${escapeHtml(t('缩略图栏显示'))}</span>
              <select id="set-filmstrip-content" class="form-select">
                <option value="images" ${settingsData.filmstripContent === 'images' ? 'selected' : ''}>${escapeHtml(t('仅图片'))}</option>
                <option value="all" ${settingsData.filmstripContent !== 'images' ? 'selected' : ''}>${escapeHtml(t('所有文件'))}</option>
              </select>
              <span class="form-hint">${escapeHtml(t('所有文件：图片、PDF、视频显示画面，文本和代码显示开头几行，每个缩略图都标出文件格式。'))}</span>
            </div>
            <div class="form-group" style="margin-top:4px">
              <span class="form-label">${escapeHtml(t('默认右侧预览宽度'))}</span>
              <div class="range-row">
                <input id="set-preview-width" type="range" min="${Math.round(PREVIEW_MIN * 100)}" max="72" value="${pctWidth}" />
                <span id="set-preview-width-val" class="range-val">${pctWidth}%</span>
              </div>
            </div>
          </div>

          <div class="card-box" style="display:flex;flex-direction:column;gap:10px">
            <div class="form-label">${escapeHtml(t('预览与嵌套临时缓存'))}</div>
            <div style="display:flex;flex-wrap:wrap;gap:8px">
              <button id="set-clear-cache" class="btn btn-secondary btn-sm" type="button">${escapeHtml(t('立即清理'))}</button>
            </div>
            <div class="form-hint">${escapeHtml(t('一次性清理包内看图缓存与嵌套压缩包临时解压目录'))}</div>
          </div>

          <div class="card-box" style="display:flex;align-items:center;justify-content:space-between;gap:12px;flex-wrap:wrap">
            <div style="display:flex;flex-direction:column;gap:2px;min-width:200px;flex:1">
              <div class="form-label">${escapeHtml(t('首次启动引导'))}</div>
              <div class="form-hint">${escapeHtml(t('重新查看文件关联、右键菜单和使用偏好。只读取当前状态，确认前不会更改任何设置。'))}</div>
            </div>
            <button id="set-rerun-onboarding" class="btn btn-secondary btn-sm" type="button">${escapeHtml(t('重新运行首次启动引导'))}</button>
          </div>
        `}
      `;

      body.querySelectorAll('.modal-tab-btn').forEach((btn) => {
        btn.addEventListener('click', () => {
          activeTab = btn.dataset.tab;
          renderSettingsBody();
          body.scrollTop = 0; // a new tab starts at its top, not half-scrolled under the header
        });
      });

      if (activeTab === 'assoc') {
        const host = document.getElementById('set-assoc-panel');
        if (host && window.ParcelOnboarding) {
          assocPanel = window.ParcelOnboarding.createAssociationPanel(host, {
            compact: false,
            initialSelection: (data) => data.formats.filter((f) => f.state === 'associated').map((f) => f.id)
          });
        }
      } else if (activeTab === 'explorer') {
        document.getElementById('set-shell-enable')?.addEventListener('click', async () => {
          try {
            const res = await invokeHost('enableShellExt');
            if (res && res.shellStatus) shellStatus = res.shellStatus;
            if (res && res.message) showToast(res.message);
            await refreshIntegrationMode();
            if (appState.activeModal !== settingsModalRef) return;
            renderSettingsBody();
          } catch (e) { handleHostError(e); }
        });
        document.getElementById('set-shell-disable')?.addEventListener('click', async () => {
          try {
            const res = await invokeHost('disableShellExt');
            if (res && res.shellStatus) shellStatus = res.shellStatus;
            if (res && res.message) showToast(res.message);
            await refreshIntegrationMode();
            if (appState.activeModal !== settingsModalRef) return;
            renderSettingsBody();
          } catch (e) { handleHostError(e); }
        });
        document.getElementById('set-shell-refresh')?.addEventListener('click', async () => {
          try {
            const res = await invokeHost('refreshShellStatus');
            if (res) shellStatus = res;
            await refreshIntegrationMode();
            if (appState.activeModal !== settingsModalRef) return;
            renderSettingsBody();
          } catch (e) { handleHostError(e); }
        });
        body.querySelectorAll('input[name="menu-style"]').forEach((radio) => {
          radio.addEventListener('change', () => {
            if (!radio.checked) return;
            patchSettings({ explorerMenuStyle: radio.value });
            renderSettingsBody();
          });
        });
        document.getElementById('set-detect-disguised')?.addEventListener('change', (e) => {
          patchSettings({ detectDisguisedInExplorerMenu: e.target.checked });
        });
      } else {
        document.getElementById('check-release')?.addEventListener('click', async event => {
          const button = event.currentTarget;
          const info = document.getElementById('release-info');
          button.disabled = true;
          info.textContent = t('正在处理数据…');
          try {
            const release = await invokeHost('checkUpdates');
            info.textContent = 'v' + release.current + ' · ' + t(release.newer ? '发现新版本' : '已是最新版本') + ' · ' + release.tag;
            if (release.newer && release.names.length === 1) info.textContent += ' · ' + t('此版本暂无适用于本机的下载');
            release.names.forEach((name,index) => {
              const link = document.createElement('button');
              link.className = 'path-result';
              link.textContent = name;
              link.onclick = () => invokeHost('releaseLink',{index}).catch(handleHostError);
              info.append(link);
            });
          } catch { info.textContent = t('检查更新失败，请稍后重试'); }
          finally { button.disabled = false; }
        });
        document.getElementById('set-theme-seg')?.querySelectorAll('[data-theme-val]').forEach((b) => {
          b.addEventListener('click', () => {
            patchSettings({ theme: b.dataset.themeVal });
            renderSettingsBody();
          });
        });
        document.getElementById('set-lang')?.addEventListener('change', (e) => {
          patchSettings({ appLanguage: e.target.value });
        });
        document.getElementById('set-double-click')?.addEventListener('change', (e) => {
          patchSettings({ doubleClickArchiveAction: e.target.value });
        });
        document.getElementById('set-conflict')?.addEventListener('change', (e) => {
          patchSettings({ extractConflictPolicy: e.target.value });
        });
        document.getElementById('set-skip-junk')?.addEventListener('change', (e) => {
          patchSettings({ skipMacJunkOnExtract: e.target.checked });
        });
        document.getElementById('set-reveal')?.addEventListener('change', (e) => {
          patchSettings({ revealInExplorerAfterExtract: e.target.checked });
        });
        document.getElementById('set-show-sidebar')?.addEventListener('change', (e) => {
          patchSettings({ showSidebarByDefault: e.target.checked });
        });
        document.getElementById('set-show-preview')?.addEventListener('change', (e) => {
          patchSettings({ showPreviewInspectorByDefault: e.target.checked });
        });
        document.getElementById('set-filmstrip-content')?.addEventListener('change', async (e) => {
          await patchSettings({ filmstripContent: e.target.value });
          refreshFilmstripForSetting();
        });
        const range = document.getElementById('set-preview-width');
        const rangeVal = document.getElementById('set-preview-width-val');
        range?.addEventListener('input', () => {
          rangeVal.textContent = `${range.value}%`;
        });
        range?.addEventListener('change', () => {
          const frac = Number(range.value) / 100;
          patchSettings({ defaultPreviewWidthFraction: frac });
          appState.previewFraction = clampPreviewFraction(frac);
          updatePaneVisibility();
        });
        document.getElementById('set-rerun-onboarding')?.addEventListener('click', () => {
          closeModal();
          window.ParcelOnboarding?.rerun();
        });
        document.getElementById('set-clear-cache')?.addEventListener('click', async () => {
          try {
            const res = await invokeHost('clearCache');
            appState.thumbCache.clear();
            appState.thumbPx.clear();
            appState.thumbFailed.clear();
            appState.thumbLocked.clear();
            cancelPendingThumbnails();
            renderVirtualFilmstripTrack(dom.filmstripBar, dom.filmstripTrack, mainFilmstripState, true);
            if (appState.lightboxOpen) {
              renderVirtualFilmstripTrack(dom.lightboxFilmstripBar, dom.lightboxFilmstripTrack, lightboxFilmstripState, true);
            }
            if (appState.archive.isOpen) {
              renderedRows.entries = null;
              renderFileList();
              scheduleVisibleThumbnailLoad(true);
            }
            showToast((res && res.message) || t('已全部清理'));
          } catch (e) { handleHostError(e); }
        });
      }
    }

    renderSettingsBody();
  }

  // --- 16.5 Integrity Report Modal ---
  function openIntegrityModal(payload = {}) {
    const passed = !!payload.passed;
    const errors = Array.isArray(payload.errors) ? payload.errors : [];
    const totalSize = payload.formattedTotalSize || formatBytes(payload.totalUncompressedBytes || 0);
    const dur = typeof payload.durationSeconds === 'number' ? t('%.2f 秒', payload.durationSeconds) : '—';

    const archiveName = String(payload.archivePath || '').split(/[\\/]/).pop();
    // Same content as the macOS report sheet: outcome, three figures, and errors only when there are any.
    showModal('integrity', '', `
      <div class="modal-header">
        <h2 class="modal-title">${escapeHtml(t('完整性测试结果'))}</h2>
        <button class="modal-close" type="button" data-close="1">✕</button>
      </div>
      <div class="modal-body">
        <div class="alert ${passed ? 'alert-success' : 'alert-danger'}">
          <strong>${escapeHtml(passed ? t('完整性校验通过') : t('检测到压缩包错误'))}</strong>
          ${archiveName ? `<div class="integrity-archive" title="${escapeHtml(payload.archivePath)}">${escapeHtml(archiveName)}</div>` : ''}
        </div>
        <div class="stats-grid stats-grid-3">
          <div class="stat-tile">
            <div class="stat-label">${escapeHtml(t('校验文件数'))}</div>
            <div class="stat-value">${escapeHtml(t('%d 个', payload.testedFilesCount ?? 0))}</div>
          </div>
          <div class="stat-tile">
            <div class="stat-label">${escapeHtml(t('校验数据总量'))}</div>
            <div class="stat-value">${escapeHtml(totalSize)}</div>
          </div>
          <div class="stat-tile">
            <div class="stat-label">${escapeHtml(t('耗时'))}</div>
            <div class="stat-value">${escapeHtml(dur)}</div>
          </div>
        </div>
        ${errors.length > 0 ? `
          <div class="integrity-errors-title">${escapeHtml(t('错误详情（%d 条）', errors.length))}</div>
          <div class="report-list">
            ${errors.map((e) => `<div class="report-row" style="color:var(--danger)">${escapeHtml(e)}</div>`).join('')}
          </div>
        ` : ''}
      </div>
      <div class="modal-footer">
        <button id="int-copy" class="btn btn-secondary" type="button">${escapeHtml(t('复制报告'))}</button>
        <button class="btn btn-primary" type="button" data-close="1">${escapeHtml(t('完成'))}</button>
      </div>
    `);

    dom.modalContainer.querySelectorAll('[data-close="1"]').forEach((b) => b.addEventListener('click', () => closeModal()));
    document.getElementById('int-copy')?.addEventListener('click', () => {
      const text = [
        `ParcelZip Integrity Report`,
        `Archive: ${payload.archivePath || ''}`,
        `Result: ${passed ? 'PASSED' : 'FAILED'}`,
        `Files: ${payload.testedFilesCount ?? 0}`,
        `Total Size: ${totalSize}`,
        `Duration: ${dur}`,
        errors.length ? `Errors:\n${errors.join('\n')}` : ''
      ].filter(Boolean).join('\n');
      invokeHost('copyText', { text }).then(() => showToast(t('已复制报告'))).catch(handleHostError);
    });
  }

  // --- 16.6 Batch Results Modal ---
  function openBatchResultsModal(payload = {}) {
    const items = Array.isArray(payload.items) ? payload.items : (Array.isArray(payload) ? payload : []);
    const okCount = items.filter((i) => i.succeeded).length;
    const skipCount = items.filter((i) => i.skipped).length;
    const failCount = items.filter((i) => !i.succeeded && !i.skipped).length;

    showModal('batchResults', 'modal-wide', `
      <div class="modal-header">
        <h2 class="modal-title">${escapeHtml(payload.title || t('批量操作结果'))}</h2>
        <button class="modal-close" type="button" data-close="1">✕</button>
      </div>
      <div class="modal-body">
        <div class="alert ${failCount === 0 ? 'alert-success' : 'alert-warning'}">
          ${escapeHtml(t('成功 %d 项 · 跳过 %d 项 · 失败 %d 项', okCount, skipCount, failCount))}
        </div>
        <div class="report-list">
          ${items.map((item, idx) => {
            const dotClass = item.succeeded ? 'ok' : (item.skipped ? 'skip' : 'fail');
            const msg = item.errorMessage || item.summary || (item.succeeded ? t('完成') : item.skipped ? t('已跳过') : t('失败'));
            return `
              <div class="report-row">
                <div style="display:flex;align-items:center;gap:8px;min-width:0;flex:1">
                  <span class="status-dot ${dotClass}"></span>
                  <div style="min-width:0;flex:1">
                    <div style="font-weight:600;overflow:hidden;text-overflow:ellipsis;white-space:nowrap">${escapeHtml(fileBaseName(item.archivePath || ''))}</div>
                    <div class="form-hint" style="overflow:hidden;text-overflow:ellipsis;white-space:nowrap">${escapeHtml(msg)}</div>
                  </div>
                </div>
                ${item.outputPath ? `<button class="btn btn-secondary btn-xs" data-reveal="${idx}" type="button">${escapeHtml(t('定位'))}</button>` : ''}
              </div>
            `;
          }).join('')}
        </div>
      </div>
      <div class="modal-footer">
        <button class="btn btn-primary" type="button" data-close="1">${escapeHtml(t('完成'))}</button>
      </div>
    `);

    dom.modalContainer.querySelectorAll('[data-close="1"]').forEach((b) => b.addEventListener('click', () => closeModal()));
    dom.modalContainer.querySelectorAll('[data-reveal]').forEach((b) => {
      b.addEventListener('click', () => {
        const it = items[Number(b.dataset.reveal)];
        if (it && it.outputPath) invokeHost('revealInExplorer', { path: it.outputPath }).catch(handleHostError);
      });
    });
  }

  // --- 16.7 Rename Modal ---
  function openRenameModal(entry) {
    if (!entry || !appState.archive.isEditable) return;
    showModal('rename', 'modal-sm', `
      <div class="modal-header">
        <h2 class="modal-title">${escapeHtml(t('重命名条目'))}</h2>
        <button class="modal-close" type="button" data-close="1">✕</button>
      </div>
      <form id="rename-form">
        <div class="modal-body">
          <div class="form-group">
            <label class="form-label" for="rename-input">${escapeHtml(t('输入新名称'))}</label>
            <input id="rename-input" class="form-input" type="text" value="${escapeHtml(entry.name)}" />
          </div>
        </div>
        <div class="modal-footer">
          <button class="btn btn-secondary" type="button" data-close="1">${escapeHtml(t('取消'))}</button>
          <button class="btn btn-primary" type="submit">${escapeHtml(t('确定'))}</button>
        </div>
      </form>
    `);

    const input = document.getElementById('rename-input');
    dom.modalContainer.querySelectorAll('[data-close="1"]').forEach((b) => b.addEventListener('click', () => closeModal()));
    document.getElementById('rename-form').addEventListener('submit', async (e) => {
      e.preventDefault();
      const newName = input.value.trim();
      if (!newName || newName === entry.name) {
        closeModal(false);
        return;
      }
      closeModal(false);
      try {
        await invokeHost('renameEntry', { entryId: entry.id, newName });
      } catch (err) { handleHostError(err); }
    });

    setTimeout(() => {
      input.focus();
      const dot = entry.isDirectory ? -1 : entry.name.lastIndexOf('.');
      input.setSelectionRange(0, dot > 0 ? dot : entry.name.length);
    }, 30);
  }

  // --- 16.8 Delete Confirmation Modal ---
  function openDeleteConfirmModal(entryIds) {
    if (!entryIds.length || !appState.archive.isEditable) return;
    showModal('delete', 'modal-sm', `
      <div class="modal-header">
        <h2 class="modal-title">${escapeHtml(t('删除选中条目'))}</h2>
        <button class="modal-close" type="button" data-close="1">✕</button>
      </div>
      <div class="modal-body">
        <div>${escapeHtml(t('确定从压缩包中删除选中的 %d 个项目？', entryIds.length))}</div>
        <div class="form-hint">${escapeHtml(t('此操作将直接修改「%@」，无法撤销。', currentArchiveLabel(appState.archive)))}</div>
      </div>
      <div class="modal-footer">
        <button class="btn btn-secondary" type="button" data-close="1">${escapeHtml(t('取消'))}</button>
        <button id="del-confirm-btn" class="btn btn-danger" type="button">${escapeHtml(t('删除'))}</button>
      </div>
    `);

    dom.modalContainer.querySelectorAll('[data-close="1"]').forEach((b) => b.addEventListener('click', () => closeModal()));
    document.getElementById('del-confirm-btn').addEventListener('click', async () => {
      closeModal(false);
      try {
        await invokeHost('deleteEntries', { entryIds });
      } catch (err) { handleHostError(err); }
    });
  }

  function openDropModal({ requestId, count }) {
    const reply = action => invokeHost('resolveDrop', { requestId, action }).catch(handleHostError);
    if (appState.activeModal) return reply('cancel');
    showModal('drop', 'drop-dialog', `
      <div class="modal-header">
        <h2 class="modal-title">${escapeHtml(t('如何处理拖入的 %d 个项目？', count))}</h2>
      </div>
      <div class="modal-body">${escapeHtml(t('你可以将它们直接添加到当前压缩包，或打包成新的压缩包。'))}</div>
      <div class="modal-footer">
        <button type="button" class="btn btn-ghost" data-drop-action="cancel">${escapeHtml(t('取消'))}</button>
        <button type="button" class="btn btn-secondary" data-drop-action="create">${escapeHtml(t('新建压缩包…'))}</button>
        <button type="button" class="btn btn-primary" data-drop-action="add">${escapeHtml(t('添加到当前压缩包'))}</button>
      </div>
    `, () => reply('cancel'));
    dom.modalContainer.querySelectorAll('[data-drop-action]').forEach(button => {
      button.addEventListener('click', () => {
        closeModal(false);
        reply(button.dataset.dropAction);
      });
    });
    dom.modalContainer.querySelector('[data-drop-action="cancel"]').focus();
  }

  function handleOpenDialog(data) {
    if (!data || !data.dialog) return;
    const payload = data.payload || {};
    switch (data.dialog) {
      case 'password': openPasswordModal(payload); break;
      case 'drop': openDropModal(payload); break;
      case 'create': openCreateModal(payload); break;
      case 'repair': openRepairModal(payload); break;
      case 'batchResults': openBatchResultsModal(payload); break;
      case 'integrity': openIntegrityModal(payload); break;
      case 'settings': openSettingsModal(); break;
      default: break;
    }
  }

  function handleHostError(err) {
    if (!err) return;
    const msg = err.message || String(err);
    if (msg === 'WebView2 bridge unavailable') return;
    showToast(msg);
  }

  // Persists settings through the host and mirrors the result locally (theme, language).
  async function saveSettings(partial) {
    const res = await invokeHost('updateSettings', partial);
    if (res && res.settings) {
      appState.settings = { ...appState.settings, ...res.settings };
      if (res.settings.theme) applyTheme(res.settings.theme);
    }
    if (res && res.i18n && res.i18n.strings) {
      currentLang = res.i18n.lang || currentLang;
      i18nStrings = res.i18n.strings;
      applyStaticI18n();
    }
    return res;
  }

  // Narrow surface for onboarding.js (first-run onboarding + file-association panel).
  window.ParcelZipUI = {
    invokeHost,
    t,
    escapeHtml,
    showToast,
    applyTheme,
    handleHostError,
    saveSettings,
    getSettings: () => appState.settings,
    setStableLabel,
    hasActiveModal: () => !!appState.activeModal,
    // Exposed for windows/scripts/test-listing.cjs so the virtual-list test follows the row height.
    fileRowHeight
  };

  // =========================================================================
  // 17. Event Bindings & Keyboard Shortcuts
  // =========================================================================
  function positionFixedMenu(menu, anchorRect, alignRight = false) {
    if (!menu || !anchorRect) return;
    menu.style.left = '0px';
    menu.style.top = '0px';
    menu.style.right = 'auto';
    const mw = menu.offsetWidth || 210;
    const mh = menu.offsetHeight || 200;
    const vw = window.innerWidth || 800;
    const vh = window.innerHeight || 600;
    let left = alignRight ? (anchorRect.right - mw) : anchorRect.left;
    left = Math.max(8, Math.min(vw - mw - 8, Math.round(left)));
    let top = anchorRect.bottom + 5;
    if (top + mh > vh - 8 && anchorRect.top - mh - 5 >= 8) {
      top = anchorRect.top - mh - 5;
    }
    top = Math.max(8, Math.min(vh - Math.min(mh, vh - 16) - 8, Math.round(top)));
    menu.style.left = `${left}px`;
    menu.style.top = `${top}px`;
  }

  function closeDropdowns() {
    dom.extractDropdown.classList.add('hidden');
    dom.btnExtractMenu.setAttribute('aria-expanded', 'false');
    document.getElementById('preview-more-menu')?.classList.add('hidden');
    document.getElementById('btn-preview-more')?.setAttribute('aria-expanded', 'false');
    closeRecentDropdown();
    closeCrumbMenu();
  }

  function closeAllPopovers() {
    closeDropdowns();
    closeDisguisePopover();
    closeContextMenu();
    for (const id of ['view-panel', 'job-panel']) {
      const p = document.getElementById(id);
      if (p && p.matches && p.matches(':popover-open')) {
        try { p.hidePopover(); } catch {}
      }
    }
  }

  const sendSearch = debounce((q) => {
    invokeHost('setSearch', { query: q }).catch(handleHostError);
  }, 120);

  function bindEvents() {
    bindJobs();
    bindViewControls();
    window.addEventListener('resize', () => closeAllPopovers());

    // Event delegation for virtualized file rows (O3)
    const resolveRowTarget = (target) => {
      const row = target?.closest?.('.file-row');
      if (!row || !dom.filelistBody.contains(row)) return null;
      const index = Number(row.dataset.index);
      const entry = findArchiveEntry(row.dataset.id) || (appState.archive.entries || [])[index];
      return entry ? { row, entry, index } : null;
    };
    dom.filelistBody.addEventListener('click', (e) => {
      if (Date.now() < appState.suppressDragClickUntil) return;
      const groupHdr = e.target?.closest?.('.file-group-header');
      if (groupHdr && dom.filelistBody.contains(groupHdr)) {
        if (groupHdr.dataset.groupKey) toggleTypeGroupCollapsed(groupHdr.dataset.groupKey);
        return;
      }
      const hit = resolveRowTarget(e.target);
      if (!hit) return;
      handleRowClick(e, hit.entry, hit.index);
    });
    dom.filelistBody.addEventListener('dblclick', (e) => {
      const hit = resolveRowTarget(e.target);
      if (!hit) return;
      e.preventDefault();
      handleRowDoubleClick(hit.entry);
    });
    dom.contextMenu.addEventListener('keydown', onContextMenuKeyDown);
    // A menu left hanging over rows that scrolled away points at the wrong items.
    dom.filelistBody.addEventListener('scroll', () => {
      if (!dom.contextMenu.classList.contains('hidden') && dom.filelistBody.scrollTop !== contextMenuScrollTop) closeContextMenu();
    }, { passive: true });
    dom.filelistBody.addEventListener('keydown', (e) => {
      if (e.key !== 'ContextMenu' && !(e.shiftKey && e.key === 'F10')) return;
      if (e.ctrlKey || e.metaKey || e.altKey) return;
      e.preventDefault();
      openContextMenuFromKeyboard();
    });
    dom.filelistBody.addEventListener('contextmenu', (e) => {
      const hit = resolveRowTarget(e.target);
      // Keyboard-invoked contextmenu events target the list itself, not a row.
      if (!hit && e.target === dom.filelistBody) {
        e.preventDefault();
        if (dom.contextMenu.classList.contains('hidden')) openContextMenuFromKeyboard();
        return;
      }
      if (!hit) return;
      e.preventDefault();
      if (!appState.selectedIds.has(hit.entry.id)) {
        selectSingleEntry(hit.entry.id, hit.index, true);
      }
      openContextMenu(e.clientX, e.clientY, hit.entry);
    });

    // Native Win32 deferred OLE drag-out via pointer threshold (bypasses HTML5 dragstart capture conflicts)
    const startPointerDragTracker = (startEvent, onThresholdReached) => {
      if (startEvent.button !== 0 || startEvent.pointerType === 'touch' || appState.activeModal) return;
      const startX = startEvent.clientX;
      const startY = startEvent.clientY;
      const pointerId = startEvent.pointerId;
      let settled = false;

      const cleanup = () => {
        if (settled) return;
        settled = true;
        window.removeEventListener('pointermove', onMove, true);
        window.removeEventListener('pointerup', cleanup, true);
        window.removeEventListener('pointercancel', cleanup, true);
        window.removeEventListener('blur', cleanup);
      };

      const onMove = (moveEvent) => {
        if (settled || moveEvent.pointerId !== pointerId) return;
        if ((moveEvent.buttons & 1) === 0) {
          cleanup();
          return;
        }
        if (Math.hypot(moveEvent.clientX - startX, moveEvent.clientY - startY) < 5) return;
        cleanup();
        appState.suppressDragClickUntil = Date.now() + 350;
        onThresholdReached();
      };

      window.addEventListener('pointermove', onMove, true);
      window.addEventListener('pointerup', cleanup, true);
      window.addEventListener('pointercancel', cleanup, true);
      window.addEventListener('blur', cleanup);
    };

    dom.filelistBody.addEventListener('pointerdown', (e) => {
      const hit = resolveRowTarget(e.target);
      if (!hit) return;
      startPointerDragTracker(e, () => {
        if (!appState.selectedIds.has(hit.entry.id)) {
          selectSingleEntry(hit.entry.id, hit.index, false);
        }
        triggerDragOut();
      });
    });

    dom.dirTree.addEventListener('pointerdown', (e) => {
      if (e.target?.closest?.('.tree-caret')) return;
      const row = e.target?.closest?.('.tree-row:not(.tree-ancestor)');
      if (!row || !dom.dirTree.contains(row)) return;
      const dirPath = row.dataset.path || '';
      startPointerDragTracker(e, () => {
        triggerDirectoryDragOut(dirPath);
      });
    });

    dom.dirTree.addEventListener('click', (e) => {
      if (Date.now() < appState.suppressDragClickUntil) {
        e.stopPropagation();
        e.preventDefault();
      }
    }, true);

    // Sidebar directory tree keyboard navigation
    dom.dirTree.addEventListener('keydown', (e) => {
      const row = e.target?.closest?.('.tree-row');
      if (!row) return;
      const rows = [...dom.dirTree.querySelectorAll('.tree-row')];
      const idx = rows.indexOf(row);
      if (idx < 0) return;
      if (e.key === 'ArrowDown') {
        e.preventDefault();
        rows[Math.min(rows.length - 1, idx + 1)]?.focus();
      } else if (e.key === 'ArrowUp') {
        e.preventDefault();
        rows[Math.max(0, idx - 1)]?.focus();
      } else if (e.key === 'ArrowRight') {
        e.preventDefault();
        const path = row.dataset.path;
        if (row.dataset.hasChildren === '1' && !appState.expandedDirs.has(path)) {
          appState.expandedDirs.add(path);
          pendingTreeToggle = { path, expanding: true };
          renderSidebarTree();
          dom.dirTree.querySelector(`.tree-row[data-path="${CSS.escape(path)}"]`)?.focus();
        } else if (idx + 1 < rows.length) {
          rows[idx + 1].focus();
        }
      } else if (e.key === 'ArrowLeft') {
        e.preventDefault();
        const path = row.dataset.path;
        if (row.dataset.hasChildren === '1' && appState.expandedDirs.has(path)) {
          collapseTreeNode(row, path);
        } else {
          const depth = Number(row.dataset.depth || 0);
          for (let j = idx - 1; j >= 0; j--) {
            if (Number(rows[j].dataset.depth || 0) < depth) {
              rows[j].focus();
              break;
            }
          }
        }
      } else if (e.key === 'Enter' || e.key === ' ') {
        e.preventDefault();
        row.click();
      }
    });

    dom.filelistBody.addEventListener('scroll', scheduleFileListUpdate, { passive: true });
    if (typeof ResizeObserver !== 'undefined') new ResizeObserver(() => {
      // The header sits outside the scrolling rows. Match their usable width even
      // when filtering removes the scrollbar or Windows uses overlay scrollbars.
      const gutter = dom.filelistBody.offsetWidth - dom.filelistBody.clientWidth;
      dom.filelistHeader.style.setProperty('--list-gutter', gutter + 'px');
      // Skip mid-flight grid reflow while a pane slide animation is running; animatePane.onfinish
      // runs a single smooth FLIP reflow once the final width settles (prevents multi-step flicker).
      if (browserView.mode === 'grid' && isPaneAnimating()) return;
      scheduleFileListUpdate();
      if (browserView.mode === 'grid' && renderedRows.columns !== gridMetrics().columns) {
        const i = entryPositions.get(appState.primarySelectedId);
        const top = Math.floor(i / renderedRows.columns) * gridMetrics().height;
        if (top + gridMetrics().height > dom.filelistBody.scrollTop &&
            top < dom.filelistBody.scrollTop + dom.filelistBody.clientHeight) scrollEntryRowIntoView(appState.primarySelectedId);
      }
    }).observe(dom.filelistBody);
    dom.filmstripTrack?.addEventListener('scroll', () => { updateFilmstripFade(dom.filmstripTrack); scheduleFilmstripRender(false); }, { passive: true });
    dom.lightboxFilmstripTrack?.addEventListener('scroll', () => { updateFilmstripFade(dom.lightboxFilmstripTrack); scheduleFilmstripRender(true); }, { passive: true });
    if (typeof ResizeObserver !== 'undefined') {
      if (dom.filmstripTrack) new ResizeObserver(() => scheduleFilmstripRender(false)).observe(dom.filmstripTrack);
      [dom.filmstripTrack, dom.lightboxFilmstripTrack].forEach((trk) => trk?.addEventListener('wheel', (e) => {
        if (Math.abs(e.deltaY) <= Math.abs(e.deltaX)) return;
        e.preventDefault();
        trk.scrollLeft += e.deltaMode === 1 ? e.deltaY * 16 : e.deltaY;
      }, { passive: false }));
      if (dom.lightboxFilmstripTrack) new ResizeObserver(() => scheduleFilmstripRender(true)).observe(dom.lightboxFilmstripTrack);
    }
    document.querySelector('.pathbar .search-box')?.addEventListener('mousedown', (e) => {
      if (e.target !== dom.searchInput && !e.target.closest('button')) { e.preventDefault(); dom.searchInput.focus(); }
    });

    // Frameless Titlebar Drag & Double-Click Maximize
    dom.titlebar.addEventListener('mousedown', (e) => {
      if (e.button !== 0) return;
      if (e.target.closest('button, input, select, a, .crumb-btn, .dropdown-menu')) return;
      invokeHost('windowStartDrag').catch(() => {});
    });
    dom.titlebar.addEventListener('dblclick', (e) => {
      if (e.target.closest('button, input, select, a, .crumb-btn, .dropdown-menu')) return;
      invokeHost('windowToggleMaximize').catch(() => {});
    });

    // Window caption controls
    dom.winMin.addEventListener('click', () => invokeHost('windowMinimize').catch(() => {}));
    dom.winMax.addEventListener('click', () => invokeHost('windowToggleMaximize').catch(() => {}));
    dom.winClose.addEventListener('click', () => invokeHost('windowClose').catch(() => {}));

    // Titlebar badges & buttons
    dom.polyglotBadgeBtn.addEventListener('click', toggleDisguisePopover);
    // Top-right Task Center button (fixed across Welcome & Workspace; uses native popovertarget="job-panel")
    const jobsBtn = document.getElementById('btn-jobs-top');
    const jobPanel = document.getElementById('job-panel');
    jobPanel?.addEventListener('beforetoggle', (ev) => {
      if (ev.newState !== 'open' || !jobsBtn) return;
      const r = jobsBtn.getBoundingClientRect();
      const panelW = Math.min(340, window.innerWidth - 16);
      const left = Math.max(8, Math.min(window.innerWidth - panelW - 8, Math.round(r.right - panelW)));
      jobPanel.style.inset = `${Math.round(r.bottom + 6)}px auto auto ${left}px`;
    });
    document.getElementById('btn-clear-selection')?.addEventListener('click', () => {
      if (appState.primarySelectedId) {
        const idx = entryPositions.get(appState.primarySelectedId) ?? -1;
        selectSingleEntry(appState.primarySelectedId, idx, false);
      } else {
        appState.selectedIds.clear();
        updateSelectionUI();
      }
    });
    document.getElementById('btn-sel-delete')?.addEventListener('click', () => {
      if (appState.archive.isEditable && appState.selectedIds.size > 0) {
        openDeleteConfirmModal(Array.from(appState.selectedIds));
      }
    });
    dom.disguisePopover.addEventListener('click', (e) => e.stopPropagation());
    document.addEventListener('click', closeDisguisePopover);
    dom.btnExtractTo?.addEventListener('click', () => {
      closeAllPopovers();
      invokeHost('extractArchive', { mode: 'custom' }).catch(handleHostError);
    });
    if (dom.statusCommentBtn) dom.statusCommentBtn.addEventListener('click', () => openCommentModal());
    dom.btnThemeToggle.addEventListener('click', () => {
      const currentEff = resolveEffectiveTheme(appState.settings.theme);
      const next = currentEff === 'dark' ? 'light' : 'dark';
      applyTheme(next);
      invokeHost('updateSettings', { theme: next }).catch(() => {});
    });
    dom.btnSettings.addEventListener('click', () => openSettingsModal());

    // Welcome buttons
    dom.welcomeOpenBtn.addEventListener('click', () => invokeHost('openArchivePicker', { newWindow: false }).catch(handleHostError));
    dom.welcomeNewBtn.addEventListener('click', () => openCreateModal());
    dom.welcomeRepairBtn.addEventListener('click', () => openRepairModal());

    // Toolbar buttons
    dom.btnToggleSidebar.addEventListener('click', () => {
      appState.sidebarVisible = !appState.sidebarVisible;
      if (appState.sidebarVisible && appState.activePreset === 'focus') appState.activePreset = '';
      updatePaneVisibility({ animate: true });
    });
    dom.btnTogglePreview.addEventListener('click', togglePreviewPane);
    dom.btnNavUp.addEventListener('click', () => invokeHost('navigateUp').catch(handleHostError));
    dom.btnOpen.addEventListener('click', (e) => {
      invokeHost('openArchivePicker', { newWindow: e.shiftKey }).catch(handleHostError);
    });
    dom.btnNew.addEventListener('click', () => openCreateModal());
    dom.btnAddFiles.addEventListener('click', () => invokeHost('addFilesToArchive').catch(handleHostError));
    dom.btnDeleteEntries?.addEventListener('click', () => {
      if (appState.archive.isEditable && appState.selectedIds.size > 0) {
        openDeleteConfirmModal(Array.from(appState.selectedIds));
      }
    });
    dom.btnTest.addEventListener('click', () => invokeHost('testIntegrity').catch(handleHostError));
    dom.btnRepair.addEventListener('click', () => openRepairModal());
    dom.btnQuickRecursive.addEventListener('click', () => invokeHost('extractArchive', { mode: 'recursive' }).catch(handleHostError));
    dom.btnNestedExtractAll?.addEventListener('click', () => invokeHost('extractArchive', { mode: 'recursive' }).catch(handleHostError));
    dom.btnNestedOpen?.addEventListener('click', () => {
      const entryId = dom.nestedBanner?.dataset.entryId;
      if (entryId) drillIntoEntry(entryId);
    });

    // Extract split button
    document.getElementById('extract-picked').onclick = () => {
      const entryIds = [...appState.selectedIds];
      if (entryIds.length) invokeHost('extractEntries', {entryIds}).catch(handleHostError);
    };
    dom.btnExtractPrimary.addEventListener('click', () => {
      closeDropdowns();
      invokeHost('extractArchive', { mode: 'smart' }).catch(handleHostError);
    });
    // Preview "…" menu (macOS PreviewInspectorView header menu)
    const moreBtn = document.getElementById('btn-preview-more');
    const moreMenu = document.getElementById('preview-more-menu');
    moreBtn?.addEventListener('click', (e) => {
      e.stopPropagation();
      const willOpen = moreMenu.classList.contains('hidden');
      closeContextMenu();
      dom.extractDropdown.classList.add('hidden');
      if (willOpen) {
        const hasEntry = !!appState.primarySelectedId && !findArchiveEntry(appState.primarySelectedId)?.isDirectory;
        moreMenu.querySelector('[data-more="lightbox"]').disabled = !hasEntry || dom.btnPreviewLightbox.classList.contains('hidden');
        moreMenu.querySelector('[data-more="external"]').disabled = !hasEntry || dom.btnPreviewExternal.classList.contains('hidden');
        moreMenu.querySelector('[data-more="extract"]').disabled = !appState.primarySelectedId || dom.btnPreviewExtract.classList.contains('hidden');
        const focused = !appState.sidebarVisible;
        document.getElementById('more-focus-label').textContent = focused ? t('恢复三栏布局') : t('隐藏侧边栏 · 专注看图');
        moreMenu.querySelectorAll('[data-filmstrip]').forEach((b) => {
          const on = b.dataset.filmstrip === (filmstripShowsAllFiles() ? 'all' : 'images');
          b.classList.toggle('active', on);
          b.setAttribute('aria-checked', String(on));
        });
      }
      moreMenu.classList.toggle('hidden', !willOpen);
      moreBtn.setAttribute('aria-expanded', String(willOpen));
      if (willOpen) positionFixedMenu(moreMenu, moreBtn.getBoundingClientRect(), true);
    });
    moreMenu?.querySelectorAll('[data-more]').forEach((item) => item.addEventListener('click', () => {
      closeDropdowns();
      switch (item.dataset.more) {
        case 'lightbox': openLightbox(); break;
        case 'external': dom.btnPreviewExternal.click(); break;
        case 'extract': dom.btnPreviewExtract.click(); break;
        case 'focus':
          // macOS onToggleExpandedLayout: hide the sidebar and widen the preview, or restore.
          if (appState.sidebarVisible) {
            applyLayoutPreset('focus');
          } else {
            appState.sidebarVisible = true;
            appState.activePreset = '';
            appState.previewFraction = clampPreviewFraction(defaultPreviewFraction());
            updatePaneVisibility({ animate: true });
          }
          break;
      }
    }));
    moreMenu?.querySelectorAll('.seg-btn').forEach((b) => b.addEventListener('click', () => closeDropdowns()));
    moreMenu?.querySelectorAll('[data-filmstrip]').forEach((b) => b.addEventListener('click', async () => {
      closeDropdowns();
      if ((filmstripShowsAllFiles() ? 'all' : 'images') === b.dataset.filmstrip) return;
      appState.settings = { ...appState.settings, filmstripContent: b.dataset.filmstrip };
      refreshFilmstripForSetting();
      try { await saveSettings({ filmstripContent: b.dataset.filmstrip }); } catch (e) { handleHostError(e); }
    }));

    dom.btnExtractMenu.addEventListener('click', (e) => {
      e.stopPropagation();
      const willOpen = dom.extractDropdown.classList.contains('hidden');
      closeContextMenu();
      document.getElementById('preview-more-menu')?.classList.add('hidden');
      document.getElementById('btn-preview-more')?.setAttribute('aria-expanded', 'false');
      const st = appState.archive;
      document.getElementById('extract-destination').textContent = [st.archiveDirectory,
        st.canQuickRecursiveUnpack && t('仅含一个内层包时会逐层展开，最终大小未知')].filter(Boolean).join('\n');
      dom.extractDropdown.classList.toggle('hidden', !willOpen);
      dom.btnExtractMenu.setAttribute('aria-expanded', String(willOpen));
      if (willOpen) {
        const wrapRect = document.getElementById('extract-split-wrap')?.getBoundingClientRect() || dom.btnExtractMenu.getBoundingClientRect();
        positionFixedMenu(dom.extractDropdown, wrapRect, false);
      }
    });
    dom.extractDropdown.querySelectorAll('[data-extract]').forEach((item) => {
      item.addEventListener('click', () => {
        const mode = item.dataset.extract;
        closeDropdowns();
        if (mode === 'selected') {
          const ids = Array.from(appState.selectedIds);
          if (ids.length) invokeHost('extractEntries', { entryIds: ids }).catch(handleHostError);
        } else {
          invokeHost('extractArchive', { mode }).catch(handleHostError);
        }
      });
    });

    // Search (expandable icon -> input field)
    const searchBoxEl = document.getElementById('search-box');
    const openSearchBox = () => {
      if (!searchBoxEl) return;
      searchBoxEl.classList.add('open');
      dom.searchInput.focus();
      dom.searchInput.select();
    };
    const closeSearchBox = (clearText = true) => {
      if (clearText && dom.searchInput.value) {
        sendSearch.cancel();
        dom.searchInput.value = '';
        invokeHost('setSearch', { query: '' }).catch(handleHostError);
      }
      if (!dom.searchInput.value) searchBoxEl?.classList.remove('open');
    };
    document.getElementById('btn-search-expand')?.addEventListener('click', openSearchBox);
    dom.searchInput.addEventListener('input', () => {
      const q = dom.searchInput.value;
      if (q) searchBoxEl?.classList.add('open');
      sendSearch(q);
    });
    dom.searchInput.addEventListener('blur', () => {
      if (!dom.searchInput.value.trim()) searchBoxEl?.classList.remove('open');
    });
    dom.btnSearchClear.addEventListener('mousedown', (e) => e.preventDefault());
    dom.btnSearchClear.addEventListener('click', () => {
      closeSearchBox(true);
      dom.filelistBody?.focus({ preventScroll: true });
    });

    // Codepage
    dom.codepageSelect.addEventListener('change', () => {
      invokeHost('setCodePage', { codePage: dom.codepageSelect.value }).catch(handleHostError);
    });

    // Layout Presets
    dom.layoutPresets.querySelectorAll('.seg-btn').forEach((btn) => {
      btn.addEventListener('click', () => applyLayoutPreset(btn.dataset.preset));
    });

    // Sortable Column Headers & Right-Click Column Picker
    dom.filelistHeader.querySelectorAll('.col-header').forEach((btn) => {
      btn.addEventListener('click', () => {
        invokeHost('setSort', { column: btn.dataset.sort }).catch(handleHostError);
      });
    });
    dom.filelistHeader.addEventListener('contextmenu', (e) => {
      e.preventDefault();
      openColumnContextMenu(e.clientX, e.clientY);
    });

    // Preview Header Actions
    dom.btnPreviewPrev?.addEventListener('click', () => stepPreviewEntry(-1));
    dom.btnPreviewNext?.addEventListener('click', () => stepPreviewEntry(1));
    dom.btnZoomIn.addEventListener('click', () => inlineZoomCtrl && inlineZoomCtrl.stepZoom(ZOOM_STEP));
    dom.btnZoomOut.addEventListener('click', () => inlineZoomCtrl && inlineZoomCtrl.stepZoom(1 / ZOOM_STEP));
    dom.btnZoomReset.addEventListener('click', () => inlineZoomCtrl && inlineZoomCtrl.toggleFitOneToOne());

    dom.btnPreviewModeToggle.addEventListener('click', () => {
      if (!appState.previewData) return;
      appState.previewRawMode = !appState.previewRawMode;
      renderPreviewContent(appState.previewData, dom.previewStage, false);
    });
    dom.btnPreviewCopy.addEventListener('click', () => {
      if (!appState.previewData) return;
      const copyStr = typeof appState.previewData.text === 'string'
        ? appState.previewData.text
        : (typeof appState.previewData.hexText === 'string' ? appState.previewData.hexText : '');
      if (!copyStr) return;
      invokeHost('copyText', { text: copyStr })
        .then(() => showToast(t('已复制文本')))
        .catch(handleHostError);
    });
    dom.btnPreviewLightbox.addEventListener('click', () => openLightbox());
    dom.btnPreviewExternal.addEventListener('click', () => {
      if (appState.primarySelectedId) invokeHost('openExternal', { entryId: appState.primarySelectedId }).catch(handleHostError);
    });
    dom.btnPreviewExtract.addEventListener('click', () => {
      if (appState.primarySelectedId) invokeHost('extractEntries', { entryIds: [appState.primarySelectedId] }).catch(handleHostError);
    });

    // Progress Cancel
    dom.btnProgressCancel.addEventListener('click', () => invokeHost('cancelTask').catch(() => {}));

    // Lightbox Controls
    dom.lbClose.addEventListener('click', closeLightbox);
    dom.lbPrev.addEventListener('click', () => stepLightbox(-1));
    dom.lbNext.addEventListener('click', () => stepLightbox(1));
    dom.lbZoomIn.addEventListener('click', () => lightboxZoomCtrl && lightboxZoomCtrl.stepZoom(ZOOM_STEP));
    dom.lbZoomOut.addEventListener('click', () => lightboxZoomCtrl && lightboxZoomCtrl.stepZoom(1 / ZOOM_STEP));
    dom.lbZoomReset.addEventListener('click', () => lightboxZoomCtrl && lightboxZoomCtrl.toggleFitOneToOne());
    dom.lbModeToggle?.addEventListener('click', () => {
      if (!appState.previewData) return;
      appState.previewRawMode = !appState.previewRawMode;
      renderLightboxContent(appState.previewData);
      renderPreviewContent(appState.previewData, dom.previewStage, false);
    });
    dom.lbExternal.addEventListener('click', () => {
      if (appState.primarySelectedId) invokeHost('openExternal', { entryId: appState.primarySelectedId }).catch(handleHostError);
    });
    dom.lbExtract.addEventListener('click', () => {
      if (appState.primarySelectedId) invokeHost('extractEntries', { entryIds: [appState.primarySelectedId] }).catch(handleHostError);
    });
    dom.lightboxStage.addEventListener('click', (e) => {
      if (e.target === dom.lightboxStage) closeLightbox();
    });

    // Global clicks dismiss popovers
    document.addEventListener('click', (e) => {
      if (!e.target.closest('#extract-split-wrap') && !e.target.closest('.preview-more-wrap') && !e.target.closest('#recent-menu-wrap')) closeDropdowns();
      if (!e.target.closest('#context-menu')) closeContextMenu();
    });
    // Only read-only report dialogs close from the backdrop. Dialogs that take input or ask for a
    // decision (create, rename, comment, settings, password, delete, drop…) shake instead, so a
    // stray click never throws away what the user typed.
    const BACKDROP_DISMISSIBLE_MODALS = new Set(['integrity', 'batchResults']);
    dom.modalBackdrop.addEventListener('mousedown', (e) => {
      if (e.target !== dom.modalBackdrop || !appState.activeModal) return;
      if (BACKDROP_DISMISSIBLE_MODALS.has(appState.activeModal.type)) closeModal(true);
      else shakeModal();
    });

    // Keyboard Shortcuts
    document.addEventListener('keydown', (e) => {
      const tag = (e.target && e.target.tagName) ? e.target.tagName.toLowerCase() : '';
      const isTyping = tag === 'input' || tag === 'textarea' || tag === 'select' || (e.target && e.target.isContentEditable);

      // Focus trap for active modal or lightbox
      if (e.key === 'Tab') {
        if (appState.activeModal) { trapFocusInContainer(dom.modalContainer, e); return; }
        if (appState.lightboxOpen) { trapFocusInContainer(dom.lightbox, e); return; }
      }

      // Escape closes top-most overlay
      if (e.key === 'Escape') {
        const moreMenu = document.getElementById('preview-more-menu');
        const hasCrumb = !!document.querySelector('.crumb-menu');
        const openPopover = ['view-panel', 'job-panel'].map(id => document.getElementById(id)).find(p => p && p.matches && p.matches(':popover-open'));
        if (!dom.contextMenu.classList.contains('hidden')) { closeContextMenu(); return; }
        const recentDd = document.getElementById('recent-dropdown');
        if (!dom.extractDropdown.classList.contains('hidden') || (moreMenu && !moreMenu.classList.contains('hidden')) || (recentDd && !recentDd.classList.contains('hidden')) || hasCrumb) {
          closeDropdowns();
          return;
        }
        if (openPopover) { try { openPopover.hidePopover(); } catch {} return; }
        if (appState.activeModal) { closeModal(true); return; }
        if (appState.lightboxOpen) { closeLightbox(); return; }
        if (e.target === dom.searchInput) {
          if (dom.searchInput.value) {
            sendSearch.cancel();
            dom.searchInput.value = '';
            invokeHost('setSearch', { query: '' }).catch(() => {});
          }
          document.getElementById('search-box')?.classList.remove('open');
          dom.searchInput.blur();
          dom.filelistBody?.focus({ preventScroll: true });
        }
        return;
      }

      // Block global Ctrl/Cmd shortcuts while a modal (especially password prompt) is active
      if (appState.activeModal) return;

      // Ctrl/Cmd shortcuts
      if (e.ctrlKey || e.metaKey) {
        const k = e.key.toLowerCase();
        if (k === 'o' && !e.altKey) {
          e.preventDefault();
          if (appState.lightboxOpen) closeLightbox();
          invokeHost('openArchivePicker', { newWindow: e.shiftKey }).catch(handleHostError);
          return;
        }
        // The lightbox owns the keyboard: Ctrl+F/N/, and the pane toggles must not act on the
        // window underneath. Ctrl +/−/0 zoom the image instead of the WebView.
        if (appState.lightboxOpen) {
          if (!e.altKey && lightboxZoomKey(e)) e.preventDefault();
          else if (['f', 'n', ',', 's', 'p'].includes(k)) e.preventDefault();
          return;
        }
        if (k === 'n' && !e.shiftKey && !e.altKey) {
          e.preventDefault();
          openCreateModal();
          return;
        }
        if (k === 'f' && !e.altKey) {
          e.preventDefault();
          if (appState.archive.isOpen) {
            document.getElementById('search-box')?.classList.add('open');
            dom.searchInput.focus();
            dom.searchInput.select();
          }
          return;
        }
        if (k === ',' && !e.altKey) {
          e.preventDefault();
          openSettingsModal();
          return;
        }
        if (e.altKey && k === 's') {
          e.preventDefault();
          if (appState.archive.isOpen) {
            appState.sidebarVisible = !appState.sidebarVisible;
            updatePaneVisibility({ animate: true });
          }
          return;
        }
        if (e.altKey && k === 'p') {
          e.preventDefault();
          if (appState.archive.isOpen) togglePreviewPane();
          return;
        }
        if (k === 'a' && !isTyping && appState.archive.isOpen && !appState.activeModal && !appState.lightboxOpen && !e.target?.closest?.('#preview-pane')) {
          e.preventDefault();
          appState.selectedIds.clear();
          (appState.archive.entries || []).forEach((ent) => appState.selectedIds.add(ent.id));
          updateSelectionUI();
          return;
        }
      }

      if (appState.activeModal) return;

      // Lightbox navigation
      if (appState.lightboxOpen) {
        if (!e.altKey && !isTyping && lightboxZoomKey(e)) {
          e.preventDefault();
          return;
        }
        if ((e.key === ' ' || e.code === 'Space') && tag !== 'video' && tag !== 'audio' && tag !== 'button') {
          e.preventDefault();
          closeLightbox();
          return;
        }
        if (e.key === 'ArrowLeft' || e.key === 'ArrowUp') {
          e.preventDefault();
          stepLightbox(-1);
          return;
        }
        if (e.key === 'ArrowRight' || e.key === 'ArrowDown') {
          e.preventDefault();
          stepLightbox(1);
          return;
        }
        return;
      }

      if (isTyping || !appState.archive.isOpen) return;

      const isInteractiveControl = tag === 'button' || tag === 'a' || tag === 'summary' || tag === 'video' || tag === 'audio';
      const inListContext = !isInteractiveControl && (!e.target || e.target === document.body || e.target === dom.filelistBody || !!e.target.closest?.('#filelist-body'));

      // Alt+ArrowUp or Backspace: navigate up
      if ((e.altKey && e.key === 'ArrowUp') || (e.key === 'Backspace' && !e.ctrlKey && !e.metaKey && !e.altKey && inListContext)) {
        e.preventDefault();
        if (appState.archive.canNavigateUp) invokeHost('navigateUp').catch(handleHostError);
        return;
      }

      // Space: open Lightbox (only from file list / gallery, never hijacking buttons or media controls)
      if ((e.key === ' ' || e.code === 'Space') && !e.ctrlKey && !e.metaKey && !e.altKey) {
        const allowSpace = inListContext || (browserView.mode === 'gallery' && !isInteractiveControl);
        if (allowSpace && appState.primarySelectedId) {
          e.preventDefault();
          openLightbox();
        }
        return;
      }

      if (browserView.mode === 'gallery' && !isInteractiveControl && ['ArrowLeft', 'ArrowRight', 'ArrowUp', 'ArrowDown'].includes(e.key)) {
        e.preventDefault();
        stepPreviewEntry(['ArrowLeft', 'ArrowUp'].includes(e.key) ? -1 : 1);
        return;
      }

      // File list navigation: Arrows, Home, End, PageUp, PageDown
      const isNavKey = e.key === 'ArrowDown' || e.key === 'ArrowUp' || e.key === 'Home' || e.key === 'End' ||
        e.key === 'PageUp' || e.key === 'PageDown' || (browserView.mode === 'grid' && ['ArrowLeft', 'ArrowRight'].includes(e.key));
      if (isNavKey && inListContext) {
        e.preventDefault();
        const entries = appState.archive.entries || [];
        if (!entries.length) return;
        const { columns, height } = gridMetrics();
        const pageStep = Math.max(1, Math.floor(dom.filelistBody.clientHeight / height)) * columns;
        const cur = entryPositions.get(appState.primarySelectedId) ?? -1;
        const idx = nextVisibleEntryIndex(entries, cur, e.key, columns, pageStep);
        if (idx < 0) return;
        const target = entries[idx];
        handleRowClick(e, target, idx);
        scrollEntryRowIntoView(target.id);
        return;
      }

      // Enter
      if (e.key === 'Enter' && inListContext && appState.primarySelectedId) {
        e.preventDefault();
        const entry = findArchiveEntry(appState.primarySelectedId);
        if (entry) handleRowDoubleClick(entry);
        return;
      }

      // F2 Rename
      if (e.key === 'F2' && appState.archive.isEditable && appState.selectedIds.size === 1) {
        e.preventDefault();
        const entry = findArchiveEntry(appState.primarySelectedId);
        if (entry) openRenameModal(entry);
        return;
      }

      // Delete
      if (e.key === 'Delete' && inListContext && appState.archive.isEditable && appState.selectedIds.size > 0) {
        e.preventDefault();
        openDeleteConfirmModal(Array.from(appState.selectedIds));
      }
    });
  }

  // =========================================================================
  // 18. WebView2 Host Message Listener & Boot
  // =========================================================================
  function updateMaximizedUI(maximized) {
    appState.maximized = !!maximized;
    dom.winMaxIcon.classList.toggle('hidden', appState.maximized);
    dom.winRestoreIcon.classList.toggle('hidden', !appState.maximized);
  }

  function setupHostListener() {
    if (!hasWebViewBridge()) return;
    window.chrome.webview.addEventListener('message', (e) => {
      let msg = e.data;
      if (typeof msg === 'string') {
        try { msg = JSON.parse(msg); } catch { return; }
      }
      if (!msg || typeof msg !== 'object') return;

      if (msg.type === 'response') {
        const pending = pendingRequests.get(msg.id);
        if (!pending) return;
        pendingRequests.delete(msg.id);
        if (msg.ok) pending.resolve(msg.data);
        else pending.reject(new Error(msg.error || 'Operation failed'));
        return;
      }

      if (msg.type === 'event') {
        switch (msg.event) {
          case 'listingChunk':
            receiveListingChunk(msg.data);
            break;
          case 'state':
            handleStateUpdate(msg.data);
            break;
          case 'refreshLockedPreview':
            if (appState.previewData?.kind === 'locked' &&
                appState.previewData.entryId === appState.primarySelectedId) {
              loadEntryPreview(appState.primarySelectedId).catch(handleHostError);
            }
            break;
          case 'progress':
            handleProgressUpdate(msg.data);
            break;
          case 'toast':
            if (msg.data && msg.data.message) showToast(msg.data.message);
            break;
          case 'openDialog':
            handleOpenDialog(msg.data);
            break;
          case 'closePasswordDialog':
            if (appState.activeModal?.type === 'password' &&
                appState.activeModal.passwordRequestId === msg.data?.requestId) closeModal(false);
            break;
          case 'windowMaximized':
            updateMaximizedUI(msg.data && msg.data.maximized);
            break;
          case 'systemThemeChanged':
            if (appState.settings.theme === 'system') {
              const t = msg.data && (msg.data.theme === 'dark' || msg.data.theme === 'light') ? msg.data.theme : 'system';
              applyTheme(t);
            }
            break;
          case 'dragOutState':
            appState.isNativeDraggingOut = !!(msg.data && msg.data.active);
            if (appState.isNativeDraggingOut) {
              document.body.classList.remove('is-file-dragover');
            }
            break;
          case 'i18n':
            if (msg.data && msg.data.strings) {
              currentLang = msg.data.lang || currentLang;
              i18nStrings = msg.data.strings;
              applyStaticI18n();
              renderToolbarStates();
              updateSelectionUI();
              if (detailCache) detailCache = { id: detailCache.id, size: detailCache.size, pages: new Map(), pending: new Map() };
              renderedRows.entries = null;
              renderFileList();
              if (appState.primarySelectedId) {
                const cur = findArchiveEntry(appState.primarySelectedId);
                if (cur) renderPreviewMetadataFooter(cur, appState.previewImageSize);
              }
            }
            break;
          default:
            // windowActivated, onboardingSuspend, … are handled by onboarding.js
            document.dispatchEvent(new CustomEvent('parcelzip:host-event', { detail: { event: msg.event, data: msg.data } }));
            break;
        }
      }
    });
  }

  function setupFileDropBridge() {
    let dragDepth = 0;
    const clearDrag = () => {
      dragDepth = 0;
      document.body.classList.remove('is-file-dragover');
    };
    window.addEventListener('dragenter', (e) => {
      if (appState.activeModal || appState.isNativeDraggingOut) return;
      if (e.dataTransfer && Array.from(e.dataTransfer.types || []).includes('Files')) {
        e.preventDefault();
        dragDepth++;
        document.body.classList.add('is-file-dragover');
      }
    });
    window.addEventListener('dragover', (e) => {
      if (appState.activeModal || appState.isNativeDraggingOut) return;
      if (e.dataTransfer && Array.from(e.dataTransfer.types || []).includes('Files')) {
        e.preventDefault();
        e.dataTransfer.dropEffect = 'copy';
      }
    });
    window.addEventListener('dragleave', () => {
      dragDepth = Math.max(0, dragDepth - 1);
      if (dragDepth === 0) document.body.classList.remove('is-file-dragover');
    });
    window.addEventListener('blur', clearDrag);
    window.addEventListener('dragend', clearDrag);
    window.addEventListener('keydown', (e) => { if (e.key === 'Escape' && dragDepth > 0) clearDrag(); });
    window.addEventListener('drop', (e) => {
      e.preventDefault();
      clearDrag();
      if (appState.activeModal || appState.isNativeDraggingOut) return;
      const files = e.dataTransfer && e.dataTransfer.files ? Array.from(e.dataTransfer.files) : [];
      // A dropped file must never end up hidden behind the first-run onboarding.
      if (files.length > 0) window.ParcelOnboarding?.suspend();
      if (files.length > 0 && window.chrome && window.chrome.webview && typeof window.chrome.webview.postMessageWithAdditionalObjects === 'function') {
        window.chrome.webview.postMessageWithAdditionalObjects({ type: 'dropFiles' }, files);
      }
    });
  }

  async function boot() {
    // The host stamps data-theme before the page loads (AddScriptToExecuteOnDocumentCreatedAsync);
    // honour it, else follow the OS, so dark/system users never see a light first frame.
    applyTheme(document.documentElement.dataset.theme || (darkMediaQuery.matches ? 'dark' : 'light'));
    applyStaticI18n();
    setupSplitters();
    bindEvents();
    setupHostListener();
    setupFileDropBridge();
    updatePaneVisibility();

    if (!hasWebViewBridge()) {
      renderBreadcrumbs();
      themeBooted = true;
      return;
    }

    try {
      const initData = await invokeHost('init');
      if (!initData) return;
      if (initData.i18n && initData.i18n.strings) {
        currentLang = initData.i18n.lang || currentLang;
        i18nStrings = initData.i18n.strings;
        applyStaticI18n();
      }
      if (initData.settings) {
        appState.settings = { ...appState.settings, ...initData.settings };
        applyTheme(appState.settings.theme || 'light');
        appState.sidebarVisible = appState.settings.showSidebarByDefault !== false;
        appState.previewVisible = appState.settings.showPreviewInspectorByDefault !== false;
        if (typeof appState.settings.defaultPreviewWidthFraction === 'number') {
          appState.previewFraction = clampPreviewFraction(defaultPreviewFraction());
        }
        updatePaneVisibility();
      }
      if (typeof initData.maximized === 'boolean') {
        updateMaximizedUI(initData.maximized);
      }
      restoreLayout();
      if (initData.state) {
        handleStateUpdate(initData.state);
      }
      themeBooted = true;
      if (initData.onboarding && window.ParcelOnboarding) {
        window.ParcelOnboarding.handleLaunch(initData.onboarding);
      }
    } catch (err) {
      handleHostError(err);
    } finally {
      themeBooted = true;
    }
  }

  if (document.readyState === 'loading') {
    document.addEventListener('DOMContentLoaded', boot);
  } else {
    boot();
  }
})();
