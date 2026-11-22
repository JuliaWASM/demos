# Makie dashboard in WebAssembly (WGLMakie)

An interactive Makie figure, compiled to WebAssembly with WasmCodegen.jl under `verify=:error`
(`host=:wasi, trim=:safe, shell_first_mutables=true`). It has an `Axis` with `y = A sin(f x + φ)` (φ = 0) and a
second series, a heatmap of `A sin(f x) cos(f y)`, two Makie `Slider`s (A, f) and a Makie `Button` that hides
or shows the second series.

## What runs where

- **Wasm (Julia):** the Slider and Button blocks' mouse state machines, driven by the page's raw pointer events
  (scene pixels), the Observables, ComputePipeline's updates of the plots' attributes, and WGLMakie's
  `plot_updates`, encoded into Bonito's `UpdateObservable` message bytes (`wire.jl`).
- **JavaScript:** WGLMakie's three.js client and Bonito's message decoding, unchanged from `Bonito.export_static`,
  plus `js/glue.js`, which instantiates the module, forwards pointer events and passes the queued messages to
  `Bonito.process_message`. No third-party plotting JS, and no Julia server.
- **Build time:** the figure is built natively and exported (`build/raw.html`, the initial scene). The same live
  figure is serialized into the Wasm image, so observable ids match the exported session.

## Numbers (this build)

- Module: 23.8 MB from the compile, 20.3 MB after `wasm-opt -O2`, 4.8 MB gzipped. The page `index.html` is
  8.1 MB, self-contained.
- Compile: 171 s in `WasmCodegen.compile`, 2.56 GiB peak RSS for the whole `build.jl`. wasm-opt: 21 s, 2.0 GiB.
- Native and Wasm give the same bytes: the 24-step event script (two knob drags, a button press, a move away,
  `set_slider`, `click_button`) gives 76 update messages (183 kB), identical in Node (`run_wasm.mjs`). Per step,
  in Node: median 0.6 ms (event and message encoding); the first step takes about 270 ms (V8's lazy compilation).
- Headless Chromium (`check_page.mjs`, strict CSP, sandboxed iframe): ready 0.7 s after navigation, of which
  the module's unpacking and start-up take 0.45 s. From input to the next animation frame after the update was
  applied: median 1–2 ms, p90 6–10 ms, first event about 280 ms.

## Build

Folder layout: `WORK/dashboard` (this folder), `WORK/env` (`setup_env.jl`), `WORK/src` (clones of
WasmCodegen.jl, WasmCompat.jl, WasmHost.jl and Makie.jl at the commits in `WALLS.md`, with `patches/` applied),
and `WORK/node` (`npm i playwright`, with Chromium installed).

```sh
JULIA_NUM_PRECOMPILE_TASKS=4 dashboard/capped.sh logs/setup.log 1800 dashboard/setup_env.jl
dashboard/build_all.sh
```

Every Julia step runs on its own under `capped.sh`: `--heap-size-hint=6G`, `/usr/bin/time -v` and a 12 GiB
watchdog.

## Files

- `dash.jl`: the figure and its listeners (`SetA`, `SetF`, `Toggle`, `Redraw`).
- `prog.jl`: the module's entry points (`mouse_move`, `mouse_button`, `mouse_out`, `set_slider`,
  `click_button`, `state`, `msg_count`, `msg_len`, `msg_word`, `clear_msgs`).
- `wire.jl`: Bonito's message bytes, typed.
- `closeworld.jl`: pruning of dead listeners, StaticDispatch and the closed world.
- `typedblocks.jl`: the Slider and Button handlers with typed reads.
- `overrides.jl` and `text_overrides.jl`: the ComputePipeline and text overlays.
- `script.jl`: the event script.
- `build.jl`: build, export, compile and native reference. `optimize.jl`: wasm-opt.
- `js/`:
  - `wasi.mjs` and `glue.js`: the loader.
  - `make_page.mjs`: the page builder.
  - `record_jsfn.mjs`: Bonito's snippets.
  - `check_page.mjs`: the Playwright check.
  - `run_wasm.mjs`: the byte-for-byte check.
- `patches/`: the local changes to Makie (a one-line fix) and WasmCompat (error sites).
- `repros/`: small repros for `WALLS.md`.

See `WALLS.md` for what blocked what, and the workarounds.
