// node --experimental-wasm-exnref run_wasm.mjs MODULE.wasm LAYOUT.json NATIVE.msgs — run the event script of
// layout.json through the module and compare every message, byte for byte, with the native reference
import fs from 'node:fs';
import { instantiate, pullAll } from './wasi.mjs';
const [wasmPath, layoutPath, nativePath] = process.argv.slice(2);
const t0 = performance.now();
const E = await instantiate(new WebAssembly.Module(fs.readFileSync(wasmPath)), (fd, s) => console.log('[wasm]', s));
const tInit = performance.now() - t0;
const L = JSON.parse(fs.readFileSync(layoutPath, 'utf8'));
const nat = fs.readFileSync(nativePath); let off = 0;
const u32 = () => { const v = nat.readUInt32LE(off); off += 4; return v; };
let same = 0, differ = 0, steps = 0, bytes = 0; const times = [];
for (const s of L.script) {
  const t = performance.now();
  let n;
  if (s[0] === 'move') n = E.mouse_move(s[1], s[2]);
  else if (s[0] === 'down') n = E.mouse_button(1);
  else if (s[0] === 'up') n = E.mouse_button(0);
  else if (s[0] === 'slider') n = E.set_slider(s[1], s[2]);
  else if (s[0] === 'click') n = E.click_button();
  const msgs = pullAll(E);
  times.push(performance.now() - t);
  const nn = u32();
  if (nn !== msgs.length) { console.log(`step ${steps} ${s[0]}: ${msgs.length} messages, native ${nn}`); differ++; }
  for (let k = 0; k < nn; k++) {
    const len = u32(); const ref = nat.subarray(off, off + len); off += len;
    const m = msgs[k];
    if (m && m.length === len && Buffer.compare(Buffer.from(m), ref) === 0) same++;
    else { differ++; if (differ < 5) console.log(`step ${steps} ${s[0]} msg ${k}: wasm ${m?.length} bytes, native ${len}`); }
    bytes += len;
  }
  steps++;
}
const st = [1, 2, 3, 4].map((i) => E.state(i));
console.log(`init ${tInit.toFixed(0)} ms; ${steps} steps; ${same} messages identical to native, ${differ} differ; ${bytes} bytes`);
console.log(`state: A=${st[0]} f=${st[1]} shown=${st[2]} clicks=${st[3]}`);
console.log(`per step (event + messages): median ${times.sort((a, b) => a - b)[times.length >> 1].toFixed(2)} ms, max ${times[times.length - 1].toFixed(2)} ms`);
process.exit(differ === 0 ? 0 : 1);
