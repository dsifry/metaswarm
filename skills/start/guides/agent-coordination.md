# Agent Coordination Guide

This guide defines two coordination modes for the BEADS multi-agent swarm. Both modes produce identical work products; only the dispatch mechanism changes.

---

## 1. Mode Detection

At the start of any orchestration workflow, check your available tools:

- **If `TeamCreate` and `SendMessage` are available** --> Use Team Mode
- **Otherwise** --> Use Task Mode (follow existing workflow exactly as documented)

This is a single check at workflow start. There is no runtime switching between modes. Task Mode incurs zero overhead -- it is the existing workflow unchanged.

```text
Workflow starts
      |
      v
  TeamCreate and SendMessage available?
      |
   +--+--+
   | YES |  --> Team Mode (persistent teammates, direct messaging)
   +--+--+
      |
   +--+--+
   | NO  |  --> Task Mode (existing workflow, zero changes)
   +-----+

In EITHER mode:
  - Adversarial reviewers = ALWAYS fresh Task()
  - BEADS = source of truth
  - Quality gates = blocking
  - Human checkpoints = mandatory
```

**Key principle**: The work itself (what agents do) is identical in both modes. Only HOW agents are spawned and communicate changes. Every skill file documents both modes; Team Mode is preferred when available, Task Mode is the zero-cost fallback.

---

## 2. Team Naming Convention

Teams are scoped to the orchestration level that creates them:

| Level                          | Team Name Pattern          | Example                   |
| ------------------------------ | -------------------------- | ------------------------- |
| Initiative (Swarm Coordinator) | `swarm-{initiative-id}`    | `swarm-auth-overhaul`     |
| Issue (Issue Orchestrator)     | `issue-{issue-number}`     | `issue-123`               |
| Design Review                  | `review-{design-doc-name}` | `review-user-auth-design` |

Teams are ephemeral -- created at workflow start, deleted after completion. BEADS remains the durable record.

---

## 3. Task Mode (Default)

Task Mode is the baseline coordination mechanism. It uses fire-and-forget `Task()` subagents. This mode is always available and requires no special tooling.

### How It Works

1. **Orchestrator spawns subagent** via `Task()` with full context in the prompt
2. **Subagent executes** independently -- no cross-agent communication
3. **Subagent returns result** to the orchestrator upon completion
4. **Orchestrator proceeds** to the next step in the workflow

### Characteristics

- Each subagent gets the complete context it needs in its spawn prompt
- No persistent state between subagent invocations (each one starts from its prompt; for coders this is intended, see below)
- Sequential handoffs go through the orchestrator (the research report goes through the citation check and the context check, and the corrected findings are fed into the architect prompt)
- Parallel work uses parallel `Task()` calls (e.g., design review panel)
- This is the current behavior documented in all agent and skill files

### When Task Mode Is Sufficient

Task Mode works well for most workflows. The overhead of cold starts only becomes significant when:
- Design reviews require multiple iteration cycles (6 reviewers x 3 iterations = 18 cold starts)
- A PR shepherd needs to persist through a long CI/review lifecycle

---

## 4. Team Mode (Enhanced)

Team Mode uses persistent teammates with context retention and direct inter-agent messaging. It is preferred when `TeamCreate` and `SendMessage` tools are available.

### How It Works

1. **Orchestrator creates a team** via `TeamCreate("{team-name}")`
2. **Specialists join as named teammates** (e.g., `researcher` as `roleType("codebase-researcher")`, `architect` as `roleType("planner")`, `coder` as `roleType("coder")`, `shepherd` as `roleType("pr-shepherd-agent")`)
3. **Teammates communicate directly** via `SendMessage` -- no orchestrator bottleneck for handoffs. Research reports are the exception: they go to the orchestrator, which runs the citation check and the context check and passes on the corrected findings (see [Research Selection](./research-selection.md))
4. **Orchestrators, shepherds and reviewers-in-a-team retain context** across multiple work items within the same team session. Coders do not: every work unit and every review-fix round gets a fresh coder with a fix brief
5. **Orchestrator coordinates** phase gates, conflict resolution, and shutdown
6. **Graceful teardown** via `shutdown_request` to all teammates, then `TeamDelete`

### Key Benefits Over Task Mode

