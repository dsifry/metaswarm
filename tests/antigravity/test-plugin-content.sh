#!/usr/bin/env bash
# tests/antigravity/test-plugin-content.sh
# The agy always-on rule, wrapper skills, oversized-skill guard lines, bracket lines and
# skills/start/references/antigravity-tools.md (issue #137, T10).
#
# Body-size measure (same as agy's "the body is N bytes" warning): bytes after the closing "---" line of the
# frontmatter, to the end of the file.

set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
PASS=0
FAIL=0
TMP="$(mktemp -d)"
DONE=0
trap 'rm -rf "${TMP:?}"; [ "$DONE" = 1 ] || { echo "ABORTED before summary" >&2; exit 1; }' EXIT

check() { if [ "$2" -eq 0 ]; then PASS=$((PASS + 1)); echo "  PASS: $1"; else FAIL=$((FAIL + 1)); echo "  FAIL: $1"; fi; }

body() { awk 'c>=2{print} /^---[[:space:]]*$/{c++}' "$1"; }
body_bytes() { body "$1" | wc -c | tr -d ' '; }

RULE="$ROOT/antigravity/rules/metaswarm.md"
HEAD_SRC="$ROOT/templates/antigravity-rule-head.md"
TOOLS="$ROOT/skills/start/references/antigravity-tools.md"
# The marker is pinned here AND read from _common.sh, so neither can drift alone.
MARKER='[metaswarm adapter run: do not orchestrate]'

echo "Antigravity plugin content"

