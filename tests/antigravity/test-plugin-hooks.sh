#!/usr/bin/env bash
# tests/antigravity/test-plugin-hooks.sh
# The agy SessionStart hook and the de-duplicated "E" PreInvocation hook (issue #137, T11).
# Inputs are the hook payloads recorded in T1 (tests/external-tools/fixtures/agy/hook-*.json), fed on stdin.
# Synthesized (not recorded): the transcript files, written below, because the recorded transcriptPath points
# into a real agy HOME. Their shape follows runtime-findings.json hook_inputs.e_dedup_user_inputs.

set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
FIX="$ROOT/tests/external-tools/fixtures/agy"
PASS=0
FAIL=0
TMP="$(mktemp -d)"
DONE=0
trap 'rm -rf "${TMP:?}"; [ "$DONE" = 1 ] || { echo "ABORTED before summary" >&2; exit 1; }' EXIT

check() { if [ "$2" -eq 0 ]; then PASS=$((PASS + 1)); echo "  PASS: $1"; else FAIL=$((FAIL + 1)); echo "  FAIL: $1"; fi; }

# The adapter-run marker comes from the adapter helpers; the hooks must carry the same string.
MARKER="$(sed -n "s/^ADAPTER_PROMPT_MARKER='\(.*\)'\$/\1/p" "$ROOT/skills/external-tools/adapters/_common.sh")"

HOMEDIR="$TMP/home"; mkdir -p "$HOMEDIR"
PROJ="$TMP/proj"; mkdir -p "$PROJ/.metaswarm"; echo '{}' > "$PROJ/.metaswarm/project-profile.json"
NEWPROJ="$TMP/newproj"; mkdir -p "$NEWPROJ"
PD="$TMP/pd"

