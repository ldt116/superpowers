#!/usr/bin/env bash
# Tests for plan-cleanup: it deletes exactly one finished plan's artifacts
# (the plan, its spec, its SDD workspaces) after proving each belongs to that
# plan, lists every other artifact as an orphan, and on any failed check
# exits 2 with nothing deleted. Each case builds a fresh repository whose
# .superpowers comes from scratch-dir.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
SDD_SCRIPTS="$REPO_ROOT/skills/subagent-driven-development/scripts"
PLAN_CLEANUP="$SDD_SCRIPTS/plan-cleanup"
SDD_WORKSPACE="$SDD_SCRIPTS/sdd-workspace"
SCRATCH_DIR="$REPO_ROOT/skills/using-superpowers/scripts/scratch-dir"

# Hermetic git: no user or system config, a fixed identity for commits.
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com
export GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com

FAILURES=0
TEST_ROOT=""
CASE_DIR=""
REPO=""
SP=""
OUT=""
ERR=""
PC_RC=0

pass() { echo "  [PASS] $1"; }
fail() {
    echo "  [FAIL] $1"
    FAILURES=$((FAILURES + 1))
}

cleanup() {
    if [[ -n "$TEST_ROOT" && -d "$TEST_ROOT" ]]; then
        rm -rf "$TEST_ROOT"
    fi
}

# new_repo CASE [REPO_NAME]: a fresh repository with one commit and a
# scratch-dir-made .superpowers holding plans/ and specs/. Sets CASE_DIR,
# REPO, SP (all physical), OUT and ERR.
new_repo() {
    CASE_DIR="$TEST_ROOT/$1"
    mkdir -p "$CASE_DIR"
    REPO="$CASE_DIR/${2:-repo}"
    git init -q -b main "$REPO"
    git -C "$REPO" commit -q --allow-empty -m init
    SP=$(bash "$SCRATCH_DIR" -C "$REPO")
    mkdir -p "$SP/plans" "$SP/specs"
    # Outside CASE_DIR, so they never show up in its snapshot.
    OUT="$TEST_ROOT/$1.out"
    ERR="$TEST_ROOT/$1.err"
}

# new_worktree PATH: a linked worktree of $REPO with its own .superpowers.
new_worktree() {
    git -C "$REPO" worktree add -q -b "wt-$RANDOM$RANDOM" "$1" >/dev/null 2>&1
    local wsp
    wsp=$(bash "$SCRATCH_DIR" -C "$1")
    mkdir -p "$wsp/plans" "$wsp/specs"
}

# write_plan FILE SPEC_REF: a plan whose header names SPEC_REF.
write_plan() {
    printf '# Plan\n\n**Goal:** test\n\n**Spec:** %s\n\n## Task 1: Thing\n\nDo it.\n' "$2" > "$1"
}

write_spec() { printf '# Spec\n' > "$1"; }

# claim DIR PLAN: create (or find) PLAN's workspace from DIR's checkout.
claim() { bash "$SDD_WORKSPACE" -C "$1" "$2"; }

run_pc() {
    PC_RC=0
    bash "$PLAN_CLEANUP" "$@" >"$OUT" 2>"$ERR" || PC_RC=$?
}

# Every path in the case directory except git internals.
snapshot() { find "$CASE_DIR" -path '*/.git' -prune -o -print | LC_ALL=C sort; }

expect_rc() {
    if [[ "$PC_RC" -eq "$2" ]]; then
        pass "$1: exits $2"
    else
        fail "$1: exits $2 (got $PC_RC; stderr: $(head -c 300 "$ERR"))"
    fi
}

# expect_lines NAME PREFIX EXPECTED: the PREFIX lines of stdout, in order,
# are exactly EXPECTED (newline-separated, PREFIX included).
expect_lines() {
    local got
    got=$(grep "^$2" "$OUT" || true)
    if [[ "$got" == "$3" ]]; then
        pass "$1: '$2' lines"
    else
        fail "$1: '$2' lines"
        echo "    expected:"; printf '%s\n' "$3" | sed 's/^/      /'
        echo "    got:"; printf '%s\n' "$got" | sed 's/^/      /'
    fi
}

expect_no_deletions_printed() {
    if grep -q '^delete' "$OUT"; then
        fail "$1: prints no delete/deleted lines"
    else
        pass "$1: prints no delete/deleted lines"
    fi
}

expect_stderr_reason() {
    if [[ -s "$ERR" ]]; then
        pass "$1: says why on stderr"
    else
        fail "$1: says why on stderr"
    fi
}

expect_exists() {
    local name=$1 p
    shift
    for p in "$@"; do
        if [[ -e "$p" || -L "$p" ]]; then
            pass "$name: kept ${p#"$TEST_ROOT"/}"
        else
            fail "$name: kept ${p#"$TEST_ROOT"/}"
        fi
    done
}

expect_gone() {
    local name=$1 p
    shift
    for p in "$@"; do
        if [[ -e "$p" || -L "$p" ]]; then
            fail "$name: deleted ${p#"$TEST_ROOT"/}"
        else
            pass "$name: deleted ${p#"$TEST_ROOT"/}"
        fi
    done
}

expect_unchanged() {
    if [[ "$(snapshot)" == "$2" ]]; then
        pass "$1: nothing deleted"
    else
        fail "$1: nothing deleted"
        diff <(printf '%s\n' "$2") <(snapshot) | sed 's/^/    /' || true
    fi
}

