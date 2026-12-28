#!/usr/bin/env bash
# tests/agents/test-spec-fidelity.sh
# guides/spec-fidelity.md holds the six rules once; every place that does the work points at it,
# the reviewer writes expectations before reading the code, and the brief leaves out the author's reading.

set -euo pipefail
# A caller's exported repo variables must not point the fixture git commands at its repository.
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE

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
for s in 'exactly as it will be committed' 'Delete nothing from the copy first' 'package manifest' 'own settings file'; do has "$GUIDE" "$s"; done
for f in agents/coder.md skills/start/agents/coder.md agents/supercoder.md skills/start/agents/supercoder.md; do has "$f" 'package manifest'; done
for f in commands/start-task.md skills/orchestrated-execution/SKILL.md rubrics/adversarial-review-rubric.md; do has "$f" 'exactly as it will be committed'; done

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
has skills/external-tools/SKILL.md 'every earlier spec that the project has saved and that governs the behaviour the change touches'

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

echo "Test 13: review-round fixes (PR #167): clean copy, diff command, row wording, earlier specs, failure run, spec copy"
hasnt() { if grep -qF -- "$2" "$1" 2>/dev/null; then fail "$1 still has '$2'"; else pass "$1 no longer has '$2'"; fi; }
CLEAN_FILES=(commands/start-task.md skills/orchestrated-execution/SKILL.md rubrics/adversarial-review-rubric.md "$GUIDE")
# 1. The clean copy is the candidate tree, not the previous commit.
for f in "${CLEAN_FILES[@]}"; do hasnt "$f" 'exactly as committed'; done
has "$GUIDE" 'GIT_INDEX_FILE'
# The guide's export snippet, run for real: uncommitted and new files reach the copy, the real index is untouched.
SNIP="$(awk '/leaves the real index alone/{f=1; next} f && /^ *```bash$/{on=1; next} on && /^ *```$/{exit} on' "$GUIDE")"
SR="$(mktemp -d)"
( cd "$SR" && git init -q -b main && git config user.email t@example.invalid && git config user.name t \
  && printf 'old\n' > kept.txt && printf 'ignored/\n' > .gitignore && git add -A && git -c commit.gpgsign=false -c core.hooksPath=/dev/null commit -qm init \
  && printf 'new\n' > kept.txt && printf 'fresh\n' > added.txt && mkdir ignored && printf 'x\n' > ignored/junk.txt ) >/dev/null 2>&1
