#!/bin/bash
# test.sh — behaviour tests for the worktree tooling.
#
#   bash worktree-setup/tests/test.sh          # run, clean up, exit nonzero on failure
#   KEEP=1 bash worktree-setup/tests/test.sh   # leave fixtures in a temp dir to inspect
#
# Every test builds its own throwaway bare + worktree bundle (see build.sh)
# under a mktemp directory, so nothing touches a real project. That matters:
# these tests remove vendor/ trees and run git merges.
#
# The relink decision tests copy post-merge-relink into a private toolset
# whose setup-worktree is a stub, so they can assert on decisions without
# running a real composer install.
set -uo pipefail

SELF_DIR="$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")"
REPO="$(dirname "$SELF_DIR")"
BUILD="$SELF_DIR/build.sh"

T="$(mktemp -d "${TMPDIR:-/tmp}/gaw-tests.XXXXXX")"
if [ "${KEEP:-0}" = "1" ]; then
    echo "fixtures: $T (KEEP=1, not removed)"
else
    trap 'rm -rf "$T"' EXIT
fi

PASS=0; FAIL=0; FAILED=()

t() {  # t <name> <0 for pass>
    if [ "$2" -eq 0 ]; then
        PASS=$((PASS+1)); printf '  \e[32mPASS\e[0m %s\n' "$1"
    else
        FAIL=$((FAIL+1)); FAILED+=("$1"); printf '  \e[31mFAIL\e[0m %s\n' "$1"
    fi
}

section() { printf '\n=== %s ===\n' "$1"; }

# ---------------------------------------------------------------- flag routing
section "setup flag list is single-sourced (worktree-lib)"

lib_flags=$(bash -c "source '$REPO/worktree-lib' && printf '%s\n' \"\${GAW_SETUP_FLAGS[@]}\"")
help_flags=$("$REPO/setup-worktree" --help | grep -E '^  --' | grep -oE -- '--[a-z][a-z-]+' | sort -u | grep -vx -- '--help')

t "worktree-lib defines a setup flag list" $([ -n "$lib_flags" ] && echo 0 || echo 1)

# every flag setup-worktree documents must be in the list
missing=0
for f in $help_flags; do
    printf '%s\n' "$lib_flags" | grep -qx -- "$f" || { missing=1; echo "    not in GAW_SETUP_FLAGS: $f"; }
done
t "every flag in 'setup-worktree --help' is in GAW_SETUP_FLAGS" $missing

# and every listed flag must actually be documented and accepted
undocumented=0; unaccepted=0; unrouted=0
for f in $lib_flags; do
    printf '%s\n' "$help_flags" | grep -qx -- "$f" || { undocumented=1; echo "    not documented in --help: $f"; }
    "$REPO/setup-worktree" "$f" --help >/dev/null 2>&1 || { unaccepted=1; echo "    parser rejects: $f"; }
    route=$(GAW_ROUTE_DEBUG=1 "$REPO/gaw" "$f" /tmp/x | sed -n 's/^setup_flags=//p' | tr ' ' '\n' | grep -cx -- "$f")
    [ "$route" -eq 1 ] || { unrouted=1; echo "    gaw routes to git, not setup: $f"; }
done
t "every GAW_SETUP_FLAGS entry is documented" $undocumented
t "every GAW_SETUP_FLAGS entry is accepted by setup-worktree" $unaccepted
t "every GAW_SETUP_FLAGS entry is routed to setup-worktree by gaw" $unrouted

# the other direction: git flags and unknown flags stay with git
out=$(GAW_ROUTE_DEBUG=1 "$REPO/gaw" --detach --frobnicate -b mybranch ./wt)
t "git flags are routed to git worktree add" $(echo "$out" | sed -n 's/^git_args=//p' | tr ' ' '\n' | grep -qx -- '--detach' && echo 0 || echo 1)
t "unknown flags fall through to git (loud failure, not silent)" $(echo "$out" | sed -n 's/^git_args=//p' | tr ' ' '\n' | grep -qx -- '--frobnicate' && echo 0 || echo 1)
t "value-taking git flags keep their value" $(echo "$out" | sed -n 's/^git_args=//p' | grep -q -- '-b mybranch' && echo 0 || echo 1)
t "the path is still detected from positionals" $(echo "$out" | sed -n 's/^path=//p' | grep -qx -- './wt' && echo 0 || echo 1)


