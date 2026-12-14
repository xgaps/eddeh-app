// node scripts/readme-hero/render.js [out.png]: renders hero.html at 2x.
const { chromium } = require('playwright');
const path = require('path');
(async () => {
  const out = process.argv[2] || path.join(__dirname, '../../site/img/readme-hero.png');
  const b = await chromium.launch();
  const p = await b.newPage({ viewport: { width: 1512, height: 692 }, deviceScaleFactor: 2 });
  await p.goto('file://' + path.join(__dirname, 'hero.html'));
  await p.evaluate(() => document.fonts.ready);
  await p.screenshot({ path: out });
  await b.close();
  console.log(out);
})();
