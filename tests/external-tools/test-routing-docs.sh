#!/usr/bin/env bash
# tests/external-tools/test-routing-docs.sh
# Content checks for the host-aware routing docs, the external-tools template, the health and
# update commands, the instruction files and the TOML prompts (#137, Task 8). The routing logic
# itself is tested in test-host-routing.sh; this suite keeps the prose and the template in step.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
HOSTSH="$REPO_ROOT/bin/metaswarm-host.sh"
PASS=0
FAIL=0
TMP_BASE="$(cd "$(mktemp -d)" && pwd -P)"
DONE=0
trap 'rm -rf "${TMP_BASE:?}" "${MS_NEUTRAL_ROOT:-/nonexistent-ms-neutral}"; [ "$DONE" = 1 ] || { echo "ABORTED before summary" >&2; exit 1; }' EXIT

pass() { PASS=$((PASS + 1)); echo "  PASS: $1"; }
fail() { FAIL=$((FAIL + 1)); echo "  FAIL: $1"; }
check() { if [ "$2" = "0" ]; then pass "$1"; else fail "$1"; fi; }

# shellcheck source=tests/external-tools/helpers.sh
. "$SCRIPT_DIR/helpers.sh"
ms_neutral_env

SKILL="$REPO_ROOT/skills/external-tools/SKILL.md"
HEALTH="$REPO_ROOT/commands/external-tools-health.md"
UPDATE="$REPO_ROOT/commands/update.md"
START="$REPO_ROOT/commands/start-task.md"
TEMPLATE="$REPO_ROOT/templates/external-tools.yaml"

has() { grep -qF -e "$2" "$1"; }

echo "== per-host reviewer table"

# Hermetic PATH: the resolver's tools plus fakes for the four CLIs (reviewers checks the CLIs exist).
TOOLS="$TMP_BASE/tools"
mkdir -p "$TOOLS"
for t in bash env jq git awk sed tr wc cat dirname basename readlink mktemp rm sleep head grep mkdir chmod mv; do
  ln -s "$(command -v "$t")" "$TOOLS/$t"
done
FAKES="$TMP_BASE/fakes"
mkdir -p "$FAKES"
make_fake_agy "$FAKES"
make_fake_claude "$FAKES"
for b in codex gemini; do
  printf '#!/bin/sh\nexit 0\n' > "$FAKES/$b"
  chmod +x "$FAKES/$b"
done
export FAKE_LOG="$TMP_BASE/fakelog"
REPO="$(new_repo)"
CFG="$TMP_BASE/all four.yaml"
cat > "$CFG" <<'YAML'
adapters:
  codex:
    enabled: true
  gemini:
    enabled: true
  antigravity:
    enabled: true
  claude:
    enabled: true
YAML
# The fixture takes its escalation_order from the shipped template, not a hard-coded list.
ORDER="$(cd "$REPO" && PATH="$FAKES:$TOOLS" "$BASH" "$HOSTSH" config escalation_order --config "$TEMPLATE" 2>/dev/null | jq -c .value)"
[ -n "$ORDER" ] && [ "$ORDER" != null ] && printf 'routing:\n  escalation_order: %s\n' "$ORDER" >> "$CFG"
host_run() { (cd "$REPO" && PATH="$FAKES:$TOOLS" "$BASH" "$HOSTSH" "$@" 2>/dev/null); }
host_run consent antigravity --accept --risk-version 1 >/dev/null
host_run consent claude --accept --risk-version 1 >/dev/null

# row_adapters <host>: the adapters cell of that host's row (backticks and spaces removed).
row_adapters() {
  awk -F'|' -v h="$1" '{c=$2; gsub(/[` ]/, "", c); if (c == h) { a=$3; gsub(/[` ]/, "", a); print a }}' "$SKILL"
}
for h in claude codex antigravity gemini; do
  n="$(awk -F'|' -v h="$h" '{c=$2; gsub(/[` ]/, "", c); if (c == h) k++} END {print k+0}' "$SKILL")"
  [ "$n" = 1 ]
  check "SKILL.md has exactly one reviewer-table row for host $h" $?
  want="$(host_run reviewers --host "$h" --config "$CFG" | jq -r '[.review[] | select(. != "host")] | join(",")')"
  [ -n "$want" ] && [ "$(row_adapters "$h")" = "$want" ]
  check "the $h row lists the adapters reviewers returns ($want)" $?
done
grep -qE '^\| *Host *\|' "$SKILL"
check "the reviewer table names a host column" $?

