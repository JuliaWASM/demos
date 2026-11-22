#!/bin/bash
# build_all.sh — the whole pipeline, one Julia process at a time (layout: WORK/dashboard = this folder,
# WORK/env the project of setup_env.jl, WORK/src the clones, WORK/node Playwright; outputs in WORK/build)
set -e
D=$(cd "$(dirname "$0")" && pwd); W=$(cd "$D/.." && pwd); cd "$W"
mkdir -p logs build
# 1. the figure, its export, the closed world, the strict compile, the native reference messages
VERIFY=error "$D/capped.sh" logs/compile.log 1200 "$D/build.jl" build compile
grep -E 'compiled in|native:|FAILED' logs/compile.log
# 2. wasm-opt -O2 (V8 rejects the unoptimized image initializer)
"$D/capped.sh" logs/optimize.log 600 "$D/optimize.jl" build/dashboard.wasm build/dashboard.opt.wasm
# 3. the event script in Node: every message must equal the native one
node --experimental-wasm-exnref "$D/js/run_wasm.mjs" build/dashboard.opt.wasm build/layout.json build/native.msgs
# 4. the page: record Bonito's JS snippets, then build the self-contained page
node "$D/js/record_jsfn.mjs" build
node "$D/js/make_page.mjs" build "$D/index.html"
cp build/dashboard.opt.wasm "$D/dashboard.wasm"
# 5. headless Chromium: strict CSP, sandboxed iframe, drag + click, screenshots
node "$D/js/check_page.mjs" "$D/index.html" build/layout.json "$D/shots"
