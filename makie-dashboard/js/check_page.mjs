// node check_page.mjs PAGE.html LAYOUT.json SHOTS_DIR — headless Chromium check of the published page:
// served with a strict CSP (no eval, no fetch) inside a sandboxed iframe (as an artifact viewer embeds it), it
// must start the module, then a mouse drag of the A slider's knob and a click of the button must change the
// figure's pixels and the module's state. Writes before/after screenshots and prints the timings.
import fs from 'node:fs';
import path from 'node:path';
import { createRequire } from 'node:module';
const here = path.dirname(new URL(import.meta.url).pathname);
const { chromium } = createRequire(path.join(process.env.PLAYWRIGHT_DIR ?? path.join(here, '..', '..', 'node'), 'package.json'))('playwright');
const [pagePath, layoutPath, shots] = process.argv.slice(2);
const L = JSON.parse(fs.readFileSync(layoutPath, 'utf8'));
fs.mkdirSync(shots, { recursive: true });
const html = fs.readFileSync(pagePath);
// the policy of WALLS.md (wall 14), verbatim: no external origin, no eval, no fetch
const CSP = "default-src 'none'; script-src 'unsafe-inline' 'wasm-unsafe-eval'";
const walls = fs.readFileSync(path.join(here, '..', 'WALLS.md'), 'utf8');
let failures = 0;
const check = (ok, what) => { console.log(`${ok ? 'ok  ' : 'FAIL'} ${what}`); if (!ok) failures++; };
check(walls.includes('`' + CSP + '`'), `the page is served with the CSP of WALLS.md: ${CSP}`);

const browser = await chromium.launch({ args: ['--enable-unsafe-swiftshader', '--use-angle=swiftshader'] });
const page = await browser.newPage({ viewport: { width: 1000, height: 1200 } });
const errors = [];
page.on('console', (m) => { if (m.type() === 'error' || m.text().includes('[wasm]')) errors.push(m.text()); });
page.on('pageerror', (e) => errors.push(String(e)));
// the only requests: the embedding page, the page itself, data: and blob: URLs. Anything else fails the check
// (and is aborted, so that it can't load)
const PAGES = new Set(['https://host.test/', 'https://dash.test/']);
const allowed = (u) => PAGES.has(u) || u.startsWith('data:') || u.startsWith('blob:');
const unexpected = [];
page.on('request', (q) => { if (!allowed(q.url())) unexpected.push(q.url()); });
await page.context().route('**/*', (r) => (allowed(r.request().url()) ? r.fallback() : r.abort('blockedbyclient')));
await page.route('https://host.test/', (r) => r.fulfill({ contentType: 'text/html', body:
  '<!doctype html><meta charset="utf-8"><iframe sandbox="allow-scripts" src="https://dash.test/" ' +
  'style="border:0;width:980px;height:1180px"></iframe>' }));
await page.route('https://dash.test/', (r) => r.fulfill({ contentType: 'text/html; charset=utf-8', body: html,
  headers: { 'Content-Security-Policy': CSP } }));
const tLoad = Date.now();
await page.goto('https://host.test/');
const frame = await (await page.waitForSelector('iframe')).contentFrame();
await frame.waitForFunction(() => window.__dash, null, { timeout: 180000 });
const tReady = Date.now() - tLoad;
const tInit = await frame.evaluate(() => window.__dash.tInit);
check(true, `page ready in ${tReady} ms (module unpacked + started in ${tInit.toFixed(0)} ms)`);
const fig = await frame.$('#mdfig');
const cbox = await (await frame.$('#mdfig canvas')).boundingBox();
// scene pixels (origin bottom left) -> page pixels
const toPage = (x, y) => [cbox.x + x * cbox.width / L.width, cbox.y + (L.height - y) * cbox.height / L.height];
const idle = () => frame.waitForFunction(() => window.__dash.idle(), null, { timeout: 30000 });
const settle = async () => { await idle(); await page.waitForTimeout(400); };
const state = () => frame.evaluate(() => [1, 2, 3, 4].map((i) => window.__dash.E.state(i)));