BEFORE="$(git -C "$SR" status --porcelain)"
OUTLINE="$( cd "$SR" && bash -c "${SNIP//<files to commit>/kept.txt added.txt}" 2>&1 )" || true
CC="$(printf '%s\n' "$OUTLINE" | sed -n 's/^clean copy: //p' | tail -1)"
if [ -n "$SNIP" ] && [ -n "$CC" ] && [ "$(cat "$CC/kept.txt" 2>/dev/null)" = new ] && [ -f "$CC/added.txt" ] && [ ! -e "$CC/ignored" ] \
  && [ "$(git -C "$SR" status --porcelain)" = "$BEFORE" ]; then
  pass "guide export snippet copies the candidate tree (new and changed files, no ignored ones) and leaves the index alone"
else fail "guide export snippet does not copy the candidate tree (output: $OUTLINE)"; fi
rm -rf "${SR:?}"
if [ -n "$CC" ] && [ -d "$CC" ]; then rm -rf "${CC:?}"; fi
# 2. The reviewer's diff includes uncommitted work.
has skills/orchestrated-execution/SKILL.md 'git add -N --'
has skills/orchestrated-execution/SKILL.md 'Run: git diff main -- ${fileScope'
hasnt skills/orchestrated-execution/SKILL.md 'Run: git diff main..HEAD -- ${fileScope'
# 3-5. Rubric rows.
RUB=rubrics/adversarial-review-rubric.md
has "$RUB" 'its fix gets a fresh review'
has "$RUB" 'unless a statement in a later spec forbids that value'
ROW="$(grep -F '| Spec contradictions |' "$RUB" || true)"
for s in 'realistic input' 'hides bad input'; do
  if grep -qF -- "$s" <<<"$ROW"; then pass "contradictions row has '$s'"; else fail "contradictions row missing '$s'"; fi
done
for f in rubrics/external-tool-review-rubric.md skills/external-tools/rubrics/external-tool-review-rubric.md; do
  has "$f" 'unless a later statement forbids that value'
  has "$f" 'on a tie, the one that reports bad input'
  has "$f" 'the behaviour the change touches'
done
# 6. A quote of the statement that rule 1 set aside is the contradiction, not a blocker.
for f in "$GUIDE" rubrics/external-tool-review-rubric.md skills/external-tools/rubrics/external-tool-review-rubric.md \
  agents/adversarial-reviewer.md skills/start/agents/adversarial-reviewer.md antigravity/agents/metaswarm-adversarial-reviewer.md \
  skills/orchestrated-execution/SKILL.md commands/start-task.md; do has "$f" 'sets aside does not by itself make a blocker'; done
# 9. A failure run only where the program has a failure case.
for f in commands/start-task.md skills/orchestrated-execution/SKILL.md "$GUIDE"; do
  hasnt "$f" 'one success and one failure'; has "$f" 'when the program has a failure case'
done
# 10. The spec copy stays inside the file scope.
for f in agents/coder.md skills/start/agents/coder.md agents/supercoder.md skills/start/agents/supercoder.md \
  antigravity/agents/metaswarm-coder.md antigravity/agents/metaswarm-supercoder.md; do has "$f" 'where the file scope allows'; done

echo "Test 14: review-round fixes 2 (PR #167): line 5 and realistic input as before, uncommitted diffs, files to commit"
SHIPPED=(agents antigravity commands guides rubrics skills templates .claude/commands CLAUDE.md AGENTS.md GEMINI.md)
# B1. Line 5 (the overengineering check) keeps its pre-PR behaviour: no written-spec exception (user decision).
for f in guides/delivery-scope.md skills/orchestrated-execution/SKILL.md skills/plan-review-gate/SKILL.md skills/design-review-gate/SKILL.md; do
  hasnt "$f" 'quotes a spec statement the program breaks'
done
# B2. Rule 1 step 4 keeps its pre-PR realistic-input test (user decision).
for f in "$GUIDE" skills/orchestrated-execution/guides/spec-fidelity.md skills/start/guides/spec-fidelity.md; do
  has "$f" '4. Find an input for which the readings give different results. If no realistic input does, the choice is technical: pick one and move on.'
done
# B3. Marking new files skips scope files that were never created, run for real.
OE=skills/orchestrated-execution/SKILL.md
hasnt "$OE" 'git add -N -- <file scope>'
MARK="$(grep -oE '`git ls-files -z --others --exclude-standard -- <file scope> \| [^`]*`' "$OE" | head -1 | tr -d '`' || true)"
MR="$(mktemp -d)"
( cd "$MR" && git init -q -b main && git config user.email t@example.invalid && git config user.name t \
  && printf 'a\n' > mod.txt && git add -A && git -c commit.gpgsign=false -c core.hooksPath=/dev/null commit -qm init && printf 'b\n' >> mod.txt && printf 'n\n' > 'new file.txt' \
  && printf 'o\n' > outside.txt ) >/dev/null 2>&1
S1="mod.txt 'new file.txt' never.txt"; S2="mod.txt never.txt"
m1="$( cd "$MR" && bash -c "${MARK//<file scope>/$S1}" 2>&1 )" && r1=0 || r1=$?
st="$(git -C "$MR" status --porcelain)"
m2="$( cd "$MR" && bash -c "${MARK//<file scope>/$S2}" 2>&1 )" && r2=0 || r2=$?
if [ -n "$MARK" ] && [ "$r1" = 0 ] && [ -z "$m1" ] && grep -qF ' A "new file.txt"' <<<"$st" && grep -qF '?? outside.txt' <<<"$st" \
  && [ "$r2" = 0 ] && [ -z "$m2" ]; then pass "marking step: never-created file, new file, modified file, and no new files all succeed quietly"
else fail "marking step fails (cmd: $MARK; rc $r1/$r2; out: $m1 $m2; status: $st)"; fi
rm -rf "${MR:?}"
# B4. The clean copy holds HEAD plus only the files that will be committed (guide snippet, run for real).
SNIP="$(awk '/leaves the real index alone/{f=1; next} f && /^ *```bash$/{on=1; next} on && /^ *```$/{exit} on' "$GUIDE")"
SR="$(mktemp -d)"
( cd "$SR" && git init -q -b main && git config user.email t@example.invalid && git config user.name t \
  && printf 'old\n' > kept.txt && printf 'gone\n' > gone.txt && printf 'keep\n' > other.txt && printf 's0\n' > staged.txt \
  && printf 'ignored/\n' > .gitignore && git add -A && git -c commit.gpgsign=false -c core.hooksPath=/dev/null commit -qm init \
  && printf 'new\n' > kept.txt && rm gone.txt && printf 'fresh\n' > added.txt && printf 'ita\n' > ita.txt && git add -N ita.txt \
  && printf 's1\n' > staged.txt && git add staged.txt && printf 'stray\n' > stray.txt && printf 'changed\n' > other.txt ) >/dev/null 2>&1
BEFORE="$(git -C "$SR" status --porcelain)"
CMD="${SNIP//<files to commit>/kept.txt gone.txt added.txt ita.txt staged.txt never.txt}"
OUTLINE="$( cd "$SR" && bash -c "$CMD" 2>&1 )" || true
CC="$(printf '%s\n' "$OUTLINE" | sed -n 's/^clean copy: //p' | tail -1)"
if grep -qF '<files to commit>' <<<"$SNIP" && [ -n "$CC" ] && [ "$(cat "$CC/kept.txt" 2>/dev/null)" = new ] && [ -f "$CC/added.txt" ] \
  && [ -f "$CC/ita.txt" ] && [ "$(cat "$CC/staged.txt" 2>/dev/null)" = s1 ] && [ ! -e "$CC/gone.txt" ] && [ ! -e "$CC/stray.txt" ] \
  && [ "$(cat "$CC/other.txt" 2>/dev/null)" = keep ] && [ ! -e "$CC/ignored" ] && [ "$(git -C "$SR" status --porcelain)" = "$BEFORE" ]; then
  pass "clean copy is HEAD plus the files to commit: new, changed, staged and deleted in, others out, real index untouched"
else fail "clean copy is not HEAD plus the files to commit (output: $OUTLINE)"; fi
EMPTY="$( cd "$SR" && bash -c "${SNIP//<files to commit>/}" 2>&1 )" && ec=0 || ec=$?
if [ "$ec" != 0 ] && ! grep -q '^clean copy: ' <<<"$EMPTY"; then pass "clean copy refuses an empty list of files to commit"
else fail "clean copy with no files to commit did not refuse (output: $EMPTY)"; CE="$(sed -n 's/^clean copy: //p' <<<"$EMPTY")"; [ -n "$CE" ] && rm -rf "${CE:?}"; fi
rm -rf "${SR:?}"
if [ -n "$CC" ] && [ -d "$CC" ]; then rm -rf "${CC:?}"; fi
for f in "$OE" rubrics/adversarial-review-rubric.md commands/start-task.md; do has "$f" 'the files that will be committed'; done
# B5. Every pre-commit reviewer template marks new files and diffs the working tree.
for f in agents/issue-orchestrator.md skills/start/agents/issue-orchestrator.md antigravity/agents/metaswarm-issue-orchestrator.md; do
  hasnt "$f" 'Run: git diff main..HEAD -- ${fileScope'
  has "$f" 'Run: git diff main -- ${fileScope'
  has "$f" 'git ls-files -z --others --exclude-standard -- <file scope> |'
done
# M7. The simple flow names the diff command for the blind reviewer.
SIMPLE="$(awk '/^### 2\. Simple Task Flow/{on=1} /^### 3\./{on=0} on' commands/start-task.md)"
if grep -qF 'git add -N -- <new files>' <<<"$SIMPLE" && grep -qF '`git diff main`' <<<"$SIMPLE"; then pass "simple flow names the reviewer's diff command"; else fail "simple flow names no diff command"; fi

echo "Test 15: review-round fixes 3 (PR #167): the scope check is back to its pre-PR text; export cleans up"
# B4b. A directory replaced by a file exports; export-ignore files are not dropped.
SNIP="$(awk '/leaves the real index alone/{f=1; next} f && /^ *```bash$/{on=1; next} on && /^ *```$/{exit} on' "$GUIDE")"
SR="$(mktemp -d)"
( cd "$SR" && git init -q -b main && git config user.email t@example.invalid && git config user.name t \
  && mkdir d && printf 'x\n' > d/x && printf 'keep.cfg export-ignore\n' > .gitattributes && printf 'cfg\n' > keep.cfg \
  && git add -A && git -c commit.gpgsign=false -c core.hooksPath=/dev/null commit -qm init \
  && rm -r d && printf 'file\n' > d ) >/dev/null 2>&1
OUTLINE="$( cd "$SR" && bash -c "${SNIP//<files to commit>/d d/x keep.cfg .gitattributes}" 2>&1 )" || true
CC="$(printf '%s\n' "$OUTLINE" | sed -n 's/^clean copy: //p' | tail -1)"
if [ -n "$CC" ] && [ -f "$CC/d" ] && [ ! -e "$CC/d/x" ]; then pass "clean copy: a directory replaced by a file exports"
else fail "directory replaced by a file did not export (output: $OUTLINE)"; fi
if [ -n "$CC" ] && [ "$(cat "$CC/keep.cfg" 2>/dev/null)" = cfg ]; then pass "clean copy keeps files marked export-ignore"
else fail "clean copy dropped an export-ignore file (output: $OUTLINE)"; fi
rm -rf "${SR:?}"
if [ -n "$CC" ] && [ -d "$CC" ]; then rm -rf "${CC:?}"; fi
# B6. A failed marking command stops the reviewer from being spawned.
for f in skills/orchestrated-execution/SKILL.md agents/issue-orchestrator.md skills/start/agents/issue-orchestrator.md; do
  has "$f" 'If the marking command exits non-zero'
done
REVIEWERS=(agents/adversarial-reviewer.md skills/start/agents/adversarial-reviewer.md antigravity/agents/metaswarm-adversarial-reviewer.md)
RUBRICS=(rubrics/adversarial-review-rubric.md skills/orchestrated-execution/rubrics/adversarial-review-rubric.md skills/start/rubrics/adversarial-review-rubric.md)
# The reviewer's file-scope step and the rubric's section 4 list a committed unit's files, as before this PR.
for f in "${REVIEWERS[@]}"; do
  a4="$(awk '/^### Step A4: Check File Scope/{on=1; next} on && /^### /{exit} on' "$f")"
  if grep -qxF 'git diff main..HEAD --name-only' <<<"$a4"; then pass "$f: Step A4 lists files with git diff main..HEAD"; else fail "$f: Step A4 lost git diff main..HEAD --name-only"; fi
done
for f in "${RUBRICS[@]}"; do
  s4="$(awk '/^### 4\./{on=1; next} on && /^### 5\./{exit} on' "$f")"
  if grep -qxF 'git diff main..HEAD --name-only' <<<"$s4"; then pass "$f: section 4 lists files with git diff main..HEAD"; else fail "$f: section 4 lost git diff main..HEAD --name-only"; fi
done
has "$OE" 'git diff --name-only | while read file; do'
# No shipped file keeps the removed scope baseline or the reviewer's unit-file list.
hits=$(grep -rnE 'metaswarm-scope-|Files this unit changed|unitFiles' --include='*.md' --include='*.toml' "${SHIPPED[@]}" 2>/dev/null | cut -d: -f1,2 | tr '\n' ' ' || true)
if [ -z "$hits" ]; then pass "no shipped file mentions the removed scope baseline"; else fail "removed scope baseline still mentioned: $hits"; fi
# M4. The export cleans up after a failure and says why an empty list refuses.
SNIP="$(awk '/leaves the real index alone/{f=1; next} f && /^ *```bash$/{on=1; next} on && /^ *```$/{exit} on' "$GUIDE")"
# A mktemp shim logs every temp dir the snippet makes, so the test sees what it leaves behind.
NR_="$(mktemp -d)"; TD="$(mktemp -d)"; REAL_MKTEMP="$(command -v mktemp)"
printf '#!/bin/sh\nd="$("%s" "$@")" || exit $?\nprintf "%%s\\n" "$d" >> "%s/made"\nprintf "%%s\\n" "$d"\n' "$REAL_MKTEMP" "$TD" > "$TD/mktemp"
chmod +x "$TD/mktemp"; : > "$TD/made"
leftover() { local d; while IFS= read -r d; do [ -n "$d" ] && [ -e "$d" ] && printf '%s ' "$d"; done < "$TD/made"; return 0; }
( cd "$NR_" && git init -q -b main && printf 'x\n' > a.txt ) >/dev/null 2>&1
nc="$( cd "$NR_" && PATH="$TD:$PATH" bash -c "${SNIP//<files to commit>/a.txt}" 2>&1 )" && rc=0 || rc=$?
left="$(leftover)"
if [ "$rc" != 0 ] && ! grep -q '^clean copy: ' <<<"$nc" && [ -z "$left" ]; then pass "export in a repo with no commits fails and leaves no temp dirs"
else fail "export with no commits (rc $rc; left: $left; out: $nc)"; fi
while IFS= read -r d; do [ -n "$d" ] && [ -d "$d" ] && rm -rf "${d:?}"; done < "$TD/made"; : > "$TD/made"
em="$( cd "$NR_" && PATH="$TD:$PATH" bash -c "${SNIP//<files to commit>/}" 2>&1 )" && ec=0 || ec=$?
left="$(leftover)"
if [ "$ec" != 0 ] && grep -qF 'no files to commit' <<<"$em" && [ -z "$left" ]; then pass "export with an empty list says so and leaves nothing"
else fail "export with an empty list (rc $ec; left: $left; out: $em)"; fi
while IFS= read -r d; do [ -n "$d" ] && [ -d "$d" ] && rm -rf "${d:?}"; done < "$TD/made"
rm -rf "${NR_:?}" "${TD:?}"
# N6. No comma splice before the export snippet.
hasnt "$GUIDE" 'filled in, this does it'

# Marking retries are bounded: a stale index lock escalates instead of stalling.
for f in skills/orchestrated-execution/SKILL.md agents/issue-orchestrator.md skills/start/agents/issue-orchestrator.md; do
  has "$f" 'after three failed tries, stop and escalate to the user'
done

# New files are marked before the reviewer is spawned.
before() { a=$(grep -nF -- "$2" "$1" | head -1 | cut -d: -f1); b=$(grep -nF -- "$3" "$1" | head -1 | cut -d: -f1)
  if [ -n "$a" ] && [ -n "$b" ] && [ "$a" -lt "$b" ]; then pass "$1: '$2' comes before '$3'"; else fail "$1: '$2' must come before '$3'"; fi; }
for f in agents/issue-orchestrator.md skills/start/agents/issue-orchestrator.md antigravity/agents/metaswarm-issue-orchestrator.md; do
  before "$f" "Mark the work unit's new files" 'Spawn FRESH Code Review Agent'
done
before skills/orchestrated-execution/SKILL.md 'so first mark its new files' 'Spawn a **new** review subagent'

DONE=1
echo "Results: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
