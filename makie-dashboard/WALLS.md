# Walls: Makie dashboard (WGLMakie) compiled to WebAssembly

Each wall gives what happened, a repro, the package, the workaround used here and a proposed fix. File names
are under `deliverable/dashboard/` (in the repo, `makie-dashboard/`). The stack is WasmCodegen.jl `29d35a4`
(main), WasmCompat.jl `ceb589e`, Makie `ff/breaking-0.25` plus the fork's branches `pr/computepipeline-static-dispatch`,
`pr/colormap-typed`, `pr/ispressed-typed`, `pr/julia-earcut`, `trim/axis-typed-access` and `trim/cp-nesting-splat-fix`
(merged locally), Bonito 5.3.1 and Julia 1.12 (rebuilt with Julia 1.13.3; the full SHAs, and how
`bootstrap.sh` provisions them, are in the README). Builds are strict: `verify=:error, host=:wasi, trim=:safe,
shell_first_mutables=true, on_unsupported=:error`.

Every Julia step ran on its own with `--heap-size-hint=6G` under `capped.sh` (`/usr/bin/time -v` and a 12 GiB watchdog).

## Peak RSS per step

| step | peak RSS | time |
|---|---|---|
| precompile (`JULIA_NUM_PRECOMPILE_TASKS=4`) | 4.4 GiB | 91 s |
| `build.jl build compile` (final, c_full12) | 2.56 GiB | 212 s (171 s in `WasmCodegen.compile`) |
| `build.jl` before the theme listeners were pruned (c_full1/2: 115 MB module) | 4.86 GiB | 300 s |
| `build.jl` with the live observables as closed-world roots (c_full8, wall 9) | **12.35 GiB, killed** | 111 s |
| `click_button` with narrowed roots (earlier session, wall 9) | **9.2, then 18.3 GiB: OOM-killed** | n/a |
| `optimize.jl` (wasm-opt -O2) | 2.0 GiB | 21 s |
| native checks (`listeners`-mode builds, spies) | 1.2–1.5 GiB | 40 s |

## 1. WasmCodegen: invalid Wasm for `GridLayoutBase.update!(::GridLayout)` (`WasmValidationError`)

- **What happened:** with the layout's listeners kept, the strict compile fails at validation (logs compile1–4:
  `EMIT FAILED IN: MethodInstance for GridLayoutBase.update!(::GridLayout)`). The bad instruction is in the
  lowering of the `fpiseq` intrinsic (`isequal` on floats, `src/intrinsics.jl:230`): an operand arrives as a
  boxed reference where `f32.reinterpret`/`f32.ne` expect an `f32`.
- **Repro:** `build.jl build compile` with `prune_layout!` removed from `CloseWorld.static_fixes!`. A standalone
  repro (`repros/gridlayout_update.jl`, which compiles `update!` on a fresh `GridLayout()`) doesn't get that far:
  it first fails on GridLayoutBase's own dynamic code (wall 2). The small `isequal` cases in `repros/fpiseq.jl`
  (narrowed `Union{Nothing,Float32}` fields, tuples of them) all compile fine.
- **Workaround:** the layout is fixed. `prune_layout!` removes every listener of the layout observables (54
  listeners of 9 layoutables), so no relayout runs at run time.
- **Proposed fix (WasmCodegen):** in the `fpiseq` branch, unbox (or `ref.cast` and `struct.get`) an operand
  whose local is a reference before the reinterpret, as other float intrinsics do via `push_val!` with the
  expected type. Then add the failing `update!` IR as a test.

## 2. GridLayoutBase: a live layout is not trim-safe

- **Repro:** `repros/gridlayout_update.jl` with `verify=:warn` reports 20 unsupported constructs, e.g. a dynamic
  `layoutobservables(::Any)` (`reporteddimensionsobservable`, `suggestedbboxobservable`, from `GridContent`'s
  untyped `content`), and `isa` against a run-time `Type{<:Side}` in `protrusion(::GridContent, ::Left)`.
- **Workaround:** as wall 1, a fixed layout.
- **Proposed fix (GridLayoutBase):** dispatch on the side via `Val`/singleton methods instead of `isa` against a
  computed type, and make the `GridContent` content accessors typed (or a closed `Union` of layoutables).

## 3. Makie: `Mouse = Makie.Mouse` in `_addmouseevents!` captures a Module

- **What happened:** `makielayout/mousestatemachine.jl` binds a local alias of a module, which the mouse
  closures capture. The closures then read a non-constant global (a captured `Module`), which a trimmed
  program can't compile.
- **Repro:** compile any Block's mouse handling (e.g. `Prog.mouse_move`) without the patch.
- **Fix (Makie, one line):** delete the alias (`patches/Makie-mousestatemachine.diff`). `Mouse` is already in scope.

## 4. Makie Blocks: untyped attribute reads in the Slider and Button handlers

