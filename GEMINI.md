# metaswarm

Multi-agent orchestration framework for software development. 31 agents, 15 skills, quality gates, TDD enforcement.

## Getting Started

Run `/metaswarm:start-task` to begin tracked work, or `/metaswarm:setup` to configure metaswarm for this project.

## Available Commands

| Command | Purpose |
|---|---|
| `/metaswarm:start-task` | Begin tracked work on a task |
| `/metaswarm:prime` | Load relevant knowledge before starting |
| `/metaswarm:review-design` | Trigger design review gate (6 reviewers) |
| `/metaswarm:pr-shepherd` | Monitor a PR through to merge |
| `/metaswarm:self-reflect` | Extract learnings and review instructions at the end of every round of work, before the PR |
| `/metaswarm:handle-pr-comments` | Handle PR review comments |
| `/metaswarm:brainstorm` | Refine an idea before implementation |
| `/metaswarm:create-issue` | Create a well-structured GitHub Issue |
| `/metaswarm:external-tools-health` | Check status of external AI tools |
| `/metaswarm:setup` | Interactive guided setup |
| `/metaswarm:status` | Run diagnostic checks |

## Workflow

For complex features, describe what you want with a Definition of Done and say:
`Use the full metaswarm orchestration workflow.`

This runs the full orchestration pipeline: Research -> Plan -> Plan Review Gate -> Design Review Gate (reviews the plan) -> Work Unit Decomposition -> Orchestrated Execution (4-phase loop per unit) -> Final Review -> PR. When the work instead goes through brainstorming and it commits a project-sized design doc, the Design Review Gate reviews that design doc, before writing-plans (see the metaswarm plugin's `guides/workflow-enforcement.md`).

## Quality Gates (MANDATORY)

- **During brainstorming** -> load the `brainstorming-extension` skill at the start of brainstorming, not only after the commit, for its assumption ledger, confirmation rule and Common misreadings checklist; it applies to every brainstorming session regardless of size
- **Assumptions** -> never label your own proposal as a user decision, and restate an answer that changes the design and get it confirmed before relying on it.
- **After a project-sized design doc is committed** -> MUST run `/metaswarm:review-design` before planning (see the metaswarm plugin's `guides/workflow-enforcement.md`)
- **After the plan is written** -> MUST run Plan Review Gate before writing-plans presents the plan (see the metaswarm plugin's `guides/workflow-enforcement.md`)
- **Before finishing branch** -> MUST run `/metaswarm:self-reflect` before PR (its instruction review is required, never skipped; approved edits are committed with the knowledge base updates)
- **Coverage** -> `.coverage-thresholds.json` is the single source of truth. BLOCKING gate.
- **TDD is mandatory** -> Write tests first, watch them fail, then implement

## Rules

- NEVER use `--no-verify` on git commits
- NEVER use `git push --force` without explicit user approval
- ALWAYS follow TDD
- STAY within declared file scope

## Delivery Scope & Review Iteration

Block delivery only for a credible normal-usage failure, a missing or contradictory requirement, a broken key happy path, or an important error or recovery-path failure. Every review finding carries a `severity` (critical/major/minor/nit); to block, a critical/major finding must also name what it `protects` (a user scenario, requirement or DoD item). Findings without `protects` are advisory, not blockers. After each review round the orchestrator decides whether to iterate, advance, clarify or escalate:

- **No `blocker: yes` findings** -> PASS, advance. Minor/nit findings become follow-ups (a BEADS task, or a GitHub issue if over a day).
- **Clarify** -> a Clarify signal fires: C1 a blocker only the user can answer or that rests on an unconfirmed assumption, C2 blockers not converging, C3 two or more fix-induced blockers, C4 one theme recurring across 3 rounds. Stop, run the misunderstanding analysis, and send the Clarification report. A standing instruction such as "keep going" never defaults a `needs_user` question; only the user's answer does. Clarifying never approves.
- **Escalate to the human** -> the same critical/major finding recurs after a fix attempt for it, two reviewers rate the same finding blocker vs. non-blocker, or the safety cap of 10 rounds is hit. The options include clarifying the requirement.
- **Overengineering signal** -> restate the DoD and re-classify each blocker against the policy; escalate if any still names a credible scenario, otherwise downgrade them to follow-ups and advance.
- **Iterate** (fix, re-validate, fresh review) -> this round fixed a critical/major finding, or 2+ independent reviewers reported blockers.
- **Asking the user** -> every request to the user to decide uses one format: lettered options (A, B, C) under numbered questions (reply `1 A 2 C`), each with its pros and cons, the recommended option marked, and why it is recommended (see Decision requests in `guides/delivery-scope.md`). Questions that only collect a fact are exempt.

These rules apply in order, top to bottom (Clarify is checked before escalation, and escalation before iteration). A round that still has a blocker and matches none of them also iterates. If `bd` is unavailable, list follow-ups in a `### Follow-ups` section.

Full policy, finding contract and ordered rule: `guides/delivery-scope.md`.

## External Tools (Optional)

If external AI tools are configured (`.metaswarm/external-tools.yaml`), the orchestrator can delegate implementation and review tasks to Codex and Claude (and Antigravity where its family differs) for cost savings and cross-model adversarial review. The host is the Gemini CLI: set `METASWARM_HOST=gemini` and pass `--host gemini` to every `metaswarm-host.sh` and adapter call, since each shell call starts fresh. Run `metaswarm-host.sh reviewers --host gemini` to see which adapters are usable.

Consent for the `antigravity` and `claude` coding adapters is each person's own, per repository and per risk statement version: it is granted only after the user explicitly answers yes to the risk decision request (Option A is always "Not now"), and standing instructions such as "keep going" or "use your judgment" never count. On `consent_required`, skip the adapter, fall back to the next implementer and ask once per session. The decision request and its steps are in the `external-tools` skill, section Consent.

## Platform Notes

Gemini CLI has limited sub-agent support. When sub-agents are unavailable:
- Design review runs sequentially (each reviewer in-session one at a time)
- Adversarial review uses rubrics as structured checklists
- Quality of review is maintained through rubric structure

See `skills/start/references/platform-adaptation.md` for the full cross-platform guide.

## Role types on this host

Spawn sites name a phase role through `roleType` (see `guides/agent-coordination.md`). Roster: `design-reviewer`, `plan-reviewer`, `adversarial-reviewer`, `planner`, `codebase-researcher`, `deep-researcher`, `deep-researcher-second`, `citation-checker`, `mechanical-coder`, `coder`, `supercoder`, `debugger`, `security-coder`, `pr-shepherd-agent`, `knowledge-curator-agent`, `issue-orchestrator`, `swarm-coordinator-agent`. `researcher` is a deprecated alias of `codebase-researcher` for one release.

| Role | Host mechanism | Model source |
|---|---|---|
| any roster role | Gemini CLI subagent: a Markdown file in `.gemini/agents/<role>.md` (project) or `~/.gemini/agents/` (user) | `model` frontmatter field (for example `gemini-3-preview`); default `inherit` (the main session model). `agents.overrides` in `settings.json` can also override run configuration. |

Source: https://geminicli.com/docs/core/subagents/ (verified from the docs page; the page notes Antigravity CLI replaced Gemini CLI for some tiers). metaswarm does not generate `.gemini/agents/` files (candidate follow-up issue). Gemini CLI is not installed here, so none of this was exercised.

**Fallback:** if no subagent file exists for a role, pass the role name through to the host's generic sub-agent with the role's `agents/<role>.md` as the instructions; the session model applies. `.metaswarm/models.yaml` `roles.<role>.gemini` is used by the external-tools adapters when Claude is the host.
