// Capture steps for the disguise story (see disguise.js for the data).
const PASSWORD = 'sunset26';
module.exports = async ({page, box, rect, shot, load, row}) => {
  // 1. the outer zip, then the "photo" selected: the hex inspector shows a 7z signature
  await load('a1'); await box('a1.row', row('旅行照片.jpg')); await shot('a1');
  await row('旅行照片.jpg').click(); await page.waitForTimeout(700);
  const toggle = page.locator('#btn-preview-mode-toggle');
  if (await toggle.isVisible() && !(await page.locator('.hex-table, .hex-view, pre').first().isVisible().catch(() => false))) await toggle.click();
  await rect('a1.preview', page.locator('#preview-stage'));
  await shot('a1sel');
  // 2. double-click → the host asks for the password
  await page.evaluate(() => window.__hostEvent('openDialog', {dialog: 'password', payload: {requestId: 'r1', title: '输入压缩包密码', subtitle: '「旅行照片.jpg」需要密码。'}}));
  await page.waitForTimeout(600);
  await rect('pw.sheet', page.locator('.modal-dialog')); await box('pw.ok', page.locator('#pw-ok')); await box('pw.input', page.locator('#pw-input'));
  await shot('pw0');
  for (let i = 1; i <= PASSWORD.length; i++) { await page.locator('#pw-input').type(PASSWORD[i - 1]); await shot('pw' + i, 250); }
  // 3. inside: mixed files, format badges on the filmstrip, previews
  await load('b1');
  await rect('b.filmstrip', page.locator('#filmstrip-bar'));
  const picks = [['b1', '01_海边日落.jpg'], ['b2', '游记.md'], ['b3', 'route.js'], ['b4', '行程安排.csv'], ['b5', '航拍片段.srt']];
  for (const [file, name] of picks) { await box(file + '.row', row(name)); await row(name).click(); await shot(file, 1100); }
  await rect('b.preview', page.locator('#preview-stage'));
};