# --serena must actually override share_serena=false from the config file
bash "$BUILD" "$T/serena" >/dev/null
SB="$T/serena/bundle"
git -C "$SB" worktree add -q -b feat/s "$SB/feat/s" master
printf 'share_serena=false\n' > "$T/gaw-config"
on=$( cd "$SB/feat/s" && GAW_CONFIG="$T/gaw-config" "$REPO/setup-worktree" --serena --dry-run . 2>&1 | grep -c ".serena" )
off=$( cd "$SB/feat/s" && GAW_CONFIG="$T/gaw-config" "$REPO/setup-worktree" --dry-run . 2>&1 | grep -c ".serena" )
t "--serena overrides share_serena=false from config (off=$off, on=$on)" $([ "$on" -gt "$off" ] && echo 0 || echo 1)


# ---------------------------------------------------------------- dry run
section "dry run reports only what it would do"
bash "$BUILD" "$T/dry" >/dev/null
DB="$T/dry/bundle"
git -C "$DB" worktree add -q -b feat/dry "$DB/feat/dry" master
mkdir -p "$DB/feat/dry/tests/.pest-tia-cache"
printf '{"g":1}\n' > "$DB/feat/dry/tests/.pest-tia-cache/graph.json"
git -C "$DB/feat/dry" add -f tests/.pest-tia-cache/graph.json >/dev/null 2>&1
git -C "$DB/feat/dry" -c user.name=t -c user.email=t@e commit -qm tia >/dev/null 2>&1

idx_before=$(git -C "$DB/feat/dry" ls-files -v | md5sum)
out=$( cd "$DB/feat/dry" && "$REPO/setup-worktree" --dry-run --no-key . 2>&1 )
idx_after=$(git -C "$DB/feat/dry" ls-files -v | md5sum)

# strip ANSI colour first: info() prints ESC[32m✓ESC[0m, so a pattern like
# "✓ Created" never matches the raw bytes and the assertion would be vacuous
plain=$(printf '%s' "$out" | sed -e 's/\x1b\[[0-9;]*m//g')
t "dry run prints the planned commands" $(echo "$plain" | grep -q '\[dry-run\]' && echo 0 || echo 1)
t "dry run claims no completed actions" \
    $(echo "$plain" | grep -qE '✓ (Created|Hardlinked|Symlinked|Added|Removed|Seeded|data files|Applied)' && echo 1 || echo 0)
t "the dry-run assertion itself can match a claim (guard against a vacuous test)" \
    $(echo "  ✓ Created something" | grep -qE '✓ (Created|Hardlinked|Symlinked|Added|Removed|Seeded|data files|Applied)' && echo 0 || echo 1)
t "dry run does not mutate the git index" $([ "$idx_before" = "$idx_after" ] && echo 0 || echo 1)
t "dry run creates no .env/.serena/.mcp.json" \
    $(ls -a "$DB/feat/dry" | grep -qE '^\.(env|serena|mcp\.json)$' && echo 1 || echo 0)

# ---------------------------------------------------------------- depth
section "bundle discovery is depth-agnostic"
bash "$BUILD" "$T/depth" >/dev/null
DB="$T/depth/bundle"
git -C "$DB" worktree add -q -b chore/x "$DB/chore/x" master
git -C "$DB" worktree add -q -b a/b/c "$DB/a/b/c" master

for w in chore/x a/b/c; do
    out=$( bash -c "source '$REPO/worktree-lib'; find_bundle_root '$DB/$w'" )
    t "finds the bundle root from a $(echo "$w" | awk -F/ '{print NF}')-level worktree ($w)" \
        $([ "$out" = "$DB" ] && echo 0 || echo 1)
done

mkdir -p "$DB/chore/x/src/app/deep"
out=$( bash -c "source '$REPO/worktree-lib'; find_bundle_root '$DB/chore/x/src/app/deep'" )
t "finds the bundle root from a non-git subdirectory" $([ "$out" = "$DB" ] && echo 0 || echo 1)

# a worktree created outside the bundle: only git's common dir can answer
git -C "$DB" worktree add -q -b feat/outside "$T/outside-wt" master
out=$( bash -c "source '$REPO/worktree-lib'; find_bundle_root '$T/outside-wt'" )
t "finds the bundle root for a worktree outside the bundle" $([ "$out" = "$DB" ] && echo 0 || echo 1)

