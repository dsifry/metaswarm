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
