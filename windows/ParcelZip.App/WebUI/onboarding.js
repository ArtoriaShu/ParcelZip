// ParcelZip first-run onboarding + shared file-association panel (Windows WebUI).
// Depends on window.ParcelZipUI exposed by app.js. All system state comes from the host bridge
// and is re-read after every change; nothing here assumes an operation succeeded.
(() => {
  'use strict';

  const ui = () => window.ParcelZipUI;
  const t = (key, ...args) => ui().t(key, ...args);
  const esc = (s) => ui().escapeHtml(s == null ? '' : String(s));
  const reducedMotion = () => window.matchMedia('(prefers-reduced-motion: reduce)').matches;

  // The app icon (index.html #pz-appicon), as on the main window's welcome card and the macOS onboarding.
  const logoSvg = () => '<svg viewBox="0 0 512 512" aria-hidden="true"><use href="#pz-appicon"/></svg>';

  // Host events (windowActivated, onboardingSuspend) arrive through app.js.
  const hostListeners = new Set();
  document.addEventListener('parcelzip:host-event', (e) => {
    for (const fn of [...hostListeners]) {
      try { fn(e.detail || {}); } catch { /* listener errors must not break others */ }
    }
  });

  // ===========================================================================
  // Shared association model + panel (onboarding step 2 and Settings → File associations)
  // ===========================================================================
  const STATE_LABELS = {
    associated: '已关联',
    other_app: '其他应用',
    not_registered: '尚未注册',
    no_default: '无默认应用',
    unknown: '未知'
  };
  const OUTCOME_LABELS = {
    default_confirmed: '已设为默认',
    unchanged: '原本已是默认',
    needs_user_action: '待系统确认',
    registered: '已注册',
    unsupported: '不支持',
    failed: '失败'
  };

  function stateClass(f) {
    if (f.state === 'associated' && f.healthy === false) return 'warn';
    switch (f.state) {
      case 'associated': return 'ok';
      case 'other_app': return 'neutral';
      case 'not_registered': return 'muted';
      case 'no_default': return 'muted';
      default: return 'warn';
    }
  }

  function stateText(f) {
    if (f.state === 'associated' && f.healthy === false) return t('注册异常');
    return t(STATE_LABELS[f.state] || '未知');
  }

  function defaultAppText(f) {
    if (f.state === 'associated') return 'ParcelZip';
    if (f.defaultApp) return f.defaultApp;
    if (f.state === 'no_default') return t('无默认应用');
    return t('未能识别');
  }

  /**
   * Creates the association panel inside `container`.
   * options.compact: onboarding grid layout; otherwise the Settings list layout.
   * options.initialSelection: ids to pre-select, or a function(data) returning them.
   * options.onChange(panel): selection / data / busy changes.
   */
  function createAssociationPanel(container, options = {}) {
    const panel = {
      data: null,
      selection: new Set(),
      busy: false,
      loading: true,
      error: null,
      results: new Map(),
      awaitingSystem: false,
      banner: null,
      destroyed: false
    };
    let selectionInitialized = false;

    const onHost = (msg) => {
      if (msg.event === 'windowActivated' && panel.awaitingSystem && !panel.busy) {
        refresh({ fromSystemReturn: true });
      }
    };
    hostListeners.add(onHost);

    function notify() {
      if (typeof options.onChange === 'function') options.onChange(panel);
    }

    function counts() {
      const d = panel.data;
      if (!d) return { associated: 0, total: 0 };
      return { associated: d.associatedCount || 0, total: d.total || 0 };
    }

    function reconcileResults() {
      // A format that was waiting for Windows Settings is confirmed only by a read-back.
      if (!panel.data) return;
      let stillPending = false;
      for (const f of panel.data.formats) {
        const prev = panel.results.get(f.id);
        if (prev === 'needs_user_action') {
          if (f.state === 'associated') panel.results.set(f.id, 'default_confirmed');
          else stillPending = true;
        }
      }
      panel.awaitingSystem = stillPending;
      if (panel.banner && panel.banner.kind === 'pending' && !stillPending) {
        panel.banner = { kind: 'success', text: t('系统已确认全部所选格式。') };
      }
    }

    async function refresh({ fromSystemReturn = false } = {}) {
      panel.loading = !panel.data;
      panel.error = null;
      render();
      try {
        const data = await ui().invokeHost('assocQuery');
        if (panel.destroyed) return;
        panel.data = data;
        if (!selectionInitialized) {
          selectionInitialized = true;
          const init = typeof options.initialSelection === 'function'
            ? options.initialSelection(data)
            : options.initialSelection;
          const valid = new Set(data.formats.map((f) => f.id));
          (init || []).forEach((id) => { if (valid.has(id)) panel.selection.add(id); });
        }
        reconcileResults();
        if (fromSystemReturn) announce(t('已刷新默认应用状态'));
      } catch (e) {
        panel.error = (e && e.message) || String(e);
      } finally {
        panel.loading = false;
        if (!panel.destroyed) {
          render();
          notify();
        }
      }
    }

    function setSelection(ids) {
      panel.selection = new Set(ids);
      render();
      notify();
    }

    // Disc images are left out: Explorer mounts .iso on double-click. They can still be ticked one by one.
    const DISK_IMAGES = new Set(['iso']);
    function selectAll() { if (panel.data) setSelection(panel.data.formats.map((f) => f.id).filter((id) => !DISK_IMAGES.has(id))); }
    function selectCommon() { if (panel.data) setSelection(panel.data.commonIds || []); }
    function clearSelection() { setSelection([]); }

    function pendingSelection() {
      if (!panel.data) return [];
      return panel.data.formats
        .filter((f) => panel.selection.has(f.id) && !(f.state === 'associated' && f.healthy !== false))
        .map((f) => f.id);
    }

    /** Applies the current selection. Resolves to a summary of what the system confirmed. */
    async function apply() {
      if (panel.busy || panel.selection.size === 0) return null;
      panel.busy = true;
      panel.banner = null;
      render();
      notify();
      try {
        const res = await ui().invokeHost('assocApply', { formatIds: [...panel.selection], openSettings: true });
        if (panel.destroyed) return null;
        panel.data = res.association;
        panel.results = new Map((res.results || []).map((r) => [r.id, r.outcome]));
        const summary = summarize(res.results || []);
        panel.awaitingSystem = summary.pending.length > 0;
        panel.banner = bannerFor(summary, res.openedSystemSettings);
        return { ...summary, openedSystemSettings: !!res.openedSystemSettings, details: res.results || [] };
      } catch (e) {
        panel.banner = { kind: 'danger', text: (e && e.message) || String(e) };
        return { confirmed: [], unchanged: [], pending: [], failed: [...panel.selection], error: true };
      } finally {
        panel.busy = false;
        if (!panel.destroyed) {
          render();
          notify();
          container.querySelector('.pz-assoc-banner')?.scrollIntoView({ block: 'nearest', behavior: reducedMotion() ? 'auto' : 'smooth' });
        }
      }
    }

    async function repair() {
      if (panel.busy) return;
      panel.busy = true;
      render();
      try {
        const res = await ui().invokeHost('assocRepair');
        if (panel.destroyed) return;
        panel.data = res.association;
        reconcileResults();
        panel.banner = { kind: res.success ? 'success' : 'danger', text: res.message };
      } catch (e) {
        panel.banner = { kind: 'danger', text: (e && e.message) || String(e) };
      } finally {
        panel.busy = false;
        if (!panel.destroyed) {
          render();
          notify();
        }
      }
    }

    function summarize(results) {
      const by = (o) => results.filter((r) => r.outcome === o).map((r) => r.id);
      return {
        confirmed: by('default_confirmed'),
        unchanged: by('unchanged'),
        pending: by('needs_user_action'),
        failed: results.filter((r) => r.outcome === 'failed' || r.outcome === 'unsupported').map((r) => r.id)
      };
    }

    function bannerFor(s, openedSettings) {
      if (s.failed.length) {
        return { kind: 'danger', text: t('%d 种格式设置失败，可展开查看原因。', s.failed.length) };
      }
      if (s.pending.length) {
        return {
          kind: 'pending',
          text: openedSettings
            ? t('%d 种格式需要在 Windows 设置中确认：它们已被其他应用占用，或 Windows 要求你自己选择默认应用。已打开 ParcelZip 的「默认应用」页面，请把这些格式逐个改为 ParcelZip，返回后状态会自动刷新。', s.pending.length)
            : t('%d 种格式需要在 Windows 设置中确认。', s.pending.length)
        };
      }
      const n = s.confirmed.length + s.unchanged.length;
      return { kind: 'success', text: t('ParcelZip 已是 %d 种所选格式的默认应用。', n) };
    }

    function labelFor(id) {
      const f = panel.data && panel.data.formats.find((x) => x.id === id);
      return f ? f.label : id.toUpperCase();
    }

    function renderBanner() {
      const b = panel.banner;
      if (!b) return '';
      const cls = b.kind === 'success' ? 'alert-success' : b.kind === 'danger' ? 'alert-danger' : 'alert-warning';
      const pendingIds = [...panel.results.entries()].filter(([, o]) => o === 'needs_user_action').map(([id]) => id);
      const failedIds = [...panel.results.entries()].filter(([, o]) => o === 'failed' || o === 'unsupported').map(([id]) => id);
      return `
        <div class="alert ${cls} pz-assoc-banner" role="status">
          <div>${esc(b.text)}</div>
          ${b.kind === 'pending' && pendingIds.length ? `<div class="pz-assoc-banner-list">${esc(pendingIds.map(labelFor).join(' · '))}</div>` : ''}
          ${failedIds.length ? `
            <details class="pz-assoc-details">
              <summary>${esc(t('查看失败详情'))}</summary>
              <ul>${failedIds.map((id) => `<li>${esc(labelFor(id))}</li>`).join('')}</ul>
            </details>` : ''}
          ${panel.awaitingSystem ? `
            <div class="pz-assoc-banner-actions">
              <button class="btn btn-secondary btn-xs" type="button" data-act="open-settings">${esc(t('打开系统设置'))}</button>
              <button class="btn btn-ghost btn-xs" type="button" data-act="refresh">${esc(t('刷新状态'))}</button>
            </div>` : ''}
        </div>`;
    }

    function renderToolbar(compact) {
      return `
        <div class="pz-assoc-toolbar">
          <div class="pz-assoc-bulk" role="group" aria-label="${esc(t('批量选择'))}">
            <button class="btn btn-secondary btn-xs" type="button" data-act="all">${esc(compact ? t('全部格式') : t('全选'))}</button>
            <button class="btn btn-secondary btn-xs" type="button" data-act="common">${esc(t('常用格式'))}</button>
            <button class="btn btn-secondary btn-xs" type="button" data-act="clear">${esc(compact ? t('清除') : t('清除选择'))}</button>
          </div>
          ${compact ? `<span class="pz-assoc-count">${esc(t('已默认关联 %d / %d', counts().associated, counts().total))}</span>` : ''}
        </div>`;
    }

    function renderCompactGrid() {
      return `
        <div class="pz-assoc-grid" role="group" aria-label="${esc(t('压缩格式'))}">
          ${panel.data.formats.map((f) => {
            const outcome = panel.results.get(f.id);
            const tip = `${f.description} · ${t('当前默认：%@', defaultAppText(f))} · ${stateText(f)}`;
            return `
              <label class="pz-assoc-chip ${panel.selection.has(f.id) ? 'checked' : ''}" title="${esc(tip)}">
                <input type="checkbox" data-id="${esc(f.id)}" ${panel.selection.has(f.id) ? 'checked' : ''} ${panel.busy ? 'disabled' : ''} />
                <span class="pz-assoc-chip-label">${esc(f.label)}</span>
                <span class="pz-dot ${outcome === 'needs_user_action' ? 'pending' : stateClass(f)}" aria-hidden="true"></span>
                <span class="sr-only">${esc(outcome ? t(OUTCOME_LABELS[outcome] || '') : stateText(f))}</span>
              </label>`;
          }).join('')}
        </div>
        <div class="pz-assoc-legend" aria-hidden="true">
          <span><span class="pz-dot ok"></span>${esc(t('已关联'))}</span>
          <span><span class="pz-dot neutral"></span>${esc(t('其他应用'))}</span>
          <span><span class="pz-dot pending"></span>${esc(t('待系统确认'))}</span>
          <span><span class="pz-dot warn"></span>${esc(t('注册异常'))}</span>
          <span><span class="pz-dot muted"></span>${esc(t('尚未注册'))} / ${esc(t('无默认应用'))}</span>
        </div>`;
    }

    function renderList() {
      return `
        <div class="pz-assoc-list" role="table" aria-label="${esc(t('压缩格式'))}">
          <div class="pz-assoc-row pz-assoc-head" role="row">
            <span role="columnheader" class="pz-col-check"><span class="sr-only">${esc(t('选择'))}</span></span>
            <span role="columnheader">${esc(t('格式'))}</span>
            <span role="columnheader" class="pz-col-app">${esc(t('当前默认应用'))}</span>
            <span role="columnheader">${esc(t('状态'))}</span>
          </div>
          ${panel.data.formats.map((f) => {
            const outcome = panel.results.get(f.id);
            return `
              <label class="pz-assoc-row ${panel.selection.has(f.id) ? 'checked' : ''}" role="row">
                <span role="cell" class="pz-col-check"><input type="checkbox" data-id="${esc(f.id)}" ${panel.selection.has(f.id) ? 'checked' : ''} ${panel.busy ? 'disabled' : ''} aria-label="${esc(f.label)}" /></span>
                <span role="cell" class="pz-col-format"><strong>${esc(f.label)}</strong><span>${esc(f.description)}</span></span>
                <span role="cell" class="pz-col-app" title="${esc(defaultAppText(f))}">${esc(defaultAppText(f))}</span>
                <span role="cell" class="pz-col-state">
                  <span class="pz-badge ${stateClass(f)}">${esc(stateText(f))}</span>
                  ${outcome && outcome !== 'unchanged' && outcome !== 'registered' ? `<span class="pz-badge ${outcome === 'needs_user_action' ? 'pending' : outcome === 'failed' ? 'danger' : 'ok'}">${esc(t(OUTCOME_LABELS[outcome] || ''))}</span>` : ''}
                </span>
              </label>`;
          }).join('')}
        </div>`;
    }

    function renderFullHeader() {
      const c = counts();
      const pct = c.total ? Math.round((c.associated / c.total) * 100) : 0;
      return `
        <div class="pz-assoc-header">
          <div>
            <div class="pz-assoc-title">${esc(t('文件关联'))}</div>
            <div class="form-hint">${esc(t('管理压缩文件的默认打开方式'))}</div>
          </div>
          <button class="btn btn-ghost btn-xs" type="button" data-act="refresh" ${panel.busy ? 'disabled' : ''}>${esc(t('刷新状态'))}</button>
        </div>
        <div class="pz-assoc-meter">
          <div class="pz-assoc-meter-label">${esc(t('已默认关联 %d / %d', c.associated, c.total))}</div>
          <div class="pz-assoc-meter-track" role="progressbar" aria-valuemin="0" aria-valuemax="${c.total}" aria-valuenow="${c.associated}"><div style="width:${pct}%"></div></div>
        </div>`;
    }

    function renderFullFooter() {
      const n = panel.selection.size;
      return `
        <div class="pz-assoc-footer">
          <div class="pz-assoc-footer-info">
            <strong>${esc(t('已选择 %d 种格式', n))}</strong>
            <span class="form-hint">${esc(t('勾选只表示本次要设置的格式。其他应用已占用的格式需要在 Windows 设置中确认。'))}</span>
          </div>
          <div class="pz-assoc-footer-actions">
            <button class="btn btn-ghost btn-sm" type="button" data-act="repair" ${panel.busy ? 'disabled' : ''} title="${esc(t('用当前程序路径重新写入 ParcelZip 的注册信息，不会更改默认应用'))}">${esc(t('修复注册信息'))}</button>
            <button class="btn btn-secondary btn-sm" type="button" data-act="open-settings" ${panel.busy ? 'disabled' : ''}>${esc(t('打开系统设置'))}</button>
            <button class="btn btn-primary btn-sm" type="button" data-act="apply" ${panel.busy || n === 0 ? 'disabled' : ''}>${esc(panel.busy ? t('正在设置…') : t('设置默认应用'))}</button>
          </div>
        </div>`;
    }

    function render() {
      if (panel.destroyed) return;
      const compact = !!options.compact;
      if (panel.loading && !panel.data) {
        container.innerHTML = `<div class="pz-assoc-loading"><div class="spinner"></div><span>${esc(t('正在读取系统默认应用…'))}</span></div>`;
        return;
      }
      if (!panel.data) {
        container.innerHTML = `
          <div class="alert alert-danger">${esc(t('无法读取系统默认应用：%@', panel.error || ''))}</div>
          <button class="btn btn-secondary btn-sm" type="button" data-act="refresh">${esc(t('重试'))}</button>`;
        bind();
        return;
      }
      const scrollEl = container.querySelector('.pz-assoc-grid, .pz-assoc-list');
      const scrollTop = scrollEl ? scrollEl.scrollTop : 0;
      container.innerHTML = `
        <div class="pz-assoc ${compact ? 'compact' : 'full'} ${panel.busy ? 'busy' : ''}" aria-busy="${panel.busy}">
          ${compact ? '' : renderFullHeader()}
          ${renderToolbar(compact)}
          ${compact ? renderCompactGrid() : renderList()}
          ${compact ? `<div class="pz-assoc-summary"><span class="pz-assoc-summary-count">${esc(t('已选择 %d 项', panel.selection.size))}</span> · ${esc(t('勾选只表示本次要设置的格式，点击按钮后才会生效。'))}</div>` : ''}
          ${renderBanner()}
          ${compact ? '' : renderFullFooter()}
        </div>`;
      const newScroll = container.querySelector('.pz-assoc-grid, .pz-assoc-list');
      if (newScroll) newScroll.scrollTop = scrollTop;
      bind();
    }

    function bind() {
      container.querySelectorAll('input[type="checkbox"][data-id]').forEach((cb) => {
        cb.addEventListener('change', () => {
          if (cb.checked) panel.selection.add(cb.dataset.id);
          else panel.selection.delete(cb.dataset.id);
          cb.closest('label')?.classList.toggle('checked', cb.checked);
          const summaryCount = container.querySelector('.pz-assoc-summary-count');
          if (summaryCount) summaryCount.textContent = t('已选择 %d 项', panel.selection.size);
          const footer = container.querySelector('.pz-assoc-footer-info strong');
          if (footer) footer.textContent = t('已选择 %d 种格式', panel.selection.size);
          const applyBtn = container.querySelector('[data-act="apply"]');
          if (applyBtn) applyBtn.disabled = panel.busy || panel.selection.size === 0;
          notify();
        });
      });
      container.querySelectorAll('[data-act]').forEach((btn) => {
        btn.addEventListener('click', (e) => {
          e.preventDefault();
          switch (btn.dataset.act) {
            case 'all': selectAll(); break;
            case 'common': selectCommon(); break;
            case 'clear': clearSelection(); break;
            case 'refresh': refresh(); break;
            case 'repair': repair(); break;
            case 'apply': apply().then((s) => { if (s && options.onApplied) options.onApplied(s); }); break;
            case 'open-settings':
              panel.awaitingSystem = true;
              ui().invokeHost('assocOpenSettings').catch(ui().handleHostError);
              break;
            default: break;
          }
        });
      });
    }

    function destroy() {
      panel.destroyed = true;
      hostListeners.delete(onHost);
    }

    Object.assign(panel, { refresh, apply, repair, destroy, setSelection, pendingSelection, render, labelFor });
    render();
    refresh();
    return panel;
  }

  // ===========================================================================
  // First-run onboarding
  // ===========================================================================
  const STEPS = ['welcome', 'associations', 'integration', 'preferences', 'done'];

  const ob = {
    open: false,
    info: null,
    rerun: false,
    stepIndex: 0,
    draft: {},
    outcomes: {},
    assocPanel: null,
    integration: null,
    themeBeforePreview: null,
    prefsSaved: false,
    root: null,
    lastFocus: null,
    busy: false,
    session: 0,
    resumeStep: null
  };

  // True while the onboarding session that started an async action is still the open one.
  const alive = (session) => ob.open && ob.session === session;

  function currentSettings() { return ui().getSettings() || {}; }

  function persist(status) {
    const payload = {
      status: status || (ob.rerun && ['completed', 'skipped'].includes(ob.info?.status) ? ob.info.status : 'in_progress'),
      // Still on Welcome with an unfinished earlier run: keep pointing at where the user stopped.
      lastStep: ob.stepIndex === 0 && ob.resumeStep ? ob.resumeStep : STEPS[ob.stepIndex],
      draft: ob.draft
    };
    return ui().invokeHost('onboardingSave', payload).then((info) => { ob.info = info; return info; }).catch(() => null);
  }

  function start(info, { rerun = false } = {}) {
    if (ob.open) return;
    ob.info = info || { status: 'not_started' };
    ob.rerun = rerun;
    ob.session += 1;
    ob.busy = false;
    // Captured once: the first save below overwrites info.lastStep with "welcome".
    ob.resumeStep = !rerun && ob.info.status === 'in_progress' && ob.info.lastStep
      && !['welcome', 'done'].includes(ob.info.lastStep) ? ob.info.lastStep : null;
    ob.draft = rerun ? {} : { ...(info && info.draft ? info.draft : {}) };
    ob.outcomes = {};
    ob.stepIndex = 0;
    ob.prefsSaved = false;
    ob.themeBeforePreview = currentSettings().theme || 'light';
    ob.lastFocus = document.activeElement;
    ob.open = true;
    buildShell();
    renderStep(0);
    if (!rerun) persist('in_progress');
  }

  function buildShell() {
    const root = document.createElement('div');
    root.className = 'pz-onb-backdrop';
    root.innerHTML = `
      <div class="pz-onb-window" role="dialog" aria-modal="true" aria-labelledby="pz-onb-title">
        <header class="pz-onb-header">
          <div class="pz-onb-brand"><span class="pz-onb-brand-logo">${logoSvg()}</span><span>ParcelZip</span></div>
          <div class="pz-onb-header-actions">
            <button class="btn btn-ghost btn-xs" type="button" data-onb="skip-all">${esc(t('跳过引导'))}</button>
            <button class="modal-close" type="button" data-onb="close" aria-label="${esc(t('稍后继续'))}" title="${esc(t('稍后继续'))}">✕</button>
          </div>
        </header>
        <div class="pz-onb-progress" role="progressbar" aria-valuemin="1" aria-valuemax="${STEPS.length}">
          ${STEPS.map(() => '<span class="pz-onb-seg"></span>').join('')}
        </div>
        <main class="pz-onb-body" id="pz-onb-body"></main>
        <footer class="pz-onb-footer">
          <div class="pz-onb-footer-left"><button class="btn btn-ghost btn-sm" type="button" data-onb="back">${esc(t('返回'))}</button></div>
          <div class="pz-onb-step-label" aria-live="polite"></div>
          <div class="pz-onb-footer-right">
            <button class="btn btn-secondary btn-sm" type="button" data-onb="secondary"></button>
            <button class="btn btn-primary btn-sm" type="button" data-onb="primary"></button>
          </div>
        </footer>
      </div>`;
    document.body.appendChild(root);
    ob.root = root;
    placeBelowTitlebar();
    requestAnimationFrame(() => root.classList.add('visible'));

    root.querySelector('[data-onb="skip-all"]').addEventListener('click', () => finish('skipped'));
    root.querySelector('[data-onb="close"]').addEventListener('click', () => closeForLater());
    root.querySelector('[data-onb="back"]').addEventListener('click', () => go(ob.stepIndex - 1));
    root.querySelector('[data-onb="secondary"]').addEventListener('click', () => onSecondary());
    root.querySelector('[data-onb="primary"]').addEventListener('click', () => onPrimary());
  }

  // The overlay starts under the custom title bar so the window controls stay usable.
  function placeBelowTitlebar() {
    if (!ob.root) return;
    const bar = document.getElementById('titlebar');
    const bottom = bar ? Math.round(bar.getBoundingClientRect().bottom) : 0;
    ob.root.style.top = `${bottom > 0 ? bottom : 52}px`;
  }
  window.addEventListener('resize', placeBelowTitlebar);

  // Pausing keeps progress for the next launch; used whenever the user turns to a file or another task.
  function suspend() {
    if (!ob.open) return;
    closeForLater({ silent: true });
    ui().showToast(t('已暂停首次设置，下次启动时可继续。'));
  }

  function announce(text) {
    let live = document.getElementById('pz-onb-live');
    if (!live) {
      live = document.createElement('div');
      live.id = 'pz-onb-live';
      live.className = 'sr-only';
      live.setAttribute('aria-live', 'polite');
      document.body.appendChild(live);
    }
    live.textContent = '';
    setTimeout(() => { live.textContent = text; }, 30);
  }

  function teardown(onGone) {
    const root = ob.root;
    const prevFocus = ob.lastFocus;
    ob.lastFocus = null;
    ob.open = false;
    if (ob.assocPanel) { ob.assocPanel.destroy(); ob.assocPanel = null; }
    ob.root = null;
    if (!root) { if (onGone) onGone(); return; }
    root.classList.remove('visible');
    root.classList.add('leaving');
    setTimeout(() => {
      root.remove();
      if (onGone) onGone();
      if (!ob.open && prevFocus && prevFocus.isConnected && typeof prevFocus.focus === 'function') {
        try { prevFocus.focus(); } catch { /* element may be gone */ }
      }
    }, reducedMotion() ? 0 : 220);
  }

  function revertThemePreview() {
    // Leaving an unsaved preview restores the theme the user actually has.
    if (!ob.prefsSaved && ob.themeBeforePreview && (currentSettings().theme || 'light') !== ob.themeBeforePreview) {
      ui().applyTheme(ob.themeBeforePreview);
    }
  }

  function captureAssociationSelection() {
    if (ob.assocPanel) ob.draft.associationSelection = [...ob.assocPanel.selection];
  }

  function closeForLater({ silent = false } = {}) {
    if (!ob.open) return;
    captureAssociationSelection();
    revertThemePreview();
    persist();
    teardown();
    if (!silent) ui().showToast(t('已保存进度，下次启动时可继续设置。'));
  }

  function finish(status) {
    if (!ob.open) return;
    captureAssociationSelection();
    revertThemePreview();
    persist(status);
    teardown();
    if (status === 'skipped') ui().showToast(t('已跳过引导，可随时在 设置 → 常规与解压 中重新运行。'));
  }

  const PRIMARY_VARIANTS = {
    welcome: ['开始设置', '继续设置'],
    associations: ['应用并继续', '继续'],
    integration: ['启用并继续', '继续'],
  };

  function setFooter({ back = true, secondary = null, primary = null, primaryDisabled = false }) {
    const r = ob.root;
    const backBtn = r.querySelector('[data-onb="back"]');
    backBtn.classList.toggle('invisible', !back);
    backBtn.disabled = !back || ob.busy;
    const sec = r.querySelector('[data-onb="secondary"]');
    sec.classList.toggle('hidden', !secondary);
    sec.textContent = secondary || '';
    sec.disabled = ob.busy;
    const pri = r.querySelector('[data-onb="primary"]');
    // Within a step the primary label can switch (Apply and continue ↔ Continue); reserve the
    // widest one so the secondary button beside it never moves.
    const variants = PRIMARY_VARIANTS[STEPS[ob.stepIndex]] || [];
    ui().setStableLabel(pri, primary || t('继续'), variants.map((v) => t(v)));
    pri.disabled = primaryDisabled || ob.busy;
    r.querySelector('.pz-onb-step-label').textContent = t('第 %d / %d 步', ob.stepIndex + 1, STEPS.length);
    r.querySelector('[data-onb="skip-all"]').classList.toggle('invisible', STEPS[ob.stepIndex] === 'done');
    r.querySelector('[data-onb="skip-all"]').disabled = ob.busy;
    r.querySelector('[data-onb="close"]').disabled = ob.busy;
    const segs = r.querySelectorAll('.pz-onb-seg');
    segs.forEach((s, i) => {
      s.classList.toggle('done', i < ob.stepIndex);
      s.classList.toggle('current', i === ob.stepIndex);
    });
    r.querySelector('.pz-onb-progress').setAttribute('aria-valuenow', String(ob.stepIndex + 1));
  }

  function go(index) {
    if (!ob.open || ob.busy || index < 0 || index >= STEPS.length || index === ob.stepIndex) return;
    if (STEPS[ob.stepIndex] === 'preferences' && !ob.prefsSaved) revertThemePreview();
    const dir = index > ob.stepIndex ? 'forward' : 'back';
    if (ob.assocPanel) {
      ob.draft.associationSelection = [...ob.assocPanel.selection];
      ob.assocPanel.destroy();
      ob.assocPanel = null;
    }
    renderStep(index, dir);
    persist();
  }

  function renderStep(index, dir = 'forward') {
    ob.stepIndex = index;
    const body = ob.root.querySelector('#pz-onb-body');
    const step = document.createElement('section');
    step.className = `pz-onb-step enter-${dir}`;
    body.replaceChildren(step);
    switch (STEPS[index]) {
      case 'welcome': renderWelcome(step); break;
      case 'associations': renderAssociations(step); break;
      case 'integration': renderIntegration(step); break;
      case 'preferences': renderPreferences(step); break;
      default: renderDone(step); break;
    }
    requestAnimationFrame(() => {
      step.classList.add('entered');
      const target = ob.root && (ob.root.querySelector('.pz-onb-step [autofocus]') || ob.root.querySelector('[data-onb="primary"]'));
      if (target) target.focus({ preventScroll: true });
    });
  }

  function onPrimary() {
    if (ob.busy) return;
    const step = STEPS[ob.stepIndex];
    if (step === 'welcome') {
      const target = ob.resumeStep ? Math.max(1, STEPS.indexOf(ob.resumeStep)) : 1;
      go(Math.min(target, STEPS.length - 2));
    } else if (step === 'associations') {
      applyAssociationsAndContinue();
    } else if (step === 'integration') {
      applyIntegrationAndContinue();
    } else if (step === 'preferences') {
      savePreferencesAndContinue();
    } else {
      finish('completed');
    }
  }

  function onSecondary() {
    if (ob.busy) return;
    const step = STEPS[ob.stepIndex];
    if (step === 'welcome') { finish('skipped'); return; }
    if (step === 'associations') ob.outcomes.associations = ob.outcomes.associations || { skipped: true };
    if (step === 'integration') ob.outcomes.integration = ob.outcomes.integration || { skipped: true };
    if (step === 'preferences') { ob.outcomes.preferences = { skipped: true }; revertThemePreview(); }
    if (step === 'done') { go(1); return; }
    go(ob.stepIndex + 1);
  }

  // ---- Step 1: welcome -------------------------------------------------------
  function renderWelcome(el) {
    const resuming = !!ob.resumeStep;
    el.innerHTML = `
      <div class="pz-onb-welcome">
        <div class="pz-onb-logo">${logoSvg()}</div>
        <h1 id="pz-onb-title" class="pz-onb-title">${esc(t('欢迎使用 ParcelZip'))}</h1>
        <p class="pz-onb-lead">${esc(t('快速浏览、预览和解压各种压缩包。接下来用几步完成常用设置，每一步都可以跳过，之后也能在设置中修改。'))}</p>
        ${resuming ? `<div class="alert pz-onb-resume">${esc(t('上次的设置还没有完成，可以从中断的位置继续。'))}</div>` : ''}
        <ul class="pz-onb-welcome-list">
          <li>${esc(t('选择用 ParcelZip 打开的压缩格式'))}</li>
          <li>${esc(t('启用资源管理器右键菜单'))}</li>
          <li>${esc(t('选择外观和双击压缩包时的行为'))}</li>
        </ul>
      </div>`;
    setFooter({ back: false, secondary: t('跳过全部'), primary: resuming ? t('继续设置') : t('开始设置') });
  }

  // ---- Step 2: file associations --------------------------------------------
  function renderAssociations(el) {
    el.innerHTML = `
      <h1 id="pz-onb-title" class="pz-onb-title">${esc(t('让 ParcelZip 打开压缩文件'))}</h1>
      <p class="pz-onb-lead">${esc(t('选择希望默认用 ParcelZip 打开的格式。已被其他应用占用的格式，Windows 会要求你在系统设置中确认。'))}</p>
      <div class="pz-onb-assoc-host"></div>`;
    const host = el.querySelector('.pz-onb-assoc-host');
    ob.assocPanel = createAssociationPanel(host, {
      compact: true,
      initialSelection: (data) => {
        if (Array.isArray(ob.draft.associationSelection)) return ob.draft.associationSelection;
        if (ob.rerun) return data.formats.filter((f) => f.state === 'associated').map((f) => f.id);
        return data.commonIds || [];
      },
      onChange: () => updateAssociationsFooter()
    });
    updateAssociationsFooter();
  }

  function updateAssociationsFooter() {
    if (!ob.open || STEPS[ob.stepIndex] !== 'associations') return;
    const p = ob.assocPanel;
    const pending = p ? p.pendingSelection() : [];
    const applied = ob.outcomes.associations && !ob.outcomes.associations.skipped;
    let primary = t('应用并继续');
    if (!p || !p.data || pending.length === 0) primary = t('继续');
    if (p && p.awaitingSystem && applied && pending.every((id) => p.results.has(id))) primary = t('继续');
    setFooter({ back: true, secondary: t('稍后设置'), primary, primaryDisabled: !p || p.busy || p.loading });
  }

  async function applyAssociationsAndContinue() {
    const p = ob.assocPanel;
    if (!p || !p.data) return;
    ob.draft.associationSelection = [...p.selection];
    const pending = p.pendingSelection();
    const alreadyApplied = ob.outcomes.associations && !ob.outcomes.associations.skipped;
    // Formats ticked after the last apply still need a request of their own.
    const fresh = pending.filter((id) => !p.results.has(id));
    if (pending.length === 0 || (p.awaitingSystem && alreadyApplied && fresh.length === 0)) {
      recordAssociationOutcome(p);
      if (!ob.outcomes.associations && p.selection.size === 0) ob.outcomes.associations = { skipped: true };
      go(ob.stepIndex + 1);
      return;
    }
    const session = ob.session;
    ob.busy = true;
    updateAssociationsFooter();
    const summary = await p.apply();
    if (!alive(session)) return;
    ob.busy = false;
    recordAssociationOutcome(p, summary);
    updateAssociationsFooter();
    // Everything confirmed by the system: move on. Otherwise stay so the user sees what still needs action.
    if (summary && !summary.error && summary.pending.length === 0 && summary.failed.length === 0) {
      go(ob.stepIndex + 1);
    }
  }

  function recordAssociationOutcome(p, summary) {
    if (!p || !p.data) return;
    const prev = ob.outcomes.associations && !ob.outcomes.associations.skipped ? ob.outcomes.associations : null;
    const confirmed = new Set(prev ? prev.confirmed : []);
    const pending = new Set(prev ? prev.pending : []);
    const failed = new Set(prev ? prev.failed : []);
    if (summary) {
      summary.confirmed.concat(summary.unchanged).forEach((id) => { confirmed.add(id); pending.delete(id); failed.delete(id); });
      summary.pending.forEach((id) => pending.add(id));
      summary.failed.forEach((id) => failed.add(id));
    }
    for (const [id, outcome] of p.results) {
      if (outcome === 'default_confirmed') { confirmed.add(id); pending.delete(id); }
    }
    if (!summary && !prev) return;
    ob.outcomes.associations = {
      confirmed: [...confirmed],
      pending: [...pending],
      failed: [...failed],
      labels: Object.fromEntries(p.data.formats.map((f) => [f.id, f.label]))
    };
  }

  // ---- Step 3: Explorer integration -----------------------------------------
  function menuPreview() {
    return `
      <div class="pz-onb-menu-preview" aria-hidden="true">
        <div class="pz-menu-group">${esc(t('选中压缩包时'))}</div>
        <div class="pz-menu-item">${esc(t('用 ParcelZip 打开'))}</div>
        <div class="pz-menu-item">${esc(t('智能解压到此处'))}</div>
        <div class="pz-menu-item">${esc(t('解压到同名文件夹'))}</div>
        <div class="pz-menu-sep"></div>
        <div class="pz-menu-group">${esc(t('选中文件或文件夹时'))}</div>
        <div class="pz-menu-item">${esc(t('压缩为 .zip'))}</div>
        <div class="pz-menu-item">${esc(t('压缩为 .7z'))}</div>
        <div class="pz-menu-item">${esc(t('添加到压缩包…'))}</div>
      </div>`;
  }

  function renderIntegration(el) {
    el.innerHTML = `
      <h1 id="pz-onb-title" class="pz-onb-title">${esc(t('在资源管理器中快速压缩和解压'))}</h1>
      <p class="pz-onb-lead">${esc(t('在文件上点右键即可解压或压缩。勾选并点击「启用并继续」后才会注册，可随时在设置中关闭。'))}</p>
      <div class="pz-onb-integration"><div class="pz-assoc-loading"><div class="spinner"></div><span>${esc(t('正在检查右键菜单状态…'))}</span></div></div>`;
    setFooter({ back: true, secondary: t('跳过'), primary: t('继续'), primaryDisabled: true });
    const session = ob.session;
    ui().invokeHost('integrationState').then((res) => {
      if (!alive(session) || STEPS[ob.stepIndex] !== 'integration') return;
      ob.integration = res.explorer;
      drawIntegration(el.querySelector('.pz-onb-integration'));
    }).catch((e) => {
      if (!alive(session) || STEPS[ob.stepIndex] !== 'integration') return;
      ob.integration = { isEnabled: false, mode: 'unknown', statusMessage: (e && e.message) || '' };
      drawIntegration(el.querySelector('.pz-onb-integration'));
    });
  }

  function drawIntegration(host) {
    const s = ob.integration;
    const enabled = !!s.isEnabled;
    if (ob.draft.enableExplorerMenu === undefined) ob.draft.enableExplorerMenu = !enabled;
    if (!ob.draft.explorerMenuStyle) ob.draft.explorerMenuStyle = s.menuStyle || 'submenu';
    const modeText = s.mode === 'modern' ? t('Windows 11 现代右键菜单')
      : s.mode === 'classic' ? t('经典右键菜单') : '';
    const statusText = enabled ? t('已启用') : (s.mode === 'unknown' ? t('未知') : t('未启用'));
    // The top-level (flat) layout only applies to the classic menu; Windows 11's modern menu ignores it.
    const flatUnavailable = s.mode === 'modern';
    host.innerHTML = `
      <div class="pz-onb-integration-grid">
        <div class="card-box pz-onb-integration-card">
          <div class="pz-onb-status-row">
            <span class="pz-badge ${enabled ? 'ok' : s.mode === 'unknown' ? 'warn' : 'muted'}">${esc(statusText)}</span>
            ${modeText ? `<span class="form-hint">${esc(modeText)}</span>` : ''}
          </div>
          ${enabled ? `<p class="form-hint">${esc(t('右键菜单已经启用，无需再次注册。'))}</p>` : `
            <label class="checkbox-row">
              <input id="pz-onb-explorer" type="checkbox" ${ob.draft.enableExplorerMenu ? 'checked' : ''} />
              <span><strong>${esc(t('启用资源管理器右键菜单'))}</strong> <span class="pz-badge accent">${esc(t('推荐'))}</span></span>
            </label>`}
          <div class="form-group pz-onb-style">
            <span class="form-label">${esc(t('右键菜单风格'))}</span>
            <div class="radio-cards">
              ${['submenu', 'flat'].map((v) => {
                const off = v === 'flat' && flatUnavailable;
                return `
                <label class="radio-card ${ob.draft.explorerMenuStyle === v ? 'selected' : ''} ${off ? 'disabled' : ''}" ${off ? 'aria-disabled="true"' : ''}>
                  <input type="radio" name="pz-onb-style" value="${v}" ${ob.draft.explorerMenuStyle === v ? 'checked' : ''} ${off ? 'disabled' : ''} />
                  <div><div class="radio-card-title">${esc(v === 'submenu' ? t('收进一个子菜单（推荐）') : t('在顶层显示常用操作'))}</div></div>
                </label>`;
              }).join('')}
            </div>
            ${flatUnavailable ? `<p class="form-hint">${esc(t('该布局仅在经典右键菜单中生效。'))}</p>` : ''}
          </div>
          ${s.isWindows11 ? `<p class="form-hint">${esc(s.modernAvailable
            ? t('Windows 11 会尽量注册到一级右键菜单；系统不允许时使用经典菜单，位于「显示更多选项」中。')
            : t('在 Windows 11 中，经典右键菜单位于「显示更多选项」中（或按住 Shift 右键）。'))}</p>` : ''}
          <div class="pz-onb-inline-result" aria-live="polite"></div>
        </div>
        ${menuPreview()}
      </div>`;
    host.querySelector('#pz-onb-explorer')?.addEventListener('change', (e) => {
      ob.draft.enableExplorerMenu = e.target.checked;
      updateIntegrationFooter();
    });
    host.querySelectorAll('input[name="pz-onb-style"]').forEach((r) => r.addEventListener('change', () => {
      if (!r.checked) return;
      ob.draft.explorerMenuStyle = r.value;
      host.querySelectorAll('.pz-onb-style .radio-card').forEach((c) => c.classList.toggle('selected', c.contains(r)));
    }));
    updateIntegrationFooter();
  }

  function updateIntegrationFooter() {
    const s = ob.integration;
    const willEnable = s && !s.isEnabled && ob.draft.enableExplorerMenu;
    setFooter({ back: true, secondary: t('跳过'), primary: willEnable ? t('启用并继续') : t('继续'), primaryDisabled: !s });
  }

  async function applyIntegrationAndContinue() {
    const s = ob.integration;
    if (!s) return;
    const style = ob.draft.explorerMenuStyle || 'submenu';
    const styleChanged = style !== (s.menuStyle || 'submenu');
    const session = ob.session;
    ob.busy = true;
    updateIntegrationFooter();
    const resultEl = ob.root.querySelector('.pz-onb-inline-result');
    try {
      if (styleChanged) await ui().saveSettings({ explorerMenuStyle: style });
      if (!s.isEnabled && ob.draft.enableExplorerMenu) {
        if (resultEl) resultEl.innerHTML = `<div class="form-hint">${esc(t('正在注册右键菜单…'))}</div>`;
        const res = await ui().invokeHost('enableShellExt');
        const after = await ui().invokeHost('integrationState');
        if (!alive(session)) return;
        ob.integration = after.explorer;
        const ok = !!(res && res.success) && after.explorer.isEnabled;
        ob.outcomes.integration = ok
          ? { enabled: true, mode: after.explorer.mode }
          : { failed: true, message: (res && res.message) || after.explorer.statusMessage };
        if (!ok) {
          ob.busy = false;
          if (resultEl) resultEl.innerHTML = `<div class="alert alert-danger">${esc(t('启用失败：%@', ob.outcomes.integration.message || ''))}</div>`;
          updateIntegrationFooter();
          return;
        }
      } else if (s.isEnabled) {
        ob.outcomes.integration = { enabled: true, mode: s.mode, already: true };
      } else {
        ob.outcomes.integration = { skipped: true };
      }
      if (!alive(session)) return;
    } catch (e) {
      if (!alive(session)) return;
      ob.busy = false;
      ob.outcomes.integration = { failed: true, message: (e && e.message) || String(e) };
      if (resultEl) resultEl.innerHTML = `<div class="alert alert-danger">${esc(t('启用失败：%@', ob.outcomes.integration.message))}</div>`;
      updateIntegrationFooter();
      return;
    }
    ob.busy = false;
    go(ob.stepIndex + 1);
  }

  // ---- Step 4: preferences ---------------------------------------------------
  function themeCard(value, label) {
    const selected = (ob.draft.theme || currentSettings().theme || 'system') === value;
    return `
      <label class="pz-theme-card ${selected ? 'selected' : ''}" data-theme-card="${value}">
        <input type="radio" name="pz-onb-theme" value="${value}" ${selected ? 'checked' : ''} />
        <span class="pz-theme-thumb ${value}" aria-hidden="true">
          <span class="pz-tt-bar"></span><span class="pz-tt-side"></span><span class="pz-tt-main"><i></i><i></i><i></i></span>
        </span>
        <span class="pz-theme-label">${esc(label)}</span>
      </label>`;
  }

  function renderPreferences(el) {
    const s = currentSettings();
    if (!ob.draft.theme) ob.draft.theme = s.theme || 'system';
    if (!ob.draft.doubleClickArchiveAction) ob.draft.doubleClickArchiveAction = s.doubleClickArchiveAction || 'open_ui';
    ob.themeBeforePreview = s.theme || 'light';
    ob.prefsSaved = false;
    const dc = ob.draft.doubleClickArchiveAction;
    el.innerHTML = `
      <h1 id="pz-onb-title" class="pz-onb-title">${esc(t('使用偏好'))}</h1>
      <p class="pz-onb-lead">${esc(t('选择外观和双击压缩包时的行为，点击「保存并继续」后生效。'))}</p>
      <div class="form-group">
        <span class="form-label">${esc(t('主题模式'))}</span>
        <div class="pz-theme-cards" role="radiogroup" aria-label="${esc(t('主题模式'))}">
          ${themeCard('system', t('跟随系统外观'))}${themeCard('light', t('浅色'))}${themeCard('dark', t('深色'))}
        </div>
      </div>
      <div class="form-group">
        <span class="form-label">${esc(t('双击压缩包时'))}</span>
        <div class="radio-cards pz-onb-dc">
          ${[
            ['open_ui', t('打开软件界面浏览'), t('先查看内容，再决定解压哪些文件（推荐）')],
            ['smart_extract', t('直接智能解压'), t('自动解压到独立文件夹；压缩包里只有一个顶层文件夹时不会再多套一层')],
            ['extract_to_folder', t('直接解压到同名文件夹'), t('总是解压到与压缩包同名的新文件夹')]
          ].map(([v, title, desc]) => `
            <label class="radio-card ${dc === v ? 'selected' : ''}">
              <input type="radio" name="pz-onb-dc" value="${v}" ${dc === v ? 'checked' : ''} />
              <div><div class="radio-card-title">${esc(title)}</div><div class="radio-card-desc">${esc(desc)}</div></div>
            </label>`).join('')}
        </div>
        <p class="form-hint">${esc(t('工具栏的「智能解压」和右键菜单中明确选择的解压位置不受此设置影响；同名文件的处理沿用「遇到同名文件或文件夹时」设置。'))}</p>
      </div>`;
    el.querySelectorAll('input[name="pz-onb-theme"]').forEach((r) => r.addEventListener('change', () => {
      if (!r.checked) return;
      ob.draft.theme = r.value;
      el.querySelectorAll('.pz-theme-card').forEach((c) => c.classList.toggle('selected', c.dataset.themeCard === r.value));
      ui().applyTheme(r.value); // live preview; reverted unless saved
    }));
    el.querySelectorAll('input[name="pz-onb-dc"]').forEach((r) => r.addEventListener('change', () => {
      if (!r.checked) return;
      ob.draft.doubleClickArchiveAction = r.value;
      el.querySelectorAll('.pz-onb-dc .radio-card').forEach((c) => c.classList.toggle('selected', c.contains(r)));
    }));
    if (ob.draft.theme !== ob.themeBeforePreview) ui().applyTheme(ob.draft.theme);
    setFooter({ back: true, secondary: t('跳过'), primary: t('保存并继续') });
  }

  async function savePreferencesAndContinue() {
    const session = ob.session;
    ob.busy = true;
    setFooter({ back: true, secondary: t('跳过'), primary: t('保存并继续'), primaryDisabled: true });
    try {
      await ui().saveSettings({ theme: ob.draft.theme, doubleClickArchiveAction: ob.draft.doubleClickArchiveAction });
      ob.prefsSaved = true;
      ob.themeBeforePreview = ob.draft.theme;
      ob.outcomes.preferences = { saved: true, theme: ob.draft.theme, doubleClick: ob.draft.doubleClickArchiveAction };
    } catch (e) {
      ob.outcomes.preferences = { failed: true, message: (e && e.message) || String(e) };
    }
    if (!alive(session)) return;
    ob.busy = false;
    go(ob.stepIndex + 1);
  }

  // ---- Step 5: summary -------------------------------------------------------
  function renderDone(el) {
    el.innerHTML = `
      <div class="pz-onb-done">
        <div class="pz-onb-check" aria-hidden="true"><svg viewBox="0 0 52 52"><circle cx="26" cy="26" r="24"/><path d="M15 27 l7.5 7.5 L37 19"/></svg></div>
        <h1 id="pz-onb-title" class="pz-onb-title">${esc(t('准备就绪'))}</h1>
        <p class="pz-onb-lead">${esc(t('以下是系统中实际生效的结果。未完成的项目可以随时在设置中继续。'))}</p>
        <div class="pz-onb-summary"><div class="pz-assoc-loading"><div class="spinner"></div></div></div>
      </div>`;
    setFooter({ back: true, secondary: t('返回修改'), primary: t('开始使用') });
    const session = ob.session;
    buildSummary().then((html) => {
      const box = el.querySelector('.pz-onb-summary');
      if (box && alive(session) && STEPS[ob.stepIndex] === 'done') box.innerHTML = html;
    });
  }

  async function buildSummary() {
    const groups = { done: [], pending: [], skipped: [], failed: [] };
    const fmt = (ids, labels) => ids.map((id) => (labels && labels[id]) || id.toUpperCase()).join(' · ');

    // File associations: counts come from a fresh system read-back, not from what we asked for.
    let assocData = null;
    try { assocData = await ui().invokeHost('assocQuery'); } catch { /* shown as unknown */ }
    const a = ob.outcomes.associations;
    if (assocData) {
      const labels = Object.fromEntries(assocData.formats.map((f) => [f.id, f.label]));
      const assocNow = assocData.formats.filter((f) => f.state === 'associated').map((f) => f.id);
      if (a && !a.skipped) {
        const confirmed = a.confirmed.filter((id) => assocNow.includes(id));
        const pending = [...new Set(a.pending.concat(a.confirmed.filter((id) => !assocNow.includes(id))))].filter((id) => !assocNow.includes(id));
        if (confirmed.length) groups.done.push(t('默认用 ParcelZip 打开：%@', fmt(confirmed, labels)));
        if (pending.length) groups.pending.push(t('等待在 Windows 设置中确认：%@', fmt(pending, labels)));
        if (a.failed.length) groups.failed.push(t('文件关联失败：%@', fmt(a.failed, labels)));
      } else {
        groups.skipped.push(t('文件关联（当前已默认关联 %d / %d）', assocData.associatedCount, assocData.total));
      }
    } else {
      groups.failed.push(t('无法读取文件关联状态'));
    }

    // Explorer menu: the line reflects the system read-back, the outcome only explains how it got there.
    const i = ob.outcomes.integration;
    let menuEnabled = null;
    try { menuEnabled = !!(await ui().invokeHost('integrationState')).explorer.isEnabled; } catch { /* unknown */ }
    if (i && i.failed && !menuEnabled) groups.failed.push(t('资源管理器右键菜单：%@', i.message || ''));
    else if (menuEnabled === true) groups.done.push(i && i.enabled && !i.already ? t('已启用资源管理器右键菜单') : t('资源管理器右键菜单（之前已启用）'));
    else if (menuEnabled === false) groups.skipped.push(t('资源管理器右键菜单未启用'));
    else groups.failed.push(t('资源管理器右键菜单：%@', t('未知')));

    const p = ob.outcomes.preferences;
    if (p && p.saved) groups.done.push(t('已保存外观与双击行为'));
    else if (p && p.failed) groups.failed.push(t('保存偏好失败：%@', p.message || ''));
    else groups.skipped.push(t('使用偏好保持不变'));

    const section = (key, title, cls) => groups[key].length ? `
      <div class="pz-onb-summary-group ${cls}">
        <div class="pz-onb-summary-title">${esc(title)}</div>
        <ul>${groups[key].map((x) => `<li>${esc(x)}</li>`).join('')}</ul>
      </div>` : '';
    return section('done', t('已完成'), 'ok')
      + section('pending', t('待系统确认'), 'pending')
      + section('skipped', t('未启用 / 已跳过'), 'muted')
      + section('failed', t('失败'), 'danger');
  }

  // ---- keyboard: focus trap, Esc closes for later, Enter = primary -----------
  window.addEventListener('keydown', (e) => {
    if (!ob.open || !ob.root) return;
    // A dialog above the onboarding (password prompt, settings…) owns the keyboard.
    if (ui().hasActiveModal?.()) return;
    const win = ob.root.querySelector('.pz-onb-window');
    if (e.key === 'Escape') {
      e.preventDefault();
      e.stopPropagation();
      if (!ob.busy) closeForLater();
      return;
    }
    if (e.key === 'Tab') {
      const focusables = [...win.querySelectorAll('button, [href], input, select, textarea, summary, [tabindex]:not([tabindex="-1"])')]
        .filter((n) => !n.disabled && n.offsetParent !== null && !n.classList.contains('invisible'));
      if (focusables.length) {
        const first = focusables[0];
        const last = focusables[focusables.length - 1];
        if (!win.contains(document.activeElement)) { e.preventDefault(); first.focus(); }
        else if (e.shiftKey && document.activeElement === first) { e.preventDefault(); last.focus(); }
        else if (!e.shiftKey && document.activeElement === last) { e.preventDefault(); first.focus(); }
      }
    } else if (e.key === 'Enter' && !e.ctrlKey && !e.altKey && !e.metaKey) {
      const tag = (e.target && e.target.tagName || '').toLowerCase();
      if (tag !== 'button' && tag !== 'summary' && tag !== 'a' && tag !== 'select' && tag !== 'textarea') {
        e.preventDefault();
        ob.root.querySelector('[data-onb="primary"]')?.click();
      }
    }
    // Keep the main window's global shortcuts away while onboarding is on top.
    e.stopPropagation();
  }, true);

  // Title-bar actions (open, new, extract, settings, theme) would act behind the overlay: pause first.
  document.addEventListener('click', (e) => {
    if (!ob.open) return; // safe while busy: async steps check alive(session)
    const btn = e.target && e.target.closest ? e.target.closest('#titlebar button') : null;
    if (btn && !btn.classList.contains('win-ctrl-btn')) suspend();
  }, true);

  hostListeners.add((msg) => {
    // A file or Explorer command arrived: never block it behind onboarding. Progress is kept.
    if (msg.event === 'onboardingSuspend') suspend();
  });

  window.ParcelOnboarding = {
    handleLaunch(info) {
      if (info && info.shouldShow) start(info);
    },
    rerun() {
      ui().invokeHost('onboardingState')
        .then((info) => start(info, { rerun: true }))
        .catch(ui().handleHostError);
    },
    isOpen: () => ob.open,
    suspend,
    createAssociationPanel
  };
})();
