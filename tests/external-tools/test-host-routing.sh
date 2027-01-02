#!/usr/bin/env bash
# tests/external-tools/test-host-routing.sh
# bin/metaswarm-host.sh (#137): host resolution (C13), the family map, the agy/claude tested
# version ranges and the only shell reader of .metaswarm/external-tools.yaml.
# Sections: resolve, family, ranges, config (T2); consent, reviewers (T3).
#
# Host-neutral: ms_neutral_env clears every host signal and points HOME/XDG at temp dirs, and
# every run gets a PATH that holds only the tools the resolver needs plus the fakes, so the
# result does not depend on the CLI that launched the suite or on a real agy/claude install.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
HOSTSH="$REPO_ROOT/bin/metaswarm-host.sh"
# The same path as the resolver prints it inside a command to run (shell-quoted).
printf -v HOSTSH_Q '%q' "$HOSTSH"
PASS=0
FAIL=0
TMP_BASE="$(cd "$(mktemp -d)" && pwd -P)"
# bash 3.2 exits with the EXIT trap's status (0) when `set -u` aborts the script,
# so a crash would look like a pass. DONE is set only after the summary runs.
DONE=0
trap 'rm -rf "${TMP_BASE:?}" "${MS_NEUTRAL_ROOT:-/nonexistent-ms-neutral}"; [ "$DONE" = 1 ] || { echo "ABORTED before summary" >&2; exit 1; }' EXIT

pass() { PASS=$((PASS + 1)); echo "  PASS: $1"; }
fail() { FAIL=$((FAIL + 1)); echo "  FAIL: $1"; }
check() { if [ "$2" = "0" ]; then pass "$1"; else fail "$1"; fi; }

# shellcheck source=tests/external-tools/helpers.sh
. "$SCRIPT_DIR/helpers.sh"
ms_neutral_env

# --- hermetic PATH: only the tools the resolver and the fakes need (no real agy/claude) ---
TOOLS="$TMP_BASE/tools"
mkdir -p "$TOOLS"
for t in bash env jq git awk sed tr wc cat dirname basename readlink mktemp rm sleep head grep mkdir chmod mv; do
  p="$(command -v "$t")" || { echo "missing tool: $t" >&2; exit 1; }
  ln -s "$p" "$TOOLS/$t"
done
NOJQ="$TMP_BASE/tools-nojq"
mkdir -p "$NOJQ"
for t in "$TOOLS"/*; do
  [ "$(basename "$t")" = jq ] || ln -s "$(readlink "$t")" "$NOJQ/$(basename "$t")"
done
FAKES="$TMP_BASE/fakes"
mkdir -p "$FAKES"
make_fake_agy "$FAKES"
make_fake_claude "$FAKES"
export FAKE_LOG="$TMP_BASE/fakelog"

RUNPATH="$TOOLS"
CWD="$TMP_BASE/cwd"       # not a git repository
mkdir -p "$CWD"
SENTINEL="$TMP_BASE/SENTINEL"
export SENTINEL

# run_host <args...>: runs the resolver in $CWD with PATH=$RUNPATH; sets OUT, ERR, RC.
run_host() {
  RC=0
  OUT="$(cd "$CWD" && PATH="$RUNPATH" "$BASH" "$HOSTSH" "$@" 2>"$TMP_BASE/err")" || RC=$?
  ERR="$(cat "$TMP_BASE/err")"
}
j() { printf '%s' "$OUT" | jq -r "$1" 2>/dev/null; }
# one_json_line: stdout is exactly one line and it parses as a JSON object.
one_json_line() {
  [ "$(printf '%s\n' "$OUT" | wc -l | tr -d ' ')" = 1 ] && printf '%s' "$OUT" | jq -e 'type == "object"' >/dev/null 2>&1
}
UNKNOWN_WARNING='metaswarm could not detect its host; set METASWARM_HOST or pass --host (claude|codex|antigravity|gemini|pi)'

echo "== resolve"

ANTIGRAVITY_AGENT=1 CLAUDECODE=1 run_host
[ "$RC" = 0 ] && [ "$(j .host)" = antigravity ] && [ "$(j .source)" = env:ANTIGRAVITY_AGENT ]
check "ANTIGRAVITY_AGENT and CLAUDECODE both set → antigravity" $?
[ "$(j .family)" = google ] && [ "$(j '.warnings | length')" = 0 ] && one_json_line
check "antigravity: family google, no warnings, one JSON line" $?
[ "$(j 'keys | join(",")')" = "family,host,source,warnings" ]
check "resolve prints exactly the keys host, family, source, warnings" $?

ANTIGRAVITY_AGENT=1 run_host --host codex
[ "$RC" = 0 ] && [ "$(j .host)" = antigravity ] && [ "$(j .source)" = env:ANTIGRAVITY_AGENT ] &&
  [ "$(j '.warnings[0]')" = "ANTIGRAVITY_AGENT overrides --host codex" ]
check "ANTIGRAVITY_AGENT=1 --host codex → antigravity with an 'overrides' warning" $?

ANTIGRAVITY_AGENT=1 METASWARM_HOST=claude run_host
[ "$RC" = 0 ] && [ "$(j .host)" = antigravity ] && [ "$(j '.warnings[0]')" = "ANTIGRAVITY_AGENT overrides METASWARM_HOST=claude" ]
check "ANTIGRAVITY_AGENT=1 METASWARM_HOST=claude → antigravity with an 'overrides' warning" $?

ANTIGRAVITY_AGENT=1 METASWARM_HOST=antigravity run_host --host antigravity
[ "$RC" = 0 ] && [ "$(j .host)" = antigravity ] && [ "$(j '.warnings | length')" = 0 ]
check "ANTIGRAVITY_AGENT with --host antigravity → no warning" $?

run_host --host bogus
[ "$RC" = 2 ] && [ -z "$OUT" ] && printf '%s' "$ERR" | grep -q "usage: $HOSTSH"
check "--host bogus → exit 2, no stdout, usage naming the resolver's absolute path" $?

ANTIGRAVITY_AGENT=1 run_host --host bogus
[ "$RC" = 2 ] && [ -z "$OUT" ]
check "--host bogus is refused even when ANTIGRAVITY_AGENT is set" $?

run_host --host
[ "$RC" = 2 ] && [ -z "$OUT" ]
check "--host without a value → exit 2" $?

run_host --host unknown
[ "$RC" = 2 ] && [ -z "$OUT" ]
check "--host unknown → exit 2 (unknown is a result, not a choice)" $?

run_host --host 'co$(touch "$SENTINEL")dex'
[ "$RC" = 2 ] && [ ! -e "$SENTINEL" ] && ! printf '%s' "$ERR" | grep -q 'touch'
check "hostile --host value is refused, not echoed, and runs nothing" $?

METASWARM_HOST=bogus CLAUDECODE=1 run_host
[ "$RC" = 0 ] && [ "$(j .host)" = claude ] && [ "$(j .source)" = env:CLAUDECODE ] &&
  [ "$(j '.warnings | length')" = 1 ] && j '.warnings[0]' | grep -q 'METASWARM_HOST'
check "METASWARM_HOST=bogus CLAUDECODE=1 → claude with a warning" $?

METASWARM_HOST='$(touch "$SENTINEL"); `id`' run_host
[ "$RC" = 0 ] && [ "$(j .host)" = unknown ] && [ ! -e "$SENTINEL" ] && ! printf '%s%s' "$OUT" "$ERR" | grep -q 'touch'
check "hostile METASWARM_HOST is ignored, not echoed, and runs nothing" $?

run_host --host gemini
[ "$RC" = 0 ] && [ "$(j .host)" = gemini ] && [ "$(j .family)" = google ] && [ "$(j .source)" = flag ]
check "--host gemini → family google, source flag" $?

METASWARM_HOST=claude CLAUDECODE=1 run_host --host codex
[ "$RC" = 0 ] && [ "$(j .host)" = codex ] && [ "$(j .family)" = openai ] && [ "$(j .source)" = flag ]
check "--host beats METASWARM_HOST and CLAUDECODE" $?

METASWARM_HOST=codex CLAUDECODE=1 run_host
[ "$RC" = 0 ] && [ "$(j .host)" = codex ] && [ "$(j .source)" = env:METASWARM_HOST ] && [ "$(j '.warnings | length')" = 0 ]
check "METASWARM_HOST=codex beats CLAUDECODE" $?

NSIG=0
for sig in $(findings '.host_signals.codex // [] | .[]'); do
  NSIG=$((NSIG + 1))
  RC=0
  OUT="$(cd "$CWD" && env "$sig=x" CLAUDECODE=1 PATH="$RUNPATH" "$BASH" "$HOSTSH" 2>/dev/null)" || RC=$?
  [ "$RC" = 0 ] && [ "$(j .host)" = codex ] && [ "$(j .family)" = openai ] && [ "$(j .source)" = env:CODEX ]
  check "Codex signal $sig (with CLAUDECODE=1) → codex, source env:CODEX" $?
done
[ "$NSIG" -ge 1 ]
check "runtime findings name at least one Codex signal" $?

# No Gemini signal is verified (findings .host_signals.gemini is null), so none may resolve gemini.
[ "$(findings '.host_signals.gemini')" = null ] && GEMINI_CLI=1 run_host && [ "$(j .host)" = unknown ]
check "no verified Gemini signal: GEMINI_CLI=1 alone does not resolve gemini" $?

CLAUDECODE=1 run_host
[ "$RC" = 0 ] && [ "$(j .host)" = claude ] && [ "$(j .family)" = anthropic ] && [ "$(j .source)" = env:CLAUDECODE ]
check "CLAUDECODE=1 → claude, family anthropic" $?

CLAUDECODE=0 run_host
[ "$RC" = 0 ] && [ "$(j .host)" = unknown ]
check "CLAUDECODE=0 is not a Claude signal" $?

run_host
[ "$RC" = 0 ] && [ "$(j .host)" = unknown ] && [ "$(j .family)" = anthropic ] && [ "$(j .source)" = none ] &&
  [ "$(j '.warnings | length')" = 1 ] && [ "$(j '.warnings[0]')" = "$UNKNOWN_WARNING" ] && one_json_line
check "nothing set → unknown, family anthropic, the exact unknown warning" $?

run_host family codex --host claude
[ "$RC" = 0 ] && [ "$(j .tool)" = codex ] && [ "$(j .family)" = openai ]
check "--host is accepted after a subcommand (family codex --host claude)" $?

run_host --host claude family codex
[ "$RC" = 0 ] && [ "$(j .family)" = openai ]
check "--host is accepted before a subcommand" $?

run_host family codex --host bogus
[ "$RC" = 2 ] && [ -z "$OUT" ]
check "an invalid --host after a subcommand → exit 2" $?

run_host frobnicate
[ "$RC" = 2 ] && [ -z "$OUT" ]
check "unknown subcommand → exit 2" $?

run_host ""
[ "$RC" = 2 ] && [ -z "$OUT" ]
check "an empty subcommand → exit 2" $?

run_host --help
[ "$RC" = 0 ] && [ -z "$OUT" ] && printf '%s' "$ERR" | grep -q "usage: $HOSTSH"
check "--help prints the usage on stderr and exits 0" $?

run_host --config "$TMP_BASE/x.yaml"
[ "$RC" = 2 ] && [ -z "$OUT" ]
check "--config without the config subcommand → exit 2" $?

run_host --bogus-flag
[ "$RC" = 2 ] && [ -z "$OUT" ]
check "unknown option → exit 2" $?

RUNPATH="$NOJQ" run_host
RC1="$RC"; E1="$ERR"; O1="$OUT"
RUNPATH="$NOJQ" run_host family codex
[ "$RC1" = 2 ] && [ -z "$O1" ] && printf '%s' "$E1" | grep -q 'jq not found' &&
  [ "$RC" = 2 ] && [ -z "$OUT" ] && printf '%s' "$ERR" | grep -q 'jq not found'
check "without jq every subcommand exits 2 with 'jq not found'" $?

echo "== family"

for pair in claude:anthropic codex:openai antigravity:google gemini:google; do
  run_host family "${pair%%:*}"
  [ "$RC" = 0 ] && [ "$(j .tool)" = "${pair%%:*}" ] && [ "$(j .family)" = "${pair##*:}" ] &&
    [ "$(j 'keys | join(",")')" = "family,tool" ] && one_json_line
  check "family ${pair%%:*} → ${pair##*:}" $?
done

run_host family host
[ "$RC" = 2 ] && [ -z "$OUT" ]
check "family host → exit 2" $?
run_host family unknown
[ "$RC" = 2 ] && [ -z "$OUT" ]
check "family unknown → exit 2" $?
run_host family
[ "$RC" = 2 ] && [ -z "$OUT" ]
check "family without a tool → exit 2" $?
run_host family codex extra
[ "$RC" = 2 ] && [ -z "$OUT" ]
check "family with an extra argument → exit 2" $?

echo "== ranges"

# range_row <subcommand> <env var> <version> <want rc> <want in_range> <want installed>
range_row() {
  RC=0
  OUT="$(cd "$CWD" && env "$2=$3" PATH="$FAKES:$TOOLS" "$BASH" "$HOSTSH" "$1" 2>/dev/null)" || RC=$?
  [ "$RC" = "$4" ] && [ "$(j .in_range)" = "$5" ] && [ "$(j '.installed | tojson')" = "$6" ] && one_json_line
  check "$1 with $3 → exit $4, in_range $5, installed $6" $?
}
range_row agy-range FAKE_AGY_VERSION 1.5.21 1 false '"1.5.21"'
range_row agy-range FAKE_AGY_VERSION 1.5.22 0 true '"1.5.22"'
range_row agy-range FAKE_AGY_VERSION 1.5.99 0 true '"1.5.99"'
range_row agy-range FAKE_AGY_VERSION 1.5.100 0 true '"1.5.100"'
range_row agy-range FAKE_AGY_VERSION 1.5.9 1 false '"1.5.9"'
range_row agy-range FAKE_AGY_VERSION 1.4.99 1 false '"1.4.99"'
range_row agy-range FAKE_AGY_VERSION 1.6.0 1 false '"1.6.0"'
range_row agy-range FAKE_AGY_VERSION 1.10.0 1 false '"1.10.0"'
range_row agy-range FAKE_AGY_VERSION 2.0.0 1 false '"2.0.0"'
range_row agy-range FAKE_AGY_VERSION 0.9.99 1 false '"0.9.99"'
range_row agy-range FAKE_AGY_VERSION banana 1 false null
range_row agy-range FAKE_AGY_VERSION 1.5 1 false null
range_row agy-range FAKE_AGY_VERSION 1.5.99999999999999999999 1 false null
range_row claude-range FAKE_CLAUDE_VERSION 2.1.301 1 false '"2.1.301"'
range_row claude-range FAKE_CLAUDE_VERSION 2.1.302 0 true '"2.1.302"'
range_row claude-range FAKE_CLAUDE_VERSION 2.1.345 0 true '"2.1.345"'
range_row claude-range FAKE_CLAUDE_VERSION 2.2.0 1 false '"2.2.0"'
range_row claude-range FAKE_CLAUDE_VERSION 3.0.0 1 false '"3.0.0"'
range_row claude-range FAKE_CLAUDE_VERSION banana 1 false null

RUNPATH="$FAKES:$TOOLS" FAKE_AGY_VERSION=1.5.28 run_host agy-range
[ "$(j .min)" = 1.5.22 ] && [ "$(j .max_minor)" = 1.5 ] && [ "$(j 'keys | join(",")')" = "in_range,installed,max_minor,min" ]
check "agy-range reports min 1.5.22 and max_minor 1.5" $?
RUNPATH="$FAKES:$TOOLS" FAKE_CLAUDE_VERSION=2.1.345 run_host claude-range
[ "$(j .min)" = 2.1.302 ] && [ "$(j .max_minor)" = 2.1 ] && [ "$(j 'keys | join(",")')" = "in_range,installed,max_minor,min" ]
check "claude-range reports min 2.1.302 and max_minor 2.1" $?

run_host agy-range
[ "$RC" = 1 ] && [ "$(j '.installed | tojson')" = null ] && [ "$(j .in_range)" = false ] && one_json_line
check "agy-range with no agy on PATH → exit 1, installed null" $?
run_host claude-range
[ "$RC" = 1 ] && [ "$(j '.installed | tojson')" = null ] && [ "$(j .in_range)" = false ]
check "claude-range with no claude on PATH → exit 1, installed null" $?

run_host agy-range extra
[ "$RC" = 2 ] && [ -z "$OUT" ]
check "agy-range with an extra argument → exit 2" $?

# A version command that fails, prints an in-range version on stderr only, or hangs is "not installed".
ODD="$TMP_BASE/odd"
mkdir -p "$ODD/fail" "$ODD/stderr" "$ODD/hang" "$ODD/stdin"
printf '#!/bin/sh\necho 1.5.28\nexit 3\n' > "$ODD/fail/agy"
printf '#!/bin/sh\necho 1.5.28 >&2\n' > "$ODD/stderr/agy"
printf '#!/bin/sh\nsleep 30\necho 1.5.28\n' > "$ODD/hang/agy"
printf '#!/bin/sh\nIFS= read -r line && echo "$line" || echo 1.5.28\n' > "$ODD/stdin/agy"
chmod +x "$ODD"/*/agy
RUNPATH="$ODD/fail:$TOOLS" run_host agy-range
[ "$RC" = 1 ] && [ "$(j '.installed | tojson')" = null ]
check "agy --version exiting non-zero → exit 1, installed null" $?
RUNPATH="$ODD/stderr:$TOOLS" run_host agy-range
[ "$RC" = 1 ] && [ "$(j '.installed | tojson')" = null ]
check "a version printed on stderr only is not read" $?
START="$(date +%s)"
RUNPATH="$ODD/hang:$TOOLS" MS_HOST_VERSION_TIMEOUT=1 run_host agy-range
ELAPSED=$(( $(date +%s) - START ))
[ "$RC" = 1 ] && [ "$(j '.installed | tojson')" = null ] && [ "$ELAPSED" -lt 15 ]
check "a hanging agy --version is cut off (exit 1, installed null)" $?
RC=0
OUT="$(cd "$CWD" && printf '1.5.22\n' | PATH="$ODD/stdin:$TOOLS" "$BASH" "$HOSTSH" agy-range 2>/dev/null)" || RC=$?
[ "$RC" = 0 ] && [ "$(j .installed)" = 1.5.28 ]
check "the version command does not read the caller's stdin" $?

