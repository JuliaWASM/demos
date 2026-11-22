#!/bin/bash
# bootstrap.sh — provision a clean checkout for build_all.sh, in this folder:
#   src/          the source dependencies, cloned at the full SHAs below (Makie: the base branch plus six fork
#                 branches merged locally, deterministically), with patches/ applied
#   env/          the Julia project: the committed Manifest.toml instantiated (setup_env.jl, under capped.sh)
#   node_modules/ Playwright at the version of package-lock.json (npm ci), and its Chromium in .cache/
# Rerunnable: existing clones are checked against the pins instead of cloned again.
# JULIA, JULIA_DEPOT_PATH and PLAYWRIGHT_BROWSERS_PATH are taken from the environment when set.
set -euo pipefail
D=$(cd "$(dirname "$0")" && pwd); cd "$D"
export PLAYWRIGHT_BROWSERS_PATH="${PLAYWRIGHT_BROWSERS_PATH:-$D/.cache/ms-playwright}"

# ---- pins (the README's table) ----
WASMCODEGEN=(https://github.com/gbaraldi/WasmCodegen.jl 29d35a49a5f9ccd6e95822a2087bf4356ce7c096)
WASMCOMPAT=(https://github.com/JuliaWASM/WasmCompat.jl ceb589e13811a663eff460593208661d5bd63a10)
WASMHOST=(https://github.com/JuliaWASM/WasmHost.jl 4bfe19440617c49549f82b11ab43bde719f5ff89)
MAKIE=(https://github.com/MakieOrg/Makie.jl f1a435436072bcbf375b25dc05229804661046cb)   # ff/breaking-0.25
MAKIE_FORK=https://github.com/asinghvi17-bot/Makie.jl
MAKIE_BRANCHES=(   # merged in this order
  "pr/computepipeline-static-dispatch 88e4251b8a99faf72b7634e523283ee946dbf753"
  "pr/colormap-typed fae506b5cbae3987c4b5426d6d4c9838c24f56bd"
  "pr/ispressed-typed 465525f9e3f9ac6b1838b8b96062ea7358cca9be"
  "pr/julia-earcut b58f531e3c8cd2de8052e154c4e0f3f01b93f28d"
  "trim/axis-typed-access d954c406224e5ed60dbcddc5e5e5ce2d521add3d"
  "trim/cp-nesting-splat-fix bedfca3739243ad866590a95fb82920cd28d3be9"
)
MAKIE_MERGED=2a5f5261c22a34f3d8a473a8ccbfb6cb453d2610   # the local merge commit (fixed identity and dates)
MAKIE_TREE=6d1fba47ea715d516d0e7ff6192efc01e2e1299c     # its tree
JULIA_VERSION=1.13   # the Manifest's julia_version (major.minor)
NODE_MAJOR=26

die() { echo "bootstrap: $*" >&2; exit 1; }
# the patch must be applied exactly once (applied now, or found applied by an earlier run)
patch_once() {
  local dir=$1 p=$D/patches/$2
  if git -C "$dir" apply --check "$p" 2>/dev/null; then git -C "$dir" apply "$p"; echo "  applied $2"
  elif git -C "$dir" apply --reverse --check "$p" 2>/dev/null; then echo "  $2 already applied"
  else die "$2 doesn't apply to $dir (delete src/ and rerun)"; fi
}
# clone URL at SHA into src/NAME (detached), or check an existing clone's HEAD
pin() {
  local name=$1 url=$2 sha=$3 dir=src/$1
  if [ -d "$dir/.git" ]; then
    [ "$(git -C "$dir" rev-parse HEAD)" = "$sha" ] || die "$dir is not at $sha (delete it and rerun)"
    echo "  $name at $sha (existing clone)"
  else
    git clone -q --filter=blob:none --no-checkout "$url" "$dir"
    git -C "$dir" fetch -q origin "$sha"
    git -C "$dir" -c advice.detachedHead=false checkout -q --detach "$sha"
    echo "  $name at $sha"
  fi
}

echo "== tools"
command -v git >/dev/null || die "git not found"
jv=$("${JULIA:-julia}" --startup-file=no -e 'print(VERSION.major, ".", VERSION.minor)') || die "julia not found"
[ "$jv" = "$JULIA_VERSION" ] || die "julia $jv; the Manifest needs $JULIA_VERSION (e.g. juliaup add $JULIA_VERSION; JULIA='julia +$JULIA_VERSION')"
nv=$(node -p 'process.versions.node.split(".")[0]') || die "node not found"
[ "$nv" -ge "$NODE_MAJOR" ] || die "node $nv; needs >= $NODE_MAJOR"
echo "  julia $jv, node $(node --version), npm $(npm --version)"

echo "== src/"
mkdir -p src
pin WasmCodegen.jl "${WASMCODEGEN[@]}"
pin WasmCompat.jl "${WASMCOMPAT[@]}"
pin WasmHost.jl "${WASMHOST[@]}"
if [ -d src/Makie.jl/.git ]; then
  [ "$(git -C src/Makie.jl rev-parse HEAD)" = "$MAKIE_MERGED" ] || die "src/Makie.jl is not at $MAKIE_MERGED (delete it and rerun)"
  echo "  Makie.jl at $MAKIE_MERGED (existing clone)"
else
  pin Makie.jl "${MAKIE[@]}"
  (
    cd src/Makie.jl
    git remote add fork "$MAKIE_FORK"
    for b in "${MAKIE_BRANCHES[@]}"; do git fetch -q fork "${b#* }"; done
    # both sides append a testset to the end of this file: keep both
    echo "ComputePipeline/test/unit_tests.jl merge=union" > .git/info/attributes
    # a fixed identity and date make the merge commits, and so the final SHA, the same on every machine
    export GIT_AUTHOR_NAME=bootstrap GIT_AUTHOR_EMAIL=bootstrap GIT_COMMITTER_NAME=bootstrap GIT_COMMITTER_EMAIL=bootstrap
    export GIT_AUTHOR_DATE=2026-11-22T00:00:00Z GIT_COMMITTER_DATE=2026-11-22T00:00:00Z
    git checkout -q -b local-merge
    for b in "${MAKIE_BRANCHES[@]}"; do
      git merge -q --no-edit "${b#* }" >/dev/null || die "merging ${b% *} failed"
    done
  )
  [ "$(git -C src/Makie.jl rev-parse 'HEAD^{tree}')" = "$MAKIE_TREE" ] || die "src/Makie.jl: the merged tree is not $MAKIE_TREE"
  [ "$(git -C src/Makie.jl rev-parse HEAD)" = "$MAKIE_MERGED" ] || die "src/Makie.jl: the merge commit is not $MAKIE_MERGED"
  echo "  Makie.jl merged: $MAKIE_MERGED (tree $MAKIE_TREE)"
fi
patch_once src/Makie.jl Makie-mousestatemachine.diff
patch_once src/WasmCompat.jl WasmCompat-unregistered-listener-site.diff

echo "== env/ (Julia: instantiate the committed Manifest, precompile)"
mkdir -p logs
mode=instantiate; [ -f env/Manifest.toml ] || mode=resolve
JULIA_NUM_PRECOMPILE_TASKS="${JULIA_NUM_PRECOMPILE_TASKS:-4}" "$D/capped.sh" logs/setup.log 3600 "$D/setup_env.jl" $mode

echo "== node_modules/ (npm ci) and Chromium"
npm ci --no-audit --no-fund > logs/npm.log 2>&1 || { tail -20 logs/npm.log; die "npm ci failed"; }
npx --no-install playwright install chromium >> logs/npm.log 2>&1 || { tail -20 logs/npm.log; die "playwright install failed"; }
echo "  playwright $(node -p 'require("playwright/package.json").version'), browsers in $PLAYWRIGHT_BROWSERS_PATH"
echo "bootstrap: ok; next: ./build_all.sh"
