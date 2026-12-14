// Renders every .scene of scenes.html into <out>/<slug>.png at 2x.
// node scripts/site-scenes/shoot.js <out folder> [sheet.png]
const { chromium } = require('playwright');
const path = require('path');
(async () => {
  const out = process.argv[2], sheet = process.argv[3];
  const b = await chromium.launch();
  const p = await (await b.newContext({ viewport: { width: 1500, height: 1000 }, deviceScaleFactor: 2 })).newPage();
  const bad = [];
  p.on('requestfailed', r => bad.push(r.url()));
  await p.goto('file://' + path.join(__dirname, 'scenes.html'), { waitUntil: 'networkidle' });
  await p.waitForTimeout(300);
  for (const el of await p.$$('.scene')) {
    const slug = await el.getAttribute('data-slug');
    await el.screenshot({ path: path.join(out, slug + '.png') });
  }
  if (sheet) await p.screenshot({ path: sheet, fullPage: true });
  if (bad.length) { console.log('missing:', bad); process.exitCode = 1; }
  await b.close();
})();
