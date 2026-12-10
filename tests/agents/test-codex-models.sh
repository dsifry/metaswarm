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
{ [ "$RC" = 64 ] && contains "$ERR" "codex-models | refresh-codex [--if-template] | stale-codex"; }; check "usage names the new subcommands (exit 64)" "$?"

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

echo "== refresh-codex write safety (#136 follow-ups)"
# read-only directory: no false success
if [ "$(id -u)" = 0 ]; then
  echo "  SKIP: read-only directory test (running as root)"
else
  new_proj codex-models-oldtemplate.yaml codex-models-cache.json
  chmod 555 "$P/.metaswarm"
  run_ma refresh-codex
  chmod 755 "$P/.metaswarm"
  { [ "$RC" = 1 ] && contains "$ERR" "could not write" && ! contains "$OUT" "already current" && ! contains "$OUT" "->" \
    && cmp -s "$P/.metaswarm/models.yaml" "$FIX/codex-models-oldtemplate.yaml" \
    && [ "$(ls -A "$P/.metaswarm" | wc -l | tr -d ' ')" = 1 ]; }; check "read-only .metaswarm: exit 1, 'could not write', no success text, file unchanged, no temp files" "$?"
fi

# read-only models.yaml in a writable directory: the rewrite must fail, not report success
if [ "$(id -u)" = 0 ]; then
  echo "  SKIP: read-only file test (running as root)"
else
  new_proj codex-models-oldtemplate.yaml codex-models-cache.json
  chmod 444 "$P/.metaswarm/models.yaml"
  run_ma refresh-codex
  chmod 644 "$P/.metaswarm/models.yaml"
  { [ "$RC" = 1 ] && contains "$ERR" "could not write" && contains "$ERR" "file is read-only" && ! contains "$ERR" "Permission denied" \
    && ! contains "$OUT" "already current" && ! contains "$OUT" "->" \
    && cmp -s "$P/.metaswarm/models.yaml" "$FIX/codex-models-oldtemplate.yaml" \
    && [ "$(ls -A "$P/.metaswarm" | wc -l | tr -d ' ')" = 1 ]; }; check "read-only models.yaml in writable .metaswarm: exit 1, 'could not write ... file is read-only', no success text, no bash redirect error, file unchanged, no temp files" "$?"
fi

# CRLF
crlf() { awk '{ printf "%s\r\n", $0 }' "$1" > "$2"; }
new_proj none codex-models-cache.json
crlf "$FIX/codex-models-oldtemplate.yaml" "$P/.metaswarm/models.yaml"
LINES="$(wc -l < "$P/.metaswarm/models.yaml" | tr -d ' ')"
run_ma refresh-codex
CR_LINES="$(grep -c "$(printf '\r')\$" "$P/.metaswarm/models.yaml")"
{ [ "$RC" = 0 ] && [ "$CR_LINES" = "$LINES" ] && [ "$(wc -l < "$P/.metaswarm/models.yaml" | tr -d ' ')" = "$LINES" ]; }; check "CRLF: every line still ends in CR after refresh" "$?"
{ [ "$(resolved coder)" = "new-sol" ] && [ "$(resolved debugger)" = "new-astra" ]; }; check "CRLF: refreshed pins resolve to the new slugs" "$?"
cp "$P/.metaswarm/models.yaml" "$TMP_BASE/crlf-after.yaml"
run_ma refresh-codex
{ [ "$RC" = 0 ] && contains "$OUT" "Codex models already current" && ! contains "$OUT" "->" && cmp -s "$TMP_BASE/crlf-after.yaml" "$P/.metaswarm/models.yaml"; }; check "CRLF: second run reports already current, file byte-identical" "$?"

# CRLF blank line between roles must not end the roles section
new_proj none codex-models-cache.json
printf 'roles:\r\n  coder:\r\n    codex: old-a\r\n\r\n  supercoder:\r\n    codex: old-b\r\n' > "$P/.metaswarm/models.yaml"
run_ma refresh-codex
CR_LINES="$(grep -c "$(printf '\r')\$" "$P/.metaswarm/models.yaml")"
{ [ "$RC" = 0 ] && [ "$CR_LINES" = 6 ] && [ "$(resolved coder)" = "new-sol" ] && [ "$(resolved supercoder)" = "new-astra" ]; }; check "CRLF blank line between roles: both roles refreshed, CRLF kept, exit 0" "$?"
printf 'roles:\r\n  coder:\r\n    codex: old-a\r\n\r\n  supercoder:\r\n    codex: old-b\r\n' > "$P/.metaswarm/models.yaml"
run_ma stale-codex
{ [ "$RC" = 1 ] && contains "$OUT" "roles.coder.codex: old-a" && contains "$OUT" "roles.supercoder.codex: old-b"; }; check "CRLF blank line: stale-codex reads both roles" "$?"