# Run a hook with a clean host environment; VAR=val args after "--" are added. Stdin comes from the caller.
run_hook() { # <workdir> <script> <hook args...> -- [VAR=val ...]
  local wd="$1" script="$2"; shift 2
  local args=()
  while [ $# -gt 0 ] && [ "$1" != "--" ]; do args+=("$1"); shift; done
  [ $# -gt 0 ] && shift
  (cd "$wd" && env -u METASWARM_ADAPTER_RUN -u METASWARM_PLATFORM -u CLAUDE_PLUGIN_ROOT -u PLUGIN_ROOT \
      -u PLUGIN_DATA -u extensionPath -u CODEX_HOME HOME="$HOMEDIR" "$@" \
      bash "$ROOT/hooks/$script" ${args[@]+"${args[@]}"} 2>/dev/null)
}

ss_input() { jq -c --arg c "$1" '.cwd=$c' "$FIX/hook-sessionstart.json"; }
text_of() { jq -r '.injectSteps[0].systemMessage.systemMessage' <<<"$1"; }

echo "Antigravity plugin hooks"

# --- hooks.json ------------------------------------------------------------------------------
want='{"metaswarm":{"SessionStart":[{"type":"command","command":"./hooks/session-start.sh --antigravity","timeout":30}],"PreInvocation":[{"type":"command","command":"./hooks/explain-waiting.sh --antigravity","timeout":10}]}}'
[ "$(jq -cS . "$ROOT/hooks.json" 2>/dev/null)" = "$(jq -cS . <<<"$want")" ]
check 'root hooks.json is exactly the specified content' $?
jq -e '.hooks.SessionStart' "$ROOT/hooks/hooks.json" >/dev/null 2>&1
check 'hooks/hooks.json (Claude) is left in place' $?

# --- session-start.sh --antigravity ----------------------------------------------------------
OUT="$(ss_input "$PROJ" | run_hook "$ROOT" session-start.sh --antigravity -- PLUGIN_ROOT="$ROOT" PLUGIN_DATA="$PD")"
jq -e 'keys==["injectSteps"] and (.injectSteps|type=="array")' <<<"$OUT" >/dev/null 2>&1
check 'session-start.sh --antigravity output parses as {"injectSteps":[...]} with no other keys' $?

jq -e '.injectSteps | length > 0 and all(.[]; keys==["systemMessage"] and (.systemMessage|keys)==["systemMessage"] and (.systemMessage.systemMessage|type=="string"))' <<<"$OUT" >/dev/null 2>&1
check 'each injectSteps item has only systemMessage.systemMessage' $?

! grep -q hookSpecificOutput <<<"$OUT"
check 'no hookSpecificOutput on the antigravity path' $?

T="$(text_of "$OUT")"
! grep -q "hasn't been set up" <<<"$T" && grep -q 'WAITING-ON' <<<"$T"
check 'cwd differs from the project; the stdin .cwd project profile is found, and the WAITING-ON line is present' $?

# The hook knows where it runs from: it names that copy as the plugin root, even when another host's root
# leaks into the environment agy inherits (T17).
OUT="$(ss_input "$PROJ" | run_hook "$ROOT" session-start.sh --antigravity -- PLUGIN_ROOT=/leaked/codex CLAUDE_PLUGIN_ROOT=/leaked/claude PLUGIN_DATA="$PD")"
T="$(text_of "$OUT")"
grep -qF "metaswarm plugin directory: $ROOT" <<<"$T" && ! grep -q '/leaked/' <<<"$T" && grep -qF '"$PLUGIN_ROOT/bin/' <<<"$T"
check 'the agy context names the plugin directory the hook runs from, not a leaked PLUGIN_ROOT or CLAUDE_PLUGIN_ROOT' $?
OUT="$(echo '{}' | run_hook "$PROJ" session-start.sh -- CLAUDE_PLUGIN_ROOT="$ROOT")"
! grep -qF 'metaswarm plugin directory:' <<<"$OUT"
check 'the Claude Code context does not carry the agy plugin-directory line' $?

OUT="$(ss_input "$NEWPROJ" | run_hook "$ROOT" session-start.sh --antigravity -- PLUGIN_ROOT="$ROOT" PLUGIN_DATA="$PD")"
T="$(text_of "$OUT")"
grep -q "hasn't been set up" <<<"$T" && grep -q '`/setup`' <<<"$T" && grep -q '`/start-task`' <<<"$T"
check 'a project without a profile gets the /setup and /start-task commands' $?

OUT="$(ss_input "$NEWPROJ" | run_hook "$ROOT" session-start.sh -- METASWARM_PLATFORM=antigravity PLUGIN_ROOT="$ROOT")"
jq -e 'keys==["injectSteps"]' <<<"$OUT" >/dev/null 2>&1
check 'METASWARM_PLATFORM=antigravity behaves like the flag' $?

: > "$TMP/a-file"
for bad in "" "relative/dir" "$TMP/does-not-exist" "$TMP/a-file"; do
  OUT="$(jq -c --arg c "$bad" '.cwd=$c' "$FIX/hook-sessionstart.json" | run_hook "$ROOT" session-start.sh --antigravity -- PLUGIN_ROOT="$ROOT")"
  [ "$OUT" = "{}" ]
  check "cwd '${bad##*/}' (empty, relative, missing or not a directory) -> {}" $?
done
OUT="$(jq -c 'del(.cwd)' "$FIX/hook-sessionstart.json" | run_hook "$ROOT" session-start.sh --antigravity -- PLUGIN_ROOT="$ROOT")"
[ "$OUT" = "{}" ]
check 'cwd field missing -> {}' $?

OUT="$(jq -c --arg c "$PROJ" '.cwd=$c' "$FIX/hook-sessionstart-subagent.json" | run_hook "$ROOT" session-start.sh --antigravity -- PLUGIN_ROOT="$ROOT")"
[ "$OUT" = "{}" ]
check 'subagent fixture (conversationId != rootConversationId) -> {}' $?

OUT="$(ss_input "$PROJ" | run_hook "$ROOT" session-start.sh --antigravity -- PLUGIN_ROOT="$ROOT" METASWARM_ADAPTER_RUN=1)"
[ "$OUT" = "{}" ]
check 'METASWARM_ADAPTER_RUN=1 -> {}' $?

OUT="$(jq -c --arg c "$PROJ" --arg m "$MARKER" '.cwd=$c | .lastUserInput=($m + "\nreview this")' "$FIX/hook-sessionstart.json" \
  | run_hook "$ROOT" session-start.sh --antigravity -- PLUGIN_ROOT="$ROOT")"
[ -n "$MARKER" ] && [ "$OUT" = "{}" ]
check 'a prompt starting with the adapter marker, variable unset -> {}' $?

# Pin: hooks carry the same marker string as the adapter helper.
[ -n "$MARKER" ] && grep -qF "$MARKER" "$ROOT/hooks/session-start.sh" && grep -qF "$MARKER" "$ROOT/hooks/explain-waiting.sh"
check 'both hooks carry the adapter marker string from _common.sh' $?

# Regression: PLUGIN_ROOT set without the flag still behaves as Codex.
OUT="$(run_hook "$NEWPROJ" session-start.sh -- PLUGIN_ROOT="$ROOT" </dev/null)"
jq -e 'has("hookSpecificOutput") and (.hookSpecificOutput.additionalContext|contains("$setup"))' <<<"$OUT" >/dev/null 2>&1
check 'PLUGIN_ROOT set without the flag still behaves as Codex ($setup, hookSpecificOutput)' $?

# Adapter-run suppression on the other hosts: empty-context JSON.
EMPTY='{"hookSpecificOutput":{"hookEventName":"SessionStart","additionalContext":""}}'
OUT="$(run_hook "$NEWPROJ" session-start.sh -- CLAUDE_PLUGIN_ROOT="$ROOT" METASWARM_ADAPTER_RUN=1 </dev/null)"
[ "$(jq -c . <<<"$OUT" 2>/dev/null)" = "$EMPTY" ]
check 'Claude path under METASWARM_ADAPTER_RUN=1 prints the empty-context JSON' $?
OUT="$(run_hook "$NEWPROJ" session-start.sh -- PLUGIN_ROOT="$ROOT" METASWARM_ADAPTER_RUN=1 </dev/null)"
[ "$(jq -c . <<<"$OUT" 2>/dev/null)" = "$EMPTY" ]
check 'Codex path under METASWARM_ADAPTER_RUN=1 prints the empty-context JSON' $?

# --- explain-waiting.sh --antigravity --------------------------------------------------------
mk_transcript() { # <path> <user-input-count>
  : > "$1"; local i=0
  while [ "$i" -lt "$2" ]; do
    echo '{"type":"USER_INPUT","content":"x"}' >> "$1"; echo '{"type":"MODEL_RESPONSE"}' >> "$1"; i=$((i+1))
  done
  echo '{"type":"SYSTEM_MESSAGE"}' >> "$1"
}
pi() { # <fixture> <lastUserInput> <transcript>
  jq -c --arg c "$PROJ" --arg u "$2" --arg t "$3" '.cwd=$c | .lastUserInput=$u | .transcriptPath=$t' "$FIX/$1.json"
}
ew() { run_hook "$ROOT" explain-waiting.sh --antigravity -- "$@"; }
fresh_pd() { rm -rf "${PD:?}"; mkdir -p "$PD"; }

TR="$TMP/transcript.jsonl"; mk_transcript "$TR" 1
fresh_pd
OUT="$(pi hook-preinvocation E "$TR" | ew PLUGIN_ROOT="$ROOT" PLUGIN_DATA="$PD")"
jq -e 'keys==["injectSteps"] and (.injectSteps[0]|keys)==["systemMessage"] and (.injectSteps[0].systemMessage|keys)==["systemMessage"]' <<<"$OUT" >/dev/null 2>&1 \
  && grep -q 'Item k of n' <<<"$OUT" && ! grep -q hookSpecificOutput <<<"$OUT"
check 'E fires once with injectSteps output' $?
SAME="$(printf '%s' '{"prompt":"E"}' | CLAUDE_PLUGIN_ROOT="$ROOT" bash "$ROOT/hooks/explain-waiting.sh" 2>/dev/null | jq -r '.hookSpecificOutput.additionalContext')"
[ -n "$SAME" ] && [ "$(text_of "$OUT")" = "$SAME" ]
check 'the injected text is identical to the Claude additionalContext text' $?

OUT="$(pi hook-preinvocation-wake E "$TR" | ew PLUGIN_ROOT="$ROOT" PLUGIN_DATA="$PD")"
[ -z "$OUT" ]
check 'the wake (same input, invocationNum 0 again) -> no output' $?

OUT="$(pi hook-preinvocation-subagent "" "$TMP/none.jsonl" | ew PLUGIN_ROOT="$ROOT" PLUGIN_DATA="$PD")"
[ -z "$OUT" ]
check 'subagent fixture (empty lastUserInput) -> no output' $?

mk_transcript "$TR" 2
OUT="$(pi hook-preinvocation E "$TR" | ew PLUGIN_ROOT="$ROOT" PLUGIN_DATA="$PD")"
jq -e '.injectSteps|length==1' <<<"$OUT" >/dev/null 2>&1
check 'a second user E (new transcript count, new key) fires' $?

OUT="$(pi hook-preinvocation-wake E "$TR" | ew PLUGIN_ROOT="$ROOT" PLUGIN_DATA="$PD")"
[ -z "$OUT" ]
check 'the wake after the second E is skipped too' $?

OUT="$(pi hook-preinvocation E "$TR" | jq -c '.rootConversationId="other-root" | .conversationId="other-root"' | ew PLUGIN_ROOT="$ROOT" PLUGIN_DATA="$PD")"
jq -e '.injectSteps|length==1' <<<"$OUT" >/dev/null 2>&1
check 'a different rootConversationId is a different key' $?

left="$(ls -A "$PD")"
[ "$left" = "explain-waiting.state" ] && [ -s "$PD/explain-waiting.state" ]
check 'state file written, and no temp file left behind' $?

a="$(pi hook-preinvocation E "$TR" | ew PLUGIN_ROOT="$ROOT")"
b="$(pi hook-preinvocation-wake E "$TR" | ew PLUGIN_ROOT="$ROOT")"
jq -e '.injectSteps|length==1' <<<"$a" >/dev/null 2>&1 && jq -e '.injectSteps|length==1' <<<"$b" >/dev/null 2>&1
check 'PLUGIN_DATA unset -> answers without de-dup' $?

fresh_pd
a="$(pi hook-preinvocation E "$TMP/none.jsonl" | ew PLUGIN_ROOT="$ROOT" PLUGIN_DATA="$PD")"
jq -e '.injectSteps|length==1' <<<"$a" >/dev/null 2>&1
check 'no readable transcript -> answers (fail open)' $?

for p in "hello" "EE" "E please"; do
  OUT="$(pi hook-preinvocation "$p" "$TR" | ew PLUGIN_ROOT="$ROOT")"
  [ -z "$OUT" ]
  check "prompt '$p' -> no output" $?
done
OUT="$(pi hook-preinvocation "  e " "$TR" | ew PLUGIN_ROOT="$ROOT")"
jq -e '.injectSteps|length==1' <<<"$OUT" >/dev/null 2>&1
check 'padded lowercase e fires' $?

OUT="$(pi hook-preinvocation E "$TR" | ew PLUGIN_ROOT="$ROOT" METASWARM_ADAPTER_RUN=1)"
[ -z "$OUT" ]
check 'METASWARM_ADAPTER_RUN=1 -> no output' $?
OUT="$(printf '%s' '{"prompt":"E"}' | run_hook "$ROOT" explain-waiting.sh -- CLAUDE_PLUGIN_ROOT="$ROOT" METASWARM_ADAPTER_RUN=1)"
[ -z "$OUT" ]
check 'Claude path with E under METASWARM_ADAPTER_RUN=1 prints nothing' $?
OUT="$(printf '%s' '{"prompt":"E"}' | run_hook "$ROOT" explain-waiting.sh -- CLAUDE_PLUGIN_ROOT="$ROOT")"
jq -e '.hookSpecificOutput.hookEventName=="UserPromptSubmit"' <<<"$OUT" >/dev/null 2>&1
check 'Claude path with E and no adapter run is unchanged' $?

DONE=1
echo ""
echo "Results: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