# ---------------------------------------------------------------- helper
section "helper: bundle root + peer resolution"
bash "$BUILD" "$T/with-master" >/dev/null

# a directory nested two levels below the bundle root
mkdir -p "$T/with-master/bundle/deep/nested"

out=$( bash -c "source '$REPO/worktree-lib' 2>/dev/null; find_bundle_root '$T/with-master/bundle/deep/nested'" 2>/dev/null )
t "find_bundle_root walks up from a nested dir" $([ "$out" = "$T/with-master/bundle" ] && echo 0 || echo 1)

# a plain directory with no .bare ancestor anywhere on the path
mkdir -p "$T/standalone"
out=$( bash -c "source '$REPO/worktree-lib' 2>/dev/null; find_bundle_root '$T/standalone'" 2>/dev/null; echo "rc=$?" )
t "find_bundle_root fails outside any bundle" $(echo "$out" | grep -q 'rc=1' && echo 0 || echo 1)

out=$( bash -c "source '$REPO/worktree-lib' 2>/dev/null; find_peer_worktree '$T/with-master/bundle'" 2>/dev/null )
t "find_peer_worktree prefers master" $([ "$out" = "$T/with-master/bundle/master" ] && echo 0 || echo 1)

bash "$BUILD" "$T/dev-only" --no-master >/dev/null
out=$( bash -c "source '$REPO/worktree-lib' 2>/dev/null; find_peer_worktree '$T/dev-only/bundle'" 2>/dev/null )
t "find_peer_worktree falls back to develop" $([ "$out" = "$T/dev-only/bundle/develop" ] && echo 0 || echo 1)

# a symlinked vendor must not be used as a package source
bash "$BUILD" "$T/symlinked" >/dev/null
rm -rf "$T/symlinked/bundle/master/vendor"
mkdir -p "$T/symlinked/elsewhere"
printf '<?php\n' > "$T/symlinked/elsewhere/autoload.php"
ln -s ../../elsewhere "$T/symlinked/bundle/master/vendor"
out=$( bash -c "source '$REPO/worktree-lib' 2>/dev/null; find_peer_worktree '$T/symlinked/bundle'" 2>/dev/null )
t "find_peer_worktree skips a symlinked vendor (falls to develop)" \
    $([ "$out" = "$T/symlinked/bundle/develop" ] && echo 0 || echo 1)

# ---------------------------------------------------------------- relink
section "post-merge-relink decisions (private toolset, stubbed setup-worktree)"
mkdir -p "$T/tools/hooks"
cp -a "$REPO/post-merge-relink" "$REPO/worktree-lib" "$T/tools/"
cp -a "$REPO/hooks/." "$T/tools/hooks/"
cat > "$T/tools/setup-worktree" <<'STUB'
#!/bin/bash
echo "STUB setup-worktree called: $*" >> "$STUB_LOG"
exit 0
STUB
chmod +x "$T/tools/setup-worktree"
export STUB_LOG="$T/stub.log"
: > "$STUB_LOG"

mk_worktree() {  # mk_worktree <bundle> <name> <lock-content>
    git -C "$1" worktree add -q -b "$2" "$2" master 2>/dev/null || \
        git -C "$1" worktree add -q "$2" "$2" 2>/dev/null
    printf '%s\n' "$3" > "$1/$2/composer.lock"
    cp -al "$1/master/vendor" "$1/$2/vendor" 2>/dev/null || \
        cp -a "$1/develop/vendor" "$1/$2/vendor" 2>/dev/null || true
}

# develop-only bundle: relink must not demand a master worktree
bash "$BUILD" "$T/relink-dev" --no-master >/dev/null
mk_worktree "$T/relink-dev/bundle" feat/a '{"packages":[],"version":2}'
out=$( "$T/tools/post-merge-relink" "$T/relink-dev/bundle/feat/a" 2>&1 )
t "relink works on a develop-only bundle" $(echo "$out" | grep -q "master composer.lock not found" && echo 1 || echo 0)
t "relink uses develop as the peer and relinks" $(grep -q "STUB setup-worktree" "$STUB_LOG" && echo 0 || echo 1)

# out-of-bundle worktree path: clear error, no raw 'cd' failure
: > "$STUB_LOG"
mkdir -p "$T/outside"
printf '{"name":"x"}\n' > "$T/outside/composer.json"
echo 'gitdir: nowhere' > "$T/outside/.git"
out=$( "$T/tools/post-merge-relink" "$T/outside" 2>&1 )
t "relink on an out-of-bundle path gives a clear error" \
    $(echo "$out" | grep -q "Could not find a .bare" && echo 0 || echo 1)