echo "Test 1: always-on rule"
[ -f "$RULE" ]; check "antigravity/rules/metaswarm.md exists" $?
[ "$(head -1 "$RULE" 2>/dev/null)" = "---" ] && [ "$(sed -n 2p "$RULE" 2>/dev/null)" = "trigger: always_on" ] && [ "$(sed -n 3p "$RULE" 2>/dev/null)" = "---" ]
check "rule starts with trigger: always_on frontmatter" $?
sz="$(wc -c < "$RULE" 2>/dev/null | tr -d ' ')"
[ -n "$sz" ] && [ "$sz" -lt 24000 ] && [ $((sz / 4)) -lt 20000 ]
check "rule is under 24,000 bytes and 20,000 tokens (bytes/4); size=${sz:-none}" $?
[ "$(grep -o 'ADAPTER_PROMPT_MARKER=.*' "$ROOT/skills/external-tools/adapters/_common.sh" | sed "s/^ADAPTER_PROMPT_MARKER='//; s/'\$//")" = "$MARKER" ]
check "pinned marker equals ADAPTER_PROMPT_MARKER in _common.sh" $?
grep -qF -- "$MARKER" "$RULE" 2>/dev/null
check "rule contains the adapter-run marker" $?
grep -qF 'metaswarm-snapshot.sh --compare' "$RULE" 2>/dev/null
check "rule contains metaswarm-snapshot.sh --compare" $?
grep -qF 'never re-taken' "$RULE" 2>/dev/null
check "rule states the C18 one rule (never re-taken)" $?
heading="$(grep -m1 '^## Workflow Enforcement' "$ROOT/templates/AGENTS.md")"
grep -qxF -- "$heading" "$RULE" 2>/dev/null
check "rule has the Workflow Enforcement heading verbatim from templates/AGENTS.md" $?
# The whole section (heading to next ## heading) is copied byte for byte.
awk '/^## Workflow Enforcement/{on=1; print; next} on && /^## /{exit} on{print}' "$ROOT/templates/AGENTS.md" > "$TMP/we.txt"
[ -s "$TMP/we.txt" ] && python3 - "$RULE" "$TMP/we.txt" <<'PY'
import sys
rule = open(sys.argv[1], encoding="utf-8").read()
sec = open(sys.argv[2], encoding="utf-8").read().rstrip("\n")
sys.exit(0 if sec in rule else 1)
PY
check "rule carries the full Workflow Enforcement section of templates/AGENTS.md" $?
grep -q '^### Context Recovery' "$RULE" 2>/dev/null && grep -qF 'run `bd prime` yourself' "$RULE" \
  && ! grep -qF 'runs `bd prime` automatically' "$RULE"
check "rule has Context Recovery with the hook sentence replaced by run \`bd prime\` yourself" $?
grep -qF 'skills/start/references/antigravity-tools.md' "$RULE" 2>/dev/null
check "rule points at skills/start/references/antigravity-tools.md" $?
grep -qF 'Decision requests' "$RULE" 2>/dev/null && grep -qF 'delivery-scope.md' "$RULE"
check "rule cites Decision requests in delivery-scope.md" $?
grep -qF 'agy plugin list --json' "$RULE" 2>/dev/null && grep -qF 'CLAUDE_PLUGIN_ROOT' "$RULE" \
  && grep -qF 'command -v metaswarm-agents.sh' "$RULE" && grep -qF '~/.gemini/config/plugins/metaswarm' "$RULE"
check "rule gives the plugin-root resolution order (design Part 3 item 9)" $?
# T12 filled the placeholder T10 left: the consent section replaces it in the head and in the rule.
! grep -qF 'T12-CONSENT-PLACEHOLDER' "$HEAD_SRC" 2>/dev/null && ! grep -qF 'T12-CONSENT-PLACEHOLDER' "$RULE" \
  && grep -q '^## Consent for coding adapters' "$HEAD_SRC" && grep -q '^## Consent for coding adapters' "$RULE"
check "rule head and rule carry the consent section in place of the T12 placeholder" $?
[ -f "$HEAD_SRC" ] && cmp -s "$HEAD_SRC" "$ROOT/skills/setup/templates/antigravity-rule-head.md"
check "templates/antigravity-rule-head.md has its skills/setup/templates mirror" $?

echo "Test 2: rules.json and plugin.json"
[ "$(jq -c . "$ROOT/rules.json" 2>/dev/null)" = '{"entries":[{"path":"antigravity/rules"}]}' ]
check "rules.json is exactly {\"entries\":[{\"path\":\"antigravity/rules\"}]}" $?
jq -e '.skills | type == "array" and (index("./skills/") != null) and (index("./antigravity/skills/") != null)' \
  "$ROOT/.antigravity-plugin/plugin.json" >/dev/null 2>&1
check "plugin.json skills lists ./skills/ and ./antigravity/skills/" $?

echo "Test 3: wrapper skills"
WRAPPERS="brainstorm external-tools-health handle-pr-comments prime review-design start-task update metaswarm-setup metaswarm-update-version"
n="$(ls -d "$ROOT"/antigravity/skills/*/ 2>/dev/null | wc -l | tr -d ' ')"
[ "$n" -eq 9 ]; check "9 wrapper skill directories (found $n)" $?
bad=""
for w in $WRAPPERS; do
  f="$ROOT/antigravity/skills/$w/SKILL.md"
  [ -f "$f" ] || { bad="$bad $w(missing)"; continue; }
  [ -f "$ROOT/commands/$w.md" ] || bad="$bad $w(no command)"
  grep -qF "name: $w" "$f" || bad="$bad $w(name)"
  grep -qF "\`commands/$w.md\`" "$f" || bad="$bad $w(commands path)"
  grep -qF '~/.gemini/config/plugins/metaswarm/' "$f" || bad="$bad $w(fixed path)"
  grep -qF 'agy plugin list --json' "$f" || bad="$bad $w(fallback)"
  grep -qF 'PLUGIN_ROOT' "$f" || bad="$bad $w(PLUGIN_ROOT)"
  grep -qF 'bin/ and lib/' "$f" || bad="$bad $w(bin/lib)"
done
[ -z "$bad" ]; check "each wrapper names commands/<name>.md, the fixed path, the agy plugin list fallback and PLUGIN_ROOT:$bad" $?
bad=""
for w in metaswarm-setup metaswarm-update-version; do
  grep -qi 'deprecated' "$ROOT/antigravity/skills/$w/SKILL.md" 2>/dev/null || bad="$bad $w"
done
[ -z "$bad" ]; check "the two alias wrappers are marked deprecated:$bad" $?
bad=""
for d in "$ROOT"/skills/*/; do [ -d "$ROOT/antigravity/skills/$(basename "$d")" ] && bad="$bad $(basename "$d")"; done
[ -z "$bad" ]; check "no wrapper clashes with a same-named skill in skills/:$bad" $?

echo "Test 4: oversized-skill guard lines"
over=""; bad=""; near=""
for f in "$ROOT"/skills/*/SKILL.md; do
  nm="$(basename "$(dirname "$f")")"
  b="$(body_bytes "$f")"
  [ "$b" -gt 23000 ] && near="$near $nm=$b"
  [ "$b" -gt 24000 ] || continue
  over="$over $nm"
  want="On Antigravity this skill is longer than the loader shows: read the full file at \`~/.gemini/config/plugins/metaswarm/skills/$nm/SKILL.md\` before acting (if that path is missing, take the \`path\` of the plugin named \`metaswarm\` from \`agy plugin list --json\`)."
  [ "$(body "$f" | head -1)" = "$want" ] || bad="$bad $nm"
done
[ -z "$bad" ]; check "every skill over 24,000 body bytes has the guard line as its first body line (bad:$bad)" $?
for nm in orchestrated-execution start design-review-gate plan-review-gate setup; do
  case "$over " in *" $nm "*) ;; *) bad="$bad $nm";; esac
