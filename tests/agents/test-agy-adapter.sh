#!/usr/bin/env bash
# tests/agents/test-agy-adapter.sh
# The Antigravity CLI (agy) adapter: health, implement and review against a fake agy that logs argv and cwd.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
ADAPTER="$REPO_ROOT/skills/external-tools/adapters/agy.sh"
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

# Fake agy. The adapter runs agy under `env -i HOME PATH`, so the fake reads its settings from
# files under $HOME/agy-fake (json, exit, write) and logs argv and cwd to $HOME/agy-log.
# Default reply: SUCCESS with usage.
FAKE="$TMP_BASE/fakebin"; mkdir -p "$FAKE"
cat > "$FAKE/agy" <<'FAKE_EOF'
#!/usr/bin/env bash
if [ "${1:-}" = "--version" ]; then echo "1.5.25"; exit 0; fi
C="$HOME/agy-fake"; L="$HOME/agy-log"; mkdir -p "$L"
printf '%s\n' "$*" >> "$L/argv"
pwd -P >> "$L/cwd"
if [ -s "$C/write" ]; then printf 'written by fake agy\n' > "$(cat "$C/write")"; fi
if [ -s "$C/json" ]; then
  cat "$C/json"
else
  printf '%s\n' '{"conversation_id":"c1","status":"SUCCESS","response":"DONE","num_turns":1,"usage":{"input_tokens":120,"output_tokens":7,"total_tokens":127}}'
fi
exit "$(cat "$C/exit" 2>/dev/null || echo 0)"
FAKE_EOF
chmod +x "$FAKE/agy"
# PATH without any real agy: the fake dir first, then system dirs only.
SYS_PATH="/usr/bin:/bin:/usr/sbin:/sbin"
[ -x /opt/homebrew/bin/jq ] && SYS_PATH="$SYS_PATH:/opt/homebrew/bin"
command -v jq >/dev/null 2>&1 && SYS_PATH="$SYS_PATH:$(dirname "$(command -v jq)")"

N=0
# new_proj: a git repo with one commit and a models.yaml giving coder an agy model
new_proj() {
  N=$((N + 1))
  P="$TMP_BASE/p$N"
  mkdir -p "$P/.metaswarm"
  git -C "$P" init -q
  printf '# models fixture\nroles:\n  coder:\n    claude: sonnet\n    agy: agy-coder-test\n  adversarial-reviewer:\n    claude: opus\n    agy: agy-adv-test\n' > "$P/.metaswarm/models.yaml"
  printf 'seed\n' > "$P/seed.txt"
  git -C "$P" add -A && git -C "$P" -c user.name=t -c user.email=t@t commit -qm seed
  printf 'do it\n' > "$TMP_BASE/prompt$N.md"
  PROMPT="$TMP_BASE/prompt$N.md"
  FAKE_HOME="$TMP_BASE/home$N"; mkdir -p "$FAKE_HOME/agy-fake"
  AGY_LOG="$FAKE_HOME/agy-log"
}
login() { mkdir -p "$FAKE_HOME/.gemini" && printf '{}' > "$FAKE_HOME/.gemini/oauth_creds.json"; }

# run_agy <path> <args...>: sets OUT, ERR, RC. Env: fake HOME, fake agy on PATH.
# AGY_FAKE_JSON / AGY_FAKE_EXIT / AGY_FAKE_WRITE (set before the call) become the fake's settings.
run_agy() {
  local path="$1"; shift
  printf '%s' "${AGY_FAKE_JSON:-}" > "$FAKE_HOME/agy-fake/json"
  printf '%s' "${AGY_FAKE_EXIT:-0}" > "$FAKE_HOME/agy-fake/exit"
  printf '%s' "${AGY_FAKE_WRITE:-}" > "$FAKE_HOME/agy-fake/write"
  RC=0
  (cd "$P" && env HOME="$FAKE_HOME" PATH="$path" CLAUDE_PLUGIN_ROOT="$REPO_ROOT" \
      bash "$ADAPTER" "$@" >"$TMP_BASE/out" 2>"$TMP_BASE/err") || RC=$?
  OUT="$(cat "$TMP_BASE/out")"
  ERR="$(cat "$TMP_BASE/err")"
}
field() { printf '%s' "$OUT" | jq -r "$1" 2>/dev/null; }
argv() { cat "$AGY_LOG/argv" 2>/dev/null; }
has_arg() { argv | grep -q -E -- "(^| )$1( |\$)"; }

