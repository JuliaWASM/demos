#!/bin/bash
# bootstrap.sh — provision a clean checkout for build_all.sh, in this folder:
#   src/          the source dependencies, cloned at the full SHAs below (Makie: the base branch plus six fork
#                 branches merged locally, deterministically), with patches/ applied
#   env/          the Julia project: the committed Manifest.toml instantiated (setup_env.jl, under capped.sh)
#   node_modules/ Playwright at the version of package-lock.json (npm ci), and its Chromium in .cache/
# Rerunnable: an existing clone must be exactly its pin plus its patch (or the bare pin, then the patch is applied);
# anything else (other commits, edits, untracked files) stops the script with the differences, and nothing in it
# is changed. JULIA, JULIA_ARGS, JULIA_DEPOT_PATH and PLAYWRIGHT_BROWSERS_PATH are taken from the environment.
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
MAKIE_TREE=6d1fba47ea715d516d0e7ff6192efc01e2e1299c   # the tree of the merge: what is checked
MAKIE_MERGED=2a5f5261c22a34f3d8a473a8ccbfb6cb453d2610 # the merge commit itself (for reference; not checked)
JULIA_VERSION=1.13   # the Manifest's julia_version (major.minor)
NODE_MAJOR=26
# JULIA is one command; JULIA_ARGS its extra arguments on one line, split on spaces and tabs (no globbing, no
# eval), e.g. JULIA=julia JULIA_ARGS=+1.13 for juliaup's channel selector. A newline in it is an error.
JULIA=${JULIA:-julia}
die() { echo "bootstrap: $*" >&2; exit 1; }
case ${JULIA_ARGS:-} in *$'\n'*) die "JULIA_ARGS contains a newline; put its arguments on one line, separated by spaces" ;; esac
read -r -a JARGS <<< "${JULIA_ARGS:-}"

TMPD=$(mktemp -d); trap 'rm -rf "$TMPD"' EXIT
# git without user/system config and hooks, for what must come out the same on every machine: the checkouts,
# the merges (no merge.log, no signing, explicit messages) and the checks of the worktrees
giso() {
  GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 \
    git -c core.hooksPath=/dev/null -c merge.log=false -c commit.gpgsign=false -c advice.detachedHead=false "$@"
}
# the tree of DIR's worktree as it would be committed (tracked files and untracked non-ignored ones), computed in
# a fresh temporary index read from HEAD, not a copy of the clone's own index (which is left alone): its
# assume-unchanged and skip-worktree flags would make add -A skip those paths and hide their edits
worktree_tree() {
  local dir=$1 idx=$TMPD/index
  rm -f "$idx"
  GIT_INDEX_FILE=$idx giso -C "$dir" read-tree HEAD
  GIT_INDEX_FILE=$idx giso -C "$dir" add -A
  GIT_INDEX_FILE=$idx giso -C "$dir" write-tree
}
# the tree of DIR's HEAD with PATCH applied (in a temporary index)
patched_tree() {
  local dir=$1 p=$2 idx=$TMPD/index
  rm -f "$idx"
  GIT_INDEX_FILE=$idx giso -C "$dir" read-tree HEAD
  GIT_INDEX_FILE=$idx giso -C "$dir" apply --cached "$p" || die "patches/${p##*/} doesn't apply to $dir"
  GIT_INDEX_FILE=$idx giso -C "$dir" write-tree
}
# DIR's worktree must be exactly HEAD plus PATCH (or HEAD alone when no PATCH is given). A pristine HEAD gets the
# patch applied; anything else stops with the differences listed. Nothing in DIR is reset or deleted.
settle() {
  local dir=$1 name=${2:-} head want have untracked
  head=$(giso -C "$dir" rev-parse 'HEAD^{tree}')
  if [ -n "$name" ]; then want=$(patched_tree "$dir" "$D/patches/$name"); else want=$head; fi
  have=$(worktree_tree "$dir")
  if [ "$have" = "$want" ]; then
    echo "  $dir: worktree verified${name:+ (pin + $name)}"
  elif [ "$have" = "$head" ]; then
    giso -C "$dir" apply "$D/patches/$name"
    [ "$(worktree_tree "$dir")" = "$want" ] || die "$dir: applying $name didn't give the expected tree $want"
    echo "  $dir: applied $name"
  else
    untracked=$(giso -C "$dir" ls-files --others --exclude-standard)
    {
      echo "bootstrap: $dir is not exactly its pin${name:+ plus patches/$name}; differences (A extra, D missing, M changed):"
      giso -C "$dir" diff --no-renames --name-status "$want" "$have" | sed 's/^/    /'
      [ -z "$untracked" ] || { echo "  of which untracked (not ignored):"; echo "$untracked" | sed 's/^/    /'; }
      echo "  bootstrap changed nothing in $dir: commit, stash or move these edits elsewhere, or delete $dir and rerun"
    } >&2
    exit 1
  fi
}
# clone URL at SHA into src/NAME (detached), or check an existing clone's HEAD
pin() {
  local name=$1 url=$2 sha=$3 dir=src/$1
  if [ -d "$dir/.git" ]; then
    [ "$(git -C "$dir" rev-parse HEAD)" = "$sha" ] || die "$dir: HEAD is $(git -C "$dir" rev-parse HEAD), not $sha (delete $dir and rerun)"
    echo "  $name at $sha (existing clone)"
  else
    git clone -q --filter=blob:none --no-checkout "$url" "$dir"
    git -C "$dir" fetch -q origin "$sha"
    giso -C "$dir" checkout -q --detach "$sha"
    echo "  $name at $sha"
  fi
}