has "$SKILL" 'default order from `templates/external-tools.yaml`'
check "SKILL.md table names the template order and config it reflects" $?

echo "== SKILL.md routing text"

! has "$SKILL" 'cheapest('
check "SKILL.md has no cheapest(" $?
! grep -qi 'prefer Gemini' "$SKILL"
check "SKILL.md has no 'prefer Gemini'" $?
! grep -E 'adapters/[a-z_]+\.sh' "$SKILL" | grep -vE '\$AD/|\$\{AD\}/' | grep -q .
check "every adapters/<x>.sh path in SKILL.md goes through \$AD/" $?
has "$SKILL" 'metaswarm-host.sh reviewers'
check "SKILL.md defers order and availability to metaswarm-host.sh reviewers" $?
has "$SKILL" "implementer's family"
check "SKILL.md has the writer/reviewer family rule" $?
has "$SKILL" 'cross-model review unavailable: no other family'
check "SKILL.md has the 'no other family' string" $?
grep -qiE 'never labelled cross-model|never label[a-z]* (it|that|this) as cross-model' "$SKILL"
check "SKILL.md says host review is never labelled cross-model" $?
grep -q 'default_implementer' "$SKILL" && grep -qiE 'not read by routing' "$SKILL" && grep -q 'budget' "$SKILL"
check "SKILL.md says default_implementer and budget are not read by routing" $?
has "$SKILL" 'agy_command_timeout_seconds'
check "SKILL.md names agy_command_timeout_seconds" $?
has "$SKILL" 'agy has no per-command timeout'
check "SKILL.md: agy has no per-command timeout (0), adapter --timeout is the only bound" $?
! has "$SKILL" 'keep the adapter `--timeout` below `agy_command_timeout_seconds`'
check "SKILL.md no longer says to keep --timeout below a 0 limit" $?
has "$SKILL" '#### Antigravity tiers'
check "SKILL.md keeps the Antigravity tiers heading" $?
has "$SKILL" '`gemini-4-hydrogen-medium`'
check "SKILL.md keeps the Antigravity tiers rows" $?

for et in same_family usage_error permission_denied scope_violation nested_run unpinned_tools consent_required model_unavailable empty_response config_error; do
  grep -qE "^\| \`$et\` \|" "$SKILL"
  check "SKILL.md error table has a row for $et" $?
done
has "$SKILL" '.verdict'
check "SKILL.md says to read .verdict first" $?
has "$SKILL" 'raw_log'
check "SKILL.md names the raw_log fallback" $?
for s in '## Health and run envelope additions' '## Read-only change check' '## Consent'; do
  has "$SKILL" "$s"
  check "SKILL.md has the section '$s'" $?
done
for k in '`reason`' '`warnings`' '`message`' '`verdict`'; do
  has "$SKILL" "$k"
  check "SKILL.md envelope section mentions $k" $?
done
has "$SKILL" 'consent --statement --json'
check "SKILL.md Consent section points at consent --statement --json" $?
has "$SKILL" 'never on "keep going"'
check "SKILL.md: consent is never taken from 'keep going'" $?
grep -qi 'never replaced' "$SKILL" && has "$SKILL" 'scope_violation' && has "$SKILL" '--compare'
check "SKILL.md change check states the one rule (before line never replaced, --compare)" $?
grep -qi 'acceptEdits' "$SKILL" && grep -qi 'allowed_commands' "$SKILL" && grep -qi 'boundary' "$SKILL"
check "SKILL.md claude notes: acceptEdits auto-approves some commands; the scope check is the boundary" $?
grep -qi 'deliverable' "$SKILL" && grep -q 'empty_response' "$SKILL"
check "SKILL.md: implement success is keyed on the deliverable" $?

echo "== template"

