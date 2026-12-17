#!/usr/bin/env bash
# tests/agents/test-reviewer-criteria.sh
# #105: reviewer agent definitions carry their role criteria, so a fresh
# subagent gets them whatever the orchestrator's prompt says. The embedded
# copies must not drift from their sources:
#   design-reviewer "## Role criteria"  <- each role's "## Review Criteria" in
#                                           skills/design-review-gate/SKILL.md
#   plan-reviewer   "## Role criteria"  <- "## Review Categories" in
#                                           rubrics/plan-review-rubric-adversarial.md
# Comparison strips leading '#' and whitespace and drops blank lines, so the
# demoted heading levels inside the embed don't count as drift.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
DRG="$REPO_ROOT/skills/design-review-gate/SKILL.md"
RUBRIC="$REPO_ROOT/rubrics/plan-review-rubric-adversarial.md"
PASS=0
FAIL=0
pass() { PASS=$((PASS + 1)); echo "  PASS: $1"; }
fail() { FAIL=$((FAIL + 1)); echo "  FAIL: $1"; }
assert_in() { # <label> <text> <fixed-string>...
  local label="$1" text="$2" s; shift 2
  for s in "$@"; do
    if ! grep -qF -e "$s" <<<"$text"; then fail "$label: missing '$s'"; return; fi
  done
  pass "$label"
}

NEG=""
DONE=0
trap '${NEG:+rm -rf "$NEG"}; [ "$DONE" = 1 ] || { echo "ABORTED before summary" >&2; exit 1; }' EXIT

norm() { sed -E 's/^#+//; s/^[[:space:]]+//; s/[[:space:]]+$//' | grep -v '^$' || true; }

