// Capture steps for the nested story (see nested.js for the data).
module.exports = async ({page, W, H, box, rect, shot, load, row}) => {
  await load('l1'); await box('l1.row', row('payload.zip')); await box('l1.open', page.locator('#btn-nested-open')); await shot('l1');
  await load('l2'); await box('l2.row', row('inner.7z')); await shot('l2');
  await load('l3'); await box('l3.row', row('精选原图')); await shot('l3');
  await load('l4'); await row('studio_frame_003.jpg').click(); await box('l4.row', row('studio_frame_003.jpg')); await shot('l4');
  await box('caret', page.locator('#btn-extract-menu'));
  await page.click('#btn-extract-menu'); await page.hover('#menu-extract-recursive');
  await box('recursive', page.locator('#menu-extract-recursive')); await shot('menu');
  await page.keyboard.press('Escape'); await page.mouse.click(W / 2, H - 120);
  await row('studio_frame_003.jpg').click();
  const files = ['payload.zip', 'inner.7z', '精选原图/studio_frame_002.jpg', '精选原图/studio_frame_004.jpg', '精选原图/RAW 底片/raw_0117.cr3', '说明文档/readme.pdf'];
  for (let i = 0; i <= 10; i++) {
    const p = i / 10, layer = Math.min(3, 1 + Math.floor(p * 3));
    await page.evaluate(d => window.__hostEvent('progress', d), {title: `正在逐层解压 · 第 ${layer} / 3 层`, currentItem: files[Math.min(files.length - 1, Math.floor(p * files.length))],
      fraction: p, speedText: '412 MB/s', etaText: p < 1 ? `剩余 ${Math.ceil((1 - p) * 6)} 秒` : ''});
    await shot('p' + String(i).padStart(2, '0'));
  }
  await rect('progress', page.locator('#progress-banner'));
};
