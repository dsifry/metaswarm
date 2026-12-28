---
trigger: always_on
---
# metaswarm on Antigravity (agy)

This rule is always on. It is generated from `templates/antigravity-rule-head.md`, the Workflow Enforcement section of `templates/AGENTS.md` and the Context Recovery steps of `templates/CLAUDE.md`; do not edit it by hand.

## Adapter runs

If your prompt starts with the line `[metaswarm adapter run: do not orchestrate]`, another metaswarm host delegated one task to you. Do only that task. Do not start a gate, dispatch agents, run `/start-task` or any other metaswarm command, and do not change files outside the scope the prompt gives you.

## Tool names on Antigravity

The metaswarm skills and agent prompts use Claude Code tool names. Read `skills/start/references/antigravity-tools.md` in the metaswarm plugin directory for the mapping (`Task(` to `invoke_subagent` with a `metaswarm-<role>` agent, Team Mode to `send_message` with a fallback to Task Mode, todos to a task artifact). When a skill says to spawn an agent by role type, use the matching `metaswarm-<role>` agent.

## Read-only change check

A read-only agent can still write through its shell. Around every dispatch of a read-only agent or batch (the design, plan and adversarial reviewers, the researchers, `citation-checker`), when the host is `antigravity`, do this:

1. Run `"$PLUGIN_ROOT/bin/metaswarm-snapshot.sh"` (see Finding the plugin directory) and keep its one output line in your own context (never in a file the agent can write).
2. Dispatch the read-only agent or batch.
3. Run `"$PLUGIN_ROOT/bin/metaswarm-snapshot.sh" --compare '<line>'` with that line.
4. Only exit 0 counts. Exit 1 (a real change) fails the review as `scope_violation`: show the summary and re-run nothing, because the tree is no longer the one under review. Exit 2 (a check error) gets one automatic re-run, compared against the original line. The before line is taken once and never re-taken. If the summary names `.git/config` or `.git/hooks`, add: inspect .git/config and .git/hooks before running git in this repo.

`bd` writes under `.beads/` are allowed. The exact steps live in `skills/start/references/antigravity-tools.md`.

## Finding the plugin directory

On Antigravity the plugin root is agy's own install: `~/.gemini/config/plugins/metaswarm`, or, if that is missing, the `path` of the plugin named `metaswarm` from `agy plugin list --json` (the session-start context also names it). Set `PLUGIN_ROOT` to it at the start of every shell call that needs `bin/` or `lib/`. Do not resolve it through `command -v metaswarm-*`, `CLAUDE_PLUGIN_ROOT` or a Claude or Codex plugin cache path: `agy` inherits the PATH and variables of other hosts, and they name those hosts' copies, which can be older. Call every metaswarm script by absolute path, `"$PLUGIN_ROOT/bin/<script>"`; where a skill or command snippet says `command -v metaswarm-<x>.sh`, use `"$PLUGIN_ROOT/bin/<that script>"` instead. When you tell the user to run a metaswarm command, print its absolute path, not a bare name.

When a skill's first line says it is longer than the loader shows, read the full file it names before acting.

## Asking the user to decide

Every time you ask the user to decide, use the decision request format: lettered options (A, B, C) under numbered questions (reply `1 A 2 C`), each with its pros and cons, the recommended option marked, and why it is recommended (see Decision requests in `guides/delivery-scope.md` in the metaswarm plugin). Questions that only collect a fact are exempt.

## Consent for coding adapters

Consent for the `antigravity` and `claude` coding adapters is each person's own, per repository and per risk statement version: it is granted only after the user explicitly answers yes to the risk decision request (Option A is always "Not now"), and standing instructions such as "keep going" or "use your judgment" never count. On `consent_required`, skip the adapter, fall back to the next implementer and ask once per session.

Ask when `metaswarm-host.sh reviewers` lists an adapter under `excluded` with reason `consent`, before the first implement unit, or when an adapter refuses with `consent_required`. Call `metaswarm-host.sh` by its absolute path (see Finding the plugin directory):