t "relink on an out-of-bundle path emits no raw 'cd:' error" \
    $(echo "$out" | grep -q "cd: " && echo 1 || echo 0)

# a worktree created outside the bundle resolves its bundle root via git's
# common dir, so it can relink too
bash "$BUILD" "$T/relink-outside" >/dev/null
OB="$T/relink-outside/bundle"
git -C "$OB" worktree add -q -b feat/outside "$T/outside-wt" master
mkdir -p "$T/outside-wt/vendor"
cp -al "$OB/master/vendor"/. "$T/outside-wt/vendor"/ 2>/dev/null || true
: > "$STUB_LOG"
"$T/tools/post-merge-relink" "$T/outside-wt" >/dev/null 2>&1
t "an out-of-bundle worktree can relink" $(grep -q "STUB setup-worktree" "$STUB_LOG" && echo 0 || echo 1)

# asked to relink with a vendor present: does the work (the hook decides if it is needed)
bash "$BUILD" "$T/relink-same" >/dev/null
mk_worktree "$T/relink-same/bundle" feat/b '{"packages":[],"content-hash":"HASH1"}'
: > "$STUB_LOG"
out=$( "$T/tools/post-merge-relink" "$T/relink-same/bundle/feat/b" 2>&1 )
t "relink does the work when a vendor is present" $(grep -q "STUB setup-worktree" "$STUB_LOG" && echo 0 || echo 1)
t "relink removes the old vendor before relinking" $(echo "$out" | grep -q "Removed vendor/" && echo 0 || echo 1)

# no vendor at all (--no-ceremony worktree): no-op, must not create vendor
bash "$BUILD" "$T/relink-novendor" >/dev/null
mk_worktree "$T/relink-novendor/bundle" feat/c '{"packages":[],"version":3}'
rm -rf "$T/relink-novendor/bundle/feat/c/vendor"
: > "$STUB_LOG"
out=$( "$T/tools/post-merge-relink" "$T/relink-novendor/bundle/feat/c" 2>&1 )
t "relink no-ops for a worktree with no vendor/" $(echo "$out" | grep -qi "no vendor" && echo 0 || echo 1)
t "relink does not call setup-worktree for a vendorless worktree" $([ ! -s "$STUB_LOG" ] && echo 0 || echo 1)

# ---------------------------------------------------------------- setup-worktree
section "setup-worktree resolves the package source (via worktree-lib)"
bash "$BUILD" "$T/sw-master" >/dev/null
SW="$T/sw-master/bundle"
git -C "$SW" worktree add -q -b feat/z "$SW/feat/z" master
out=$( cd "$SW/feat/z" && "$REPO/setup-worktree" --dry-run --no-key --no-frontend . 2>&1 )
t "setup-worktree finds bundle root" $(echo "$out" | grep -q "Bundle root: $SW" && echo 0 || echo 1)
t "setup-worktree picks master as package source" $(echo "$out" | grep -q "Found package source: $SW/master" && echo 0 || echo 1)

bash "$BUILD" "$T/sw-dev" --no-master >/dev/null
SD="$T/sw-dev/bundle"
git -C "$SD" worktree add -q -b feat/z2 "$SD/feat/z2" develop
out=$( cd "$SD/feat/z2" && "$REPO/setup-worktree" --dry-run --no-key --no-frontend . 2>&1 )
t "setup-worktree falls back to develop (no master worktree)" $(echo "$out" | grep -q "Found package source: $SD/develop" && echo 0 || echo 1)

# ---------------------------------------------------------------- hooks
section "post-merge hook: gate on composer.lock"
bash "$BUILD" "$T/hook" >/dev/null
B="$T/hook/bundle"
mkdir -p "$B/.bare/hooks"
cp "$REPO/hooks/relink-vendor-if-lock-changed" "$B/.bare/hooks/post-merge"
chmod +x "$B/.bare/hooks/post-merge"

# absolute paths throughout: a silently failing cd would make these vacuous
git -C "$B" worktree add -q -b feat/h "$B/feat/h" master || echo "  (worktree setup failed)"
mkdir -p "$B/feat/h/vendor"
cp -al "$B/master/vendor"/. "$B/feat/h/vendor"/ 2>/dev/null || true
export PATH="$T/tools:$PATH"