await page.waitForTimeout(500);
const before = await fig.screenshot({ path: path.join(shots, 'dashboard-before.png') });
const s0 = await state();

// drag the A slider's knob from A = 1.0 to the track's 80 %
const [l, b, r, t] = L.sliderA, h = t - b;
const knob = (frac) => toPage(l + h / 2 + frac * (r - l - h), b + h / 2);
const lat0 = await frame.evaluate(() => window.__dash.lat.length);
await page.mouse.move(...knob(9 / 29)); await settle();
await page.mouse.down();
for (let k = 1; k <= 12; k++) {
  await page.mouse.move(...knob(9 / 29 + (0.8 - 9 / 29) * k / 12));
  await page.waitForTimeout(30);
}
await page.mouse.up(); await settle();
await page.mouse.move(cbox.x + 5, cbox.y + 5); await settle();
const after = await fig.screenshot({ path: path.join(shots, 'dashboard-after-drag.png') });
const s1 = await state();
check(s1[0] > s0[0] + 1, `drag: A ${s0[0]} -> ${s1[0].toFixed(2)} (in wasm)`);

// click the button: the cos series hides
const [bl, bb, br, bt] = L.button;
await page.mouse.click(...toPage((bl + br) / 2, (bb + bt) / 2)); await settle();
await page.mouse.move(cbox.x + 5, cbox.y + 5); await settle();
const afterClick = await fig.screenshot({ path: path.join(shots, 'dashboard-after-click.png') });
const s2 = await state();
check(s2[2] === 0 && s2[3] === s1[3] + 1, `button: series shown ${s1[2]} -> ${s2[2]}, clicks ${s1[3]} -> ${s2[3]}`);
const lat = (await frame.evaluate(() => window.__dash.lat)).slice(lat0).sort((a, b) => a - b);

// pixel differences, decoded by the browser
const diff = (a, c) => page.evaluate(async ([a, c]) => {
  const img = async (b64) => {
    const bm = await createImageBitmap(await (await fetch('data:image/png;base64,' + b64)).blob());
    const cv = new OffscreenCanvas(bm.width, bm.height); const cx = cv.getContext('2d'); cx.drawImage(bm, 0, 0);
    return cx.getImageData(0, 0, bm.width, bm.height).data;
  };
  const [x, y] = [await img(a), await img(c)];
  let n = 0; for (let i = 0; i < x.length; i += 4) if (Math.abs(x[i] - y[i]) + Math.abs(x[i + 1] - y[i + 1]) + Math.abs(x[i + 2] - y[i + 2]) > 30) n++;
  return n;
}, [a.toString('base64'), c.toString('base64')]);
const glueFailed = await frame.evaluate(() => window.__dash.failed());
await page.goto('about:blank');
const d1 = await diff(before, after), d2 = await diff(after, afterClick);
check(d1 > 2000, `drag changed ${d1} pixels of the figure`);
check(d2 > 2000, `button changed ${d2} pixels of the figure`);
check(unexpected.length === 0, `no requests but the page's own${unexpected.length ? ': ' + unexpected.slice(0, 3).join(' | ') : ''}`);
check(!glueFailed, 'the glue reported no failure');
check(errors.length === 0, `no console errors${errors.length ? ': ' + errors.slice(0, 3).join(' | ') : ''}`);
const q = (p) => lat[Math.min(lat.length - 1, Math.floor(p * lat.length))];
console.log(`input -> next frame after the update was applied: ${lat.length} updates, median ${q(0.5).toFixed(1)} ms, ` +
  `p90 ${q(0.9).toFixed(1)} ms, max ${lat[lat.length - 1].toFixed(1)} ms`);
await browser.close();
process.exit(failures ? 1 : 0);
