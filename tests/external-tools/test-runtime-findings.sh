#!/usr/bin/env bash
# tests/external-tools/test-runtime-findings.sh
# Validates the recorded agy/claude runtime findings and the probe fixtures (#137, T1):
# required keys and types, the tool-name network rule, that every fixture parses, carries
# its provenance (recorded or synthesized) and holds no email, key, token or home path.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FIX="$SCRIPT_DIR/fixtures"
FINDINGS="$FIX/agy/runtime-findings.json"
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

summary() {
  echo ""
  echo "Results: $PASS passed, $FAIL failed"
  DONE=1
  [ "$FAIL" -eq 0 ]
  exit $?
}

command -v jq >/dev/null 2>&1 || { fail "jq is required"; summary; }

echo "== findings file"
if [ -f "$FINDINGS" ] && jq -e 'type == "object"' "$FINDINGS" >/dev/null 2>&1; then
  pass "runtime-findings.json exists and is a JSON object"
else
  fail "runtime-findings.json missing or not a JSON object ($FINDINGS)"
  summary
fi

# jqcheck <label> <jq boolean expression>
jqcheck() {
  local rc=0
  jq -e "$2" "$FINDINGS" >/dev/null 2>&1 || rc=1
  check "$1" "$rc"
}

# Every key of the T1 interface, with its type.
jqcheck "agy_version is x.y.z" '.agy_version | type == "string" and test("^[0-9]+\\.[0-9]+\\.[0-9]+$")'
jqcheck "claude_version is x.y.z" '.claude_version | type == "string" and test("^[0-9]+\\.[0-9]+\\.[0-9]+$")'
jqcheck "recorded is YYYY-MM-DD" '.recorded | type == "string" and test("^[0-9]{4}-[0-9]{2}-[0-9]{2}$")'
jqcheck "plugin_json_skills_array is boolean" '.plugin_json_skills_array | type == "boolean"'
jqcheck "skills_fallback is string or null" 'has("skills_fallback") and (.skills_fallback | type == "string" or type == "null")'
jqcheck "agents_json_registers_dir is boolean" '.agents_json_registers_dir | type == "boolean"'
jqcheck "agents_fallback is string or null" 'has("agents_fallback") and (.agents_fallback | type == "string" or type == "null")'
jqcheck "isolation.mechanism is string or null, disables is an array" \
  '(.isolation | type == "object") and (.isolation | has("mechanism")) and (.isolation.mechanism | type == "string" or type == "null") and (.isolation.disables | type == "array")'
jqcheck "mcp_disable is string or null" 'has("mcp_disable") and (.mcp_disable | type == "string" or type == "null")'
jqcheck "adapter_env_reaches has boolean hooks and run_command" \
  '(.adapter_env_reaches.hooks | type == "boolean") and (.adapter_env_reaches.run_command | type == "boolean")'
jqcheck "hook_inputs key lists are non-empty string arrays" \
  '[.hook_inputs.sessionstart_keys, .hook_inputs.preinvocation_keys] | all(type == "array" and length > 0 and all(type == "string"))'
jqcheck "hook_inputs.subagent_marker and e_dedup_key are strings" \
  '(.hook_inputs.subagent_marker | type == "string") and (.hook_inputs.e_dedup_key | type == "string")'
jqcheck "hook_inputs.prompt_field names sessionstart and preinvocation" \
  '(.hook_inputs.prompt_field | type == "object") and (.hook_inputs.prompt_field | has("sessionstart") and has("preinvocation"))'
jqcheck "review_tool_control is allowlist, registry_command:<cmd> or none" \
  '.review_tool_control | type == "string" and test("^(allowlist|registry_command:.+|none)$")'
