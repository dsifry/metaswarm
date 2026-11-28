#!/usr/bin/env bash
# tests/commands/test-instruction-review.sh
# The instruction review is a required, numbered step of every /self-reflect run:
# it proposes instruction changes, asks as one decision request, and commits what is
# approved with the knowledge-base updates in the same PR.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
PASS=0
FAIL=0
DONE=0
trap '[ "$DONE" = 1 ] || { echo "ABORTED before summary" >&2; exit 1; }' EXIT

pass() { PASS=$((PASS + 1)); echo "  PASS: $1"; }
fail() { FAIL=$((FAIL + 1)); echo "  FAIL: $1"; }
has() { grep -qF -e "$2" "$REPO_ROOT/$1"; }
need() { # <file> <label> <fixed-string>
  has "$1" "$3" && pass "$1: $2" || fail "$1: $2 (missing '$3')"
}

# 1. The command defines the step.
F=commands/self-reflect.md
echo "Command: $F"
need $F "numbered required step" '## Step 7: Instruction Review (REQUIRED)'
need $F "never skipped" 'never skipped'
need $F "proposed list heading" 'Instruction changes proposed'
need $F "none must give a reason" 'none, because'
need $F "covers project CLAUDE.md" "project's CLAUDE.md"
need $F "covers agent and skill prompts" 'agent and skill prompts'
need $F "covers metaswarm itself" 'metaswarm itself'
need $F "offers an issue or PR on dsifry/metaswarm" 'dsifry/metaswarm'
need $F "never files automatically" 'never file one automatically'
need $F "asked as a decision request" 'guides/delivery-scope.md'
need $F "one lettered decision request" 'one decision request'
need $F "approved edits ship with KB updates" 'same commit'
need $F "rejected items recorded" 'Rejected items are recorded as rejected'
if grep -qF 'Phase C: Config Reflection (Optional)' "$REPO_ROOT/$F"; then
  fail "$F: Phase C is no longer optional"
else
  pass "$F: Phase C is no longer optional"
fi
# Step 7 must come before the report and the commit step.
l7=$(grep -n '^## Step 7:' "$REPO_ROOT/$F" | head -1 | cut -d: -f1) || true
l8=$(grep -n '^## Step 8:' "$REPO_ROOT/$F" | head -1 | cut -d: -f1) || true
l9=$(grep -n '^## Step 9:' "$REPO_ROOT/$F" | head -1 | cut -d: -f1) || true
if [ -n "$l7" ] && [ -n "$l8" ] && [ -n "$l9" ] && [ "$l7" -lt "$l8" ] && [ "$l8" -lt "$l9" ]; then
  pass "$F: steps 7, 8, 9 in order"
else
  fail "$F: steps 7, 8, 9 in order"
fi
need $F "report has the instruction section" '### Instruction Changes'

# 2. Every place that runs or describes /self-reflect says the step is required.
for f in skills/orchestrated-execution/SKILL.md guides/workflow-enforcement.md \
  templates/CLAUDE.md templates/CLAUDE-append.md templates/GEMINI.md templates/GEMINI-append.md \
  CLAUDE.md GEMINI.md commands/start-task.md skills/start/SKILL.md; do
  need "$f" "says the instruction review is required" 'instruction review'
done
need skills/orchestrated-execution/SKILL.md "checklist item" 'Run the instruction review'
need guides/workflow-enforcement.md "section" '## Instruction review (required)'
need README.md "README mentions it" 'instruction review'
need CHANGELOG.md "changelog mentions it" 'instruction review'

echo
echo "Results: $PASS passed, $FAIL failed"
DONE=1
[ "$FAIL" -eq 0 ]
