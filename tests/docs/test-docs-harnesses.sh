#!/usr/bin/env bash
# tests/docs/test-docs-harnesses.sh
# docs/harnesses.md: one mental model (orchestrator + helpers) for 1, 2 or 3 harnesses (issue #137, T15).

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
PASS=0
FAIL=0
DONE=0
trap '[ "$DONE" = 1 ] || { echo "ABORTED before summary" >&2; exit 1; }' EXIT

check() { if [ "$2" -eq 0 ]; then PASS=$((PASS + 1)); echo "  PASS: $1"; else FAIL=$((FAIL + 1)); echo "  FAIL: $1"; fi; }
has() { grep -qiE -- "$2" "$1" 2>/dev/null; }

G="$ROOT/docs/harnesses.md"
AG="$ROOT/docs/README.antigravity.md"

echo "== guide exists =="
[ -f "$G" ]; check "docs/harnesses.md exists" $?

echo "== mental model =="
has "$G" 'orchestrator'; check "defines the orchestrator" $?
has "$G" 'helpers?'; check "defines helpers" $?
for h in 'Claude Code' 'Codex' 'Antigravity'; do
  has "$G" "$h"; check "names $h" $?
done
grep -qE '^#+ .*Step 1|^1\. \*\*Install' "$G" || has "$G" 'step 1'; check "has step 1" $?
has "$G" 'step 2'; check "has step 2" $?
has "$G" 'step 3'; check "has step 3" $?
has "$G" '/setup'; check "mentions /setup" $?
has "$G" '\$setup'; check "mentions \$setup for Codex" $?
has "$G" '/setup.*(detect|finds)|(detect|finds).*/setup'; check "/setup detects helpers" $?
has "$G" 'different (model )?family'; check "says helpers are another family" $?
has "$G" '/external-tools-health'; check "mentions /external-tools-health" $?

echo "== 1, 2 or 3 harnesses =="
grep -qiE '^#+ .*1, 2 or 3 harnesses' "$G"; check "has the 1, 2 or 3 harnesses section" $?
# 3x3 table: a row per orchestrator, same-family cell is an em dash
for row in 'Claude Code' 'Codex' 'Antigravity'; do
  grep -E "^\| *$row *\|" "$G" | grep -q '—'; check "table row $row has a same-family dash" $?
done
[ "$(grep -cE '^\| *(Claude Code|Codex|Antigravity) *\|.*—' "$G")" -ge 3 ]; check "table has three rows with dashes" $?

echo "== consent =="
ANCHOR='accepted-risk-coding-adapters-run-any-shell-command'
grep -q "README\.antigravity\.md#$ANCHOR" "$G"; check "links the consent anchor" $?
grep -q '^## Accepted risk: coding adapters run any shell command$' "$AG"; check "anchor heading exists in README.antigravity.md" $?
has "$G" 'enabled: false'; check "says adapters ship enabled: false" $?

echo "== links resolve =="
BAD=0
while IFS= read -r link; do
  path="${link%%#*}"
  [ -z "$path" ] && continue
  case "$path" in http*|mailto:*) continue ;; esac
  [ -e "$ROOT/docs/$path" ] || { echo "    missing: $link"; BAD=1; }
done < <(grep -oE '\]\([^)]+\)' "$G" | sed -E 's/^\]\(//; s/\)$//')
check "every relative link in docs/harnesses.md resolves" $BAD
for f in INSTALL.md docs/README.codex.md docs/README.antigravity.md templates/external-tools-setup.md; do
  has "$G" "$(basename "$f")"; check "guide links $f" $?
done

echo "== helper offer (T16) =="
has "$G" 'signed in \(`codex login`\)'; check "codex needs sign-in (codex login)" $?
has "$G" "You're running with"; check "shows the harness summary line" $?
has "$G" 'very small project' && r=1 || r=0; check "no project-size caveat" $r

echo "== pointers =="
for f in README.md GETTING_STARTED.md INSTALL.md; do
  grep -q '(docs/harnesses\.md)' "$ROOT/$f"; check "$f links docs/harnesses.md" $?
done
for f in docs/README.codex.md docs/README.antigravity.md; do
  grep -q '(harnesses\.md)' "$ROOT/$f"; check "$f links harnesses.md" $?
done
grep -qF '(https://github.com/dsifry/metaswarm/blob/main/docs/harnesses.md)' "$ROOT/templates/external-tools-setup.md"; check "templates/external-tools-setup.md links the guide by URL (the file ships inside the plugin)" $?

echo ""
echo "Results: $PASS passed, $FAIL failed"
DONE=1
[ "$FAIL" -eq 0 ]