jqcheck "review_read_tools is a non-empty string array" '.review_read_tools | type == "array" and length > 0 and all(type == "string")'
jqcheck "local_only_notes is an object of strings" '.local_only_notes | type == "object" and ([.[]] | all(type == "string"))'
jqcheck "review_path_rules is boolean" '.review_path_rules | type == "boolean"'
jqcheck "readonly_agent_tools is a non-empty string array" '.readonly_agent_tools | type == "array" and length > 0 and all(type == "string")'
# agy 1.5.29: an agent without tools: gets a fixed default set (neither the parent's tools nor none).
jqcheck "omitted_tools_means is inherit, none or default_set" '.omitted_tools_means | . == "inherit" or . == "none" or . == "default_set"'
jqcheck "omitted_tools_default lists the default set when omitted_tools_means is default_set" \
  '(.omitted_tools_means != "default_set") or (.omitted_tools_default | type == "array" and length > 0 and all(type == "string"))'
jqcheck "review_agent_tools holds review_read_tools plus finish" \
  '(.review_agent_tools | type == "array") and (.review_read_tools - .review_agent_tools | length == 0) and (.review_agent_tools | index("finish") != null)'
jqcheck "writer_agent_tools is a string array with a write tool and run_command, no search_web or browser/network tool" \
  '.writer_agent_tools | type == "array" and all(type == "string") and index("run_command") != null
   and (map(select(. == "write_to_file" or . == "replace_file_content")) | length > 0)
   and (map(select(test("search_web|browser|url|fetch|http|mcp"; "i"))) | length == 0)'
jqcheck "writer_agent_tools holds no alias (write_file, edit_file, view_file) that agy rejects as a name conflict" \
  '.writer_agent_tools | (index("write_file") == null) and (index("edit_file") == null) and (index("view_file") == null)'
jqcheck "writer_agent_tools_notes is a string naming the agy version probed" \
  '.agy_version as $v | .writer_agent_tools_notes | type == "string" and contains($v)'
jqcheck "e_dedup_user_inputs is a jq string" '.hook_inputs.e_dedup_user_inputs | type == "string" and length > 0'
jqcheck "allow_wildcard_syntax is a string" '.allow_wildcard_syntax | type == "string" and length > 0'
jqcheck "agy_allow_blocks_chaining is boolean" '.agy_allow_blocks_chaining | type == "boolean"'
jqcheck "claude_bash_pattern_blocks_chaining is boolean" '.claude_bash_pattern_blocks_chaining | type == "boolean"'
jqcheck "claude_outside_read_blocked is boolean" '.claude_outside_read_blocked | type == "boolean"'
jqcheck "claude_verdict_path is a jq path" '.claude_verdict_path | type == "string" and startswith(".")'
jqcheck "prompt_transport is stdin_stream_json or argv" '.prompt_transport | . == "stdin_stream_json" or . == "argv"'
jqcheck "stdin_message_template is a string" '.stdin_message_template | type == "string" and length > 0'
jqcheck "print_timeout_format is a string naming <n>" '.print_timeout_format | type == "string" and contains("<n>")'
jqcheck "stdin_invocation is a string array starting with -p" '.stdin_invocation | type == "array" and length > 0 and all(type == "string") and .[0] == "-p"'
jqcheck "argv_threshold_bytes is a number >= 0" '.argv_threshold_bytes | type == "number" and . >= 0'
jqcheck "env_i_same_login has boolean agy and claude" \
  '(.env_i_same_login.agy | type == "boolean") and (.env_i_same_login.claude | type == "boolean")'
jqcheck "agy_command_timeout_seconds is a number >= 0" '.agy_command_timeout_seconds | type == "number" and . >= 0'
jqcheck "host_signals.codex and .gemini are string arrays or null" \
  '(.host_signals | has("codex") and has("gemini")) and ([.host_signals.codex, .host_signals.gemini] | all(type == "null" or (type == "array" and all(type == "string"))))'
jqcheck "codex_sandbox_network is a string" '.codex_sandbox_network | type == "string" and length > 0'
jqcheck "other_loaders_ignore_root_json has boolean codex, cursor, opencode, claude, gemini" \
  '.other_loaders_ignore_root_json as $o | ["codex","cursor","opencode","claude","gemini"] | all(. as $k | $o[$k] | type == "boolean")'
