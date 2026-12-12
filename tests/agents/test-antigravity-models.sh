#!/usr/bin/env bash
# tests/agents/test-antigravity-models.sh
# The antigravity: key in .metaswarm/models.yaml, metaswarm-agents.sh antigravity-models |
# refresh-antigravity | stale-antigravity, and the built-in role → tier map of the antigravity
# adapter against the "Antigravity tiers" table in skills/external-tools/SKILL.md (#137, Task 6).
#
# Fake agy only (helpers.sh make_fake_agy); the real agy is never called. Bash 3.2 compatible.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
MA="$REPO_ROOT/bin/metaswarm-agents.sh"
ADAPTER="$REPO_ROOT/skills/external-tools/adapters/antigravity.sh"
SKILL="$REPO_ROOT/skills/external-tools/SKILL.md"
PASS=0
FAIL=0
# shellcheck source=tests/external-tools/helpers.sh
source "$REPO_ROOT/tests/external-tools/helpers.sh"
ms_neutral_env
TMP_BASE="$(mktemp -d)"
# bash 3.2 exits with the EXIT trap's status (0) when `set -u` aborts the script,
# so a crash would look like a pass. DONE is set only after the summary runs.
DONE=0
trap 'rm -rf "${TMP_BASE:?}" "${MS_NEUTRAL_ROOT:?}"; [ "$DONE" = 1 ] || { echo "ABORTED before summary" >&2; exit 1; }' EXIT

pass() { PASS=$((PASS + 1)); echo "  PASS: $1"; }
fail() { FAIL=$((FAIL + 1)); echo "  FAIL: $1"; }
check() { if [ "$2" = "0" ]; then pass "$1"; else fail "$1"; fi; }
contains() { case "$1" in *"$2"*) return 0 ;; esac; return 1; }

SAFE_PATH="/usr/bin:/bin:/usr/sbin:/sbin"
if PATH="$SAFE_PATH" command -v agy >/dev/null 2>&1; then
  echo "an agy binary is installed in a system directory; this suite cannot hide it" >&2
  exit 1
fi
FAKE="$TMP_BASE/fake"
mkdir -p "$FAKE"
make_fake_agy "$FAKE"
conf() {
  local kv
  printf 'FAKE_LOG=%q\n' "$TMP_BASE/fakelog" > "$FAKE/agy.conf"
  for kv in "$@"; do printf '%s=%q\n' "${kv%%=*}" "${kv#*=}" >> "$FAKE/agy.conf"; done
}
conf

N=0
new_proj() {
  N=$((N + 1))
  P="$TMP_BASE/p$N"
  mkdir -p "$P/.metaswarm"
  git -C "$P" init -q
}
# run_ma <args...>: sets OUT, ERR, RC. XPATH replaces the PATH (default: the fake agy first).
run_ma() {
  RC=0
  (cd "$P" && CLAUDE_PLUGIN_ROOT="$REPO_ROOT" PATH="${XPATH:-$FAKE:$SAFE_PATH}" bash "$MA" "$@" >"$TMP_BASE/out" 2>"$TMP_BASE/err") || RC=$?
  OUT="$(cat "$TMP_BASE/out")"
  ERR="$(cat "$TMP_BASE/err")"
}
# write_models <role=id>...: a models.yaml holding only those antigravity pins
write_models() {
  local pair
  { echo "roles:"; for pair in "$@"; do printf '  %s:\n    antigravity: %s\n' "${pair%%=*}" "${pair#*=}"; done; } > "$P/.metaswarm/models.yaml"
}

echo "== the antigravity: key"
new_proj
write_models coder=gemini-4-neon-high
run_ma resolve coder antigravity
[ "$RC" = 0 ] && [ "$OUT" = gemini-4-neon-high ]; check "the parser accepts antigravity: gemini-4-neon-high and resolve coder antigravity prints it" "$?"
run_ma resolve planner antigravity
[ "$RC" = 0 ] && [ -z "$OUT" ]; check "resolve prints nothing for a role without the key (the adapter's built-in tier applies)" "$?"
run_ma resolve coder claude
[ "$RC" = 0 ] && [ -n "$OUT" ]; check "the claude key still resolves beside it" "$?"
printf 'roles:\n  coder:\n    codex: gpt-x\n    antigravity: claude-opus-4\n' > "$P/.metaswarm/models.yaml"
run_ma resolve coder antigravity
{ [ "$RC" = 2 ] && contains "$ERR" "models.yaml:4: claude-* models are not allowed for antigravity"; }
check "antigravity: claude-opus-4 is rejected (exit 2, line number, the reason)" "$?"
write_models 'coder="-x"'
run_ma resolve coder antigravity
{ [ "$RC" = 2 ] && contains "$ERR" "models.yaml:3:"; }; check 'antigravity: "-x" is rejected (exit 2, line number)' "$?"
for bad in '"a b"' 'x;y' '$(id)' '.hidden' 'a/b'; do
  write_models "coder=$bad"
  run_ma resolve coder antigravity
  [ "$RC" = 2 ] && [ -z "$OUT" ]; check "antigravity: $bad is rejected (exit 2, nothing printed)" "$?"