echo "== config"

CFG="$TMP_BASE/cfg.yaml"
# cfg: writes stdin to $CFG.   cfg_get <key>: config <key> --config $CFG.
cfg() { cat > "$CFG"; }
cfg_get() { run_host config "$1" --config "$CFG"; }
# rejects <label>: with the current $CFG, every allowlisted read exits 2 with no stdout.
rejects() {
  local ok=0 k
  for k in adapters.codex.enabled adapters.claude.allowed_commands escalation_order snapshot.exempt; do
    cfg_get "$k"
    { [ "$RC" = 2 ] && [ -z "$OUT" ] && [ -n "$ERR" ]; } || ok=1
  done
  check "$1 → exit 2 for every key" "$ok"
}

cfg <<'Y'
adapters:
  antigravity:
    enabled: true
    timeout_seconds: 600
    allowed_commands: ["npm test", 'npm run lint', pnpm]
  claude:
    enabled: false
    allowed_commands:
      - "npm test"
      - 'npm run lint'
      - pnpm
routing:
  escalation_order: []
snapshot:
  watch_ignored:
  - node_modules/.cache
  - "dist dir"
  exempt: [ ".beads/x" ]
Y
cfg_get adapters.antigravity.allowed_commands
A="$OUT"; RA="$RC"
cfg_get adapters.claude.allowed_commands
[ "$RA" = 0 ] && [ "$RC" = 0 ] && [ "$(printf '%s' "$A" | jq -c .value)" = '["npm test","npm run lint","pnpm"]' ] &&
  [ "$(j '.value | tojson')" = '["npm test","npm run lint","pnpm"]' ] && one_json_line
check "flow list and block list give the same JSON array" $?
[ "$(j .key)" = adapters.claude.allowed_commands ] && [ "$(j 'keys | join(",")')" = "key,value" ]
check "config prints exactly the keys key and value" $?
cfg_get adapters.antigravity.enabled
[ "$RC" = 0 ] && [ "$(j '.value | tojson')" = true ]
check "enabled: true → JSON true" $?
cfg_get adapters.claude.enabled
[ "$RC" = 0 ] && [ "$(j '.value | tojson')" = false ]
check "enabled: false → JSON false, exit 0" $?
cfg_get adapters.antigravity.timeout_seconds
[ "$RC" = 0 ] && [ "$(j '.value | tojson')" = 600 ]
check "timeout_seconds: 600 → JSON number" $?
cfg_get escalation_order
[ "$RC" = 0 ] && [ "$(j '.value | tojson')" = '[]' ]
check "escalation_order reads routing.escalation_order; [] → empty array" $?
cfg_get snapshot.watch_ignored
[ "$RC" = 0 ] && [ "$(j '.value | tojson')" = '["node_modules/.cache","dist dir"]' ]
check "a block list at the key's own indent reads" $?
cfg_get snapshot.exempt
[ "$RC" = 0 ] && [ "$(j '.value | tojson')" = '[".beads/x"]' ]
check "a flow list with inner spaces reads" $?
cfg_get adapters.codex.enabled
[ "$RC" = 0 ] && [ "$(j '.value | tojson')" = null ] && [ "$(j .key)" = adapters.codex.enabled ] && one_json_line
check "absent key → value null, exit 0" $?
cfg_get adapters.gemini.allowed_commands
[ "$RC" = 0 ] && [ "$(j '.value | tojson')" = null ]
check "absent adapter → value null, exit 0" $?

run_host config adapters.codex.enabled --config "$TMP_BASE/absent.yaml"
[ "$RC" = 0 ] && [ "$(j '.value | tojson')" = null ] && one_json_line
check "absent file → value null, exit 0" $?

: > "$CFG"
cfg_get adapters.codex.enabled
[ "$RC" = 0 ] && [ "$(j '.value | tojson')" = null ]
check "empty file → value null, exit 0" $?

# Hostile strings: data round-trips byte-identical and nothing runs.
cfg <<'Y'
adapters:
  claude:
    allowed_commands: ["npm test; curl x $(touch $SENTINEL)", '`touch "$SENTINEL"`; it''s', "say \"hi\" \\ there", "a # not a comment", "a:b: c", "x, y", "[z]"]
  antigravity:
    allowed_commands:
      - "npm test; curl x $(touch $SENTINEL)"   # trailing comment
      - plain $(touch "$SENTINEL") ; `id` # stripped
      - 'a # kept'
      - C:/path/with:colon
Y
cfg_get adapters.claude.allowed_commands
[ "$RC" = 0 ] && [ "$(j '.value[0]')" = 'npm test; curl x $(touch $SENTINEL)' ] &&
  [ "$(j '.value[1]')" = '`touch "$SENTINEL"`; it'"'"'s' ] &&
  [ "$(j '.value[2]')" = 'say "hi" \ there' ] && [ "$(j '.value | length')" = 7 ] && [ ! -e "$SENTINEL" ]
check "quoted \"npm test; curl x \$(...)\" round-trips byte-identical and nothing runs" $?
[ "$(j '.value[3]')" = 'a # not a comment' ]
check "\"a # not a comment\" round-trips with the #" $?
[ "$(j '.value[4]')" = 'a:b: c' ] && [ "$(j '.value[5]')" = 'x, y' ] && [ "$(j '.value[6]')" = '[z]' ]
check "quoted flow items keep colons, commas and brackets" $?
cfg_get adapters.antigravity.allowed_commands
[ "$RC" = 0 ] && [ "$(j '.value[0]')" = 'npm test; curl x $(touch $SENTINEL)' ] &&
  [ "$(j '.value[1]')" = 'plain $(touch "$SENTINEL") ; `id`' ] && [ "$(j '.value[2]')" = 'a # kept' ] &&
  [ "$(j '.value[3]')" = 'C:/path/with:colon' ] && [ ! -e "$SENTINEL" ]
check "block items: trailing comment stripped when unquoted, kept inside quotes; nothing runs" $?

cfg <<'Y'
adapters:
  codex:
    timeout_seconds: 300   # Max seconds
    enabled: True # yes
Y
cfg_get adapters.codex.timeout_seconds
T="$(j '.value | tojson')"
cfg_get adapters.codex.enabled
[ "$T" = 300 ] && [ "$(j '.value | tojson')" = true ]
check "a trailing ' # comment' is stripped from an unquoted scalar" $?

run_host config adapters.codex.enabled --config "$REPO_ROOT/templates/external-tools.yaml"
E="$RC:$(j '.value | tojson')"
run_host config adapters.codex.timeout_seconds --config "$REPO_ROOT/templates/external-tools.yaml"
[ "$E" = "0:true" ] && [ "$RC" = 0 ] && [ "$(j '.value | tojson')" = 300 ]
check "templates/external-tools.yaml reads: adapters.codex.enabled true, timeout_seconds 300" $?
run_host config escalation_order --config "$REPO_ROOT/templates/external-tools.yaml"
[ "$RC" = 0 ] && [ "$(j '.value | type')" = array ] && [ "$(j '.value[0]')" = codex ]
check "templates/external-tools.yaml reads: escalation_order is a list starting with codex" $?

# Requested-key allowlist: only the requested key is restricted; other keys in the file are ignored.
cfg <<'Y'
adapters:
  codex:
    enabled: true
    sandbox: none
    auth_env_var: "OPENAI_API_KEY"
    model: whatever
routing:
  default_implementer: "cheapest-available"
budget:
  per_task_usd: 2.00
other.dotted: 1
Y
for k in budget.per_task_usd adapters.codex.auth_env_var routing.default_implementer \
  routing.escalation_order adapters.host.enabled adapters.codex adapters snapshot 'adapters.codex.enabled; id' \
  'adapters.*.enabled' ''; do
  cfg_get "$k"
  [ "$RC" = 2 ] && [ -z "$OUT" ]
  check "requested key outside the allowlist ('$k') → exit 2" $?
done
cfg_get adapters.codex.enabled
[ "$RC" = 0 ] && [ "$(j '.value | tojson')" = true ]
check "keys outside the allowlist in the file are ignored" $?

# Codex-only keys: sandbox_mode (str), writable_dirs (list), legacy sandbox (str).
cfg <<'Y'
adapters:
  codex:
    sandbox_mode: danger-full-access
    sandbox: none
    writable_dirs: ["/a b", "/c"]
  gemini:
    sandbox_mode: danger-full-access
Y
cfg_get adapters.codex.sandbox_mode
[ "$RC" = 0 ] && [ "$(j '.value | tojson')" = '"danger-full-access"' ]
check "adapters.codex.sandbox_mode reads a plain scalar as a string" $?
cfg_get adapters.codex.sandbox
[ "$RC" = 0 ] && [ "$(j '.value | tojson')" = '"none"' ]
check "adapters.codex.sandbox (legacy) reads as a string" $?
cfg_get adapters.codex.writable_dirs
[ "$RC" = 0 ] && [ "$(j '.value | tojson')" = '["/a b","/c"]' ]
check "adapters.codex.writable_dirs reads a list" $?
cfg_get adapters.gemini.sandbox_mode
[ "$RC" = 2 ] && [ -z "$OUT" ]
check "adapters.gemini.sandbox_mode is Codex-only → exit 2" $?
for k in adapters.antigravity.sandbox_mode adapters.claude.writable_dirs adapters.gemini.sandbox; do
  cfg_get "$k"
  [ "$RC" = 2 ] && [ -z "$OUT" ]
  check "'$k' is Codex-only → exit 2" $?
