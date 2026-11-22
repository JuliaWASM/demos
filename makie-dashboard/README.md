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

- Module: 23.8 MB from the compile, 20.3 MB after `wasm-opt -O2`, 4.8 MB gzipped. The page `build/index.html`
  is 8.1 MB, self-contained.
- Compile (Julia 1.13.3): 158 s in `WasmCodegen.compile`, 2.50 GiB peak RSS for the whole `build.jl`. wasm-opt:
  20 s, 2.07 GiB.
- Native and Wasm give the same bytes: the 24-step event script (two knob drags, a button press, a move away,
  `set_slider`, `click_button`) gives 76 update messages (183 kB), identical in Node (`run_wasm.mjs`). Per step,
  in Node: median 0.6 ms (event and message encoding); the first step takes about 270 ms (V8's lazy compilation).
- Headless Chromium (`check_page.mjs`, strict CSP, sandboxed iframe): ready 0.7 s after navigation, of which
  the module's unpacking and start-up take 0.45 s. From input to the next animation frame after the update was
  applied: median 1–2 ms, p90 6–10 ms, first event about 280 ms.

## Build

Supported: **Julia 1.13** (the committed `env/Manifest.toml` was resolved with 1.13.3; with juliaup,
`juliaup add 1.13` and, if it isn't the default, `JULIA_ARGS=+1.13`), **Node ≥ 26** (tested with 26.10.0,
npm 11.19.1), git, `/usr/bin/time` (GNU time) and Linux (`capped.sh` reads `/proc`). Memory: **6 GB free RAM is
enough** (the largest peak is the precompilation, 4.40 GiB; see below). About 3 GB of disk for the clones, the
depot and Chromium.

From a clean checkout, in this folder:

```sh
./bootstrap.sh   # src/ (pinned clones, patches/), env/ (instantiate + precompile), node_modules/ (npm ci) + Chromium
./build_all.sh   # build/: the page build/index.html, the module, the logs in logs/
```

`bootstrap.sh` clones each source dependency at the full SHA below (Makie: the base, then the six fork branches
merged locally in this order with a fixed identity, date and message and without user/system git config or
hooks; the script checks the merged tree), applies `patches/`, instantiates the committed `env/Manifest.toml` (registered packages,
Bonito 5.3.1 among them, are pinned there) and runs `npm ci` from `package-lock.json` (Playwright 1.65.1) and
`playwright install chromium` (into `.cache/ms-playwright`). It can be rerun: an existing clone must be exactly its pin plus its
patch (HEAD, tracked files, no untracked non-ignored files), otherwise the script stops and lists the differences
without changing anything. `capped.sh LOG SECONDS setup_env.jl resolve` regenerates `env/` from `src/` (then commit it).

| source | repository | commit |
|---|---|---|
| WasmCodegen.jl | github.com/gbaraldi/WasmCodegen.jl | `29d35a49a5f9ccd6e95822a2087bf4356ce7c096` |
| WasmCompat.jl (+ patch) | github.com/JuliaWASM/WasmCompat.jl | `ceb589e13811a663eff460593208661d5bd63a10` |
| WasmHost.jl | github.com/JuliaWASM/WasmHost.jl | `4bfe19440617c49549f82b11ab43bde719f5ff89` |
| Makie.jl base (`ff/breaking-0.25`) | github.com/MakieOrg/Makie.jl | `f1a435436072bcbf375b25dc05229804661046cb` |
| `pr/computepipeline-static-dispatch` | github.com/asinghvi17-bot/Makie.jl | `88e4251b8a99faf72b7634e523283ee946dbf753` |
| `pr/colormap-typed` | same | `fae506b5cbae3987c4b5426d6d4c9838c24f56bd` |
| `pr/ispressed-typed` | same | `465525f9e3f9ac6b1838b8b96062ea7358cca9be` |
| `pr/julia-earcut` | same | `b58f531e3c8cd2de8052e154c4e0f3f01b93f28d` |
| `trim/axis-typed-access` | same | `d954c406224e5ed60dbcddc5e5e5ce2d521add3d` |
| `trim/cp-nesting-splat-fix` | same | `bedfca3739243ad866590a95fb82920cd28d3be9` |
| Makie.jl, merged locally (+ patch) | (built by `bootstrap.sh`) | tree `6d1fba47ea715d516d0e7ff6192efc01e2e1299c` (checked); commit `2a5f5261c22a34f3d8a473a8ccbfb6cb453d2610` |

Every Julia step runs on its own under `capped.sh`: `--heap-size-hint=6G`, `/usr/bin/time -v`, a 12 GiB / time
watchdog, and Julia's exit status (124 for a watchdog kill). `build_all.sh` empties `build/` first, stops at the
first failing step and checks that each step wrote its outputs. Peak RSS per step (`/usr/bin/time -v`, this
build from a clean checkout, 2026-11-22):

| step | peak RSS | time |
|---|---|---|
| `bootstrap.sh`: `setup_env.jl` (precompile, `JULIA_NUM_PRECOMPILE_TASKS=4`) | 4.40 GiB | 135 s |
| `build_all.sh` 1: `build.jl build compile` | 2.50 GiB | 200 s (158 s in `WasmCodegen.compile`) |
| `build_all.sh` 2: `optimize.jl` (wasm-opt -O2) | 2.07 GiB | 20 s |

The other steps run in Node (`run_wasm.mjs`, `record_jsfn.mjs`, `make_page.mjs`, `check_page.mjs`).

Variables (all optional):

- `VERIFY` (`error` by default, or `warn`): WasmCodegen's `verify`. With `warn` the compile goes on past trim
  verifier errors and writes them to `build/verifier.txt` (for diagnosis; the published build uses `error`).
- `ENTRIES`: a comma-separated subset of `Prog.ENTRIES` to compile (e.g. `ENTRIES=mouse_move,state`), to bisect
  a failing compile. The module then lacks the other entry points, so `build_all.sh` fails at step 3: run
  `capped.sh logs/x.log 1200 build.jl build compile` directly for that.
- `PROGRESS=1`: WasmCodegen prints its progress to the compile log.
- `JULIA` (one command, default `julia`), `JULIA_ARGS` (its arguments on one line, split on spaces and tabs,
  never globbed or evaluated; a value containing a newline is rejected with an error rather than silently
  truncated to its first line: e.g. `JULIA=julia JULIA_ARGS=+1.13` for a juliaup channel, or `JULIA=/path/to/julia`), `JULIA_DEPOT_PATH` (default: `depot/` here in front of the default depots),
  `JULIA_NUM_PRECOMPILE_TASKS` (bootstrap, default 4), `PLAYWRIGHT_BROWSERS_PATH` (default `.cache/ms-playwright`),
  and for `make_page.mjs` `STRIP_PREFIX` (the local path blanked in the session data, default this folder; the
  depots of `JULIA_DEPOT_PATH` are blanked too).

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
- `bootstrap.sh`, `build_all.sh`, `capped.sh`: provisioning, the pipeline, one capped Julia run.
- `env/`: the Julia project and its Manifest. `package.json`, `package-lock.json`: Playwright.
- `js/`:
  - `wasi.mjs` and `glue.js`: the loader.
  - `make_page.mjs`: the page builder.
  - `record_jsfn.mjs`: Bonito's snippets.
  - `check_page.mjs`: the Playwright check.
  - `run_wasm.mjs`: the byte-for-byte check.
- `patches/`: the local changes to Makie (a one-line fix) and WasmCompat (error sites).
- `repros/`: small repros for `WALLS.md`.

See `WALLS.md` for what blocked what, and the workarounds.
