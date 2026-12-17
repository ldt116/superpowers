#!/usr/bin/env bash
# Tests for skills/using-superpowers/scripts/scratch-dir: it prints the
# physical <toplevel>/.superpowers, guarantees the directory ignores itself,
# and refuses (exit 2, empty stdout) anything it cannot make safe.
#
# Every case runs in a fresh `git init` repo under one mktemp dir.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
HELPER="$REPO_ROOT/skills/using-superpowers/scripts/scratch-dir"

FAILURES=0
TEST_ROOT="$(mktemp -d)"
trap 'rm -rf "$TEST_ROOT"' EXIT

pass() { echo "  [PASS] $1"; }
fail() {
    echo "  [FAIL] $1"
    FAILURES=$((FAILURES + 1))
}

# Same spelling the helper prints: cygpath -m on Windows, plain path elsewhere.
spell() {
    if command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"; else printf '%s\n' "$1"; fi
}

new_repo() {
    local c d
    c="$(mktemp -d "$TEST_ROOT/case.XXXXXX")"
    d="$c/repo"
    mkdir -p "$d"
    git -C "$d" init -q
    git -C "$d" config user.email t@example.com
    git -C "$d" config user.name t
    printf '%s\n' "$d"
}

# Run the helper; sets OUT (stdout), ERR (stderr), RC.
run() {
    local errf="$TEST_ROOT/err.$$"
    set +e
    OUT="$(bash "$HELPER" "$@" 2>"$errf")"
    RC=$?
    set -e
    ERR="$(cat "$errf")"
}

expect_refused() { # name
    if [[ $RC -eq 2 && -z "$OUT" && -n "$ERR" ]]; then pass "$1"; else
        fail "$1 (rc=$RC out='$OUT' err='$ERR')"; fi
}

echo "scratch-dir tests"

# prints_repo_superpowers
r="$(new_repo)"
run -C "$r"
want="$(spell "$(cd "$r" && pwd -P)/.superpowers")"
if [[ $RC -eq 0 && "$OUT" == "$want" && "$(cat "$r/.superpowers/.gitignore")" == '*' ]]; then
    pass "prints_repo_superpowers"
else fail "prints_repo_superpowers (rc=$RC out='$OUT' want='$want')"; fi

# status_stays_clean
mkdir -p "$r/.superpowers/plans"; echo x > "$r/.superpowers/plans/x.md"
git -C "$r" add -A
if [[ -z "$(git -C "$r" status --porcelain -uall)" && -z "$(git -C "$r" diff --cached --name-only)" ]]; then
    pass "status_stays_clean"
else fail "status_stays_clean"; fi

# existing_gitignore_kept
r="$(new_repo)"
mkdir "$r/.superpowers"; printf '*\n# mine\n' > "$r/.superpowers/.gitignore"
run -C "$r"
if [[ $RC -eq 0 && "$(cat "$r/.superpowers/.gitignore")" == $'*\n# mine' ]]; then
    pass "existing_gitignore_kept"
else fail "existing_gitignore_kept (rc=$RC)"; fi

# partial_gitignore_refused
r="$(new_repo)"
mkdir "$r/.superpowers"; printf 'plans/\n' > "$r/.superpowers/.gitignore"
run -C "$r"
expect_refused "partial_gitignore_refused"

# symlink_refused
r="$(new_repo)"
mkdir "$(dirname "$r")/elsewhere"; ln -s "$(dirname "$r")/elsewhere" "$r/.superpowers"
run -C "$r"
if [[ ! -e "$(dirname "$r")/elsewhere/.gitignore" ]]; then expect_refused "symlink_refused"
else fail "symlink_refused (wrote through symlink)"; fi

# file_refused
r="$(new_repo)"
echo x > "$r/.superpowers"
run -C "$r"
expect_refused "file_refused"

# non_repo_refused
d="$TEST_ROOT/nonrepo"; mkdir "$d"
run -C "$d"
if [[ ! -e "$d/.superpowers" ]]; then expect_refused "non_repo_refused"
else fail "non_repo_refused (created .superpowers)"; fi

# missing -C dir
run -C "$TEST_ROOT/does-not-exist"
expect_refused "missing_dash_C_refused"

# dash_C_from_elsewhere
r="$(new_repo)"; mkdir "$r/sub"
OUT="$(cd / && bash "$HELPER" -C "$r/sub")"
want="$(spell "$(cd "$r" && pwd -P)/.superpowers")"
if [[ "$OUT" == "$want" ]]; then pass "dash_C_from_elsewhere"
else fail "dash_C_from_elsewhere (out='$OUT' want='$want')"; fi

# worktree_scoped
r="$(new_repo)"
git -C "$r" commit -q --allow-empty -m init
git -C "$r" worktree add -q "$(dirname "$r")/wt" -b wtb
run -C "$(dirname "$r")/wt"
want="$(spell "$(cd "$(dirname "$r")/wt" && pwd -P)/.superpowers")"
if [[ $RC -eq 0 && "$OUT" == "$want" ]]; then pass "worktree_scoped"
else fail "worktree_scoped (out='$OUT' want='$want')"; fi

# tracked_entry_refused
r="$(new_repo)"
mkdir -p "$r/.superpowers/plans"; echo x > "$r/.superpowers/plans/x.md"
git -C "$r" add -f .superpowers/plans/x.md; git -C "$r" commit -q -m tracked
run -C "$r"
expect_refused "tracked_entry_refused"

# symlinked_subdir_refused
r="$(new_repo)"
mkdir "$(dirname "$r")/outside"; mkdir "$r/.superpowers"
ln -s "$(dirname "$r")/outside" "$r/.superpowers/sdd"
run -C "$r"
if [[ -z "$(ls -A "$(dirname "$r")/outside")" ]]; then expect_refused "symlinked_subdir_refused"
else fail "symlinked_subdir_refused (wrote through symlink)"; fi

# removed_flags
r="$(new_repo)"
run -C "$r" --root
expect_refused "removed_flags"

echo
if [[ $FAILURES -eq 0 ]]; then echo "All scratch-dir tests passed"; else
    echo "$FAILURES scratch-dir test(s) FAILED"; exit 1; fi