# legacy entries are never selected
new_proj none codex-models-cache-legacy-best.json
run_ma codex-models
{ [ "$RC" = 0 ] && [ "$OUT" = "strong new-astra${NL}everyday new-sol" ]; }; check "Legacy and Previous generation entries are never selected for either tier" "$?"

# symlinks
new_proj none codex-models-cache.json
mkdir -p "$P/real"
cp "$FIX/codex-models-oldtemplate.yaml" "$P/real/models.yaml"
ln -s ../real/models.yaml "$P/.metaswarm/models.yaml"
run_ma refresh-codex
{ [ "$RC" = 0 ] && [ -L "$P/.metaswarm/models.yaml" ] && [ "$(readlink "$P/.metaswarm/models.yaml")" = "../real/models.yaml" ] \
  && [ ! -L "$P/real/models.yaml" ] && grep -q 'codex: new-astra' "$P/real/models.yaml" && [ "$(resolved coder)" = "new-sol" ] \
  && [ "$(ls -A "$P/real" | wc -l | tr -d ' ')" = 1 ] && [ "$(ls -A "$P/.metaswarm" | wc -l | tr -d ' ')" = 1 ]; }; check "symlink: stays a symlink, real file rewritten, no temp files" "$?"
new_proj none codex-models-cache.json
mkdir -p "$P/real" "$P/mid"
cp "$FIX/codex-models-oldtemplate.yaml" "$P/real/models.yaml"
ln -s "$P/real/models.yaml" "$P/mid/link2.yaml"
ln -s ../mid/link2.yaml "$P/.metaswarm/models.yaml"
run_ma refresh-codex
{ [ "$RC" = 0 ] && [ -L "$P/.metaswarm/models.yaml" ] && [ "$(readlink "$P/.metaswarm/models.yaml")" = "../mid/link2.yaml" ] \
  && [ -L "$P/mid/link2.yaml" ] && [ "$(readlink "$P/mid/link2.yaml")" = "$P/real/models.yaml" ] \
  && grep -q 'codex: new-astra' "$P/real/models.yaml"; }; check "symlink chain (relative then absolute): both links intact, real file rewritten" "$?"

# symlink with a read-only link directory: the temp file must go beside the real file, not the link
new_proj none codex-models-cache.json
mkdir -p "$P/real"
cp "$FIX/codex-models-oldtemplate.yaml" "$P/real/models.yaml"
ln -s ../real/models.yaml "$P/.metaswarm/models.yaml"
chmod 555 "$P/.metaswarm"
run_ma refresh-codex
chmod 755 "$P/.metaswarm"
{ [ "$RC" = 0 ] && [ -L "$P/.metaswarm/models.yaml" ] && grep -q 'codex: new-astra' "$P/real/models.yaml" \
  && [ "$(ls -A "$P/real" | wc -l | tr -d ' ')" = 1 ] && [ "$(ls -A "$P/.metaswarm" | wc -l | tr -d ' ')" = 1 ]; }; check "symlink into writable dir, read-only link dir: refreshed through the link, no temp file beside the link" "$?"

# --if-template
new_proj none codex-models-cache.json
cp "$REPO_ROOT/templates/models.yaml" "$P/.metaswarm/models.yaml"
run_ma refresh-codex --if-template
{ [ "$RC" = 0 ] && [ "$(resolved coder)" = "new-sol" ] && [ "$(resolved debugger)" = "new-astra" ]; }; check "--if-template: pristine template is refreshed" "$?"
new_proj none codex-models-cache.json
printf 'roles:\n  coder:\n    codex: my-deliberate-pin\n' > "$P/.metaswarm/models.yaml"
cp "$P/.metaswarm/models.yaml" "$TMP_BASE/custom.yaml"
run_ma refresh-codex --if-template
{ [ "$RC" = 0 ] && cmp -s "$P/.metaswarm/models.yaml" "$TMP_BASE/custom.yaml" \
  && [ "$OUT" = "models.yaml is not the unmodified template; not refreshing (run /update to review Codex pins)" ]; }; check "--if-template: customised file gets the notice, exit 0, byte-identical" "$?"
