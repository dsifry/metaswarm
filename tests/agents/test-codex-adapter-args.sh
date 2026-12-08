#!/usr/bin/env bash
# tests/agents/test-codex-adapter-args.sh
# The Codex adapter's exec flags, against a fake codex that behaves like codex-cli 0.174.0:
# `codex exec --full-auto` was removed there ("error: unexpected argument '--full-auto' found", exit 2).

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
ADAPTER="$REPO_ROOT/skills/external-tools/adapters/codex.sh"
PASS=0
FAIL=0
TMP_BASE="$(mktemp -d)"
# bash 3.2 exits with the EXIT trap's status (0) when `set -u` aborts the script,
# so a crash would look like a pass. DONE is set only after the summary runs.
DONE=0
trap 'rm -rf "${TMP_BASE:?}"; [ "$DONE" = 1 ] || { echo "ABORTED before summary" >&2; exit 1; }' EXIT

pass() { PASS=$((PASS + 1)); echo "  PASS: $1"; }
fail() { FAIL=$((FAIL + 1)); echo "  FAIL: $1"; }
check() { if [ "$2" = "0" ]; then pass "$1"; else fail "$1"; fi; }

# Fake codex. The adapter runs it under `env -i HOME PATH ...`, so it logs argv under $HOME.
# Like codex-cli 0.174.0 it refuses --full-auto; otherwise it writes a file into the -C dir
# (implement only) and prints one JSON event.
FAKE="$TMP_BASE/fakebin"; mkdir -p "$FAKE"
cat > "$FAKE/codex" <<'FAKE_EOF'
#!/usr/bin/env bash
if [ "${1:-}" = "--version" ]; then echo "codex-cli 0.174.0"; exit 0; fi
printf '%s\n' "$*" >> "$HOME/codex-argv"
for a in "$@"; do
  if [ "$a" = "--full-auto" ]; then
    echo "error: unexpected argument '--full-auto' found" >&2
    exit 2
  fi
done
dir=""; prev=""; sandbox=""
for a in "$@"; do
  [ "$prev" = "-C" ] && dir="$a"
  [ "$prev" = "--sandbox" ] && sandbox="$a"
  prev="$a"
done
if [ "$sandbox" = "workspace-write" ] && [ -n "$dir" ]; then printf 'written by fake codex\n' > "$dir/fake-change.txt"; fi
printf '%s\n' '{"type":"turn.completed","usage":{"input_tokens":10,"output_tokens":2}}'
exit 0
FAKE_EOF
chmod +x "$FAKE/codex"
SYS_PATH="/usr/bin:/bin:/usr/sbin:/sbin"
command -v jq >/dev/null 2>&1 && SYS_PATH="$SYS_PATH:$(dirname "$(command -v jq)")"

# A project with one commit; HOME is a scratch dir so adapter logs stay out of the real ~/.claude.
P="$TMP_BASE/proj"; mkdir -p "$P"
git -C "$P" init -q
printf 'seed\n' > "$P/seed.txt"
git -C "$P" add -A && git -C "$P" -c user.name=t -c user.email=t@t commit -qm seed
printf 'do it\n' > "$TMP_BASE/prompt.md"
FAKE_HOME="$TMP_BASE/home"; mkdir -p "$FAKE_HOME"

run_codex() {
  RC=0
  (cd "$P" && env HOME="$FAKE_HOME" PATH="$FAKE:$SYS_PATH" CLAUDE_PLUGIN_ROOT="$REPO_ROOT" \
      bash "$ADAPTER" "$@" >"$TMP_BASE/out" 2>"$TMP_BASE/err") || RC=$?
  OUT="$(cat "$TMP_BASE/out")"
}
exec_line() { grep -E '^exec ' "$FAKE_HOME/codex-argv" 2>/dev/null | tail -1; }

echo "== codex adapter exec flags"
bash -n "$ADAPTER" 2>/dev/null; check "codex.sh syntax" "$?"

echo "Test: implement"
run_codex implement --worktree "$P" --prompt-file "$TMP_BASE/prompt.md"
exec_line | grep -q -E -- '(^| )--full-auto( |$)' && fail "implement still passes --full-auto: $(exec_line)" || pass "implement does not pass --full-auto (removed in codex-cli 0.174.0)"
exec_line | grep -q -E -- '(^| )--sandbox workspace-write( |$)'; check "implement passes --sandbox workspace-write" "$?"
[ "$RC" -eq 0 ]; check "implement exits 0 against a codex that refuses --full-auto" "$?"
[ "$(printf '%s' "$OUT" | jq -r .exit_code 2>/dev/null)" = 0 ] && [ "$(printf '%s' "$OUT" | jq -r .error_type 2>/dev/null)" = null ]
check "implement result: exit_code 0, no error_type" "$?"
git -C "$P" log -1 --name-only --format=%s | grep -q fake-change.txt; check "implement commits codex's change in the worktree" "$?"

echo "Test: review"
run_codex review --worktree "$P" --rubric-file "$TMP_BASE/prompt.md" --spec-file "$TMP_BASE/prompt.md"
exec_line | grep -q -E -- '(^| )--sandbox read-only( |$)'; check "review still passes --sandbox read-only" "$?"
exec_line | grep -q -E -- '(^| )(--full-auto|workspace-write)( |$)' && fail "review asked for write access: $(exec_line)" || pass "review never asks for write access"

echo ""
echo "Results: $PASS passed, $FAIL failed"
DONE=1
[ "$FAIL" -eq 0 ]