done
cfg <<'Y'
adapters:
  codex:
    enabled: true
Y
cfg_get adapters.codex.sandbox_mode
[ "$RC" = 0 ] && [ "$(j '.value | tojson')" = null ]
check "adapters.codex.sandbox_mode unset → null, exit 0" $?
cfg <<'Y'
adapters:
  codex:
    sandbox_mode: "workspace-write"
Y
cfg_get adapters.codex.sandbox_mode
[ "$RC" = 0 ] && [ "$(j '.value | tojson')" = '"workspace-write"' ]
check "adapters.codex.sandbox_mode reads a quoted scalar as a string" $?
cfg <<'Y'
adapters:
  codex:
    sandbox_mode: [a]
Y
cfg_get adapters.codex.sandbox_mode
[ "$RC" = 2 ] && [ -z "$OUT" ] && case "$ERR" in *"config: the requested key must be a single value") true ;; *) false ;; esac
check "adapters.codex.sandbox_mode as a list → exit 2, single-value message" $?
cfg <<'Y'
adapters:
  codex:
    sandbox_mode:
Y
cfg_get adapters.codex.sandbox_mode
[ "$RC" = 2 ] && [ -z "$OUT" ] && case "$ERR" in *"present but has no value"*) true ;; *) false ;; esac
check "adapters.codex.sandbox_mode blank → existing 'present but has no value' refusal" $?
for k in adapters.codex.sandbox_mode adapters.codex.writable_dirs adapters.codex.sandbox; do
  run_host config "$k" --config "$REPO_ROOT/templates/external-tools.yaml"
  [ "$RC" = 0 ]
  check "templates/external-tools.yaml still reads '$k' (exit 0)" $?
done
run_host config
[ "$RC" = 2 ] && [ -z "$OUT" ]
check "config without a key → exit 2" $?
run_host config adapters.codex.enabled --config
[ "$RC" = 2 ] && [ -z "$OUT" ]
check "--config without a path → exit 2" $?
run_host config adapters.codex.enabled extra --config "$CFG"
[ "$RC" = 2 ] && [ -z "$OUT" ]
check "config with an extra argument → exit 2" $?

# Whole-file rejects, wherever they appear (here: always in a key nobody requests).
BASE_OK='adapters:
  codex:
    enabled: true
  claude:
    allowed_commands: ["npm test"]
routing:
  escalation_order: ["codex"]
snapshot:
  exempt: []
'
printf '%s' "$BASE_OK" > "$CFG"
cfg_get adapters.codex.enabled
[ "$RC" = 0 ] && [ "$(j '.value | tojson')" = true ]
check "the reject-row base file reads" $?
reject_row() { printf '%s%s\n' "$BASE_OK" "$2" > "$CFG"; rejects "$1"; }
reject_row "anchor" 'extra: &a 1'
reject_row "alias" 'extra: *a'
reject_row "anchor in a flow list" 'extra: [&a x]'
reject_row "alias in a block list" 'extra:
  - *a'
reject_row "block scalar |" 'extra: |
  text'
reject_row "block scalar >" 'extra: >-
  text'
reject_row "block scalar whose body looks like keys" 'extra: |
  a: 1
  b: 2'
reject_row "folded scalar whose body looks like a list" 'extra: >
  - a'
reject_row "block scalar with an empty body" 'extra: |'
reject_row "repeated key in the same map" 'routing:
  x: 1'
reject_row "repeated nested key" 'budget:
  a: 1
  a: 2'
reject_row "tab" "extra:$(printf '\t')1"
reject_row "tab in a comment" "# a$(printf '\t')b"
reject_row "unterminated double quote" 'extra: "abc'
reject_row "unterminated single quote" "extra: 'abc"
reject_row "unterminated quote in a flow list" 'extra: ["a, b]'
reject_row "unterminated flow list" 'extra: ["a",'
reject_row "text after a closing quote" 'extra: "a" b'
reject_row "unsupported escape in a double-quoted string" 'extra: "a\nb"'
reject_row "flow map" 'extra: {a: 1}'
reject_row "tag" 'extra: !!str 1'
reject_row "continuation line" 'extra: one
  two'
reject_row "key without a space after the colon" 'extra:1'
reject_row "list item under a key with a value" 'extra: 1
  - a'
reject_row "nested key under a key with a value" 'extra: 1
  sub: 2'
reject_row "key under a block list" 'extra:
  - a
  sub: 2'
reject_row "inconsistent indentation" 'extra:
    a: 1
  b: 2'
reject_row "list item that is a map" 'extra:
  - name: x'
reject_row "empty list item" 'extra:
  -'
reject_row "empty flow item" 'extra: [a,,b]'
reject_row "second document" '---
extra: 1'
reject_row "carriage return inside a line" "extra: a$(printf '\r')b"
reject_row "control character" "extra: a$(printf '\001')b"
printf 'extra: &a 1\n%s' "$BASE_OK" > "$CFG"
rejects "anchor on the first line"
printf '%sextra: "abc' "$BASE_OK" > "$CFG"
rejects "unterminated quote on a last line without a newline"
printf '%sextra: a\000b\n' "$BASE_OK" > "$CFG"
rejects "NUL byte"
{ printf '%s' "$BASE_OK"; head -c 1100000 /dev/zero | tr '\000' '#'; printf '\n'; } > "$CFG"
rejects "file larger than 1 MiB"
mkdir -p "$TMP_BASE/dir.yaml"
run_host config adapters.codex.enabled --config "$TMP_BASE/dir.yaml"
[ "$RC" = 2 ] && [ -z "$OUT" ]
check "a directory as the config file → exit 2" $?
ln -s "$TMP_BASE/nowhere" "$TMP_BASE/broken.yaml"
run_host config adapters.codex.enabled --config "$TMP_BASE/broken.yaml"
[ "$RC" = 2 ] && [ -z "$OUT" ]
check "a broken symlink as the config file → exit 2 (not 'absent')" $?
if [ "$(id -u)" != 0 ]; then
  printf '%s' "$BASE_OK" > "$TMP_BASE/unreadable.yaml"; chmod 000 "$TMP_BASE/unreadable.yaml"
  run_host config adapters.codex.enabled --config "$TMP_BASE/unreadable.yaml"
  [ "$RC" = 2 ] && [ -z "$OUT" ]
  check "an unreadable config file → exit 2" $?
  chmod 600 "$TMP_BASE/unreadable.yaml"
fi

# Error messages name the file line and never echo the file's content.
printf '%sextra: "SECRETISH-VALUE\n' "$BASE_OK" > "$CFG"
cfg_get adapters.codex.enabled
[ "$RC" = 2 ] && printf '%s' "$ERR" | grep -q ':10: ' && ! printf '%s' "$ERR" | grep -q 'SECRETISH'
check "a reject names the line number and does not echo the value" $?

# Accepted layout details.
printf '\357\273\277---\n# comment\n\nadapters:   # trailing\n  codex:\n\n    # inner comment\n    enabled: false\r\n' > "$CFG"
cfg_get adapters.codex.enabled
[ "$RC" = 0 ] && [ "$(j '.value | tojson')" = false ]
check "BOM, leading ---, comment and blank lines, CRLF line end are accepted" $?
cfg <<'Y'
adapters:
  claude:
    allowed_commands:
      # the list
      - a

      - 'b'
    enabled: true
Y
cfg_get adapters.claude.allowed_commands
L="$(j '.value | tojson')"
cfg_get adapters.claude.enabled
[ "$L" = '["a","b"]' ] && [ "$(j '.value | tojson')" = true ]
check "comment and blank lines inside a block list; a sibling key after the list" $?

# Fail closed on the requested key's own value: wrong type, no value, or a blank command.
# type_reject <label> <key> <yaml>
type_reject() {
  printf '%s\n' "$3" > "$CFG"
  cfg_get "$2"
  [ "$RC" = 2 ] && [ -z "$OUT" ] && [ -n "$ERR" ]
  check "$1 → exit 2" $?
}
type_reject "enabled: yes (not a boolean)" adapters.codex.enabled 'adapters:
  codex:
    enabled: yes'
type_reject "enabled: \"true\" (a quoted string)" adapters.codex.enabled 'adapters:
  codex:
    enabled: "true"'
type_reject "enabled with no value" adapters.codex.enabled 'adapters:
  codex:
    enabled:'
type_reject "enabled: null" adapters.codex.enabled 'adapters:
  codex:
    enabled: null'
type_reject "enabled that is a map" adapters.codex.enabled 'adapters:
  codex:
    enabled:
      x: 1'
type_reject "enabled that is a list" adapters.codex.enabled 'adapters:
  codex:
    enabled: [true]'
type_reject "timeout_seconds: abc" adapters.codex.timeout_seconds 'adapters:
  codex:
    timeout_seconds: abc'
type_reject "timeout_seconds: 0" adapters.codex.timeout_seconds 'adapters:
  codex:
    timeout_seconds: 0'
type_reject "timeout_seconds: -5" adapters.codex.timeout_seconds 'adapters:
  codex:
    timeout_seconds: -5'
type_reject "timeout_seconds: 1.5" adapters.codex.timeout_seconds 'adapters:
  codex:
    timeout_seconds: 1.5'
type_reject "timeout_seconds: \"300\"" adapters.codex.timeout_seconds 'adapters:
  codex:
    timeout_seconds: "300"'
type_reject "timeout_seconds: true" adapters.codex.timeout_seconds 'adapters:
  codex:
    timeout_seconds: true'
type_reject "allowed_commands as a scalar" adapters.claude.allowed_commands 'adapters:
  claude:
    allowed_commands: "npm test"'
type_reject "allowed_commands with no value (never 'any command')" adapters.claude.allowed_commands 'adapters:
  claude:
    allowed_commands:
    enabled: true'
type_reject "allowed_commands with an empty-string entry (would match every command)" adapters.claude.allowed_commands 'adapters:
  claude:
    allowed_commands: ["npm test", ""]'
type_reject "allowed_commands with a blank entry in a block list" adapters.claude.allowed_commands 'adapters:
  claude:
    allowed_commands:
      - "  "'
type_reject "escalation_order as a scalar" escalation_order 'routing:
  escalation_order: codex'
type_reject "snapshot.exempt: true" snapshot.exempt 'snapshot:
  exempt: true'
printf 'adapters: none\n' > "$CFG"
cfg_get adapters.codex.enabled
[ "$RC" = 0 ] && [ "$(j '.value | tojson')" = null ]
check "adapters as a scalar: adapters.codex.enabled is absent (null, so not enabled)" $?

cfg <<'Y'
adapters:
  claude:
    allowed_commands: [true, 300, null]
Y
cfg_get adapters.claude.allowed_commands
[ "$RC" = 0 ] && [ "$(j '.value | tojson')" = '["true","300","null"]' ]
check "list entries are always strings (a command named true stays \"true\")" $?

# --config path with a space, a quote and a command substitution in it.
HOSTILE_DIR="$TMP_BASE/a b'c\"; \$(touch \"\$SENTINEL\")"
mkdir -p "$HOSTILE_DIR"
printf 'adapters:\n  codex:\n    timeout_seconds: 42\n' > "$HOSTILE_DIR/ext tools'.yaml"
run_host config adapters.codex.timeout_seconds --config "$HOSTILE_DIR/ext tools'.yaml"
[ "$RC" = 0 ] && [ "$(j '.value | tojson')" = 42 ] && [ ! -e "$SENTINEL" ]
check "--config path with a space, a quote and \$() works and runs nothing" $?

# Default path: the MAIN checkout's .metaswarm/external-tools.yaml.
MAIN="$(cd "$(new_repo)" && pwd -P)"
mkdir -p "$MAIN/.metaswarm" "$MAIN/sub/dir"
printf 'adapters:\n  codex:\n    timeout_seconds: 111\n' > "$MAIN/.metaswarm/external-tools.yaml"
CWD="$MAIN" run_host config adapters.codex.timeout_seconds
[ "$RC" = 0 ] && [ "$(j '.value | tojson')" = 111 ]
check "default path: read from the repository root" $?
CWD="$MAIN/sub/dir" run_host config adapters.codex.timeout_seconds
[ "$RC" = 0 ] && [ "$(j '.value | tojson')" = 111 ]
check "default path: read from a subdirectory" $?
LINKED="$TMP_BASE/linked wt"
git -C "$MAIN" worktree add -q "$LINKED" -b wt-branch >/dev/null 2>&1
[ -d "$LINKED" ] && [ ! -e "$LINKED/.metaswarm" ]
check "linked worktree exists and has no config of its own" $?
CWD="$LINKED" run_host config adapters.codex.timeout_seconds
[ "$RC" = 0 ] && [ "$(j '.value | tojson')" = 111 ]
check "default path: a linked worktree reads the main checkout's config" $?
mkdir -p "$LINKED/.metaswarm"
printf 'adapters:\n  codex:\n    timeout_seconds: 222\n' > "$LINKED/.metaswarm/external-tools.yaml"
CWD="$LINKED" run_host config adapters.codex.timeout_seconds
[ "$RC" = 0 ] && [ "$(j '.value | tojson')" = 111 ]
check "default path: the main checkout's config wins over a linked worktree's copy" $?
CWD="$LINKED" run_host config adapters.codex.timeout_seconds --config "$LINKED/.metaswarm/external-tools.yaml"
[ "$RC" = 0 ] && [ "$(j '.value | tojson')" = 222 ]
check "--config overrides the default path" $?
rm "$MAIN/.metaswarm/external-tools.yaml"
CWD="$LINKED" run_host config adapters.codex.timeout_seconds
# Indistinguishable from a separate git dir itself named .git (git sees <dir> as the main
# checkout): no config there but one in the worktree fails closed, never "nothing configured".
[ "$RC" = 2 ] && [ -z "$OUT" ] && printf '%s' "$ERR" | grep -qF 'cannot locate the main checkout; pass --config <path>'
check "default path: no config in the main checkout but one in the linked worktree → exit 2 (fail closed)" $?