new_proj none codex-models-cache.json
mkdir -p "$P/real"
cp "$REPO_ROOT/templates/models.yaml" "$P/real/models.yaml"
ln -s ../real/models.yaml "$P/.metaswarm/models.yaml"
run_ma refresh-codex --if-template
{ [ "$RC" = 0 ] && [ -L "$P/.metaswarm/models.yaml" ] && [ "$(resolved coder)" = "new-sol" ]; }; check "--if-template: a symlinked pristine template is compared and refreshed through the link" "$?"
new_proj none codex-models-cache.json
NOTPL="$TMP_BASE/notpl"
mkdir -p "$NOTPL/bin" "$NOTPL/.claude-plugin"
cp "$MA" "$NOTPL/bin/metaswarm-agents.sh"
cp "$REPO_ROOT/.claude-plugin/plugin.json" "$NOTPL/.claude-plugin/plugin.json"
cp "$REPO_ROOT/templates/models.yaml" "$P/.metaswarm/models.yaml"
cp "$P/.metaswarm/models.yaml" "$TMP_BASE/pristine.yaml"
RC=0
(cd "$P" && CLAUDE_PLUGIN_ROOT="$NOTPL" CODEX_HOME="$CH" bash "$MA" refresh-codex --if-template >"$TMP_BASE/out" 2>"$TMP_BASE/err") || RC=$?
OUT="$(cat "$TMP_BASE/out")"; ERR="$(cat "$TMP_BASE/err")"
{ [ "$RC" = 1 ] && contains "$ERR" "cannot find the metaswarm template at $NOTPL/templates/models.yaml; not refreshing" \
  && cmp -s "$P/.metaswarm/models.yaml" "$TMP_BASE/pristine.yaml"; }; check "--if-template: missing plugin template exits 1 with a message, file unchanged" "$?"
new_proj none codex-models-cache.json
ln -s "$MA" "$TMP_BASE/ma-link.sh"
cp "$REPO_ROOT/templates/models.yaml" "$P/.metaswarm/models.yaml"
RC=0
(cd "$P" && env -u CLAUDE_PLUGIN_ROOT -u PLUGIN_ROOT -u extensionPath CODEX_HOME="$CH" bash "$TMP_BASE/ma-link.sh" refresh-codex --if-template >"$TMP_BASE/out" 2>"$TMP_BASE/err") || RC=$?
OUT="$(cat "$TMP_BASE/out")"; ERR="$(cat "$TMP_BASE/err")"
{ [ "$RC" = 0 ] && [ "$(resolved coder)" = "new-sol" ]; }; check "--if-template: script reached through a symlink still finds the repo template" "$?"
run_ma refresh-codex --bogus
[ "$RC" = 64 ]; check "refresh-codex rejects an unknown flag (exit 64)" "$?"

echo "== refresh-codex on broken or non-regular models.yaml"
ODD_MSG=".metaswarm/models.yaml is a broken symlink or not a regular file; not refreshing"
new_proj none codex-models-cache.json
ln -s ../nothere.yaml "$P/.metaswarm/models.yaml"
run_ma refresh-codex
{ [ "$RC" = 1 ] && [ "$ERR" = "$ODD_MSG" ] && [ -z "$OUT" ] && [ -L "$P/.metaswarm/models.yaml" ] \
  && [ "$(ls -A "$P/.metaswarm" | wc -l | tr -d ' ')" = 1 ]; }; check "refresh-codex: dangling symlink -> stderr notice, exit 1, nothing written" "$?"
