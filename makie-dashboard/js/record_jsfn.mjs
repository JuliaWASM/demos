// node record_jsfn.mjs BUILD_DIR — the JS snippets Bonito evaluates while the exported page starts: build the page
// with --record, open it in headless Chromium, save them to BUILD_DIR/jsfn.json (make_page.mjs compiles them in)
import fs from 'node:fs';
import path from 'node:path';
import { execFileSync } from 'node:child_process';
import { createRequire } from 'node:module';
const here = path.dirname(new URL(import.meta.url).pathname);
const { chromium } = createRequire(path.join(process.env.PLAYWRIGHT_DIR ?? path.join(here, '..', '..', 'node'), 'package.json'))('playwright');
const buildDir = path.resolve(process.argv[2]);
const tmp = path.join(buildDir, 'record.html');
execFileSync('node', [path.join(here, 'make_page.mjs'), buildDir, tmp, '--record'], { stdio: 'inherit' });
const browser = await chromium.launch({ args: ['--enable-unsafe-swiftshader', '--use-angle=swiftshader'] });
const page = await browser.newPage({ viewport: { width: 1000, height: 1000 } });
page.on('pageerror', (e) => console.log('[pageerror]', String(e).slice(0, 300)));
await page.goto('file://' + tmp);
await page.waitForFunction(() => window.__dash, null, { timeout: 120000 });
const sources = [...new Set(await page.evaluate(() => window.__RECORD))];
await browser.close();
fs.writeFileSync(path.join(buildDir, 'jsfn.json'), JSON.stringify(sources));
console.log(`${sources.length} snippets recorded`);
