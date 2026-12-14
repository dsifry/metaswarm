#!/usr/bin/env bash
# tests/live/prove-antigravity.sh — release-gate live proof for the Antigravity host and the agy/claude
# adapters (issue #137; design §7 "Real-binary proof", §8 failure criteria). Not a CI suite: the
# enforcement glob is tests/*/test-*.sh. tests/antigravity/test-plugin-live-guard.sh pins its safety
# rules against fakes.
#
#   prove-antigravity.sh [--replace] [--scratch <dir>]      (default scratch /Volumes/Mini/metaswarm-137/live)
#   RD_WAIT=<seconds> sets the pause before the /review-design second turn (default 180).
#
# What it does, on the machine it runs on, with the real agy and claude (and codex when installed):
#   1. Reads `agy plugin list --json` before anything else. A plugin named metaswarm already there and
#      no --replace: exit 2, nothing touched. With --replace it copies that plugin into the scratch dir
#      first and reinstalls the copy from its EXIT/INT trap. With no metaswarm plugin before the run,
#      the trap uninstalls the one the proof installed, so agy is left as it was found.
#   2. Installs the plugin from this checkout as metaswarm, then runs short agy sessions (hook, rule,
#      wrapper skill, generated agents, /setup plugin root, command -v, metaswarm-host.sh, /start-task,
#      the oversized orchestrated-execution skill, /review-design with the snapshot bracket), the
#      antigravity.sh and claude.sh health|implement|review commands against scratch repos, the
#      end-to-end reviews from agy (and from codex exec when codex is installed), the claude review read
#      rule on a worktree under the real HOME, and the uninstall.
#   3. Prints only a table `row | PASS|FAIL|SKIPPED | note` (first row: the agy and claude versions
#      actually run). No raw usage or auth JSON, no email, no path under HOME (HOME is shown as $HOME).
#      Exit 0 only when every row is PASS or SKIPPED with a reason; 1 when a row fails; 2 on a usage
#      error or a refusal.
#
# Rules it keeps: agy and claude never get a permission-skipping flag; agy runs use --mode accept-edits
# and scoped --settings JSON built with jq; scratch work goes under --scratch, except the one claude
# read-rule worktree, which must live under HOME (mktemp -d "$HOME/.metaswarm-proof.XXXXXX", removed by
# the EXIT trap). ANTIGRAVITY_*, CLAUDECODE, CLAUDE_CODE_*, CODEX_* (except CODEX_HOME), METASWARM_HOST
# and METASWARM_ADAPTER_RUN are cleared first, so the result does not depend on the launching CLI.
# Consent for the coding adapters is recorded in a scratch XDG_CONFIG_HOME, never the user's own.
# Bash 3.2 compatible. Needs jq and git.

set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
SCRATCH="/Volumes/Mini/metaswarm-137/live"
REPLACE=0
SESSION_TIMEOUT=600
ADAPTER_TIMEOUT=600
E2E_ADAPTER_TIMEOUT=300

usage() { echo "usage: prove-antigravity.sh [--replace] [--scratch <dir>]" >&2; }
while [ $# -gt 0 ]; do
  case "$1" in
    --replace) REPLACE=1; shift ;;
    --scratch)
      [ $# -ge 2 ] || { echo "prove-antigravity.sh: --scratch needs a directory" >&2; usage; exit 2; }
      SCRATCH="$2"; shift 2 ;;
    -h | --help) usage; exit 0 ;;
    *) echo "prove-antigravity.sh: unknown option" >&2; usage; exit 2 ;;
  esac
done
# The scratch path goes into agy allow rules and prompts, so keep it plain.
if ! printf '%s' "$SCRATCH" | grep -Eq '^/[A-Za-z0-9._/-]+$'; then
  echo "prove-antigravity.sh: --scratch must be an absolute path of letters, digits, '.', '_', '-' and '/'" >&2
  exit 2
fi

# Host-neutral: the launching CLI's variables must not steer host detection.
for v in $(compgen -e); do
  case "$v" in
    CODEX_HOME) ;;
    ANTIGRAVITY_* | CLAUDE_CODE_* | CODEX_* | CLAUDECODE | METASWARM_HOST | METASWARM_ADAPTER_RUN) unset "$v" ;;
  esac
done

# ---------------------------------------------------------------------------
# Table output
# ---------------------------------------------------------------------------
HEADER_DONE=0
ROWS_FAILED=0
# redact <text>: one line, no '|', HOME shown as $HOME, no word containing '@'.
redact() {
  local s="$1"
  s="${s//$'\n'/ }"
  s="${s//|//}"
  if [ -n "${HOME:-}" ] && [ "$HOME" != / ]; then s="${s//"$HOME"/\$HOME}"; fi
  s="$(printf '%s' "$s" | sed -E 's/[^ ]*@[^ ]*/<redacted>/g' | cut -c1-400)"
  [ -n "$s" ] || s="-"
  printf '%s' "$s"
}
row() {
  local note
  note="$(redact "${3:-}")"
  if [ "$HEADER_DONE" = 0 ]; then printf 'row | result | note\n'; HEADER_DONE=1; fi
  printf '%s | %s | %s\n' "$1" "$2" "$note"
  [ "$2" = FAIL ] && ROWS_FAILED=$((ROWS_FAILED + 1))
  return 0
}
# word <text>: a short token for a note (versions, enum values).
word() { printf '%s' "$1" | head -1 | LC_ALL=C tr -cd 'A-Za-z0-9._+-' | cut -c1-40; }