new_proj none codex-models-cache.json
ln -s models.yaml.b "$P/.metaswarm/models.yaml"
ln -s models.yaml "$P/.metaswarm/models.yaml.b"
run_ma refresh-codex
{ [ "$RC" = 1 ] && [ "$ERR" = "$ODD_MSG" ] && [ -z "$OUT" ] && [ -L "$P/.metaswarm/models.yaml" ] && [ -L "$P/.metaswarm/models.yaml.b" ]; }; check "refresh-codex: symlink loop -> stderr notice, exit 1, links untouched" "$?"
new_proj none codex-models-cache.json
mkdir "$P/.metaswarm/models.yaml"
run_ma refresh-codex
{ [ "$RC" = 1 ] && [ "$ERR" = "$ODD_MSG" ] && [ -z "$OUT" ] && [ -d "$P/.metaswarm/models.yaml" ]; }; check "refresh-codex: directory at models.yaml -> stderr notice, exit 1" "$?"
new_proj none codex-models-cache.json
run_ma refresh-codex
{ [ "$RC" = 0 ] && [ "$OUT" = "no models.yaml — nothing to refresh" ] && [ -z "$ERR" ]; }; check "refresh-codex: truly absent models.yaml keeps the old message, exit 0" "$?"
new_proj none codex-models-cache.json
ln -s ../nothere.yaml "$P/.metaswarm/models.yaml"
run_ma stale-codex
{ [ "$RC" = 0 ] && [ "$OUT" = "no models.yaml" ] && [ -z "$ERR" ]; }; check "stale-codex on a dangling symlink: unchanged ('no models.yaml', exit 0)" "$?"

echo "== stale-codex"
new_proj codex-models-oldtemplate.yaml none
run_ma stale-codex
{ [ "$RC" = 1 ] && [ "$(printf '%s\n' "$OUT" | wc -l | tr -d ' ')" = 9 ] && [ "$(printf '%s\n' "$OUT" | grep -c 'retired metaswarm template default')" = 9 ] \
  && contains "$OUT" "roles.design-reviewer.codex: gpt-5.3-codex — retired metaswarm template default"; }; check "old template, no cache: 9 retired lines, exit 1" "$?"
[ -z "$ERR" ]; check "no cache file: no extra stderr note" "$?"

new_proj codex-models-oldtemplate.yaml codex-models-cache.json
run_ma stale-codex
{ [ "$RC" = 1 ] && [ "$(printf '%s\n' "$OUT" | grep -c 'retired metaswarm template default')" = 9 ] && ! contains "$OUT" "not in Codex"; }; check "old template + cache: retired wins over 'not in list'" "$?"

new_proj codex-models-oldtemplate.yaml codex-models-cache-noslugs.json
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
{ [ "$RC" = 0 ] && [ "$OUT" = "Codex pins checked only for the retired default (no Codex model cache at $CH/models_cache.json)" ] && [ -z "$ERR" ]; }; check "some-pin, no cache: says only the retired default was checked, exit 0, empty stderr" "$?"

new_proj none codex-models-cache-noslugs.json
write_models coder=some-pin
run_ma stale-codex
{ [ "$RC" = 0 ] && [ "$OUT" = "Codex pins checked only for the retired default (no listed Codex models)" ] && ! contains "$ERR" "jq:"; }; check "some-pin, odd-shape cache: says only the retired default was checked, exit 0" "$?"

new_proj none codex-models-cache-oddshape.json
write_models coder=some-pin
run_ma stale-codex
{ [ "$RC" = 1 ] && [ "$OUT" = "roles.coder.codex: some-pin — not in Codex's model list" ] && [ -z "$ERR" ]; }; check "odd-shape cache with slugged entries is usable for the stale check (no tier needed)" "$?"

new_proj none codex-models-cache-legacy-only.json
write_models coder=only-legacy
run_ma stale-codex
{ [ "$RC" = 1 ] && contains "$OUT" "roles.coder.codex: only-legacy — marked legacy in Codex's model list" && [ -z "$ERR" ]; }; check "legacy-only cache: stale-codex still flags the legacy pin (exit 1)" "$?"

new_proj none codex-models-cache.json
write_models coder=new-sol
chmod 000 "$P/.metaswarm/models.yaml"
if [ "$(id -u)" = 0 ]; then
  echo "  SKIP: unreadable models.yaml (running as root)"
else
  run_ma stale-codex
  { [ "$RC" = 2 ] && contains "$ERR" "cannot read .metaswarm/models.yaml" && ! contains "$OUT" "Codex pins are current"; }; check "stale-codex: unreadable models.yaml -> stderr message, exit 2" "$?"
fi
chmod 644 "$P/.metaswarm/models.yaml"

new_proj none codex-models-cache.json
write_models coder=new-sol
REFRESH_BEFORE="$(cat "$P/.metaswarm/models.yaml")"
chmod 000 "$P/.metaswarm/models.yaml"
if [ "$(id -u)" = 0 ]; then
  echo "  SKIP: refresh-codex unreadable models.yaml (running as root)"
