#!/usr/bin/env bash
# Fast tests for start-server.sh shell-only platform decisions.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
START_SCRIPT="$REPO_ROOT/skills/brainstorming/scripts/start-server.sh"

TEST_DIR="${TMPDIR:-/tmp}/brainstorm-start-test-$$"
passed=0
failed=0

cleanup() {
  rm -rf "$TEST_DIR"
}
trap cleanup EXIT

# Sessions for a project in a git repo land under <repo>/.superpowers.
project_scratch() {
  echo "$(cd "$1" && pwd -P)/.superpowers"
}

# A throwaway git repo at $1 (sessions under it are self-ignored).
make_repo() {
  mkdir -p "$1" && git -C "$1" init -q
}

pass() {
  echo "  PASS: $1"
  passed=$((passed + 1))
}

fail() {
  echo "  FAIL: $1"
  echo "    $2"
  failed=$((failed + 1))
}

make_fake_uname() {
  local fake_bin="$1"
  cat > "$fake_bin/uname" <<'EOF'
#!/usr/bin/env bash
if [[ "${1:-}" == "-s" ]]; then
  echo "MINGW64_NT-10.0"
else
  /usr/bin/uname "$@"
fi
EOF
  chmod +x "$fake_bin/uname"
}

run_bounded() {
  if command -v timeout >/dev/null 2>&1; then
    timeout 3 "$@"
  else
    perl -e 'alarm 3; exec @ARGV' "$@"
  fi
}

echo ""
echo "--- start-server.sh platform detection ---"

mkdir -p "$TEST_DIR/fake-bin"
make_repo "$TEST_DIR/project"
make_fake_uname "$TEST_DIR/fake-bin"

cat > "$TEST_DIR/fake-bin/node" <<'EOF'
#!/usr/bin/env bash
echo "CAPTURED_OWNER_PID=${BRAINSTORM_OWNER_PID:-__UNSET__}"
printf 'CAPTURED_ARGV=%s\n' "$@"
exit 0
EOF
chmod +x "$TEST_DIR/fake-bin/node"

captured=$(
  PATH="$TEST_DIR/fake-bin:$PATH" \
    MSYSTEM="" \
    bash "$START_SCRIPT" --project-dir "$TEST_DIR/project" --foreground 2>/dev/null || true
)
owner_pid_value=$(echo "$captured" | grep "CAPTURED_OWNER_PID=" | head -1 | sed 's/CAPTURED_OWNER_PID=//')

if [[ "$owner_pid_value" == "" || "$owner_pid_value" == "__UNSET__" ]]; then
  pass "clears BRAINSTORM_OWNER_PID when uname reports a Windows-like shell"
else
  fail "clears BRAINSTORM_OWNER_PID when uname reports a Windows-like shell" \
       "expected empty or unset, got '$owner_pid_value'"
fi

if echo "$captured" | grep -Eq '^CAPTURED_ARGV=--brainstorm-server-id=[A-Za-z0-9_-]{32,64}$'; then
  pass "passes shell-safe server instance id argv"
else
  fail "passes shell-safe server instance id argv" \
       "expected exact --brainstorm-server-id=<safe id> argv line, got: $captured"
fi

server_id_file=$(find "$(project_scratch "$TEST_DIR/project")/brainstorm" -name server-instance-id -print 2>/dev/null | head -1)
server_id_value=""
if [[ -n "$server_id_file" ]]; then
  server_id_value="$(tr -d '\r\n' < "$server_id_file")"
fi
if [[ "$server_id_value" =~ ^[A-Za-z0-9_-]{32,64}$ ]]; then
  pass "writes shell-safe server-instance-id state file"
else
  fail "writes shell-safe server-instance-id state file" \
       "expected valid id in state, got '$server_id_value'"
fi

rm -rf "$(project_scratch "$TEST_DIR/project")"

cat > "$TEST_DIR/fake-bin/node" <<'EOF'
#!/usr/bin/env bash
echo "FOREGROUND_MODE=true"
exit 0
EOF
chmod +x "$TEST_DIR/fake-bin/node"

captured=$(
  PATH="$TEST_DIR/fake-bin:$PATH" \
    MSYSTEM="" \
    bash "$START_SCRIPT" --project-dir "$TEST_DIR/project" 2>/dev/null || true
)