done
printf 'escalation:\n  coder:\n    antigravity: gemini-4-neon-high\n' > "$P/.metaswarm/models.yaml"
run_ma resolve coder antigravity
[ "$RC" = 2 ]; check "antigravity: is not a key under escalation" "$?"
! grep -q 'antigravity:' "$REPO_ROOT/templates/models.yaml"; check "templates/models.yaml has no antigravity: line (older parsers exit 2 on an unknown host key)" "$?"
run_ma bogus
{ [ "$RC" = 64 ] && contains "$ERR" "antigravity-models | refresh-antigravity [--if-template] | stale-antigravity"; }
check "usage names the new subcommands (exit 64)" "$?"
head -20 "$MA" | grep -q 'antigravity-models' && head -20 "$MA" | grep -q 'refresh-antigravity' && head -20 "$MA" | grep -q 'stale-antigravity'
check "the header documents the three commands" "$?"

echo "== antigravity-models"
new_proj
run_ma antigravity-models
[ "$RC" = 0 ] && [ "$OUT" = "$(cut -f1 "$MS_FIXTURES/agy/models.txt")" ]; check "antigravity-models prints the ids of agy models (cut -f1)" "$?"
XPATH="$SAFE_PATH" run_ma antigravity-models
[ "$RC" = 1 ] && [ -z "$OUT" ] && [ -n "$ERR" ]; check "antigravity-models exits 1 with a reason when agy is missing" "$?"
conf FAKE_AGY_MODELS=fail
run_ma antigravity-models
[ "$RC" = 1 ] && [ -z "$OUT" ]; check "antigravity-models exits 1 when agy models fails" "$?"
conf FAKE_AGY_MODELS=empty
run_ma antigravity-models
[ "$RC" = 1 ] && [ -z "$OUT" ]; check "antigravity-models exits 1 when agy models prints nothing" "$?"
printf 'good-id\tGood\n-x\tLeading dash\nbad id\tSpace\n\nclaude-opus-5-5-low\tClaude\n' > "$TMP_BASE/models-odd.txt"
conf FAKE_AGY_MODELS="$TMP_BASE/models-odd.txt"
run_ma antigravity-models
[ "$OUT" = "good-id
claude-opus-5-5-low" ]; check "antigravity-models drops lines that are not a model id" "$?"
conf

echo "== fallback order (Carbon > Neon > Hydrogen, same or nearest lower effort)"
fb() { ( . "$MA"; agy_fallback_model "$1" "$2" ); }
cut -f1 "$MS_FIXTURES/agy/models.txt" > "$TMP_BASE/all.txt"
grep -v 'gemini-4-carbon-high' "$TMP_BASE/all.txt" > "$TMP_BASE/nocarbonhigh.txt"
grep -v 'carbon' "$TMP_BASE/all.txt" > "$TMP_BASE/nocarbon.txt"
grep -v -e 'carbon' -e 'neon' "$TMP_BASE/all.txt" > "$TMP_BASE/hydrogen.txt"
grep -v 'gemini-4' "$TMP_BASE/all.txt" > "$TMP_BASE/nogemini4.txt"
[ "$(fb gemini-4-carbon-high "$TMP_BASE/nocarbonhigh.txt")" = gemini-4-carbon-medium ]; check "carbon-high missing → carbon-medium (same tier, nearest lower effort)" "$?"
[ "$(fb gemini-4-carbon-high "$TMP_BASE/nocarbon.txt")" = gemini-4-neon-high ]; check "no Carbon → neon-high" "$?"
[ "$(fb gemini-4-carbon-high "$TMP_BASE/hydrogen.txt")" = gemini-4-hydrogen-high ]; check "no Carbon, no Neon → hydrogen-high" "$?"
[ "$(fb gemini-4-argon-medium "$TMP_BASE/all.txt")" = gemini-4-carbon-medium ]; check "an unknown tier at medium → carbon-medium (never above the pinned effort)" "$?"
[ "$(fb gemini-4-argon-low "$TMP_BASE/all.txt")" = gemini-4-carbon-low ]; check "a pin at low stays at low" "$?"
[ "$(fb gemini-4-argon-xhigh "$TMP_BASE/all.txt")" = gemini-4-carbon-high ]; check "a pin at xhigh: Carbon tops out at high" "$?"
[ "$(fb some-retired-model "$TMP_BASE/all.txt")" = gemini-4-carbon-high ]; check "a pin with no effort suffix starts at high" "$?"
[ -z "$(fb gemini-4-carbon-high "$TMP_BASE/nogemini4.txt")" ]; check "no gemini-4 model listed → no fallback" "$?"
FBC="$(fb gemini-4-carbon-high "$TMP_BASE/nogemini4.txt"; fb x "$TMP_BASE/all.txt")"
! contains "$FBC" claude; check "the fallback never picks a claude-* id" "$?"

echo "== stale-antigravity"
new_proj
run_ma stale-antigravity
[ "$RC" = 0 ] && contains "$OUT" "no models.yaml"; check "no models.yaml → exit 0" "$?"
write_models coder=gemini-4-neon-high supercoder=gemini-4-carbon-high
run_ma stale-antigravity
[ "$RC" = 0 ]; check "all pins listed → exit 0" "$?"
write_models coder=gemini-3-old-high supercoder=gemini-4-carbon-high planner=gemini-9-ultra
run_ma stale-antigravity
[ "$RC" = 1 ] && [ "$OUT" = "roles.coder.antigravity: gemini-3-old-high — not in agy's model list
roles.planner.antigravity: gemini-9-ultra — not in agy's model list" ]; check "stale pins are listed one per line, exit 1" "$?"
XPATH="$SAFE_PATH" run_ma stale-antigravity
[ "$RC" = 0 ] && [ -z "$OUT" ] && contains "$ERR" "not checked"; check "no agy: pins are not checked, said on stderr, exit 0 (never 'current')" "$?"
printf 'roles:\n  coder:\n    codex: gpt-x\n' > "$P/.metaswarm/models.yaml"
run_ma stale-antigravity
[ "$RC" = 0 ]; check "a models.yaml with no antigravity: pins → exit 0" "$?"

echo "== refresh-antigravity"
new_proj
run_ma refresh-antigravity
[ "$RC" = 0 ] && contains "$OUT" "nothing to refresh"; check "no models.yaml → nothing to refresh" "$?"
cat > "$P/.metaswarm/models.yaml" <<'Y'
# my models
roles:
  coder:
    claude: sonnet
    codex: gpt-x            # keep
    antigravity: gemini-3-old-high   # was fine once
  supercoder:
    antigravity: "gemini-4-carbon-high"
  planner:
    antigravity: 'gemini-9-ultra-low'
  debugger:
    gemini: pro
Y
cp "$P/.metaswarm/models.yaml" "$TMP_BASE/before.yaml"
chmod 640 "$P/.metaswarm/models.yaml"
run_ma refresh-antigravity
[ "$RC" = 0 ]; check "refresh-antigravity exits 0" "$?"
contains "$OUT" "roles.coder.antigravity: gemini-3-old-high -> gemini-4-carbon-high" && contains "$OUT" "roles.planner.antigravity: gemini-9-ultra-low -> gemini-4-carbon-low"
check "it prints each change" "$?"
diff <(sed -e 's/gemini-3-old-high/gemini-4-carbon-high/' -e 's/gemini-9-ultra-low/gemini-4-carbon-low/' "$TMP_BASE/before.yaml") "$P/.metaswarm/models.yaml" >/dev/null
check "only the stale antigravity: values change (comments, quotes, other keys and listed pins stay)" "$?"
[ "$(file_mode "$P/.metaswarm/models.yaml")" = 640 ]; check "the file mode is kept" "$?"
run_ma resolve planner antigravity
[ "$OUT" = gemini-4-carbon-low ]; check "the rewritten file still parses" "$?"
cp "$P/.metaswarm/models.yaml" "$TMP_BASE/after.yaml"
run_ma refresh-antigravity
[ "$RC" = 0 ] && cmp -s "$TMP_BASE/after.yaml" "$P/.metaswarm/models.yaml" && contains "$OUT" "already current"; check "a second refresh changes nothing" "$?"
[ -z "$(ls "$P/.metaswarm" | grep -v '^models.yaml$')" ]; check "no temp file is left beside models.yaml" "$?"

cp "$TMP_BASE/before.yaml" "$P/.metaswarm/models.yaml"
run_ma refresh-antigravity --if-template
[ "$RC" = 0 ] && cmp -s "$TMP_BASE/before.yaml" "$P/.metaswarm/models.yaml" && contains "$OUT" "template has no antigravity"
check "--if-template prints a notice and writes nothing (the template has no antigravity: keys)" "$?"
run_ma refresh-antigravity --bogus
[ "$RC" = 64 ]; check "an unknown flag is a usage error (exit 64)" "$?"
XPATH="$SAFE_PATH" run_ma refresh-antigravity
[ "$RC" = 0 ] && cmp -s "$TMP_BASE/before.yaml" "$P/.metaswarm/models.yaml" && contains "$OUT$ERR" "left as they are"; check "no agy: nothing is rewritten" "$?"
conf FAKE_AGY_MODELS="$TMP_BASE/nogemini4.txt"
run_ma refresh-antigravity
[ "$RC" = 0 ] && cmp -s "$TMP_BASE/before.yaml" "$P/.metaswarm/models.yaml"; check "no listed fallback: a stale pin is left as it is" "$?"
conf
printf 'roles:\n  coder:\n    antigravity: claude-opus-4\n' > "$P/.metaswarm/models.yaml"
run_ma refresh-antigravity
[ "$RC" = 2 ]; check "an invalid models.yaml is refused (exit 2), not rewritten" "$?"
write_models coder=gemini-3-old-high
chmod 444 "$P/.metaswarm/models.yaml"; chmod 555 "$P/.metaswarm"
run_ma refresh-antigravity
RCW=$RC
chmod 755 "$P/.metaswarm"; chmod 644 "$P/.metaswarm/models.yaml"
if [ "$(id -u)" = 0 ]; then pass "a read-only models.yaml: skipped as root"; else
  [ "$RCW" = 1 ] && grep -q 'gemini-3-old-high' "$P/.metaswarm/models.yaml"; check "a read-only models.yaml is left as it was (exit 1)" "$?"
fi

echo "== drift: the adapter's built-in tiers equal the SKILL.md table"
# AGY_TIERS in antigravity.sh: role=id lines. The "Antigravity tiers" table in SKILL.md:
# | role, role, ... | `id` | plus one "every other role" row.
TIERS="$(awk '/^AGY_TIERS="/ { on = 1; sub(/^AGY_TIERS="/, "") } on { line = $0; done = (line ~ /"$/); sub(/"$/, "", line); if (line != "") print line; if (done) exit }' "$ADAPTER" 2>/dev/null | LC_ALL=C sort)"
DEFAULT="$(sed -n 's/^AGY_DEFAULT_MODEL="\(.*\)"$/\1/p' "$ADAPTER" 2>/dev/null)"
TABLE="$(awk '/^#+ Antigravity tiers/ { on = 1; next } on && /^#/ { exit } on && /^\|/ { print }' "$SKILL" 2>/dev/null)"
TABLE_TIERS="$(printf '%s\n' "$TABLE" | awk -F'|' 'NR > 2 && $2 !~ /other role/ {
    id = $3; gsub(/[` ]/, "", id); n = split($2, roles, ",")
    for (i = 1; i <= n; i++) { r = roles[i]; gsub(/[` ]/, "", r); if (r != "") print r "=" id } }' | LC_ALL=C sort)"
TABLE_DEFAULT="$(printf '%s\n' "$TABLE" | awk -F'|' '$2 ~ /other role/ { id = $3; gsub(/[` ]/, "", id); print id }')"
[ -n "$TIERS" ] && [ "$(printf '%s\n' "$TIERS" | wc -l | tr -d ' ')" = 8 ]; check "antigravity.sh defines AGY_TIERS for the 8 tiered roles" "$?"
[ -n "$TABLE_TIERS" ]; check "SKILL.md has an 'Antigravity tiers' table" "$?"
[ -n "$TIERS" ] && [ "$TIERS" = "$TABLE_TIERS" ]; check "AGY_TIERS equals the SKILL.md table, role by role" "$?"
[ -n "$DEFAULT" ] && [ "$DEFAULT" = "$TABLE_DEFAULT" ]; check "AGY_DEFAULT_MODEL equals the table's 'every other role' row" "$?"
EXPECT="adversarial-reviewer=gemini-4-carbon-high
coder=gemini-4-neon-high
debugger=gemini-4-carbon-high
design-reviewer=gemini-4-carbon-high
mechanical-coder=gemini-4-hydrogen-medium
plan-reviewer=gemini-4-carbon-high
security-coder=gemini-4-carbon-high
supercoder=gemini-4-carbon-high"
[ "$TIERS" = "$EXPECT" ] && [ "$DEFAULT" = gemini-4-neon-high ]; check "the tiers are the confirmed C3 table" "$?"
for id in $(printf '%s\n' "$TIERS" | sed 's/.*=//' | sort -u) $DEFAULT; do
  grep -q "^$id	" "$MS_FIXTURES/agy/models.txt"; check "built-in id $id is in the recorded agy models list" "$?"
  case "$id" in claude-*) fail "built-in id $id is a claude-* id" ;; *) pass "built-in id $id is not a claude-* id" ;; esac
done
( . "$MA"; for r in $(printf '%s\n' "$TIERS" | sed 's/=.*//'); do is_role "$r" || exit 1; done ); check "every tiered role is a metaswarm role" "$?"

echo ""
echo "Results: $PASS passed, $FAIL failed"
DONE=1
[ "$FAIL" -eq 0 ]