expect_orphan() {
    if grep -qxF "orphan: $2" "$OUT"; then
        pass "$1: orphan ${2#"$TEST_ROOT"/}"
    else
        fail "$1: orphan ${2#"$TEST_ROOT"/}"
    fi
}

# The standard fixture: plan p.md naming spec s.md (relative), claimed
# from the repo itself. Sets PLAN, SPEC, WS.
standard_plan() {
    PLAN="$SP/plans/p.md"
    SPEC="$SP/specs/s.md"
    write_spec "$SPEC"
    write_plan "$PLAN" ".superpowers/specs/s.md"
    WS=$(claim "$REPO" "$PLAN")
}

# Refusal cases share one shape: exit 2, a reason, no delete lines, and an
# unchanged tree, whether or not --yes was given.
# expect_refused NAME SNAPSHOT DIR PLAN
expect_refused() {
    local name=$1 before=$2 dir=$3 plan=$4
    run_pc -C "$dir" "$plan"
    expect_rc "$name (dry run)" 2
    expect_stderr_reason "$name (dry run)"
    expect_no_deletions_printed "$name (dry run)"
    run_pc -C "$dir" --yes "$plan"
    expect_rc "$name (--yes)" 2
    expect_no_deletions_printed "$name (--yes)"
    expect_unchanged "$name" "$before"
}

test_usage_errors() {
    local name=usage_errors
    new_repo "$name"
    standard_plan
    local before
    before=$(snapshot)
    run_pc
    expect_rc "$name (no plan)" 2
    run_pc -C "$REPO" --bogus "$PLAN"
    expect_rc "$name (unknown flag)" 2
    run_pc -C "$REPO" "$PLAN" "$PLAN"
    expect_rc "$name (two plans)" 2
    run_pc -C "$CASE_DIR/missing" "$PLAN"
    expect_rc "$name (bad -C)" 2
    run_pc -C "$REPO" "$SP/plans/missing.md"
    expect_rc "$name (missing plan)" 2
    expect_unchanged "$name" "$before"
}

test_dry_run_lists_without_deleting() {
    local name=dry_run_lists_without_deleting
    new_repo "$name"
    standard_plan
    run_pc -C "$REPO" "$PLAN"
    expect_rc "$name" 0
    expect_lines "$name" "delete: " "delete: $PLAN
delete: $SPEC
delete: $WS"
    expect_exists "$name" "$PLAN" "$SPEC" "$WS"
}

test_yes_deletes_exactly_three() {
    local name=yes_deletes_exactly_three
    new_repo "$name"
    standard_plan
    local sib="$SP/plans/q.md" sib_ws
    write_plan "$sib" ".superpowers/specs/q-spec.md"
    write_spec "$SP/specs/q-spec.md"
    sib_ws=$(claim "$REPO" "$sib")
    mkdir -p "$SP/skilltest"
    printf 'x\n' > "$SP/skilltest/x"
    run_pc -C "$REPO" --yes "$PLAN"
    expect_rc "$name" 0
    expect_lines "$name" "deleted: " "deleted: $PLAN
deleted: $SPEC
deleted: $WS"
    expect_lines "$name" "delete: " ""
    expect_gone "$name" "$PLAN" "$SPEC" "$WS"
    expect_exists "$name" "$sib" "$sib_ws" "$SP/specs/q-spec.md" \
        "$SP/skilltest/x" "$SP/.gitignore"
}

test_relative_and_symlinked_paths() {
    local name=relative_and_symlinked_paths
    new_repo "$name"
    standard_plan
    local want="delete: $PLAN
delete: $SPEC
delete: $WS"
    run_pc -C "$REPO" .superpowers/plans/../plans/p.md
    expect_rc "$name (relative ..)" 0
    expect_lines "$name (relative ..)" "delete: " "$want"

    ln -s "$REPO" "$CASE_DIR/link"
    run_pc -C "$CASE_DIR/link" "$CASE_DIR/link/.superpowers/plans/p.md"
    expect_rc "$name (symlinked repo path)" 0
    expect_lines "$name (symlinked repo path)" "delete: " "$want"

    run_pc -C "$CASE_DIR/link/.superpowers" --yes plans/../plans/p.md
    expect_rc "$name (--yes via symlink)" 0
    expect_lines "$name (--yes via symlink)" "deleted: " "${want//delete: /deleted: }"
    expect_gone "$name" "$PLAN" "$SPEC" "$WS"
}