if echo "$captured" | grep -q "FOREGROUND_MODE=true"; then
  pass "auto-foregrounds when uname reports a Windows-like shell"
else
  fail "auto-foregrounds when uname reports a Windows-like shell" \
       "expected foreground node path, got: $captured"
fi

echo ""
echo "--- start-server.sh relative --project-dir ---"

cat > "$TEST_DIR/fake-bin/node" <<'EOF'
#!/usr/bin/env bash
echo "CAPTURED_BRAINSTORM_DIR=${BRAINSTORM_DIR:-__UNSET__}"
exit 0
EOF
chmod +x "$TEST_DIR/fake-bin/node"

# The script cds into its own directory before starting the server, so a
# relative --project-dir must be resolved against the caller's cwd first.
# Covers an existing dir and a not-yet-created one, both with spaces.
for relative_dir in "." "new project dir"; do
  caller_dir="$TEST_DIR/caller with space"
  rm -rf "$caller_dir"
  make_repo "$caller_dir"
  expected_root="$(cd "$caller_dir" && pwd -P)"
  if [[ "$relative_dir" != "." ]]; then
    expected_root="$expected_root/$relative_dir"
  fi
  # Session dirs live under <repo>/.superpowers; the caller dir is the repo
  # root, so a project dir below it still resolves to the same place.
  expected_scratch="$(cd "$caller_dir" && pwd -P)/.superpowers"

  captured=$(
    cd "$caller_dir" &&
      PATH="$TEST_DIR/fake-bin:$PATH" \
        MSYSTEM="" \
        bash "$START_SCRIPT" --project-dir "$relative_dir" --foreground 2>&1 || true
  )
  brainstorm_dir=$(echo "$captured" | grep "CAPTURED_BRAINSTORM_DIR=" | head -1 | sed 's/CAPTURED_BRAINSTORM_DIR=//')

  case "$brainstorm_dir" in
    "$expected_scratch/brainstorm/"*)
      pass "--project-dir '$relative_dir' gives the server an absolute session dir keyed by the caller's cwd" ;;
    *)
      fail "--project-dir '$relative_dir' gives the server an absolute session dir keyed by the caller's cwd" \
           "expected prefix '$expected_scratch/brainstorm/', got: $captured" ;;
  esac
  if [[ -z "$(git -C "$caller_dir" status --porcelain -uall)" ]]; then
    pass "--project-dir '$relative_dir' leaves git status clean"
  else
    fail "--project-dir '$relative_dir' leaves git status clean" \
         "$(git -C "$caller_dir" status --porcelain -uall)"
  fi

  if [[ -n "$brainstorm_dir" && -f "$brainstorm_dir/state/server.pid" ]]; then
    pass "--project-dir '$relative_dir' writes server.pid into the project session dir"
  else
    fail "--project-dir '$relative_dir' writes server.pid into the project session dir" \
         "no server.pid under '$brainstorm_dir/state', output: $captured"
  fi
  rm -rf "$expected_scratch"
done

echo ""
echo "--- start-server.sh session location ---"

# The fake MINGW uname would make start-server skip nothing useful here.
rm -f "$TEST_DIR/fake-bin/uname"

# No --project-dir: the session is /tmp/brainstorm-<id>, deleted on stop.
captured=$(
  cd "$TEST_DIR/project" &&
    PATH="$TEST_DIR/fake-bin:$PATH" MSYSTEM="" \
      bash "$START_SCRIPT" --foreground 2>&1 || true
)
brainstorm_dir=$(echo "$captured" | grep "CAPTURED_BRAINSTORM_DIR=" | head -1 | sed 's/CAPTURED_BRAINSTORM_DIR=//')
case "$brainstorm_dir" in
  /tmp/brainstorm-*)
    pass "no --project-dir puts the session at /tmp/brainstorm-<id>" ;;
  *)
    fail "no --project-dir puts the session at /tmp/brainstorm-<id>" \
         "expected prefix '/tmp/brainstorm-', got: $captured" ;;