done
[ -z "$bad" ]; check "the five known oversized skills are all over the limit (still guarded):$bad" $?
echo "  INFO: skills over 23,000 body bytes:$near"

echo "Test 5: bracket lines and the five-file content test"
LINE='When the host is `antigravity`, bracket this dispatch with the read-only change check (`skills/start/references/antigravity-tools.md`, steps 1-4).'
bad=""
for nm in design-review-gate plan-review-gate orchestrated-execution; do
  c="$(grep -cxF -- "$LINE" "$ROOT/skills/$nm/SKILL.md")"
  [ "$c" -eq 1 ] || bad="$bad $nm($c)"
done
[ -z "$bad" ]; check "design-review-gate, plan-review-gate and orchestrated-execution each carry the bracket line once:$bad" $?
bad=""
for f in "$RULE" "$TOOLS" "$ROOT/skills/design-review-gate/SKILL.md" "$ROOT/skills/plan-review-gate/SKILL.md" "$ROOT/skills/orchestrated-execution/SKILL.md"; do
  grep -qF 'metaswarm-snapshot.sh' "$f" 2>/dev/null || grep -qF 'antigravity-tools.md' "$f" 2>/dev/null || bad="$bad ${f#$ROOT/}"
done
[ -z "$bad" ]; check "the rule, antigravity-tools.md and the three gate/execution skills mention the snapshot or the bracket steps:$bad" $?

echo "Test 6: skills/start/references/antigravity-tools.md"
[ -f "$TOOLS" ]; check "antigravity-tools.md exists" $?
grep -qF 'invoke_subagent' "$TOOLS" 2>/dev/null && grep -qF 'metaswarm-<role>' "$TOOLS"
check "dispatch metaswarm-<role> agents via invoke_subagent" $?
grep -qF 'Task(' "$TOOLS" 2>/dev/null && grep -qF 'TeamCreate' "$TOOLS" && grep -qF 'SendMessage' "$TOOLS" && grep -qF 'send_message' "$TOOLS"
check "maps Task(, TeamCreate, SendMessage to invoke_subagent/send_message" $?
grep -qi 'task artifact' "$TOOLS" 2>/dev/null
check "maps todos to a task artifact" $?
grep -qi 'send_message' "$TOOLS" 2>/dev/null && grep -qiE 'falls? back to Task Mode' "$TOOLS"
check "Team Mode falls back to Task Mode when send_message is unavailable" $?
ok=0
for s in 1 2 3 4; do grep -qE "^$s\. " "$TOOLS" 2>/dev/null || ok=1; done
grep -qF 'metaswarm-snapshot.sh' "$TOOLS" 2>/dev/null && grep -qF -- '--compare' "$TOOLS" && grep -qF 'never re-taken' "$TOOLS" || ok=1
check "gives bracket steps 1-4 with the snapshot CLI and the never-re-taken rule" $ok
grep -qF 'scope_violation' "$TOOLS" 2>/dev/null && grep -qF '.git/hooks' "$TOOLS"
check "bracket: exit 1 fails with scope_violation and the .git/config / .git/hooks note" $?

