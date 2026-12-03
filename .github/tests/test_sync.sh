#!/usr/bin/env bash
set -euo pipefail

pass=0; fail=0
ok()   { echo "  PASS: $1"; pass=$((pass+1)); }
fail() { echo "  FAIL: $1"; fail=$((fail+1)); }

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

SRC="$WORK/hg-clone"
DST="$WORK/git-repo"
mkdir -p "$SRC" "$DST"

# seed source
echo "module_a" > "$SRC/mod_a.lua"
echo "module_b" > "$SRC/mod_b.lua"
mkdir -p "$SRC/.hg" && echo "hg internals" > "$SRC/.hg/store"

# --- test 1: rsync copies files, excludes .hg ---
rsync -a --delete --exclude='.hg' "$SRC/" "$DST/"
[[ -f "$DST/mod_a.lua" ]] && ok "rsync copies files" || fail "rsync copies files"
[[ ! -d "$DST/.hg" ]]     && ok "rsync excludes .hg"  || fail "rsync excludes .hg"

# --- test 2: rsync deletes removed files ---
rm "$SRC/mod_b.lua"
rsync -a --delete --exclude='.hg' "$SRC/" "$DST/"
[[ ! -f "$DST/mod_b.lua" ]] && ok "rsync deletes removed" || fail "rsync deletes removed"

# --- test 3: git diff detects change ---
cd "$DST"
git init -q && git add -A && git commit -q -m "init"
echo "changed" >> mod_a.lua
git diff --quiet && fail "git diff misses change" || ok "git diff detects change"

echo ""
echo "Results: $pass passed, $fail failed"
[[ $fail -eq 0 ]]