esac
# The no-project dir is created by mktemp -d: random suffix, owner-only.
# A predictable name in shared /tmp lets another local user pre-create it
# (and read the token written there).
if [[ "$(basename "$brainstorm_dir")" =~ ^brainstorm-[A-Za-z0-9]{10}$ \
      && -d "$brainstorm_dir" && ! -L "$brainstorm_dir" && -O "$brainstorm_dir" \
      && "$(stat -c %a "$brainstorm_dir" 2>/dev/null || stat -f %Lp "$brainstorm_dir")" == 700 ]]; then
  pass "no-project session dir is mktemp-random and mode 700"
else
  fail "no-project session dir is mktemp-random and mode 700" \
       "dir=$brainstorm_dir mode=$(stat -c %a "$brainstorm_dir" 2>/dev/null)"
fi
[[ "$brainstorm_dir" == /tmp/brainstorm-* ]] && rm -rf "$brainstorm_dir"

# mktemp failing leaves no session: JSON error, exit 1, nothing started.
mkdir -p "$TEST_DIR/no-mktemp-bin"
printf '#!/usr/bin/env bash\nexit 1\n' > "$TEST_DIR/no-mktemp-bin/mktemp"
chmod +x "$TEST_DIR/no-mktemp-bin/mktemp"
out=$(
  cd "$TEST_DIR/project" &&
    PATH="$TEST_DIR/no-mktemp-bin:$TEST_DIR/fake-bin:$PATH" MSYSTEM="" \
      bash "$START_SCRIPT" --foreground 2>/dev/null
)
status=$?
if [[ $status -eq 1 && "$out" == '{"error": "'*'"}' && "$out" != *CAPTURED_* ]]; then
  pass "mktemp failure for the no-project dir -> JSON error and exit 1"
else
  fail "mktemp failure for the no-project dir -> JSON error and exit 1" "status=$status out=$out"
fi

# --project-dir outside any git repo is treated as no project.
nonrepo="$(mktemp -d)"
captured=$(
  PATH="$TEST_DIR/fake-bin:$PATH" MSYSTEM="" \
    bash "$START_SCRIPT" --project-dir "$nonrepo" --foreground 2>&1 || true
)
brainstorm_dir=$(echo "$captured" | grep "CAPTURED_BRAINSTORM_DIR=" | head -1 | sed 's/CAPTURED_BRAINSTORM_DIR=//')
case "$brainstorm_dir" in
  /tmp/brainstorm-*)
    pass "non_repo_project_dir: --project-dir outside a repo falls back to /tmp/brainstorm-<id>" ;;
  *)
    fail "non_repo_project_dir: --project-dir outside a repo falls back to /tmp/brainstorm-<id>" \
         "expected prefix '/tmp/brainstorm-', got: $captured" ;;
esac
if [[ ! -e "$nonrepo/.superpowers" ]]; then
  pass "non_repo_project_dir: writes nothing into the non-repo dir"
else
  fail "non_repo_project_dir: writes nothing into the non-repo dir" "found $nonrepo/.superpowers"
fi
[[ "$brainstorm_dir" == /tmp/brainstorm-* ]] && rm -rf "$brainstorm_dir"
rm -rf "$nonrepo"

# symlinked_superpowers: scratch-dir refuses, so start-server reports the
# refusal as JSON, exits 1, and starts nothing.
make_repo "$TEST_DIR/symrepo"
mkdir -p "$TEST_DIR/symtarget"
ln -s "$TEST_DIR/symtarget" "$TEST_DIR/symrepo/.superpowers"
out=$(
  PATH="$TEST_DIR/fake-bin:$PATH" MSYSTEM="" \
    bash "$START_SCRIPT" --project-dir "$TEST_DIR/symrepo" --foreground 2>/dev/null
)
status=$?
if [[ $status -eq 1 && "$out" == '{"error": "'*'"}' && "$out" != *CAPTURED_* ]]; then
  pass "symlinked_superpowers -> JSON error and exit 1"
else
  fail "symlinked_superpowers -> JSON error and exit 1" "status=$status out=$out"
fi