else
  run_ma refresh-codex
  chmod 644 "$P/.metaswarm/models.yaml"
  { [ "$RC" = 2 ] && contains "$ERR" "cannot read .metaswarm/models.yaml" && [ "$(cat "$P/.metaswarm/models.yaml")" = "$REFRESH_BEFORE" ]; }; check "refresh-codex: unreadable models.yaml -> stderr message, exit 2" "$?"
fi
chmod 644 "$P/.metaswarm/models.yaml"

new_proj none codex-models-cache.json
write_models coder=new-sol
REFRESH_BEFORE="$(cat "$P/.metaswarm/models.yaml")"
chmod 000 "$P/.metaswarm/models.yaml"
if [ "$(id -u)" = 0 ]; then
  echo "  SKIP: refresh-codex --if-template unreadable models.yaml (running as root)"
else
  run_ma refresh-codex --if-template
  chmod 644 "$P/.metaswarm/models.yaml"
  { [ "$RC" = 2 ] && contains "$ERR" "cannot read .metaswarm/models.yaml" && [ "$(cat "$P/.metaswarm/models.yaml")" = "$REFRESH_BEFORE" ]; }; check "refresh-codex --if-template: unreadable models.yaml -> exit 2" "$?"
fi
chmod 644 "$P/.metaswarm/models.yaml"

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
if command -v jq >/dev/null 2>&1; then
  RC=0; OUT="$(bash "$EC" --model 'a"b\c' --input-tokens 10 --output-tokens 10 2>/dev/null)" || RC=$?
  { [ "$RC" = 0 ] && printf '%s' "$OUT" | jq -e . >/dev/null 2>&1 && [ "$(printf '%s' "$OUT" | jq -r '.model')" = 'a"b\c' ] && [ "$(printf '%s' "$OUT" | jq -r '.estimated_usd')" = null ]; }; check "estimate-cost unknown model with quote and backslash: valid JSON, model preserved" "$?"
fi
RC=0; OUT="$(bash "$EC" --model some-unknown --input-tokens 010 --output-tokens 007 2>/dev/null)" || RC=$?
# jq 1.7 tolerates leading zeros, so assert the raw text too (strict parsers reject 010).
{ [ "$RC" = 0 ] && contains "$OUT" '"input_tokens": 10,' && contains "$OUT" '"output_tokens": 7,'; }; check "estimate-cost: leading-zero token counts emit canonical integers" "$?"
if command -v jq >/dev/null 2>&1; then
  printf '%s' "$OUT" | jq -e '.input_tokens == 10 and .output_tokens == 7' >/dev/null 2>&1; check "estimate-cost: leading-zero output accepted by jq with canonical values" "$?"
fi
RC=0; bash "$EC" --model some-unknown --input-tokens abc --output-tokens 5 >/dev/null 2>&1 || RC=$?
[ "$RC" != 0 ]; check "estimate-cost: non-numeric --input-tokens exits non-zero" "$?"
RC=0; OUT="$(bash "$EC" --model gemini-pro --input-tokens 1000000 --output-tokens 1000000 2>/dev/null)" || RC=$?
{ [ "$RC" = 0 ] && contains "$OUT" '"estimated_usd": 6.25'; }; check "estimate-cost gemini-pro still priced" "$?"

