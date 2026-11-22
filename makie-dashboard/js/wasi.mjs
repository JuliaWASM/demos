// The few WASI functions the dashboard module imports, for a browser or Node: stdout/stderr to a callback,
// clocks, random bytes; no files, no environment. (The module has no file I/O; Julia's runtime asks for the rest
// at start-up and gets "nothing there".)
export function makeWasi(print = (fd, s) => (fd === 2 ? console.warn : console.log)('[wasm]', s)) {
  let memory = null;
  const mem = () => new DataView(memory.buffer);
  const dec = new TextDecoder();
  const lines = { 1: '', 2: '' };
  const ESUCCESS = 0, EBADF = 8, ENOENT = 44, ENOSYS = 52;
  const wasi = {
    fd_write(fd, iovs, n, nwritten) {
      const v = mem(); let total = 0;
      for (let i = 0; i < n; i++) {
        const p = v.getUint32(iovs + 8 * i, true), len = v.getUint32(iovs + 8 * i + 4, true);
        if (fd === 1 || fd === 2) {
          lines[fd] += dec.decode(new Uint8Array(memory.buffer, p, len));
          let k; while ((k = lines[fd].indexOf('\n')) >= 0) { print(fd, lines[fd].slice(0, k)); lines[fd] = lines[fd].slice(k + 1); }
        }
        total += len;
      }
      v.setUint32(nwritten, total, true);
      return fd === 1 || fd === 2 ? ESUCCESS : EBADF;
    },
    clock_time_get(id, precision, out) {
      const ns = id === 0 ? BigInt(Date.now()) * 1000000n : BigInt(Math.round(performance.now() * 1e6));
      mem().setBigUint64(out, ns, true); return ESUCCESS;
    },
    random_get(buf, len) { crypto.getRandomValues(new Uint8Array(memory.buffer, buf, len)); return ESUCCESS; },
    environ_sizes_get(count, size) { mem().setUint32(count, 0, true); mem().setUint32(size, 0, true); return ESUCCESS; },
    environ_get() { return ESUCCESS; },
    args_sizes_get(count, size) { mem().setUint32(count, 0, true); mem().setUint32(size, 0, true); return ESUCCESS; },
    args_get() { return ESUCCESS; },
    fd_prestat_get() { return EBADF; },
    fd_prestat_dir_name() { return EBADF; },
    path_readlink() { return ENOENT; },
    proc_exit(code) { throw new Error('wasm: proc_exit(' + code + ')'); },
  };
  // anything else the module might import: "not supported"
  const imports = new Proxy(wasi, { get: (t, k) => (k in t ? t[k] : () => ENOSYS) });
  return { imports: { wasi_snapshot_preview1: imports }, bind(m) { memory = m; } };
}

// instantiate a compiled module and run its WASI start-up
export async function instantiate(module, print) {
  const w = makeWasi(print);
  const inst = await WebAssembly.instantiate(module, w.imports);
  w.bind(inst.exports.memory);
  inst.exports._initialize?.();
  return inst.exports;
}

// message i (1-based) of the module's queue, as bytes (WasmGC: no shared memory for Julia's arrays, so by words)
export function pullMessage(E, i) {
  const len = E.msg_len(i), out = new Uint8Array(len);
  for (let j = 1, k = 0; k < len; j++) {
    const w = E.msg_word(i, j) >>> 0;
    for (let b = 0; b < 4 && k < len; b++, k++) out[k] = (w >>> (8 * b)) & 0xff;
  }
  return out;
}
export function pullAll(E) {
  const n = E.msg_count(), msgs = [];
  for (let i = 1; i <= n; i++) msgs.push(pullMessage(E, i));
  E.clear_msgs();
  return msgs;
}