test_sibling_basename_survives() {
    local name=sibling_basename_survives
    new_repo "$name"
    standard_plan
    local wt="$CASE_DIR/wt" wt_plan wt_spec wt_ws
    new_worktree "$wt"
    wt_plan="$wt/.superpowers/plans/p.md"
    wt_spec="$wt/.superpowers/specs/s.md"
    write_spec "$wt_spec"
    write_plan "$wt_plan" ".superpowers/specs/s.md"
    wt_ws=$(claim "$REPO" "$wt_plan")
    if [[ "$WS" == "$SP/sdd/p" && "$wt_ws" == "$SP/sdd/p-plans" ]]; then
        pass "$name: fixture claims p and p-plans"
    else
        fail "$name: fixture claims p and p-plans (got $WS, $wt_ws)"
    fi

    run_pc -C "$REPO" "$wt_plan"
    expect_rc "$name (worktree plan, dry run)" 0
    expect_lines "$name (worktree plan, dry run)" "delete: " "delete: $wt_plan
delete: $wt_spec
delete: $wt_ws"

    run_pc -C "$REPO" --yes "$PLAN"
    expect_rc "$name" 0
    expect_lines "$name" "deleted: " "deleted: $PLAN
deleted: $SPEC
deleted: $WS"
    expect_gone "$name" "$PLAN" "$SPEC" "$WS"
    expect_exists "$name" "$wt_plan" "$wt_spec" "$wt_ws"
    expect_orphan "$name" "$wt_ws"
    expect_orphan "$name" "$wt_plan"
}

test_symlinked_superpowers_refused() {
    local name=symlinked_superpowers_refused
    new_repo "$name"
    standard_plan
    mv "$SP" "$CASE_DIR/real-sp"
    ln -s "$CASE_DIR/real-sp" "$SP"
    expect_refused "$name" "$(snapshot)" "$REPO" "$PLAN"
}

test_symlinked_plans_dir_refused() {
    local name=symlinked_plans_dir_refused
    new_repo "$name"
    standard_plan
    mv "$SP/plans" "$CASE_DIR/real-plans"
    ln -s "$CASE_DIR/real-plans" "$SP/plans"
    expect_refused "$name" "$(snapshot)" "$REPO" "$PLAN"
}

test_symlinked_plan_file_refused() {
    local name=symlinked_plan_file_refused
    new_repo "$name"
    mkdir -p "$CASE_DIR/outside"
    write_plan "$CASE_DIR/outside/p.md" ".superpowers/specs/s.md"
    write_spec "$SP/specs/s.md"
    ln -s "$CASE_DIR/outside/p.md" "$SP/plans/p.md"
    claim "$REPO" "$SP/plans/p.md" >/dev/null
    expect_refused "$name" "$(snapshot)" "$REPO" "$SP/plans/p.md"
}

test_symlinked_worktree_sdd_refused() {
    # The plan is sound, but the workspace a linked worktree claimed for it
    # sits behind a symlinked sdd/: its physical parent is not that
    # checkout's .superpowers/sdd. The target stays inside the worktree, so
    # git ls-files accepts the path and only the parent check refuses it.
    local name=symlinked_worktree_sdd_refused
    new_repo "$name"
    standard_plan
    local wt="$CASE_DIR/wt"
    new_worktree "$wt"
    claim "$wt" "$PLAN" >/dev/null
    mv "$wt/.superpowers/sdd" "$wt/real-sdd"
    ln -s "$wt/real-sdd" "$wt/.superpowers/sdd"
    expect_refused "$name" "$(snapshot)" "$REPO" "$PLAN"
}

test_symlinked_workspace_refused() {
    local name=symlinked_workspace_refused
    new_repo "$name"
    standard_plan
    mv "$WS" "$CASE_DIR/real-ws"
    ln -s "$CASE_DIR/real-ws" "$WS"
    expect_refused "$name" "$(snapshot)" "$REPO" "$PLAN"
}

test_shared_spec_kept() {
    local name=shared_spec_kept
    new_repo "$name"
    standard_plan
    # The other plan names the same spec by absolute path.
    write_plan "$SP/plans/q.md" "\`$SPEC\`"
    run_pc -C "$REPO" --yes "$PLAN"
    expect_rc "$name" 0
    expect_lines "$name" "deleted: " "deleted: $PLAN
deleted: $WS"
    expect_exists "$name" "$SPEC" "$SP/plans/q.md"
    expect_orphan "$name" "$SPEC"
}

test_tracked_plan_refused() {
    local name=tracked_plan_refused
    new_repo "$name"
    standard_plan
    git -C "$REPO" add -f "$PLAN"
    git -C "$REPO" commit -q -m "track plan"
    expect_refused "$name" "$(snapshot)" "$REPO" "$PLAN"
}

test_tracked_workspace_refused() {
    local name=tracked_workspace_refused
    new_repo "$name"
    standard_plan
    git -C "$REPO" add -f "$WS/plan-path"
    git -C "$REPO" commit -q -m "track workspace"
    expect_refused "$name" "$(snapshot)" "$REPO" "$PLAN"
}

test_plan_outside_plans_refused() {
    local name=plan_outside_plans_refused
    new_repo "$name"
    write_spec "$SP/specs/s.md"
    write_plan "$REPO/p.md" ".superpowers/specs/s.md"
    claim "$REPO" "$REPO/p.md" >/dev/null
    expect_refused "$name" "$(snapshot)" "$REPO" "$REPO/p.md"
    # Directly inside plans/ means directly: not a subdirectory of it.
    mkdir -p "$SP/plans/sub"
    write_plan "$SP/plans/sub/p.md" ".superpowers/specs/s.md"
    expect_refused "$name (plans subdir)" "$(snapshot)" "$REPO" "$SP/plans/sub/p.md"
}