echo "== doc wiring (setup, update, status, CHANGELOG)"
SETUP_MD="$(cat "$REPO_ROOT/skills/setup/SKILL.md")"
UPDATE_MD="$(cat "$REPO_ROOT/commands/update.md")"
STATUS_MD="$(cat "$REPO_ROOT/skills/status/SKILL.md")"
STATUS_11="$(printf '%s\n' "$STATUS_MD" | awk '/^### 11\./{on=1;next} /^### 12\./{on=0} on')"
# line_no <text> <fixed-string>: first line number containing the string (0 if none)
line_no() { printf '%s\n' "$1" | grep -nF -- "$2" | head -1 | cut -d: -f1; }
# ma_check <file>: prints each fenced block that uses "$MA" without defining MA=, and each
# prose line that uses "$MA" without MA= on the same line (a fresh shell runs each block)
ma_check() {
  awk '
    /^[[:space:]]*(```|~~~)/ { if (!inblk) { inblk = 1; start = NR; hasU = 0; hasA = 0 } else { if (hasU && !hasA) printf "%s:%d: fenced block uses \"$MA\" without MA=\n", FILENAME, start; inblk = 0 }; next }
    inblk { if (index($0, "\"$MA\"")) hasU = 1; if (index($0, "MA=")) hasA = 1; next }
    index($0, "\"$MA\"") && !index($0, "MA=") { printf "%s:%d: line uses \"$MA\" without MA=\n", FILENAME, NR }
  ' "$1"
}

R="$(line_no "$SETUP_MD" '"$MA" refresh-codex')"; G="$(line_no "$SETUP_MD" '"$MA" generate')"
# the copy step itself: the line that both copies and names the template (not the first mention)
C="$(printf '%s\n' "$SETUP_MD" | grep -nF 'templates/models.yaml' | grep -F 'copy' | head -1 | cut -d: -f1)"
{ [ -n "$R" ] && [ -n "$G" ] && [ -n "$C" ] && [ "$C" -lt "$R" ] && [ "$R" -lt "$G" ]; }; check "setup: refresh-codex runs after copying the template, before generate" "$?"
{ contains "$SETUP_MD" 'tier lines' && contains "$SETUP_MD" 'never refreshes an existing'; }; check "setup: shows tier lines; never refreshes an existing models.yaml" "$?"
{ contains "$SETUP_MD" '"$MA" stale-codex' && contains "$SETUP_MD" '/update'; }; check "setup: existing models.yaml gets stale-codex and a pointer to /update" "$?"

U="$(line_no "$UPDATE_MD" '"$MA" generate')"; S="$(line_no "$UPDATE_MD" '"$MA" stale-codex')"
{ [ -n "$U" ] && [ -n "$S" ] && [ "$S" -ge "$U" ]; }; check "update: stale-codex runs after generate" "$?"

decision_ok() {
  contains "$1" '**Decision 1:' && contains "$1" '**Option A:' && contains "$1" '(Recommended)' \
    && contains "$1" '**Option B:' && contains "$1" '**Option C:' \
    && contains "$1" '"$MA" refresh-codex' && contains "$1" 'keep the current pins' \
    && contains "$1" '`codex:` lines' && contains "$1" '~/.codex/config.toml' \
    && contains "$1" 'Why recommended' && contains "$1" 'Reply with a letter' \
    && contains "$1" 'never rewrites' && contains "$1" 'without your choice' \
    && [ "$(printf '%s\n' "$1" | grep -c 'Why recommended')" = 1 ]
}
decision_ok "$UPDATE_MD"; check "update: one decision request (A refresh recommended, B keep, C delete codex lines)" "$?"
{ contains "$STATUS_11" '"$MA" stale-codex' && contains "$STATUS_11" 'exit 1'; }; check "status section 11: runs stale-codex and handles exit 1" "$?"
decision_ok "$STATUS_11"; check "status section 11: same decision request and no-silent-rewrite statement" "$?"

BAD=""
for f in skills/setup/SKILL.md commands/update.md skills/status/SKILL.md; do
  BAD="$BAD$(grep -n 'metaswarm-agents\.sh' "$REPO_ROOT/$f" | grep -v 'command -v metaswarm-agents.sh' | sed "s|^|$f:|")"
done
[ -z "$BAD" ]; check "docs: every metaswarm-agents.sh line also has command -v metaswarm-agents.sh${BAD:+: $BAD}" "$?"
{ contains "$UPDATE_MD" 'retired template default' && contains "$STATUS_11" 'retired template default'; }; check "update and status call the old pin 'the retired template default'" "$?"

# structural: every block or prose line that uses "$MA" defines MA in the same block or line
MA_SAMPLE="$TMP_BASE/ma-sample.md"
printf '%s\n' '```bash' '"$MA" generate' '```' 'prose "$MA" check' '```bash' 'MA="x"; "$MA" check' '```' > "$MA_SAMPLE"
[ "$(ma_check "$MA_SAMPLE" | wc -l | tr -d ' ')" = 2 ]; check "MA checker self-test: flags a block and a prose line lacking MA=, passes one with it" "$?"
BAD_MA="$(for f in skills/setup/SKILL.md commands/update.md skills/status/SKILL.md; do ma_check "$REPO_ROOT/$f"; done)"
[ -z "$BAD_MA" ]; check "docs: every block or line using \"\$MA\" also defines MA=${BAD_MA:+: $BAD_MA}" "$?"

# wording: option A pros and option C, in both decision requests; CHANGELOG precision
{ contains "$UPDATE_MD" 'when that list is unavailable' && contains "$STATUS_11" 'when that list is unavailable'; }; check "update and status option A: names the template fallback when the list is unavailable" "$?"
{ contains "$UPDATE_MD" 'under each role' && contains "$STATUS_11" 'under each role' && contains "$UPDATE_MD" 'needs re-running' && contains "$STATUS_11" 'needs re-running'; }; check "update and status option C: delete the codex line under each listed role; nothing to re-run" "$?"

# --- round 3: setup refresh block safety, exit 2 handling, decision wording
# fenced_blocks <file>: each fenced block, blocks separated by a line holding only \x01
fenced_blocks() {
  awk '/^[[:space:]]*(```|~~~)/ { if (!inblk) { inblk = 1; next } else { inblk = 0; print "\001"; next } } inblk { print }' "$1"
}
SETUP_BLOCKS="$(fenced_blocks "$REPO_ROOT/skills/setup/SKILL.md")"
BOTH="$(printf '%s\n' "$SETUP_BLOCKS" | awk 'BEGIN{RS="\001"} /refresh-codex/ && /stale-codex/ {n++} END{print n+0}')"
[ "$BOTH" = 0 ]; check "setup: no fenced block contains both refresh-codex and stale-codex" "$?"
{ contains "$SETUP_MD" 'If you copied the template in step 2:' && contains "$SETUP_MD" 'If `.metaswarm/models.yaml` already existed:'; }; check "setup: each Codex block is introduced by its condition" "$?"