cfgval() { (cd "$REPO" && PATH="$FAKES:$TOOLS" "$BASH" "$HOSTSH" config "$1" --config "$TEMPLATE" 2>/dev/null | jq -c .value); }
[ "$(cfgval adapters.antigravity.enabled)" = false ]
check "template: adapters.antigravity.enabled is false" $?
[ "$(cfgval adapters.claude.enabled)" = false ]
check "template: adapters.claude.enabled is false" $?
[ "$(cfgval adapters.gemini.enabled)" = false ]
check "template: adapters.gemini.enabled is false" $?
[ "$(cfgval escalation_order)" = '["codex","antigravity","host"]' ]
check "template: escalation_order is [codex, antigravity, host]" $?
[ "$(cfgval snapshot.exempt)" = '[]' ]
check "template: snapshot.exempt is []" $?
[ "$(cfgval snapshot.watch_ignored)" = '[]' ]
check "template: snapshot.watch_ignored is []" $?
! awk '/^  (antigravity|claude):/{f=1;next} /^  [a-z]+:/{f=0} /^[a-z]/{f=0} f' "$TEMPLATE" | grep -qE '^ +(auth_env_var|sandbox):'
check "template: the new adapters carry no auth_env_var or sandbox" $?
has "$TEMPLATE" 'claude'
check "template documents the claude token" $?
cmp -s "$TEMPLATE" "$REPO_ROOT/skills/setup/templates/external-tools.yaml"
check "template mirror is in sync" $?

echo "== health command"

for s in 'antigravity.sh" health' 'claude.sh" health' 'claude /login' 'metaswarm-host.sh reviewers' 'excluded' 'run `agy` to sign in' 'reason' 'warnings'; do
  has "$HEALTH" "$s"
  check "health command contains: $s" $?
done
has "$HEALTH" 'codex.sh" health' && has "$HEALTH" 'gemini.sh" health'
check "health command still runs codex and gemini health" $?
has "$HEALTH" 'consent <tool> --statement --json' && has "$HEALTH" 'only after the user explicitly answers yes' && has "$HEALTH" 'never on a standing instruction'
check "health: consent exclusion shows the statement, accepts only on an explicit yes" $?
cmp -s "$HEALTH" "$REPO_ROOT/.claude/commands/external-tools-health.md"
check "health command mirror is in sync" $?

echo "== update command"

for s in 'Upgrading to 0.99.3' 'never edits' '.metaswarm/external-tools.yaml' 'stale-antigravity' 'refresh-antigravity'; do
  has "$UPDATE" "$s"
  check "update command contains: $s" $?
done
! grep -E '(>|sed -i|tee).*external-tools\.yaml' "$UPDATE" | grep -q .
check "update command has no instruction that writes external-tools.yaml" $?
# Step 5: the first "$MA" use must be preceded by an MA= assignment.
S5="$(grep -E '^5\. ' "$UPDATE")"
first_ma="$(printf '%s' "$S5" | grep -ob '"\$MA"' | head -1 | cut -d: -f1)"
first_asg="$(printf '%s' "$S5" | grep -ob 'MA=' | head -1 | cut -d: -f1)"
[ -n "$first_ma" ] && [ -n "$first_asg" ] && [ "$first_asg" -lt "$first_ma" ]
check "update.md step 5: MA= is assigned before the first \"\$MA\" use" $?
cmp -s "$UPDATE" "$REPO_ROOT/.claude/commands/update.md"
check "update command mirror is in sync" $?

echo "== instruction files"

! has "$REPO_ROOT/templates/AGENTS.md" 'METASWARM_HOST='
check "templates/AGENTS.md names no host (no METASWARM_HOST=)" $?
has "$REPO_ROOT/templates/AGENTS.md" 'metaswarm-host.sh'
check "templates/AGENTS.md tells the agent to run metaswarm-host.sh" $?
has "$REPO_ROOT/templates/AGENTS.md" '--host'
check "templates/AGENTS.md says to pass --host only when unknown" $?
for f in templates/GEMINI.md GEMINI.md; do
  has "$REPO_ROOT/$f" 'METASWARM_HOST=gemini' && has "$REPO_ROOT/$f" '--host gemini'
  check "$f sets METASWARM_HOST=gemini and passes --host gemini" $?
done
grep -A4 'External Tools (Optional)' "$REPO_ROOT/templates/CLAUDE.md" | grep -qi 'host is `claude`'
check "templates/CLAUDE.md External Tools section says the host is claude" $?
for f in CLAUDE.md templates/CLAUDE.md; do
  grep -F '/external-tools-health' "$REPO_ROOT/$f" | grep -qF 'Codex, Antigravity, Claude'
  check "$f health row reads Codex, Antigravity, Claude" $?
done
! grep -q 'Codex CLI and Google Gemini CLI' "$REPO_ROOT/AGENTS.md"
check "root AGENTS.md no longer reads 'Codex CLI and Google Gemini CLI'" $?
grep -A3 'External Tools Routing' "$REPO_ROOT/AGENTS.md" | grep -q 'metaswarm-host.sh reviewers'
check "root AGENTS.md points at metaswarm-host.sh reviewers" $?
grep -A3 'External Tools Routing' "$REPO_ROOT/AGENTS.md" | grep -qi 'antigravity'
check "root AGENTS.md names the adapters by family" $?