test_worktree_workspace_cleaned() {
    local name=worktree_workspace_cleaned
    new_repo "$name"
    local wt="$CASE_DIR/wt" ws
    PLAN="$SP/plans/p.md"
    SPEC="$SP/specs/s.md"
    write_spec "$SPEC"
    write_plan "$PLAN" ".superpowers/specs/s.md"
    new_worktree "$wt"
    ws=$(claim "$wt" "$PLAN")
    run_pc -C "$wt" --yes "$PLAN"
    expect_rc "$name" 0
    expect_lines "$name" "deleted: " "deleted: $PLAN
deleted: $SPEC
deleted: $ws"
    expect_gone "$name" "$PLAN" "$SPEC" "$ws"
}

test_orphans_listed() {
    local name=orphans_listed
    new_repo "$name"
    standard_plan
    mkdir -p "$SP/brainstorm/123-abc" "$SP/reviews/r1" "$SP/skilltest"
    printf '1\n' > "$SP/brainstorm/.last-port"
    printf 't\n' > "$SP/brainstorm/.last-token"
    printf 'x\n' > "$SP/skilltest/x"
    run_pc -C "$REPO" "$PLAN"
    expect_rc "$name (dry run)" 0
    expect_orphan "$name" "$SP/brainstorm/123-abc"
    expect_orphan "$name" "$SP/reviews/r1"
    if grep -q 'skilltest\|\.last-port\|\.last-token\|\.gitignore' "$OUT"; then
        fail "$name: skilltest, .last-port, .last-token, .gitignore not listed"
    else
        pass "$name: skilltest, .last-port, .last-token, .gitignore not listed"
    fi
    if grep -qxF "orphan: $PLAN" "$OUT"; then
        fail "$name: a delete candidate is not an orphan"
    else
        pass "$name: a delete candidate is not an orphan"
    fi
    run_pc -C "$REPO" --yes "$PLAN"
    expect_rc "$name (--yes)" 0
    expect_orphan "$name (--yes)" "$SP/reviews/r1"
    if [[ "$(grep -n '^' "$OUT" | grep -m1 'orphan: ' | cut -d: -f1)" -gt \
          "$(grep -n '^deleted: ' "$OUT" | tail -n1 | cut -d: -f1)" ]]; then
        pass "$name: orphan lines follow deleted lines"
    else
        fail "$name: orphan lines follow deleted lines"
    fi
    expect_exists "$name" "$SP/brainstorm/123-abc" "$SP/reviews/r1" \
        "$SP/brainstorm/.last-port" "$SP/brainstorm/.last-token" "$SP/skilltest/x"
}

test_out_of_tree_spec_kept() {
    local name=out_of_tree_spec_kept
    new_repo "$name"
    mkdir -p "$REPO/docs"
    write_spec "$REPO/docs/s.md"
    PLAN="$SP/plans/p.md"
    write_plan "$PLAN" "docs/s.md"
    WS=$(claim "$REPO" "$PLAN")
    write_plan "$SP/plans/q.md" ".superpowers/specs/missing.md"
    run_pc -C "$REPO" --yes "$PLAN"
    expect_rc "$name" 0
    expect_lines "$name" "deleted: " "deleted: $PLAN
deleted: $WS"
    expect_exists "$name" "$REPO/docs/s.md"
    run_pc -C "$REPO" "$SP/plans/q.md"
    expect_rc "$name (missing spec)" 0
    expect_lines "$name (missing spec)" "delete: " "delete: $SP/plans/q.md"
}

test_spaces_in_paths() {
    local name=spaces_in_paths
    new_repo "spaces in paths" "my repo"
    PLAN="$SP/plans/my plan.md"
    SPEC="$SP/specs/my spec.md"
    write_spec "$SPEC"
    write_plan "$PLAN" "\`.superpowers/specs/my spec.md\`"
    WS=$(claim "$REPO" "$PLAN")
    mkdir -p "$SP/reviews/a review"
    run_pc -C "$REPO" --yes "$PLAN"
    expect_rc "$name" 0
    expect_lines "$name" "deleted: " "deleted: $PLAN
deleted: $SPEC
deleted: $WS"
    expect_gone "$name" "$PLAN" "$SPEC" "$WS"
    expect_orphan "$name" "$SP/reviews/a review"
}

test_newline_plan_refused() {
    # Command substitution strips trailing newlines: a plan named p.md<LF>
    # must never resolve to its sibling p.md.
    local name=newline_plan_refused
    new_repo "$name"
    standard_plan
    write_plan "$SP/plans/p.md"$'\n' ".superpowers/specs/s.md"
    write_plan "$SP/plans/p"$'\n'"q.md" ".superpowers/specs/s.md"
    expect_refused "$name (trailing)" "$(snapshot)" "$REPO" "$SP/plans/p.md"$'\n'
    expect_refused "$name (inside)" "$(snapshot)" "$REPO" "$SP/plans/p"$'\n'"q.md"
}

test_newline_workspace_refused() {
    local name=newline_workspace_refused
    new_repo "$name"
    standard_plan
    local wt="$CASE_DIR/w"$'\n'"t"
    new_worktree "$wt"
    claim "$wt" "$PLAN" >/dev/null
    expect_refused "$name" "$(snapshot)" "$REPO" "$PLAN"
}

