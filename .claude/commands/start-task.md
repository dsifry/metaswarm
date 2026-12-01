---
description: Begin tracked work on a task with complexity assessment
---

# Start Task

Determine task complexity and use appropriate workflow for efficient development.

## Usage

```text
/start-task <task-description>
```

## Steps

### 0. Pre-Task Checklist

Before starting any new task:

**Context Recovery Check**:

- [ ] Check for a non-closed file in `.beads/context/review-history/` (even when there is no active plan): it means an interrupted review gate. If its `status` is `clarify-pending`, re-ask the pending questions instead of iterating; if the helper's result for its last round is an escalation, re-send the escalation report and wait for the user's choice; otherwise resume it at its next round
- [ ] Check if `.beads/plans/active-plan.md` exists with `status: in-progress`
- [ ] If YES: An interrupted execution exists. Ask the user as a decision request (lettered options with pros and cons, the recommended one marked with why; see Decision requests in `guides/delivery-scope.md`): "There's an active plan from a previous session. Resume it or start fresh?" Starting fresh abandons the old plan, so say so in its Cons
  - Resume → if bd is installed, `bd prime` (bd context); then read `.beads/plans/active-plan.md` and `.beads/context/*.md`; then `/prime` for knowledge; then pick up where execution stopped
  - Start fresh → mark the old plan as `status: abandoned` and proceed normally

**Knowledge Priming (CRITICAL)**:

- [ ] Run `/prime` (metaswarm knowledge priming) for planning work on "<task-keywords>"
- [ ] Review MUST FOLLOW rules and GOTCHAS before proceeding
- [ ] Note any relevant patterns or decisions that constrain the approach

**PR Check**:

- [ ] Check if there are active PRs with pending comments
- [ ] Ask as a decision request (options with pros and cons and a recommendation; see Decision requests in `guides/delivery-scope.md`): "Before we start the new task, should we check if there are any PR comments to address?"
- [ ] If yes, run: `gh pr list --author @me --state open`
- [ ] Check each PR for new CodeRabbit comments

### 0.5. External Tools Check (informational only — never blocks the task)

Check if external AI tools (Codex, Gemini) are available for cost savings and cross-model review:

- Run the health check scripts to detect installed tools:
  ```bash
  command -v codex >/dev/null 2>&1 && echo "codex: available" || echo "codex: not found"
  command -v gemini >/dev/null 2>&1 && echo "gemini: available" || echo "gemini: not found"
  ```
- **If tools are detected but `.metaswarm/external-tools.yaml` does not exist**: Suggest the user enable them:
  > "External tools (Codex/Gemini) are installed but not configured. Run `mkdir -p .metaswarm && cp templates/external-tools.yaml .metaswarm/` to enable cost-saving delegation."
- **If no tools are detected**: Briefly mention they can be installed:
  > "Optional: Install Codex and Gemini CLIs for cost savings and cross-model review — see `templates/external-tools-setup.md`."
- **If tools are configured and working**: No message needed — proceed silently.

This check is informational only. Always proceed to the task regardless of the result.

### 1. Task Assessment

**Use extended thinking** to analyze the task complexity before asking the user.

Consider:

- Number of files likely to be modified
- Whether database changes are needed
- Impact on existing functionality
- Testing requirements
- Integration points

Then ask the user to confirm your assessment:

> **Proposed complexity**: [Simple / Complex] - Does this match your expectation?