# merge that does NOT touch composer.lock
cd "$B/master" || exit 1
printf 'src\n' > src.php
git add -A
git -c user.name=T -c user.email=t@e commit -qm "no lock change"
cd "$B/feat/h" || exit 1
: > "$STUB_LOG"
git -c user.name=T -c user.email=t@e merge -q master --no-edit >/dev/null 2>&1
t "hook does not relink when composer.lock is unchanged" $([ ! -s "$STUB_LOG" ] && echo 0 || echo 1)

# merge that DOES touch composer.lock
cd "$B/master" || exit 1
printf '{"packages":[],"version":9}\n' > composer.lock
git add -A
git -c user.name=T -c user.email=t@e commit -qm "lock change"
cd "$B/feat/h" || exit 1
: > "$STUB_LOG"
git -c user.name=T -c user.email=t@e merge -q master --no-edit >/dev/null 2>&1
t "hook relinks when composer.lock changed" $(grep -q "STUB setup-worktree" "$STUB_LOG" && echo 0 || echo 1)

# ---------------------------------------------------------------- gaw --init
section "gaw --init installs the hooks"
bash "$BUILD" "$T/init" >/dev/null
"$REPO/gaw" --init "$T/init/bundle" >/dev/null 2>&1
t "gaw --init creates .bare/hooks/post-merge" $([ -x "$T/init/bundle/.bare/hooks/post-merge" ] && echo 0 || echo 1)
t "gaw --init creates .bare/hooks/post-rewrite" $([ -x "$T/init/bundle/.bare/hooks/post-rewrite" ] && echo 0 || echo 1)
t "gaw --init creates .bare/hooks/reference-transaction" $([ -x "$T/init/bundle/.bare/hooks/reference-transaction" ] && echo 0 || echo 1)
t "gaw --init is idempotent" $("$REPO/gaw" --init "$T/init/bundle" >/dev/null 2>&1 && echo 0 || echo 1)

# ---------------------------------------------------------------- branch base
section "reference-transaction hook: no branch cut from develop or staging"
bash "$BUILD" "$T/base" >/dev/null
BASE="$T/base/bundle"
mkdir -p "$BASE/.bare/hooks"
cp "$REPO/hooks/forbid-branch-base" "$BASE/.bare/hooks/reference-transaction"
chmod +x "$BASE/.bare/hooks/reference-transaction"

export GIT_AUTHOR_NAME=T GIT_AUTHOR_EMAIL=t@e GIT_COMMITTER_NAME=T GIT_COMMITTER_EMAIL=t@e

# develop carries work master does not, as it does in a real repo — with the
# two level, a branch from develop is indistinguishable from one from master.
cd "$BASE/develop" || exit 1
printf 'develop only\n' > develop-only.txt
git add -A
git commit -qm "develop only work"

# staging is cut from develop, as in the real repos
git -C "$BASE/master" branch staging develop
cd "$BASE/master" || exit 1

# a gate: 0 when the command was refused
refused() {
    if "$@" >/dev/null 2>"$T/base/err"; then echo 1; else echo 0; fi
}
# and its mirror: 0 when the command was allowed
allowed() {
    if "$@" >/dev/null 2>"$T/base/err"; then echo 0; else echo 1; fi
}

t "refuses checkout -b from develop" $(refused git checkout -b feat/from-develop develop)
t "the refused branch does not exist" $(git -C "$BASE/master" rev-parse --verify --quiet feat/from-develop >/dev/null && echo 1 || echo 0)
t "refuses checkout -b from staging" $(refused git checkout -b feat/from-staging staging)
t "refuses branch from develop" $(refused git branch feat/branch-develop develop)
t "refuses worktree add -b from develop" $(refused git worktree add -b feat/wt "$BASE/feat/wt" develop)
t "blocked message names the base and the override" $(grep -q 'ALLOW_BRANCH_BASE=1' "$T/base/err" && grep -q 'develop' "$T/base/err" && echo 0 || echo 1)

cd "$BASE/develop" || exit 1
t "refuses checkout -b while standing on develop" $(refused git checkout -b feat/head)
cd "$BASE/master" || exit 1

