#!/usr/bin/env bash
# tests/agents/test-spec-fidelity.sh
# guides/spec-fidelity.md holds the six rules once; every place that does the work points at it,
# the reviewer writes expectations before reading the code, and the brief leaves out the author's reading.

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$ROOT"
GUIDE="guides/spec-fidelity.md"
PASS=0
FAIL=0
DONE=0
trap '[ "$DONE" = 1 ] || { echo "ABORTED before summary" >&2; exit 1; }' EXIT

pass() { PASS=$((PASS + 1)); echo "  PASS: $1"; }
fail() { FAIL=$((FAIL + 1)); echo "  FAIL: $1"; }
has() { if grep -qF -- "$2" "$1" 2>/dev/null; then pass "$1 has '$2'"; else fail "$1 missing '$2'"; fi; }

echo "Test 1: the guide states the six rules"
for s in '## 1. Settle contradictions with evidence' '## 2. Review blind first' "## 3. Use the spec's vocabulary" \
  '## 4. Run the finished program from a clean copy' '## 5. Let ambiguity decide the review' '## 6. Hold on to every spec and example' \
  'prefer the one that reports bad input' 'Do not guess at wording' 'When nobody can answer'; do
  has "$GUIDE" "$s"
done

echo "Test 2: copies are in sync where the guide is used"
for d in orchestrated-execution start; do
  if cmp -s "$GUIDE" "skills/$d/guides/spec-fidelity.md"; then pass "$d copy in sync"; else fail "$d copy missing or different"; fi
done

echo "Test 3: each step points at the guide"
for f in commands/start-task.md agents/coder.md agents/supercoder.md agents/adversarial-reviewer.md \
  skills/start/agents/coder.md skills/start/agents/supercoder.md skills/start/agents/adversarial-reviewer.md \
  rubrics/adversarial-review-rubric.md skills/orchestrated-execution/SKILL.md; do
  has "$f" 'guides/spec-fidelity.md'
done
if cmp -s commands/start-task.md .claude/commands/start-task.md; then pass "start-task copies match"; else fail "start-task copies differ"; fi

echo "Test 4: the reviewer goes blind first, and the brief leaves the author's reading out"
has agents/adversarial-reviewer.md 'before opening the diff'
has rubrics/adversarial-review-rubric.md '### Expected Behaviour (written before reading the code)'
has skills/orchestrated-execution/SKILL.md 'before you open the diff'
has skills/orchestrated-execution/SKILL.md "NOT the author's interpretation"

echo "Test 5: ambiguity adds a review to the simple flow"
SIMPLE="$(awk '/^### 2\. Simple Task Flow/{on=1} /^### 3\./{on=0} on' commands/start-task.md)"
for s in 'blind review' 'clean copy'; do
  if grep -qF -- "$s" <<<"$SIMPLE"; then pass "simple flow has '$s'"; else fail "simple flow missing '$s'"; fi
done

echo "Test 6: readings cover the procedure, the table is complete, and a disagreement gets a third reading"
for s in 'which steps run' 'when processing stops' 'including the error rules' '### When author and reviewer disagree' \
  'does not say that there is a disagreement'; do
  has "$GUIDE" "$s"
done
for f in agents/adversarial-reviewer.md skills/start/agents/adversarial-reviewer.md rubrics/adversarial-review-rubric.md; do
  has "$f" 'which steps run'
done
for f in commands/start-task.md skills/orchestrated-execution/SKILL.md; do has "$f" 'third reading'; done

echo "Test 7: tool settings do not create a package manifest, and the clean copy is first run as delivered"
for s in 'exactly as committed' 'Delete nothing from the copy first' 'package manifest' 'own settings file'; do has "$GUIDE" "$s"; done
for f in agents/coder.md skills/start/agents/coder.md agents/supercoder.md skills/start/agents/supercoder.md; do has "$f" 'package manifest'; done
for f in commands/start-task.md skills/orchestrated-execution/SKILL.md rubrics/adversarial-review-rubric.md; do has "$f" 'exactly as committed'; done

echo "Test 8: spec examples are kept, old input keeps working, and real messages are read"
for s in 'the input exactly as written' 'Run the kept examples, unedited' 'is a regression unless the new spec clearly says' \
  'keep accepting it' 'including when its value is zero' 'test each feature with each variant' \
  'Check the real messages before you finish' 'does not replace them'; do has "$GUIDE" "$s"; done
for f in agents/coder.md agents/supercoder.md agents/adversarial-reviewer.md commands/start-task.md \
  skills/start/agents/coder.md skills/start/agents/supercoder.md skills/start/agents/adversarial-reviewer.md \
  skills/orchestrated-execution/SKILL.md rubrics/adversarial-review-rubric.md; do has "$f" 'rule 6'; done

echo "Test 9: messages and fields are checked in tables from real runs, required fields are enforced, rounds need a spec quote"
for s in '| Condition, quoted from the spec |' '| Output | Field |' 'do not fill in the last column from the code' \
  'input that leaves it out is an error from then on' 'an old value in that field stays valid' \
  '### When another round is worth it' 'quotes the statement or example that the program breaks' \
  'never a precondition for blocking' 'still blocks under the finding contract'; do has "$GUIDE" "$s"; done