test_newline_spec_refused() {
    # The Spec line has no newline, but its directory resolves physically
    # into a checkout whose path has one.
    local name=newline_spec_refused
    new_repo "$name"
    local wt="$CASE_DIR/w"$'\n'"t"
    new_worktree "$wt"
    write_spec "$wt/.superpowers/specs/s.md"
    ln -s "$wt/.superpowers/specs" "$REPO/nl-specs"
    PLAN="$SP/plans/p.md"
    write_plan "$PLAN" "nl-specs/s.md"
    claim "$REPO" "$PLAN" >/dev/null
    expect_refused "$name" "$(snapshot)" "$REPO" "$PLAN"
}

test_tracked_spec_refused() {
    local name=tracked_spec_refused
    new_repo "$name"
    standard_plan
    git -C "$REPO" add -f "$SPEC"
    git -C "$REPO" commit -q -m "track spec"
    expect_refused "$name" "$(snapshot)" "$REPO" "$PLAN"
}

test_shared_spec_alias_kept() {
    # The other plan names the spec through a symlink alias in specs/.
    local name=shared_spec_alias_kept
    new_repo "$name"
    standard_plan
    ln -s s.md "$SP/specs/alias.md"
    write_plan "$SP/plans/q.md" ".superpowers/specs/alias.md"
    run_pc -C "$REPO" --yes "$PLAN"
    expect_rc "$name" 0
    expect_lines "$name" "deleted: " "deleted: $PLAN
deleted: $WS"
    expect_exists "$name" "$SPEC" "$SP/specs/alias.md"
    expect_orphan "$name" "$SPEC"
}

test_hidden_plan_shares_spec() {
    local name=hidden_plan_shares_spec
    new_repo "$name"
    standard_plan
    write_plan "$SP/plans/.q.md" ".superpowers/specs/s.md"
    run_pc -C "$REPO" --yes "$PLAN"
    expect_rc "$name" 0
    expect_lines "$name" "deleted: " "deleted: $PLAN
deleted: $WS"
    expect_exists "$name" "$SPEC" "$SP/plans/.q.md"
    expect_orphan "$name" "$SPEC"
}

expect_stderr_has() {
    if grep -qF -- "$2" "$ERR"; then
        pass "$1: stderr names '$2'"
    else
        fail "$1: stderr names '$2' (got: $(head -c 300 "$ERR"))"
    fi
}

test_existing_lookup_error_refused() {
    # A linked worktree whose .superpowers is a symlink makes
    # `sdd-workspace --existing` exit 2 there. That is a failed check, never
    # "no workspace here": the run stops even though the plan's own
    # checkout is sound.
    local name=existing_lookup_error_refused
    new_repo "$name"
    standard_plan
    local wt="$CASE_DIR/wt"
    new_worktree "$wt"
    mv "$wt/.superpowers" "$CASE_DIR/real-wt-sp"
    ln -s "$CASE_DIR/real-wt-sp" "$wt/.superpowers"
    expect_refused "$name" "$(snapshot)" "$REPO" "$PLAN"
    expect_stderr_has "$name" "sdd-workspace --existing failed (exit 2)"
}

test_ls_files_error_refused() {
    # A git error while proving the plan untracked is a failed check, not
    # "untracked".
    local name=ls_files_error_refused
    new_repo "$name"
    standard_plan
    printf 'garbage' > "$REPO/.git/index"
    expect_refused "$name" "$(snapshot)" "$REPO" "$PLAN"
    expect_stderr_has "$name" "git ls-files failed in $REPO"
}

# expect_standard_cleanup NAME: a --yes run from $REPO deleted exactly the
# standard fixture's plan, spec, and workspace.
expect_standard_cleanup() {
    run_pc -C "$REPO" --yes "$PLAN"
    expect_rc "$1" 0
    expect_lines "$1" "deleted: " "deleted: $PLAN
deleted: $SPEC
deleted: $WS"
    expect_gone "$1" "$PLAN" "$SPEC" "$WS"
}

test_missing_worktree_entry_skipped() {
    local name=missing_worktree_entry_skipped
    new_repo "$name"
    standard_plan
    new_worktree "$CASE_DIR/wt"
    rm -rf "$CASE_DIR/wt"
    expect_standard_cleanup "$name"
}

test_foreign_repo_entry_skipped() {
    # The worktree's directory now holds a different repository, with a
    # workspace whose marker names this plan. It is not a checkout of this
    # repository: never a source of deletion candidates.
    local name=foreign_repo_entry_skipped
    new_repo "$name"
    standard_plan
    local wt="$CASE_DIR/wt" foreign_ws
    new_worktree "$wt"
    rm -rf "$wt"
    git init -q -b main "$wt"
    foreign_ws=$(claim "$wt" "$PLAN")
    expect_standard_cleanup "$name"
    expect_exists "$name" "$foreign_ws"
    if grep -qF "$wt/" "$OUT"; then
        fail "$name: nothing under the foreign repository is listed"
    else
        pass "$name: nothing under the foreign repository is listed"
    fi
}

test_git_env_refused() {
    # Git hooks export GIT_DIR. With it set, git would resolve every
    # existing worktree entry to itself and to this repository's common
    # directory, so the foreign repository below would pass as a checkout;
    # cleared, discovery could pick an enclosing repository instead. Either
    # variable is refused, naming it, with nothing deleted.
    local name=git_env_refused var
    new_repo "$name"
    standard_plan
    local wt="$CASE_DIR/wt"
    new_worktree "$wt"
    rm -rf "$wt"
    git init -q -b main "$wt"
    claim "$wt" "$PLAN" >/dev/null
    local before
    before=$(snapshot)
    for var in GIT_DIR GIT_WORK_TREE; do
        # Exported only around the helper runs; the fixture used plain git.
        export "$var=$REPO/.git"
        expect_refused "$name ($var)" "$before" "$REPO" "$PLAN"
        unset "$var"
        expect_stderr_has "$name ($var)" "$var is set"
    done
}

