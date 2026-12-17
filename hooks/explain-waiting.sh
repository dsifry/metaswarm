#!/usr/bin/env bash
# hooks/explain-waiting.sh
# UserPromptSubmit hook for metaswarm plugin.
# When the user's prompt is exactly "E" or "e", injects instructions telling the
# agent to explain the next item waiting on the human (see guides/waiting-on.md).
# Any other prompt: no output. Never fails the prompt.

# Same string as ADAPTER_PROMPT_MARKER in skills/external-tools/adapters/_common.sh (a test pins them).
ADAPTER_PROMPT_MARKER='[metaswarm adapter run: do not orchestrate]'

# An adapter run (claude.sh / antigravity.sh) is a reviewer or coder, never an orchestrator.
[ "${METASWARM_ADAPTER_RUN:-}" = "1" ] && exit 0

antigravity=false
for hook_arg in "$@"; do
  [ "$hook_arg" = "--antigravity" ] && antigravity=true
done

# Read stdin (hook JSON); tolerate empty/missing input.
input="$(cat 2>/dev/null || true)"
[ -n "$input" ] || exit 0

# Extract .prompt with jq or node (same optional deps as session-start.sh).
# Claude/Codex/Gemini send .prompt; agy PreInvocation sends .lastUserInput.
field="prompt"
[ "$antigravity" = true ] && field="lastUserInput"
prompt=""
if command -v jq >/dev/null 2>&1; then
  prompt=$(printf '%s' "$input" | jq -r --arg k "$field" '.[$k] | if type == "string" then . else empty end' 2>/dev/null || true)
elif command -v node >/dev/null 2>&1; then
  prompt=$(printf '%s' "$input" | node -e 'let d="";process.stdin.on("data",c=>d+=c).on("end",()=>{try{const p=JSON.parse(d)[process.argv[1]];if(typeof p==="string")process.stdout.write(p)}catch{}})' "$field" 2>/dev/null || true)
else
  exit 0
fi

# Trim surrounding whitespace.
trimmed="$(printf '%s' "$prompt" | tr -d '\r' | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')"
case "$trimmed" in
  E|e) ;;
  *) exit 0 ;;
esac

payload=$(cat <<'JSON'
{"hookSpecificOutput":{"hookEventName":"UserPromptSubmit","additionalContext":"The user typed just \"E\". This is NOT an answer to any pending question; do not treat it as a choice, approval or confirmation. They are asking you to explain what is waiting on THEM, one item at a time (convention: guides/waiting-on.md in the metaswarm plugin). Find the latest WAITING-ON: line you ended a turn with and its YOU: items (the ones the human must act on). If this is the first E after that line, explain item 1; each further E in a row moves to the next item. For the current item, in plain language: (1) what it is, (2) why it is needed, (3) for a decision, the choices as lettered options A, B, C under the numbered question, recommended first, each with pros/cons, exactly as in the Decision requests format of the metaswarm guides/delivery-scope.md, or the exact action/command to run, and (4) what happens if they do nothing. Do not publish a new WAITING-ON: line in this turn: the ending below replaces it, so the next E moves to the next item. End with exactly: Item k of n - type E for the next. After the last item, say so and restate the full YOU list briefly. If there are no YOU: items, reply only: Nothing is waiting on you."}}
JSON
)

if [ "$antigravity" != true ]; then
  printf '%s\n' "$payload"
  exit 0
fi

# --- Antigravity: one injection per user "E" ---
# PreInvocation fires again with the same lastUserInput when the main agent wakes after a subagent reply,
# so remember the (rootConversationId, user-message count in the transcript) last answered. Fail open
# (answer anyway) when PLUGIN_DATA is unset or the key cannot be computed.
case "$prompt" in "$ADAPTER_PROMPT_MARKER"*) exit 0 ;; esac
key=""
if [ -n "${PLUGIN_DATA:-}" ] && command -v jq >/dev/null 2>&1; then
  root_id=$(printf '%s' "$input" | jq -r '.rootConversationId // empty' 2>/dev/null || true)
  transcript=$(printf '%s' "$input" | jq -r '.transcriptPath // empty' 2>/dev/null || true)
  if [ -n "$root_id" ] && [ -r "$transcript" ]; then
    n=$(jq -s '[.[] | select(.type == "USER_INPUT")] | length' "$transcript" 2>/dev/null || true)
    case "$n" in ''|*[!0-9]*) ;; *) key="${root_id}:${n}" ;; esac
  fi
fi
if [ -n "$key" ]; then
  state="${PLUGIN_DATA}/explain-waiting.state"
  [ -f "$state" ] && [ "$(cat "$state" 2>/dev/null || true)" = "$key" ] && exit 0
  if mkdir -p "$PLUGIN_DATA" 2>/dev/null; then
    tmp="${state}.tmp.$$"
    { printf '%s' "$key" > "$tmp" && mv "$tmp" "$state"; } 2>/dev/null || rm -f "$tmp" 2>/dev/null || true
  fi
fi

if command -v jq >/dev/null 2>&1; then
  printf '%s' "$payload" | jq -c '{injectSteps: [{systemMessage: {systemMessage: .hookSpecificOutput.additionalContext}}]}'
elif command -v node >/dev/null 2>&1; then
  printf '%s' "$payload" | node -e 'let d="";process.stdin.on("data",c=>d+=c).on("end",()=>{const t=JSON.parse(d).hookSpecificOutput.additionalContext;process.stdout.write(JSON.stringify({injectSteps:[{systemMessage:{systemMessage:t}}]})+"\n")})'
fi
exit 0