| Benefit                     | Description                                                                 |
| --------------------------- | --------------------------------------------------------------------------- |
| **Fresh coders, full briefs** | Each work unit and review-fix round spawns a fresh coder; the brief carries the context (see below) |
| **Direct handoffs**         | Teammates hand work to each other via `SendMessage` (research reports go through the orchestrator's checks first)           |
| **Persistent PR shepherd**  | Stays alive through entire PR lifecycle without `run_in_background`         |
| **Efficient review cycles** | Design reviewers retain context across iterations (saves N cold starts)     |
| **Async coordination**      | Teammates send status updates without blocking the orchestrator             |

### Swarm Coordinator as Team Lead

The Swarm Coordinator creates an initiative-level team and spawns Issue Orchestrators (`roleType("issue-orchestrator")`) as persistent teammates:

1. `TeamCreate("swarm-{initiative-id}")`
2. Spawn orchestrators as named teammates (`orch-123`, `orch-456`)
3. Broadcast file/schema conflicts via `SendMessage(type: "broadcast")`
4. Receive async updates ("PR merged", "blocked") from orchestrators
5. Enforce phase gates ("Phase 1 complete, Phase 2 may begin")
6. Graceful shutdown: `shutdown_request` to each orchestrator, then `TeamDelete`

### Issue Orchestrator as Sub-Team Lead

The Issue Orchestrator creates an issue-level team and spawns specialist agents:

1. `TeamCreate("issue-{number}")`
2. Spawn specialists: `researcher` (`roleType("codebase-researcher")`, plus `roleType("deep-researcher")` and `roleType("deep-researcher-second")` for a user-facing feature, a new major capability or another design that matters, or `roleType("deep-researcher")` alone for a small or low-stakes design; see [Research Selection](./research-selection.md)), `architect` (`roleType("planner")`), `coder` (`roleType("coder")`), `shepherd` (`roleType("pr-shepherd-agent")`)
3. Research handoff: the researchers send their reports to the orchestrator, which runs the citation check and the context check, applies the corrections, and sends the corrected findings to `architect`
4. Coders are never persistent: each work unit and each review-fix round spawns a FRESH coder of the tier the rubric picks, with a complete fix brief that carries what context used to carry (see [Coder Selection](./coder-selection.md)). The cold start is deliberate, not a cost to avoid: resumed coders accumulate context (one reached about 950k tokens over 7 rounds), and the agent that wrote a bug is the one most anchored on it
5. Persistent shepherd: stays alive through the PR lifecycle, sends async status updates
6. Graceful shutdown: `shutdown_request` to all teammates, then `TeamDelete`

### Design Review as Review Team

The Design Review Gate creates a review-level team with all reviewers as persistent teammates:

1. `TeamCreate("review-{design-doc-name}")`
2. Spawn reviewers as named teammates (e.g., `pm`, `architect`, `designer`, `security`, `ux`, `cto`), all `roleType("design-reviewer")`
3. Collect verdicts via `SendMessage` to the orchestrator
4. On revision: message "revised design, please re-review" -- reviewers retain context from previous round
5. After approval: `shutdown_request` to all reviewers, then `TeamDelete`

This is where Team Mode provides the biggest efficiency gain: design reviews often require 2-3 iterations, and persistent reviewers avoid re-reading the entire design document each cycle.

---

## 5. BEADS + Team TaskList Bridging

BEADS and Team TaskLists serve different purposes and must be kept in sync during Team Mode.

### Separation of Concerns

| Concern         | BEADS                                  | Team TaskList                            |
| --------------- | -------------------------------------- | ---------------------------------------- |
| **Purpose**     | Canonical record of WHAT (durable)     | Dispatch of WHO/WHEN (ephemeral)         |
| **Persistence** | Survives across sessions, syncs to git | Deleted with `TeamDelete` after workflow |
| **Visibility**  | Visible to all agents, all sessions    | Visible only to team members             |
| **Updates**     | `bd create`, `bd close`, `bd update`   | `TaskCreate`, `TaskUpdate`               |

### Bridge Protocol (Team Mode Only)

1. **Create BEADS task** --> `bd create "WU-001: <title>" --type task`
2. **Create matching Team task** --> `TaskCreate({ subject: "WU-001: <title>", metadata: { beads_id: "<beads-task-id>" } })`
3. **Teammate completes Team task** --> `TaskUpdate({ taskId: "<team-task-id>", status: "completed" })` + `SendMessage` to orchestrator
4. **Orchestrator closes BEADS task** --> `bd close <beads-task-id> --reason "4-phase loop complete. PASS."`

### Rule: Orchestrator Owns BEADS Updates

The orchestrator is the ONLY agent that updates BEADS. Teammates report completion via `SendMessage` or `TaskUpdate` on the Team TaskList; the orchestrator then runs `bd close` on the corresponding BEADS task.

**Why**: This prevents race conditions and ensures a single source of truth. BEADS tracks the canonical state; Team TaskList is just a dispatch mechanism.

### Task Mode

Bridging is not needed in Task Mode. Subagents update BEADS directly as they do today -- the `Task()` return value carries the completion signal.

---

## 6. Adversarial Reviewer Isolation Rule

**Adversarial reviewers MUST be fresh `Task()` instances on EVERY review pass -- even in Team Mode.**

This is the single most important invariant in the entire coordination system. Violating it destroys the adversarial review's value.

### The Rule

- ALWAYS a fresh `Task()` instance
- NEVER a teammate
- NEVER resumed from a previous agent
- NEVER given previous review findings or prior context
- A new reviewer sees ONLY: spec, DoD items, and git diff

### Why

This prevents **anchoring bias**, where a reviewer unconsciously checks for previously-found issues rather than reviewing independently. After a FAIL --> fix --> re-validate cycle, the next reviewer MUST be a completely new `Task()` instance with zero memory of prior reviews.

### Applies In Both Modes

```text
Task Mode:  Fresh Task() on every review pass     (natural behavior)
Team Mode:  Fresh Task() on every review pass     (explicit override of team pattern)
```

**There are no exceptions to this rule.**

---

## 7. Preserved Invariants

These rules MUST NOT change in either coordination mode. They are mode-agnostic and non-negotiable.

### Critical: Adversarial Reviewer Isolation

See Section 6. ALWAYS a fresh `Task()` instance on every single review pass. Never a teammate. Never resumed. Never given context about what previous reviewers found.

### Mode-Agnostic Rules

| Invariant                       | Description                                                                    |
| ------------------------------- | ------------------------------------------------------------------------------ |
| **Orchestrator-run validation** | Validation is always run directly by the orchestrator, never delegated         |
| **BEADS lifecycle**             | Create --> in_progress --> close lifecycle is identical in both modes           |
| **4-phase execution loop**      | IMPLEMENT --> VALIDATE --> ADVERSARIAL REVIEW --> COMMIT is mode-agnostic      |
| **Knowledge priming**           | `/prime` runs before agent work; the beads plugin's `bd prime` adds only bd workflow context |
| **Human checkpoints**           | Planned pauses require explicit human approval in both modes                   |
| **Quality gates**               | Coverage, lint, typecheck, tests -- all blocking state transitions             |
| **Pipeline pattern**            | Push + PR + shepherd immediately after each agent completes, don't batch       |
| **Phase gate rule**             | Next phase starts only after ALL previous phase PRs are squash-merged          |
| **Max retry + escalation**      | VALIDATE: 3 attempts; review: severity-gated iteration, cap 10 rounds; then escalate to human with full failure history |
| **File scope verification**     | `git diff --name-only` check after every implementation                        |

### Invariant Rationale

These invariants exist because they encode hard-won lessons about multi-agent coordination failure modes:

- **Orchestrator-run validation** prevents subagents from self-certifying their own work
- **BEADS lifecycle** ensures every piece of work has a durable, auditable trail
- **4-phase loop** prevents the "implement and hope" anti-pattern
- **Knowledge priming** prevents agents from making decisions in ignorance of established patterns
- **Human checkpoints** keep humans in the loop at critical decision points
- **Quality gates as blocking** prevents "I'll fix it later" accumulation of tech debt
- **Max retry + escalation** prevents infinite loops when an agent cannot solve a problem

---

## Role type resolution

Every `Task()` spawn names a role type instead of the generic built-in agent type, so each phase gets its own default model (set in the agent's frontmatter). Skills write the type as `roleType("<role>")`, and the orchestrator resolves it with one rule:

> **Role type resolution**: use `metaswarm-<role>` if `.claude/agents/metaswarm-<role>.md` exists, otherwise `metaswarm:<role>`.

The `metaswarm-<role>` project files are generated by `/setup` and `/update` from `.metaswarm/models.yaml`. If the orchestrator misses this rule, the spawn falls back to the plugin default (`metaswarm:<role>`), which already carries the correct model. It degrades to the plugin defaults rather than breaking.

Deprecated alias: the `researcher` role type resolves as `codebase-researcher` for one release. Its agent file is a thin pointer to `codebase-researcher`, and `roles.researcher` in `.metaswarm/models.yaml` still sets the model when `roles.codebase-researcher` is not set. New spawn sites name `codebase-researcher`. An agent spawned as `researcher` starts its report with a DEPRECATED line that says what to rename.

### Roster

| Role | Phase | Default model |
|---|---|---|
| `design-reviewer` | design review gate (role in prompt: PM, Architect, Designer, Security, UX, CTO) | opus |
| `plan-reviewer` | plan review gate (role in prompt: Feasibility, Completeness, Scope & Alignment) | opus |
| `codebase-researcher` | research: code facts with file:line citations; also the context check of a research report (see [Research Selection](./research-selection.md)) | sonnet |
| `deep-researcher` | research for designs of user-facing features and new major capabilities (see [Research Selection](./research-selection.md)) | fable |
| `deep-researcher-second` | research: the second arm of dual-arm deep research, same brief on a second model (see [Research Selection](./research-selection.md)) | opus |
| `citation-checker` | citation check of a research report before its findings are used (orchestrator step) | haiku |
| `planner` | plan / decompose | opus |
| `mechanical-coder` | IMPLEMENT (small, fully specified, behaviour-preserving edits only; see [Coder Selection](./coder-selection.md)) | haiku |
| `coder` | IMPLEMENT (default tier) | sonnet |
| `supercoder` | IMPLEMENT (particularly hard work units and coder escalation; see [Coder Selection](./coder-selection.md)) | opus |
| `security-coder` | IMPLEMENT (security-critical work units; takes precedence over `supercoder`; see [Coder Selection](./coder-selection.md)) | fable |
| `debugger` | root-cause investigation (never implements; see [Coder Selection](./coder-selection.md)) | fable |
| `adversarial-reviewer` | ADVERSARIAL REVIEW (also code review and security audit) | opus |
| `pr-shepherd-agent` | PR monitoring | sonnet |
| `knowledge-curator-agent` | reflect | sonnet |
| `issue-orchestrator` | orchestration | inherit |
| `swarm-coordinator-agent` | orchestration | inherit |

Team Mode teammates use the same role types (the `TeamCreate` member type is the role type). Adversarial reviewers are always fresh `Task()` instances in both modes, using the `adversarial-reviewer` type. Coder escalation re-spawns the `supercoder` role (the one definition of the Opus coder), not a per-call `model` override on `coder`; a per-call `model` parameter still overrides the default if a caller sets one.

---

## Quick Reference: Mode Comparison

```text
+---------------------------+----------------------------+----------------------------+
|                           |       TASK MODE            |       TEAM MODE            |
+---------------------------+----------------------------+----------------------------+
| Availability              | Always                     | When TeamCreate +          |
|                           |                            | SendMessage available      |
+---------------------------+----------------------------+----------------------------+
| Agent lifecycle           | Fire-and-forget            | Persistent teammates       |
+---------------------------+----------------------------+----------------------------+
| Context retention         | None (cold start each)     | Retained across work items |
+---------------------------+----------------------------+----------------------------+
| Communication             | Via orchestrator only      | Direct SendMessage         |
+---------------------------+----------------------------+----------------------------+
| Adversarial reviewer      | Fresh Task() (natural)     | Fresh Task() (enforced)    |
+---------------------------+----------------------------+----------------------------+
| BEADS updates             | Subagent direct            | Orchestrator only          |
+---------------------------+----------------------------+----------------------------+
| Team TaskList bridging    | Not needed                 | Required (see Section 5)   |
+---------------------------+----------------------------+----------------------------+
| Overhead                  | Zero (existing behavior)   | Team setup/teardown        |
+---------------------------+----------------------------+----------------------------+
| Best for                  | Simple issues, single WU   | Multi-WU, iterative review |
+---------------------------+----------------------------+----------------------------+
```