test_git_env_index_tracked_plan_refused() {
    # An exported GIT_INDEX_FILE naming an empty index must not make a
    # tracked plan read as untracked.
    local name=git_env_index_tracked_plan_refused
    new_repo "$name"
    standard_plan
    git -C "$REPO" add -f "$PLAN"
    git -C "$REPO" commit -q -m "track plan"
    GIT_INDEX_FILE="$TEST_ROOT/$name.empty-index" \
        expect_refused "$name" "$(snapshot)" "$REPO" "$PLAN"
    expect_stderr_has "$name" "is tracked by git"
}

test_nested_non_checkout_entry_skipped() {
    # A worktree inside the main checkout loses its .git: git now resolves
    # the directory to the main checkout, so it is not a checkout itself.
    local name=nested_non_checkout_entry_skipped
    new_repo "$name"
    standard_plan
    new_worktree "$REPO/nested"
    rm -f "$REPO/nested/.git"
    expect_standard_cleanup "$name"
}

test_non_checkout_entry_keeps_shared_spec() {
    # A worktree whose .git is gone is skipped, but a plan left in its
    # .superpowers/plans naming the same spec still keeps the spec, and its
    # workspace for this plan is not deleted.
    local name=non_checkout_entry_keeps_shared_spec
    new_repo "$name"
    standard_plan
    local wt="$CASE_DIR/wt" wt_ws
    new_worktree "$wt"
    write_plan "$wt/.superpowers/plans/q.md" "\`$SPEC\`"
    wt_ws=$(claim "$wt" "$PLAN")
    rm -f "$wt/.git"
    run_pc -C "$REPO" --yes "$PLAN"
    expect_rc "$name" 0
    expect_lines "$name" "deleted: " "deleted: $PLAN
deleted: $WS"
    expect_exists "$name" "$SPEC" "$wt_ws" "$wt/.superpowers/plans/q.md"
    expect_orphan "$name" "$SPEC"
}

test_unlistable_skipped_plans_keep_spec() {
    # A skipped entry's plans directory that cannot be listed might hold a
    # plan naming the spec: the spec is kept.
    local name=unlistable_skipped_plans_keep_spec
    if [[ "$(id -u)" -eq 0 ]]; then
        echo "  [SKIP] $name: root can list a mode-000 directory"
        return 0
    fi
    new_repo "$name"
    standard_plan
    local wt="$CASE_DIR/wt"
    new_worktree "$wt"
    write_plan "$wt/.superpowers/plans/q.md" "\`$SPEC\`"
    rm -f "$wt/.git"
    chmod 000 "$wt/.superpowers/plans"
    run_pc -C "$REPO" --yes "$PLAN"
    chmod 755 "$wt/.superpowers/plans"
    expect_rc "$name" 0
    expect_lines "$name" "deleted: " "deleted: $PLAN
deleted: $WS"
    expect_exists "$name" "$SPEC"
}

test_unenterable_c_dir_refused() {
    local name=unenterable_c_dir_refused
    if [[ "$(id -u)" -eq 0 ]]; then
        echo "  [SKIP] $name: root can enter a mode-000 directory"
        return 0
    fi
    new_repo "$name"
    standard_plan
    mkdir "$CASE_DIR/locked"
    chmod 000 "$CASE_DIR/locked"
    run_pc -C "$CASE_DIR/locked" "$PLAN"
    chmod 755 "$CASE_DIR/locked"
    expect_rc "$name" 2
    if [[ "$(wc -l < "$ERR")" -eq 1 ]] && grep -q '^plan-cleanup: ' "$ERR"; then
        pass "$name: one-line plan-cleanup reason on stderr"
    else
        fail "$name: one-line plan-cleanup reason on stderr (got: $(head -c 300 "$ERR"))"
    fi
    if [[ -s "$OUT" ]]; then
        fail "$name: prints nothing on stdout"
    else
        pass "$name: prints nothing on stdout"
    fi
}

# make_old_git: $OLD_GIT_DIR/git behaves like git before 2.36, whose
# `worktree list` has no -z and prints paths raw. OLD_GIT_QUOTE=1 also
# wraps worktree paths ending in /wt in double quotes; OLD_GIT_FAIL=1 makes
# every `worktree list` fail. The real git is $OLD_GIT_REAL.
OLD_GIT_DIR=""
make_old_git() {
    OLD_GIT_DIR="$TEST_ROOT/old-git"
    OLD_GIT_REAL=$(command -v git)
    export OLD_GIT_REAL
    mkdir -p "$OLD_GIT_DIR"
    cat > "$OLD_GIT_DIR/git" <<'EOF'
#!/usr/bin/env bash
wl=false z=false
for a in "$@"; do
    case "$a" in worktree) wl=true ;; -z) z=true ;; esac
