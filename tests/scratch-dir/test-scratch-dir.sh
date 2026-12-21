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

# symlinked_subdir_refused: asserts the -L check's own wording, so removing
# that check fails here instead of being masked by the check-ignore layer.
r="$(new_repo)"
mkdir "$(dirname "$r")/outside"; mkdir "$r/.superpowers"
ln -s "$(dirname "$r")/outside" "$r/.superpowers/sdd"
run -C "$r"
if [[ -n "$(ls -A "$(dirname "$r")/outside")" ]]; then fail "symlinked_subdir_refused (wrote through symlink)"
elif [[ $RC -eq 2 && -z "$OUT" && "$ERR" == *"symlinked subdirectory"* && ! -e "$r/.superpowers/.gitignore" ]]; then
    pass "symlinked_subdir_refused"
else fail "symlinked_subdir_refused (rc=$RC out='$OUT' err='$ERR')"; fi

# unenterable_dash_C_refused: DIR exists but cannot be entered
r="$(new_repo)"; mkdir "$(dirname "$r")/locked"; chmod 000 "$(dirname "$r")/locked"
if [[ -x "$(dirname "$r")/locked" ]]; then echo "  [SKIP] unenterable_dash_C_refused (directory permissions not enforced, running as root?)"
else
    run -C "$(dirname "$r")/locked"
    expect_refused "unenterable_dash_C_refused"
fi
chmod 755 "$(dirname "$r")/locked"

# dash_C_without_argument_refused: clear usage message, not an empty name
r="$(new_repo)"
run -C
if [[ $RC -eq 2 && -z "$OUT" && "$ERR" == *"usage"* && "$ERR" != *"bad -C directory"* ]]; then
    pass "dash_C_without_argument_refused"
else fail "dash_C_without_argument_refused (rc=$RC out='$OUT' err='$ERR')"; fi

# foreign_owner_refused: a .superpowers owned by another user. Creating one
# needs root, so the case runs only when SUPERPOWERS_TEST_SUDO=1 opts in to
# one `sudo -n mkdir`; by default it is skipped with a SKIP line and sudo is
# never invoked. The helper has no test-only bypass. The root-owned
# directory is empty in a directory you own, so plain rmdir removes it.
r="$(new_repo)"
if [[ "${SUPERPOWERS_TEST_SUDO:-}" != 1 ]]; then
    echo "  [SKIP] foreign_owner_refused (set SUPERPOWERS_TEST_SUDO=1 to create a root-owned directory with sudo -n)"
elif [[ "$(id -u)" -ne 0 ]] && command -v sudo >/dev/null 2>&1 \
    && sudo -n mkdir "$r/.superpowers" 2>/dev/null && [[ ! -O "$r/.superpowers" ]]; then
    run -C "$r"
    if [[ $RC -eq 2 && -z "$OUT" && "$ERR" == *"not owned by you"* ]]; then pass "foreign_owner_refused"
    else fail "foreign_owner_refused (rc=$RC out='$OUT' err='$ERR')"; fi
    rmdir "$r/.superpowers"
else
    echo "  [SKIP] foreign_owner_refused (SUPERPOWERS_TEST_SUDO=1, but sudo -n could not create a root-owned directory)"
fi

# tracked_refusal_writes_nothing: no stray .superpowers/.gitignore
r="$(new_repo)"
mkdir -p "$r/.superpowers/plans"; echo x > "$r/.superpowers/plans/x.md"
git -C "$r" add -f .superpowers/plans/x.md; git -C "$r" commit -q -m tracked
run -C "$r"
if [[ $RC -eq 2 && ! -e "$r/.superpowers/.gitignore" ]]; then pass "tracked_refusal_writes_nothing"
else fail "tracked_refusal_writes_nothing (rc=$RC, .gitignore exists)"; fi

