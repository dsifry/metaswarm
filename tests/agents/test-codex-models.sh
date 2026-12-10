#!/usr/bin/env bash
# tests/agents/test-codex-models.sh
# metaswarm-agents.sh codex-models | refresh-codex | stale-codex: tier selection from Codex's
# model list, value-only rewrites of models.yaml, and stale-pin detection (#136).

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
MA="$REPO_ROOT/bin/metaswarm-agents.sh"
FIX="$SCRIPT_DIR/fixtures"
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

STRONG="design-reviewer plan-reviewer deep-researcher supercoder debugger security-coder adversarial-reviewer"
EVERYDAY="coder mechanical-coder"

N=0
# new_proj <models-fixture|none> <cache-fixture|none>: sets P (project) and CH (CODEX_HOME)
new_proj() {
  N=$((N + 1))
  P="$TMP_BASE/p$N"
  CH="$TMP_BASE/ch$N"
  mkdir -p "$P/.metaswarm" "$CH"
  git -C "$P" init -q
  if [ "$1" != none ]; then cp "$FIX/$1" "$P/.metaswarm/models.yaml"; fi
  if [ "$2" != none ]; then cp "$FIX/$2" "$CH/models_cache.json"; fi
}

# run_ma <args...>: sets OUT (stdout), ERR (stderr), RC
run_ma() {
  RC=0
  (cd "$P" && CLAUDE_PLUGIN_ROOT="$REPO_ROOT" CODEX_HOME="$CH" bash "$MA" "$@" >"$TMP_BASE/out" 2>"$TMP_BASE/err") || RC=$?
  OUT="$(cat "$TMP_BASE/out")"
  ERR="$(cat "$TMP_BASE/err")"
}

# write_models <role=slug>...: a models.yaml holding only those codex pins
write_models() {
  local pair
  { echo "roles:"; for pair in "$@"; do printf '  %s:\n    codex: %s\n' "${pair%%=*}" "${pair#*=}"; done; } > "$P/.metaswarm/models.yaml"
}

resolved() { run_ma resolve "$1" codex; printf '%s' "$OUT"; }
contains() { case "$1" in *"$2"*) return 0 ;; esac; return 1; }
NL='
'

echo "== constants"
(
  # shellcheck disable=SC1090
  . "$MA"
  [ "$CODEX_STRONG_ROLES" = "$STRONG" ] && [ "$CODEX_EVERYDAY_ROLES" = "$EVERYDAY" ] \
    && [ "$CODEX_TEMPLATE_STRONG" = "gpt-6.2-astra" ] && [ "$CODEX_TEMPLATE_EVERYDAY" = "gpt-6.2-sol" ]
); check "role tiers and template names are defined" "$?"
new_proj none none
run_ma bogus
{ [ "$RC" = 64 ] && contains "$ERR" "codex-models | refresh-codex | stale-codex"; }; check "usage names the new subcommands (exit 64)" "$?"

echo "== codex-models"
new_proj none codex-models-cache.json
run_ma codex-models
{ [ "$RC" = 0 ] && [ "$OUT" = "strong new-astra${NL}everyday new-sol" ]; }; check "picks strong new-astra and everyday new-sol, skipping hidden and non-API entries" "$?"

new_proj none none
cat > "$CH/models_cache.json" <<'JSON'
{"models":[
 {"slug":"new-sol","description":"Fast model","visibility":"list","supported_in_api":true,"priority":1},
 {"slug":"other","visibility":"list","supported_in_api":true,"priority":2}
]}
JSON
run_ma codex-models
{ [ "$RC" = 0 ] && [ "$OUT" = "everyday new-sol" ] && contains "$ERR" 'no model described "most capable"'; }; check "no 'most capable' description: everyday only, exit 0, stderr note" "$?"

