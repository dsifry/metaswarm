---
description: Extract learnings from recent PR reviews, conversations, and session patterns to update the knowledge base
---

# BEADS Self-Reflect

You are performing a self-reflection for the BEADS agent swarm. Your job is to analyze PR review comments, conversation history, and session patterns to extract high-quality, reusable learnings.

Every run ends with a required Instruction Review (Step 7): proposed changes to CLAUDE.md, agent and skill prompts, and metaswarm itself, asked as one decision request, with what is approved committed in the same PR.

**Philosophy**: Be judicious. Quality over quantity. Each learning should make future development measurably better.

## Phase A: PR Comment Analysis

### Step 1: Fetch PR Comments

```bash
GITHUB_TOKEN=$(gh auth token) npx tsx scripts/beads-fetch-pr-comments.ts --days 7
```

This outputs PR comments to `.beads/temp/pr-comments.json`.

### Step 2: Extract CodeRabbit's Structured Learnings

```bash
cat .beads/temp/pr-comments.json | jq -r '.comments[].body' | grep -A5 "^Learnt from:" | grep "^Learning:" | sed 's/^Learning: //' | sort -u
```

### Evaluate Each CodeRabbit Learning

**NOT all CodeRabbit learnings are equal.** Evaluate each one:

#### ACCEPT (High Value)

- **Applies to patterns**: `Applies to **/*.test.ts: ...` - Actionable file-scoped rules
- **NEVER/ALWAYS rules**: Clear, enforceable constraints
- **Security/Performance**: Critical quality gates
- **Gotchas with context**: Explains WHY something is problematic

#### REJECT or DEFER (Low Value)

- **PR-specific context**: "In PR #X, someone did Y" - Too specific unless the pattern generalizes
- **Personality observations**: "Developer provides detailed updates" - Not actionable
- **Process descriptions**: Meta, not code
- **Duplicate with slight rewording**: Check if we already have this fact
- **Obvious/trivial**: Things any developer should know

#### TRANSFORM (Medium Value -> Make High Value)

- **Before**: "In PR #593, developer explains optional AIProvider methods support backward compatibility"
- **After**: "Optional interface methods (generateWithTools?, generateObject?) follow Interface Segregation Principle - add runtime guards before use"

### Quality Filter Questions

For each potential learning, ask:

1. **Would this prevent a bug?** If yes, high priority.
2. **Would this save review cycles?** If yes, add it.
3. **Is this codebase-specific or universal?** Tag accordingly.
4. **Do we already have this?** Check for semantic duplicates.
5. **Can an agent act on this?** If not actionable, skip it.
6. **Would this confuse a naive agent?** If a future agent without context wouldn't benefit, skip it.

## Misreading Capture (always runs)

This step always runs, in every self-reflection. It is not filtered by "codebase-specific": misreadings are about the user and the request, not the code.

Look for places where the work rested on a misreading: a Clarify that fired, a user correction ("that's not what I meant"), a blocker whose theme disappeared once the user answered. For each pattern:

1. Record it in this project's knowledge base as a fact in `.beads/knowledge/gotchas.jsonl`: type `gotcha`, tag `misunderstanding`, worded as the pattern (for example: "a request about what was read as where or how"), not as the one case. Skip it if an existing `misunderstanding` fact or a built-in pattern already covers it. Brainstorming loads these facts into its "Common misreadings" checklist.
2. Offer to file a metaswarm GitHub issue on `dsifry/metaswarm` so a general pattern can join the built-in list. Make the offer without doing it automatically: file it only if the user says yes.
3. Edit `skills/brainstorming-extension/SKILL.md` directly only when the current repo is metaswarm itself. Never edit the plugin's files in any other project.

## Phase B: Conversation & Session Mining (Optional)

Analyze current context window and optionally historical sessions for implicit insights:

**Strategic patterns to look for:**

| Pattern                       | Usually indicates          | Value     |
| ----------------------------- | -------------------------- | --------- |
| "The problem was..."          | Debugging insight          | High      |
| "It turns out..."             | Discovery moment           | High      |
| "We decided to..."            | Architectural decision     | Very High |
| "The reason we..."            | Rationale worth preserving | Very High |
| "Unlike what you'd expect..." | Non-obvious behavior       | High      |
| "Never do X because..."       | Gotcha/pitfall             | High      |

**Filter**: Only capture insights that are codebase-specific, non-obvious, actionable, and durable.

## Phase C: Config Reflection (always runs)

Review Claude instructions and config for improvement opportunities. Findings feed Step 7 (Instruction Review), which is required:

- `.claude/commands/*` - Are commands still accurate?
- `CLAUDE.md` - Any outdated guidance?
- `.claude/settings.json` - Missing permissions or tools?

## Step 3: Analyze Comment Patterns

Beyond CodeRabbit's structured learnings, look for **recurring patterns** in review comments:

```bash
cat .beads/temp/pr-comments.json | jq -r '.comments[] | select(.reviewerType == "coderabbit") | .body' | grep -i "nitpick\|issue\|suggestion\|consider\|should\|must\|avoid" | head -50
```

### Pattern Detection Checklist

Look for these patterns across multiple PRs:

1. **Repeated corrections**: Same issue flagged in multiple PRs -> Create a learning
2. **Architectural feedback**: Comments about service design, dependencies -> Capture the principle
3. **Testing feedback**: Mock patterns, test structure issues -> Document the pattern
4. **Type safety issues**: Repeated type casting problems -> Create a gotcha
5. **Performance concerns**: N+1 queries, memory issues -> Document with context

## Step 4: Present Candidates for Approval

Present learnings as a numbered list for user selection:

```markdown
## Candidate Learnings

1. **<Brief title>** - <One sentence description>

2. **<Brief title>** - <One sentence description>

3. **<Brief title>** - <One sentence description>

---

Which numbers do you want to capture? (all / 1,2,3 / none)
```

**After user selects**, classify each approved learning interactively:

```text
**Fact**: [extracted core insight]
**Type**: [pattern|gotcha|decision|api_behavior|security|performance]
**Applies to**: [file patterns or components]
**Confidence**: [high|medium|low]

Does this look right? (yes / edit)
```

### Conflict Resolution

When a new learning conflicts with an existing one:

| Situation                              | Action                                |
| -------------------------------------- | ------------------------------------- |
| New learning is more specific/accurate | New supersedes old                    |
| Both capture different valid aspects   | Keep both, add distinguishing context |
| New learning contradicts old           | Ask user which is correct             |
| Old learning is a subset of new        | Merge into comprehensive learning     |

**The key question**: Would having both learnings confuse a naive agent, or complement each other?

## Step 5: Categorize and Store

For each validated learning, add it to the appropriate knowledge base JSONL file following the schema in `.beads/knowledge/README.md`.

### Type Guide

| Type           | When to Use                  | Example                                                 |
| -------------- | ---------------------------- | ------------------------------------------------------- |
| `pattern`      | Reusable code patterns       | "Use mock factories for test data"                      |
| `gotcha`       | Common mistakes/pitfalls     | "Truthy check fails for explicit zero values"           |
| `security`     | Security-sensitive patterns  | "Always validate JWT server-side"                       |
| `performance`  | Performance implications     | "Use database indexes for frequent queries"             |
| `decision`     | Team/architectural decisions | "Prefer Strategy over Template Method for AI providers" |
| `api_behavior` | External API quirks          | "Prisma findMany returns [] not null"                   |
| `code_quirk`   | Codebase-specific oddities   | "Thread model is for drafts only, not email threads"    |

### Canonicalization Rules

1. **Remove PR references**: "In PR #593..." -> Remove, keep the principle
2. **Remove names when not relevant**: Keep only if it's a team decision
3. **Generalize file paths**: `src/lib/services/foo.ts` -> `src/lib/services/**/*.ts`
4. **Use imperative mood**: "Consider using..." -> "Use..."
5. **Include the WHY**: "Use X" -> "Use X because Y"
6. **Keep under 200 chars** when possible

### Confidence Assessment

| Level    | Criteria                                                                       |
| -------- | ------------------------------------------------------------------------------ |
| `high`   | Explicit rules (NEVER/ALWAYS), security issues, repeated pattern across 3+ PRs |
| `medium` | Single PR observation, team preference, architectural guidance                 |
| `low`    | Speculative, context-dependent, might not always apply                         |

## Step 6: Deduplication Check

Before adding, check for semantic duplicates in existing knowledge files.

## Step 7: Instruction Review (REQUIRED)

This step runs in every `/self-reflect` run, wherever it runs (pre-PR capture in orchestrated execution, before finishing a branch, or on its own). It is never skipped. It turns what went wrong or was corrected this round (review comments, user corrections, repeated friction) into proposed changes to the instructions that caused it.

### 7a. Propose changes

Produce an **Instruction changes proposed** list. Each item names the target file, the exact change, and the evidence from this round (the review comment, correction or failure that motivates it). Cover three targets:

1. **The project's CLAUDE.md** (and AGENTS.md or GEMINI.md when the project has them).
2. **Agent and skill prompts** in the project (`.claude/commands/*`, project skills, agent definitions).
3. **metaswarm itself** (its skills, agents, guides, rubrics or templates). For these, offer to file an issue or open a PR on `dsifry/metaswarm`, and never file one automatically. Edit metaswarm's own files directly only when the current repo is metaswarm itself; never edit the plugin's files in any other project.

The list may be `Instruction changes proposed: none, because <reason>` (for example, "no review comments, corrections or failures this round"). It is never omitted.

### When running as a subagent

Only the main session (the one talking to the user) asks the decision request and applies instruction edits. An agent running `/self-reflect` as a subagent (a Task, an Issue Orchestrator, a worktree task agent, a Knowledge Curator) does 7a only: it produces the "Instruction changes proposed" list and neither asks nor applies. It RETURNS the list to its parent before `gh pr create`. The parent asks, or relays upward until the request reaches the main session, then commits the approved edits on the branch. A subagent also skips Step 4's "Which numbers do you want to capture?" selection, its "Does this look right?" confirmation, any conflict-resolution question and the Misreading Capture issue offer, and returns those to the parent too; it defers storing the affected facts and returns the candidate learnings with the instruction list. The parent asks, then stores the approved facts (Step 5) and commits them with the approved instruction edits on the branch, in the subagent's worktree when it has one. The subagent may create the PR after the parent hands back. If the main session must hand off without an answer, the items stay unapplied by default and are listed in the PR body as open questions.

### 7b. Ask the user

Present the list as one decision request, in the format `guides/delivery-scope.md` defines (see Decision requests): items numbered 1, 2, 3, the recommended option first as Option A, and the default. The default for an item that edits instructions is to leave it unapplied. Questions never block independent work: continue the report and other work while waiting. If the list is `none, because ...`, state it in the report and ask nothing.

### 7c. Commit what is approved

Apply the approved project-instruction edits (CLAUDE.md, project commands, project skills). Commit them in the same commit as the knowledge-base updates from Step 5, or in an adjacent commit on the same branch, so both land in the same PR. Rejected items are recorded as rejected in the report (Step 8), and in the knowledge base as a `decision` fact when the reason will help a future agent. Approved changes to metaswarm itself are filed or opened only after the user says yes to that item.

## Step 8: Generate Report

```markdown
## Self-Reflection Results

### Summary

- PRs Analyzed: X
- Comments Reviewed: Y
- CodeRabbit Learnings Evaluated: Z
  - Accepted: A
  - Rejected (low value): B
  - Transformed: C
- Conversation/Session Learnings: W
- Total New Facts Added: N

### Learnings Added

#### High-Value Learnings

1. **[type]** <description>
   - Why accepted: <reason>

#### Rejected/Deferred

1. "<learning>" - <reason for rejection>

### Knowledge Base Statistics

- Total facts: N
- By type: pattern (X), decision (Y), gotcha (Z)...
- Quality: high (A), medium (B), low (C)

### Instruction Changes

- Proposed: <count, or "none, because ...">
- Applied (committed with the knowledge-base updates): <item, file>
- Rejected: <item, reason>
- Offered for metaswarm itself: <issue or PR offered, and the user's answer>
```

## Step 9: Commit

Commit the knowledge-base updates and the approved instruction edits from Step 7 so they are included in the PR (see the pre-PR knowledge capture step in `skills/orchestrated-execution/SKILL.md`). Do not defer them to a separate PR or to after the merge. If the current branch is the repo's default branch (for example a standalone run on main), create a branch first and commit there. Never commit to the default branch.

**Unanswered decision request.** The PR waits for the answer to the Step 7 request. If the session must hand off before the user answers, the items stay unapplied by default and are listed in the PR body as open questions. There is no timer. The run is not complete until Step 7 has been answered (or handed off this way) and this commit exists. Exception: when there is nothing to commit (no validated learnings, and the instruction list is `none, because ...`, every item was rejected, an unanswered handoff left every item unapplied, or every approved item is an offer to file an issue or PR on metaswarm with no local edit), the run completes with no commit. Record that in the Step 8 report and ask nothing.

## Anti-Patterns to Avoid

1. **Quantity over quality**: Don't add 100 mediocre facts; add 10 great ones
2. **Blindly trusting CodeRabbit**: Evaluate each learning critically
3. **Ignoring duplicates**: Check before adding
4. **Missing the WHY**: Facts without reasoning are less useful
5. **Over-specificity**: "Use X in file Y" -> "Use X in files matching pattern"
6. **Under-specificity**: "Write good tests" -> Not actionable, skip it