for f in agents/coder.md skills/start/agents/coder.md agents/supercoder.md skills/start/agents/supercoder.md \
  agents/adversarial-reviewer.md skills/start/agents/adversarial-reviewer.md commands/start-task.md \
  rubrics/adversarial-review-rubric.md; do has "$f" 'table of output fields'; done
for f in agents/adversarial-reviewer.md skills/start/agents/adversarial-reviewer.md skills/orchestrated-execution/SKILL.md; do
  has "$f" 'quotes the statement or example that the program breaks'
  has "$f" 'never a precondition for blocking'
done

echo "Test 10: each spec is saved word for word, and a stated rule outlives a later example"
for s in '**Save the spec itself.**' 'word for word' 'Leave out passwords, keys and personal data' \
  'An example alone does not repeal a stated rule' 'say that the earlier spec is missing'; do has "$GUIDE" "$s"; done
for f in agents/coder.md skills/start/agents/coder.md agents/supercoder.md skills/start/agents/supercoder.md \
  agents/adversarial-reviewer.md skills/start/agents/adversarial-reviewer.md commands/start-task.md \
  rubrics/adversarial-review-rubric.md skills/orchestrated-execution/SKILL.md; do has "$f" 'saved specs'; done

echo "Test 11: outside reviewers get the same spec rules, in a rubric that stands alone"
for f in rubrics/external-tool-review-rubric.md skills/external-tools/rubrics/external-tool-review-rubric.md; do
  for s in '### 7. Spec Fidelity' 'quotes the statement or example that the program breaks' 'never a precondition for blocking' \
    'input that an earlier spec showed working' 'an old value in that field stays valid' 'An example alone does not repeal a stated rule' \
    'before you read the diff' 'Other findings are follow-ups'; do has "$f" "$s"; done
done
has skills/external-tools/SKILL.md 'every earlier spec'

echo "Test 12: quoting the spec adds a way to block and never narrows the finding contract (user decision 3A)"
# Class check: no shipped file may make a spec quote a precondition for blocking.
narrowing() { grep -rliE '(blocks?|blocker[^.]{0,20}) only (if|when)[^.]{0,30}quot|only after fixing a finding that quotes|round needs a finding that quotes|quot[^.]*\. *everything else is a follow-up|must quote[^.]{0,40} to block|only findings that quote[^.]{0,40} block|unless it quotes[^.]{0,40}follow-up' \
  --include='*.md' --include='*.toml' "$@" 2>/dev/null | tr '\n' ' ' || true; }
hits=$(narrowing agents antigravity commands guides rubrics skills templates .claude/commands CHANGELOG.md AGENTS.md GEMINI.md)
if [ -z "$hits" ]; then pass "no file makes a spec quote a precondition for blocking"; else fail "narrowing rule in: $hits"; fi
NEG="$(mktemp -d)"; trap 'rm -f "${NEG:?}"/*.md; rmdir "$NEG" 2>/dev/null || true; [ "$DONE" = 1 ] || { echo "ABORTED before summary" >&2; exit 1; }' EXIT
n=0
for w in 'A finding about behaviour blocks only if it quotes the spec.' 'It is a blocker only if it quotes the spec.' \
  'A finding blocks only when it quotes a statement.' 'A quoted finding blocks. Everything else is a follow-up.' \
  'Blocks only if it quotes the spec.' 'It blocks if it quotes the spec. everything else is a follow-up.' 'A finding must quote the spec to block.' \
  'Only findings that quote the spec block.' 'Unless it quotes the spec, a finding is a follow-up.'; do
  n=$((n + 1)); printf '%s\n' "$w" > "$NEG/$n.md"
  if [ -n "$(narrowing "$NEG/$n.md")" ]; then pass "narrowing check catches: $w"; else fail "narrowing check misses: $w"; fi
done
for w in 'Quoting the spec is one way to block, never a precondition for blocking.' 'Minor and nit findings: everything else is a follow-up.'; do
  printf '%s\n' "$w" > "$NEG/ok.md"
  if [ -z "$(narrowing "$NEG/ok.md")" ]; then pass "narrowing check leaves alone: $w"; else fail "narrowing check flags: $w"; fi
done
for f in agents/adversarial-reviewer.md skills/start/agents/adversarial-reviewer.md antigravity/agents/metaswarm-adversarial-reviewer.md \
  skills/orchestrated-execution/SKILL.md rubrics/external-tool-review-rubric.md skills/external-tools/rubrics/external-tool-review-rubric.md \
  commands/start-task.md; do has "$f" 'critical or major finding with `protects`'; done
has "$GUIDE" 'The finding contract decides first'
for f in rubrics/external-tool-review-rubric.md skills/external-tools/rubrics/external-tool-review-rubric.md; do
  has "$f" 'no concrete, reachable trigger'
done

DONE=1
echo "Results: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
