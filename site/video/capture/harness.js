// Stand-in for the WebView2 host: the real Windows UI renders in a browser with a demo story.
// A story file (stories/<name>.js) runs first and sets window.__STORY = {states, preview?, thumb?}.
(() => {
  const story = window.__STORY;
  const listeners = [];
  const send = msg => setTimeout(() => listeners.forEach(fn => fn({data: JSON.stringify(msg)})), 0);

  // Generated "photos" so previews and filmstrip tiles show real content.
  const PAL = [['#1F2A44', '#E8875A', '#FFD3A1'], ['#0F3B3A', '#5FB3A1', '#F4E7C5'], ['#2B1B4A', '#D9577A', '#FFC27A'], ['#1E2B1C', '#9BBF6A', '#F2F0D8'], ['#16233B', '#6C8FD9', '#F5E6E8']];
  const photo = (seed, w = 1200, h = 800) => {
    const c = document.createElement('canvas'); c.width = w; c.height = h; const g = c.getContext('2d');
    const [a, b, d] = PAL[seed % PAL.length];
    const lg = g.createLinearGradient(0, 0, w * 0.3, h); lg.addColorStop(0, a); lg.addColorStop(0.6, b); lg.addColorStop(1, d);
    g.fillStyle = lg; g.fillRect(0, 0, w, h);
    let r = seed * 9301 + 49297; const rnd = () => ((r = (r * 9301 + 49297) % 233280) / 233280);
    for (let i = 0; i < 26; i++) {
      const x = rnd() * w, y = rnd() * h * 0.7, rad = (20 + rnd() * 90) * w / 1200;
      const rg = g.createRadialGradient(x, y, 0, x, y, rad); rg.addColorStop(0, 'rgba(255,240,220,.35)'); rg.addColorStop(1, 'rgba(255,240,220,0)');
      g.fillStyle = rg; g.beginPath(); g.arc(x, y, rad, 0, 7); g.fill();
    }
    g.fillStyle = a; g.beginPath(); g.moveTo(0, h);
    for (let x = 0; x <= w; x += w / 8) g.lineTo(x, h * (0.62 + rnd() * 0.18));
    g.lineTo(w, h); g.fill();
    g.fillStyle = 'rgba(0,0,0,.18)'; g.fillRect(0, h * 0.9, w, h * 0.1);
    return c.toDataURL('image/jpeg', 0.86);
  };
  const seedOf = id => [...id].reduce((s, ch) => s + ch.charCodeAt(0), 0);
  const isPhoto = id => /\.(jpe?g|png)$/i.test(id) && !(story.notPhotos || []).some(n => id.endsWith(n));
  window.__photo = photo;

  const preview = id => (story.preview && story.preview(id)) || (isPhoto(id) ? {kind: 'image', url: photo(seedOf(id)), kindLabel: 'JPEG 图像', width: 6000, height: 4000} : null);
  const thumb = id => (story.thumb && story.thumb(id)) || (isPhoto(id) ? {entryId: id, url: photo(seedOf(id), 240, 160)} : null);

  const first = story.states[new URLSearchParams(location.search).get('s')] || Object.values(story.states)[0];
  window.chrome = window.chrome || {};
  window.chrome.webview = {
    postMessage(raw) {
      const {id, method, params = {}} = JSON.parse(raw);
      let data = null;
      if (method === 'init') data = {settings: {theme: 'light', onboardingCompleted: true, filmstripContent: 'all'}, maximized: false, state: first, ...(window.__I18N ? {i18n: window.__I18N} : {})};
      if (method === 'loadPreview') data = preview(params.entryId || '');
      if (method === 'preloadThumbnails') {
        const items = [], skippedIds = [];
        for (const e of params.entryIds || []) { const t = thumb(e); t ? items.push(t) : skippedIds.push(e); }
        data = {items, skippedIds, lockedIds: []};
      }
      send({type: 'response', id, ok: true, data});
    },
    postMessageWithAdditionalObjects() {},
    addEventListener(type, fn) { if (type === 'message') listeners.push(fn); },
    removeEventListener() {},
  };
  window.__hostEvent = (event, data) => send({type: 'event', event, data});
})();
