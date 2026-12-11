#!/usr/bin/env bash
# tests/external-tools/test-host-routing.sh
# bin/metaswarm-host.sh (#137): host resolution (C13), the family map, the agy/claude tested
# version ranges and the only shell reader of .metaswarm/external-tools.yaml.
# Sections: resolve, family, ranges, config (T2). T3 appends: consent, reviewers.
#
# Host-neutral: ms_neutral_env clears every host signal and points HOME/XDG at temp dirs, and
# every run gets a PATH that holds only the tools the resolver needs plus the fakes, so the
# result does not depend on the CLI that launched the suite or on a real agy/claude install.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
HOSTSH="$REPO_ROOT/bin/metaswarm-host.sh"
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
for t in bash env jq git awk sed tr wc cat dirname basename readlink mktemp rm sleep head grep mkdir; do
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
UNKNOWN_WARNING='metaswarm could not detect its host; set METASWARM_HOST or pass --host (claude|codex|antigravity|gemini)'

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
for k in budget.per_task_usd adapters.codex.sandbox adapters.codex.auth_env_var routing.default_implementer \
  routing.escalation_order adapters.host.enabled adapters.codex adapters snapshot 'adapters.codex.enabled; id' \
  'adapters.*.enabled' ''; do
  cfg_get "$k"
  [ "$RC" = 2 ] && [ -z "$OUT" ]
  check "requested key outside the allowlist ('$k') → exit 2" $?
done
cfg_get adapters.codex.enabled
[ "$RC" = 0 ] && [ "$(j '.value | tojson')" = true ]
check "keys outside the allowlist in the file are ignored" $?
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
[ "$RC" = 0 ] && [ "$(j '.value | tojson')" = null ]
check "default path: no config in the main checkout → null even when the linked worktree has one" $?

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

[ ! -e "$SENTINEL" ]
check "no hostile string ran anything (sentinel absent at the end)" $?

echo ""
echo "Results: $PASS passed, $FAIL failed"
DONE=1
[ "$FAIL" -eq 0 ]
exit $?