new_proj none none
cat > "$CH/models_cache.json" <<'JSON'
{"models":[
 {"slug":"no-prio","description":"Our MOST CAPABLE model","visibility":"list","supported_in_api":true},
 {"slug":"b","description":"Fast","visibility":"list","supported_in_api":true,"priority":4},
 {"slug":"a","description":"Our Most Capable model","visibility":"list","supported_in_api":true,"priority":3}
]}
JSON
run_ma codex-models
{ [ "$RC" = 0 ] && [ "$OUT" = "strong a${NL}everyday a" ]; }; check "entry without numeric priority is ignored; sorted by priority; match is case-insensitive" "$?"

new_proj none none
run_ma codex-models
{ [ "$RC" = 1 ] && [ -z "$OUT" ] && contains "$ERR" "no Codex model cache"; }; check "no cache: exit 1, no stdout, named reason" "$?"

new_proj none none
echo '{"models":"x"}' > "$CH/models_cache.json"
run_ma codex-models
{ [ "$RC" = 1 ] && [ -z "$OUT" ] && ! contains "$ERR" "jq:" && contains "$ERR" "no listed Codex models"; }; check "models not an array: exit 1, no jq error text" "$?"

new_proj none codex-models-cache-oddshape.json
run_ma codex-models
{ [ "$RC" = 1 ] && [ -z "$OUT" ] && ! contains "$ERR" "jq:" && contains "$ERR" "no listed Codex models"; }; check "odd-shape cache: exit 1, no stdout, no jq error text" "$?"

new_proj none none
echo 'not json at all' > "$CH/models_cache.json"
run_ma codex-models
{ [ "$RC" = 1 ] && [ -z "$OUT" ] && ! contains "$ERR" "jq:" && contains "$ERR" "cannot read Codex model cache"; }; check "invalid JSON: exit 1, 'cannot read Codex model cache'" "$?"

new_proj none none
echo '[1,2]' > "$CH/models_cache.json"
run_ma codex-models
{ [ "$RC" = 1 ] && ! contains "$ERR" "jq:"; }; check "array root: exit 1, no jq error text" "$?"

echo "== no jq on PATH"
NOJQ="$TMP_BASE/nojq-bin"
mkdir -p "$NOJQ"
for t in bash git sed grep awk wc tr head cut mktemp mv cat cmp dirname basename rm shasum cp; do
  src="$(command -v "$t" 2>/dev/null || true)"
  [ -n "$src" ] && ln -s "$src" "$NOJQ/$t"
done
BASH_BIN="$(command -v bash)"
run_nojq() {
  RC=0
  (cd "$P" && env PATH="$NOJQ" CLAUDE_PLUGIN_ROOT="$REPO_ROOT" CODEX_HOME="$CH" "$BASH_BIN" "$MA" "$@" >"$TMP_BASE/out" 2>"$TMP_BASE/err") || RC=$?
  OUT="$(cat "$TMP_BASE/out")"
  ERR="$(cat "$TMP_BASE/err")"
}
new_proj codex-models-oldtemplate.yaml codex-models-cache.json
run_nojq codex-models
{ [ "$RC" = 1 ] && [ -z "$OUT" ] && contains "$ERR" "jq not found"; }; check "no jq: codex-models exits 1 with 'jq not found'" "$?"
run_nojq refresh-codex
{ [ "$RC" = 0 ] && contains "$OUT" "metaswarm template: jq not found"; }; check "no jq: refresh-codex exits 0 and says why" "$?"
run_nojq resolve supercoder codex; S="$OUT"
run_nojq resolve coder codex; E="$OUT"
{ [ "$S" = "gpt-6.2-astra" ] && [ "$E" = "gpt-6.2-sol" ]; }; check "no jq: refresh-codex wrote the template names" "$?"
new_proj codex-models-oldtemplate.yaml codex-models-cache.json
run_nojq stale-codex
{ [ "$RC" = 1 ] && [ "$(printf '%s\n' "$OUT" | grep -c 'retired metaswarm template default')" = 9 ]; }; check "no jq: stale-codex still flags the retired default (9 lines)" "$?"