# git moves the index and working tree to develop before it creates the ref,
# so refusing the ref has to put the switch back as well.
printf 'local edit\n' >> .env.example
local_before="$(git status --short)"
refused git checkout -b feat/tree-check develop >/dev/null
local_after="$(git status --short)"
t "a refused checkout leaves the worktree as it was" $([ "$local_before" = "$local_after" ] && echo 0 || echo 1)
t "a refused checkout keeps a local edit" $(grep -q 'local edit' .env.example && echo 0 || echo 1)
t "a refused checkout leaves no staged switch" $(git diff --cached --quiet && echo 0 || echo 1)
git checkout -q -- .env.example

t "allows checkout -b from master" $(allowed git checkout -b feat/from-master master)
t "allows ALLOW_BRANCH_BASE=1 override" $(allowed env ALLOW_BRANCH_BASE=1 git checkout -b feat/override develop)
# feat/override was cut from develop, so its tip is develop's commit. A branch
# that contains develop's commit must not exempt a further cut from develop.
t "a develop-derived branch does not exempt develop" $(refused git checkout -b feat/after-override develop)
t "a commit on an existing branch still works" $(allowed git commit --allow-empty -m still-fine)

# ---------------------------------------------------------------- husky
section "Husky bundles: the guard lives in each worktree's .husky/_"
bash "$BUILD" "$T/husky" >/dev/null
H="$T/husky/bundle"
git --git-dir="$H/.bare" config core.hooksPath .husky/_

# what husky's npm install leaves in each worktree
for wt in "$H/master" "$H/develop"; do
    mkdir -p "$wt/.husky/_"
    printf '#!/usr/bin/env sh\nexit 0\n' > "$wt/.husky/_/h"
    printf '*\n' > "$wt/.husky/_/.gitignore"
    printf '#!/usr/bin/env sh\n. "$(dirname "$0")/h"\n' > "$wt/.husky/_/pre-commit"
    chmod +x "$wt/.husky/_/h" "$wt/.husky/_/pre-commit"
done

"$REPO/gaw" --init "$H" >/dev/null 2>&1

t "gaw --init links the guard into master's .husky/_" $([ -L "$H/master/.husky/_/reference-transaction" ] && echo 0 || echo 1)
t "gaw --init links the guard into develop's .husky/_" $([ -L "$H/develop/.husky/_/reference-transaction" ] && echo 0 || echo 1)
t "gaw --init leaves core.hooksPath on husky" $([ "$(git --git-dir="$H/.bare" config --get core.hooksPath)" = ".husky/_" ] && echo 0 || echo 1)
t "gaw --init keeps husky's own stubs" $([ -x "$H/master/.husky/_/pre-commit" ] && echo 0 || echo 1)

# develop ahead of master, so a cut from develop is refusable
cd "$H/develop" || exit 1
git commit -q --allow-empty -m "develop only work"
git -C "$H/master" branch staging develop
cd "$H/master" || exit 1

t "a husky worktree refuses a branch from develop" $(refused git checkout -b feat/husky develop)
t "a husky worktree still allows a branch from master" $(allowed git checkout -b feat/husky-ok master)

# a new worktree gets its own link, since .husky/_ is per worktree
git -C "$H" worktree add -q -b feat/husky-new "$H/feat/husky-new" master 2>/dev/null \
    || echo "  (worktree setup failed)"
"$REPO/setup-worktree" --no-ceremony --no-packages "$H/feat/husky-new" >/dev/null 2>&1
t "setup-worktree links the guard into a new husky worktree" $([ -L "$H/feat/husky-new/.husky/_/reference-transaction" ] && echo 0 || echo 1)
t "setup-worktree is idempotent for the husky link" $(cd "$H/feat/husky-new" && "$REPO/setup-worktree" --no-ceremony --no-packages >/dev/null 2>&1 && [ -L "$H/feat/husky-new/.husky/_/reference-transaction" ] && echo 0 || echo 1)

# Package sharing hardlinks node_modules, so npm's prepare script never runs
# in a new worktree. setup-worktree runs husky itself to fill .husky/_.
install_husky_stub() {
    local wt="$1"
    mkdir -p "$wt/.husky" "$wt/node_modules/.bin"
    cat > "$wt/node_modules/.bin/husky" <<'STUB'
#!/usr/bin/env sh
mkdir -p .husky/_
printf '#!/usr/bin/env sh\n' > .husky/_/pre-commit
printf 'ran\n' > .husky/husky-ran
STUB
    chmod +x "$wt/node_modules/.bin/husky"
}

