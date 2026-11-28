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

# 3. No user-facing doc puts /self-reflect after a merge.
for f in README.md GETTING_STARTED.md docs/index.html GEMINI.md CLAUDE.md \
  templates/CLAUDE.md templates/CLAUDE-append.md templates/GEMINI.md templates/GEMINI-append.md \
  skills/setup/templates/CLAUDE.md skills/setup/templates/CLAUDE-append.md \
  skills/setup/templates/GEMINI.md skills/setup/templates/GEMINI-append.md \
  templates/AGENTS.md templates/AGENTS-append.md skills/setup/templates/AGENTS.md skills/setup/templates/AGENTS-append.md AGENTS.md; do
  if grep -qiE 'after (a |every |each )?(merged )?PR( is)? merge|after every merged PR' "$REPO_ROOT/$f"; then
    fail "$f: no 'after a PR merge' timing for self-reflect"
  else
    pass "$f: no 'after a PR merge' timing for self-reflect"
  fi
done
need README.md "README says end of every round" 'end of every round of work'
need GETTING_STARTED.md "getting started mentions instruction review" 'instruction review'
need README.md "README: metaswarm changes are an issue or PR" 'changes to metaswarm itself are offered'

# 4. The Knowledge Curator alternative still runs the instruction review.
if sed -n '/Or spawn Knowledge Curator/,/^```$/p' "$REPO_ROOT/skills/start/SKILL.md" | grep -qiF 'instruction review'; then
  pass "skills/start/SKILL.md: Knowledge Curator alternative mentions the instruction review"
else
  fail "skills/start/SKILL.md: Knowledge Curator alternative mentions the instruction review"
fi

# 5. Step 7b points to the guide's format instead of restating a fixed A/B/C.
if grep -qF 'A. apply it, B. apply it with edits, C. reject' "$REPO_ROOT/commands/self-reflect.md"; then
  fail "commands/self-reflect.md: no fixed A/B/C restatement"
else
  pass "commands/self-reflect.md: no fixed A/B/C restatement"
fi
if grep -qF 'continue Steps 1-6' "$REPO_ROOT/commands/self-reflect.md"; then
  fail "commands/self-reflect.md: no moot 'continue Steps 1-6'"
else
  pass "commands/self-reflect.md: no moot 'continue Steps 1-6'"
fi