# run the refresh block exactly as written in setup, in a scratch project
REFRESH_BLOCK="$(printf '%s\n' "$SETUP_BLOCKS" | awk 'BEGIN{RS="\001"} /refresh-codex/ {print; exit}')"
[ -n "$REFRESH_BLOCK" ]; check "setup: found the refresh block" "$?"
run_block() {
  RC=0
  (cd "$P" && PATH="$REPO_ROOT/bin:$PATH" CLAUDE_PLUGIN_ROOT="$REPO_ROOT" CODEX_HOME="$CH" bash -c "$REFRESH_BLOCK" >"$TMP_BASE/out" 2>"$TMP_BASE/err") || RC=$?
  OUT="$(cat "$TMP_BASE/out")"; ERR="$(cat "$TMP_BASE/err")"
}
new_proj none codex-models-cache.json
cp "$REPO_ROOT/templates/models.yaml" "$P/.metaswarm/models.yaml"
run_block
{ [ "$RC" = 0 ] && [ "$(resolved coder)" = "new-sol" ] && [ "$(resolved debugger)" = "new-astra" ]; }; check "setup refresh block on the unmodified template: codex pins refreshed" "$?"
new_proj none codex-models-cache.json
printf 'roles:\n  coder:\n    codex: my-deliberate-pin\n  mechanical-coder:\n    codex: my-deliberate-pin\n' > "$P/.metaswarm/models.yaml"
cp "$P/.metaswarm/models.yaml" "$TMP_BASE/before.yaml"
run_block
{ [ "$RC" = 0 ] && cmp -s "$P/.metaswarm/models.yaml" "$TMP_BASE/before.yaml" && contains "$OUT" 'not the unmodified template'; }; check "setup refresh block on a customised models.yaml: file byte-identical, notice printed" "$?"

# exit 2 handling documented in setup, update and status
for f in "$SETUP_MD" "$UPDATE_MD" "$STATUS_MD"; do
  printf '%s\n' "$f" | grep -iE 'exit 2' | grep -qE 'refresh-codex|stale-codex'
  check "doc mentions exit 2 for the Codex subcommands (models.yaml syntax error)" "$?"
done

# decision wording
opt_a_ok() {
  [ "$(printf '%s\n' "$1" | grep -E '^\*\*Option [A-Z]:' | grep -c '(Recommended)$')" = 1 ] \
    && printf '%s\n' "$1" | grep -E '^\*\*Option A:' | grep -q '(Recommended)$' \
    && [ "$(line_no "$1" 'Why recommended')" -lt "$(line_no "$1" '**Option B:')" ]
}
opt_a_ok "$UPDATE_MD"; check "update: only Option A heading ends (Recommended); Why recommended precedes Option B" "$?"
opt_a_ok "$STATUS_11"; check "status: only Option A heading ends (Recommended); Why recommended precedes Option B" "$?"
{ contains "$STATUS_MD" 'status itself never edits'; }; check "status keeps 'status itself never edits'" "$?"
{ contains "$UPDATE_MD" 'every tiered role' && contains "$STATUS_11" 'every tiered role'; }; check "update and status option A Cons: replaces every tiered role's pin" "$?"
CTX_U="$(printf '%s\n' "$UPDATE_MD" | grep -F 'Some `codex:` pins')"; CTX_S="$(printf '%s\n' "$STATUS_11" | grep -F 'Some `codex:` pins')"
{ contains "$CTX_U" 'legacy' && contains "$CTX_S" 'legacy'; }; check "update and status decision context line mentions pins marked legacy" "$?"
{ contains "$STATUS_MD" '| Codex pins |' && grep -q 'Codex pin' "$REPO_ROOT/commands/status.md"; }; check "status report has a Codex pins row; commands/status.md lists the check" "$?"

