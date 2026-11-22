// node make_page.mjs BUILD_DIR OUT.html [--record]
// The publishable page, one self-contained file: Bonito.export_static's page (build/raw.html: WGLMakie's client
// and the initial scene) taken apart and put back without data: scripts, fetches or eval, plus the wasm module
// (gzipped, base64) and the glue that forwards pointer events to it and its messages to Bonito.
//   - Bonito evaluates the JS snippets of the session with `new Function`, which a page's CSP may forbid: the
//     snippets are compiled into the page (`window.__JSFN`, source -> function), recorded by a first run of the
//     page with --record (record_jsfn.mjs) into BUILD_DIR/jsfn.json.
//   - The build's local paths (source locations in the session data) are blanked, same length.
import fs from 'node:fs';
import path from 'node:path';
import zlib from 'node:zlib';

const [buildDir, outPath, ...flags] = process.argv.slice(2);
const record = flags.includes('--record');
const here = path.dirname(new URL(import.meta.url).pathname);
const raw = fs.readFileSync(path.join(buildDir, 'raw.html'), 'utf8');
const layout = JSON.parse(fs.readFileSync(path.join(buildDir, 'layout.json'), 'utf8'));
const wasm = fs.readFileSync(path.join(buildDir, 'dashboard.opt.wasm'));
const b64 = (s) => Buffer.from(s, 'base64');

// ---- the parts of the exported page ----
const dataScripts = [...raw.matchAll(/data:application\/javascript;base64,([A-Za-z0-9+/=]+)/g)].map((m) => b64(m[1]).toString('utf8'));
if (dataScripts.length !== 3) throw new Error(`expected 3 data: scripts, found ${dataScripts.length}`);
let [bonitoJs, wglJs, initJs] = dataScripts;
const wglKey = raw.match(/BONITO_IMPORTS\['([^']+)'\]\s*=\s*import\(/)[1];
const styles = [...raw.matchAll(/<style>([\s\S]*?)<\/style>/g)].map((m) => m[1]).join('\n');
const body = raw.match(/<body>([\s\S]*)<\/body>/)[1].replace(/<script\b[^>]*>[\s\S]*?<\/script>/g, '');

// Bonito: snippets from the compiled map. Only the --record page (a build-time tool, opened without a CSP) keeps
// Bonito's eval, to record them; the published page has no eval at all, and a snippet that wasn't recorded throws
// (check_page.mjs, the last build step, then fails)
const evalSite = 'new Function("__lookup_interpolated", "Bonito", source)';
if (bonitoJs.split(evalSite).length !== 2) throw new Error('Bonito eval site not found once');
bonitoJs = bonitoJs.replace(evalSite, record ? `(window.__RECORD.push(source), ${evalSite})`
  : '(window.__JSFN.get(source) || window.__jsfnMissing(source))');

// WGLMakie: an inline module can't be imported, so its exports resolve the promise Bonito's snippets wait for
const exps = [...wglJs.matchAll(/^export\s*\{([^}]*)\};?\s*$/gm)];
if (!exps.length) throw new Error('WGLMakie export list not found');
const pairs = exps.flatMap((m) => m[1].split(',')).map((s) => s.trim()).filter(Boolean).map((s) => {
  const [a, b] = s.split(/\s+as\s+/); return `${JSON.stringify(b ?? a)}: ${a}`;
});
wglJs = wglJs.replace(/^export\s*\{[^}]*\};?\s*$/gm, '') + `window.__wglResolve({${pairs.join(', ')}});\n`;

// the session's messages: decoded here instead of fetched from a data: URL, local paths blanked
const initM = initJs.match(/^Bonito\.init_session\("([^"]+)", Bonito\.fetch_binary\('data:application\/octet-stream;base64,([A-Za-z0-9+/=]+)'\), "root", (false|true)\);\s*$/);
if (!initM) throw new Error('unexpected init_session script');
const sessionBytes = b64(initM[2]);
// (this folder: src/, build/; and the Julia depots, which may be elsewhere)
const prefixes = [process.env.STRIP_PREFIX ?? path.resolve(here, '..'),
  ...(process.env.JULIA_DEPOT_PATH ?? '').split(':').filter(Boolean)].map((p) => path.resolve(p));
for (const local of prefixes.map((p) => Buffer.from(p + '/')).sort((a, b) => b.length - a.length)) {
  for (let i = sessionBytes.indexOf(local); i >= 0; i = sessionBytes.indexOf(local, i)) {
    Buffer.from('build/'.padStart(local.length, '.')).copy(sessionBytes, i); i += local.length;
  }
}
if (sessionBytes.includes('/home/')) console.warn('make_page: the session data still holds a /home/ path');
const sessionGz = zlib.gzipSync(sessionBytes, { level: 9 }).toString('base64');
initJs = `Bonito.init_session(${JSON.stringify(initM[1])}, window.__inflate(${JSON.stringify(sessionGz)}), "root", ${initM[3]});\n`;

// the snippets, compiled into the page
const jsfnPath = path.join(buildDir, 'jsfn.json');
const sources = !record && fs.existsSync(jsfnPath) ? JSON.parse(fs.readFileSync(jsfnPath, 'utf8')) : [];
if (!record && sources.length === 0) throw new Error('no jsfn.json: run record_jsfn.mjs first');
const jsfn = sources.map((s) => `[${JSON.stringify(s)}, function (__lookup_interpolated, Bonito) {\n${s}\n}]`).join(',\n');