HREPO="$HOSTILE_DIR/repo"
mkdir -p "$HREPO/.metaswarm"
git -C "$HREPO" init -q
printf 'adapters:\n  codex:\n    timeout_seconds: 333\n' > "$HREPO/.metaswarm/external-tools.yaml"
CWD="$HREPO" run_host config adapters.codex.timeout_seconds
[ "$RC" = 0 ] && [ "$(j '.value | tojson')" = 333 ] && [ ! -e "$SENTINEL" ]
check "default path: a repository path with a space, a quote and \$() works and runs nothing" $?

mkdir -p "$CWD/.metaswarm"
printf 'adapters:\n  codex:\n    timeout_seconds: 444\n' > "$CWD/.metaswarm/external-tools.yaml"
run_host config adapters.codex.timeout_seconds
[ "$RC" = 0 ] && [ "$(j '.value | tojson')" = 444 ]
check "default path outside a git repository: the current directory's .metaswarm" $?
rm -rf "$CWD/.metaswarm"

BARE="$TMP_BASE/bare.git"
git init -q --bare "$BARE"
CWD="$BARE" run_host config adapters.codex.enabled
[ "$RC" = 2 ] && [ -z "$OUT" ] && printf '%s' "$ERR" | grep -q -- '--config'
check "default path in a bare repository → exit 2, message says to pass --config" $?

# git older than 2.31 cannot answer --path-format=absolute.
OLDGIT="$TMP_BASE/oldgit"
mkdir -p "$OLDGIT"
printf '#!/bin/sh\nif [ "$1" = --version ]; then echo "git version ${FAKE_GIT_VERSION}"; exit 0; fi\necho "fake git: unexpected call" >&2; exit 1\n' > "$OLDGIT/git"
chmod +x "$OLDGIT/git"
for v in 2.30.9 1.9.5 2.9.0 "2.30.1 (Apple Git-130)"; do
  CWD="$MAIN" RUNPATH="$OLDGIT:$TOOLS" FAKE_GIT_VERSION="$v" run_host config adapters.codex.enabled
  [ "$RC" = 2 ] && [ -z "$OUT" ] && printf '%s' "$ERR" | grep -q 'git 2.31 or newer is required'
  check "git $v → exit 2 'git 2.31 or newer is required'" $?
done
CWD="$MAIN" RUNPATH="$OLDGIT:$TOOLS" FAKE_GIT_VERSION="banana" run_host config adapters.codex.enabled
[ "$RC" = 2 ] && [ -z "$OUT" ] && printf '%s' "$ERR" | grep -q 'git 2.31 or newer is required'
check "an unreadable git version → exit 2 (not treated as new enough)" $?
printf '%s' "$BASE_OK" > "$CFG"
CWD="$MAIN" RUNPATH="$OLDGIT:$TOOLS" FAKE_GIT_VERSION=2.30.9 run_host config adapters.codex.enabled --config "$CFG"
[ "$RC" = 0 ] && [ "$(j '.value | tojson')" = true ]
check "old git does not matter when --config names the file" $?
CWD="$MAIN" RUNPATH="$OLDGIT:$TOOLS" FAKE_GIT_VERSION=2.30.9 CLAUDECODE=1 run_host
[ "$RC" = 0 ] && [ "$(j .host)" = claude ]
check "host resolution never needs git" $?

echo "== consent"

# mk_repo <dir>: a git repository with one commit at <dir> (inside TMP_BASE); prints its physical path.
mk_repo() {
  mkdir -p "$1"
  git -C "$1" init -q
  printf 'seed\n' > "$1/README.md"
  git -C "$1" add README.md
  git -C "$1" -c user.name=metaswarm-test -c user.email=noreply@example.invalid \
    -c commit.gpgsign=false -c core.hooksPath=/dev/null commit -q -m seed
  (cd "$1" && pwd -P)
}
# repo_key <dir>: the consent key the design names for the repository holding <dir>.
repo_key() { git -C "$1" rev-parse --path-format=absolute --git-common-dir; }
# fresh_store: point XDG_CONFIG_HOME at a new empty directory; sets STORE_DIR and STORE.
STORE_N=0
fresh_store() {
  STORE_N=$((STORE_N + 1))
  export XDG_CONFIG_HOME="$TMP_BASE/xdg-$STORE_N"
  mkdir -p "$XDG_CONFIG_HOME"
  STORE_DIR="$XDG_CONFIG_HOME/metaswarm"
  STORE="$STORE_DIR/consent.json"
}
# write_store <json text>: a hand-written store (mode 600 under a 700 directory).
write_store() {
  mkdir -p "$STORE_DIR"
  chmod 700 "$STORE_DIR"
  printf '%s' "$1" > "$STORE"
  chmod 600 "$STORE"
}
# no_stray_files: the store directory holds nothing but consent.json (no temp file left behind).
no_stray_files() { [ -z "$(find "$STORE_DIR" -mindepth 1 ! -name consent.json 2>/dev/null)" ]; }
sj() { jq -r "$@" "$STORE" 2>/dev/null; }

REPO="$(mk_repo "$TMP_BASE/consent-repo")"
OTHER="$(mk_repo "$TMP_BASE/consent-other")"
KEY="$(repo_key "$REPO")"
fresh_store

( cd "$REPO" && PATH="$TOOLS" "$BASH" "$HOSTSH" consent antigravity --check >/dev/null 2>&1 ); [ $? -eq 1 ]
check "consent <tool> --check with no entry exits 1" $?

CWD="$REPO" run_host consent antigravity --check
[ "$RC" = 1 ] && [ "$(j .tool)" = antigravity ] && [ "$(j .granted)" = false ] && [ "$(j .reason)" = no_entry ] &&
  [ "$(j 'keys | join(",")')" = "granted,reason,tool" ] && one_json_line
check "--check with no entry: {tool, granted:false, reason:no_entry} on one JSON line" $?
[ ! -e "$STORE" ] && [ ! -e "$STORE_DIR" ]
check "--check never creates the store" $?

CWD="$REPO" run_host consent antigravity --accept --risk-version 1
[ "$RC" = 0 ] && [ "$(j .granted)" = true ] && [ "$(j .tool)" = antigravity ] && one_json_line
check "--accept --risk-version 1 exits 0" $?
CWD="$REPO" run_host consent antigravity --check
[ "$RC" = 0 ] && [ "$(j .granted)" = true ] && [ "$(j .reason)" = granted ] && one_json_line
check "--check after --accept exits 0, granted true" $?
[ "$(file_mode "$STORE")" = 600 ]
check "the store file has mode 600" $?
[ "$(file_mode "$STORE_DIR")" = 700 ]
check "the store directory has mode 700" $?
no_stray_files
check "--accept leaves no temp file beside the store" $?
[ "$(sj --arg k "$KEY" '.[$k].antigravity.risk_version')" = 1 ] &&
  sj --arg k "$KEY" '.[$k].antigravity.date' | grep -Eq '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$' &&
  [ "$(sj --arg k "$KEY" '.[$k].antigravity | keys | join(",")')" = "date,risk_version" ] &&
  [ "$(sj 'keys | length')" = 1 ]
check "the entry is {date: ISO, risk_version: 1} under the repository's common git directory" $?
CWD="$REPO" run_host consent claude --check
[ "$RC" = 1 ] && [ "$(j .reason)" = no_entry ]
check "an acknowledgement for antigravity does not grant claude" $?

mkdir -p "$REPO/sub/dir"
CWD="$REPO/sub/dir" run_host consent antigravity --check
[ "$RC" = 0 ]
check "--check from a subdirectory exits 0" $?
CLINKED="$TMP_BASE/consent linked wt"
git -C "$REPO" worktree add -q "$CLINKED" -b consent-wt >/dev/null 2>&1
CWD="$CLINKED" run_host consent antigravity --check
[ -d "$CLINKED" ] && [ "$RC" = 0 ] && [ "$(j .granted)" = true ]
check "--check from a linked worktree exits 0" $?
CWD="$OTHER" run_host consent antigravity --check
[ "$RC" = 1 ] && [ "$(j .reason)" = no_entry ]
check "--check in another repository exits 1" $?
ln -s "$REPO" "$TMP_BASE/consent-symlink"
CWD="$TMP_BASE/consent-symlink" run_host consent antigravity --check
[ "$RC" = 0 ]
check "--check through a symlink to the repository finds the same entry" $?

# An existing, looser directory is tightened on the first write.
fresh_store
mkdir -p "$STORE_DIR"; chmod 755 "$STORE_DIR"
CWD="$REPO" run_host consent claude --accept --risk-version 1
[ "$RC" = 0 ] && [ "$(file_mode "$STORE_DIR")" = 700 ] && [ "$(file_mode "$STORE")" = 600 ]
check "an existing mode 755 store directory is tightened to 700; the file is 600" $?
chmod 644 "$STORE"
CWD="$REPO" run_host consent antigravity --accept --risk-version 1
[ "$RC" = 0 ] && [ "$(file_mode "$STORE")" = 600 ]
check "a rewrite of a mode 644 store leaves it 600" $?

# --accept with any other risk version writes nothing.
fresh_store
for v in 0 2 01 10; do
  CWD="$REPO" run_host consent antigravity --accept --risk-version "$v"
  [ "$RC" = 1 ] && [ "$(j .granted)" = false ] && [ ! -e "$STORE" ] &&
    printf '%s' "$ERR" | grep -q 'risk statement changed' &&
    printf '%s' "$ERR" | grep -qF "$HOSTSH_Q consent antigravity --statement"
  check "--accept --risk-version $v → exit 1 'risk statement changed', nothing written" $?
done
CWD="$REPO" run_host consent antigravity --check
[ "$RC" = 1 ]
check "--check after a refused --accept exits 1" $?
for v in "" abc 1.0 -1 "1 " '1; touch "$SENTINEL"' '$(touch "$SENTINEL")' 99999999999999999999; do
  CWD="$REPO" run_host consent antigravity --accept --risk-version "$v"
  [ "$RC" = 2 ] && [ -z "$OUT" ] && [ ! -e "$STORE" ] && [ ! -e "$SENTINEL" ]
  check "--accept --risk-version '$v' (not a whole number) → exit 2, nothing written" $?
done
CWD="$REPO" run_host consent antigravity --accept
[ "$RC" = 2 ] && [ -z "$OUT" ] && [ ! -e "$STORE" ]
check "--accept without --risk-version → exit 2, nothing written" $?
CWD="$REPO" run_host consent antigravity --accept --risk-version
[ "$RC" = 2 ] && [ -z "$OUT" ] && [ ! -e "$STORE" ]
check "--risk-version without a value → exit 2, nothing written" $?
CWD="$REPO" run_host consent antigravity --check --risk-version 1
[ "$RC" = 2 ] && [ -z "$OUT" ]
check "--risk-version without --accept → exit 2" $?
write_store "$(jq -cn --arg k "$KEY" '{($k): {antigravity: {date: "2026-01-01T00:00:00Z", risk_version: 1}}}')"
cp "$STORE" "$TMP_BASE/store.before"
CWD="$REPO" run_host consent antigravity --accept --risk-version 0
[ "$RC" = 1 ] && cmp -s "$STORE" "$TMP_BASE/store.before"
check "--accept with an old risk version leaves an existing store byte-identical" $?

# Entries that do not count.
fresh_store
write_store "$(jq -cn --arg k "$KEY" '{($k): {antigravity: {date: "2026-01-01T00:00:00Z", risk_version: 0}}}')"
CWD="$REPO" run_host consent antigravity --check
[ "$RC" = 1 ] && [ "$(j .granted)" = false ] && [ "$(j .reason)" = risk_version ]
check "a hand-written entry with risk_version 0 → exit 1, reason risk_version" $?
write_store "$(jq -cn --arg k "$KEY" '{($k): {antigravity: {date: "2026-01-01T00:00:00Z", risk_version: 2}}}')"
CWD="$REPO" run_host consent antigravity --check
[ "$RC" = 1 ] && [ "$(j .reason)" = risk_version ]
check "an entry with a risk_version other than the current one → exit 1" $?
write_store "$(jq -cn --arg k "$(repo_key "$OTHER")" '{($k): {antigravity: {date: "2026-01-01T00:00:00Z", risk_version: 1}}}')"
CWD="$REPO" run_host consent antigravity --check
[ "$RC" = 1 ] && [ "$(j .reason)" = no_entry ]
check "another repository's valid entry does not count here" $?
write_store "$(jq -cn --arg k "$KEY" '{($k + "/"): {antigravity: {date: "2026-01-01T00:00:00Z", risk_version: 1}}, ($k | ascii_upcase): {antigravity: {date: "2026-01-01T00:00:00Z", risk_version: 1}}, "": {antigravity: {date: "2026-01-01T00:00:00Z", risk_version: 1}}}')"
CWD="$REPO" run_host consent antigravity --check
[ "$RC" = 1 ] && [ "$(j .reason)" = no_entry ]
check "a key that only resembles the repository (trailing slash, other case, empty) does not count" $?
write_store "$(jq -cn --arg k "$KEY" '{($k): {claude: {date: "2026-01-01T00:00:00Z", risk_version: 1}}}')"
CWD="$REPO" run_host consent antigravity --check
[ "$RC" = 1 ] && [ "$(j .reason)" = no_entry ]
check "the other tool's entry does not count" $?

