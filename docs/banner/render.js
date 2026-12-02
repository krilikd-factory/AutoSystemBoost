// node render.js <banner.html> <out.png> <W> <H> [measure]
const { chromium } = require('playwright'); const fs = require('fs');
(async () => {
  const [src, out, W, H, measure] = process.argv.slice(2);
  const b = await chromium.launch(); const p = await b.newPage({ viewport: { width: +W, height: +H }, deviceScaleFactor: 1 });
  await p.setContent(fs.readFileSync(src, 'utf8')); await p.evaluate(() => document.fonts.ready); await p.waitForTimeout(200);
  await p.screenshot({ path: out });
  if (measure) console.log(JSON.stringify(await p.evaluate(() => ['t1', 't2'].map((id) => { const e = document.getElementById(id); const r = document.createRange(); r.selectNodeContents(e); const x = r.getBoundingClientRect(); return [id, Math.round(x.left), Math.round(x.top), Math.round(x.right), Math.round(x.bottom)]; }))));
  await b.close();
})();