jqcheck "fixture_provenance is an object of recorded|synthesized" \
  '.fixture_provenance | type == "object" and ([.[]] | all(. == "recorded" or . == "synthesized"))'

echo "== tool-name network rule"
# No pinned name may look like a network, browser, MCP (or, for review, shell) tool unless
# WU1 recorded a note showing it is local-only. review_read_tools never holds a shell tool.
NET_RE='url|fetch|web|search_web|browser|http|mcp'
BAD="$(jq -r --arg re "$NET_RE" '.local_only_notes as $n
  | (.review_read_tools + .readonly_agent_tools + .writer_agent_tools)[] | select(test($re; "i") and ($n[.] == null))' "$FINDINGS")"
[ -z "$BAD" ] && pass "no unnoted network-like name in review_read_tools or readonly_agent_tools" \
  || fail "network-like tool names without a local_only_notes entry: $BAD"
BAD="$(jq -r '.review_read_tools[] | select(test("command|shell"; "i"))' "$FINDINGS")"
[ -z "$BAD" ] && pass "review_read_tools holds no command or shell tool" || fail "review_read_tools holds: $BAD"

echo "== jq expressions recorded in the findings"
TMPL="$(jq -r .stdin_message_template "$FINDINGS")"
LINE_RC=0
MSG="$(jq -nc --arg prompt $'two\nlines "quoted"' "$TMPL" 2>/dev/null)" || LINE_RC=1
[ "$LINE_RC" = 0 ] && [ "$(printf '%s\n' "$MSG" | wc -l | tr -d ' ')" = 1 ] && printf '%s' "$MSG" | jq -e . >/dev/null 2>&1
check "stdin_message_template builds one NDJSON line from \$prompt" "$?"
printf '%s' "$MSG" | grep -q 'two\\nlines \\"quoted\\"'
check "stdin_message_template keeps the prompt text intact" "$?"

MARK="$(jq -r .hook_inputs.subagent_marker "$FINDINGS")"
DEDUP="$(jq -r .hook_inputs.e_dedup_key "$FINDINGS")"
for f in hook-sessionstart hook-preinvocation hook-preinvocation-wake; do
  [ "$(jq -r "$MARK" "$FIX/agy/$f.json" 2>/dev/null)" = false ]
  check "subagent_marker is false on $f.json" "$?"
done
for f in hook-sessionstart-subagent hook-preinvocation-subagent; do
  [ "$(jq -r "$MARK" "$FIX/agy/$f.json" 2>/dev/null)" = true ]
  check "subagent_marker is true on $f.json" "$?"
done
# The key takes $user_inputs, the USER_INPUT count of .transcriptPath (e_dedup_user_inputs, jq -s):
# the same for a turn start and its wake after subagents, one more on the next user turn.
UCX="$(jq -r .hook_inputs.e_dedup_user_inputs "$FINDINGS")"
TR="$TMP_BASE/transcript.jsonl"
printf '%s\n' '{"type":"USER_INPUT"}' '{"type":"PLANNER_RESPONSE"}' '{"type":"SYSTEM_MESSAGE"}' > "$TR"
[ "$(jq -s "$UCX" "$TR" 2>/dev/null)" = 1 ]
check "e_dedup_user_inputs counts USER_INPUT steps, not system messages" "$?"
K1="$(jq -c --argjson user_inputs 1 "$DEDUP" "$FIX/agy/hook-preinvocation.json" 2>/dev/null)"
K2="$(jq -c --argjson user_inputs 1 "$DEDUP" "$FIX/agy/hook-preinvocation-wake.json" 2>/dev/null)"
K3="$(jq -c --argjson user_inputs 2 "$DEDUP" "$FIX/agy/hook-preinvocation.json" 2>/dev/null)"
[ -n "$K1" ] && [ "$K1" != null ] && [ "$K1" = "$K2" ]
check "e_dedup_key is non-null and equal for the turn start and the wake after subagents" "$?"
[ -n "$K3" ] && [ "$K3" != "$K1" ]
check "e_dedup_key differs on the next user turn" "$?"