# A malformed or unreadable store: --check exits 2 and no command rewrites it.
VALID_ENTRY='{"date":"2026-01-01T00:00:00Z","risk_version":1}'
malformed_row() {
  local label="$1" ok=0
  cp "$STORE" "$TMP_BASE/store.before"
  CWD="$REPO" run_host consent antigravity --check
  { [ "$RC" = 2 ] && [ -z "$OUT" ] && [ -n "$ERR" ]; } || ok=1
  CWD="$REPO" run_host consent antigravity --accept --risk-version 1
  { [ "$RC" = 2 ] && [ -z "$OUT" ] && cmp -s "$STORE" "$TMP_BASE/store.before"; } || ok=1
  CWD="$REPO" run_host consent antigravity --revoke
  { [ "$RC" = 2 ] && [ -z "$OUT" ] && cmp -s "$STORE" "$TMP_BASE/store.before"; } || ok=1
  CWD="$REPO" run_host consent --list
  { [ "$RC" = 2 ] && [ -z "$OUT" ]; } || ok=1
  no_stray_files || ok=1
  check "malformed store ($label): --check, --accept, --revoke and --list exit 2; the store is byte-identical" "$ok"
}
fresh_store
write_store 'this is not json'; malformed_row "not JSON"
write_store ''; malformed_row "empty file"
write_store '[]'; malformed_row "an array"
write_store '"granted"'; malformed_row "a string"
write_store '{"k":1}'; malformed_row "a repository value that is not an object"
write_store "$(jq -cn --arg k "$KEY" '{($k): {antigravity: true}}')"; malformed_row "an entry that is true"
write_store "$(jq -cn --arg k "$KEY" '{($k): {antigravity: {date: "2026-01-01T00:00:00Z", risk_version: "1"}}}')"; malformed_row "risk_version as a string"
write_store "$(jq -cn --arg k "$KEY" '{($k): {antigravity: {date: "2026-01-01T00:00:00Z"}}}')"; malformed_row "an entry with no risk_version"
write_store "$(jq -cn --arg k "$KEY" '{($k): {antigravity: {risk_version: 1}}}')"; malformed_row "an entry with no date"
write_store "$(jq -cn --arg k "$KEY" --argjson e "$VALID_ENTRY" '{($k): {antigravity: $e}}') {}"; malformed_row "two JSON documents"
write_store "$(jq -cn --arg k "$KEY" --argjson e "$VALID_ENTRY" '{($k): {antigravity: $e}}' | sed 's/}$//')"; malformed_row "a truncated file"
write_store "$(jq -cn --arg k "$KEY" --argjson e "$VALID_ENTRY" '{($k): {antigravity: $e}, "other": {"claude": null}}')"; malformed_row "a bad entry under another repository"
{ jq -cn --arg k "$KEY" --argjson e "$VALID_ENTRY" '{($k): {antigravity: $e}}'; head -c 1100000 /dev/zero | tr '\000' ' '; } > "$STORE"
malformed_row "larger than 1 MiB"

fresh_store
mkdir -p "$STORE_DIR/consent.json"
CWD="$REPO" run_host consent antigravity --check
RC1="$RC"; O1="$OUT"
CWD="$REPO" run_host consent antigravity --accept --risk-version 1
[ "$RC1" = 2 ] && [ -z "$O1" ] && [ "$RC" = 2 ] && [ -z "$OUT" ] && [ -d "$STORE" ]
check "a directory where the store should be: --check and --accept exit 2" $?
if [ "$(id -u)" != 0 ]; then
  fresh_store
  write_store "$(jq -cn --arg k "$KEY" --argjson e "$VALID_ENTRY" '{($k): {antigravity: $e}}')"
  chmod 000 "$STORE"
  CWD="$REPO" run_host consent antigravity --check
  [ "$RC" = 2 ] && [ -z "$OUT" ]
  check "an unreadable store: --check exits 2" $?
  chmod 600 "$STORE"
  fresh_store
  chmod 500 "$XDG_CONFIG_HOME"
  CWD="$REPO" run_host consent antigravity --accept --risk-version 1
  [ "$RC" = 2 ] && [ -z "$OUT" ] && [ ! -e "$STORE" ]
  check "a store directory that cannot be created: --accept exits 2" $?
  chmod 700 "$XDG_CONFIG_HOME"
fi

# A tracked consent file means someone tried to share consent: not granted for anyone.
fresh_store
CWD="$REPO" run_host consent antigravity --accept --risk-version 1
mkdir -p "$REPO/.metaswarm"
for f in consent.json consent.yaml external-tools.local.yaml; do
  printf '{}\n' > "$REPO/.metaswarm/$f"
  CWD="$REPO" run_host consent antigravity --check
  [ "$RC" = 0 ]
  check "an untracked .metaswarm/$f does not block a granted entry" $?
  git -C "$REPO" add -f ".metaswarm/$f"
  CWD="$REPO" run_host consent antigravity --check
  [ "$RC" = 1 ] && [ "$(j .granted)" = false ] && [ "$(j .reason)" = tracked_file ] && one_json_line
  check "a tracked .metaswarm/$f → --check exits 1 (reason tracked_file) despite a valid entry" $?
  CWD="$REPO/sub/dir" run_host consent antigravity --check
  [ "$RC" = 1 ] && [ "$(j .reason)" = tracked_file ]
  check "a tracked .metaswarm/$f is seen from a subdirectory" $?
  git -C "$REPO" rm -q --cached ".metaswarm/$f"
  rm -f "$REPO/.metaswarm/$f"
  CWD="$REPO" run_host consent antigravity --check
  [ "$RC" = 0 ]
  check "after git rm --cached .metaswarm/$f the entry counts again" $?
done
mkdir -p "$REPO/sub/.metaswarm"
printf '{}\n' > "$REPO/sub/.metaswarm/notes.json"
git -C "$REPO" add -f sub/.metaswarm/notes.json
CWD="$REPO" run_host consent antigravity --check
[ "$RC" = 0 ]
check "an unrelated tracked file does not block consent" $?
git -C "$REPO" rm -q --cached sub/.metaswarm/notes.json

# --revoke is the inverse of --accept.
fresh_store
CWD="$REPO" run_host consent antigravity --revoke
[ "$RC" = 0 ] && [ ! -e "$STORE" ] && one_json_line
check "--revoke with no store exits 0 and creates nothing" $?
CWD="$REPO" run_host consent antigravity --accept --risk-version 1
CWD="$REPO" run_host consent claude --accept --risk-version 1
CWD="$OTHER" run_host consent antigravity --accept --risk-version 1
CLAUDE_DATE="$(sj --arg k "$KEY" '.[$k].claude.date')"
CWD="$REPO" run_host consent antigravity --revoke
[ "$RC" = 0 ] && [ "$(j .granted)" = false ] && one_json_line
check "--revoke exits 0" $?
CWD="$REPO" run_host consent antigravity --check
[ "$RC" = 1 ] && [ "$(j .reason)" = no_entry ] && [ "$(sj --arg k "$KEY" '.[$k] | has("antigravity")')" = false ]
check "--check after --revoke exits 1 and the entry is gone" $?
CWD="$REPO" run_host consent claude --check
RC1="$RC"
CWD="$OTHER" run_host consent antigravity --check
[ "$RC1" = 0 ] && [ "$RC" = 0 ] && [ "$(sj --arg k "$KEY" '.[$k].claude.date')" = "$CLAUDE_DATE" ]
check "--revoke leaves the other tool's entry and the other repository's entry alone" $?
[ "$(file_mode "$STORE")" = 600 ] && [ "$(file_mode "$STORE_DIR")" = 700 ] && no_stray_files
check "the store is still mode 600 under a mode 700 directory after --revoke" $?
CWD="$CLINKED" run_host consent claude --revoke
CWD="$REPO" run_host consent claude --check
[ "$RC" = 1 ] && [ "$(sj --arg k "$KEY" 'has($k)')" = false ]
check "--revoke from a linked worktree removes the repository's entry (no empty key left)" $?
CWD="$REPO" run_host consent antigravity --accept --risk-version 1
CWD="$REPO" run_host consent antigravity --check
[ "$RC" = 0 ]
check "--accept after --revoke grants again" $?

# --list
CWD="$REPO" run_host consent claude --accept --risk-version 1
CWD="$REPO" run_host consent --list
[ "$RC" = 0 ] && [ "$(j .repo)" = "$KEY" ] && [ "$(j 'keys | join(",")')" = "entries,repo" ] &&
  [ "$(j '.entries | keys | join(",")')" = "antigravity,claude" ] && [ "$(j .entries.antigravity.risk_version)" = 1 ] && one_json_line
check "--list prints {repo, entries} for this repository only" $?
THIRD="$(mk_repo "$TMP_BASE/consent-third")"
CWD="$THIRD" run_host consent --list
[ "$RC" = 0 ] && [ "$(j .repo)" = "$(repo_key "$THIRD")" ] && [ "$(j '.entries | length')" = 0 ] && one_json_line
check "--list in a repository with no entry prints empty entries" $?
CWD="$REPO" run_host consent antigravity --list
[ "$RC" = 2 ] && [ -z "$OUT" ]
check "--list with a tool → exit 2" $?

# --statement
run_host consent antigravity --statement --json
[ "$RC" = 0 ] && [ "$(j .tool)" = antigravity ] && [ "$(j '.risk_version | tojson')" = 1 ] &&
  [ "$(j 'keys | join(",")')" = "risk_version,statement,tool" ] && one_json_line &&
  j .statement | grep -q 'antigravity' && j .statement | grep -q 'any command' &&
  j .statement | grep -q 'outside the worktree' && j .statement | grep -q 'HOME'
check "--statement --json has risk_version 1 and the risk text naming antigravity" $?
STATEMENT_A="$(j .statement)"
run_host consent claude --statement --json
[ "$RC" = 0 ] && [ "$(j .tool)" = claude ] && j .statement | grep -q 'claude' && ! j .statement | grep -q 'antigravity' &&
  j .statement | grep -q 'deny rules'
check "--statement --json for claude names claude (and the deny-rules limit), not antigravity" $?
run_host consent antigravity --statement
[ "$RC" = 0 ] && [ "$OUT" = "$STATEMENT_A" ]
check "--statement without --json prints the same text" $?
run_host consent antigravity --check --json
[ "$RC" = 2 ] && [ -z "$OUT" ]
check "--json without --statement → exit 2" $?

# No terminal and no mode: exit 2 at once; a piped tool name is not a yes.
fresh_store
START=$SECONDS
RC=0
OUT="$(cd "$REPO" && PATH="$TOOLS" "$BASH" "$HOSTSH" consent antigravity </dev/null 2>"$TMP_BASE/err")" || RC=$?
ERR="$(cat "$TMP_BASE/err")"
[ "$RC" = 2 ] && [ -z "$OUT" ] && [ $((SECONDS - START)) -le 2 ] && [ ! -e "$STORE" ] &&
  printf '%s' "$ERR" | grep -qF -- "$HOSTSH_Q consent antigravity --accept" &&
  printf '%s' "$ERR" | grep -qF -- "$HOSTSH_Q consent antigravity --statement --json"
check "no terminal and no mode → exit 2 within 2 s, message names --accept with the absolute path" $?
RC=0
OUT="$(cd "$REPO" && printf 'antigravity\n' | PATH="$TOOLS" "$BASH" "$HOSTSH" consent antigravity 2>/dev/null)" || RC=$?
[ "$RC" = 2 ] && [ -z "$OUT" ] && [ ! -e "$STORE" ]
check "the tool name piped on stdin (no terminal) grants nothing → exit 2" $?

# Interactive: on a terminal the statement is shown and only the exact tool name grants.
SCRIPT_BIN="$(command -v script || true)"
TTY_FLAVOR=none
if [ -n "$SCRIPT_BIN" ]; then
  if "$SCRIPT_BIN" -q /dev/null true </dev/null >/dev/null 2>&1; then TTY_FLAVOR=bsd
  elif "$SCRIPT_BIN" -qec true /dev/null </dev/null >/dev/null 2>&1; then TTY_FLAVOR=linux; fi
fi
# run_tty <typed input> <resolver args...>: runs the resolver in $CWD on a pseudo-terminal; sets OUT.
run_tty() {
  local input="$1" cmd
  shift
  if [ "$TTY_FLAVOR" = bsd ]; then
    OUT="$(cd "$CWD" && { printf '%s' "$input"; sleep 1; } | PATH="$TOOLS" "$SCRIPT_BIN" -q /dev/null "$BASH" "$HOSTSH" "$@" 2>&1)"
  else
    cmd="$(printf '%q ' "$BASH" "$HOSTSH" "$@")"
    OUT="$(cd "$CWD" && { printf '%s' "$input"; sleep 1; } | PATH="$TOOLS" SHELL="$BASH" "$SCRIPT_BIN" -qec "$cmd" /dev/null 2>&1)"
  fi
}
[ "$TTY_FLAVOR" != none ]
check "a pseudo-terminal tool (script) is available for the interactive rows" $?
if [ "$TTY_FLAVOR" != none ]; then
  for typed in yes A claude ANTIGRAVITY "antigravity x" " antigravity" ""; do
    fresh_store
    CWD="$REPO" run_tty "$typed
" consent antigravity
    CWD="$REPO" run_host consent antigravity --check
    [ "$RC" = 1 ] && [ ! -e "$STORE" ]
    check "interactive: typing '$typed' grants nothing" $?
  done
  fresh_store
  CWD="$REPO" run_tty "antigravity