echo "== refresh-codex"
new_proj codex-models-oldtemplate.yaml codex-models-cache.json
run_ma refresh-codex
{ [ "$RC" = 0 ] && contains "$OUT" "strong: new-astra (from Codex's model list)" && contains "$OUT" "everyday: new-sol (from Codex's model list)" \
  && contains "$OUT" "roles.coder.codex: gpt-5.3-codex -> new-sol"; }; check "old template + cache: tier lines and per-role changes printed" "$?"
ok=0
for r in $STRONG; do [ "$(resolved "$r")" = "new-astra" ] || ok=1; done
check "7 strong roles read new-astra" "$ok"
ok=0
for r in $EVERYDAY; do [ "$(resolved "$r")" = "new-sol" ] || ok=1; done
check "coder and mechanical-coder read new-sol" "$ok"
{ [ "$(run_ma resolve coder claude; printf '%s' "$OUT")" = "sonnet" ] && [ "$(run_ma resolve coder gemini; printf '%s' "$OUT")" = "flash" ] \
  && [ "$(run_ma resolve debugger gemini; printf '%s' "$OUT")" = "pro" ]; }; check "claude: and gemini: values unchanged" "$?"
sed -e 's/new-astra/gpt-5.3-codex/' -e 's/new-sol/gpt-5.3-codex/' "$P/.metaswarm/models.yaml" | cmp -s - "$FIX/codex-models-oldtemplate.yaml"; check "only codex values changed (comments and other keys byte-identical)" "$?"
run_ma refresh-codex
{ [ "$RC" = 0 ] && contains "$OUT" "Codex models already current"; }; check "second run is idempotent: 'Codex models already current'" "$?"
[ "$(ls -A "$P/.metaswarm" | wc -l | tr -d ' ')" = 1 ]; check "no temp files left behind" "$?"

new_proj codex-models-handedited.yaml codex-models-cache.json
run_ma refresh-codex
RC1=$RC
sed -e 's/new-astra/gpt-5.3-codex/' -e 's/new-sol/gpt-5.3-codex/' "$P/.metaswarm/models.yaml" | cmp -s - "$FIX/codex-models-handedited.yaml"
CMPRC=$?
{ [ "$RC1" = 0 ] && [ "$CMPRC" = 0 ]; }; check "hand-edited file: only the value tokens changed" "$?"
grep -q '^    codex: new-astra  # pinned$' "$P/.metaswarm/models.yaml"; check "trailing comment survives" "$?"
grep -q '^    codex:   new-astra$' "$P/.metaswarm/models.yaml"; check "extra spacing survives" "$?"
grep -q '^    codex: "new-sol"$' "$P/.metaswarm/models.yaml" && grep -q "^    codex: 'new-sol'\$" "$P/.metaswarm/models.yaml"; check "quote style is kept" "$?"
{ [ "$(resolved planner)" = "keep-me" ] && [ "$(resolved coder)" = "new-sol" ] && [ "$(resolved debugger)" = "new-astra" ]; }; check "planner keeps keep-me; coder = new-sol; debugger = new-astra" "$?"

new_proj codex-models-oldtemplate.yaml none
chmod 640 "$P/.metaswarm/models.yaml"
before="$(ls -l "$P/.metaswarm/models.yaml" | cut -c1-10)"
run_ma refresh-codex
after="$(ls -l "$P/.metaswarm/models.yaml" | cut -c1-10)"
{ [ "$RC" = 0 ] && [ "$before" = "$after" ] && [ "$before" != "-rw-------" ]; }; check "no cache: exit 0 and original file mode preserved" "$?"
{ contains "$OUT" "strong: gpt-6.2-astra (metaswarm template: no Codex model cache" && contains "$OUT" "everyday: gpt-6.2-sol (metaswarm template: no Codex model cache"; }; check "no cache: output names the template fallback reason" "$?"
{ [ "$(resolved supercoder)" = "gpt-6.2-astra" ] && [ "$(resolved coder)" = "gpt-6.2-sol" ]; }; check "no cache: tiered roles get the template names" "$?"
cp "$P/.metaswarm/models.yaml" "$TMP_BASE/current.yaml"
run_ma refresh-codex
{ [ "$RC" = 0 ] && contains "$OUT" "Codex models already current" && cmp -s "$TMP_BASE/current.yaml" "$P/.metaswarm/models.yaml"; }; check "already on template names: current and byte-identical" "$?"

