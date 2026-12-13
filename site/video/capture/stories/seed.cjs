// Capture steps for the seed story (see seed.js).
module.exports = async ({page, rect, shot, load, row}) => {
  await load('s1');
  await rect('badge', page.locator('#polyglot-badge-btn'));
  await rect('banner', page.locator('#nested-banner'));
  await rect('row', row('电影.mp4'));
  await shot('s1');
};