" consent antigravity
  TTY_OUT="$OUT"
  CWD="$REPO" run_host consent antigravity --check
  [ "$RC" = 0 ] && [ "$(file_mode "$STORE")" = 600 ] && [ "$(file_mode "$STORE_DIR")" = 700 ]
  check "interactive: typing the tool name grants (store 600 under 700)" $?
  printf '%s' "$TTY_OUT" | grep -q 'any command' && printf '%s' "$TTY_OUT" | grep -q 'type the tool name'
  check "interactive: the statement is printed and the prompt asks to type the tool name" $?
fi

# Hostile repository paths key correctly and run nothing.
fresh_store
HOSTILE_PARENT="$TMP_BASE/we ird:\"q\$(touch \$SENTINEL);x'y\\z"
HCREPO="$(mk_repo "$HOSTILE_PARENT/re po")"
HKEY="$(repo_key "$HCREPO")"
CWD="$HCREPO" run_host consent antigravity --accept --risk-version 1
RC1="$RC"
CWD="$HCREPO" run_host consent antigravity --check
[ "$RC1" = 0 ] && [ "$RC" = 0 ] && [ "$(sj 'keys | length')" = 1 ] && [ "$(sj 'keys[0]')" = "$HKEY" ] && [ ! -e "$SENTINEL" ]
check "a repository path with a space, colon, quotes, backslash and \$() keys correctly" $?
CWD="$HCREPO" run_host consent --list
[ "$RC" = 0 ] && [ "$(j .repo)" = "$HKEY" ] && [ "$(j '.entries | keys | join(",")')" = antigravity ]
check "--list in the hostile-path repository reports the same key" $?
CWD="$REPO" run_host consent antigravity --check
[ "$RC" = 1 ]
check "the hostile-path entry grants nothing to another repository" $?
CWD="$HCREPO" run_host consent antigravity --revoke
CWD="$HCREPO" run_host consent antigravity --check
[ "$RC" = 1 ] && [ ! -e "$SENTINEL" ]
check "--revoke works in the hostile-path repository" $?

# Hostile or unknown tool names are refused and never echoed.
fresh_store
for t in codex gemini host Antigravity "antigravity x" 'antigravity"; touch "$SENTINEL"; "' '$(touch "$SENTINEL")' '../../etc/passwd' 'XECHOX' ''; do
  ok=0
  for mode in --check "--accept --risk-version 1" --revoke "--statement --json"; do
    # shellcheck disable=SC2086  # word-split the mode on purpose
    CWD="$REPO" run_host consent "$t" $mode
    { [ "$RC" = 2 ] && [ -z "$OUT" ]; } || ok=1
    if [ -n "$t" ] && printf '%s' "$ERR" | grep -qF -- "$t"; then
      case "$t" in codex | gemini | host) ;; *) ok=1 ;; esac
    fi
  done
  [ "$ok" = 0 ] && [ ! -e "$STORE" ] && [ ! -e "$SENTINEL" ]
  check "consent with tool '$t' → exit 2 in every mode, nothing written, name not echoed" $?
done
CWD="$REPO" run_host consent --check
[ "$RC" = 2 ] && [ -z "$OUT" ]
check "consent --check without a tool → exit 2" $?
CWD="$REPO" run_host consent antigravity claude --check
[ "$RC" = 2 ] && [ -z "$OUT" ]
check "consent with two tools → exit 2" $?
CWD="$REPO" run_host consent antigravity --check --revoke
[ "$RC" = 2 ] && [ -z "$OUT" ]
check "two modes at once → exit 2" $?
CWD="$REPO" run_host consent antigravity --accept --accept --risk-version 1
[ "$RC" = 2 ] && [ -z "$OUT" ] && [ ! -e "$STORE" ]
check "a mode given twice → exit 2" $?
CWD="$REPO" run_host family codex --check
[ "$RC" = 2 ] && [ -z "$OUT" ]
check "a consent flag on another subcommand → exit 2" $?
CWD="$REPO" run_host --accept --risk-version 1
[ "$RC" = 2 ] && [ -z "$OUT" ] && [ ! -e "$STORE" ]
check "a consent flag with no subcommand → exit 2" $?
CWD="$REPO" run_host consent antigravity --check --host codex
[ "$RC" = 1 ] && [ "$(j .reason)" = no_entry ]
check "the global --host option is accepted by consent" $?

