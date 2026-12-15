// Opt-in WebUI integration test. See docs/BENCHMARKS.md for jsdom setup.
const { test } = require('node:test');
const assert = require('node:assert/strict');
const { readFileSync } = require('node:fs');
const { join } = require('node:path');
const { JSDOM } = require('jsdom');

const readUI = file => readFileSync(join(__dirname, '../ParcelZip.App/WebUI', file), 'utf8');
const name = i => 'item-' + String(i).padStart(6, '0') + '.txt';

test('100k sparse listing, page changes and late responses after switching archives', async t => {
  const { window } = new JSDOM(readUI('index.html'), {
    url: 'https://parcelzip.app/', runScripts: 'outside-only', pretendToBeVisual: true
  });
  t.after(() => window.close());
  const scriptErrors = [];
  window.addEventListener('error', event => scriptErrors.push(event.message));
  const { document } = window;
  const pane = document.getElementById('filelist-body');
  Object.defineProperty(pane, 'clientHeight', { value: 600 });
  Object.defineProperty(pane, 'clientWidth', { value: 1000 });
  // jsdom has no layout. Match WebView2, where a display:none gallery list
  // keeps its previous offset and ignores attempts to move it.
  let scrollTop = 0;
  const hidden = () => document.getElementById('workspace').classList.contains('gallery');
  Object.defineProperty(pane, 'scrollTop', {
    get() { return hidden() ? 0 : scrollTop; },
    set(value) { if (!hidden()) scrollTop = value; }
  });
  window.Element.prototype.animate = () => ({ cancel() {} });
  window.HTMLElement.prototype.hidePopover = () => {};
  window.ResizeObserver = class { observe() {} disconnect() {} };
  window.matchMedia = () => ({ matches: false, addEventListener() {} });

  let send;
  const requests = [];
  const reply = (id, data) => send({ type: 'response', ok: true, id, data });
  const emit = (event, data) => send({ type: 'event', event, data });
  window.chrome = { webview: {
    addEventListener(event, listener) {
      if (event === 'message') send = data => listener({ data });
    },
    postMessage(message) {
      const { id, method, params } = JSON.parse(message);
      if (method === 'listingPage') requests.push({ id, params });
      else queueMicrotask(() => reply(id, method === 'init' ? {} : null));
    }
  } };
  const frame = () => new Promise(resolve => window.requestAnimationFrame(resolve));
  const row = i => document.getElementById('file-row-' + i);
  window.eval(readUI('app.js'));
  await frame();

  const count = 100000;
  for (let offset = 0; offset < count; offset += 2048) {
    const entries = Array.from({ length: Math.min(2048, count - offset) },
      (_, i) => ({ id: name(i + offset), size: 9, fileType: 'text' }));
    if (offset === 0) {
      entries[1] = { id: 'duplicate#2', name: 'nested.zip', normalizedPath: 'sub/nested.zip',
        path: 'sub\\nested.zip', fileType: 'archive', isKnownArchive: true, isEncrypted: true };
    }
    emit('listingChunk', { id: 'big', offset, entries });
  }
  emit('state', { isOpen: true, archivePath: 'big.zip', listingGeneration: 1,
    listingId: 'big', listingCount: count, pageSize: 256, breadcrumbs: [] });
  await frame();
  assert.equal(row(0).querySelector('.file-name-text').textContent, name(0));
  assert.equal(row(1).title, 'sub/nested.zip');
  assert.equal(row(1).querySelector('.file-name-text').textContent, 'nested.zip');
  assert.ok(row(1).querySelector('.file-badge-lock'));
  assert.ok(row(1).querySelector('.file-badge-nested'));
  assert.deepEqual(requests.map(r => r.params), [{ id: 'big', start: 0 }]);
  assert.ok(pane.querySelectorAll('.file-row').length < 50);

  // Scroll past the last row whatever the current row height is.
  const bottomScroll = window.ParcelZipUI.fileRowHeight * count + 1000;
  pane.scrollTop = bottomScroll;
  pane.dispatchEvent(new window.Event('scroll'));
  await frame();
  const last = requests.at(-1);
  assert.equal(last.params.start, 99840);
  reply(last.id, Array.from({ length: 160 }, (_, i) => ({
    id: name(99840 + i), name: name(99840 + i), fileType: 'text', formattedSize: '9 B'
  })));
  await frame();
  await frame();
  assert.equal(row(99999).querySelector('.cell-size').textContent, '9 B');

  // Switching UI language must invalidate cached paged details so localized kindLabel refreshes.
  const beforeI18nCount = requests.length;
  emit('i18n', { lang: 'en', strings: {} });
  await frame();
  assert.equal(requests.length, beforeI18nCount + 1);
  const localized = requests.at(-1);
  assert.equal(localized.params.start, 99840);
  reply(localized.id, Array.from({ length: 160 }, (_, i) => ({
    id: name(99840 + i), name: name(99840 + i), fileType: 'text', formattedSize: '9 B', kindLabel: 'TXT'
  })));
  await frame();
  await frame();
  assert.equal(row(99999).querySelector('.cell-kind').textContent, 'TXT');

  // Search and sort updates in the same directory have no position to restore.
  emit('state', { searchQuery: 'item', sortAscending: false, breadcrumbs: [] });
  assert.equal(pane.scrollTop, bottomScroll);
  document.querySelector('[data-view=gallery]').click();
  assert.ok(hidden());

  const small = { id: 'readme', name: 'readme', fileType: 'text', formattedSize: '7 B' };
  emit('state', { isOpen: true, listingGeneration: 2, archivePath: 'next.zip', entries: [small] });
  assert.equal(pane.scrollTop, 0);
  reply(requests[0].id, [{ ...small, formattedSize: 'stale' }]);
  await frame();
  await frame();
  assert.equal(row(0).querySelector('.cell-size').textContent, '7 B');
  assert.equal(pane.querySelectorAll('.file-row').length, 1);
  assert.deepEqual(scriptErrors, []);
});