- **What happened:** a Block's attributes are `ComputePipeline.Computed`, whose `[]` infers as `Any`. Slider's
  closures (`slider.jl:67, 111, 135, 143, 152, 162`), `set_close_to!`, `closest_index`, `closest_index_inexact`,
  `closest_fractionindex` and the Button's click handler (`button.jl:76`) read `sliderrange[]`, `value[]`,
  `clicks[]`, `horizontal[]` and `snap[]`, then make dynamic calls with the results.
- **Workaround:** `typedblocks.jl` overlays the same methods (Wasm only), with each read asserted to the type
  it has in this figure. The types are recorded natively when the figure is built.
- **Proposed fix (Makie):** typed reads in the block code (`sl.range[]::typeof(...)` from the block's
  type parameters), or typed `Computed` access (`ComputePipeline` returning `T` for a node of known output type).

## 5. Makie Button: the color `map!` explodes the closed world

- **What happened:** the Button's colors are `map!(mousestate, out, active, hover)` with a callback that calls
  `to_color` on an untyped attribute read. WasmCompat's closed world calls it with every combination of the
  untyped observables' value types: 2143 unsupported call signatures in the first build.
- **Workaround:** `TypedBlocks.fix_button_colors!` replaces the two maps natively by a typed listener of
  `mousestate` (`ButtonColors`), with the three colors fixed at build time.
- **Proposed fix (Makie):** convert the color attributes once (a typed ComputePipeline node of `RGBAf`) and
  map over those.

## 6. ComputePipeline: abstractly typed results and inputs

- **What happened:** `setindex!(::Computed)`, `set_result!`/`set_one!` with an abstract result `Tuple`,
  `locked_resolve!(::Input)` and resolving more than 32 inputs are dynamic. StaticDispatch didn't see inputs
  fed by an `add_or_connect_value!` closure (a scatter's `markersize`): `StaticDispatchError(:input, :markersize)`.
- **Workaround:** `overrides.jl` (narrowing overlays: the value must have the node's type, otherwise a clear
  error), and `closeworld.jl`'s `graph_input` finds those inputs.
- **Proposed fix (ComputePipeline):** carry the narrowing into `pr/computepipeline-static-dispatch`, and have
  `StaticDispatch.observable_inputs` follow `add_or_connect_value!` connections.

## 7. Makie: small dynamic spots on the update path

- `marker_to_sdf_shape(::UnionAll)` (a `Circle`/`Rect` type as the marker) is a dynamic call. Overlaid for the
  two types used (`overrides.jl`).
- `to_font(::Attributes, ::Symbol)` looks fonts up in the theme (`Any`). Replaced by a build-time table
  (`text_overrides.jl`).
- `text.jl:74-79` builds `Tuple{<:...}` types at run time (`Core._typevar`, not compilable). Replaced by
  methods whose signatures are built when they are defined (`text_overrides.jl`).
- **Proposed fixes (Makie):** dispatch on `Type{Circle}`/`Type{Rect}`, type the font lookup, and use methods
  for the text-argument tests.

## 8. Text: no FreeType, no text layout at run time

- **What happened:** glyph rendering (FreeType) and text layout with `PlotSpec`s (`text.jl:742` creates plots
  at run time, compiled even for empty specs) can't be compiled.
- **Workaround:** `text_overrides.jl` builds the glyph atlas and font tables at build time and overlays the
  text recipe so that specs must be empty. Labels and ticks keep their build-time layout. Only the Button
  label's color changes.
- **WGLMakie detail:** `glyph_data` is a `Dict{Symbol,Any}` that ComputePipeline compares with `isequal` over
  `Any`. A first workaround (always "changed") resent `glyph_data` on every Button hover, which wire.jl
  couldn't encode. It is now compared with its real value types (`Vector{UInt32}`, `Vector{Float32}`), as natively.
- **Proposed fix (WGLMakie):** a concrete struct or NamedTuple for `glyph_data`.

## 9. WasmCompat Observables: the closed world's reach, and memory

- **(a) Unrecorded live listeners (run time):** the closed world records each observable's listeners by
  observable type, from a search of the roots that stops three fields deep (`SCAN_DEPTH = 3`). The Sliders'
  `value` and Button's `clicks` observables (`Observable{Any}`, listened to by the dashboard's `SetA`, `SetF`
  and `Toggle`) are deeper than that. The module compiled, then every drag and click threw `a listener of a type
  not in the closed world` (`[call_listener of Observable{Any}, 1 listener types]`).
  - **Repro:** `closeworld.jl` without `declare_live_listeners!`.
  - **Workaround:** `declare_live_listeners!` declares (`register_listener!`, `register_value!`) only the missing
    (observable, listener) pairs of the 76 live observables (the ones the events reach). That gives 3 pairs, at
    no measurable cost.
- **(b) Wider roots grow the compile past 12 GiB:** the obvious fix, adding the live observables as roots, made
  the compile climb to 12.35 GiB, and the watchdog killed it (c_full8; the build before peaked at 2.7 GiB). In
  the earlier session, narrowing the roots to the events and the blocks' observables made the inference of
  `click_button` grow until the process was OOM-killed (9.2 GiB, then 18.3 GiB). Both times, the search reached
  many more listener types, and each type's listeners compile together behind one dispatch point.