echo "== agy adapter"
[ -f "$ADAPTER" ]; check "adapters/agy.sh exists" "$?"
bash -n "$ADAPTER" 2>/dev/null; check "agy.sh syntax" "$?"

echo "Test: health"
new_proj
run_agy "$SYS_PATH" health
[ "$RC" -eq 0 ] && [ "$(field .status)" = unavailable ] && [ "$(field .version)" = not_installed ]
check "agy missing: unavailable, not_installed" "$?"
run_agy "$FAKE:$SYS_PATH" health
[ "$(field .status)" = unavailable ] && [ "$(field .auth_valid)" = false ] && [ "$(field .version)" = "1.5.25" ]
check "agy installed but never signed in: unavailable, auth_valid false, version read" "$?"
login
run_agy "$FAKE:$SYS_PATH" health
[ "$(field .status)" = ready ] && [ "$(field .auth_valid)" = true ] && [ "$(field .tool)" = agy ]
check "agy signed in (~/.gemini/oauth_creds.json): ready" "$?"
[ "$(field .model)" = default ]; check "health without --role reports agy's own default" "$?"
run_agy "$FAKE:$SYS_PATH" health --role coder
[ "$(field .model)" = agy-coder-test ]; check "health --role coder reports roles.coder.agy from models.yaml" "$?"
[ "$(printf '%s' "$OUT" | jq -r 'keys|join(" ")')" = "auth_valid model status tool version" ]
check "health keeps the same JSON keys as the other adapters" "$?"
run_agy "$FAKE:$SYS_PATH" health --role bogus
[ "$RC" -ne 0 ] && printf '%s' "$ERR" | grep -q bogus; check "unknown --role exits non-zero and names the role" "$?"

echo "Test: implement"
new_proj; login
AGY_FAKE_WRITE="new-file.txt" run_agy "$FAKE:$SYS_PATH" implement --worktree "$P" --prompt-file "$PROMPT"
[ "$RC" -eq 0 ]; check "implement exits 0 on a SUCCESS reply" "$?"
[ "$(cat "$AGY_LOG/cwd")" = "$(cd "$P" && pwd -P)" ]; check "implement runs agy inside the worktree" "$?"
has_arg -p && has_arg "--output-format json" && has_arg --dangerously-skip-permissions && has_arg --disable-slash-commands
check "implement passes -p, --output-format json, --dangerously-skip-permissions, --disable-slash-commands" "$?"
has_arg --model && fail "implement passed --model with nothing configured: $(argv)" || pass "implement omits --model when no role model is configured"
[ "$(field .tool)" = agy ] && [ "$(field .command)" = implement ] && [ "$(field .exit_code)" = 0 ]
check "implement emits the standard result JSON" "$?"
[ "$(field .cost.input_tokens)" = 120 ] && [ "$(field .cost.output_tokens)" = 7 ]; check "implement reads token usage from agy's JSON" "$?"
git -C "$P" log -1 --name-only --format=%s | grep -q new-file.txt; check "implement commits agy's changes in the worktree" "$?"
printf '%s' "$(field .files_changed)" | grep -q new-file.txt; check "implement reports the changed file" "$?"

new_proj; login
run_agy "$FAKE:$SYS_PATH" implement --role coder --worktree "$P" --prompt-file "$PROMPT"
has_arg "--model agy-coder-test"; check "implement --role coder passes --model agy-coder-test" "$?"

