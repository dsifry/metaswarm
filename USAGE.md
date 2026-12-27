# Usage Reference

## Agents

metaswarm provides 31 agents, each with a defined role in the software development lifecycle.

### Orchestration Agents

| Agent | File | Role |
|---|---|---|
| **Swarm Coordinator** | `agents/swarm-coordinator-agent.md` | Meta-orchestrator for parallel work across worktrees. Assigns issues to worktrees, manages port allocation, detects file-level conflicts. |
| **Issue Orchestrator** | `agents/issue-orchestrator.md` | Main coordinator per issue. Creates BEADS epic, decomposes into tasks, delegates to specialist agents, manages workflow phases. |

### Research & Planning Agents

| Agent | File | Role |
|---|---|---|
| **Codebase Researcher** | `agents/codebase-researcher.md` | Codebase and prior-art-in-repo exploration with file:line citations; also the context check (SCOPE / ACTOR / TENSE / STRENGTH) of a research report after the citation check. Read-only; Sonnet by default (a brief may ask for Haiku for a narrow lookup). |
| **Deep Researcher** | `agents/deep-researcher.md` | Design research for user-facing features and new major capabilities: Product, Design and Capability lenses, session-history search, web research, open questions with defaults (`rubrics/deep-research-rubric.md`). Read-only; Fable by default. |
| **Citation Checker** | `agents/citation-checker.md` | Mechanical check of every citation in a research report (MATCH / NEAR / WRONG / COUNT / UNREACHABLE); an orchestrator step before findings are used. Read-only; Haiku by default. |
| **Deep Researcher (second arm)** | `agents/deep-researcher-second.md` | Second arm of dual-arm deep research (the default for designs that matter): same brief and rubric as Deep Researcher, on Opus by default. Read-only. |
| **Researcher (deprecated alias)** | `agents/researcher.md` | Deprecated alias for Codebase Researcher, kept for one release. |
| **Planner** | `agents/planner.md` | Plan and decompose into work units. Opus by default; can write plan files. |
| **Design Reviewer** | `agents/design-reviewer.md` | Design review gate reviewer; role (PM, Architect, Designer, Security, UX Reviewer, CTO) passed in the prompt. Opus, read-only. |
| **Plan Reviewer** | `agents/plan-reviewer.md` | Plan review gate reviewer (Feasibility, Completeness, Scope & Alignment). Opus, read-only. |
| **Architect** | `agents/architect-agent.md` | Implementation planning, service structure design, pattern selection. |
| **Product Manager** | `agents/product-manager-agent.md` | Use case validation, user benefit review, scope verification. |
| **Designer** | `agents/designer-agent.md` | UX/API design review, developer experience, consistency. |
| **Security Design** | `agents/security-design-agent.md` | Threat modeling (STRIDE), auth/authz design, OWASP Top 10. |
| **UX Reviewer** | `agents/ux-reviewer-agent.md` | User flows (trigger and visible outcome), empty/loading/error states, integration work unit wiring components into the app shell. |
| **CTO** | `agents/cto-agent.md` | TDD readiness review, plan approval, codebase alignment. |

### Implementation Agents

| Agent | File | Role |
|---|---|---|
| **Coder** | `agents/coder.md` | TDD implementation (RED-GREEN-REFACTOR). 100% coverage required. |
| **Mechanical Coder** | `agents/mechanical-coder.md` | Haiku. Small, fully specified, behaviour-preserving edits only (test expectations, fixtures, generated files, citations, comments, specified renames). Stops and reports "needs coder" if the brief needs a design decision or a production behaviour change. |
| **Supercoder** | `agents/supercoder.md` | Opus. Particularly hard work units (security boundaries, concurrency, crypto or auth, cross-component protocols, fix-induced or repeated review blockers, coder escalation). Same TDD rules as Coder. |
| **Security Coder** | `agents/security-coder.md` | Fable. Security-critical work units (trust boundaries, keys and signatures, tokens and secrets, auth, isolation, security fixes). Mutation-proves its rejection tests and is reviewed with `rubrics/security-implementation-rubric.md`. |
| **Debugger** | `agents/debugger.md` | Fable. Root-cause investigation of tricky bugs (recurring, flaky, race, integrated-only, cross-component). Read-only on the repo, scratch-directory probes only; returns root cause with evidence, bug class, a structural test and a complete fix design for a coder. Never implements. |
| **Test Automator** | `agents/test-automator-agent.md` | Test generation and coverage enforcement. |