# The #136 entry lives in the 0.99.2 release section (it was under Unreleased until the release bump).
UNREL="$(awk '/^## 0\.99\.2$/{on=1;next} /^## /{on=0} on' "$REPO_ROOT/CHANGELOG.md")"
FIXED="$(printf '%s\n' "$UNREL" | awk '/^### Fixed/{on=1;next} /^### /{on=0} on')"
{ contains "$FIXED" 'gpt-5.3-codex' && contains "$FIXED" '#136' && contains "$FIXED" 'estimated_usd: null' && contains "$FIXED" 'config.toml'; }; check "CHANGELOG: 0.99.2 Fixed entry names gpt-5.3-codex, #136, adapter and estimate-cost" "$?"
{ contains "$FIXED" 'model list is unavailable' && contains "$FIXED" 'template names'; }; check "CHANGELOG Fixed: says it falls back to the template names when Codex's model list is unavailable" "$?"
{ contains "$UNREL" 'Upgrading' && contains "$UNREL" '/update' && contains "$UNREL" '/metaswarm:status' && contains "$UNREL" 'refresh-codex' \
  && contains "$UNREL" 'bin/estimate-cost.sh' && contains "$UNREL" 're-run `/setup`'; }; check "CHANGELOG: Upgrading note covers refresh offer, null pricing, stale estimate-cost copy" "$?"
[ "$(grep -m1 '^## ' "$REPO_ROOT/CHANGELOG.md")" = '## 0.99.2' ]; check "CHANGELOG: 0.99.2 is the top section" "$?"

LEFT="$(cd "$REPO_ROOT" && git grep --untracked -l 'gpt-5\.3-codex' -- . \
  ':!CHANGELOG.md' ':!docs/plans/' ':!.beads/' ':!bin/metaswarm-agents.sh' ':!skills/setup/bin/metaswarm-agents.sh' \
  ':!tests/agents/test-codex-models.sh' ':!tests/agents/fixtures/codex-models-oldtemplate.yaml' ':!tests/agents/fixtures/codex-models-handedited.yaml' || true)"
[ -z "$LEFT" ]; check "no stray gpt-5.3-codex outside the allowed files${LEFT:+: $LEFT}" "$?"

echo ""
echo "== instruction changes from the #136 self-reflection"
# The two blocker classes of #136 are written where reviewers, coders and brainstorming read them.
RUB="$REPO_ROOT/rubrics/adversarial-review-rubric.md"
grep -q '^| Doc shell snippets | BLOCKING' "$RUB" && grep -q 'fresh shell' "$RUB" && grep -q 'separate blocks' "$RUB" \
  && pass "rubric: required check for self-contained doc shell snippets" || fail "rubric: required check for self-contained doc shell snippets"
TP="$REPO_ROOT/guides/testing-patterns.md"
grep -q '^### Mutation-Check Failure Paths' "$TP" && grep -q 'scratch copy' "$TP" \
  && pass "testing guide: mutation-check failure paths" || fail "testing guide: mutation-check failure paths"
BXF="$REPO_ROOT/skills/brainstorming-extension/SKILL.md"
grep -q '^5\. \*\*An option pick plus a qualifier that changes it\.\*\*' "$BXF" && grep -q 'the 5 built-in patterns' "$BXF" \
  && pass "brainstorming: 5th built-in misreading pattern" || fail "brainstorming: 5th built-in misreading pattern"
grep -q 'the 5 built-in patterns' "$REPO_ROOT/guides/workflow-enforcement.md" \
  && pass "workflow-enforcement: built-in pattern count updated" || fail "workflow-enforcement: built-in pattern count updated"

echo "Passed: $PASS  Failed: $FAIL"
DONE=1
[ "$FAIL" -eq 0 ]