# 6. Agent definitions, the start skill copies and USAGE.md never put reflection after the merge.
for f in agents/*.md skills/start/agents/*.md USAGE.md; do
  if grep -qiE 'after (the )?(PR )?merge[^|]*(learning|reflect|curator|knowledge)|(learning|reflect|curator|knowledge)[^|]*after (the )?(PR )?merge|post-merge (learning|reflect|extraction)|Learnings extracted \(Knowledge Curator spawned\)' "$REPO_ROOT/$f" \
    && ! grep -qiE 'secondary|optional follow-up|post-merge use' "$REPO_ROOT/$f"; then
    fail "$f: no post-merge-only reflection phrasing"
  else
    pass "$f: no post-merge-only reflection phrasing"
  fi
done

# 7. Issue Orchestrator runs /self-reflect (with the instruction review) before gh pr create.
for F in agents/issue-orchestrator.md skills/start/agents/issue-orchestrator.md; do
  lr=$(grep -n '/self-reflect' "$REPO_ROOT/$F" | head -1 | cut -d: -f1) || true
  lp=$(grep -n '^gh pr create' "$REPO_ROOT/$F" | head -1 | cut -d: -f1) || true
  if [ -n "$lr" ] && [ -n "$lp" ] && [ "$lr" -lt "$lp" ]; then
    pass "$F: /self-reflect step comes before gh pr create"
  else
    fail "$F: /self-reflect step comes before gh pr create"
  fi
  need $F "instruction review before the PR" 'instruction review'
  need $F "approved edits committed with KB updates" 'same commit'
  need $F "success criterion is pre-PR" 'Pre-PR /self-reflect'
done

# USAGE.md lifecycle: reflection row sits before PR Creation.
lu=$(grep -n 'Pre-PR Reflection' "$REPO_ROOT/USAGE.md" | head -1 | cut -d: -f1) || true
lc=$(grep -n 'PR Creation' "$REPO_ROOT/USAGE.md" | head -1 | cut -d: -f1) || true
if [ -n "$lu" ] && [ -n "$lc" ] && [ "$lu" -lt "$lc" ]; then pass "USAGE.md: reflection before PR Creation"; else fail "USAGE.md: reflection before PR Creation"; fi

# 8. The curator returns the proposed list; the parent session asks and commits.
need skills/start/SKILL.md "curator block: parent asks" 'the parent session asks'
for F in agents/knowledge-curator-agent.md skills/start/agents/knowledge-curator-agent.md; do
  need $F "curator never applies instruction changes" 'never applies'
  need $F "curator returns the list for the parent" 'parent'
  need $F "curator works before the PR" 'before the PR'
done

# 9. Unanswered decision request reads the same everywhere; no commit to the default branch.
for F in commands/self-reflect.md skills/orchestrated-execution/SKILL.md; do
  need $F "PR waits; unanswered items listed as open questions" 'open questions'
done
need commands/self-reflect.md "never commit to the default branch" 'default branch'
need commands/self-reflect.md "a subagent neither asks nor applies" 'neither asks nor applies'
need commands/self-reflect.md "default leaves the instruction edit unapplied" 'leave it unapplied'
need commands/self-reflect.md "subagent also skips Step 4 confirmation and issue offer" 'also skips Step 4'
need skills/self-reflect/SKILL.md "wrapper names the project instruction file" 'CLAUDE.md, GEMINI.md or AGENTS.md'

# 10. Subagent rule: only the main session asks and applies; a subagent RETURNS the list to its parent before the PR.
F=commands/self-reflect.md
echo "Subagent rule: $F"
if grep -qi 'subagent' "$REPO_ROOT/$F" && grep -qi 'return' "$REPO_ROOT/$F" && grep -qi 'parent' "$REPO_ROOT/$F" \
  && grep -qF 'When running as a subagent' "$REPO_ROOT/$F"; then
  pass "$F: subagent rule (subagent + return + parent)"
else
  fail "$F: subagent rule (subagent + return + parent)"
fi

# 10b. Structural scan: any file that mentions both /self-reflect and gh pr create must say the list is
# RETURNED to the parent/orchestrator before the PR. Saying "main session" is not enough: that phrase is
# everywhere, including in files that tell a subagent to ask the user itself.
SCAN_FILES=$(find "$REPO_ROOT/agents" "$REPO_ROOT"/skills/*/agents "$REPO_ROOT/templates" "$REPO_ROOT/skills/setup/templates" \
  "$REPO_ROOT/guides" "$REPO_ROOT"/skills/*/guides "$REPO_ROOT"/skills/*/SKILL.md "$REPO_ROOT"/commands/*.md \
  -type f -name '*.md' 2>/dev/null | sort)
offenders=""
scanned=0
while IFS= read -r f; do
  [ -n "$f" ] || continue
  rel="${f#$REPO_ROOT/}"
  if grep -qF '/self-reflect' "$f" && grep -qF 'gh pr create' "$f"; then
    scanned=$((scanned + 1))
    if grep -qiE 'return[^.]{0,120}(parent|orchestrator|spawner)' "$f"; then :; else offenders="$offenders $rel"; fi
  fi
done <<<"$SCAN_FILES"
if [ "$scanned" -ge 1 ] && [ -z "$offenders" ]; then
  pass "structural scan: $scanned files with /self-reflect and gh pr create all return to the parent first"
else
  fail "structural scan: files lacking the return-to-parent rule (scanned $scanned):$offenders"
fi

# 10b2. Negative scan: no scanned file tells a subagent, task agent or orchestrator to ask the user or apply
# instruction edits itself. Lines that state the prohibition (not/never/cannot/only/do not) are the rule text.
bad=""
while IFS= read -r f; do
  [ -n "$f" ] || continue
  # Match with 40 characters of lead-in; a lead-in that negates (not/never/cannot/only/do not) is the rule text.
  hits=$(grep -ioE '.{0,40}((ask|asks|asking|put|puts|present|presents|presenting) (the user|the decision request)[^.]{0,20}(yourself|itself|directly)|(present|presents|presenting) the decision request to the user|apply(ies|ing)? (the |all )?(approved )?instruction (edits|changes)[^.]{0,20}(yourself|itself|directly)|(task agent|subagent|orchestrator) (asks|ask) the user)' "$f" \
    | grep -viE '\bnot\b|never|cannot|\bonly\b|don.t' || true)
  [ -z "$hits" ] || bad="$bad ${f#$REPO_ROOT/}"
done <<<"$SCAN_FILES"
if [ -z "$bad" ]; then
  pass "negative scan: no file tells a subagent or orchestrator to ask the user or apply instruction edits itself"
else
  fail "negative scan: files telling a subagent to ask or apply itself:$bad"
fi

# 10b4. Per-occurrence scan: every line that tells someone to create a PR must have self-reflect or the
# instruction review mentioned in the 25 lines before it (or on it). The per-file scan above misses a file that
# mentions /self-reflect once and still has other PR-creating routes.
# Allowlist: "<file>|<fixed text on the line>|<reason>". Only lines that describe a PR and do not instruct creating one.
PR_ALLOW=(
  "commands/create-issue.md|Create comprehensive PR|Related Commands list entry describing /create-pr, not an instruction"
  "agents/issue-orchestrator.md|=Create PR|ASCII flow diagram node; the pre-PR /self-reflect step is in the workflow text"
  "skills/start/agents/issue-orchestrator.md|=Create PR|copy of agents/issue-orchestrator.md"
  "agents/security-auditor-agent.md|=Create PR|ASCII flow diagram node in the audit report, not an instruction"
  "skills/start/agents/security-auditor-agent.md|=Create PR|copy of agents/security-auditor-agent.md"
  "agents/sre-agent.md|Create PR for exponential backoff|incident-report action-item example"
  "skills/start/agents/sre-agent.md|Create PR for exponential backoff|copy of agents/sre-agent.md"
  "skills/pr-shepherd/SKILL.md|Agent just created a PR|pr-shepherd trigger: the PR already exists"
  "skills/pr-shepherd/SKILL.md|After \`gh pr create\`|pr-shepherd starts after the PR exists"
  "templates/task-completion-checklist.md|Do NOT push or create a PR if coverage|prohibition on creating a PR"
  "skills/setup/templates/task-completion-checklist.md|Do NOT push or create a PR if coverage|copy of templates/task-completion-checklist.md"
)
pr_allowed() { local e; for e in "${PR_ALLOW[@]}"; do
  [ "${e%%|*}" = "$1" ] && { t="${e#*|}"; t="${t%%|*}"
    # "=text" entries match a whole line (a diagram node), so a real instruction on another line is not exempt
    case "$t" in =*) l="${2#"${2%%[![:space:]]*}"}"; [ "$l" = "${t#=}" ] && return 0;;
      *) case "$2" in *"$t"*) return 0;; esac;; esac; }; done; return 1; }
if pr_allowed "agents/issue-orchestrator.md" "Create PR immediately"; then
  fail "per-occurrence scan: a real 'Create PR immediately' instruction must not be exempted by the diagram allowlist"
else
  pass "per-occurrence scan: diagram exceptions match the whole diagram line only"
fi
pr_offenders=""
pr_n=0
while IFS= read -r f; do
  [ -n "$f" ] || continue
  rel="${f#$REPO_ROOT/}"
  while IFS= read -r hit; do
    [ -n "$hit" ] || continue
    ln="${hit%%:*}"; txt="${hit#*:}"
    pr_n=$((pr_n + 1))
    pr_allowed "$rel" "$txt" && continue
    start=$((ln > 25 ? ln - 25 : 1))
    if sed -n "${start},${ln}p" "$f" | grep -qiE 'self-reflect|instruction review'; then :; else
      pr_offenders="$pr_offenders
    $rel:$ln"
    fi
  done < <(grep -nE 'gh pr create|[Cc]reate( a| an| the)?( [A-Za-z]+)? PR' "$f" || true)
done <<<"$SCAN_FILES"
if [ "$pr_n" -ge 1 ] && [ -z "$pr_offenders" ]; then
  pass "per-occurrence scan: all $pr_n PR-creating lines have self-reflect or the instruction review within 25 lines before"
else
  fail "per-occurrence scan: PR-creating lines without a prior self-reflect step:$pr_offenders"
fi

# 10b3. Specific RETURN wording where subagents are spawned or briefed.
need skills/start/SKILL.md "Issue Orchestrator spawn prompt RETURNs the list before gh pr create" 'Before gh pr create, RETURN the "Instruction changes proposed" list'
for F in templates/task-completion-checklist.md skills/setup/templates/task-completion-checklist.md; do
  need $F "task agent RETURNs the list to the orchestrator before gh pr create" 'RETURN it to the orchestrator before `gh pr create`'
done

# 10f. Codex route: AGENTS templates carry the pre-PR reflection rule, and Codex has a way to run it.
for F in templates/AGENTS.md templates/AGENTS-append.md skills/setup/templates/AGENTS.md skills/setup/templates/AGENTS-append.md AGENTS.md; do
  need $F "pre-PR reflection rule names \$self-reflect" '$self-reflect'
  need $F "says the instruction review is required" 'instruction review'
  need $F "instruction review never skipped" 'never skipped'
  need $F "commits approved edits before PR creation" 'before PR creation'
done
need templates/AGENTS.md "has the Before Finishing a Development Branch section" '### Before Finishing a Development Branch'
need templates/AGENTS-append.md "Before finishing a branch rule" '**Before finishing a branch**'
need skills/self-reflect/SKILL.md "Codex wrapper skill is named self-reflect" 'name: self-reflect'
need skills/self-reflect/SKILL.md "wrapper points at the command" 'commands/self-reflect.md'
need skills/self-reflect/SKILL.md "wrapper keeps the instruction review required" 'instruction review'
need skills/self-reflect/SKILL.md "wrapper keeps the subagent rule" 'subagent'
for F in docs/README.codex.md .codex/README.md; do
  need $F "lists \$self-reflect" '$self-reflect'
done
for F in AGENTS.md templates/AGENTS.md templates/AGENTS-append.md; do
  need $F "skills table lists \$self-reflect" '| `$self-reflect` |'
done
# Every platform's instruction template carries the rule (CLAUDE, GEMINI, AGENTS).
for F in templates/CLAUDE.md templates/CLAUDE-append.md templates/GEMINI.md templates/GEMINI-append.md \
  templates/AGENTS.md templates/AGENTS-append.md; do
  need $F "pre-PR self-reflect rule present" 'self-reflect'
done

# 10c. docs/index.html pipeline has a reflect step before PR Creation.
lrf=$(grep -n 'Reflect + review instructions' "$REPO_ROOT/docs/index.html" | head -1 | cut -d: -f1) || true
lpc=$(grep -n 'PR Creation' "$REPO_ROOT/docs/index.html" | head -1 | cut -d: -f1) || true
if [ -n "$lrf" ] && [ -n "$lpc" ] && [ "$lrf" -lt "$lpc" ]; then pass "docs/index.html: reflect step before PR Creation"; else fail "docs/index.html: reflect step before PR Creation"; fi

# 10d. Knowledge READMEs do not time extraction at PR merge.
for f in knowledge/README.md skills/setup/knowledge/README.md; do
  if grep -qE 'On PR merge\**: Extract learnings' "$REPO_ROOT/$f"; then fail "$f: no 'On PR merge: Extract learnings'"; else pass "$f: no 'On PR merge: Extract learnings'"; fi
done

# 10e. Spawners handle the return.
need skills/start/SKILL.md "spawner handles the orchestrator's returned list" 'Instruction changes proposed'
need agents/swarm-coordinator-agent.md "swarm coordinator collects returns before any PR" 'before any PR'
need guides/workflow-enforcement.md "default leaves edits unapplied" 'unapplied'

echo
echo "Results: $PASS passed, $FAIL failed"
DONE=1
[ "$FAIL" -eq 0 ]
