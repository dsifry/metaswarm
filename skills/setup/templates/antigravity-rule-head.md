# metaswarm on Antigravity (agy)

This rule is always on. It is generated from `templates/antigravity-rule-head.md`, the Workflow Enforcement section of `templates/AGENTS.md` and the Context Recovery steps of `templates/CLAUDE.md`; do not edit it by hand.

## Adapter runs

If your prompt starts with the line `[metaswarm adapter run: do not orchestrate]`, another metaswarm host delegated one task to you. Do only that task. Do not start a gate, dispatch agents, run `/start-task` or any other metaswarm command, and do not change files outside the scope the prompt gives you.

## Tool names on Antigravity

The metaswarm skills and agent prompts use Claude Code tool names. Read `skills/start/references/antigravity-tools.md` in the metaswarm plugin directory for the mapping (`Task(` to `invoke_subagent` with a `metaswarm-<role>` agent, Team Mode to `send_message` with a fallback to Task Mode, todos to a task artifact). When a skill says to spawn an agent by role type, use the matching `metaswarm-<role>` agent.

## Read-only change check

A read-only agent can still write through its shell. Around every dispatch of a read-only agent or batch (the design, plan and adversarial reviewers, the researchers, `citation-checker`), when the host is `antigravity`, do this:

1. Run `metaswarm-snapshot.sh` and keep its one output line in your own context (never in a file the agent can write).
2. Dispatch the read-only agent or batch.
3. Run `metaswarm-snapshot.sh --compare '<line>'` with that line.
4. Only exit 0 counts. Exit 1 (a real change) fails the review as `scope_violation`: show the summary and re-run nothing, because the tree is no longer the one under review. Exit 2 (a check error) gets one automatic re-run, compared against the original line. The before line is taken once and never re-taken. If the summary names `.git/config` or `.git/hooks`, add: inspect .git/config and .git/hooks before running git in this repo.

`bd` writes under `.beads/` are allowed. The exact steps live in `skills/start/references/antigravity-tools.md`.

## Finding the plugin directory

`agy`'s `run_command` has no `PLUGIN_ROOT` or `CLAUDE_PLUGIN_ROOT`. When a skill or command snippet needs the plugin root (for `bin/` and `lib/`), resolve it in this order and stop at the first that exists: `PLUGIN_ROOT`, `CLAUDE_PLUGIN_ROOT`, the Codex or Gemini paths the snippet names, `$(dirname "$(dirname "$(command -v metaswarm-agents.sh)")")`, `~/.gemini/config/plugins/metaswarm`, then the `path` of the plugin named `metaswarm` from `agy plugin list --json`. When you tell the user to run a metaswarm command, print its absolute path, not a bare name.

When a skill's first line says it is longer than the loader shows, read the full file it names before acting.

## Asking the user to decide

Every time you ask the user to decide, use the decision request format: lettered options (A, B, C) under numbered questions (reply `1 A 2 C`), each with its pros and cons, the recommended option marked, and why it is recommended (see Decision requests in `guides/delivery-scope.md` in the metaswarm plugin). Questions that only collect a fact are exempt.

<!-- T12-CONSENT-PLACEHOLDER: the per-user consent rule for external implement tools is filled in by T12 -->