The orchestrator picks the tier with [`guides/coder-selection.md`](guides/coder-selection.md): `mechanical-coder` only when every mechanical condition holds, `supercoder` when any hard condition holds, `security-coder` when any security condition holds (it takes precedence over `supercoder`), otherwise `coder` (when unsure, `coder`). The `escalation.coder` keys in `.metaswarm/models.yaml` still work: after `escalation.coder.after_failures` failed VALIDATE attempts the orchestrator re-spawns a fresh `supercoder`, and `escalation.coder.claude` is its Claude model unless `roles.supercoder.claude` is set. Each review-fix round spawns a fresh coder with a complete fix brief; a coder is never resumed for a new round. See the rubric for when to use the `debugger` first. An existing project that sets `escalation.coder.claude` must run `/update` (or `/setup`) once so the project's `metaswarm-supercoder` agent is generated; until then the plugin's `supercoder` and its `opus` model are used.

### Review Agents

| Agent | File | Role |
|---|---|---|
| **Adversarial Reviewer** | `agents/adversarial-reviewer.md` | Internal pre-PR review, pattern enforcement, test verification. Opus, read-only. |
| **Security Auditor** | `agents/security-auditor-agent.md` | Security code review, vulnerability scanning. |

### PR & Delivery Agents

| Agent | File | Role |
|---|---|---|
| **PR Shepherd** | `agents/pr-shepherd-agent.md` | PR lifecycle: CI monitoring, review comment handling, thread resolution. |
| **Release Engineer** | `agents/release-engineer-agent.md` | Safe delivery of approved code from merge through production verification. |

### Support Agents

| Agent | File | Role |
|---|---|---|
| **Knowledge Curator** | `agents/knowledge-curator-agent.md` | Extracts learnings at the end of a round of work (before the PR), returns proposed instruction changes for the parent to ask about, updates knowledge base. |
| **Metrics** | `agents/metrics-agent.md` | Analytics collection, weekly reports. |
| **Slack Coordinator** | `agents/slack-coordinator-agent.md` | Slack notifications and human communication. |
| **SRE** | `agents/sre-agent.md` | Infrastructure monitoring, performance optimization. |
| **Customer Service** | `agents/customer-service-agent.md` | User support and issue triage. |

## Guides

metaswarm ships 8 development guides in the `guides/` directory. These are reference documents for agents and humans working in the project.

| Guide | File | Covers |
|---|---|---|
| **Agent Coordination** | `guides/agent-coordination.md` | Team Mode, persistent teammates, inter-agent messaging, context retention across sessions |
| **Git Workflow** | `guides/git-workflow.md` | Branch naming, commit conventions, PR creation, merge strategies |
| **Testing Patterns** | `guides/testing-patterns.md` | TDD workflow, mock strategies, coverage enforcement, test organization |
| **Coding Standards** | `guides/coding-standards.md` | Language idioms, naming conventions, error handling, code organization |
| **Worktree Development** | `guides/worktree-development.md` | Parallel development with git worktrees, port allocation, conflict detection |
| **Build Validation** | `guides/build-validation.md` | Pre-push checks, CI pipeline, build verification, release readiness |
| **Delivery Scope** | `guides/delivery-scope.md` | Review severity rule: the finding contract, what blocks delivery, when to iterate, advance, clarify or escalate |
| **Spec Fidelity** | `guides/spec-fidelity.md` | Settling spec contradictions, blind-first review, spec vocabulary, clean-copy runs, keeping spec examples as tests, when ambiguity adds a review |
| **Workflow Enforcement** | `guides/workflow-enforcement.md` | When the Design and Plan Review Gates trigger, the execution method choice, superpowers version support |

## Choosing a Workflow

Not every task needs the full orchestration machinery. Use the right level of process for the task at hand:

| Task Type | Examples | Workflow | Key Skill |
|---|---|---|---|
| **Quick fix** | Typo, config change, copy update | Edit → test → commit | None needed |
| **Simple task** | Bug fix, small feature, validation | `/start-task` → simple flow | TDD only |
| **Complex task** (no spec) | New feature, refactor, optimization | `/start-task` → BEADS epic → linear implementation | Design Review Gate |
| **Complex task** (with spec & DoD) | Multi-unit feature, risky change, multi-agent work | `/start-task` → BEADS epic → orchestrated execution | **Orchestrated Execution** |

### Team Mode

