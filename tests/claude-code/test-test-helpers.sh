#!/usr/bin/env bash
# Tests for tests/claude-code/test-helpers.sh: the exported helpers work in
# a child shell, and create_test_plan's plans stay inside the project's
# self-ignoring .superpowers.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
FAILURES=0
pass() { echo "  [PASS] $1"; }
fail() {
    echo "  [FAIL] $1"
    FAILURES=$((FAILURES + 1))
}

echo "=== Test: test-helpers.sh ==="
TEST_ROOT="$(mktemp -d)"
trap 'rm -rf "$TEST_ROOT"' EXIT

# shellcheck source=/dev/null
source "$SCRIPT_DIR/test-helpers.sh"

# The exported helpers work from a child shell too.
project=$(create_test_project)
plan=$(create_test_plan "$project" child-plan)
bash -c 'cleanup_test_project "$1"' _ "$project" 2>"$TEST_ROOT/child.err" || true
if [[ "$plan" == "$project/.superpowers/plans/child-plan.md" && ! -e "$project" ]]; then
    pass "create_test_plan writes under the project's .superpowers/plans and cleanup removes it from a child shell"
else
    fail "create_test_plan writes under the project's .superpowers/plans and cleanup removes it from a child shell"
    echo "    plan: $plan"
    echo "    project exists: $([[ -e "$project" ]] && echo yes || echo no)"
    echo "    stderr: $(cat "$TEST_ROOT/child.err")"
fi

# The plan is ignored once the project becomes a repo.
project=$(create_test_project)
create_test_plan "$project" ignored-plan >/dev/null
git init -q "$project"
if [[ -z "$(git -C "$project" status --porcelain -uall)" ]]; then
    pass "a created test plan never shows in git status"
else
    fail "a created test plan never shows in git status"
    echo "    status: $(git -C "$project" status --porcelain -uall)"
fi
cleanup_test_project "$project"

echo
if ((FAILURES)); then
    echo "FAILED: $FAILURES case(s)"
    exit 1
fi
echo "All test-helpers tests passed"