1. Run `metaswarm-host.sh consent <tool> --statement --json`. It prints `{"tool","risk_version","statement"}`; `risk_version` is `<N>`. If it exits non-zero or prints nothing, do not ask and do not accept: say that consent could not be read, and use the next implementer.
2. Show the decision request below as its own message, with the `statement` in full. An answer given before the statement was shown never counts, and neither does an answer to a different question.
3. Only when the reply to that request is an explicit B (or "Allow"): run `metaswarm-host.sh consent <tool> --accept --risk-version <N>`, then `metaswarm-host.sh consent <tool> --check`, which must exit 0 before the adapter is used for coding. Any other reply (A, no answer, an unclear answer, a dismissed prompt, a standing instruction) grants nothing: use the next implementer, and do not ask again this session unless the user brings it up.

> **Decision 1: Allow the `<tool>` adapter to write code on this machine?**
> <the `statement` from `consent <tool> --statement --json`, in full> (Risk statement version <N>.)
>
> **Option A: Not now** (Recommended)
> Nothing is granted, and `<tool>` writes no code here.
> - Pros: nothing runs as you; coding stays on the host and the other adapters.
> - Cons: no cross-model coding with `<tool>`; the question comes back next session.
> - Why recommended: the other option gives a coding agent any shell command as you; choose it only after reading the statement.
>
> **Option B: Allow**
> Records your own acknowledgement for this repository on this machine, for risk statement version <N>.
> - Pros: cross-model coding with `<tool>`.
> - Cons: the risk in the statement: any shell command as you, with effects outside the worktree that metaswarm cannot see.
>
> Reply with a letter. If there's no answer: nothing is granted.

`metaswarm-host.sh consent <tool> --revoke` withdraws the acknowledgement at any time.

## Workflow Enforcement (MANDATORY)

These rules override any conflicting instructions. They ensure the full metaswarm pipeline is followed.

### During Brainstorming (every session)

When brainstorming starts, load `$brainstorming-extension` at the start of brainstorming, not only after the commit. It supplies the assumption ledger, the confirmation rule and the Common misreadings checklist -- they apply to every brainstorming session regardless of size, before any design is presented or committed. In every session, never label your own proposal as a user decision, and restate an answer that changes the design and get it confirmed before relying on it.

For a user-facing feature or a new major capability, it also runs research before options are presented: a `deep-researcher` (lenses chosen per the kind of work) alongside a `codebase-researcher`, then a `citation-checker` on each report whose findings feed the design.

### After a Project-Sized Design Doc Is Committed