git -C "$H" worktree add -q -b feat/husky-run "$H/feat/husky-run" master 2>/dev/null \
    || echo "  (worktree setup failed)"
install_husky_stub "$H/feat/husky-run"
"$REPO/setup-worktree" --no-ceremony --no-packages "$H/feat/husky-run" >/dev/null 2>&1
t "setup-worktree runs husky in a new husky worktree" $([ -f "$H/feat/husky-run/.husky/husky-ran" ] && echo 0 || echo 1)
t "setup-worktree links the guard after running husky" $([ -L "$H/feat/husky-run/.husky/_/reference-transaction" ] && echo 0 || echo 1)

git -C "$H" worktree add -q -b feat/husky-dry "$H/feat/husky-dry" master 2>/dev/null \
    || echo "  (worktree setup failed)"
install_husky_stub "$H/feat/husky-dry"
"$REPO/setup-worktree" --dry-run --no-ceremony --no-packages "$H/feat/husky-dry" >/dev/null 2>&1
t "setup-worktree does not run husky under --dry-run" $([ ! -f "$H/feat/husky-dry/.husky/husky-ran" ] && echo 0 || echo 1)

# ---------------------------------------------------------------- husky relink
section "relink-vendor-if-lock-changed as a command (Husky bundles call it)"
# A Husky repo cannot rely on .bare/hooks: core.hooksPath points at .husky/_,
# which Husky rewrites on every install. Its tracked .husky/post-merge calls
# this command instead (install.sh links it into ~/.local/bin).
cp "$REPO/hooks/relink-vendor-if-lock-changed" "$T/tools/relink-vendor-if-lock-changed"
chmod +x "$T/tools/relink-vendor-if-lock-changed"

bash "$BUILD" "$T/hrelink" >/dev/null
HR="$T/hrelink/bundle"
git -C "$HR" worktree add -q -b feat/r "$HR/feat/r" master
cp -al "$HR/master/vendor"/. "$HR/feat/r/vendor"/ 2>/dev/null || true

# a merge that does not touch composer.lock: the command does nothing
cd "$HR/master" || exit 1
printf 'x\n' > src2.php
git add -A
git commit -qm "no lock change"
cd "$HR/feat/r" || exit 1
: > "$STUB_LOG"
git merge -q master --no-edit >/dev/null 2>&1
relink-vendor-if-lock-changed
t "the husky relink command no-ops when composer.lock is unchanged" $([ ! -s "$STUB_LOG" ] && echo 0 || echo 1)

# a merge that does touch composer.lock: the command relinks
cd "$HR/master" || exit 1
printf '{"packages":[],"version":11}\n' > composer.lock
git add -A
git commit -qm "lock change"
cd "$HR/feat/r" || exit 1
: > "$STUB_LOG"
git merge -q master --no-edit >/dev/null 2>&1
relink-vendor-if-lock-changed
t "the husky relink command relinks when composer.lock changed" $(grep -q "STUB setup-worktree" "$STUB_LOG" && echo 0 || echo 1)

# ---------------------------------------------------------------- post-rewrite
section "relink-vendor-if-lock-changed as a post-rewrite gate"
# git runs post-rewrite with $1 = amend|rebase and the old/new commit pairs
# on stdin. A rebase's finish reflog entry points at HEAD itself, so HEAD@{1}
# cannot see what changed; the gate must use the pairs from stdin.
install_post_rewrite_gate() {
    mkdir -p "$1/.bare/hooks"
    cp "$REPO/hooks/relink-vendor-if-lock-changed" "$1/.bare/hooks/post-rewrite"
    chmod +x "$1/.bare/hooks/post-rewrite"
}

bash "$BUILD" "$T/rewrite" >/dev/null
RW="$T/rewrite/bundle"
install_post_rewrite_gate "$RW"

# single-commit rebase: a branch commit changes composer.lock, then master moves on
return_to_master() {
    cd "$RW/master" || exit 1
    printf '%s\n' "$1" > "$2"
    git add -A
    git commit -qm "$1"
}