new_proj; login
AGY_FAKE_JSON='{"conversation_id":"","status":"ERROR","response":"","error":"quota exhausted: rate limit"}' run_agy "$FAKE:$SYS_PATH" implement --worktree "$P" --prompt-file "$PROMPT"
[ "$RC" -ne 0 ]; check "implement fails when agy exits 0 with status ERROR" "$?"
[ "$(field .error_type)" = rate_limited ]; check "the error text in agy's JSON is classified (rate_limited)" "$?"

new_proj; login
AGY_FAKE_EXIT=1 AGY_FAKE_JSON='{"status":"ERROR","error":"invalid model selection"}' run_agy "$FAKE:$SYS_PATH" implement --worktree "$P" --prompt-file "$PROMPT"
[ "$RC" -ne 0 ] && [ "$(field .exit_code)" = 1 ]; check "implement fails on a non-zero agy exit" "$?"

new_proj; login
printf '/prime do something\n' > "$PROMPT"
run_agy "$FAKE:$SYS_PATH" implement --worktree "$P" --prompt-file "$PROMPT"
has_arg --disable-slash-commands; check "a prompt starting with / is sent with slash commands disabled" "$?"

echo "Test: review"
new_proj; login
printf 'changed\n' >> "$P/seed.txt"; git -C "$P" -c user.name=t -c user.email=t@t commit -qam change
printf 'spec\n' > "$TMP_BASE/spec.md"; printf 'rubric\n' > "$TMP_BASE/rubric.md"
before="$(git -C "$P" status --porcelain; git -C "$P" rev-parse HEAD)"
AGY_FAKE_WRITE="review-wrote-this.txt" run_agy "$FAKE:$SYS_PATH" review --role adversarial-reviewer --worktree "$P" --rubric-file "$TMP_BASE/rubric.md" --spec-file "$TMP_BASE/spec.md"
[ "$RC" -eq 0 ]; check "review exits 0 on a SUCCESS reply" "$?"
[ "$(cat "$AGY_LOG/cwd")" != "$(cd "$P" && pwd -P)" ]; check "review does not run agy inside the worktree" "$?"
[ "$before" = "$(git -C "$P" status --porcelain; git -C "$P" rev-parse HEAD)" ] && [ ! -e "$P/review-wrote-this.txt" ]
check "review leaves the worktree untouched even if agy writes in its cwd" "$?"
has_arg "--mode plan" && has_arg --sandbox && has_arg --disable-slash-commands
check "review passes --mode plan, --sandbox and --disable-slash-commands" "$?"
has_arg --dangerously-skip-permissions && fail "review auto-approves permissions: $(argv)" || pass "review never passes --dangerously-skip-permissions"
has_arg "--model agy-adv-test"; check "review --role adversarial-reviewer passes its agy model" "$?"
argv | grep -q "changed"; check "review prompt carries the diff" "$?"
[ "$(field .tool)" = agy ] && [ "$(field .command)" = review ] && printf '%s' "$(field .raw_log)" | grep -q SUCCESS
check "review emits the standard result JSON with agy's reply as raw_log" "$?"

echo "Test: models.yaml accepts an agy key"
new_proj
RC=0; got="$(cd "$P" && bash "$REPO_ROOT/bin/metaswarm-agents.sh" resolve coder agy 2>"$TMP_BASE/err")" || RC=$?
[ "$RC" -eq 0 ] && [ "$got" = agy-coder-test ]; check "metaswarm-agents.sh resolve coder agy -> agy-coder-test" "$?"
RC=0; (cd "$P" && bash "$REPO_ROOT/bin/metaswarm-agents.sh" resolve planner agy >/dev/null 2>&1) || RC=$?
[ "$RC" -eq 0 ]; check "a role without an agy key resolves without error" "$?"
printf 'escalation:\n  coder:\n    agy: x\n' > "$P/.metaswarm/models.yaml"
RC=0; (cd "$P" && bash "$REPO_ROOT/bin/metaswarm-agents.sh" resolve coder agy >/dev/null 2>&1) || RC=$?
[ "$RC" -ne 0 ]; check "agy under escalation is rejected like codex/gemini" "$?"

echo ""
echo "Results: $PASS passed, $FAIL failed"
DONE=1
[ "$FAIL" -eq 0 ]