const wasmGz = zlib.gzipSync(wasm, { level: 9 });
const wasi = fs.readFileSync(path.join(here, 'wasi.mjs'), 'utf8').replace(/^export /gm, '');
const glue = fs.readFileSync(path.join(here, 'glue.js'), 'utf8');
const lt = (s) => s.replace(/<\/script/gi, '<\\/script');   // (inline scripts can't contain "</script")

const mb = (n) => (n / 1e6).toFixed(1);
const page = `<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Makie dashboard in WebAssembly</title>
<style>
${styles}
</style>
<style>
:root { --bg: #ffffff; --fg: #1b1b1f; --muted: #5f6470; --panel: #f3f4f6; --border: #d0d4db; --accent: #2b6cb0; --err: #c53030; }
@media (prefers-color-scheme: dark) { :root { --bg: #17181c; --fg: #e8e8ea; --muted: #a0a4ad; --panel: #24262c; --border: #3a3d45; --accent: #6ea8e0; --err: #fc8181; } }
html, body { margin: 0; background: var(--bg); }
.md-wrap { color: var(--fg); font: 14px/1.45 system-ui, -apple-system, Segoe UI, sans-serif; max-width: 880px; margin: 0 auto; padding: 12px; box-sizing: border-box; }
.md-wrap h1 { font-size: 1.2rem; margin: 0 0 6px; }
.md-muted { color: var(--muted); font-size: 0.9em; }
.md-wrap code { background: var(--panel); padding: 0 3px; border-radius: 3px; }
.md-status { background: var(--panel); border: 1px solid var(--border); border-radius: 6px; padding: 6px 8px; font: 12px/1.4 ui-monospace, monospace; margin: 8px 0; white-space: pre-wrap; overflow-wrap: anywhere; }
.md-status.err { border-color: var(--err); color: var(--err); }
.md-fig { width: 100%; max-width: ${layout.width}px; border: 1px solid var(--border); border-radius: 4px; overflow: hidden; background: #fff; }
.md-fig canvas { touch-action: none; width: 100% !important; height: auto !important; }
</style>
</head>
<body>
<div class="md-wrap">
<h1>A Makie dashboard, compiled to WebAssembly</h1>
<p class="md-muted">A Makie figure with a line plot, a heatmap, two Makie <code>Slider</code>s and a <code>Button</code>. Drag the sliders to change the amplitude <i>A</i> and frequency <i>f</i> of <i>y</i> = <i>A</i>&#8239;sin(<i>f</i>&#8239;<i>x</i> + <i>φ</i>), with <i>φ</i> = 0; the heatmap follows them. The button hides or shows a second series.</p>
<p class="md-muted">Everything that reacts is Julia, compiled with WasmCodegen.jl under <code>verify=:error</code>: the Slider and Button blocks' own mouse handling (the page passes them raw pointer events), the Observables, Makie's ComputePipeline that recomputes the plots' attributes, and WGLMakie's encoding of each change as a Bonito message. The JavaScript is WGLMakie's three.js renderer and Bonito's message decoder, which draw the scene and apply those messages, and a small loader that forwards pointer events and passes the messages on. No Julia server is involved. The initial scene was exported at build time from the same figure.</p>
<p class="md-muted">It needs WebAssembly GC and exception handling (<code>exnref</code>), which recent Chromium-based browsers have. The page is one ${'${SIZE}'} MB file (the ${mb(wasm.length)} MB module is gzipped inside), so the first load takes a moment. Labels and ticks are fixed: their text was laid out at build time.</p>
<div id="mdstatus" class="md-status">loading…</div>
<div class="md-fig" id="mdfig">${body}</div>
<div id="mdstate" class="md-status"></div>
</div>
<script>
${record ? 'window.__RECORD = [];' : ''}
window.__jsfnMissing = (s) => { throw new Error('a Bonito snippet that is not compiled into the page (rerun record_jsfn.mjs): ' + s.slice(0, 200)); };
window.__JSFN = new Map([
${lt(jsfn)}
]);
window.BONITO_IMPORTS = window.BONITO_IMPORTS || {};
BONITO_IMPORTS[${JSON.stringify(wglKey)}] = new Promise((res) => { window.__wglResolve = res; });
window.__inflate = (b64) => new Response(new Blob([Uint8Array.from(atob(b64), (c) => c.charCodeAt(0))]).stream()
  .pipeThrough(new DecompressionStream('gzip'))).arrayBuffer();
</script>
<script type="module">
${lt(bonitoJs)}
</script>
<script type="module">
${lt(wglJs)}
</script>
<script type="module">
${lt(initJs)}
</script>
<script type="module">
${lt(wasi)}
const LAYOUT = ${JSON.stringify({ width: layout.width, height: layout.height })};
const WASM_GZ = "${wasmGz.toString('base64')}";
const WASM_BYTES = ${wasm.length};
${lt(glue)}
</script>
</body>
</html>
`;
let out = page.replace('${SIZE}', '00.0');
out = page.replace('${SIZE}', mb(Buffer.byteLength(out)));
// the published page must not be able to evaluate code: a build error, not a page that needs 'unsafe-eval'
if (!record) {
  const evals = [...out.matchAll(/\bnew Function\s*\(|\beval\s*\(/g)].map((m) => out.slice(Math.max(0, m.index - 60), m.index + 40));
  if (evals.length) throw new Error(`the page would contain ${evals.length} eval site(s), e.g. ${JSON.stringify(evals[0])}`);
}
fs.writeFileSync(outPath, out);
console.log(`${outPath}: ${mb(Buffer.byteLength(out))} MB (wasm ${mb(wasm.length)} MB, gzipped ${mb(wasmGz.length)} MB); ${sources.length} snippets`);