# Could not check: not a repository, old git, no usable config home.
fresh_store
run_host consent antigravity --check
RC1="$RC"; O1="$OUT"
run_host consent antigravity --accept --risk-version 1
RC2="$RC"; O2="$OUT"
run_host consent --list
[ "$RC1" = 2 ] && [ -z "$O1" ] && [ "$RC2" = 2 ] && [ -z "$O2" ] && [ "$RC" = 2 ] && [ -z "$OUT" ] && [ ! -e "$STORE" ]
check "outside a git repository: --check, --accept and --list exit 2, nothing written" $?
CWD="$BARE" run_host consent antigravity --check
[ "$RC" = 2 ] && [ -z "$OUT" ]
check "in a bare repository (no work tree to check for tracked files): --check exits 2" $?
CWD="$REPO" RUNPATH="$OLDGIT:$TOOLS" FAKE_GIT_VERSION=2.30.9 run_host consent antigravity --check
[ "$RC" = 2 ] && [ -z "$OUT" ] && printf '%s' "$ERR" | grep -q 'git 2.31 or newer is required'
check "git older than 2.31: --check exits 2" $?
NOGIT="$TMP_BASE/tools-nogit"
mkdir -p "$NOGIT"
for t in "$TOOLS"/*; do
  [ "$(basename "$t")" = git ] || ln -s "$(readlink "$t")" "$NOGIT/$(basename "$t")"
done
CWD="$REPO" RUNPATH="$NOGIT" run_host consent antigravity --check
[ "$RC" = 2 ] && [ -z "$OUT" ]
check "without git: --check exits 2" $?

SAVED_XDG="$XDG_CONFIG_HOME"
unset XDG_CONFIG_HOME
CWD="$REPO" run_host consent antigravity --accept --risk-version 1
[ "$RC" = 0 ] && [ "$(file_mode "$HOME/.config/metaswarm/consent.json")" = 600 ] && [ "$(file_mode "$HOME/.config/metaswarm")" = 700 ]
check "without XDG_CONFIG_HOME the store is \$HOME/.config/metaswarm/consent.json" $?
rm -f "$HOME/.config/metaswarm/consent.json"
export XDG_CONFIG_HOME="relative/dir"
CWD="$REPO" run_host consent antigravity --accept --risk-version 1
[ "$RC" = 0 ] && [ -f "$HOME/.config/metaswarm/consent.json" ] && [ ! -e "$REPO/relative" ]
check "a relative XDG_CONFIG_HOME is ignored (the store never lands inside the repository)" $?
rm -f "$HOME/.config/metaswarm/consent.json"
unset XDG_CONFIG_HOME
RC=0
OUT="$(cd "$REPO" && HOME="" PATH="$TOOLS" "$BASH" "$HOSTSH" consent antigravity --accept --risk-version 1 2>/dev/null)" || RC=$?
RC1="$RC"; O1="$OUT"
RC=0
OUT="$(cd "$REPO" && HOME="" PATH="$TOOLS" "$BASH" "$HOSTSH" consent antigravity --check 2>/dev/null)" || RC=$?
[ "$RC1" = 2 ] && [ -z "$O1" ] && [ "$RC" = 2 ] && [ -z "$OUT" ] && [ ! -e "$REPO/.config" ] && [ ! -e /.config/metaswarm ]
check "no XDG_CONFIG_HOME and no HOME: --accept and --check exit 2" $?
export XDG_CONFIG_HOME="$SAVED_XDG"

# Messages that name the command print its absolute path, also when it is run through a symlink.
mkdir -p "$TMP_BASE/linkbin"
ln -s "$HOSTSH" "$TMP_BASE/linkbin/metaswarm-host.sh"
RC=0
OUT="$(cd "$REPO" && PATH="$TMP_BASE/linkbin:$TOOLS" metaswarm-host.sh consent claude </dev/null 2>"$TMP_BASE/err")" || RC=$?
ERR="$(cat "$TMP_BASE/err")"
[ "$RC" = 2 ] && printf '%s' "$ERR" | grep -qF -- "$HOSTSH_Q consent claude --accept" &&
  ! printf '%s' "$ERR" | grep -q "linkbin"
check "run by bare name through a symlink: the message still prints the absolute physical path" $?

echo "== consent lock"

# Concurrent writers to the one shared store: every read-modify-write holds the lock, so no
# accept and no revoke is lost. Each round: 8 accepts in 8 repositories and one revoke in
# OTHER, all at once; afterwards all 8 entries exist and OTHER's entry is gone.
LOCK_REPOS=()
for n in 1 2 3 4 5 6 7 8; do LOCK_REPOS+=("$(mk_repo "$TMP_BASE/lock-repo-$n")"); done
# Each writer's exit code and stderr are kept, so a failure says whether a writer failed (exit 2,
# loudly) or an entry was lost silently (every writer exit 0).
lost=0
why=""
for round in 1 2 3 4 5; do
  fresh_store
  CWD="$OTHER" run_host consent antigravity --accept --risk-version 1
  pids=()
  n=0
  for r in "${LOCK_REPOS[@]}"; do
    n=$((n + 1))
    ( cd "$r" && PATH="$RUNPATH" "$BASH" "$HOSTSH" consent claude --accept --risk-version 1 >/dev/null 2>"$TMP_BASE/lock-err-$n" ) &
    pids+=("$!")
  done
  ( cd "$OTHER" && PATH="$RUNPATH" "$BASH" "$HOSTSH" consent antigravity --revoke >/dev/null 2>"$TMP_BASE/lock-err-0" ) &
  pids+=("$!")
  n=0
  for p in "${pids[@]}"; do
    n=$((n + 1))
    rc=0
    wait "$p" || rc=$?
    [ "$rc" = 0 ] || { lost=1; why="$why [round $round writer $n exit $rc: $(cat "$TMP_BASE"/lock-err-* 2>/dev/null | tr '\n' ' ')]"; }
  done
  for r in "${LOCK_REPOS[@]}"; do
    [ "$(sj --arg k "$(repo_key "$r")" '.[$k].claude.risk_version')" = 1 ] || { lost=1; why="$why [round $round: entry lost for $r]"; }
  done
  [ "$(sj --arg k "$(repo_key "$OTHER")" 'has($k)')" = false ] || { lost=1; why="$why [round $round: revoke lost]"; }
  no_stray_files || { lost=1; why="$why [round $round: left $(find "$STORE_DIR" -mindepth 1 ! -name consent.json | tr '\n' ' ')]"; }
done
check "concurrent --accept and --revoke in different repositories never lose an entry (and leave no lock behind)${why:+:$why}" "$lost"

# A lock held by someone else: the writer waits, then fails cleanly; nothing is written and the
# other holder's lock is left in place.
fresh_store
CWD="$REPO" run_host consent claude --accept --risk-version 1
cp "$STORE" "$TMP_BASE/store.before"
mkdir "$STORE_DIR/.lock"
CWD="$REPO" run_host consent antigravity --accept --risk-version 1
[ "$RC" = 2 ] && [ -z "$OUT" ] && printf '%s' "$ERR" | grep -q 'lock' && printf '%s' "$ERR" | grep -qF "$STORE_DIR/.lock" &&
  cmp -s "$STORE" "$TMP_BASE/store.before" && [ -d "$STORE_DIR/.lock" ]
check "a held lock: --accept exits 2 with a message naming the lock; the store is unchanged and the lock stays" $?
CWD="$REPO" run_host consent claude --revoke
[ "$RC" = 2 ] && cmp -s "$STORE" "$TMP_BASE/store.before"
check "a held lock: --revoke exits 2 and the store is unchanged" $?
rmdir "$STORE_DIR/.lock"
CWD="$REPO" run_host consent antigravity --accept --risk-version 1
[ "$RC" = 0 ] && no_stray_files
check "once the lock is released --accept works again" $?

# --revoke with no store yet, while a writer holds the lock: revoke waits for that writer, so a
# grant the writer is creating is still revoked (never "no store, nothing to revoke" unlocked).
fresh_store
mkdir -p "$STORE_DIR/.lock"
( cd "$REPO" && PATH="$RUNPATH" "$BASH" "$HOSTSH" consent antigravity --revoke >/dev/null 2>&1 ) &
rpid=$!
sleep 1
write_store "{\"$KEY\":{\"antigravity\":{\"date\":\"2026-01-01T00:00:00Z\",\"risk_version\":1}}}"
rmdir "$STORE_DIR/.lock"
rrc=0
wait "$rpid" || rrc=$?
[ "$rrc" = 0 ] && [ "$(sj --arg k "$KEY" 'has($k)')" = false ] && no_stray_files
check "--revoke with no store and a held lock waits for the writer, then removes the grant it wrote" $?

# A mkdir that exits 0 when the directory already exists (uutils coreutils on Ubuntu 25.10+/26.04
# loses the EEXIST race this way): the lock must not depend on an external tool's exit status.
mkdir -p "$TMP_BASE/lying"
REAL_MKDIR="$(command -v mkdir)"
cat > "$TMP_BASE/lying/mkdir" <<LYING
#!/bin/bash
for last in "\$@"; do :; done
if [ -d "\$last" ]; then exit 0; fi
exec "$REAL_MKDIR" "\$@"
LYING
chmod +x "$TMP_BASE/lying/mkdir"
for held in dir file; do
  fresh_store
  CWD="$REPO" run_host consent claude --accept --risk-version 1
  cp "$STORE" "$TMP_BASE/store.before"
  if [ "$held" = dir ]; then mkdir "$STORE_DIR/.lock"; else : > "$STORE_DIR/.lock"; fi
  CWD="$REPO" RUNPATH="$TMP_BASE/lying:$TOOLS" run_host consent antigravity --accept --risk-version 1
  [ "$RC" = 2 ] && [ -z "$OUT" ] && cmp -s "$STORE" "$TMP_BASE/store.before" && [ -e "$STORE_DIR/.lock" ]
  check "a lying mkdir and a held lock ($held): --accept exits 2, store unchanged, lock stays" $?
  CWD="$REPO" RUNPATH="$TMP_BASE/lying:$TOOLS" run_host consent claude --revoke
  [ "$RC" = 2 ] && [ -z "$OUT" ] && cmp -s "$STORE" "$TMP_BASE/store.before" && [ -e "$STORE_DIR/.lock" ]
  check "a lying mkdir and a held lock ($held): --revoke exits 2, store unchanged, lock stays" $?
  if [ "$held" = dir ]; then rmdir "$STORE_DIR/.lock"; else rm -f "$STORE_DIR/.lock"; fi
done

echo "== reviewers"

# Trivial codex and gemini binaries: reviewers only checks that an adapter's CLI is on PATH.
for b in codex gemini; do
  printf '#!/bin/sh\nexit 0\n' > "$FAKES/$b"
  chmod +x "$FAKES/$b"
done
RREPO="$(mk_repo "$TMP_BASE/reviewers-repo")"
RCFG="$TMP_BASE/reviewers cfg.yaml"
ALL_ORDER='["codex", "gemini", "antigravity", "claude", "host"]'
# rcfg <codex> <gemini> <antigravity> <claude> [<escalation_order flow list>]: writes $RCFG.
rcfg() {
  {
    printf 'adapters:\n'
    printf '  codex:\n    enabled: %s\n' "$1"
    printf '  gemini:\n    enabled: %s\n' "$2"
    printf '  antigravity:\n    enabled: %s\n' "$3"
    printf '  claude:\n    enabled: %s\n' "$4"
    if [ "$#" -ge 5 ]; then printf 'routing:\n  escalation_order: %s\n' "$5"; fi
  } > "$RCFG"
}
# rv [--host H ...]: reviewers in $RREPO with the fakes on PATH and $RCFG.
rv() { CWD="$RREPO" RUNPATH="${RV_PATH:-$FAKES:$TOOLS}" run_host reviewers --config "$RCFG" "$@"; }
jl() { j "$1 | join(\",\")"; }
# excl <tool> <command>: the reason of that excluded entry (empty when there is none).
excl() { j ".excluded[] | select(.tool == \"$1\" and .command == \"$2\") | .reason"; }
excl_msg() { j ".excluded[] | select(.tool == \"$1\" and .command == \"$2\") | .message"; }
grant_both() {
  CWD="$RREPO" run_host consent antigravity --accept --risk-version 1
  CWD="$RREPO" run_host consent claude --accept --risk-version 1
}
fresh_store
grant_both

rcfg true false true false '["codex", "antigravity", "host"]'
rv --host claude
[ "$RC" = 0 ] && [ "$(jl .review)" = "codex,antigravity,host" ] && [ "$(jl .implement)" = "codex,antigravity,host" ] &&
  [ "$(j '.excluded | length')" = 0 ] && [ "$(j '.warnings | length')" = 0 ] && [ "$(j .host)" = claude ] &&
  [ "$(j 'keys | join(",")')" = "excluded,host,implement,review,warnings" ] && one_json_line
check "claude host, codex and antigravity enabled → review [codex, antigravity, host]" $?

rv --host codex
[ "$(jl .review)" = "antigravity,host" ] && [ "$(jl .implement)" = "antigravity,host" ] &&
  [ "$(excl codex review)" = same_family ] && [ "$(excl codex implement)" = same_family ] && [ "$(j '.excluded | length')" = 2 ] &&
  [ -n "$(excl_msg codex review)" ]
check "codex host → codex excluded same_family for review and implement" $?

rcfg true true true false "$ALL_ORDER"
rv --host antigravity
[ "$(jl .review)" = "codex,host" ] && [ "$(excl antigravity review)" = same_family ] && [ "$(excl gemini review)" = same_family ] &&
  [ "$(excl antigravity implement)" = same_family ] && [ "$(excl gemini implement)" = same_family ] && [ "$(j '.excluded | length')" = 4 ]
check "antigravity host → antigravity and gemini excluded same_family" $?
rv --host gemini
[ "$(jl .review)" = "codex,host" ] && [ "$(excl antigravity review)" = same_family ] && [ "$(excl gemini review)" = same_family ] &&
  [ "$(j '.excluded | length')" = 4 ]
check "gemini host → antigravity and gemini excluded same_family" $?
ANTIGRAVITY_AGENT=1 rv
[ "$(j .host)" = antigravity ] && [ "$(jl .review)" = "codex,host" ] && [ "$(excl antigravity review)" = same_family ]
check "ANTIGRAVITY_AGENT set (no --host) → routed as the antigravity host" $?

rcfg true false true true "$ALL_ORDER"
rv
[ "$RC" = 0 ] && [ "$(j .host)" = unknown ] && [ "$(jl .review)" = "codex,antigravity,host" ] &&
  [ "$(excl claude review)" = same_family ] && [ "$(excl claude implement)" = same_family ] &&
  [ "$(printf '%s' "$OUT" | jq -r --arg w "$UNKNOWN_WARNING" '[.warnings[] | select(. == $w)] | length')" = 1 ]
check "unknown host → routes as a Claude host: claude adapter excluded same_family, one unknown-host warning" $?
rv --host claude
[ "$(jl .review)" = "codex,antigravity,host" ] && [ "$(excl claude review)" = same_family ] && [ "$(j '.warnings | length')" = 0 ]
check "claude host with adapters.claude.enabled → claude adapter excluded same_family" $?

# The claude/host alias (C10).
rcfg true false false false '["codex", "claude"]'
rv --host codex
[ "$(jl .review)" = "host" ] && [ "$(jl .implement)" = "host" ] && [ "$(j '.excluded | map(.tool) | unique | join(",")')" = codex ]
check "alias: claude disabled under a codex host → the claude token means host" $?
rv --host antigravity
[ "$(jl .review)" = "codex,host" ] && [ "$(j '.excluded | length')" = 0 ] && [ "$(j '.warnings | length')" = 0 ]
check "alias: claude disabled under an antigravity host → [codex, host], claude adapter not listed anywhere" $?
rcfg false false false true '["claude", "codex"]'
rv --host codex
[ "$(jl .review)" = "claude,host" ] && [ "$(jl .implement)" = "claude,host" ] && [ "$(j '.excluded | length')" = 0 ]
check "alias: claude enabled under a codex host → the claude adapter" $?
rv --host claude
[ "$(jl .review)" = "host" ] && [ "$(excl claude review)" = same_family ]
check "alias: claude enabled under a claude host → the token means host" $?

# Consent decides implement only (C14), and the excluded entry carries the way to ask.
CWD="$RREPO" run_host consent claude --revoke
rv --host codex
[ "$(jl .review)" = "claude,host" ] && [ "$(jl .implement)" = "host" ] && [ "$(excl claude implement)" = consent ] &&
  [ -z "$(excl claude review)" ] && [ "$(j '.excluded | length')" = 1 ] &&
  excl_msg claude implement | grep -qF -- "$HOSTSH_Q consent claude --statement --json" &&
  excl_msg claude implement | grep -qF -- "$HOSTSH_Q consent claude --accept --risk-version"
check "claude enabled, unconsented → in review, excluded from implement (consent) with the absolute command" $?
rcfg false false true false '["antigravity", "host"]'
CWD="$RREPO" run_host consent antigravity --revoke
rv --host claude
[ "$(jl .review)" = "antigravity,host" ] && [ "$(jl .implement)" = "host" ] && [ "$(excl antigravity implement)" = consent ] &&
  excl_msg antigravity implement | grep -qF -- "$HOSTSH_Q consent antigravity --statement --json"
check "antigravity enabled, unconsented → in review, excluded from implement (consent)" $?
write_store "$(jq -cn --arg k "$(repo_key "$RREPO")" '{($k): {antigravity: {date: "2026-01-01T00:00:00Z", risk_version: 0}}}')"
rv --host claude
[ "$(jl .implement)" = "host" ] && [ "$(excl antigravity implement)" = consent ]
check "an older risk_version → excluded from implement (consent)" $?
write_store 'not json'
rv --host claude
[ "$RC" = 0 ] && [ "$(jl .review)" = "antigravity,host" ] && [ "$(jl .implement)" = "host" ] && [ "$(excl antigravity implement)" = consent ]
check "a malformed consent store → excluded from implement (consent); review unaffected" $?
fresh_store
write_store "$(jq -cn --arg k "$(repo_key "$OTHER")" '{($k): {antigravity: {date: "2026-01-01T00:00:00Z", risk_version: 1}}}')"
rv --host claude
[ "$(jl .implement)" = "host" ] && [ "$(excl antigravity implement)" = consent ]
check "another repository's acknowledgement → excluded from implement (consent)" $?
fresh_store
grant_both
mkdir -p "$RREPO/.metaswarm"
printf '{}\n' > "$RREPO/.metaswarm/consent.json"
git -C "$RREPO" add -f .metaswarm/consent.json
rv --host claude
[ "$(jl .review)" = "antigravity,host" ] && [ "$(jl .implement)" = "host" ] && [ "$(excl antigravity implement)" = consent ] &&
  excl_msg antigravity implement | grep -q 'tracked'
check "a tracked .metaswarm/consent.json → excluded from implement (consent), message says tracked" $?
git -C "$RREPO" rm -q --cached .metaswarm/consent.json
rm -f "$RREPO/.metaswarm/consent.json"
rv --host claude
[ "$(jl .implement)" = "antigravity,host" ] && [ "$(j '.excluded | length')" = 0 ]
check "with the acknowledgement and no tracked file → antigravity is in implement" $?
RLINKED="$TMP_BASE/reviewers linked wt"
git -C "$RREPO" worktree add -q "$RLINKED" -b reviewers-wt >/dev/null 2>&1
CWD="$RLINKED" RUNPATH="$FAKES:$TOOLS" run_host reviewers --config "$RCFG" --host claude
[ "$(jl .implement)" = "antigravity,host" ]
check "from a linked worktree the acknowledgement still counts for implement" $?
CWD="$TMP_BASE/cwd" RUNPATH="$FAKES:$TOOLS" run_host reviewers --config "$RCFG" --host claude
[ "$RC" = 0 ] && [ "$(jl .review)" = "antigravity,host" ] && [ "$(jl .implement)" = "host" ] && [ "$(excl antigravity implement)" = consent ]
check "outside a git repository consent cannot be checked → excluded from implement (consent)" $?
rcfg true true false false '["codex", "gemini", "host"]'
CWD="$TMP_BASE/cwd" RUNPATH="$FAKES:$TOOLS" run_host reviewers --config "$RCFG" --host claude
[ "$(jl .implement)" = "codex,gemini,host" ] && [ "$(j '.excluded | length')" = 0 ]
check "codex and gemini need no acknowledgement for implement" $?

# Old configs keep working: enabled-but-unlisted adapters, unknown tokens, no escalation_order.
rcfg true true true false '["codex", "gemini", "claude"]'
rv --host claude
[ "$(jl .review)" = "codex,gemini,antigravity,host" ] && [ "$(jl .implement)" = "codex,gemini,antigravity,host" ] &&
  [ "$(j '.warnings | length')" = 1 ] && j '.warnings[0]' | grep -q 'antigravity' && j '.warnings[0]' | grep -q 'escalation_order'
check "old [codex, gemini, claude] config with antigravity enabled → antigravity before host, one warning naming the line" $?
j '.warnings[0]' | grep -qF 'escalation_order: ["codex", "gemini", "antigravity", "claude"]'
check "the warning names the exact line to add" $?
rcfg true true true true '["codex", "gemini", "claude"]'
rv --host codex
[ "$(jl .review)" = "gemini,claude,antigravity,host" ] && [ "$(j '.warnings | length')" = 1 ]
check "no host token (claude is the adapter under a codex host) → the unlisted adapter goes at the end, host last" $?
rcfg true false true false '["host", "codex"]'
rv --host claude
[ "$(jl .review)" = "antigravity,host,codex" ] && [ "$(j '.warnings | length')" = 1 ]
check "an unlisted adapter is inserted before the first host token; a listed order is kept" $?
rcfg true false true false '["codex", "bogus", "antigravity"]'
rv --host claude
[ "$(jl .review)" = "codex,antigravity,host" ] && [ "$(j '.warnings | length')" = 1 ] && j '.warnings[0]' | grep -q 'dropped' &&
  ! j '.warnings[0]' | grep -q 'bogus'
check "[codex, bogus, antigravity] → bogus dropped with a warning (the token is not echoed); host appended" $?
rcfg true false false false '["codex", "$(touch \"$SENTINEL\")", "Codex", "host; rm x", "codex", "host", "host"]'
rv --host claude
[ "$(jl .review)" = "codex,host" ] && [ "$(j '.warnings | length')" = 1 ] && [ ! -e "$SENTINEL" ]
check "hostile and duplicate tokens: unknown dropped, duplicates removed (first wins), nothing runs" $?
rcfg true false false false '[]'
rv --host claude
[ "$(jl .review)" = "codex,host" ] && [ "$(j '.warnings | length')" = 1 ]
check "an empty escalation_order → enabled adapters, then host" $?
rcfg true false true false
rv --host claude
[ "$(jl .review)" = "codex,antigravity,host" ] && [ "$(j '.warnings | length')" = 0 ]
check "no routing.escalation_order → the default order [codex, antigravity, host], no warning" $?
rcfg true true true true
rv --host codex
[ "$(jl .review)" = "antigravity,gemini,claude,host" ] && [ "$(jl .implement)" = "antigravity,gemini,claude,host" ] &&
  [ "$(j '.warnings | length')" = 1 ] && j '.warnings[0]' | grep -q 'gemini' && j '.warnings[0]' | grep -q 'claude'
check "no escalation_order, other adapters enabled → default order, the others before host, one missing-line warning" $?
rcfg false false false false "$ALL_ORDER"
rv --host claude
[ "$(jl .review)" = "host" ] && [ "$(jl .implement)" = "host" ] && [ "$(j '.excluded | length')" = 0 ] && [ "$(j '.warnings | length')" = 0 ]
check "every adapter disabled → [host], nothing excluded (disabled adapters are omitted silently)" $?

# not_ready and unpinned_tools come from cheap checks only.
rcfg false false true false '["antigravity", "host"]'
FAKE_AGY_VERSION=1.6.0 rv --host claude
[ "$(jl .review)" = "host" ] && [ "$(jl .implement)" = "antigravity,host" ] && [ "$(excl antigravity review)" = unpinned_tools ] &&
  [ -z "$(excl antigravity implement)" ] && [ "$(j '.excluded | length')" = 1 ]
check "agy 1.6.0 → excluded from review (unpinned_tools), implement allowed when consented" $?
FAKE_AGY_VERSION=1.5.99 rv --host claude
[ "$(jl .review)" = "antigravity,host" ] && [ "$(j '.excluded | length')" = 0 ]
check "agy 1.5.99 (a patch release) stays in review" $?
FAKE_AGY_VERSION=1.5.21 rv --host claude
[ "$(jl .review)" = "host" ] && [ "$(jl .implement)" = "host" ] && [ "$(excl antigravity review)" = not_ready ] && [ "$(excl antigravity implement)" = not_ready ]
check "agy 1.5.21 (below the minimum) → not_ready for review and implement" $?
FAKE_AGY_VERSION=banana rv --host claude
[ "$(jl .review)" = "host" ] && [ "$(jl .implement)" = "host" ] && [ "$(excl antigravity review)" = not_ready ] && [ "$(excl antigravity implement)" = not_ready ]
check "an agy version that cannot be read → not_ready" $?
NOAGY="$TMP_BASE/fakes-noagy"
mkdir -p "$NOAGY"
make_fake_claude "$NOAGY"
RV_PATH="$NOAGY:$TOOLS" rv --host claude
[ "$(jl .review)" = "host" ] && [ "$(jl .implement)" = "host" ] && [ "$(excl antigravity review)" = not_ready ] && [ "$(excl antigravity implement)" = not_ready ]
check "no agy on PATH → not_ready" $?
CWD="$RREPO" run_host consent antigravity --revoke
RV_PATH="$NOAGY:$TOOLS" rv --host claude
[ "$(excl antigravity implement)" = not_ready ]
check "no agy on PATH and no acknowledgement → not_ready, not consent (the pre-run refusal order)" $?
grant_both
rcfg true true false true "$ALL_ORDER"
RV_PATH="$TOOLS" rv --host antigravity
[ "$(jl .review)" = "host" ] && [ "$(excl codex review)" = not_ready ] && [ "$(excl codex implement)" = not_ready ] &&
  [ "$(excl claude review)" = not_ready ] && [ "$(excl gemini review)" = same_family ]
check "no codex or claude binary on PATH → not_ready; same_family is decided first" $?
rcfg false false false true '["claude", "host"]'
FAKE_CLAUDE_VERSION=2.2.0 rv --host codex
[ "$(jl .review)" = "claude,host" ] && [ "$(jl .implement)" = "claude,host" ] && [ "$(j '.excluded | length')" = 0 ]
check "claude 2.2.0 (a newer minor) under --host codex stays in review and implement" $?
FAKE_CLAUDE_VERSION=2.1.301 rv --host codex
[ "$(jl .review)" = "host" ] && [ "$(jl .implement)" = "host" ] && [ "$(excl claude review)" = not_ready ] && [ "$(excl claude implement)" = not_ready ]
check "claude 2.1.301 (below the minimum) → not_ready" $?
FAKE_LOG="$TMP_BASE/rv-fakelog" rv --host codex
[ "$(grep -cv -e '^--version$' -e '^--$' "$TMP_BASE/rv-fakelog/claude.argv")" = 0 ] && [ ! -e "$TMP_BASE/rv-fakelog/agy.argv" ]
check "reviewers runs only '<cli> --version' on an enabled adapter's CLI (never health, never a disabled adapter)" $?

# Nested adapter runs get nothing to orchestrate.
rcfg true true true true "$ALL_ORDER"
METASWARM_ADAPTER_RUN=1 rv --host claude
[ "$RC" = 0 ] && [ "$(j '.review | length')" = 0 ] && [ "$(j '.implement | length')" = 0 ] && [ "$(j '.excluded | length')" = 0 ] && one_json_line
check "METASWARM_ADAPTER_RUN=1 → review, implement and excluded are all empty" $?
rm -f "$RCFG"
METASWARM_ADAPTER_RUN=1 rv --host claude
[ "$RC" = 0 ] && [ "$(j '.review | length')" = 0 ] && [ "$(j '.implement | length')" = 0 ]
check "METASWARM_ADAPTER_RUN=1 with no config → still empty (no host fallback inside an adapter run)" $?

# No config file.
rv --host codex
[ "$RC" = 0 ] && [ "$(jl .review)" = "host" ] && [ "$(jl .implement)" = "host" ] && [ "$(j '.excluded | length')" = 0 ] && one_json_line
check "no config file → review [host], implement [host]" $?
CWD="$RREPO" RUNPATH="$FAKES:$TOOLS" run_host reviewers --host claude
[ "$RC" = 0 ] && [ "$(jl .review)" = "host" ]
check "no --config and no .metaswarm/external-tools.yaml → [host]" $?
mkdir -p "$RREPO/.metaswarm"
printf 'adapters:\n  codex:\n    enabled: true\nrouting:\n  escalation_order: ["codex", "host"]\n' > "$RREPO/.metaswarm/external-tools.yaml"
CWD="$RLINKED" RUNPATH="$FAKES:$TOOLS" run_host reviewers --host claude
[ "$RC" = 0 ] && [ "$(jl .review)" = "codex,host" ]
check "no --config: a linked worktree reads the main checkout's config" $?
rm -f "$RREPO/.metaswarm/external-tools.yaml"
CWD="$BARE" RUNPATH="$FAKES:$TOOLS" run_host reviewers --host claude
[ "$RC" = 2 ] && [ -z "$OUT" ]
check "no --config in a bare repository → exit 2" $?
rv --host claude extra
[ "$RC" = 2 ] && [ -z "$OUT" ]
check "reviewers takes no argument → exit 2" $?

# Unreadable config values fail closed.
printf 'adapters:\n  codex:\n    enabled: true\n    allowed_commands: "npm test"\n  antigravity:\n    enabled: true\n    allowed_commands: "npm test"\nrouting:\n  escalation_order: ["codex", "antigravity", "host"]\n' > "$RCFG"
rv --host claude
[ "$(jl .review)" = "codex,antigravity,host" ] && [ "$(jl .implement)" = "codex,host" ] &&
  [ "$(excl antigravity implement)" = config_error ] && [ -z "$(excl antigravity review)" ] && [ "$(j '.excluded | length')" = 1 ]
check "unreadable adapters.antigravity.allowed_commands → implement config_error (review unaffected; codex.sh does not use the key)" $?
printf 'adapters:\n  claude:\n    enabled: true\n    allowed_commands: 7\nrouting:\n  escalation_order: ["claude", "host"]\n' > "$RCFG"
rv --host codex
[ "$(jl .review)" = "claude,host" ] && [ "$(jl .implement)" = "host" ] && [ "$(excl claude implement)" = config_error ]
check "unreadable adapters.claude.allowed_commands → implement config_error" $?
printf 'adapters:\n  claude:\n    enabled: true\n    allowed_commands: ["npm test; curl x $(touch \\"$SENTINEL\\")"]\nrouting:\n  escalation_order: ["claude", "host"]\n' > "$RCFG"
rv --host codex
[ "$(jl .implement)" = "claude,host" ] && [ "$(j '.excluded | length')" = 0 ] && [ ! -e "$SENTINEL" ]
check "a readable allowed_commands list with hostile text → implement allowed, nothing runs" $?
printf 'adapters:\n  codex:\n    enabled: yes\n  antigravity:\n    enabled: true\nrouting:\n  escalation_order: ["codex", "antigravity", "host"]\n' > "$RCFG"
rv --host claude
[ "$RC" = 0 ] && [ "$(jl .review)" = "antigravity,host" ] && [ "$(j '.excluded | length')" = 0 ] &&
  [ "$(j '.warnings | length')" = 1 ] && j '.warnings[0]' | grep -q 'adapters.codex.enabled'
check "unreadable adapters.codex.enabled → treated as disabled with a warning" $?
printf 'adapters:\n  codex:\n    enabled: true\n  antigravity:\n    enabled: true\nrouting:\n  escalation_order: "codex"\n' > "$RCFG"
rv --host claude
[ "$RC" = 0 ] && [ "$(jl .review)" = "host" ] && [ "$(jl .implement)" = "host" ] &&
  [ "$(excl codex review)" = config_error ] && [ "$(excl codex implement)" = config_error ] &&
  [ "$(excl antigravity review)" = config_error ] && [ "$(excl antigravity implement)" = config_error ] &&
  [ "$(j '.warnings | length')" = 1 ] && j '.warnings[0]' | grep -q 'escalation_order'
check "unreadable routing.escalation_order → enabled adapters excluded config_error, host only, one warning" $?
printf 'adapters:\n  codex:\n    enabled: true\n  antigravity:\n    enabled: true\nextra: &a 1\n' > "$RCFG"
rv --host claude
[ "$RC" = 0 ] && [ "$(jl .review)" = "host" ] && [ "$(jl .implement)" = "host" ] && [ "$(j '.excluded | length')" = 0 ] &&
  [ "$(j '.warnings | length')" -ge 1 ] && one_json_line
check "a config the reader refuses as a whole → every adapter treated as disabled with warnings, host only" $?
mkdir -p "$TMP_BASE/cfgdir.yaml"
CWD="$RREPO" RUNPATH="$FAKES:$TOOLS" run_host reviewers --config "$TMP_BASE/cfgdir.yaml" --host claude
[ "$RC" = 0 ] && [ "$(jl .review)" = "host" ] && [ "$(jl .implement)" = "host" ] && [ "$(j '.warnings | length')" -ge 1 ]
check "a config path that is not a readable file → host only with warnings (never 'no config')" $?
rcfg true false false false '["codex", "host"]'
HOSTILE_CFG="$HOSTILE_PARENT/cfg \$(touch \$SENTINEL).yaml"
cp "$RCFG" "$HOSTILE_CFG"
CWD="$HCREPO" RUNPATH="$FAKES:$TOOLS" run_host reviewers --config "$HOSTILE_CFG" --host claude
[ "$RC" = 0 ] && [ "$(jl .review)" = "codex,host" ] && [ ! -e "$SENTINEL" ]
check "a hostile --config path and repository path work and run nothing" $?

# The "Who uses what" table (design section 2): every host x enabled combination, all consented.
# allowed_for <host>: the adapters of another family, in escalation order.
allowed_for() {
  case "$1" in
    claude | unknown) echo "codex gemini antigravity" ;;
    codex) echo "gemini antigravity claude" ;;
    antigravity | gemini) echo "codex claude" ;;
  esac
}
grant_both
MATRIX_FAIL=0
MATRIX_ROWS=0
for h in claude codex antigravity gemini unknown; do
  for c in true false; do for g in true false; do for a in true false; do for cl in true false; do
    rcfg "$c" "$g" "$a" "$cl" "$ALL_ORDER"
    if [ "$h" = unknown ]; then rv; else rv --host "$h"; fi
    want="" want_excl=""
    for pair in "codex:$c" "gemini:$g" "antigravity:$a" "claude:$cl"; do
      t="${pair%%:*}"
      [ "${pair##*:}" = true ] || continue
      case " $(allowed_for "$h") " in
        *" $t "*) want="$want$t," ;;
        *) want_excl="$want_excl$t:review:same_family,$t:implement:same_family," ;;
      esac
    done
    want="${want}host|${want}host|$want_excl"
    got="$(j '(.review | join(",")) + "|" + (.implement | join(",")) + "|" + ([.excluded[] | "\(.tool):\(.command):\(.reason),"] | join(""))')"
    MATRIX_ROWS=$((MATRIX_ROWS + 1))
    if [ "$RC" != 0 ] || [ "$got" != "$want" ]; then
      MATRIX_FAIL=$((MATRIX_FAIL + 1))
      echo "    matrix mismatch: host=$h codex=$c gemini=$g antigravity=$a claude=$cl → $got (want $want)"
    fi
  done; done; done; done
done
[ "$MATRIX_ROWS" = 80 ] && [ "$MATRIX_FAIL" = 0 ]
check "who-uses-what matrix: 5 hosts x 16 enabled combinations (80 rows) route by family, host always last" $?
# The design table's own cells, spelled out (Claude Code: codex, antigravity; Codex: antigravity, claude;
# Antigravity and Gemini CLI: codex, claude), with every adapter enabled.
rcfg true true true true "$ALL_ORDER"
for row in "claude:codex,gemini,antigravity,host" "codex:gemini,antigravity,claude,host" "antigravity:codex,claude,host" "gemini:codex,claude,host"; do
  rv --host "${row%%:*}"
  [ "$(jl .review)" = "${row#*:}" ] && [ "$(jl .implement)" = "${row#*:}" ]
  check "host ${row%%:*}, everything enabled → [${row#*:}]" $?
done

[ ! -e "$SENTINEL" ]
check "no hostile string ran anything (sentinel absent at the end)" $?

echo ""
echo "Results: $PASS passed, $FAIL failed"
DONE=1
[ "$FAIL" -eq 0 ]
exit $?