# The JSON error stays valid JSON with a non-empty message when the helper's
# message holds control characters (tab, CR, ^A in the repo path), and when
# mktemp can't capture the helper's stderr at all.
is_json_error() {
  node -e 'const e = JSON.parse(require("fs").readFileSync(0, "utf8")).error;
           process.exit(typeof e === "string" && e.length > 0 ? 0 : 1)' <<<"$1" 2>/dev/null
}
tab_repo="$TEST_DIR/tab"$'\t'"cr"$'\r'"ctl"$'\001'"repo"
make_repo "$tab_repo"
ln -s "$TEST_DIR/symtarget" "$tab_repo/.superpowers"
out=$(
  PATH="$TEST_DIR/fake-bin:$PATH" MSYSTEM="" \
    bash "$START_SCRIPT" --project-dir "$tab_repo" --foreground 2>/dev/null
)
status=$?
if [[ $status -eq 1 && "$out" == *'\tcr\rctlrepo'* ]] && is_json_error "$out"; then
  pass "control characters in the repo path -> valid JSON error"
else
  fail "control characters in the repo path -> valid JSON error" "status=$status out=$out"
fi
# The helper's stderr then goes to ours: appended, so a log file already
# holding earlier lines keeps them.
out=$(
  {
    echo "earlier line" >&2
    PATH="$TEST_DIR/fake-bin:$PATH" MSYSTEM="" \
      TMPDIR="$TEST_DIR/no-such-tmpdir" bash "$START_SCRIPT" --project-dir "$TEST_DIR/symrepo" --foreground
  } 2>"$TEST_DIR/mktemp-stderr.log"
)
status=$?
if [[ $status -eq 1 ]] && is_json_error "$out"; then
  pass "mktemp failure -> JSON error with a non-empty message"
else
  fail "mktemp failure -> JSON error with a non-empty message" "status=$status out=$out"
fi
if [[ "$(head -n 1 "$TEST_DIR/mktemp-stderr.log")" == "earlier line" ]] \
   && grep -q "is a symlink" "$TEST_DIR/mktemp-stderr.log"; then
  pass "mktemp failure -> helper message appended to stderr, earlier lines kept"
else
  fail "mktemp failure -> helper message appended to stderr, earlier lines kept" \
       "stderr: $(cat "$TEST_DIR/mktemp-stderr.log")"
fi

echo "--- start-server.sh missing values & Cursor auto-foreground ---"

mkdir -p "$TEST_DIR/nonwin-bin" "$TEST_DIR/arg-caller"
cat > "$TEST_DIR/nonwin-bin/uname" <<'EOF'
#!/usr/bin/env bash
[[ "${1:-}" == "-s" ]] && echo "Linux" || exec /usr/bin/uname "$@"
EOF
cat > "$TEST_DIR/nonwin-bin/node" <<'EOF'
#!/usr/bin/env bash
echo "FOREGROUND_MODE=true"
EOF
chmod +x "$TEST_DIR/nonwin-bin/uname" "$TEST_DIR/nonwin-bin/node"

check_missing_value() {
  local label="$1" expected_flag="$2"
  shift 2
  local rc=0 captured=""
  captured=$(cd "$TEST_DIR/arg-caller" && PATH="$TEST_DIR/nonwin-bin:$PATH" run_bounded bash "$START_SCRIPT" "$@" 2>&1) || rc=$?
  if [[ "$rc" -eq 1 ]] && echo "$captured" | grep -q '"error":' && echo "$captured" | grep -Fq -- "$expected_flag"; then
    pass "$label"
  else
    fail "$label" "expected rc=1 and JSON error mentioning $expected_flag, got rc=$rc output: $captured"
  fi
}

for flag in --project-dir --host --url-host --idle-timeout-minutes; do
  check_missing_value "$flag with no value fails fast with JSON error" "$flag" "$flag"
done
check_missing_value "--project-dir followed by --open fails fast with JSON error" "--project-dir" --project-dir --open
check_missing_value "--project-dir with empty string fails fast with JSON error" "--project-dir" --project-dir ""