metaswarm automatically detects **Team Mode** when multiple Claude Code sessions are active on the same repository (e.g., in different worktrees or terminals). In Team Mode, agents behave as persistent teammates with context retention across sessions and direct inter-agent messaging for coordination. Mode detection is automatic — no configuration needed. See `guides/agent-coordination.md` for the full Team Mode protocol.

**When to use Orchestrated Execution:**

- The task has a **written spec** with enumerable Definition of Done items
- The implementation involves **multiple work units** (3+ logical changes)
- You need **independent verification** — subagent self-reports aren't sufficient
- The changes are **high-stakes** (schema changes, security, new architectural patterns)
- You want **proactive human checkpoints** at planned review points

**When NOT to use Orchestrated Execution:**

- Single-file bug fixes or copy changes
- Tasks without a written spec or DoD items
- Quick prototyping or exploratory work
- Tasks where the overhead of decomposition exceeds the work itself

## Skills

Skills are orchestration behaviors that coordinate multiple agents.

### Orchestrated Execution

**Path**: `skills/orchestrated-execution/SKILL.md`

The 4-phase execution loop for rigorous, spec-driven implementation. Decomposes work into units and runs each through IMPLEMENT → VALIDATE → ADVERSARIAL REVIEW → COMMIT.

- **Plan validation (pre-flight)**: Checklist catches structural issues (architecture, dependencies, API contracts, security, UI/UX, external deps) before design review
- **Work unit decomposition**: Break plan into discrete units with DoD items, file scopes, and dependency graphs
- **Independent validation**: Orchestrator runs tsc, eslint, vitest directly — never trusts subagent self-reports
- **Quality gate enforcement**: Gates are blocking state transitions, not advisory. FAIL means retry or escalate, never skip.
- **Coverage enforcement**: Reads `.coverage-thresholds.json` and runs the enforcement command. BLOCKING gate.
- **Adversarial review**: Fresh reviewer checks each DoD item with file:line evidence. Binary PASS/FAIL
- **Human checkpoints**: Planned pauses at critical boundaries (schema, security, external service credentials, new patterns)
- **Project context document**: Maintained by orchestrator, passed to each coder subagent to prevent context loss
- **Service inventory tracking**: `SERVICE-INVENTORY.md` updated after each commit to track services, factories, and shared modules
- **Final comprehensive review**: Cross-unit integration check after all units pass
- **Recovery protocol**: DIAGNOSE → CLASSIFY → RETRY (VALIDATE: up to 3 attempts; review: severity-gated, cap 10 rounds) → ESCALATE with failure history, or CLARIFY with the user when the severity rule says so

Uses the `adversarial-review-rubric.md` for reviews (distinct from the collaborative `code-review-rubric.md`).

### Design Review Gate

**Path**: `skills/design-review-gate/SKILL.md`

Spawns 6 agents in parallel to review a design document:

```text
/review-design <path-to-spec>
```

- PM, Architect, Designer, Security, UX Reviewer, CTO review simultaneously
- All 6 must APPROVE
- Severity-gated iteration: only `blocker: yes` findings re-run the gate, cap 10 rounds before human escalation; a Clarify signal stops it earlier to ask you
- Catches architectural issues before implementation begins

### PR Shepherd

**Path**: `skills/pr-shepherd/SKILL.md`

Autonomously monitors a PR through to merge:

```text
/pr-shepherd <pr-number>
```

- Polls CI status
- Fixes linting/type errors
- Responds to review comments
- Resolves discussion threads
- Reports when ready for human approval

### Handling PR Comments

**Path**: `skills/handling-pr-comments/SKILL.md`

Systematic workflow for addressing review feedback:

```text
/handle-pr-comments <pr-number>
```

- Categorizes comments by priority
- Addresses actionable items
- Marks out-of-scope items with rationale
- Resolves threads after addressing

### Plan Review Gate

**Path**: `skills/plan-review-gate/SKILL.md`

Validates every implementation plan through 3 adversarial reviewers before execution begins:

- **Feasibility Reviewer**: Assesses technical viability, dependency risks, and resource constraints
- **Completeness Reviewer**: Checks for missing work units, untested edge cases, and gaps in the Definition of Done
- **Scope & Alignment Reviewer**: Verifies the plan stays within the issue scope and aligns with codebase conventions

All 3 reviewers must APPROVE before the plan proceeds to implementation. In the full orchestration pipeline it sits between planning and the Design Review Gate, which then reviews the plan. On the `/start-task` brainstorming path it runs after the Design Review Gate has approved the design doc and the plan is written (see `guides/workflow-enforcement.md`).