# src_role <skill file> <prompt heading>: the role's checklist, from the line after
# "## Review Criteria" to the first stop marker.
src_role() {
  awk -v h="### $2" '
    $0 == h { inblk = 1; next }
    inblk && /^### .* Agent Prompt$/ { exit }
    inblk && $0 == "## Review Criteria" { on = 1; next }
    on && (index($0, "${sharedFindingRules}") || /^## Required Context/ || /^## Output Format/) { exit }
    on { print }
  ' "$1"
}
# emb_role <agent file> <role>: the "### <role>" subsection of "## Role criteria".
emb_role() {
  awk -v h="### $2" '
    $0 == "## Role criteria" { sec = 1; next }
    sec && /^## / { exit }
    sec && $0 == h { on = 1; next }
    on && /^### / { exit }
    on { print }
  ' "$1"
}
src_plan() { awk '$0 == "## Review Categories" { on = 1; next } on && $0 == "---" { exit } on { print }' "$1"; }
# emb_plan <agent file>: "## Role criteria" from its first ### heading to the section end.
emb_plan() { awk '$0 == "## Role criteria" { sec = 1; next } sec && /^## / { exit } sec && /^### / { on = 1 } on { print }' "$1"; }

# same <label> <source text> <embedded text>
same() {
  local a b
  a="$(norm <<<"$2")"; b="$(norm <<<"$3")"
  if [ -z "$a" ]; then fail "$1: source block is empty"; return; fi
  if [ "$a" = "$b" ]; then pass "$1"; else
    fail "$1: embedded criteria drifted from the source"
    { diff <(echo "$a") <(echo "$b") || true; } | head -6 | sed "s/^/      /"
  fi
}

ROLES=("PM|Product Manager Agent Prompt" "Architect|Architect Agent Prompt" "Designer|Designer Agent Prompt"
  "Security|Security Design Agent Prompt" "UX|UX Reviewer Agent Prompt" "CTO|CTO Agent Prompt")

check_design() { # <label prefix> <skill file> <agent file>
  local r role head
  for r in "${ROLES[@]}"; do
    role="${r%%|*}"; head="${r#*|}"
    same "$1 design-reviewer $role criteria match the gate prompt" "$(src_role "$2" "$head")" "$(emb_role "$3" "$role")"
  done
}

echo "Embedded criteria match their sources"
for d in agents skills/start/agents; do
  check_design "$d:" "$DRG" "$REPO_ROOT/$d/design-reviewer.md"
  same "$d: plan-reviewer criteria match the rubric's Review Categories" "$(src_plan "$RUBRIC")" "$(emb_plan "$REPO_ROOT/$d/plan-reviewer.md")"
done

echo "Criteria apply whatever the task prompt focuses on"
for d in agents skills/start/agents; do
  for a in design-reviewer plan-reviewer; do
    RC="$(awk '$0 == "## Role criteria" { on = 1 } on && /^## / && $0 != "## Role criteria" { exit } on { print }' "$REPO_ROOT/$d/$a.md")"
    assert_in "$d/$a: Role criteria apply whatever the task prompt focuses on" "$RC" \
      'whatever the task prompt focuses on' 'never replaces these criteria'
  done
  CC="$(awk '$0 == "## Criteria check" { on = 1; next } on && /^## / { exit } on { print }' "$REPO_ROOT/$d/design-reviewer.md")"
  assert_in "$d/design-reviewer: requires a Criteria check table" "$CC" \
    '### Criteria check' 'one row per checklist item' 'PASS / FAIL / N/A' 'one line of evidence'
  CC="$(awk '$0 == "## Criteria check" { on = 1; next } on && /^## / { exit } on { print }' "$REPO_ROOT/$d/plan-reviewer.md")"
  assert_in "$d/plan-reviewer: requires a Criteria check table over its category's checks" "$CC" \
    '### Criteria check' "one row per check in your role's category table" 'PASS / FAIL / N/A' 'one line of evidence' \
    'right after the `Criteria applied:` line'
done

echo "Criteria receipt (fix 3)"
sect() { awk -v h="$1" '$0 == h { on = 1; next } on && /^## / { exit } on { print }' "$2"; }
for d in agents skills/start/agents; do
  for a in design-reviewer plan-reviewer adversarial-reviewer; do
    RS="$(sect "## Criteria receipt" "$REPO_ROOT/$d/$a.md")"
    assert_in "$d/$a: requires the Criteria applied receipt after the verdict heading" "$RS" \
      '`Criteria applied: ' 'directly after the verdict heading' 'first line of the body' \
      'the rubric you actually applied' 're-requested'
  done
  RS="$(sect "## Criteria receipt" "$REPO_ROOT/$d/adversarial-reviewer.md")"
  assert_in "$d/adversarial-reviewer: receipt names the rubric per mode" "$RS" \
    'Collaborative mode' 'code-review-rubric' 'Adversarial mode' 'adversarial-review-rubric' 'names a different rubric'
  first="$(awk '/^## / { print; exit }' "$REPO_ROOT/$d/adversarial-reviewer.md")"
  [ "$first" = "## Criteria receipt" ] && pass "$d/adversarial-reviewer: the receipt is the first section" \
    || fail "$d/adversarial-reviewer: first section is '$first', not the receipt"
  assert_in "$d/adversarial-reviewer: the rubric file's severity tables are binding" "$RS" \
    'Read the rubric file for your mode before you review' 'classification tables set severity'
  assert_in "$d/design-reviewer: Criteria check table comes right after the receipt" \
    "$(sect "## Criteria check" "$REPO_ROOT/$d/design-reviewer.md")" 'right after the `Criteria applied:` line'
done
GUIDE_RULE="$(grep -F 'Missing criteria receipt' "$REPO_ROOT/guides/delivery-scope.md" || true)"
assert_in "guide: missing receipt is re-requested once, then accepted as a follow-up" "$GUIDE_RULE" \
  '`Criteria applied:`' 'any verdict' 're-requested once' 'accepted' 'follow-up' 'never blocks' \
  'Codex' 'Gemini' 'in-session'
for g in skills/plan-review-gate/SKILL.md skills/design-review-gate/SKILL.md skills/orchestrated-execution/SKILL.md; do
  assert_in "$g: malformed-output rule covers a missing receipt" "$(grep -F 'is re-requested once in the contract format' "$REPO_ROOT/$g")" \
    'without a `Criteria applied:` line' 're-requested once' 'never blocks'
done

echo "JSON replies carry the receipt and the criteria check (design gate)"
IFACE="$(awk '/^interface ReviewResult/ { on = 1 } on { print } on && /^}/ { exit }' "$DRG")"
assert_in "$DRG: ReviewResult has criteria_applied and criteria_check" "$IFACE" \
  'criteria_applied: string' 'criteria_check: { item: string; result: "PASS" | "FAIL" | "N/A"; evidence: string }[]'
n="$(grep -c '"criteria_applied": "<role> — <criteria sections and rubric or persona file applied>",' "$DRG" || true)"
[ "$n" -eq 6 ] && pass "$DRG: all 6 role JSON examples carry criteria_applied" || fail "$DRG: $n of 6 role JSON examples carry criteria_applied"
n="$(grep -c '"criteria_check": \[{ "item": "<checklist item>", "result": "PASS|FAIL|N/A", "evidence": "<one line>" }\],' "$DRG" || true)"
[ "$n" -eq 6 ] && pass "$DRG: all 6 role JSON examples carry criteria_check" || fail "$DRG: $n of 6 role JSON examples carry criteria_check"
for d in agents skills/start/agents; do
  assert_in "$d/design-reviewer: a JSON reply carries the receipt and table as fields" \
    "$(sect "## Criteria receipt" "$REPO_ROOT/$d/design-reviewer.md")$(sect "## Criteria check" "$REPO_ROOT/$d/design-reviewer.md")" \
    'When the task asks for JSON' '`criteria_applied`' '`criteria_check`'
done
assert_in "guide: a JSON reply's criteria_applied field counts as the receipt" "$GUIDE_RULE" '`criteria_applied` field'
assert_in "$DRG: a JSON review's criteria_applied field counts as the receipt" \
  "$(grep -F 'is re-requested once in the contract format' "$DRG")" 'or a JSON review without a `criteria_applied` field'

echo "External claims rule (#142)"
ADV="$REPO_ROOT/rubrics/adversarial-review-rubric.md"
CODE="$REPO_ROOT/rubrics/code-review-rubric.md"
SCOPE="$REPO_ROOT/guides/delivery-scope.md"
assert_in "adversarial rubric: External Claims category names the three marks and the source URL" \
  "$(sect "### 6. External Claims (blocker threshold)" "$ADV")" 'CONFIRMED' 'WRONG' 'UNVERIFIABLE' 'source URL' 'official docs'
assert_in "adversarial rubric: a WRONG claim a reader would act on is a blocker" \
  "$(sect "### 6. External Claims (blocker threshold)" "$ADV")" 'WRONG' 'would act on' 'severity major' 'following the instruction'
assert_in "adversarial rubric: UNVERIFIABLE is not a blocker by itself and goes to the orchestrator" \
  "$(sect "### 6. External Claims (blocker threshold)" "$ADV")" 'UNVERIFIABLE' 'Not a blocker by itself' 'orchestrator'
assert_in "adversarial rubric: the output format carries the External Claims list" \
  "$(cat "$ADV")" '### External Claims' 'CONFIRMED | WRONG | UNVERIFIABLE'
assert_in "code-review rubric: carries the external claims rule" "$(cat "$CODE")" \
  'External claims' 'CONFIRMED' 'WRONG' 'UNVERIFIABLE' 'source URL' 'not a blocker by itself'
assert_in "design-review-gate shared finding rules carry the external claims rule" \
  "$(awk '/^### Shared Finding Rules/ { on = 1; next } /^### Product Manager Agent Prompt/ { on = 0 } on' "$DRG")" 'CONFIRMED' 'WRONG' 'UNVERIFIABLE' 'source URL'
assert_in "delivery-scope: a wrong instruction a user would follow is a credible normal-usage failure" \
  "$(sect "## Policy" "$SCOPE")" 'a wrong instruction a user would follow'
assert_in "orchestrated-execution Phase 3 PASS checks UNVERIFIABLE external claims before commit" \
  "$(grep -F 'UNVERIFIABLE external claims' "$REPO_ROOT/skills/orchestrated-execution/SKILL.md")" 'UNVERIFIABLE' 'official docs' 'follow-up'
assert_in "delivery-scope: the orchestrator checks UNVERIFIABLE claims before commit or files a follow-up" \
  "$(cat "$SCOPE")" 'UNVERIFIABLE' 'Before the commit the orchestrator checks' 'follow-up'

EXT="$REPO_ROOT/rubrics/external-tool-review-rubric.md"
AGENT="$REPO_ROOT/agents/adversarial-reviewer.md"
assert_in "external-tool rubric: carries the external claims rule inside the findings structure" \
  "$(sect "### 6. External Claims" "$EXT")" 'CONFIRMED' 'WRONG' 'UNVERIFIABLE' 'source URL' 'severity major' 'UNVERIFIABLE external claim:' 'not a blocker by itself'
for f in "$ADV" "$CODE" "$DRG" "$SCOPE" "$EXT"; do
  assert_in "$f: a reviewer that could not open the official source marks UNVERIFIABLE, never WRONG from memory" \
    "$(cat "$f")" 'never WRONG from memory'
done
assert_in "adversarial-reviewer agent: Step A5 format carries External Claims" \
  "$(awk '/^### Step A5: Produce Adversarial Output/ { on = 1; next } /^### Step A6/ { on = 0 } on' "$AGENT")" '### External Claims' 'CONFIRMED | WRONG | UNVERIFIABLE'

echo "Self-test: drift is detected"
NEG="$(mktemp -d)"
cp "$REPO_ROOT/agents/design-reviewer.md" "$NEG/d.md"
sed -i.bak 's/Follows existing codebase patterns/Follows some codebase patterns/' "$NEG/d.md"
neg="$(check_design "neg" "$DRG" "$NEG/d.md" 2>&1 || true)"
if grep -q "FAIL: neg design-reviewer Architect criteria match the gate prompt: embedded criteria drifted" <<<"$neg"; then
  pass "self-test: a changed Architect checklist line is reported as drift"
else
  fail "self-test: a changed Architect checklist line was not detected"
fi
neg="$(same "neg-empty" "" "")"
if grep -q "FAIL: neg-empty: source block is empty" <<<"$neg"; then pass "self-test: an empty source is never a match"; else fail "self-test: an empty source matched"; fi
rm -rf "${NEG:?}"; NEG=""

echo ""
echo "Results: $PASS passed, $FAIL failed"
DONE=1
[ "$FAIL" -eq 0 ] || exit 1
