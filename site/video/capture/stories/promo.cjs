// Capture steps for the promo film (data generated from demo/ by promo.gen.cjs).
const PASSWORD = 'sunset26';
const {N, L} = require('../names.cjs');
module.exports = async ({page, box, rect, shot, load, row}) => {
  // 1. the "photo" opened: disguise badge + nested-archive banner
  await load('outer');
  await rect('outer.badge', page.locator('#polyglot-badge-btn'));
  await rect('outer.banner', page.locator('#nested-banner'));
  await rect('outer.row', row(N.mp4));
  await shot('outer');
  // 2. the "video" selected: the built-in player can't play it, and offers to open it as an archive
  await row(N.mp4).click();
  await page.waitForSelector('.preview-card', {timeout: 8000}).catch(() => console.log('no video error card'));
  await rect('mp4.card', page.locator('#preview-stage .preview-card'));
  await rect('mp4.open', page.locator('#preview-stage .preview-card-actions button').first());
  await shot('mp4', 1200);
  // 3. the password, as the Windows host asks for it when opening an encrypted inner archive
  await page.evaluate(p => window.__hostEvent('openDialog', {dialog: 'password', payload: p}),
    {requestId: 'r1', title: L('输入加密压缩包密码'), subtitle: L('正在打开「%@」', N.mp4)});
  await page.waitForTimeout(600);
  await rect('pw.sheet', page.locator('.modal-dialog'));
  await shot('pw0');
  for (let i = 1; i <= PASSWORD.length; i++) { await page.locator('#pw-input').type(PASSWORD[i - 1]); await shot('pw' + i, 250); }
  // 4. inside: mixed files with format badges on the filmstrip; previews in place
  await load('inner');
  await rect('inner.badge', page.locator('#polyglot-badge-btn'));
  await rect('inner.film', page.locator('#filmstrip-bar'));
  await rect('inner.list', page.locator('.file-row').first());
  await rect('inner.crumb0', page.locator('#breadcrumbs .crumb-btn').first());
  await shot('inner', 1400);
  for (const [file, name] of [['p1', N.p1], ['p2', N.p2], ['p03', N.p3], ['p3', N.md], ['p4', N.js], ['p5', N.csv], ['p6', N.clip]]) {
    await row(name).click(); await rect(file + '.row', row(name)); await shot(file, 1400);
  }
  await rect('preview', page.locator('#preview-stage'));
};