This, and every other ask below, uses the decision-request format: lettered options (A, B, C) under numbered questions (reply `1 A 2 C`), each with its pros and cons, the recommended option marked, and why it is recommended (see Decision requests in the metaswarm plugin's `guides/delivery-scope.md`). For this one, a line each is enough.

**Simple Task (streamlined flow):**

- Bug fixes
- Small UI tweaks
- Minor text/copy changes
- Simple configuration updates
- Adding basic validation
- Fixing linting/test issues

**Complex Task (full checklist + BEADS epic):**

- New features with database changes
- New API endpoints
- Complex UI components
- Background job modifications
- Onboarding flow changes
- Multi-file refactoring
- Performance optimizations

### 1.5. Problem Definition Phase

Before implementation, ensure the problem is well-defined:

**If a GitHub Issue exists:**

```bash
# Read the issue
gh issue view <number> --json title,body,labels,comments

# Extract and verify:
# - Clear scope (what's in, what's out)
# - Definition of Done items (verifiable acceptance criteria)
# - File scope (which files will be affected)
# - Human checkpoints (where should we pause for review?)
```

If the issue lacks DoD items or clear scope, ask the user to clarify before proceeding.

**If no GitHub Issue exists:**

- For **simple tasks**: No issue needed. Proceed directly.
- For **complex tasks**: An issue is ALWAYS needed. Ask the user:
  > "This is a complex task. Should I create a GitHub Issue to track it?" (lettered options with pros and cons, your recommendation and why: Decision requests)

**If the problem is unclear:**

- Route to `superpowers:brainstorming` first to refine the idea into a design, and load `metaswarm:brainstorming-extension` at the start of brainstorming (not only after the commit) for its assumption ledger and Common misreadings checklist, which apply to every brainstorming session regardless of size
- **Design Review Gate (project-sized designs only)**: When brainstorming writes and commits a project-sized design doc (see the metaswarm plugin's `guides/workflow-enforcement.md`), you MUST:
  1. STOP — do NOT proceed directly to `writing-plans` or implementation
  2. Run the Design Review Gate (`/review-design` or invoke the `design-review-gate` skill)
  3. Wait for all 6 review agents (PM, Architect, Designer, Security, UX Reviewer, CTO) to APPROVE
  4. Only after ALL APPROVED, proceed to planning
- For a project-sized design doc, the gate is required even if the brainstorming skill instructs you to invoke `writing-plans` next. Quick tasks, chat-only designs and short design docs for small changes skip it. The design review gate catches issues before expensive implementation begins.
- After design review approval, create a GitHub Issue from the refined design
- The issue should contain: scope, DoD items, file scope, human checkpoints

**Problem Definition outputs:**

- [ ] Clear scope (what's in, what's out)
- [ ] DoD items (enumerated, independently verifiable)
- [ ] File scope (which files will be affected)
- [ ] Human checkpoints (where to pause for review)

### 2. Simple Task Flow

If user confirms it's a simple task:

#### Essential Steps

- [ ] Read relevant docs if unfamiliar with area
- [ ] Check existing patterns for similar functionality
- [ ] Make the change following existing patterns
- [ ] Write/update tests if logic changes
- [ ] Run tests, lint, and build
- [ ] Run `/self-reflect` before the PR: its instruction review (Step 7) is required and never skipped. Commit the knowledge-base updates and the approved instruction edits on this branch
- [ ] Create simple PR with clear description

### 3. Complex Task Flow

If it's a complex task:

- Create a BEADS epic: `bd create --title "<task>" --type epic --priority 2`
- Use the full task completion checklist
- Consider breaking into smaller tasks as BEADS sub-issues
- Use extended thinking for planning
- Create detailed implementation plan

#### Orchestrated Execution (for tasks with DoD items)

When the task has a spec with Definition of Done items, use the orchestrated execution pattern:

1. **Create implementation plan** — decompose into work units with DoD items, file scopes, dependencies
2. **Plan Review Gate (BLOCKING)** — submit plan to adversarial review (3 reviewers: Feasibility, Completeness, Scope & Alignment must all PASS). This gate is MANDATORY — do NOT present the plan to the user or begin implementation until all 3 reviewers PASS. See `skills/plan-review-gate/SKILL.md`
3. **Execute** the 4-phase loop per work unit: IMPLEMENT → VALIDATE → ADVERSARIAL REVIEW → COMMIT
4. **Final review** after all work units: cross-unit integration check
5. **Self-reflect**: Run `/self-reflect` to extract learnings. Its instruction review is required and never skipped (proposed changes to CLAUDE.md, agent and skill prompts, and metaswarm itself, asked as one decision request). Then commit knowledge base updates and approved instruction edits
6. **Create PR** — knowledge base changes are included in the PR

See the `orchestrated-execution` skill for the full pattern. Key principles:
- **Trust nothing, verify everything**: Run quality gates independently, never trust subagent self-reports
- **Adversarial review**: Fresh reviewer checks each DoD item with file:line evidence
- **Human checkpoints**: Pause at planned review points before continuing
- **Recovery**: VALIDATE failures get up to 3 attempts per work unit, then escalate with failure history. Review rounds follow severity-gated iteration (cap 10 rounds; see the metaswarm plugin's `guides/delivery-scope.md`)
- **No shortcuts**: NEVER use `--no-verify` on commits, NEVER skip coverage gates, NEVER self-certify

#### Multi-Agent Orchestration (for large features)

For complex tasks requiring multiple phases, consider spawning sub-agents:

**Model selection:** don't pass `model:` per spawn. Spawn the phase's role type (see the Role type resolution rule and roster in the metaswarm plugin's `guides/agent-coordination.md`): reviewers default to Opus, coders and the codebase researcher to Sonnet, deep research to Fable with a second arm on Opus, the citation checker to Haiku (see `guides/research-selection.md`). Per-project overrides live in `.metaswarm/models.yaml`.

**Pattern**: Spawn parallel sub-agents for independent work (e.g., code review + security audit), sequential agents for dependent phases (research -> planning -> implementation).

### 4. Task Escalation

If a "simple task" becomes complex during implementation:

- Stop and reassess
- Create a BEADS epic: `bd create --title "<task>" --type epic --priority 2`
- Switch to full checklist workflow
- Inform user of complexity change
- Consider breaking into multiple PRs