new_proj codex-models-oldtemplate.yaml none
cat > "$CH/models_cache.json" <<'JSON'
{"models":[{"slug":"new-sol","description":"Fast model","visibility":"list","supported_in_api":true,"priority":1}]}
JSON
run_ma refresh-codex
{ [ "$RC" = 0 ] && contains "$OUT" 'strong: gpt-6.2-astra (metaswarm template: no model described "most capable")' && contains "$OUT" "everyday: new-sol (from Codex's model list)" \
  && [ "$(resolved supercoder)" = "gpt-6.2-astra" ] && [ "$(resolved coder)" = "new-sol" ]; }; check "per-tier fallback: strong from template, everyday from the list" "$?"

new_proj codex-models-oldtemplate.yaml codex-models-cache-oddshape.json
run_ma refresh-codex
{ [ "$RC" = 0 ] && ! contains "$ERR$OUT" "jq:" && [ "$(resolved supercoder)" = "gpt-6.2-astra" ]; }; check "odd-shape cache: template fallback, no jq error text" "$?"

new_proj none codex-models-cache.json
run_ma refresh-codex
{ [ "$RC" = 0 ] && contains "$OUT" "no models.yaml — nothing to refresh" && [ ! -e "$P/.metaswarm/models.yaml" ]; }; check "no models.yaml: nothing to refresh, exit 0" "$?"

new_proj codex-models-oldtemplate.yaml codex-models-cache.json
printf '\tbad: tab\n' >> "$P/.metaswarm/models.yaml"
cp "$P/.metaswarm/models.yaml" "$TMP_BASE/bad.yaml"
run_ma refresh-codex
{ [ "$RC" = 2 ] && cmp -s "$TMP_BASE/bad.yaml" "$P/.metaswarm/models.yaml"; }; check "syntax error: exit 2, file untouched" "$?"

echo "== stale-codex"
new_proj codex-models-oldtemplate.yaml none
run_ma stale-codex
{ [ "$RC" = 1 ] && [ "$(printf '%s\n' "$OUT" | wc -l | tr -d ' ')" = 9 ] && [ "$(printf '%s\n' "$OUT" | grep -c 'retired metaswarm template default')" = 9 ] \
  && contains "$OUT" "roles.design-reviewer.codex: gpt-5.3-codex — retired metaswarm template default"; }; check "old template, no cache: 9 retired lines, exit 1" "$?"
[ -z "$ERR" ]; check "no cache file: no extra stderr note" "$?"

new_proj codex-models-oldtemplate.yaml codex-models-cache.json
run_ma stale-codex
{ [ "$RC" = 1 ] && [ "$(printf '%s\n' "$OUT" | grep -c 'retired metaswarm template default')" = 9 ] && ! contains "$OUT" "not in Codex"; }; check "old template + cache: retired wins over 'not in list'" "$?"

new_proj codex-models-oldtemplate.yaml codex-models-cache-oddshape.json
run_ma stale-codex
{ [ "$RC" = 1 ] && contains "$ERR" "checked only for the retired default" && contains "$ERR" "no listed Codex models"; }; check "unusable cache file: stderr note with the reason" "$?"

new_proj none codex-models-cache.json
write_models coder=old-sol debugger=older-sol supercoder=gone-model mechanical-coder=new-sol plan-reviewer=new-astra planner=hidden-fast
run_ma stale-codex
EXP="roles.coder.codex: old-sol — marked legacy in Codex's model list${NL}roles.debugger.codex: older-sol — marked legacy in Codex's model list${NL}roles.supercoder.codex: gone-model — not in Codex's model list"
{ [ "$RC" = 1 ] && [ "$OUT" = "$EXP" ] && [ -z "$ERR" ]; }; check "legacy, previous-generation and absent pins flagged; current ones silent" "$?"