### External Tools

**Path**: `skills/external-tools/SKILL.md`

Delegates implementation and review tasks to external AI CLI tools (OpenAI Codex CLI, Antigravity `agy`, Claude Code `claude -p`; the Google Gemini CLI adapter is deprecated) for cost savings and cross-model adversarial review. `antigravity` and `claude` ship disabled, and their implement runs need your own consent. See [`docs/README.antigravity.md`](docs/README.antigravity.md) for the accepted risk and the host table:

- **Adapter protocol**: Uniform shell adapter interface (health, implement, review) with structured JSON output
- **Cross-model review**: Writer is always reviewed by a different AI model, eliminating single-model blind spots
- **Availability-aware escalation**: Model A (2 tries) → Model B (2 tries) → the host's own subagents (1 try) → user alert. Degrades gracefully with 0, 1, or 2 tools. Default `escalation_order`: `["codex", "antigravity", "host"]`
- **Sandboxed execution**: Isolated git worktrees, minimal environment (`env -i`), timeout protection
- **Budget enforcement**: Per-task and per-session USD circuit breakers
- **Health checks**: `/external-tools-health` verifies installation, authentication, and reachability

Configuration: `.metaswarm/external-tools.yaml`. See `templates/external-tools-setup.md` for setup.

### Visual Review

**Path**: `skills/visual-review/SKILL.md`

Captures screenshots of web pages and UIs using Playwright for visual inspection and iteration:

- **Playwright screenshots**: Captures at configurable viewport sizes (desktop, tablet, mobile)
- **Reveal.js support**: Captures individual slides by hash navigation
- **Remote support**: HTTP file server for headless/SSH environments where `open` is unavailable
- **Review checklist**: Layout, typography, colors, spacing, content, responsiveness
- **Fix-and-recapture loop**: Make fixes, re-capture affected pages, verify visually

Prerequisites: `npx playwright install chromium`

## Commands

| Command | Description |
|---|---|
| `/start-task <id>` | Begin a BEADS-tracked task with full workflow |
| `/start` | Alias for `/start-task` |
| `E` (just the letter) | Claude Code only: explains the next item the agent is waiting on you for (`YOU:` items in its `WAITING-ON:` line), one per press. See `guides/waiting-on.md` |
| `/setup` | Interactive project setup — detects language, framework, test runner, and configures everything |
| `/update` | Update metaswarm plugin to latest version |
| `/metaswarm:status` | Run 12 diagnostic checks on your installation |
| `/prime` | Load relevant knowledge before starting work |
| `/review-design <path>` | Run the 6-agent Design Review Gate |
| `/brainstorm` | Refine an idea before implementation |
| `/self-reflect` | Extract learnings from recent PR reviews, then the required instruction review (proposed CLAUDE.md, prompt and metaswarm changes, asked as one decision request) |
| `/handoff` | Write a self-contained handoff doc so a fresh agent can resume the work |
| `/pr-shepherd <pr>` | Monitor PR through to merge |
| `/handle-pr-comments <pr>` | Address PR review feedback |
| `/create-issue` | Create a GitHub issue with agent instructions |
| `/external-tools-health` | Check status of external AI tools (Codex, Antigravity, Claude) |
| `/metaswarm-setup` | Legacy alias for `/setup` |
| `/metaswarm-update-version` | Legacy alias for `/update` |

## BEADS CLI Reference

Core commands for task tracking:

```bash
# Issue Management
bd create "Title" --type epic|task|bug --priority 0-4
bd show <id>
bd update <id> --status open|in_progress|blocked|closed
bd close <id> --reason "Done"
bd list --status open

# Dependencies
bd dep add <task> <blocks>    # task blocks other work
bd ready                       # Show unblocked tasks
bd blocked                     # Show blocked tasks

# bd workflow context (use metaswarm's /prime for the fact store)
bd prime                       # Print bd workflow context and bd memories

# Sync
bd dolt pull                   # If a Dolt remote is configured (local-only: no sync needed)
bd dolt push                   # If a Dolt remote is configured (local-only: no sync needed)
bd export                      # Export to JSONL
```

## Knowledge Base

### File Schema

All files in `knowledge/` use JSONL format:

```json
{
  "id": "unique-identifier",
  "type": "pattern|gotcha|decision|anti-pattern|codebase-fact|api-behavior",
  "fact": "Clear description of the knowledge",
  "recommendation": "What to do about it",
  "confidence": "high|medium|low",
  "provenance": [{"source": "human|agent|review", "reference": "PR #123"}],
  "tags": ["relevant", "tags"],
  "affectedFiles": ["src/path/to/file.ts"],
  "createdAt": "2026-01-01T00:00:00Z"
}
```

### Knowledge Categories

| File | Purpose | Example |
|---|---|---|
| `patterns.jsonl` | Reusable best practices | "Use factory functions for mock creation" |
| `gotchas.jsonl` | Common pitfalls | "API returns 200 on soft failures" |
| `decisions.jsonl` | Architectural choices | "Chose Zustand over Redux for simplicity" |
| `anti-patterns.jsonl` | What to avoid | "Never use `as any` for type casting" |
| `codebase-facts.jsonl` | Code-specific behaviors | "Auth middleware runs before route handlers" |
| `api-behaviors.jsonl` | External API quirks | "Rate limit is 100 req/min on free tier" |

## Coverage Enforcement

metaswarm supports configurable test coverage thresholds that block PR creation and task completion. This ensures agents cannot ship code that drops coverage below your project's standards.

### Setup

The `/setup` command configures coverage enforcement automatically. It creates `.coverage-thresholds.json` in your project root with your coverage command and thresholds.

For manual setup, copy the template to your project root:

```bash
cp templates/coverage-thresholds.json .coverage-thresholds.json
```

### Configuration

Edit `.coverage-thresholds.json` to set your thresholds and coverage command:

```json
{
  "thresholds": {
    "lines": 100,
    "branches": 100,
    "functions": 100,
    "statements": 100
  },
  "enforcement": {
    "command": "pnpm test:coverage",
    "blockPRCreation": true,
    "blockTaskCompletion": true
  }
}
```

| Field | Description |
|---|---|
| `thresholds.lines` | Minimum line coverage percentage |
| `thresholds.branches` | Minimum branch coverage percentage |
| `thresholds.functions` | Minimum function coverage percentage |
| `thresholds.statements` | Minimum statement coverage percentage |
| `enforcement.command` | Shell command to run coverage (e.g., `pytest --cov --cov-fail-under=100`, `cargo tarpaulin --fail-under 100`, or for Go `go run .metaswarm/go-coverage-gate.go`; `go test -cover` alone never fails) |
| `enforcement.blockPRCreation` | If `true`, agents cannot create a PR until all thresholds pass |
| `enforcement.blockTaskCompletion` | If `true`, agents cannot mark a task complete until all thresholds pass |

### How Agents Use It

When `.coverage-thresholds.json` exists in the project root:

1. **Before pushing or creating a PR**, agents run the `enforcement.command`
2. If any threshold is not met, the agent **stops and fixes coverage** before proceeding
3. The task-completion-checklist enforces this as a blocking gate

### Single Source of Truth

Your test runner config (e.g., `vitest.config.ts`, `jest.config.js`, `pyproject.toml`) can read thresholds directly from `.coverage-thresholds.json` to avoid duplication. Example for Vitest:

```typescript
import fs from "node:fs";
import path from "node:path";

const coverageConfig = JSON.parse(
  fs.readFileSync(path.resolve(__dirname, ".coverage-thresholds.json"), "utf-8"),
);

export default defineConfig({
  test: {
    coverage: {
      thresholds: coverageConfig.thresholds,
    },
  },
});
```

This way both agents and CI enforce the same thresholds from a single file.

### Automated Enforcement Gates

Beyond agent checklists, metaswarm provides two automated enforcement mechanisms:

- **CI Job**: A GitHub Actions job template (`templates/ci-coverage-job.yml`) that reads and runs `enforcement.command` from `.coverage-thresholds.json`. Add it to your workflow to block merges on coverage failures.
- **Pre-push Hook**: A Husky-compatible hook (`templates/pre-push`) that runs lint, typecheck, format checks, and coverage enforcement before every `git push`. Configured automatically by `/setup` when `.husky/` exists.

See [docs/coverage-enforcement.md](docs/coverage-enforcement.md) for full setup instructions.

## Rubrics

Quality standards used by review agents:

| Rubric | Used By | Covers |
|---|---|---|
| `code-review-rubric.md` | Adversarial Reviewer (collaborative mode) | Style, patterns, error handling, testing |
| `adversarial-review-rubric.md` | Adversarial Reviewer (adversarial mode) | Binary PASS/FAIL spec compliance, DoD verification with evidence |
| `architecture-rubric.md` | Architect Agent | Service design, coupling, scalability |
| `security-review-rubric.md` | Security Auditor | OWASP Top 10, auth, data handling |
| `ux-review-rubric.md` | UX Reviewer | User flows, component hierarchy, empty/loading/error states, integration work unit, UI-FLOWS, accessibility basics |
| `plan-review-rubric.md` | CTO Agent | TDD readiness, completeness, alignment |
| `plan-review-rubric-adversarial.md` | Plan Reviewer | Plan Review Gate: feasibility, completeness, scope and alignment |
| `test-coverage-rubric.md` | Test Automator | Coverage, edge cases, mock quality |
| `external-tool-review-rubric.md` | Cross-model adversarial reviewers | Binary PASS/FAIL for cross-model review, file:line evidence |
| `release-engineering-rubric.md` | Release Engineer | Safe delivery from merge through production verification |
| `security-implementation-rubric.md` | Adversarial Reviewer (security-critical work units) | S1-S8: trust anchor, binding and replay, fail closed, one verification path, secrets, inverses, hostile inputs, tests that prove the mechanism |
| `deep-research-rubric.md` | Deep Researcher (both arms); a judge comparing research reports | Product, Design and Capability lenses; session-history search, web research, assumptions and open questions, size estimate, challenge the brief; scoring checklist |

## Scripts

| Script | Purpose |
|---|---|
| `scripts/beads-fetch-pr-comments.ts` | Fetch PR review comments from GitHub |
| `scripts/beads-fetch-conversation-history.ts` | Extract conversation history from Claude Code sessions |
| `bin/pr-comments-check.sh` | Verify every review comment has a reply and every review thread is resolved |
| `bin/pr-comments-filter.sh` | Filter actionable vs non-actionable comments |
| `bin/external-tools-verify.sh` | End-to-end verification of external tools setup (15 checks) |
| `bin/metaswarm-host.sh` | Detect the host and its model family, read `.metaswarm/external-tools.yaml`, list usable reviewers and coders (`reviewers`), manage per-user consent for the coding adapters (`consent`) |
| `bin/metaswarm-snapshot.sh` | Take and compare the read-only change check picture around a review (`--compare <line>`) |

## Workflow Phases

The full orchestration lifecycle:

| Phase | Agent(s) | Output |
|---|---|---|
| 1. Research | Codebase Researcher (+ both Deep Researcher arms for a new user-facing feature or capability), then Citation Checker and the context check on each report | Codebase analysis, pattern inventory, design research; findings corrected before planning |
| 2. Planning | Architect | Implementation plan with tasks |
| 2a. External Dependency Detection | Issue Orchestrator | Identifies API keys/credentials, prompts user |
| 2b. Plan Validation | Issue Orchestrator | Pre-flight checklist (architecture, deps, API contracts, security, UI/UX) |
| 3. Design Review | PM + Architect + Designer + Security + UX Reviewer + CTO (parallel) | APPROVE/REVISE verdicts |
| 4. Work Unit Decomposition | Issue Orchestrator | Work units with DoD items, file scopes, dependency graph |
| 5. Orchestrated Execution | Coder (or External Tool) + Orchestrator + Adversarial Reviewer (per unit) | IMPLEMENT → VALIDATE → ADVERSARIAL REVIEW → COMMIT loop (optionally delegates to Codex, Antigravity or Claude) |
| 6. Final Comprehensive Review | Issue Orchestrator | Cross-unit integration check, full test suite |
| 7. Pre-PR Reflection | Issue Orchestrator (`/self-reflect`) | Knowledge base updates plus the required instruction review (decision request to the user); approved edits committed before the PR |
| 8. PR Creation | Issue Orchestrator | GitHub PR |
| 9. PR Shepherd | PR Shepherd | CI fixes, comment responses |
| 10. Closure | Knowledge Curator (optional) | Post-merge follow-up only; no instruction changes |

**Note**: For simple tasks without DoD items, phases 4-6 collapse into a linear implementation + code review flow. The orchestrated execution loop is only activated when the task has a written spec with enumerable DoD items.

> **Removed in 0.14.0:** the old `-agent` variants of Coder, Researcher and Code Review, deprecated in 0.13.0. Use `coder`, `codebase-researcher` (the `researcher` name is itself a deprecated alias now) and `adversarial-reviewer`.
