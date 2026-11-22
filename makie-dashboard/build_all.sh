#!/bin/bash
# build_all.sh — the whole pipeline, one Julia process at a time, after bootstrap.sh (src/ the pinned clones, env/
# the Julia project, node_modules/ Playwright). Outputs in build/ (the page: build/index.html), logs in logs/.
# build/ is emptied first and every step must write its outputs, so a failed step can't leave an old output for
# the next one; any failure stops the build with a non-zero status.
# VERIFY (error|warn, default error), ENTRIES and PROGRESS are passed to build.jl (see the README).
set -euo pipefail
D=$(cd "$(dirname "$0")" && pwd); cd "$D"
export PLAYWRIGHT_BROWSERS_PATH="${PLAYWRIGHT_BROWSERS_PATH:-$D/.cache/ms-playwright}"
export VERIFY="${VERIFY:-error}"
rm -rf build; mkdir -p build logs
stamp=build/.start; touch "$stamp"
# every listed output must exist, be non-empty and be newer than the start of the build
need() { for f; do [ -s "$f" ] && [ "$f" -nt "$stamp" ] || { echo "build_all: $f was not written" >&2; exit 1; }; done; }
step() { echo; echo "== $*"; }

step "1. the figure, its export, the closed world, the strict compile, the native reference messages"
rm -f logs/compile.log
"$D/capped.sh" logs/compile.log 1200 "$D/build.jl" build compile
grep -E '^(closed the world|compiled in|COMPILE FAILED)' logs/compile.log || true
grep -q '^compiled in' logs/compile.log || { echo "build_all: no 'compiled in' line in logs/compile.log" >&2; exit 1; }
need build/raw.html build/layout.json build/dashboard.wasm build/native.msgs

step "2. wasm-opt -O2 (V8 rejects the unoptimized image initializer)"
rm -f logs/optimize.log
"$D/capped.sh" logs/optimize.log 600 "$D/optimize.jl" build/dashboard.wasm build/dashboard.opt.wasm
need build/dashboard.opt.wasm

step "3. the event script in Node: every message must equal the native one"
node --experimental-wasm-exnref "$D/js/run_wasm.mjs" build/dashboard.opt.wasm build/layout.json build/native.msgs

step "4. the page: record Bonito's JS snippets, then build the self-contained page"
node "$D/js/record_jsfn.mjs" build
need build/jsfn.json
node "$D/js/make_page.mjs" build build/index.html
need build/index.html

step "5. headless Chromium: strict CSP, sandboxed iframe, drag + click, screenshots"
node "$D/js/check_page.mjs" build/index.html build/layout.json build/shots
echo; echo "build_all: ok, the page is build/index.html"