done
if $wl; then
    if $z; then echo "error: unknown switch \`z'" >&2; exit 129; fi
    if [ -n "${OLD_GIT_FAIL:-}" ]; then echo "fatal: simulated failure" >&2; exit 128; fi
    if [ -n "${OLD_GIT_QUOTE:-}" ]; then
        "$OLD_GIT_REAL" "$@" | sed 's|^worktree \(.*/wt\)$|worktree "\1"|'
        exit "${PIPESTATUS[0]}"
    fi
fi
exec "$OLD_GIT_REAL" "$@"
EOF
    chmod +x "$OLD_GIT_DIR/git"
}

# old_git_fixture NAME [WT]: the standard fixture plus a linked worktree WT
# (default $CASE_DIR/wt) holding a plan that names the same spec, and a
# workspace claimed there for the plan. Sets WT and WT_WS.
old_git_fixture() {
    new_repo "$1"
    standard_plan
    WT=${2:-"$CASE_DIR/wt"}
    new_worktree "$WT"
    write_plan "$WT/.superpowers/plans/q.md" "\`$SPEC\`"
    WT_WS=$(claim "$WT" "$PLAN")
}

test_old_git_fallback() {
    # Without -z, the newline format still finds the linked worktree: its
    # workspace is deleted and its plan keeps the shared spec.
    local name=old_git_fallback
    old_git_fixture "$name"
    if PATH="$OLD_GIT_DIR:$PATH" git -C "$REPO" worktree list --porcelain -z >/dev/null 2>&1; then
        fail "$name: the simulated old git rejects -z"
    else
        pass "$name: the simulated old git rejects -z"
    fi
    PATH="$OLD_GIT_DIR:$PATH" run_pc -C "$REPO" --yes "$PLAN"
    expect_rc "$name" 0
    expect_lines "$name" "deleted: " "deleted: $PLAN
deleted: $WS
deleted: $WT_WS"
    expect_exists "$name" "$SPEC" "$WT/.superpowers/plans/q.md"
    expect_orphan "$name" "$SPEC"
}

test_old_git_hidden_admin_id() {
    # Older git named a worktree's admin directory after its basename, so a
    # dot-named one counts as registered too.
    local name=old_git_hidden_admin_id admin
    old_git_fixture "$name"
    admin=$(git -C "$WT" rev-parse --absolute-git-dir)
    mv "$admin" "${admin%/*}/.wt"
    printf 'gitdir: %s\n' "${admin%/*}/.wt" > "$WT/.git"
    PATH="$OLD_GIT_DIR:$PATH" run_pc -C "$REPO" --yes "$PLAN"
    expect_rc "$name" 0
    expect_lines "$name" "deleted: " "deleted: $PLAN
deleted: $WS
deleted: $WT_WS"
    expect_exists "$name" "$SPEC"
}

test_old_git_list_failure_refused() {
    local name=old_git_list_failure_refused
    old_git_fixture "$name"
    OLD_GIT_FAIL=1 PATH="$OLD_GIT_DIR:$PATH" \
        expect_refused "$name" "$(snapshot)" "$REPO" "$PLAN"
    expect_stderr_has "$name" "git worktree list failed"
}

test_old_git_newline_path_refused() {
    # The raw path spills onto a second line that is no porcelain line.
    local name=old_git_newline_path_refused
    old_git_fixture "$name" "$TEST_ROOT/$name/w"$'\n'"t"
    PATH="$OLD_GIT_DIR:$PATH" expect_refused "$name" "$(snapshot)" "$REPO" "$PLAN"
    expect_stderr_has "$name" "cannot parse"
}

test_old_git_forged_record_refused() {
    # The raw path forges a complete record for a directory that does not
    # exist, and the real worktree's lines then read as a record for
    # another one: every line parses, but there is one record too many.
    local name=old_git_forged_record_refused head
    head=$(printf '%040d' 0)
    old_git_fixture "$name" \
        "$TEST_ROOT/$name/a"$'\n'"HEAD $head"$'\n\n'"worktree $TEST_ROOT/$name/b"
    PATH="$OLD_GIT_DIR:$PATH" expect_refused "$name" "$(snapshot)" "$REPO" "$PLAN"
    expect_stderr_has "$name" "cannot parse"
}

test_old_git_quoted_path_refused() {
    # A quoted path names no directory as printed; skipping it would miss
    # the worktree's plan that shares the spec.
    local name=old_git_quoted_path_refused
    old_git_fixture "$name"
    OLD_GIT_QUOTE=1 PATH="$OLD_GIT_DIR:$PATH" \
        expect_refused "$name" "$(snapshot)" "$REPO" "$PLAN"
    expect_stderr_has "$name" "cannot parse"
}

# make_cut_git: $CUT_GIT_DIR/git cuts `git worktree list -z` short: it
# prints the first record only, then exits 1. CUT_GIT_AFTER=N lets the
# first N such runs through whole, counting runs in $CUT_GIT_COUNT.
# CUT_GIT_EXTRA=PATH instead prints the whole listing plus a record for
# PATH, then exits 1.
CUT_GIT_DIR=""
make_cut_git() {
    CUT_GIT_DIR="$TEST_ROOT/cut-git"
    CUT_GIT_REAL=$(command -v git)
    export CUT_GIT_REAL
    mkdir -p "$CUT_GIT_DIR"
    cat > "$CUT_GIT_DIR/git" <<'EOF'
#!/usr/bin/env bash
wl=false z=false
for a in "$@"; do
    case "$a" in worktree) wl=true ;; -z) z=true ;; esac