# tracked_deleted_gitignore_not_recreated: a tracked .gitignore deleted from
# the working copy stays deleted when the helper refuses.
r="$(new_repo)"
mkdir "$r/.superpowers"; printf '*\n' > "$r/.superpowers/.gitignore"
git -C "$r" add -f .superpowers/.gitignore; git -C "$r" commit -q -m tracked
rm "$r/.superpowers/.gitignore"
run -C "$r"
if [[ $RC -eq 2 && ! -e "$r/.superpowers/.gitignore" ]]; then pass "tracked_deleted_gitignore_not_recreated"
else fail "tracked_deleted_gitignore_not_recreated (rc=$RC)"; fi

# git_env_refused: an exported GIT_DIR or GIT_WORK_TREE picks a repository
# the directory does not say, so it is refused: exit 2, one line naming the
# variable, nothing written. Other repository variables (GIT_INDEX_FILE,
# which hooks also export) are cleared, so the real index decides what is
# tracked.
expect_env_refused() { # name var dir...
    local name=$1 var=$2 d; shift 2
    if [[ $RC -eq 2 && -z "$OUT" && "$ERR" == "scratch-dir: "*"$var"*"unset"* && "$ERR" != *$'\n'* ]]; then
        pass "$name"; else fail "$name (rc=$RC out='$OUT' err='$ERR')"; fi
    for d in "$@"; do
        if [[ -e "$d/.superpowers" ]]; then fail "$name: nothing written ($d/.superpowers exists)"; fi
    done
}
r="$(new_repo)"; mkdir "$r/sub"
GIT_DIR="$r/.git" run -C "$r/sub"
expect_env_refused "git_dir_env_refused" GIT_DIR "$r" "$r/sub"
GIT_WORK_TREE="$r" run -C "$r/sub"
expect_env_refused "git_work_tree_env_refused" GIT_WORK_TREE "$r" "$r/sub"
# A separate git dir whose work tree sits inside another repository: with
# the variables cleared, discovery would pick the enclosing repository.
c="$(mktemp -d "$TEST_ROOT/case.XXXXXX")"
git init -q "$c/encl"; mkdir "$c/encl/work"; git init -q --bare "$c/a.git"
GIT_DIR="$c/a.git" GIT_WORK_TREE="$c/encl/work" run -C "$c/encl/work"
expect_env_refused "separate_git_dir_in_enclosing_repo_refused" GIT_DIR "$c/encl" "$c/encl/work"
# Set but empty counts as unset: not refused, cleared like any other repository variable.
r="$(new_repo)"
want="$(spell "$(cd "$r" && pwd -P)/.superpowers")"
GIT_DIR='' GIT_WORK_TREE='' run -C "$r"
if [[ $RC -eq 0 && "$OUT" == "$want" ]]; then pass "empty_git_dir_env_is_unset"
else fail "empty_git_dir_env_is_unset (rc=$RC out='$OUT' err='$ERR')"; fi
r="$(new_repo)"
mkdir -p "$r/.superpowers/plans"; echo x > "$r/.superpowers/plans/x.md"
git -C "$r" add -f .superpowers/plans/x.md; git -C "$r" commit -q -m tracked
GIT_INDEX_FILE="$(dirname "$r")/empty-index" run -C "$r"
expect_refused "git_index_env_ignored"

# ls_files_error_refused: a git error while checking for tracked entries
# (here a corrupt index) refuses with one line and writes nothing.
r="$(new_repo)"
printf 'garbage' > "$r/.git/index"
run -C "$r"
if [[ $RC -eq 2 && -z "$OUT" && "$ERR" == "scratch-dir: "* && "$ERR" != *$'\n'* \
    && ! -e "$r/.superpowers" ]]; then pass "ls_files_error_refused"
else fail "ls_files_error_refused (rc=$RC out='$OUT' err='$ERR' superpowers=$([[ -e "$r/.superpowers" ]] && echo created || echo absent))"; fi

# removed_flags
r="$(new_repo)"
run -C "$r" --root
expect_refused "removed_flags"

echo
if [[ $FAILURES -eq 0 ]]; then echo "All scratch-dir tests passed"; else
    echo "$FAILURES scratch-dir test(s) FAILED"; exit 1; fi