- **(c) Dead listeners are compiled:** a listener type recorded once is compiled for every observable of that
  type. `prune_events!`, `prune_layout!`, `prune_theme!` and `prune_dead!` (`closeworld.jl`) remove listeners
  that can't fire at run time (546 listeners on 549 dead observables) before closing the world.
- **Diagnostics:** the error didn't say where it came from. `patches/WasmCompat-unregistered-listener-site.diff`
  tags each throw site (the generated `call_listener` names the observable type and how many listener types it
  knows), which found (a) in one build.
- **Proposed fix (WasmCompat):** record the listeners of every observable reachable through listeners and
  inputs, without the depth cut, but don't scan further from them. Better, record by (observable, listener)
  pairs from a liveness pass like `prune_dead!`. Merge the site-tag patch.

## 10. Theme listeners keep orphan graphs in the image (V8: too many globals)

- **What happened:** listeners that `add_theme!` and `CURRENT_DEFAULT_THEME` attach keep 833 compute graphs of
  discarded plots reachable. The serialized heap had 1.29 M objects, so the 115 MB module failed to load:
  `globals count of 1293286 exceeds internal limit of 1000000` (V8).
- **Workaround:** `prune_theme!` removes 684 such listeners. The image drops to about 101 k objects and the
  module to 23.8 MB.
- **Proposed fix:** Makie: weak or removable theme listeners for plots that are gone. WasmCodegen: a warning
  when the image nears V8's limit, and/or arrays of globals.

## 11. V8: `jl_init_image` has too many locals unless optimized

- **What happened:** the unoptimized 23.8 MB module fails to instantiate (`local count too large` in
  `jl_init_image`). After `wasm-opt -O2` (`optimize.jl`, a separate 21 s, 2 GiB step) it loads: 20.3 MB.
- **Proposed fix (WasmCodegen):** split the image initializer into chunks.

## 12. Tasks reachable from the figure (`serializing a Task`)

- **What happened:** the export's Bonito session and WGLMakie screen hold Tasks, and so do WGLMakie's
  `watch_glyphs` listeners on every plot. A module can't contain them.
- **Workaround:** `remove_session_listeners!`. `build.jl` also detaches the session and every scene's
  `current_screens` while compiling.
- **Proposed fix (WGLMakie/Bonito):** a static export mode that doesn't leave session listeners on the plots.

## 13. Bonito's wire format is serialized dynamically

- **What happened:** `Bonito.serialize_binary` of a `Dict{String,Any}` message (MsgPack over `Any`) isn't
  trim-safe.
- **Workaround:** `wire.jl` encodes WGLMakie's `plot_updates` where their types are known (overlay of
  `WGLMakie.plot_updates`), into Bonito's exact bytes. It is checked natively against Bonito for each of the 76
  updates of the event script, and the Wasm run gives the same bytes as native for all of them (`run_wasm.mjs`).
- **Proposed fix (Bonito):** a typed encoder for `UpdateObservable` messages.

## 14. The static page under a strict CSP (Bonito export)

- **What happened:** `export_static` pages evaluate JS snippets with `new Function` (blocked without
  `'unsafe-eval'`), fetch the session from a `data:` URL (blocked by `connect-src`), and import WGLMakie from a
  `data:` module.
- **Workaround:** `make_page.mjs` inlines the bundles as modules and decodes the session in place. It compiles
  the 11 snippets into the page (`window.__JSFN`, recorded by `record_jsfn.mjs`), and blanks the build's local
  paths in the session data (same length). `check_page.mjs` runs the page in a sandboxed iframe with exactly this policy (no external origin, no
  eval, no fetch; it fails on any request other than the page itself and `data:`/`blob:` URLs):
  `default-src 'none'; script-src 'unsafe-inline' 'wasm-unsafe-eval'; style-src 'unsafe-inline'`.
  The published page has no eval fallback: a snippet missing from `jsfn.json` throws, and `make_page.mjs`
  refuses to write a page with an eval site.
- **Proposed fix (Bonito):** a CSP-safe `export_static` option that emits the snippets as functions.

## 15. Smaller notes

- JSON3 couldn't be added to the env (Parsers compat with the stack), so `layout.json` is written by hand.
- Synchronous exports (no JSPI): an event runs to completion in Wasm. Moves are coalesced while an event runs.
- The first event takes about 280 ms (V8 compiles the module's functions lazily on first call). Later events
  take 1–10 ms to the next frame.
- In the screenshots, the heatmap looks smoothed in the exported initial scene and blocky after its first
  update (same bytes as a native update). That's WGLMakie's client, not investigated.
- Scope cuts that follow from walls 1, 2 and 8: fixed layout, fixed axis limits, no camera interaction, and
  text laid out at build time.