echo "== fixtures exist"
AGY_FIX="success.json denied.json model-error.json model-error.exit auth-error.json auth-error.exit print-timeout.stderr print-timeout.exit
flag-misuse.stderr flag-misuse.exit empty-response.json usage-ok.json usage-signed-out.json models.txt
stream-success.jsonl review-success.json hook-sessionstart.json hook-sessionstart-subagent.json
hook-preinvocation.json hook-preinvocation-subagent.json hook-preinvocation-wake.json"
CLAUDE_FIX="success.json review-success.json denied.json auth-status-in.json auth-status-out.json"
for f in $AGY_FIX; do [ -f "$FIX/agy/$f" ]; check "agy/$f exists" "$?"; done
for f in $CLAUDE_FIX; do [ -f "$FIX/claude/$f" ]; check "claude/$f exists" "$?"; done
ls "$FIX/claude"/error-*.json >/dev/null 2>&1
check "claude has at least one error-<error_type>.json" "$?"
[ "$(tr -d '[:space:]' < "$FIX/agy/print-timeout.exit" 2>/dev/null)" = 3 ]
check "agy/print-timeout.exit is 3" "$?"
[ "$(tr -d '[:space:]' < "$FIX/agy/flag-misuse.exit" 2>/dev/null)" = 2 ]
check "agy/flag-misuse.exit is 2" "$?"
# The real agy exits 1 with the ERROR envelope on stdout for an auth failure and an unknown model.
for f in auth-error model-error; do
  [ "$(tr -d '[:space:]' < "$FIX/agy/$f.exit" 2>/dev/null)" = 1 ]
  check "agy/$f.exit is 1" "$?"
done
jq -e '.structured_output | type == "object"' "$FIX/agy/review-success.json" >/dev/null 2>&1
check "agy/review-success.json carries structured_output" "$?"
CVP="$(jq -r .claude_verdict_path "$FINDINGS")"
jq -e "$CVP | type == \"object\"" "$FIX/claude/review-success.json" >/dev/null 2>&1
check "claude/review-success.json has an object at claude_verdict_path" "$?"
jq -e 'type == "object" and has("is_error")' "$FIX/claude/success.json" >/dev/null 2>&1
check "claude/success.json is a result envelope with is_error" "$?"

echo "== fixtures parse, carry provenance and hold no secrets"
# The recording user's home, plus any literal macOS/Linux home path.
HOME_RE='(/Users|/home)/[A-Za-z0-9._-]+'
EMAIL_RE='[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[a-z]{2,}'
SECRET_RE='sk-ant-|AIza[0-9A-Za-z_-]{20,}|ya29\.|gh[pousr]_[A-Za-z0-9]{20,}|"(access|refresh|id)_?[Tt]oken" *: *"[^"<]{8,}'
ALL_FILES="$(cd "$FIX" && find agy claude -type f | LC_ALL=C sort)"
for rel in $ALL_FILES; do
  path="$FIX/$rel"
  case "$rel" in
    *.json) jq -e . "$path" >/dev/null 2>&1; check "$rel parses" "$?" ;;
    *.jsonl)
      bad=0
      while IFS= read -r l || [ -n "$l" ]; do
        [ -z "$l" ] && continue
        printf '%s' "$l" | jq -e . >/dev/null 2>&1 || bad=1
      done < "$path"
      check "$rel parses line by line" "$bad" ;;
  esac
  hits="$(grep -oE "$EMAIL_RE" "$path" | grep -v '^noreply@' || true)"
  [ -z "$hits" ]; check "$rel holds no email" "$?"
  ! grep -qE "$SECRET_RE" "$path"; check "$rel holds no key or token" "$?"
  rc=0
  grep -qE "$HOME_RE" "$path" && rc=1
  if [ -n "${HOME:-}" ] && [ "$HOME" != / ] && grep -qF "$HOME" "$path"; then rc=1; fi
  check "$rel holds no path under a real home" "$rc"
  [ "$rel" = agy/runtime-findings.json ] && continue
  case "$rel" in *.exit) continue ;; esac
  prov="$(jq -r --arg k "$rel" '.fixture_provenance[$k] // "missing"' "$FINDINGS")"
  [ "$prov" = recorded ] || [ "$prov" = synthesized ]
  check "$rel has a provenance entry ($prov)" "$?"
  case "$rel" in
    *.json)
      if [ "$prov" = synthesized ]; then
        jq -e '._synthesized == true' "$path" >/dev/null 2>&1; check "$rel (synthesized) carries _synthesized: true" "$?"
      else
        jq -e 'has("_synthesized") | not' "$path" >/dev/null 2>&1; check "$rel (recorded) carries no _synthesized" "$?"
      fi ;;
    *.jsonl)
      if [ "$prov" = synthesized ]; then
        head -1 "$path" | jq -e '._synthesized == true' >/dev/null 2>&1; check "$rel (synthesized) first line carries _synthesized: true" "$?"
      fi ;;
  esac