echo "== TOML prompts"

for n in external-tools-health start-task review-design; do
  has "$REPO_ROOT/commands/metaswarm/$n.toml" 'This is the Gemini CLI: pass --host gemini to metaswarm-host.sh and every adapter.'
  check "$n.toml tells the Gemini CLI to pass --host gemini" $?
done
T="$REPO_ROOT/commands/metaswarm/external-tools-health.toml"
! grep -q 'Codex CLI and Google Gemini CLI\|(Codex CLI, Gemini CLI)' "$T" && ! grep -q 'Check that Codex CLI and Gemini CLI' "$T" && has "$T" 'Antigravity'
check "health TOML description and prompt name Antigravity, not only Codex and Gemini" $?

echo "== start-task and start skill"

for f in "$START" "$REPO_ROOT/.claude/commands/start-task.md" "$REPO_ROOT/skills/start/SKILL.md"; do
  rel="${f#"$REPO_ROOT"/}"
  ! grep -q 'Codex + Gemini' "$f" && ! grep -q 'A(2) → B(2)' "$f" && ! grep -iqE 'install (codex and )?gemini' "$f"
  check "$rel has no Codex + Gemini chain, no A(2) → B(2) and no advice to install Gemini" $?
done
has "$START" 'metaswarm-host.sh reviewers' || has "$START" '/external-tools-health'
check "start-task names metaswarm-host.sh reviewers or /external-tools-health" $?
has "$START" '/setup'
check "start-task suggests /setup when adapters exist but the config does not" $?
has "$REPO_ROOT/skills/start/SKILL.md" 'a different model family'
check "start skill keeps the 'different model family' wording" $?
has "$REPO_ROOT/skills/start/SKILL.md" 'metaswarm-host.sh reviewers'
check "start skill defers to metaswarm-host.sh reviewers" $?
cmp -s "$START" "$REPO_ROOT/.claude/commands/start-task.md"
check "start-task mirror is in sync" $?

echo "== verify script header"

head -20 "$REPO_ROOT/bin/external-tools-verify.sh" | grep -q 'tests/external-tools/test-'
check "external-tools-verify.sh header points at tests/external-tools/test-*-adapter.sh" $?

echo "== codex sandbox_mode and writable_dirs docs (#149, #46)"

CODEX_BLOCK="$(awk '/^  codex:/{f=1;next} f&&/^  [a-z]+:/{exit} f' "$TEMPLATE")"
printf '%s\n' "$CODEX_BLOCK" | grep -qE '^    sandbox_mode: workspace-write' && ! printf '%s\n' "$CODEX_BLOCK" | grep -qE '^ *sandbox:'
check "template codex block has sandbox_mode: workspace-write and no sandbox: line" $?
printf '%s\n' "$CODEX_BLOCK" | grep -qF 'writable_dirs:'
check "template codex block shows writable_dirs" $?
[ "$(bash "$HOSTSH" config adapters.codex.sandbox_mode --config "$TEMPLATE" 2>/dev/null | jq -c .value)" = '"workspace-write"' ]
check "host reads adapters.codex.sandbox_mode from the template as workspace-write" $?
! (cd "$REPO_ROOT" && grep -rnF -e '--full-auto' skills/ bin/ templates/ commands/ guides/ rubrics/ agents/ knowledge/ antigravity/ .codex/ AGENTS.md ORCHESTRATION.md GEMINI.md README.md docs/README*.md 2>/dev/null | grep -q .)
check "no --full-auto in shipped files" $?
SETUP_DOC="$REPO_ROOT/templates/external-tools-setup.md"
for f in "$SKILL" "$SETUP_DOC"; do
  rel="${f#"$REPO_ROOT"/}"
  has "$f" 'sandbox_mode' && has "$f" 'writable_dirs' && has "$f" 'danger-full-access'
  check "$rel names sandbox_mode, writable_dirs and danger-full-access" $?
done
has "$SKILL" 'inside the project'"'"'s git repository'
check "SKILL.md says to run the adapter from inside the project's git repository" $?
! grep -qF 'not run live' "$REPO_ROOT/docs/README.antigravity.md"
check "README.antigravity.md no longer says 'not run live'" $?

echo ""
echo "Results: $PASS passed, $FAIL failed"
DONE=1
[ "$FAIL" = 0 ]