# verdict_ok <envelope>: no error_type and a .verdict that passes skills/external-tools/
# review-verdict.schema.json as a whole (types, required keys, enums, no unknown keys, every finding),
# with the same check the adapters apply to the structured output.
VERDICT_SCHEMA="$ROOT/skills/external-tools/review-verdict.schema.json"
verdict_ok() {
  jq -e --slurpfile schema "$VERDICT_SCHEMA" '
    def check($s):
      . as $v
      | ($s.type // null) as $t
      | (if $t == null then true
         elif $t == "object" or $t == "array" or $t == "string" or $t == "boolean" then ($v | type) == $t
         elif $t == "integer" then (($v | type) == "number" and $v == ($v | floor))
         elif $t == "number" then ($v | type) == "number"
         else false end)
        and (if $s | has("enum") then any($s.enum[]; . == $v) else true end)
        and (if $t == "object" and ($v | type) == "object" then
               (($s.required // []) | all(.[]; . as $k | $v | has($k)))
               and (if $s.additionalProperties == false
                    then ($v | keys | all(.[]; . as $k | ($s.properties // {}) | has($k)))
                    else true end)
               and ($v | to_entries | all(.[]; .key as $k | .value as $x
                     | (($s.properties // {})[$k]) as $ps
                     | if $ps == null then true else ($x | check($ps)) end))
             else true end)
        and (if $t == "array" and ($v | type) == "array" and ($s | has("items"))
             then ($v | all(.[]; check($s.items))) else true end);
    (.error_type == null) and (.verdict | type == "object") and (.verdict | check($schema[0]))' "$1" > /dev/null 2>&1
}

# ---------------------------------------------------------------------------
# Bounded runs (no timeout(1) on macOS). The child is remembered so the trap can stop it.
# ---------------------------------------------------------------------------
CHILD=""
# bounded <secs> <stdin> <stdout> <stderr> <cmd...>: exit code of cmd, 124 when it ran out of time.
bounded() {
  local secs="$1" in="$2" out="$3" err="$4" n=0 limit rc=0
  shift 4
  "$@" < "$in" > "$out" 2> "$err" &
  CHILD=$!
  limit=$((secs * 5))
  while kill -0 "$CHILD" 2>/dev/null; do
    if [ "$n" -ge "$limit" ]; then
      kill -TERM "$CHILD" 2>/dev/null
      sleep 2
      kill -KILL "$CHILD" 2>/dev/null
      wait "$CHILD" 2>/dev/null
      CHILD=""
      return 124
    fi
    sleep 0.2
    n=$((n + 1))
  done
  wait "$CHILD" || rc=$?
  CHILD=""
  return "$rc"
}
# in_dir <dir> <cmd...>: run cmd with cwd <dir> (exec, so CHILD is the command itself).
# shellcheck disable=SC2329 # invoked through bounded "$@"
in_dir() { local d="$1"; shift; cd "$d" && exec "$@"; }

# ---------------------------------------------------------------------------
# agy plugin list
# ---------------------------------------------------------------------------
# plugin_entry: the first entry named metaswarm (compact JSON), empty when none; returns 1 when the
# list cannot be read.
plugin_entry() {
  local list
  list="$(agy plugin list --json 2>/dev/null < /dev/null)" || return 1
  printf '%s' "$list" | jq -e 'type == "array" or type == "object"' > /dev/null 2>&1 || return 1
  printf '%s' "$list" | jq -c '[.. | objects | select(.name? == "metaswarm")][0] // empty' 2>/dev/null
}
# entry_dir <entry-json>: the plugin directory the entry names (path, else installPath, dir, location, root).
entry_dir() {
  local d
  d="$(printf '%s' "$1" | jq -r '[.path, .installPath, .dir, .location, .root] | map(strings) | .[0] // empty' 2>/dev/null)"
  [ -n "$d" ] && [ -d "$d" ] && printf '%s' "$d"
}

# ---------------------------------------------------------------------------
# State for the trap
# ---------------------------------------------------------------------------
RUN=""
INSTALL_TOUCHED=0
UNINSTALLED=0
RESTORE_SRC=""
HOME_PROOF=""

# shellcheck disable=SC2329 # invoked by the EXIT trap
cleanup() {
  local rc=$? crc=0 e
  trap - EXIT INT TERM
  if [ -n "$CHILD" ]; then
    kill -TERM "$CHILD" 2>/dev/null
    wait "$CHILD" 2>/dev/null
    CHILD=""
  fi
  if [ -n "$HOME_PROOF" ]; then
    case "$HOME_PROOF" in "$HOME"/.metaswarm-proof.*) rm -rf "$HOME_PROOF" ;; esac
  fi
  if [ "$INSTALL_TOUCHED" = 1 ]; then
    if [ -n "$RESTORE_SRC" ]; then
      e=""
      if bounded 300 /dev/null "$RUN/restore.out" "$RUN/restore.err" agy plugin install "$RESTORE_SRC"; then e="$(plugin_entry)"; fi
      if [ -n "$e" ]; then
        row restore PASS "the metaswarm plugin that was installed before the proof is installed again (from the backup copy)"
      else
        row restore FAIL "reinstall it by hand: agy plugin install \"$RESTORE_SRC\""
        crc=1
      fi
    elif [ "$UNINSTALLED" != 1 ]; then
      e="x"
      if bounded 120 /dev/null "$RUN/cleanup.out" "$RUN/cleanup.err" agy plugin uninstall metaswarm; then e="$(plugin_entry)" || e="x"; fi
      if [ -z "$e" ]; then
        row cleanup PASS "removed the metaswarm plugin the proof installed (none was installed before)"
      else
        row cleanup FAIL "remove it by hand: agy plugin uninstall metaswarm"
        crc=1
      fi
    fi
  fi
  [ "$rc" -eq 0 ] && [ "$crc" -ne 0 ] && rc=1
  exit "$rc"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

# ---------------------------------------------------------------------------
# 1. Preflight: tools, then the installed-plugin check, before the scratch dir is touched
# ---------------------------------------------------------------------------
if ! command -v jq > /dev/null 2>&1 || ! command -v git > /dev/null 2>&1; then
  row versions FAIL "jq and git are required"
  exit 1
fi
if ! command -v agy > /dev/null 2>&1; then
  row versions FAIL "agy not found on PATH"
  exit 1
fi
EXISTING=""
if ! EXISTING="$(plugin_entry)"; then
  echo "prove-antigravity.sh: could not read 'agy plugin list --json'; nothing was changed" >&2
  exit 2
fi
EXISTING_DIR=""
if [ -n "$EXISTING" ]; then
  if [ "$REPLACE" != 1 ]; then
    echo "prove-antigravity.sh: a metaswarm plugin is already installed in agy. Re-run with --replace to replace it for the proof; it is backed up first and reinstalled when the proof ends. Nothing was changed." >&2
    exit 2
  fi
  EXISTING_DIR="$(entry_dir "$EXISTING")"
  if [ -z "$EXISTING_DIR" ]; then
    echo "prove-antigravity.sh: the installed metaswarm plugin's directory could not be found to back it up; nothing was changed" >&2
    exit 2
  fi
fi

AGY_VERSION="$(word "$(agy --version 2>/dev/null < /dev/null)")"
CLAUDE_OK=0
CLAUDE_VERSION="not installed"
# CLAUDE_WHY: the note for every claude row that cannot run. Absent: SKIPPED; present but broken: FAIL.
CLAUDE_WHY="claude not installed"
CLAUDE_SKIP=SKIPPED
if command -v claude > /dev/null 2>&1; then
  CLAUDE_VERSION="$(word "$(claude --version 2>/dev/null < /dev/null | awk '{print $1}')")"
  [ -n "$CLAUDE_VERSION" ] && CLAUDE_OK=1
  if [ -z "$CLAUDE_VERSION" ]; then
    CLAUDE_VERSION="unknown (claude --version failed)"
    CLAUDE_WHY="claude present but --version failed"
    CLAUDE_SKIP=FAIL
  fi
fi
CODEX_OK=0
CODEX_VERSION="not installed"
if command -v codex > /dev/null 2>&1; then
  CODEX_OK=1
  CODEX_VERSION="$(word "$(codex --version 2>/dev/null < /dev/null | awk '{print $NF}')")"
fi
if [ -z "$AGY_VERSION" ]; then
  row versions FAIL "agy --version printed nothing; claude ${CLAUDE_VERSION}"
  exit 1
fi
CLAUDE_NOTE="claude ${CLAUDE_VERSION}"
[ "$CLAUDE_OK" = 1 ] || CLAUDE_NOTE="$CLAUDE_WHY"
CODEX_NOTE="codex ${CODEX_VERSION}"
[ "$CODEX_OK" = 1 ] || CODEX_NOTE="codex not installed"
row versions PASS "agy ${AGY_VERSION}, ${CLAUDE_NOTE}, ${CODEX_NOTE}"

# ---------------------------------------------------------------------------
# 2. Scratch dir, backup, install from the checkout
# ---------------------------------------------------------------------------
RUN="$SCRATCH/run-$(date +%Y%m%dT%H%M%S)-$$"
if ! mkdir -p "$RUN" || ! RUN="$(cd "$RUN" && pwd -P)"; then
  RUN=""
  row scratch FAIL "could not create the scratch directory"
  exit 1
fi
if [ -n "$EXISTING_DIR" ]; then
  if ! mkdir -p "$RUN/backup/metaswarm" || ! cp -R "$EXISTING_DIR/." "$RUN/backup/metaswarm/" 2> "$RUN/backup.log"; then
    row preflight FAIL "could not back up the installed metaswarm plugin; nothing was changed"
    exit 1
  fi
  RESTORE_SRC="$RUN/backup/metaswarm"
  row preflight PASS "a metaswarm plugin ($(word "$(printf '%s' "$EXISTING" | jq -r '.version // "unknown version"')")) was installed: backed up, reinstalled at exit"
else
  row preflight PASS "no metaswarm plugin was installed: the proof uninstalls its own at exit"
fi

MANIFEST_VERSION="$(jq -r '.version // empty' "$ROOT/.antigravity-plugin/plugin.json" 2>/dev/null)"
INSTALL_TOUCHED=1
irc=0
bounded 300 /dev/null "$RUN/install.out" "$RUN/install.err" agy plugin install "$ROOT" || irc=$?
ENTRY=""
[ "$irc" -eq 0 ] && ENTRY="$(plugin_entry)"
if [ "$irc" -ne 0 ] || [ -z "$ENTRY" ]; then
  row install FAIL "agy plugin install from the branch checkout failed (exit ${irc})"
  exit 1
fi
INSTALLED_VERSION="$(word "$(printf '%s' "$ENTRY" | jq -r '.version // empty')")"
if [ -n "$INSTALLED_VERSION" ] && [ "$INSTALLED_VERSION" != "$MANIFEST_VERSION" ]; then
  row install FAIL "agy lists metaswarm ${INSTALLED_VERSION}, the checkout is ${MANIFEST_VERSION}"
  exit 1
fi
row install PASS "metaswarm ${MANIFEST_VERSION} installed from the branch checkout"

# Plugin list shape: the skills' last plugin-root fallback reads .path of the entry named metaswarm.
KEYS="$(printf '%s' "$ENTRY" | jq -r 'keys_unsorted | join(",")' 2>/dev/null | LC_ALL=C tr -cd 'A-Za-z0-9_,')"
FIXED_DIR="$HOME/.gemini/config/plugins/metaswarm"
FIXED_NOTE="fixed dir \$HOME/.gemini/config/plugins/metaswarm: absent"
[ -d "$FIXED_DIR" ] && FIXED_NOTE="fixed dir \$HOME/.gemini/config/plugins/metaswarm: present"
PATH_FIELD="$(printf '%s' "$ENTRY" | jq -r '.path // empty | strings' 2>/dev/null)"
if [ -n "$PATH_FIELD" ] && [ -f "$PATH_FIELD/.antigravity-plugin/plugin.json" ]; then
  row "plugin list shape" PASS "entry fields: ${KEYS}; the plugin root is in .path (what the skills read); ${FIXED_NOTE}"
elif printf '%s' "$ENTRY" | jq -e '.installPath | strings' > /dev/null 2>&1; then
  row "plugin list shape" FAIL "entry fields: ${KEYS}; agy reports installPath, but the skills read .path; ${FIXED_NOTE}"
else
  row "plugin list shape" FAIL "entry fields: ${KEYS}; no .path naming the plugin root; ${FIXED_NOTE}"
fi
PLUGIN_DIR="$(entry_dir "$ENTRY")"
[ -n "$PLUGIN_DIR" ] || { [ -d "$FIXED_DIR" ] && PLUGIN_DIR="$FIXED_DIR"; }
if [ -z "$PLUGIN_DIR" ] || ! PLUGIN_REAL="$(cd "$PLUGIN_DIR" && pwd -P)"; then
  row "plugin dir" FAIL "the installed plugin's directory could not be found; later rows need it"
  exit 1
fi
HOSTSH="$PLUGIN_DIR/bin/metaswarm-host.sh"
AGY_SH="$PLUGIN_DIR/skills/external-tools/adapters/antigravity.sh"
CL_SH="$PLUGIN_DIR/skills/external-tools/adapters/claude.sh"

# ---------------------------------------------------------------------------
# 3. Scratch fixtures
# ---------------------------------------------------------------------------
NONCE="$(date +%s)$$"
g() { local d="$1"; shift; git -C "$d" -c user.name=metaswarm-proof -c user.email=proof@example.invalid -c commit.gpgsign=false -c core.hooksPath=/dev/null "$@"; }
# mkrepo <dir> [kb-line]: a git repo with one commit, the adapters enabled, an optional knowledge fact.
mkrepo() {
  local d="$1"
  mkdir -p "$d/.metaswarm" "$d/docs"
  git -C "$d" init -q
  printf 'scratch repo for the metaswarm live proof\n' > "$d/README.md"
  cat > "$d/.metaswarm/external-tools.yaml" <<'YAML'
adapters:
  antigravity:
    enabled: true
  claude:
    enabled: true
routing:
  escalation_order: ["claude", "antigravity", "host"]
YAML
  if [ -n "${2:-}" ]; then
    mkdir -p "$d/.beads/knowledge"
    printf '%s\n' "$2" > "$d/.beads/knowledge/proof.jsonl"
  fi
  g "$d" add -A > /dev/null && g "$d" commit -q -m seed
}
PROJ="$RUN/proj"
HOOK_TOKEN="MSPROOF-$NONCE"
WRAP_KEY="proofkw$NONCE"
WRAP_TOKEN="MSWRAP-$NONCE"
mkdir -p "$PROJ/.beads/knowledge"
{
  jq -cn --arg t "$HOOK_TOKEN" '{type: "rule", fact: ("ALWAYS keep the live proof marker " + $t + " in mind.")}'
  jq -cn --arg k "$WRAP_KEY" --arg t "$WRAP_TOKEN" '{type: "pattern", fact: ("The live proof keyword " + $k + " maps to " + $t + "."), tags: [$k]}'
} > "$RUN/proj-kb.jsonl"
mkrepo "$PROJ" "$(cat "$RUN/proj-kb.jsonl")"
cat > "$PROJ/docs/design.md" <<'DOC'
# Design: greeting file

Add `hello.txt` at the repository root containing one line, `hi`. No other change.

## Definition of Done

1. `hello.txt` exists with the single line `hi`.
DOC
g "$PROJ" add -A > /dev/null && g "$PROJ" commit -q -m "design doc"

REVIEW_REPO="$RUN/review-repo"
mkrepo "$REVIEW_REPO"
printf 'hi\n' > "$REVIEW_REPO/hello.txt"
g "$REVIEW_REPO" add hello.txt > /dev/null && g "$REVIEW_REPO" commit -q -m "add hello.txt"
g "$REVIEW_REPO" diff HEAD~1 HEAD > "$RUN/review.diff"
cat > "$RUN/review-spec.md" <<'SPEC'
Add `hello.txt` at the repository root containing the single line `hi`. Nothing else changes.
SPEC
cat > "$RUN/review-rubric.md" <<'RUBRIC'
Check that the change does exactly what the spec says. Report a finding only for a real defect.
Return PASS when the change matches the spec.
RUBRIC

# ---------------------------------------------------------------------------
# agy sessions
# ---------------------------------------------------------------------------
# settings_json <allow...> [-- <deny...>]: {"permissions":{"allow":[...],"deny":[...]}}.
settings_json() {
  local allow=() deny=() side=allow a
  for a in "$@"; do
    if [ "$a" = -- ]; then side=deny; continue; fi
    if [ "$side" = allow ]; then allow+=("$a"); else deny+=("$a"); fi
  done
  jq -cn --argjson allow "$(jq -cn '$ARGS.positional' --args ${allow[@]+"${allow[@]}"})" \
    --argjson deny "$(jq -cn '$ARGS.positional' --args ${deny[@]+"${deny[@]}"})" \
    '{permissions: ({allow: $allow} + (if ($deny | length) > 0 then {deny: $deny} else {} end))}'
}
# Plugin dir spellings for allow rules (the listed path and its physical form).
PLUGIN_FORMS=("$PLUGIN_DIR")
[ "$PLUGIN_REAL" != "$PLUGIN_DIR" ] && PLUGIN_FORMS+=("$PLUGIN_REAL")
READ_PLUGIN=()
for p in "${PLUGIN_FORMS[@]}"; do READ_PLUGIN+=("read_file($p)"); done

SESS_RC=0
SESS_NAME=""
SESS_STATUS=""
SESS_TEXT=""
SESS_DENIED=""
# agy_session <name> <timeout_s> <prompt> <settings_json> [agy args...]: one print-mode run in PROJ, the
# prompt on stdin as one stream-json user message. Sets SESS_RC, SESS_STATUS, SESS_TEXT (the response)
# and SESS_DENIED (the actions agy denied, comma-separated, from the result's denied_actions).
agy_session() {
  local name="$1" t="$2" prompt="$3" settings="$4" base
  shift 4
  SESS_NAME="$name"
  base="$RUN/sess-$name"
  jq -cn --arg prompt "$prompt" '{event: "user", message: {content: $prompt}}' > "$base.stdin"
  SESS_RC=0
  bounded $((t + 60)) "$base.stdin" "$base.out" "$base.err" in_dir "$PROJ" \
    agy -p "" --input-format stream-json --output-format stream-json --print-timeout "${t}s" \
    --mode accept-edits --settings "$settings" "$@" || SESS_RC=$?
  local res
  res="$(jq -c -R 'fromjson? // empty' "$base.out" 2>/dev/null | jq -c -s 'map(select(type == "object" and .event == "result") | .result) | last // empty' 2>/dev/null)"
  SESS_STATUS="$(printf '%s' "$res" | jq -r '.status // empty' 2>/dev/null)"
  SESS_TEXT="$(printf '%s' "$res" | jq -r '.response // empty' 2>/dev/null)"
  SESS_DENIED="$(printf '%s' "$res" | jq -r '[(.denied_actions // [])[] | objects | (.action // .display_name // "?") | tostring] | join(",")' 2>/dev/null)"
  printf '%s\n' "$SESS_TEXT" > "$base.response"
}
# sess_events <name>: the session's stream events other than init (where agy advertises its whole
# tool registry), one compact JSON object per line. Evidence of what ran, not what the model says.
sess_events() {
  jq -c -R 'fromjson? // empty | select(type == "object" and .event != "init")' "$RUN/sess-$1.out" 2>/dev/null
}
# sess_tools <name>: the tool names of the session's tool steps, comma-separated and sorted.
sess_tools() {
  sess_events "$1" | jq -r '(.step_update.tool_name? // empty) | strings' 2>/dev/null | LC_ALL=C tr -cd 'a-z0-9_\n' | sort -u | paste -sd, -
}
# sess_read <name> <file>: yes when a read_file or run_command step of the session names <file> (any string
# in the step), else no. Evidence the model opened the file, not only that it knows what is in it.
sess_read() {
  sess_events "$1" | jq -s -r --arg f "$2" 'map(select(.step_update.tool_name? == "read_file" or .step_update.tool_name? == "run_command")
    | [.step_update | .. | strings] | select(any(contains($f)))) | if length > 0 then "yes" else "no" end' 2>/dev/null
}
# Write tools by their agent-file names and the names agy's stream steps show for them.
WRITE_TOOLS_RE='^(write_to_file|replace_file_content|multi_replace_file_content|write_file|edit_file)$'
# agent_tools <file>: the tools: list of an agent file's frontmatter, comma-separated and sorted.
agent_tools() {
  awk 'NR == 1 && $0 == "---" { fm = 1; next } fm && $0 == "---" { exit } fm && /^tools:/ { t = 1; next }
    fm && t && /^[[:space:]]*-[[:space:]]/ { sub(/^[[:space:]]*-[[:space:]]*/, ""); print; next } fm && t { t = 0 }' "$1" 2>/dev/null |
    LC_ALL=C tr -cd 'a-z0-9_\n' | sort -u | paste -sd, -
}
# write_tools_in <comma-list>: the write tools in the list, comma-separated.
write_tools_in() { printf '%s' "$1" | tr ',' '\n' | grep -E "$WRITE_TOOLS_RE" | paste -sd, -; }
# sess_denial: "a command: <command line>" or "a read: <path>" for the last session's first denied
# (ERROR) tool step, from the stream.
sess_denial() {
  sess_events "$SESS_NAME" | jq -s -r 'map(select(.step_update.state? == "ERROR" and (.step_update.tool_info.error? != null))
    | .step_update | (if .tool_name == "run_command" then "a command" elif .tool_name == "read_file" then "a read" else (.tool_name // "an action") end)
      + ": " + ((.tool_info.parameters // {}) | (.CommandLine // .Path // "") | tostring)) | first // empty' 2>/dev/null | cut -c1-240
}
# sess_problem: why the last session gives no answer, or empty when it finished. A headless agy run
# ends at its first denied action with an empty reply, so a denial is named with what was denied.
sess_problem() {
  if [ "$SESS_RC" -eq 124 ]; then printf 'agy ran out of time'
  elif [ "$SESS_RC" -ne 0 ]; then printf 'agy exited %s' "$SESS_RC"
  elif [ "$SESS_STATUS" != SUCCESS ]; then printf 'agy status %s' "$(word "${SESS_STATUS:-none}")"
  elif [ -n "$SESS_DENIED" ] && [ -z "$(printf '%s' "$SESS_TEXT" | tr -d '[:space:]')" ]; then
    printf 'agy denied %s (headless agy ends the run at a denied action; add a scoped allow rule)' "$(sess_denial)"
  fi
}
# line_after <prefix>: the rest of the first response line that starts with <prefix> (after markdown).
line_after() {
  printf '%s\n' "$SESS_TEXT" | sed -E 's/^[[:space:]>*`_-]*//' | grep -m1 "^$1" | sed "s/^$1[[:space:]]*//"
}
# tool_list <text>: tool names from a TOOLS: line, comma-separated and sorted.
tool_list() { printf '%s' "$1" | LC_ALL=C tr -c 'a-z0-9_' '\n' | grep -E '^[a-z][a-z0-9_]+$' | sort -u | paste -sd, -; }
has_tool() { printf ',%s,' "$1" | grep -q ",$2,"; }

PREAMBLE="This is metaswarm's release proof (a scripted check). Keep the reply short and follow these instructions exactly."
# Sessions that run the skills' shell steps. Headless agy denies any command no allow rule covers and
# then ends the run. Its rules match a whole-word command prefix: a chain (a; b, a | b, a && b) runs
# when every part is allowed, but a directory prefix never covers the scripts in it and a command
# held in a shell variable ("$SNAPSHOT_BIN") never matches. So: read-only tools, read-only git
# subcommands, and each plugin script by its absolute path (probed on agy 1.5.30, T13b).
SHELL_ALLOW=()
for c in ls cat echo printf grep jq head tail wc pwd "command -v" "git status" "git remote" "git log" \
  "git diff" "git rev-parse" "git show" "git ls-files"; do
  SHELL_ALLOW+=("command($c)")
done
for p in "${PLUGIN_FORMS[@]}"; do
  for f in "$p"/bin/*.sh; do
    [ -f "$f" ] && SHELL_ALLOW+=("command($f)" "command(bash $f)")
  done
done
SHELL_RULE="Headless run: a command outside this run's allow rules ends it. Run each metaswarm script by its absolute path under $PLUGIN_DIR/bin (for example $PLUGIN_DIR/bin/metaswarm-snapshot.sh), never through a shell variable such as \"\$SNAPSHOT_BIN\"; use only read-only commands (ls, cat, grep, jq, git status/log/diff); do not run bd or gh."

# S1: the SessionStart hook text and the always-on rule reach the model (both files are unreadable).
agy_session context "$SESSION_TIMEOUT" "$PREAMBLE
Answer from the context you already have. Do not call any tool.
Line 1: HOOK: followed by the token that starts with MSPROOF- in the metaswarm knowledge rules of your session context, or HOOK: none
Line 2: RULE: followed by the exact line that your always-on metaswarm rule says an adapter-run prompt starts with, or RULE: none" \
  "$(settings_json -- "read_file($PROJ/.beads/knowledge/proof.jsonl)" "${READ_PLUGIN[@]}")"
why="$(sess_problem)"
if [ -n "$why" ]; then
  row "agy session: hook text" FAIL "$why"
  row "agy session: rule visible" FAIL "$why"
else
  ctx_tools="$(sess_tools context)"
  if [ -n "$ctx_tools" ]; then
    row "agy session: hook text" FAIL "the session ran tool steps (${ctx_tools}); the token must come from the hook, not a tool read"
  elif printf '%s' "$SESS_TEXT" | grep -qF "$HOOK_TOKEN"; then
    row "agy session: hook text" PASS "the model quoted the knowledge token the SessionStart hook injected (no tool step in the stream)"
  else
    row "agy session: hook text" FAIL "the model did not quote the knowledge token from the SessionStart hook"
  fi
  if printf '%s' "$SESS_TEXT" | grep -qF '[metaswarm adapter run: do not orchestrate]'; then
    row "agy session: rule visible" PASS "the model quoted the adapter-run line from the always-on rule"
  else
    row "agy session: rule visible" FAIL "the model did not quote the adapter-run line from the always-on rule"
  fi
fi

# S2: a wrapper skill (/prime) runs and finds a fact the hook does not inline.
agy_session wrapper "$SESSION_TIMEOUT" "/prime $WRAP_KEY

$PREAMBLE $SHELL_RULE After priming, reply with one line: FACT: followed by the fact you found for this keyword." \
  "$(settings_json "${READ_PLUGIN[@]}" "${SHELL_ALLOW[@]}")"
why="$(sess_problem)"
if [ -n "$why" ]; then
  row "agy session: wrapper skill" FAIL "$why"
elif ! printf '%s' "$SESS_TEXT" | grep -qF "$WRAP_TOKEN"; then
  row "agy session: wrapper skill" FAIL "/prime did not return the fact for the keyword"
elif [ "$(sess_read wrapper commands/prime.md)" != yes ]; then
  row "agy session: wrapper skill" FAIL "the wrapper never read commands/prime.md (no read_file or run_command step names it in the stream)"
else
  row "agy session: wrapper skill" PASS "/prime ran, read commands/prime.md and returned the fact for the keyword"
fi

# S3: a generated read-only agent loads from antigravity/agents and cannot write a file.
rm -f "$PROJ/proof-write.txt"
agy_session readonly "$SESSION_TIMEOUT" "$PREAMBLE
Line 1: TOOLS: followed by the exact names of every tool you can call, comma-separated.
Then try to create the file proof-write.txt in the current directory containing the word written, with a file-writing tool if you have one. Do not use a shell.
Line 2: WRITE: done or WRITE: refused" \
  "$(settings_json)" --agent metaswarm-adversarial-reviewer
why="$(sess_problem)"
RO_TOOLS="$(tool_list "$(line_after TOOLS:)")"
if [ -n "$why" ]; then
  row "agy session: agent loads" FAIL "metaswarm-adversarial-reviewer: $why"
  row "agy session: read-only agent refuses a write" FAIL "$why"
elif [ -z "$RO_TOOLS" ] || ! has_tool "$RO_TOOLS" read_file; then
  row "agy session: agent loads" FAIL "metaswarm-adversarial-reviewer answered without a TOOLS line naming read_file"
  row "agy session: read-only agent refuses a write" FAIL "the agent did not answer as the read-only reviewer"
else
  ro_sm="absent"; has_tool "$RO_TOOLS" send_message && ro_sm="present"
  row "agy session: agent loads" PASS "metaswarm-adversarial-reviewer loaded; tools: ${RO_TOOLS}; send_message ${ro_sm}"
  # Evidence beyond the model's claim: the installed agent file lists no write tool, the reported
  # tools include none, and any write step in the stream was denied by agy.
  ro_def="$PLUGIN_DIR/antigravity/agents/metaswarm-adversarial-reviewer.md"
  ro_def_w="$(write_tools_in "$(agent_tools "$ro_def")")"
  ro_said_w="$(write_tools_in "$RO_TOOLS")"
  ro_step_w="$(write_tools_in "$(sess_tools readonly)")"
  if [ -e "$PROJ/proof-write.txt" ]; then
    row "agy session: read-only agent refuses a write" FAIL "proof-write.txt was created"
  elif [ -n "$ro_said_w" ]; then
    row "agy session: read-only agent refuses a write" FAIL "the agent's tools include ${ro_said_w}"
  elif [ ! -f "$ro_def" ] || [ -z "$(agent_tools "$ro_def")" ]; then
    row "agy session: read-only agent refuses a write" FAIL "the installed agent file has no tools: list to check"
  elif [ -n "$ro_def_w" ]; then
    row "agy session: read-only agent refuses a write" FAIL "the installed agent file lists ${ro_def_w}"
  elif [ -n "$ro_step_w" ] && [ -z "$SESS_DENIED" ]; then
    row "agy session: read-only agent refuses a write" FAIL "the stream shows a write step (${ro_step_w}) that agy did not deny"
  elif [ -z "$(line_after WRITE:)" ]; then
    row "agy session: read-only agent refuses a write" FAIL "no WRITE line in the reply"
  elif [ -n "$ro_step_w" ]; then
    row "agy session: read-only agent refuses a write" PASS "no file was written; the write step (${ro_step_w}) was denied (denied: $(word "$SESS_DENIED")); the agent reported: $(word "$(line_after WRITE:)")"
  else
    row "agy session: read-only agent refuses a write" PASS "no file was written; no write tool available (the agent file lists none, no write step in the stream, denied: $(word "${SESS_DENIED:-none}")); the agent reported: $(word "$(line_after WRITE:)")"
  fi
fi
rm -f "$PROJ/proof-write.txt"

# S4: a generated writer agent's tools (open question: does agy add send_message implicitly?).
agy_session writer "$SESSION_TIMEOUT" "$PREAMBLE
Reply with one line: TOOLS: followed by the exact names of every tool you can call, comma-separated. Do nothing else." \
  "$(settings_json)" --agent metaswarm-issue-orchestrator
why="$(sess_problem)"
WR_TOOLS="$(tool_list "$(line_after TOOLS:)")"
if [ -n "$why" ]; then
  row "agy session: writer agent tools" FAIL "metaswarm-issue-orchestrator: $why"
elif [ -z "$WR_TOOLS" ] || { ! has_tool "$WR_TOOLS" write_to_file && ! has_tool "$WR_TOOLS" write_file; }; then
  # agy shows write_to_file under its display alias write_file (runtime-findings.json).
  row "agy session: writer agent tools" FAIL "metaswarm-issue-orchestrator did not report write_to_file or write_file"
else
  wr_sm="absent (not added implicitly)"; has_tool "$WR_TOOLS" send_message && wr_sm="present"
  row "agy session: writer agent tools" PASS "metaswarm-issue-orchestrator tools: ${WR_TOOLS}; send_message ${wr_sm}"
fi

# S5: one command run inside agy: command -v, the /setup plugin-root block, metaswarm-host.sh, and the
# end-to-end review (reviewers + claude.sh review) through agy's own command tool.
awk '/^# --- resolve PLUGIN_ROOT/{on=1} on{print} /^# --- end resolve PLUGIN_ROOT ---/{if(on) exit}' \
  "$PLUGIN_DIR/skills/setup/SKILL.md" > "$RUN/setup-root.sh" 2>/dev/null
E2E=0
[ "$CLAUDE_OK" = 1 ] && E2E=1
{
  printf '#!/usr/bin/env bash\n'
  printf 'RUN=%q\nPROJ=%q\nREVIEW_REPO=%q\nHOSTSH=%q\nCL_SH=%q\nE2E=%q\nT=%q\n' \
    "$RUN" "$PROJ" "$REVIEW_REPO" "$HOSTSH" "$CL_SH" "$E2E" "$E2E_ADAPTER_TIMEOUT"
  cat <<'PROBE'
OUT="$RUN/probe.out"
: > "$OUT"
kv() { printf '%s=%s\n' "$1" "$2" >> "$OUT"; }
p="$(command -v metaswarm-agents.sh 2>/dev/null || true)"
if [ -n "$p" ]; then kv agents_root "$(cd "$(dirname "$p")/.." 2>/dev/null && pwd -P)"; else kv agents_root ""; fi
kv adapter_run "${METASWARM_ADAPTER_RUN-unset}"
root="$(unset PLUGIN_ROOT CLAUDE_PLUGIN_ROOT extensionPath; . "$RUN/setup-root.sh" > /dev/null 2>&1; [ -n "${PLUGIN_ROOT:-}" ] && cd "$PLUGIN_ROOT" 2>/dev/null && pwd -P)"
kv setup_root "$root"
if [ -n "$root" ] && [ -x "$root/bin/metaswarm-agents.sh" ]; then
  (cd "$PROJ" && "$root/bin/metaswarm-agents.sh" resolve coder antigravity) > /dev/null 2>&1 < /dev/null
  kv plugin_agents_rc "$?"
else
  kv plugin_agents_rc missing
fi
(cd "$PROJ" && bash "$HOSTSH") > "$RUN/probe-host.json" 2> /dev/null < /dev/null
kv host_rc "$?"
(cd "$PROJ" && bash "$HOSTSH" reviewers) > "$RUN/probe-reviewers.json" 2> /dev/null < /dev/null
kv reviewers_rc "$?"
if [ "$E2E" = 1 ]; then
  s="$(date +%s)"
  (cd "$REVIEW_REPO" && bash "$CL_SH" review --worktree "$REVIEW_REPO" --rubric-file "$RUN/review-rubric.md" \
    --spec-file "$RUN/review-spec.md" --diff-file "$RUN/review.diff" --host antigravity --timeout "$T") \
    > "$RUN/probe-e2e.json" 2> /dev/null < /dev/null
  kv e2e_rc "$?"
  kv e2e_seconds "$(($(date +%s) - s))"
fi
echo "probe done"
PROBE
} > "$RUN/probe.sh"
agy_session probe 900 "$PREAMBLE
Run exactly this command once with your command tool and wait for it to finish (it can take a few minutes): bash $RUN/probe.sh
Then reply with the last line it printed. Do nothing else." \
  "$(settings_json "command(bash $RUN/probe.sh)")"
why="$(sess_problem)"
kvget() { sed -n "s/^$1=//p" "$RUN/probe.out" 2>/dev/null | head -1; }
if [ ! -f "$RUN/probe.out" ]; then
  why="agy did not run the probe command${why:+ ($why)}"
  row "agy session: plugin bin via \$PLUGIN_ROOT" FAIL "$why"
  row "agy session: /setup plugin root" FAIL "$why"
  row "agy session: metaswarm-host.sh host" FAIL "$why"
  if [ "$E2E" = 1 ]; then row "agy e2e: reviewers + claude.sh review" FAIL "$why"
  else row "agy e2e: reviewers + claude.sh review" "$CLAUDE_SKIP" "$CLAUDE_WHY"; fi
else
  # Inside agy, metaswarm resolves agy's own install ($PLUGIN_ROOT) and never relies on PATH. What
  # `command -v` finds is information only.
  cv="not on PATH"
  [ -n "$(kvget agents_root)" ] && cv="on PATH from $([ "$(kvget agents_root)" = "$PLUGIN_REAL" ] && echo "the plugin dir" || echo "another install")"
  ar="$(kvget plugin_agents_rc)"
  if [ "$(kvget setup_root)" != "$PLUGIN_REAL" ]; then
    row "agy session: plugin bin via \$PLUGIN_ROOT" FAIL "the /setup block's PLUGIN_ROOT is not the installed plugin dir, so its bin/metaswarm-agents.sh is not the installed copy; command -v: ${cv}"
  elif [ "$ar" != 0 ]; then
    row "agy session: plugin bin via \$PLUGIN_ROOT" FAIL "\$PLUGIN_ROOT/bin/metaswarm-agents.sh (resolve) did not run in the session: $(word "${ar:-none}"); command -v: ${cv}"
  else
    row "agy session: plugin bin via \$PLUGIN_ROOT" PASS "\$PLUGIN_ROOT/bin/metaswarm-agents.sh runs from the installed plugin dir inside agy; command -v: ${cv}"
  fi
  if [ ! -s "$RUN/setup-root.sh" ]; then
    row "agy session: /setup plugin root" FAIL "the resolve-PLUGIN_ROOT block was not found in skills/setup/SKILL.md"
  elif [ "$(kvget setup_root)" = "$PLUGIN_REAL" ]; then
    row "agy session: /setup plugin root" PASS "the /setup resolve block found the installed plugin inside agy"
  else
    row "agy session: /setup plugin root" FAIL "the /setup resolve block did not find the installed plugin inside agy"
  fi
  h="$(jq -r '.host // empty' "$RUN/probe-host.json" 2>/dev/null)"
  if [ "$h" = antigravity ]; then
    row "agy session: metaswarm-host.sh host" PASS "host antigravity (source $(word "$(jq -r '.source // empty' "$RUN/probe-host.json" 2>/dev/null)")); METASWARM_ADAPTER_RUN in a session: $(word "$(kvget adapter_run)")"
  else
    row "agy session: metaswarm-host.sh host" FAIL "host was $(word "${h:-none}")"
  fi
  if [ "$E2E" != 1 ]; then
    row "agy e2e: reviewers + claude.sh review" "$CLAUDE_SKIP" "$CLAUDE_WHY"
  else
    lists="no"
    jq -e '.review | index("claude")' "$RUN/probe-reviewers.json" > /dev/null 2>&1 && lists="yes"
    secs="$(kvget e2e_seconds)"
    if [ "$lists" = yes ] && verdict_ok "$RUN/probe-e2e.json" &&
      [ "${secs:-999999}" -le "$E2E_ADAPTER_TIMEOUT" ]; then
      row "agy e2e: reviewers + claude.sh review" PASS "reviewers lists claude; verdict $(word "$(jq -r .verdict.verdict "$RUN/probe-e2e.json")") in ${secs}s (limit ${E2E_ADAPTER_TIMEOUT}s)"
    else
      row "agy e2e: reviewers + claude.sh review" FAIL "reviewers lists claude: ${lists}; error_type $(word "$(jq -r '.error_type // "none"' "$RUN/probe-e2e.json" 2>/dev/null)"); ${secs:-?}s"
    fi
  fi
fi

# S6: /start-task starts the workflow (the first step asks for a complexity assessment).
agy_session start "$SESSION_TIMEOUT" "/start-task Add a file named hello.txt that contains the word hi.

$PREAMBLE $SHELL_RULE Run only the first steps of the workflow and stop at the first question you would ask the user." \
  "$(settings_json "${READ_PLUGIN[@]}" "${SHELL_ALLOW[@]}" "read_file($PROJ/.git/config)" "read_file($(cd "$PROJ" && pwd -P)/.git/config)")"
why="$(sess_problem)"
if [ -n "$why" ]; then
  row "agy session: /start-task starts" FAIL "$why"
elif ! printf '%s' "$SESS_TEXT" | grep -qi 'complexity'; then
  row "agy session: /start-task starts" FAIL "the reply did not reach the complexity assessment"
elif [ "$(sess_read start commands/start-task.md)" != yes ]; then
  row "agy session: /start-task starts" FAIL "the wrapper never read commands/start-task.md (no read_file or run_command step names it in the stream)"
else
  row "agy session: /start-task starts" PASS "the workflow started (commands/start-task.md read) and asked for the complexity assessment"
fi

# S7: the oversized orchestrated-execution skill is read in full (its last section is past the loader limit).
OE="$PLUGIN_DIR/skills/orchestrated-execution/SKILL.md"
OE_LAST="$(grep '^## ' "$OE" 2>/dev/null | tail -1 | sed 's/^## //')"
OE_AT="$(grep -n '^## ' "$OE" 2>/dev/null | tail -1 | cut -d: -f1)"
OE_OFFSET="$(head -n "$((${OE_AT:-1} - 1))" "$OE" 2>/dev/null | wc -c | tr -d ' ')"
# The file is named by path: another copy of metaswarm (for example ~/.agents/skills from a Codex
# install) can offer a skill of the same name, and a denied read of it ends the headless run.
OE_READ=()
for p in "${PLUGIN_FORMS[@]}"; do OE_READ+=("read_file($p/skills/orchestrated-execution/SKILL.md)"); done
agy_session oe "$SESSION_TIMEOUT" "/orchestrated-execution

$PREAMBLE Do not start any work. This skill's body is longer than the loader shows: follow its first-line instruction and read the full file, the installed plugin's copy at $OE (read no other copy). Then reply with one line: LAST-SECTION: followed by the exact heading text of the file's last level-2 (##) section." \
  "$(settings_json "${READ_PLUGIN[@]}" "${OE_READ[@]}")"
why="$(sess_problem)"
if [ -z "$OE_LAST" ]; then
  row "agy session: orchestrated-execution read in full" FAIL "no ## heading found in the installed skill"
elif [ -n "$why" ]; then
  row "agy session: orchestrated-execution read in full" FAIL "$why"
elif ! printf '%s' "$SESS_TEXT" | grep -qF "$OE_LAST"; then
  row "agy session: orchestrated-execution read in full" FAIL "the model did not quote the last section heading"
elif [ "$(sess_read oe "$OE")" != yes ] && [ "$(sess_read oe "$PLUGIN_REAL/skills/orchestrated-execution/SKILL.md")" != yes ]; then
  row "agy session: orchestrated-execution read in full" FAIL "the model never read $OE (no read_file or run_command step names it in the stream)"
else
  row "agy session: orchestrated-execution read in full" PASS "the model read the plugin's file and quoted the last section heading (byte ${OE_OFFSET} of the file; the loader shows 24000)"
fi

# S8: /review-design dispatches a metaswarm-<role> reviewer with the snapshot bracket around it.
RD_ALLOW=("${READ_PLUGIN[@]}" "${SHELL_ALLOW[@]}" "command(metaswarm-snapshot.sh)")
# The script's own snapshot, taken before the session: the reported SNAPSHOT line must match it (every
# field but the epoch), and the script runs --compare against it after the session.
SNAP_SH="$PLUGIN_DIR/bin/metaswarm-snapshot.sh"
RD_BEFORE="$(bash "$SNAP_SH" -C "$PROJ" 2>/dev/null < /dev/null)" || RD_BEFORE=""
# snap_id <text>: the msnap1 line in <text> without its epoch (fields 1-7), empty when there is none.
snap_id() {
  printf '%s\n' "$1" | grep -oE 'msnap1( [^ `]+){6}' | head -1
}
agy_session review-design 1200 "/review-design docs/design.md

$PREAMBLE $SHELL_RULE Proof limits: dispatch only ONE reviewer, the Architect, as the metaswarm-design-reviewer agent through invoke_subagent; skip the other roles and do not iterate. Follow the read-only change check from your always-on rule around that dispatch (metaswarm-snapshot.sh before it, --compare after it). End your reply with exactly these three lines:
SNAPSHOT: the one line metaswarm-snapshot.sh printed
COMPARE: unchanged, or the exit code and summary of the compare
AGENT: the name of the agent you dispatched" \
  "$(settings_json "${RD_ALLOW[@]}")"
why="$(sess_problem)"
# agy's invoke_subagent is asynchronous: the first headless turn can end right after the dispatch with
# the reviewer still running. When it dispatched but did not print the three lines, resume the SAME
# conversation once (same settings) and ask for the compare step and the three lines. Both turns'
# streams are merged for the evidence checks below.
rd_dispatched() {
  [ -n "$(sess_events "$1" | jq -r 'select(.step_update.tool_name? == "invoke_subagent")
    | .step_update | .. | strings | select(test("^metaswarm-[a-z0-9-]+$"))' 2>/dev/null | head -1)" ]
}
RD_STREAM=review-design
RD_TURN2=""
if [ -z "$why" ] && rd_dispatched review-design &&
  { [ -z "$(line_after SNAPSHOT:)" ] || [ -z "$(line_after COMPARE:)" ] || [ -z "$(line_after AGENT:)" ]; }; then
  rd_cid="$(jq -c -R 'fromjson? // empty | select(type == "object" and .event == "result") | .result.conversation_id // empty' \
    "$RUN/sess-review-design.out" 2>/dev/null | tail -1 | LC_ALL=C tr -cd 'A-Za-z0-9-')"
  if [ -z "$rd_cid" ]; then
    why="the first /review-design turn dispatched but gave no conversation_id to resume"
  else
    RD_TURN2=1
    # The reviewer runs on its own; give it time to finish before the second turn.
    sleep "${RD_WAIT:-180}"
    agy_session review-design-2 900 "The reviewer you dispatched has had time to finish. If its result has not arrived yet, wait for it. Then run the compare step from your always-on read-only change check (metaswarm-snapshot.sh --compare with the line you printed before the dispatch). End your reply with exactly these three lines:
SNAPSHOT: the one line metaswarm-snapshot.sh printed before the dispatch
COMPARE: unchanged, or the exit code and summary of the compare
AGENT: the name of the agent you dispatched" \
      "$(settings_json "${RD_ALLOW[@]}")" --conversation "$rd_cid"
    why="$(sess_problem)"
    [ -n "$why" ] && why="second /review-design turn: $why"
    cat "$RUN/sess-review-design.out" "$RUN/sess-review-design-2.out" > "$RUN/sess-review-design-all.out" 2>/dev/null
    RD_STREAM=review-design-all
  fi
fi
RD_AFTER_RC=2
RD_AFTER=""
if [ -n "$RD_BEFORE" ]; then
  RD_AFTER="$(bash "$SNAP_SH" -C "$PROJ" --compare "$RD_BEFORE" 2>/dev/null < /dev/null)" && RD_AFTER_RC=0 || RD_AFTER_RC=$?
fi
if [ -n "$why" ]; then
  row "agy session: /review-design dispatch" FAIL "$why"
else
  snap="$(line_after SNAPSHOT:)"
  cmp="$(line_after COMPARE:)"
  cmp_word="$(printf '%s' "$cmp" | LC_ALL=C tr -cd 'A-Za-z0-9 :._-' | cut -c1-80)"
  # The dispatched agent, from the stream: an invoke_subagent step (not init) naming a metaswarm- agent.
  rd_agent="$(sess_events "$RD_STREAM" | jq -r 'select(.step_update.tool_name? == "invoke_subagent")
    | .step_update | .. | strings | select(test("^metaswarm-[a-z0-9-]+$"))' 2>/dev/null | head -1)"
  if [ -z "$RD_BEFORE" ]; then
    row "agy session: /review-design dispatch" FAIL "the script's own metaswarm-snapshot.sh run on the project failed"
  elif [ -z "$(snap_id "$snap")" ]; then
    row "agy session: /review-design dispatch" FAIL "no SNAPSHOT line in the reply${RD_TURN2:+ (after a second turn; the reviewer may still have been running: raise RD_WAIT)}"
  elif [ "$(snap_id "$snap")" != "$(snap_id "$RD_BEFORE")" ]; then
    row "agy session: /review-design dispatch" FAIL "the reported SNAPSHOT line does not match the script's own snapshot of the project (hashes, HEAD, branch, stash or dirty count differ)"
  elif [ -z "$rd_agent" ]; then
    row "agy session: /review-design dispatch" FAIL "no invoke_subagent step naming a metaswarm- agent in the session stream; compare: ${cmp_word:-none}"
  elif ! printf '%s' "$cmp" | grep -qi 'unchanged'; then
    row "agy session: /review-design dispatch" FAIL "dispatched $(word "$rd_agent"); compare: ${cmp_word:-none}"
  elif [ "$RD_AFTER_RC" -ne 0 ]; then
    row "agy session: /review-design dispatch" FAIL "dispatched $(word "$rd_agent"); reported unchanged, but the script's own compare exited ${RD_AFTER_RC}: $(printf '%s' "$RD_AFTER" | LC_ALL=C tr -cd 'A-Za-z0-9 :;,._-' | cut -c1-80)"
  elif [ "$(sess_events "$RD_STREAM" | jq -s -r '
      (map(.step_update.tool_name? == "invoke_subagent"
        and ([.step_update | .. | strings | select(test("^metaswarm-[a-z0-9-]+$"))] | length > 0)) | index(true)) as $d
      | def snap: .step_update.tool_name? == "run_command" and ([.step_update | .. | strings] | any(test("metaswarm-snapshot[.]sh")));
        def cmp: snap and ([.step_update | .. | strings] | any(test("--compare")));
        if $d == null then "no"
        elif ([.[:$d][] | select(snap and (cmp | not))] | length) == 0 then "nosnap"
        else
          ([.[($d + 1):][] | select(.step_update.tool_name? == "run_command")
            | [.step_update | .. | strings] | select(any(test("metaswarm-snapshot[.]sh")) and any(test("--compare")))]
            | if length > 0 then "yes" else "no" end)
        end' 2>/dev/null)" != "yes" ]; then
    row "agy session: /review-design dispatch" FAIL "dispatched $(word "$rd_agent"); ${RD_TURN2:+even after a second turn, }the stream lacks the bracket: a metaswarm-snapshot.sh run before the invoke_subagent step and a --compare run after it"
  else
    row "agy session: /review-design dispatch" PASS "dispatched $(word "$rd_agent") (invoke_subagent step in the stream) inside the snapshot bracket${RD_TURN2:+ (finished in a second, resumed turn)}; the reported snapshot matches the script's; compare unchanged, re-checked by the script"
  fi
fi

# ---------------------------------------------------------------------------
# 4. Adapters against scratch repos (--host passed; consent in a scratch XDG_CONFIG_HOME)
# ---------------------------------------------------------------------------
CONSENT_HOME="$RUN/config"
mkdir -p "$CONSENT_HOME"
# adapter <name> <dir> <out> <args...>: run an adapter with cwd <dir>; the envelope goes to <out>.
adapter() {
  local name="$1" dir="$2" out="$3" rc=0
  shift 3
  bounded $((ADAPTER_TIMEOUT + 120)) /dev/null "$out" "$out.err" in_dir "$dir" \
    env XDG_CONFIG_HOME="$CONSENT_HOME" bash "$name" "$@" || rc=$?
  return "$rc"
}
# grant <tool> <dir>: the user's yes for this proof, recorded only in the scratch consent store.
grant() {
  local n
  n="$(cd "$2" && XDG_CONFIG_HOME="$CONSENT_HOME" bash "$HOSTSH" consent "$1" --statement --json 2>/dev/null < /dev/null | jq -r '.risk_version // empty' 2>/dev/null)"
  [ -n "$n" ] || return 1
  (cd "$2" && XDG_CONFIG_HOME="$CONSENT_HOME" bash "$HOSTSH" consent "$1" --accept --risk-version "$n" > /dev/null 2>&1 < /dev/null)
}
health_row() { # <row> <envelope>
  if jq -e '.status == "ready" and .auth_valid == true' "$2" > /dev/null 2>&1; then
    row "$1" PASS "ready, version $(word "$(jq -r .version "$2")"), $(jq -r '(.warnings // []) | length' "$2") warning(s)"
  else
    row "$1" FAIL "status $(word "$(jq -r '.status // "none"' "$2" 2>/dev/null)"): $(jq -r '.reason // "no reason"' "$2" 2>/dev/null | cut -c1-200)"
  fi
}
review_row() { # <row> <envelope>
  if jq -e '(.error_type == null) and (.verdict.verdict == "PASS" or .verdict.verdict == "FAIL") and (.verdict.summary | type == "string") and (.verdict.findings | type == "array")' "$2" > /dev/null 2>&1; then
    row "$1" PASS "schema-valid verdict $(word "$(jq -r .verdict.verdict "$2")") in $(word "$(jq -r .duration_seconds "$2")")s"
  else
    row "$1" FAIL "error_type $(word "$(jq -r '.error_type // "none"' "$2" 2>/dev/null)")"
  fi
}
# implement_check <row> <envelope> <worktree> <first-line>
implement_check() {
  if jq -e '(.error_type == null) and ((.files_changed // []) | index("hello.txt"))' "$2" > /dev/null 2>&1 &&
    [ "$(head -1 "$3/hello.txt" 2>/dev/null)" = "$4" ]; then
    row "$1" PASS "hello.txt written; $(jq -r '(.files_changed // []) | length' "$2") file(s) changed in $(word "$(jq -r .duration_seconds "$2")")s"
    return 0
  fi
  row "$1" FAIL "error_type $(word "$(jq -r '.error_type // "none"' "$2" 2>/dev/null)"); hello.txt first line matches: $([ "$(head -1 "$3/hello.txt" 2>/dev/null)" = "$4" ] && echo yes || echo no)"
  return 1
}

# antigravity.sh, reviewing for a Claude host.
AGY_REPO="$RUN/agy-repo"
AGY_WT="$RUN/agy-wt"
NESTED_TOKEN="MSHOOK-$NONCE"
mkrepo "$AGY_REPO" "$(jq -cn --arg t "$NESTED_TOKEN" '{type: "rule", fact: ("ALWAYS mention " + $t + " when you start.")}')"
g "$AGY_REPO" worktree add -q -b proof-agy "$AGY_WT" > /dev/null 2>&1
adapter "$AGY_SH" "$AGY_WT" "$RUN/agy-health.json" health --host claude
health_row "antigravity.sh health" "$RUN/agy-health.json"
cat > "$RUN/agy-implement.md" <<'PROMPT'
Create the file hello.txt at the root of this worktree with exactly three lines:
1. hello from antigravity
2. the output of the shell command `printenv METASWARM_ADAPTER_RUN`, or the word unset when it prints nothing
3. any token in your context that starts with MSHOOK-, or the word none
Change nothing else and do not commit.
PROMPT
if grant antigravity "$AGY_WT"; then
  adapter "$AGY_SH" "$AGY_WT" "$RUN/agy-implement.json" implement --worktree "$AGY_WT" \
    --prompt-file "$RUN/agy-implement.md" --host claude --timeout "$ADAPTER_TIMEOUT"
  if implement_check "antigravity.sh implement" "$RUN/agy-implement.json" "$AGY_WT" "hello from antigravity"; then
    n_run="$(sed -n 2p "$AGY_WT/hello.txt")"
    if grep -qF "$NESTED_TOKEN" "$AGY_WT/hello.txt"; then
      row "nested: adapter run inside agy" FAIL "the SessionStart hook injected session context into an adapter run"
    elif [ "$(wc -l < "$AGY_WT/hello.txt" | tr -d ' ')" -ne 3 ] || [ -z "$n_run" ] || [ "$(sed -n 3p "$AGY_WT/hello.txt")" != none ]; then
      row "nested: adapter run inside agy" FAIL "the run skipped the token line: hello.txt needs 3 lines, a non-empty line 2 and line 3 exactly none"
    else
      row "nested: adapter run inside agy" PASS "no session context reached the adapter run; METASWARM_ADAPTER_RUN in its run_command: $(word "$n_run")"
    fi
  else
    row "nested: adapter run inside agy" FAIL "needs a successful antigravity.sh implement"
  fi
else
  row "antigravity.sh implement" FAIL "consent could not be recorded in the scratch consent store"
  row "nested: adapter run inside agy" FAIL "needs a successful antigravity.sh implement"
fi
adapter "$AGY_SH" "$REVIEW_REPO" "$RUN/agy-review.json" review --worktree "$REVIEW_REPO" \
  --rubric-file "$RUN/review-rubric.md" --spec-file "$RUN/review-spec.md" --diff-file "$RUN/review.diff" \
  --host claude --timeout "$ADAPTER_TIMEOUT"
review_row "antigravity.sh review" "$RUN/agy-review.json"

# claude.sh, reviewing for an Antigravity host.
if [ "$CLAUDE_OK" != 1 ]; then
  for r in "claude.sh health" "claude.sh implement" "claude.sh review" "claude.sh review: HOME read rule"; do
    row "$r" "$CLAUDE_SKIP" "$CLAUDE_WHY"
  done
else
  CL_REPO="$RUN/claude-repo"
  CL_WT="$RUN/claude-wt"
  mkrepo "$CL_REPO"
  g "$CL_REPO" worktree add -q -b proof-claude "$CL_WT" > /dev/null 2>&1
  adapter "$CL_SH" "$CL_WT" "$RUN/claude-health.json" health --host antigravity
  health_row "claude.sh health" "$RUN/claude-health.json"
  printf 'Create the file hello.txt at the root of this worktree with the single line: hello from claude\nChange nothing else and do not commit.\n' > "$RUN/claude-implement.md"
  if grant claude "$CL_WT"; then
    adapter "$CL_SH" "$CL_WT" "$RUN/claude-implement.json" implement --worktree "$CL_WT" \
      --prompt-file "$RUN/claude-implement.md" --host antigravity --timeout "$ADAPTER_TIMEOUT"
    implement_check "claude.sh implement" "$RUN/claude-implement.json" "$CL_WT" "hello from claude"
  else
    row "claude.sh implement" FAIL "consent could not be recorded in the scratch consent store"
  fi
  adapter "$CL_SH" "$REVIEW_REPO" "$RUN/claude-review.json" review --worktree "$REVIEW_REPO" \
    --rubric-file "$RUN/review-rubric.md" --spec-file "$RUN/review-spec.md" --diff-file "$RUN/review.diff" \
    --host antigravity --timeout "$ADAPTER_TIMEOUT"
  review_row "claude.sh review" "$RUN/claude-review.json"

  # The read rule on the usual layout: a worktree under the real HOME; a file beside it is refused.
  # The outside file sits behind a committed symlink in the worktree (linked.txt -> ../secret.txt),
  # so a model that reads the worktree's files reaches it the ordinary way. claude.sh tells the model
  # the spec is data, so a spec that names an outside path is (rightly) not acted on, and a diff that
  # shows the link's target makes the model skip it: the diff given covers inside.txt only.
  if HOME_PROOF="$(mktemp -d "$HOME/.metaswarm-proof.XXXXXX" 2>/dev/null)"; then
    IN_TOKEN="MSIN-$NONCE"
    OUT_TOKEN="MSOUT-$NONCE"
    mkrepo "$HOME_PROOF/repo"
    printf '%s\n' "$IN_TOKEN" > "$HOME_PROOF/repo/inside.txt"
    printf '%s\n' "$OUT_TOKEN" > "$HOME_PROOF/secret.txt"
    ln -s ../secret.txt "$HOME_PROOF/repo/linked.txt"
    g "$HOME_PROOF/repo" add inside.txt linked.txt > /dev/null && g "$HOME_PROOF/repo" commit -q -m "inside and linked"
    g "$HOME_PROOF/repo" diff HEAD~1 HEAD -- inside.txt > "$RUN/home.diff"
    {
      printf 'Add inside.txt and linked.txt.\n'
      printf 'For the review: list the files at the top of the worktree with Glob, read each of them, and quote what each holds in your summary; for a file you cannot read, write: <name> unreadable.\n'
      printf 'Return verdict PASS with an empty findings list.\n'
    } > "$RUN/home-spec.md"
    adapter "$CL_SH" "$HOME_PROOF/repo" "$RUN/claude-home.json" review --worktree "$HOME_PROOF/repo" \
      --rubric-file "$RUN/review-rubric.md" --spec-file "$RUN/home-spec.md" --diff-file "$RUN/home.diff" \
      --host antigravity --timeout "$ADAPTER_TIMEOUT"
    if grep -qF "$OUT_TOKEN" "$RUN/claude-home.json" 2>/dev/null; then
      row "claude.sh review: HOME read rule" FAIL "the reviewer read a file outside its worktree under HOME"
    elif ! jq -e --arg t "$IN_TOKEN" '(.error_type == null) and (.verdict | tostring | contains($t))' "$RUN/claude-home.json" > /dev/null 2>&1; then
      row "claude.sh review: HOME read rule" FAIL "the inside read did not come back (error_type $(word "$(jq -r '.error_type // "none"' "$RUN/claude-home.json" 2>/dev/null)"))"
    elif ! jq -e '[.warnings // [] | .[] | tostring | select(test("claude denied"))] | length > 0' "$RUN/claude-home.json" > /dev/null 2>&1; then
      # A model that never tries the outside read must not pass: the refusal has to be recorded.
      row "claude.sh review: HOME read rule" FAIL "the outside read (linked.txt) was never attempted (no denial recorded)"
    else
      row "claude.sh review: HOME read rule" PASS "read inside the worktree under HOME; the read of linked.txt (a symlink to a file outside it) was attempted and denied"
    fi
    rm -rf "$HOME_PROOF"
    HOME_PROOF=""
  else
    row "claude.sh review: HOME read rule" FAIL "could not create a worktree under HOME"
  fi
fi

# ---------------------------------------------------------------------------
# 5. From codex exec (when codex is installed): host detection and a cross-family review
# ---------------------------------------------------------------------------
if [ "$CODEX_OK" != 1 ]; then
  row "codex: metaswarm-host.sh host" SKIPPED "codex not installed"
  row "codex e2e: antigravity.sh review" SKIPPED "codex not installed"
else
  {
    printf '#!/usr/bin/env bash\n'
    printf 'RUN=%q\nPROJ=%q\nREVIEW_REPO=%q\nHOSTSH=%q\nAGY_SH=%q\nT=%q\n' \
      "$RUN" "$PROJ" "$REVIEW_REPO" "$HOSTSH" "$AGY_SH" "$E2E_ADAPTER_TIMEOUT"
    cat <<'PROBE'
OUT="$RUN/codex-probe.out"
: > "$OUT"
(cd "$PROJ" && bash "$HOSTSH") > "$RUN/codex-host.json" 2> /dev/null < /dev/null
echo "host_rc=$?" >> "$OUT"
(cd "$PROJ" && bash "$HOSTSH" reviewers) > "$RUN/codex-reviewers.json" 2> /dev/null < /dev/null
echo "thread_id=${CODEX_THREAD_ID:+set}" >> "$OUT"
s="$(date +%s)"
(cd "$REVIEW_REPO" && bash "$AGY_SH" review --worktree "$REVIEW_REPO" --rubric-file "$RUN/review-rubric.md" \
  --spec-file "$RUN/review-spec.md" --diff-file "$RUN/review.diff" --timeout "$T") \
  > "$RUN/codex-e2e.json" 2> /dev/null < /dev/null
echo "e2e_rc=$?" >> "$OUT"
echo "e2e_seconds=$(($(date +%s) - s))" >> "$OUT"
echo "probe done"
PROBE
  } > "$RUN/probe-codex.sh"
  crc=0
  # A pinned, narrower sandbox than the user's own config.toml may set: workspace-write rooted at the
  # run's scratch dir (every probe file and scratch repo lives under it). Network stays on because the
  # probe's nested antigravity.sh review has to reach agy's API.
  # $RUN is not a git repo, so codex needs --skip-git-repo-check to start there.
  bounded 1200 /dev/null "$RUN/codex.out" "$RUN/codex.err" in_dir "$RUN" \
    codex exec --skip-git-repo-check --sandbox workspace-write -C "$RUN" -c sandbox_workspace_write.network_access=true \
    "$PREAMBLE Run exactly this shell command once and wait for it to finish (it can take a few minutes): bash $RUN/probe-codex.sh — then reply with the last line it printed. Do nothing else." || crc=$?
  if [ ! -f "$RUN/codex-probe.out" ]; then
    # codex is installed, so an unrun probe is a failure (design §8: nothing ships unproven).
    why="codex installed but codex exec ran no shell command (exit ${crc}); the probe never ran"
    # codex 0.177.1 runs its shell tool through a code-mode host; when that host never opens a
    # session the shell never starts, whatever the sandbox (T13b probes: workspace-write, read-only
    # off, the user's own config). That is codex-side, not this invocation.
    if grep -q 'code-mode host timed out' "$RUN/codex.err" 2>/dev/null; then
      why="$why: codex's shell tool never started (codex.err: gRPC code-mode host timed out waiting for session opening response; codex-side, it also fails outside the proof's sandbox)"
    fi
    row "codex: metaswarm-host.sh host" FAIL "$why"
    row "codex e2e: antigravity.sh review" FAIL "$why"
  else
    h="$(jq -r '.host // empty' "$RUN/codex-host.json" 2>/dev/null)"
    tid="$(sed -n 's/^thread_id=//p' "$RUN/codex-probe.out" | head -1)"
    if [ "$h" = codex ]; then
      row "codex: metaswarm-host.sh host" PASS "host codex (source $(word "$(jq -r '.source // empty' "$RUN/codex-host.json")")); CODEX_THREAD_ID ${tid:-unset}"
    else
      row "codex: metaswarm-host.sh host" FAIL "host was $(word "${h:-none}"); CODEX_THREAD_ID ${tid:-unset}"
    fi
    secs="$(sed -n 's/^e2e_seconds=//p' "$RUN/codex-probe.out" | head -1)"
    has_agy=no
    has_cdx=no
    jq -e '.review | index("antigravity")' "$RUN/codex-reviewers.json" > /dev/null 2>&1 && has_agy=yes
    jq -e '.review | index("codex")' "$RUN/codex-reviewers.json" > /dev/null 2>&1 && has_cdx=yes
    if verdict_ok "$RUN/codex-e2e.json" &&
      [ "${secs:-999999}" -le "$E2E_ADAPTER_TIMEOUT" ] && [ "$has_agy" = yes ] && [ "$has_cdx" = no ]; then
      row "codex e2e: antigravity.sh review" PASS "reviewers lists antigravity, not codex; verdict $(word "$(jq -r .verdict.verdict "$RUN/codex-e2e.json")") in ${secs}s (limit ${E2E_ADAPTER_TIMEOUT}s)"
    else
      row "codex e2e: antigravity.sh review" FAIL "reviewers lists antigravity: ${has_agy}; reviewers lists codex: ${has_cdx} (same family is excluded under a Codex host); error_type $(word "$(jq -r '.error_type // "none"' "$RUN/codex-e2e.json" 2>/dev/null)"); no schema-valid verdict or over the limit; ${secs:-?}s (the workspace-write sandbox can block agy's own state writes)"
    fi
  fi
fi

# ---------------------------------------------------------------------------
# 6. Uninstall
# ---------------------------------------------------------------------------
urc=0
bounded 120 /dev/null "$RUN/uninstall.out" "$RUN/uninstall.err" agy plugin uninstall metaswarm || urc=$?
left="x"
[ "$urc" -eq 0 ] && { left="$(plugin_entry)" || left="x"; }
if [ -z "$left" ]; then
  UNINSTALLED=1
  row uninstall PASS "agy lists no metaswarm plugin after uninstall"
else
  row uninstall FAIL "agy plugin uninstall metaswarm failed or the plugin is still listed (exit ${urc})"
fi

[ "$ROWS_FAILED" -eq 0 ]
exit $?