git -C "$RW" worktree add -q -b feat/single "$RW/feat/single" master
mkdir -p "$RW/feat/single/vendor"
cp -al "$RW/master/vendor"/. "$RW/feat/single/vendor"/ 2>/dev/null || true
cd "$RW/feat/single" || exit 1
printf '{"packages":[],"version":21}\n' > composer.lock
git add -A
git commit -qm "single commit changes lock"
return_to_master "master moves on" master1.txt
cd "$RW/feat/single" || exit 1
: > "$STUB_LOG"
git -c user.name=T -c user.email=t@e rebase -q master >/dev/null 2>&1
t "post-rewrite gate relinks after a single-commit rebase that changes composer.lock" $(grep -q "STUB setup-worktree" "$STUB_LOG" && echo 0 || echo 1)

# multi-commit rebase: only the earlier commit changes composer.lock
git -C "$RW" worktree add -q -b feat/multi "$RW/feat/multi" master
mkdir -p "$RW/feat/multi/vendor"
cp -al "$RW/master/vendor"/. "$RW/feat/multi/vendor"/ 2>/dev/null || true
cd "$RW/feat/multi" || exit 1
printf '{"packages":[],"version":22}\n' > composer.lock
git add -A
git commit -qm "earlier commit changes lock"
printf 'later change\n' > later.txt
git add -A
git commit -qm "later commit"
return_to_master "master moves again" master2.txt
cd "$RW/feat/multi" || exit 1
: > "$STUB_LOG"
git -c user.name=T -c user.email=t@e rebase -q master >/dev/null 2>&1
t "post-rewrite gate relinks after a multi-commit rebase whose earlier commit changes composer.lock" $(grep -q "STUB setup-worktree" "$STUB_LOG" && echo 0 || echo 1)

# rebase that does not change composer.lock must not relink
git -C "$RW" worktree add -q -b feat/nolock "$RW/feat/nolock" master
mkdir -p "$RW/feat/nolock/vendor"
cp -al "$RW/master/vendor"/. "$RW/feat/nolock/vendor"/ 2>/dev/null || true
cd "$RW/feat/nolock" || exit 1
printf 'no lock change\n' > notes.txt
git add -A
git commit -qm "no lock change"
return_to_master "master moves once more" master3.txt
cd "$RW/feat/nolock" || exit 1
: > "$STUB_LOG"
git -c user.name=T -c user.email=t@e rebase -q master >/dev/null 2>&1
t "post-rewrite gate does not relink after a rebase that leaves composer.lock unchanged" $([ ! -s "$STUB_LOG" ] && echo 0 || echo 1)

# rebase that brings in an upstream composer.lock change (pull --rebase)
git -C "$RW" worktree add -q -b feat/upstream "$RW/feat/upstream" master
mkdir -p "$RW/feat/upstream/vendor"
cp -al "$RW/master/vendor"/. "$RW/feat/upstream/vendor"/ 2>/dev/null || true
cd "$RW/feat/upstream" || exit 1
printf 'branch work\n' > branch.txt
git add -A
git commit -qm "branch work"
cd "$RW/master" || exit 1
printf '{"packages":[],"version":24}\n' > composer.lock
git add -A
git commit -qm "upstream moves composer.lock"
cd "$RW/feat/upstream" || exit 1
: > "$STUB_LOG"
git -c user.name=T -c user.email=t@e rebase -q master >/dev/null 2>&1
t "post-rewrite gate relinks after a rebase that brings in an upstream composer.lock change" $(grep -q "STUB setup-worktree" "$STUB_LOG" && echo 0 || echo 1)

# amend that changes composer.lock must relink
git -C "$RW" worktree add -q -b feat/amend "$RW/feat/amend" master
mkdir -p "$RW/feat/amend/vendor"
cp -al "$RW/master/vendor"/. "$RW/feat/amend/vendor"/ 2>/dev/null || true
cd "$RW/feat/amend" || exit 1
printf 'original\n' > note.txt
git add -A
git commit -qm "commit to amend"
printf '{"packages":[],"version":23}\n' > composer.lock
git add -A
: > "$STUB_LOG"
git -c user.name=T -c user.email=t@e commit -q --amend --no-edit
t "post-rewrite gate relinks after an amend that changes composer.lock" $(grep -q "STUB setup-worktree" "$STUB_LOG" && echo 0 || echo 1)

# ---------------------------------------------------------------- summary
printf '\n=== %d passed, %d failed ===\n' "$PASS" "$FAIL"
if [ "$FAIL" -gt 0 ]; then
    printf 'failed:\n'; printf '  - %s\n' "${FAILED[@]}"
    exit 1
fi