echo "Test 7: generators are drift-checked"
mkroot() { # fresh root with the generator inputs
  local r="$1"; mkdir -p "$r/templates"
  cp "$ROOT/templates/AGENTS.md" "$ROOT/templates/CLAUDE.md" "$ROOT/templates/antigravity-rule-head.md" "$r/templates/" 2>/dev/null
}
gen() { node -e '
const m = require(process.argv[1] + "/lib/sync-resources.js");
const root = process.argv[2], fs = require("fs"), path = require("path");
const items = [m.buildAntigravityRule(root), ...m.buildAntigravityWrappers(root)];
for (const { path: p, content } of items) { fs.mkdirSync(path.dirname(path.join(root, p)), { recursive: true }); fs.writeFileSync(path.join(root, p), content); }
' "$ROOT" "$1"; }
chk() { node -e '
const m = require(process.argv[1] + "/lib/sync-resources.js");
process.exit(m.checkAntigravityRule(process.argv[2]) + m.checkAntigravityWrappers(process.argv[2]) > 0 ? 1 : 0);
' "$ROOT" "$1" 2>"$TMP/chk.err"; }
R="$TMP/root"; mkroot "$R"; gen "$R" 2>"$TMP/gen.err"
chk "$R"; check "freshly generated rule and wrappers pass the drift check" $?
cmp -s "$R/antigravity/rules/metaswarm.md" "$RULE" && for w in $WRAPPERS; do cmp -s "$R/antigravity/skills/$w/SKILL.md" "$ROOT/antigravity/skills/$w/SKILL.md" || exit_bad=1; done
[ -z "${exit_bad:-}" ]; check "committed rule and wrappers equal the generator output" $?
echo "hand edit" >> "$R/antigravity/rules/metaswarm.md"
chk "$R"; [ $? -ne 0 ] && grep -q 'DRIFT: antigravity/rules/metaswarm.md' "$TMP/chk.err"
check "hand-editing the generated rule makes the check fail with DRIFT" $?
gen "$R" 2>/dev/null
echo "hand edit" >> "$R/antigravity/skills/prime/SKILL.md"
chk "$R"; [ $? -ne 0 ] && grep -q 'DRIFT: antigravity/skills/prime/SKILL.md' "$TMP/chk.err"
check "hand-editing a wrapper makes the check fail with DRIFT" $?
gen "$R" 2>/dev/null
rm "$R/antigravity/skills/prime/SKILL.md"
chk "$R"; [ $? -ne 0 ] && grep -q 'MISSING: antigravity/skills/prime/SKILL.md' "$TMP/chk.err"
check "a missing wrapper makes the check fail with MISSING" $?
gen "$R" 2>/dev/null; mkdir -p "$R/antigravity/skills/stray"; echo x > "$R/antigravity/skills/stray/SKILL.md"
chk "$R"; [ $? -ne 0 ] && grep -q 'ORPHAN: antigravity/skills/stray' "$TMP/chk.err"
check "an extra wrapper directory makes the check fail with ORPHAN" $?
gen "$R" 2>/dev/null; rm "$R/templates/antigravity-rule-head.md"
chk "$R"; [ $? -ne 0 ]
check "a missing rule head source fails loudly, not silently" $?

echo ""
echo "Results: $PASS passed, $FAIL failed"
DONE=1
[ "$FAIL" -eq 0 ]