echo "== tools"
command -v git >/dev/null || die "git not found"
command -v "$JULIA" >/dev/null || die "JULIA=$JULIA is not a command (arguments go in JULIA_ARGS, e.g. JULIA=julia JULIA_ARGS=+$JULIA_VERSION)"
jv=$("$JULIA" "${JARGS[@]}" --startup-file=no -e 'print(VERSION.major, ".", VERSION.minor)') || die "$JULIA ${JULIA_ARGS:-} failed"
[ "$jv" = "$JULIA_VERSION" ] || die "julia $jv; the Manifest needs $JULIA_VERSION (e.g. juliaup add $JULIA_VERSION; JULIA_ARGS=+$JULIA_VERSION)"
nv=$(node -p 'process.versions.node.split(".")[0]') || die "node not found"
[ "$nv" -ge "$NODE_MAJOR" ] || die "node $nv; needs >= $NODE_MAJOR"
echo "  julia $jv, node $(node --version), npm $(npm --version)"

echo "== src/"
mkdir -p src
pin WasmCodegen.jl "${WASMCODEGEN[@]}"
pin WasmCompat.jl "${WASMCOMPAT[@]}"
pin WasmHost.jl "${WASMHOST[@]}"
if [ -d src/Makie.jl/.git ]; then
  t=$(git -C src/Makie.jl rev-parse 'HEAD^{tree}')
  [ "$t" = "$MAKIE_TREE" ] || die "src/Makie.jl: HEAD's tree is $t, not the merged tree $MAKIE_TREE (delete it and rerun)"
  echo "  Makie.jl at tree $MAKIE_TREE (existing clone)"
else
  pin Makie.jl "${MAKIE[@]}"
  (
    cd src/Makie.jl
    git remote add fork "$MAKIE_FORK"
    for b in "${MAKIE_BRANCHES[@]}"; do git fetch -q fork "${b#* }"; done
    # both sides append a testset to the end of this file: keep both
    echo "ComputePipeline/test/unit_tests.jl merge=union" > .git/info/attributes
    # a fixed identity, date and message, and no user config: the same merge commits on every machine
    export GIT_AUTHOR_NAME=bootstrap GIT_AUTHOR_EMAIL=bootstrap GIT_COMMITTER_NAME=bootstrap GIT_COMMITTER_EMAIL=bootstrap
    export GIT_AUTHOR_DATE=2026-11-22T00:00:00Z GIT_COMMITTER_DATE=2026-11-22T00:00:00Z
    giso checkout -q -b local-merge
    for b in "${MAKIE_BRANCHES[@]}"; do
      giso merge -q --no-edit --no-verify -m "Merge commit '${b#* }' into local-merge" "${b#* }" >/dev/null \
        || die "merging ${b% *} failed"
    done
  )
  t=$(git -C src/Makie.jl rev-parse 'HEAD^{tree}')
  [ "$t" = "$MAKIE_TREE" ] || die "src/Makie.jl: the merged tree is $t, not $MAKIE_TREE"
  c=$(git -C src/Makie.jl rev-parse HEAD)
  echo "  Makie.jl merged: $c (tree $MAKIE_TREE)"
  [ "$c" = "$MAKIE_MERGED" ] || echo "  (the merge commit isn't the reference $MAKIE_MERGED, but only the tree matters)"
fi
settle src/WasmCodegen.jl
settle src/WasmCompat.jl WasmCompat-unregistered-listener-site.diff
settle src/WasmHost.jl
settle src/Makie.jl Makie-mousestatemachine.diff


echo "== env/ (Julia: instantiate the committed Manifest, precompile)"
mkdir -p logs
mode=instantiate; [ -f env/Manifest.toml ] || mode=resolve
JULIA_NUM_PRECOMPILE_TASKS="${JULIA_NUM_PRECOMPILE_TASKS:-4}" "$D/capped.sh" logs/setup.log 3600 "$D/setup_env.jl" $mode

echo "== node_modules/ (npm ci) and Chromium"
npm ci --no-audit --no-fund > logs/npm.log 2>&1 || { tail -20 logs/npm.log; die "npm ci failed"; }
npx --no-install playwright install chromium >> logs/npm.log 2>&1 || { tail -20 logs/npm.log; die "playwright install failed"; }
echo "  playwright $(node -p 'require("playwright/package.json").version'), browsers in $PLAYWRIGHT_BROWSERS_PATH"
echo "bootstrap: ok; next: ./build_all.sh"
