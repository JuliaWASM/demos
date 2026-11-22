// The page's glue (inlined by make_page.mjs after wasi.mjs): instantiate the module, forward the canvas's pointer
// events to it (scene pixels, origin bottom left), and pass the Bonito messages it queues to WGLMakie's client,
// as Bonito's websocket would. It computes nothing about the figure itself.
const statusEl = document.getElementById('mdstatus');
const stateEl = document.getElementById('mdstate');
const canvas = document.querySelector('#mdfig canvas');
const setStatus = (s, err = false) => { statusEl.textContent = s; statusEl.classList.toggle('err', err); };
const lat = [];   // input -> next animation frame after its messages were applied (ms)
let E = null, failed = false, opened = false;

const bonito = new Promise((resolve) => { const c = () => (window.Bonito ? resolve(window.Bonito) : setTimeout(c, 5)); c(); });
// WGLMakie removes its spinner once the first frame is drawn
const drawn = bonito.then(() => new Promise((resolve) => {
  const c = () => (document.querySelector('.wglmakie-spinner') ? setTimeout(c, 10) : resolve()); c();
}));

// one message, as Bonito's websocket client applies it (after the exported session's own messages, which say
// there is no connection: the queue of lock_loading orders them)
function deliver(B, bytes) {
  return new Promise((resolve, reject) => B.lock_loading(() => Promise.resolve().then(() => {
    if (!opened) { opened = true; B.on_connection_open(() => true, false, false); }   // (client->Julia messages: dropped)
    B.process_message(B.decode_binary(bytes, false));
    resolve();
  }).catch(reject)));
}

// events run one at a time, in order; consecutive moves are coalesced
const queue = [];
let running = false;
function push(kind, a, b, t) {
  if (failed) return;
  const last = queue[queue.length - 1];
  if (kind === 'move' && last && last.kind === 'move') { last.a = a; last.b = b; return; }
  queue.push({ kind, a, b, t });
  if (!running) run();
}
// a failure stops the figure: the queue is dropped, input is ignored from here on (push) and the reason is shown
function fail(msg, e) {
  failed = true; queue.length = 0;
  if (e) console.error(e);
  setStatus(msg, true);
}
async function run() {
  running = true;
  try {
    const B = await bonito;
    while (queue.length && !failed) {
      const ev = queue.shift();
      const n = ev.kind === 'move' ? E.mouse_move(ev.a, ev.b) : ev.kind === 'down' ? E.mouse_button(1)
        : ev.kind === 'up' ? E.mouse_button(0) : ev.kind === 'out' ? E.mouse_out()
        : ev.kind === 'slider' ? E.set_slider(ev.a, ev.b) : E.click_button();
      if (n < 0) { fail('The module reported an error (see the console); the figure stops here.'); break; }
      const msgs = pullAll(E);
      for (const m of msgs) await deliver(B, m);
      if (msgs.length) {
        const t = ev.t;
        requestAnimationFrame(() => lat.push(performance.now() - t));
        showState();
      }
    }
  } catch (e) {
    // a trap or throw in the module (entry call, pullAll, state) or in Bonito applying an update
    fail('The figure stopped: ' + e, e);
  } finally {
    running = false;
  }
}
function showState() {
  const [a, f, shown, clicks] = [1, 2, 3, 4].map((i) => E.state(i));
  stateEl.textContent = `in wasm: A = ${a.toFixed(1)}, f = ${f.toFixed(1)}, cos series ${shown ? 'shown' : 'hidden'}, ${clicks} button clicks`;
}

// canvas pixels -> scene pixels (the canvas may be scaled down by CSS; Makie's y goes up)
function scenePos(e) {
  const r = canvas.getBoundingClientRect();
  return [(e.clientX - r.left) * LAYOUT.width / r.width, LAYOUT.height - (e.clientY - r.top) * LAYOUT.height / r.height];
}
function listen() {
  // one pointer drives the figure at a time: while the primary button is down, the pointer that pressed it. Its
  // release is sent on pointerup, and also on pointercancel and lostpointercapture (whose button is -1); other
  // pointers are ignored until then
  let active = null;
  canvas.addEventListener('pointermove', (e) => {
    if (active !== null && e.pointerId !== active) return;
    const [x, y] = scenePos(e); push('move', x, y, performance.now());
  });
  canvas.addEventListener('pointerdown', (e) => {
    if (e.button !== 0 || active !== null) return;
    active = e.pointerId;
    canvas.setPointerCapture(e.pointerId);
    const [x, y] = scenePos(e);
    push('move', x, y, performance.now()); push('down', 0, 0, performance.now());
    e.preventDefault();
  });
  const release = (e) => {
    if (e.pointerId !== active) return;
    active = null;
    push('up', 0, 0, performance.now());
  };
  canvas.addEventListener('pointerup', release);
  canvas.addEventListener('pointercancel', release);
  canvas.addEventListener('lostpointercapture', release);
  canvas.addEventListener('pointerleave', (e) => { if (active === null) push('out', 0, 0, performance.now()); });
}

async function main() {
  const t0 = performance.now();
  const bytes = await window.__inflate(WASM_GZ);
  let exports;
  try {
    const w = makeWasi((fd, s) => (fd === 2 ? console.warn : console.log)('[wasm]', s));
    const { instance } = await WebAssembly.instantiate(bytes, w.imports);
    w.bind(instance.exports.memory);
    instance.exports._initialize?.();
    exports = instance.exports;
  } catch (e) {
    setStatus('This browser could not start the module (it needs WebAssembly GC and exception handling with exnref): ' + e, true);
    return;
  }
  const tInit = performance.now() - t0;
  await drawn;
  E = exports;
  listen();
  showState();
  setStatus(`Ready: the ${(WASM_BYTES / 1e6).toFixed(1)} MB module was unpacked and started in ${tInit.toFixed(0)} ms. Drag a slider or click the button.`);
  window.__dash = { E, lat, tInit, push, idle: () => !running && queue.length === 0, failed: () => failed };
}
window.__dashReady = main().catch((e) => setStatus('Start-up failed: ' + e, true));