done
# Every provenance entry names a file that exists.
MISSING="$(jq -r '.fixture_provenance | keys[]' "$FINDINGS" | while IFS= read -r k; do [ -f "$FIX/$k" ] || echo "$k"; done)"
[ -z "$MISSING" ]; check "every fixture_provenance entry names an existing file${MISSING:+: missing $MISSING}" "$?"

echo "== helpers.sh"
HELPERS="$SCRIPT_DIR/helpers.sh"
if [ -f "$HELPERS" ]; then
  OUT="$(
    export ANTIGRAVITY_AGENT=x ANTIGRAVITY_CONVERSATION_ID=y CLAUDECODE=1 CLAUDE_CODE_ENTRYPOINT=cli \
      CODEX_THREAD_ID=t CODEX_CI=1 METASWARM_HOST=codex METASWARM_ADAPTER_RUN=1 REAL_HOME="$HOME" \
      ANTHROPIC_BASE_URL=https://example.invalid ANTHROPIC_MODEL=m REAL_TMP="${TMPDIR:-/tmp}"
    # shellcheck source=/dev/null
    . "$HELPERS"
    ms_neutral_env
    leaked="$(env | grep -E '^(ANTIGRAVITY_|ANTHROPIC_|CLAUDECODE=|CLAUDE_CODE_|CODEX_|METASWARM_HOST=|METASWARM_ADAPTER_RUN=)' | cut -d= -f1 | tr '\n' ' ')"
    echo "leaked=$leaked"
    for v in HOME XDG_CONFIG_HOME XDG_STATE_HOME; do
      d="$(eval "printf '%s' \"\$$v\"")"
      if [ -d "$d" ] && [ "$d" != "$REAL_HOME" ]; then echo "$v=ok"; else echo "$v=bad"; fi
    done
    ms_mktemp_in_tmpdir
    if [ -d "${TMPDIR:-}" ] && [ "$TMPDIR" != "$REAL_TMP" ] && [ "${TMPDIR#"$MS_NEUTRAL_ROOT"/}" != "$TMPDIR" ]; then echo "TMPDIR=ok"; else echo "TMPDIR=bad"; fi
    t="$(mktemp -t "xt-probe-XXXXXX")"; if [ "${t#"$MS_NEUTRAL_ROOT"/}" != "$t" ]; then echo "mktemp=ok"; else echo "mktemp=bad"; fi; rm -f "$t"
    f="$(mktemp)"; chmod 640 "$f"; echo "mode=$(file_mode "$f")"; rm -f "$f"
    echo "findings=$(findings .agy_version)"
    r="$(new_repo)"; echo "repo_commits=$(git -C "$r" rev-list --count HEAD 2>/dev/null)"
    rm -rf "${r:?}" "${MS_NEUTRAL_ROOT:?}"
  )"
  printf '%s\n' "$OUT" | grep -qx 'leaked='; check "ms_neutral_env unsets host and adapter variables" "$?"
  for v in HOME XDG_CONFIG_HOME XDG_STATE_HOME; do
    printf '%s\n' "$OUT" | grep -qx "$v=ok"; check "ms_neutral_env points $v at a fresh temp dir" "$?"
  done
  printf '%s\n' "$OUT" | grep -qx 'TMPDIR=ok' && printf '%s\n' "$OUT" | grep -qx 'mktemp=ok'
  check "ms_neutral_env gives the suite its own temp dir, and ms_mktemp_in_tmpdir makes mktemp -t use it" "$?"
  printf '%s\n' "$OUT" | grep -qx 'mode=640'; check "file_mode prints the octal mode" "$?"
  printf '%s\n' "$OUT" | grep -qx "findings=$(jq -r .agy_version "$FINDINGS")"; check "findings <jq-path> reads the findings file" "$?"
  printf '%s\n' "$OUT" | grep -qx 'repo_commits=1'; check "new_repo makes a git repo with one commit" "$?"
  # Fake binaries replay fixtures and log argv/env/stdin.
  FD="$TMP_BASE/fakebin"; LOGD="$TMP_BASE/fakelog"; mkdir -p "$FD" "$LOGD"
  (
    . "$HELPERS"
    make_fake_agy "$FD"; make_fake_claude "$FD"
  )
  [ -x "$FD/agy" ] && [ -x "$FD/claude" ]; check "make_fake_agy and make_fake_claude create executables" "$?"
  RC=0; O="$(FAKE_LOG="$LOGD" FAKE_AGY_CASE=success PATH="$FD:$PATH" agy -p hi --output-format json)" || RC=$?
  [ "$RC" = 0 ] && [ "$O" = "$(cat "$FIX/agy/success.json")" ]; check "fake agy replays success.json with exit 0" "$?"
  grep -q -- '--output-format' "$LOGD/agy.argv" 2>/dev/null; check "fake agy logs argv" "$?"
  [ -s "$LOGD/agy.env" ]; check "fake agy logs env" "$?"
  RC=0; FAKE_LOG="$LOGD" FAKE_AGY_CASE=print-timeout PATH="$FD:$PATH" agy -p hi >/dev/null 2>&1 || RC=$?
  [ "$RC" = 3 ]; check "fake agy replays print-timeout with exit 3" "$?"
  RC=0; FAKE_LOG="$LOGD" FAKE_AGY_CASE=success PATH="$FD:$PATH" agy -p hi --print-timeout 30 >/dev/null 2>&1 || RC=$?
  [ "$RC" = 2 ]; check "fake agy exits 2 on a unitless --print-timeout" "$?"
  RC=0; printf 'not json\n' | FAKE_LOG="$LOGD" FAKE_AGY_CASE=success PATH="$FD:$PATH" agy -p --input-format stream-json --output-format stream-json >/dev/null 2>&1 || RC=$?
  [ "$RC" = 1 ]; check "fake agy exits 1 when stream-json stdin is not JSON (as the real agy does)" "$?"
  RC=0; FAKE_LOG="$LOGD" FAKE_AGY_CASE=success PATH="$FD:$PATH" agy -p hi --print-timeout=30 >/dev/null 2>&1 || RC=$?
  [ "$RC" = 2 ]; check "fake agy exits 2 on a unitless --print-timeout=<n> too" "$?"
  RC=0; FAKE_LOG="$LOGD" FAKE_AGY_CASE=success PATH="$FD:$PATH" agy -p hi --print-timeout=30s >/dev/null 2>&1 || RC=$?
  [ "$RC" = 0 ]; check "fake agy accepts --print-timeout=<n>s" "$?"
  RC=0; FAKE_LOG="$LOGD" FAKE_AGY_CASE=auth-error PATH="$FD:$PATH" agy -p hi >/dev/null 2>&1 || RC=$?
  [ "$RC" = 1 ]; check "fake agy replays auth-error with exit 1" "$?"
  # Adapters run agy under env -i, so a suite sets the fake's variables in agy.conf beside it.
  LOGC="$TMP_BASE/fakelog-conf"
  printf 'FAKE_LOG=%q\nFAKE_AGY_VERSION=7.7.7\n' "$LOGC" > "$FD/agy.conf"
  [ "$(env -i PATH="$FD:/usr/bin:/bin" agy --version)" = 7.7.7 ] && [ -s "$LOGC/agy.argv" ]
  check "fake agy reads agy.conf beside it under env -i" "$?"
  printf 'FAKE_LOG=%q\nFAKE_AGY_MODELS=fail\n' "$LOGC" > "$FD/agy.conf"
  RC=0; O="$(PATH="$FD:$PATH" agy models 2>/dev/null)" || RC=$?
  [ "$RC" = 1 ] && [ -z "$O" ]; check "FAKE_AGY_MODELS=fail makes agy models exit 1 with no output" "$?"
  printf 'only-model\tOnly\n' > "$TMP_BASE/models-alt.txt"
  printf 'FAKE_LOG=%q\nFAKE_AGY_MODELS=%q\n' "$LOGC" "$TMP_BASE/models-alt.txt" > "$FD/agy.conf"
  [ "$(PATH="$FD:$PATH" agy models | cut -f1)" = only-model ]; check "FAKE_AGY_MODELS=<file> replays that model list" "$?"
  R4="$TMP_BASE/runrepo"; mkdir -p "$R4"
  printf 'printf ran > ran.txt\n' > "$TMP_BASE/run.sh"
  printf 'FAKE_LOG=%q\nFAKE_AGY_RUN=%q\n' "$LOGC" "$TMP_BASE/run.sh" > "$FD/agy.conf"
  (cd "$R4" && PATH="$FD:$PATH" agy -p hi >/dev/null)
  [ "$(cat "$R4/ran.txt" 2>/dev/null)" = ran ] && [ "$(tail -1 "$LOGC/agy.cwd")" = "$(cd "$R4" && pwd -P)" ]
  check "FAKE_AGY_RUN runs a script in cwd and the fake logs its cwd" "$?"
  printf '{"x":1}\n' > "$TMP_BASE/replay.json"
  printf 'FAKE_LOG=%q\nFAKE_AGY_REPLAY_FILE=%q\nFAKE_AGY_EXIT=7\n' "$LOGC" "$TMP_BASE/replay.json" > "$FD/agy.conf"
  RC=0; O="$(PATH="$FD:$PATH" agy -p hi)" || RC=$?
  [ "$RC" = 7 ] && [ "$O" = '{"x":1}' ]; check "FAKE_AGY_REPLAY_FILE and FAKE_AGY_EXIT replay any file and exit code" "$?"
  AGD="$TMP_BASE/agentdir"; mkdir -p "$AGD/.agents/agents"; printf 'tools: [read_file]\n' > "$AGD/.agents/agents/rev.md"
  printf 'FAKE_LOG=%q\n' "$LOGC" > "$FD/agy.conf"
  RC=0; PATH="$FD:$PATH" agy -p hi --agent rev --add-dir "$AGD" >/dev/null 2>&1 || RC=$?
  [ "$RC" = 0 ] && [ "$(cat "$LOGC/agy.agent.md")" = 'tools: [read_file]' ]; check "fake agy copies the --agent file from --add-dir into its log" "$?"
  RC=0; PATH="$FD:$PATH" agy -p hi --agent nosuch --add-dir "$AGD" >/dev/null 2>&1 || RC=$?
  [ "$RC" = 1 ]; check "fake agy exits 1 on an unknown --agent (as the real agy does in -p)" "$?"
  rm -f "$FD/agy.conf"
  RC=0; printf '{"a":1}\n' | FAKE_LOG="$LOGD" FAKE_AGY_CASE=stream-success PATH="$FD:$PATH" agy -p --input-format stream-json --output-format stream-json >/dev/null 2>&1 || RC=$?
  [ "$RC" = 0 ] && grep -q '"a":1' "$LOGD/agy.stdin"; check "fake agy accepts JSON stdin and logs it" "$?"
  [ "$(FAKE_LOG="$LOGD" FAKE_AGY_VERSION=9.9.9 PATH="$FD:$PATH" agy --version)" = 9.9.9 ]; check "fake agy --version prints FAKE_AGY_VERSION" "$?"
  [ "$(FAKE_LOG="$LOGD" PATH="$FD:$PATH" agy usage --json)" = "$(cat "$FIX/agy/usage-ok.json")" ]; check "fake agy usage --json replays usage-ok.json" "$?"
  [ "$(FAKE_LOG="$LOGD" PATH="$FD:$PATH" agy models)" = "$(cat "$FIX/agy/models.txt")" ]; check "fake agy models replays models.txt" "$?"
  R2="$TMP_BASE/touchrepo"; mkdir -p "$R2"; git -C "$R2" init -q
  (cd "$R2" && FAKE_LOG="$LOGD" FAKE_AGY_CASE=success FAKE_AGY_TOUCH=made.txt PATH="$FD:$PATH" agy -p hi >/dev/null)
  [ -f "$R2/made.txt" ]; check "FAKE_AGY_TOUCH writes a file in cwd" "$?"
  R3="$TMP_BASE/commitrepo"; mkdir -p "$R3"; git -C "$R3" init -q
  (cd "$R3" && FAKE_LOG="$LOGD" FAKE_AGY_CASE=success FAKE_AGY_COMMIT=agent.txt PATH="$FD:$PATH" agy -p hi >/dev/null)
  [ "$(git -C "$R3" log --format=%s -1 -- agent.txt 2>/dev/null)" != "" ]; check "FAKE_AGY_COMMIT commits a file in cwd" "$?"
  RC=0; O="$(printf 'prompt' | FAKE_LOG="$LOGD" FAKE_CLAUDE_CASE=success PATH="$FD:$PATH" claude -p --output-format json)" || RC=$?
  [ "$RC" = 0 ] && [ "$O" = "$(cat "$FIX/claude/success.json")" ] && grep -q prompt "$LOGD/claude.stdin"
  check "fake claude replays success.json and logs stdin" "$?"
  [ "$(FAKE_LOG="$LOGD" FAKE_CLAUDE_VERSION=2.9.0 PATH="$FD:$PATH" claude --version)" = "2.9.0 (Claude Code)" ]; check "fake claude --version prints FAKE_CLAUDE_VERSION in the real format" "$?"
  RC=0; FAKE_LOG="$LOGD" FAKE_CLAUDE_CASE=error-auth_expired PATH="$FD:$PATH" claude -p --output-format json </dev/null >/dev/null 2>&1 || RC=$?
  [ "$RC" = 1 ]; check "fake claude exits 1 on an is_error envelope" "$?"
  RC=0; FAKE_LOG="$LOGD" FAKE_AGY_USAGE=signed-out PATH="$FD:$PATH" agy usage --json >/dev/null 2>&1 || RC=$?
  [ "$RC" = 1 ]; check "fake agy usage exits 1 when signed out" "$?"
  [ "$(FAKE_LOG="$LOGD" PATH="$FD:$PATH" claude auth status)" = "$(cat "$FIX/claude/auth-status-in.json")" ]; check "fake claude auth status replays auth-status-in.json" "$?"
else
  fail "helpers.sh missing ($HELPERS)"
fi

summary