rm -rf "$TEST_DIR/project"/* "$TEST_DIR/project"/.superpowers
rc=0
captured=$(CODEX_CI="" CURSOR_AGENT=1 CURSOR_EXTENSION_HOST_ROLE="" CURSOR_PLUGIN_ROOT="" MSYSTEM="" \
  PATH="$TEST_DIR/nonwin-bin:$PATH" run_bounded bash "$START_SCRIPT" --project-dir "$TEST_DIR/project" 2>&1) || rc=$?
if [[ "$rc" -eq 0 ]] && echo "$captured" | grep -q "FOREGROUND_MODE=true"; then
  pass "auto-foregrounds when CURSOR_AGENT is set on non-Windows uname"
else
  fail "auto-foregrounds when CURSOR_AGENT is set on non-Windows uname" "expected rc=0 and FOREGROUND_MODE=true, got rc=$rc output: $captured"
fi

rm -rf "$TEST_DIR/project"/* "$TEST_DIR/project"/.superpowers
rc=0
captured=$(CODEX_CI="" CURSOR_AGENT="" CURSOR_EXTENSION_HOST_ROLE=agent-exec CURSOR_PLUGIN_ROOT="" MSYSTEM="" OSTYPE=linux-gnu \
  PATH="$TEST_DIR/nonwin-bin:$PATH" run_bounded bash "$START_SCRIPT" --project-dir "$TEST_DIR/project" 2>&1) || rc=$?
if [[ "$rc" -eq 0 ]] && echo "$captured" | grep -q "FOREGROUND_MODE=true"; then
  pass "auto-foregrounds when CURSOR_EXTENSION_HOST_ROLE=agent-exec on non-Windows uname"
else
  fail "auto-foregrounds when CURSOR_EXTENSION_HOST_ROLE=agent-exec on non-Windows uname" "expected rc=0 and FOREGROUND_MODE=true, got rc=$rc output: $captured"
fi

cat > "$TEST_DIR/nonwin-bin/node" <<'EOF'
#!/usr/bin/env bash
echo '{"type":"server-started","port":12345}'
EOF
chmod +x "$TEST_DIR/nonwin-bin/node"

rm -rf "$TEST_DIR/project"/* "$TEST_DIR/project"/.superpowers
rc=0
captured=$(CODEX_CI="" CURSOR_AGENT=1 CURSOR_EXTENSION_HOST_ROLE="" CURSOR_PLUGIN_ROOT="" MSYSTEM="" \
  PATH="$TEST_DIR/nonwin-bin:$PATH" run_bounded bash "$START_SCRIPT" --project-dir "$TEST_DIR/project" --background 2>&1) || rc=$?
if [[ "$rc" -eq 1 ]] && echo "$captured" | grep -q "Server started but was killed"; then
  pass "--background overrides Cursor auto-foreground"
else
  fail "--background overrides Cursor auto-foreground" "expected background branch, got rc=$rc output: $captured"
fi

rm -rf "$TEST_DIR/project"/* "$TEST_DIR/project"/.superpowers
rc=0
captured=$(CODEX_CI="" CURSOR_AGENT="" CURSOR_EXTENSION_HOST_ROLE=user CURSOR_PLUGIN_ROOT="" MSYSTEM="" OSTYPE=linux-gnu \
  PATH="$TEST_DIR/nonwin-bin:$PATH" run_bounded bash "$START_SCRIPT" --project-dir "$TEST_DIR/project" 2>&1) || rc=$?
if [[ "$rc" -eq 1 ]] && echo "$captured" | grep -q "Server started but was killed"; then
  pass "stays in background when CURSOR_EXTENSION_HOST_ROLE is not agent-exec"
else
  fail "stays in background when CURSOR_EXTENSION_HOST_ROLE is not agent-exec" "expected background branch, got rc=$rc output: $captured"
fi

rm -rf "$TEST_DIR/project"/* "$TEST_DIR/project"/.superpowers
rc=0
captured=$(CODEX_CI="" CURSOR_AGENT="" CURSOR_EXTENSION_HOST_ROLE="" CURSOR_PLUGIN_ROOT=/some/plugin MSYSTEM="" OSTYPE=linux-gnu \
  PATH="$TEST_DIR/nonwin-bin:$PATH" run_bounded bash "$START_SCRIPT" --project-dir "$TEST_DIR/project" 2>&1) || rc=$?
if [[ "$rc" -eq 1 ]] && echo "$captured" | grep -q "Server started but was killed"; then
  pass "stays in background when only CURSOR_PLUGIN_ROOT is set"
else
  fail "stays in background when only CURSOR_PLUGIN_ROOT is set" "expected background branch, got rc=$rc output: $captured"
fi

echo ""
echo "--- Results: $passed passed, $failed failed ---"
if [[ $failed -gt 0 ]]; then
  exit 1
fi