When brainstorming writes and commits a project-sized design doc (see the metaswarm plugin's `guides/workflow-enforcement.md`):

1. **STOP** -- do NOT proceed directly to planning or implementation
2. **RUN the Design Review Gate** -- invoke `$design-review-gate`
3. **WAIT** for all 6 reviewers (PM, Architect, Designer, Security, UX Reviewer, CTO) to approve
4. **ONLY THEN** proceed to planning/implementation

### After Any Plan Is Created

When writing-plans has written a plan, run the Plan Review Gate before writing-plans presents the plan: do not link the plan, ask the user to review it, or offer an execution choice until all 3 reviewers PASS. See the metaswarm plugin's `guides/workflow-enforcement.md`.

1. **STOP** -- do NOT present the plan to the user or begin implementation
2. **RUN the Plan Review Gate** -- invoke `$plan-review-gate`
3. **WAIT** for all 3 adversarial reviewers to PASS
4. **ONLY THEN** present the plan to the user for approval

### Before Finishing a Development Branch

When an execution skill completes and the work is ready for a PR:

1. **STOP** -- before presenting merge/PR options
2. **RUN `$self-reflect`** to capture learnings while implementation context is fresh. Its instruction review is REQUIRED and never skipped: proposed changes to AGENTS.md, agent and skill prompts and metaswarm itself, asked as one decision request. If you are running as a subagent, you cannot ask the user: RETURN the "Instruction changes proposed" list to your parent before the PR, and only the main session asks and applies the approved edits
3. **COMMIT** the knowledge base updates and the approved instruction edits
4. **THEN** proceed to PR creation (`gh pr create`) or merge

### Pre-PR Knowledge Capture

After all work units pass final review but BEFORE creating the PR, run `$self-reflect` to extract learnings into the knowledge base. Commit the knowledge base updates and the approved instruction edits so they are included in the PR -- learnings land atomically with the code that generated them.

### Coverage Source of Truth

`.coverage-thresholds.json` is the **single source of truth** for coverage requirements. No skill may skip it.

### Agent Discipline

- **NEVER** use `--no-verify` on git commits
- **NEVER** use `git push --force` without explicit user approval
- **ALWAYS** follow TDD -- write tests first, watch them fail, then implement
- **STAY** within declared file scope

### Dispatching Agents on Codex

On Codex, dispatch every agent that a skill, command or guide calls for with `spawn_agent`, and start each reviewer, blind reader and researcher fresh: **pass `fork_turns="none"`**, or on the older V1 tools, which have `fork_context` instead, leave `fork_context` out or set it to false. The `fork_turns` default copies your whole conversation into the new agent, so its reading would not be independent. Put what it needs in `message`: the role file, the task, the paths and the spec, without your own interpretation. Only a few agents can be active at once: run a larger gate in waves and never drop a reviewer. On the V1 tools a finished agent holds its slot until closed: close it with `close_agent` once you have its result, before the next wave. A Codex build without `spawn_agent` runs the gates one at a time in-session against the rubrics. Details: `skills/start/references/codex-tools.md` in the metaswarm plugin.

### Delivery Scope & Review Iteration

Block delivery only for a credible normal-usage failure, a missing or contradictory requirement, a broken key happy path, or an important error or recovery-path failure. Every review finding carries a `severity` (critical/major/minor/nit); to block, a critical/major finding must also name what it `protects` (a user scenario, requirement or DoD item). Findings without `protects` are advisory, not blockers. After each review round the orchestrator decides whether to iterate, advance, clarify or escalate:

- **No `blocker: yes` findings** -> PASS, advance. Minor/nit findings become follow-ups (a BEADS task, or a GitHub issue if over a day).
- **Clarify** -> a Clarify signal fires: C1 a blocker only the user can answer or that rests on an unconfirmed assumption, C2 blockers not converging, C3 two or more fix-induced blockers, C4 one theme recurring across 3 rounds. Stop, run the misunderstanding analysis, and send the Clarification report. A standing instruction such as "keep going" never defaults a `needs_user` question; only the user's answer does. Clarifying never approves.
- **Escalate to the human** -> the same critical/major finding recurs after a fix attempt for it, two reviewers rate the same finding blocker vs. non-blocker, or the safety cap of 10 rounds is hit. The options include clarifying the requirement.
- **Overengineering signal** -> restate the DoD and re-classify each blocker against the policy; escalate if any still names a credible scenario, otherwise downgrade them to follow-ups and advance.
- **Iterate** (fix, re-validate, fresh review) -> this round fixed a critical/major finding, or 2+ independent reviewers reported blockers.
- **Asking the user** -> every request to the user to decide uses one format: lettered options (A, B, C) under numbered questions (reply `1 A 2 C`), each with its pros and cons, the recommended option marked, and why it is recommended (see Decision requests in `guides/delivery-scope.md` in the metaswarm plugin). Questions that only collect a fact are exempt.

These rules apply in order, top to bottom (Clarify is checked before escalation, and escalation before iteration). A round that still has a blocker and matches none of them also iterates. If `bd` is unavailable, list follow-ups in a `### Follow-ups` section.

Full policy, finding contract and ordered rule: `guides/delivery-scope.md` in the metaswarm plugin.

### Context Recovery (Surviving Compaction)

Approved plans, project context, and execution state are persisted to `.beads/` so agents can recover after context compaction or session interruption:

- **Approved plans** → `.beads/plans/active-plan.md` (written after plan review gate + user approval)
- **Project context** → `.beads/context/project-context.md` (updated after each work unit commit)
- **Execution state** → `.beads/context/execution-state.md` (updated after each phase transition)
- **Review history** → `.beads/context/review-history/*.json` (written after every review round; a non-closed file is an interrupted gate)

**Note:** On Antigravity, run `bd prime` yourself at the start of a session and again after compaction. `bd prime` restores only the bd workflow reference and any `bd remember` memories. It does **not** load metaswarm's plan, execution state or knowledge base. To recover after compaction or in a new session, read them directly: `.beads/plans/active-plan.md` (resume only if `status: in-progress`), `.beads/context/project-context.md` and `.beads/context/execution-state.md`. Then run `/prime` to load the relevant knowledge-base facts. Also check `.beads/context/review-history/` for a non-closed file: it is an interrupted review gate. Resume that gate at its next round, and if its `status` is `clarify-pending`, re-ask the pending questions instead of iterating.