new_proj none codex-models-cache.json
write_models coder=new-sol supercoder=new-astra planner=hidden-fast
run_ma stale-codex
{ [ "$RC" = 0 ] && [ "$OUT" = "Codex pins are current" ]; }; check "current pins (incl. non-template hidden-fast): exit 0" "$?"

new_proj none none
write_models coder=some-pin
run_ma stale-codex
{ [ "$RC" = 0 ] && [ "$OUT" = "Codex pins are current" ] && [ -z "$ERR" ]; }; check "some-pin, no cache: exit 0, empty stderr" "$?"

new_proj none codex-models-cache-oddshape.json
write_models coder=some-pin
run_ma stale-codex
{ [ "$RC" = 0 ] && [ "$OUT" = "Codex pins are current" ] && ! contains "$ERR" "jq:"; }; check "some-pin, odd-shape cache: exit 0" "$?"

new_proj none codex-models-cache.json
run_ma stale-codex
{ [ "$RC" = 0 ] && [ "$OUT" = "no models.yaml" ]; }; check "no models.yaml: 'no models.yaml', exit 0" "$?"

echo "== template, estimate-cost and repo-wide guard"
new_proj none none
cp "$REPO_ROOT/templates/models.yaml" "$P/.metaswarm/models.yaml"
(
  # shellcheck disable=SC1090
  . "$MA"
  run_ma resolve supercoder codex; a="$OUT"
  run_ma resolve coder codex; b="$OUT"
  [ "$a" = "$CODEX_TEMPLATE_STRONG" ] && [ "$b" = "$CODEX_TEMPLATE_EVERYDAY" ]
); check "template constants equal the live templates/models.yaml pins" "$?"

EC="$REPO_ROOT/bin/estimate-cost.sh"
RC=0; OUT="$(bash "$EC" --model some-unknown --input-tokens 10 --output-tokens 10 2>"$TMP_BASE/err")" || RC=$?
if command -v jq >/dev/null 2>&1; then
  { [ "$RC" = 0 ] && [ "$(printf '%s' "$OUT" | jq -r '.estimated_usd')" = null ] && [ "$(printf '%s' "$OUT" | jq -r '.note')" = "no pricing for some-unknown" ]; }; check "estimate-cost unknown model: exit 0, null estimate, note" "$?"
else
  { [ "$RC" = 0 ] && contains "$OUT" '"estimated_usd": null' && contains "$OUT" 'no pricing for some-unknown'; }; check "estimate-cost unknown model: exit 0, null estimate, note" "$?"
fi
RC=0; OUT="$(bash "$EC" --model gemini-pro --input-tokens 1000000 --output-tokens 1000000 2>/dev/null)" || RC=$?
{ [ "$RC" = 0 ] && contains "$OUT" '"estimated_usd": 6.25'; }; check "estimate-cost gemini-pro still priced" "$?"

LEFT="$(cd "$REPO_ROOT" && git grep --untracked -l 'gpt-5\.3-codex' -- . \
  ':!CHANGELOG.md' ':!docs/plans/' ':!.beads/' ':!bin/metaswarm-agents.sh' ':!skills/setup/bin/metaswarm-agents.sh' \
  ':!tests/agents/test-codex-models.sh' ':!tests/agents/fixtures/codex-models-oldtemplate.yaml' ':!tests/agents/fixtures/codex-models-handedited.yaml' || true)"
[ -z "$LEFT" ]; check "no stray gpt-5.3-codex outside the allowed files${LEFT:+: $LEFT}" "$?"

echo ""
echo "Passed: $PASS  Failed: $FAIL"
DONE=1
[ "$FAIL" -eq 0 ]