done
if $wl && $z; then
    n=$(( $(cat "$CUT_GIT_COUNT" 2>/dev/null || echo 0) + 1 ))
    echo "$n" > "$CUT_GIT_COUNT"
    if [ -n "${CUT_GIT_EXTRA:-}" ]; then
        "$CUT_GIT_REAL" "$@"
        printf 'worktree %s\0HEAD %040d\0detached\0\0' "$CUT_GIT_EXTRA" 0
        exit 1
    fi
    if [ "$n" -gt "${CUT_GIT_AFTER:-0}" ]; then
        while IFS= read -r -d '' f; do
            printf '%s\0' "$f"
            [ -n "$f" ] || break
        done < <("$CUT_GIT_REAL" "$@")
        exit 1
    fi
fi
exec "$CUT_GIT_REAL" "$@"
EOF
    chmod +x "$CUT_GIT_DIR/git"
}

# expect_fixture_cleanup NAME: the old_git_fixture outcome. The linked
# worktree's workspace is deleted and its plan keeps the shared spec.
expect_fixture_cleanup() {
    expect_rc "$1" 0
    expect_lines "$1" "deleted: " "deleted: $PLAN
deleted: $WS
deleted: $WT_WS"
    expect_exists "$1" "$SPEC" "$WT/.superpowers/plans/q.md"
}

test_worktree_list_cut_short_not_trusted() {
    # Every -z run is cut short after the main worktree and fails: its
    # entries are not used, so the linked worktree still counts.
    local name=worktree_list_cut_short_not_trusted
    old_git_fixture "$name"
    CUT_GIT_COUNT="$TEST_ROOT/$name.count" PATH="$CUT_GIT_DIR:$PATH" \
        run_pc -C "$REPO" --yes "$PLAN"
    expect_fixture_cleanup "$name"
}

test_worktree_list_later_run_cut_short() {
    # The first -z run is whole and every later one is cut short: the
    # listing is read from one run, never a second unchecked one.
    local name=worktree_list_later_run_cut_short
    old_git_fixture "$name"
    CUT_GIT_AFTER=1 CUT_GIT_COUNT="$TEST_ROOT/$name.count" PATH="$CUT_GIT_DIR:$PATH" \
        run_pc -C "$REPO" --yes "$PLAN"
    expect_fixture_cleanup "$name"
}

test_failed_worktree_list_records_unused() {
    # A failed -z run names a copy of the linked worktree, which git would
    # resolve as a checkout of this repository. No record of a failed run
    # is used, so the copy's workspace is never a deletion candidate.
    local name=failed_worktree_list_records_unused
    old_git_fixture "$name"
    local wt2="$CASE_DIR/wt2"
    cp -a "$WT" "$wt2"
    CUT_GIT_EXTRA="$wt2" CUT_GIT_COUNT="$TEST_ROOT/$name.count" PATH="$CUT_GIT_DIR:$PATH" \
        run_pc -C "$REPO" --yes "$PLAN"
    expect_fixture_cleanup "$name"
    expect_exists "$name" "$wt2/.superpowers/sdd/p"
}

main() {
    echo "=== Test: plan-cleanup ==="
    TEST_ROOT="$(cd "$(mktemp -d)" && pwd -P)"
    trap cleanup EXIT
    make_old_git
    make_cut_git

    test_usage_errors
    test_dry_run_lists_without_deleting
    test_yes_deletes_exactly_three
    test_relative_and_symlinked_paths
    test_sibling_basename_survives
    test_symlinked_superpowers_refused
    test_symlinked_plans_dir_refused
    test_symlinked_plan_file_refused
    test_symlinked_worktree_sdd_refused
    test_symlinked_workspace_refused
    test_shared_spec_kept
    test_tracked_plan_refused
    test_tracked_workspace_refused
    test_plan_outside_plans_refused
    test_worktree_workspace_cleaned
    test_orphans_listed
    test_out_of_tree_spec_kept
    test_spaces_in_paths
    test_newline_plan_refused
    test_newline_workspace_refused
    test_newline_spec_refused
    test_tracked_spec_refused
    test_shared_spec_alias_kept
    test_hidden_plan_shares_spec
    test_unenterable_c_dir_refused
    test_existing_lookup_error_refused
    test_ls_files_error_refused
    test_missing_worktree_entry_skipped
    test_foreign_repo_entry_skipped
    test_git_env_refused
    test_git_env_index_tracked_plan_refused
    test_nested_non_checkout_entry_skipped
    test_non_checkout_entry_keeps_shared_spec
    test_unlistable_skipped_plans_keep_spec
    test_old_git_fallback
    test_old_git_hidden_admin_id
    test_old_git_list_failure_refused
    test_old_git_newline_path_refused
    test_old_git_forged_record_refused
    test_old_git_quoted_path_refused
    test_worktree_list_cut_short_not_trusted
    test_worktree_list_later_run_cut_short
    test_failed_worktree_list_records_unused

    echo ""
    if [[ "$FAILURES" -eq 0 ]]; then
        echo "=== All plan-cleanup tests passed ==="
    else
        echo "=== $FAILURES plan-cleanup test(s) failed ==="
        exit 1
    fi
}

main "$@"
