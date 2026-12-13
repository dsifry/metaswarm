
## metaswarm on Antigravity

This section is for Antigravity (`agy`), which reads this `AGENTS.md` in project directories. The metaswarm plugin's always-on rule carries the workflow rules; this section adds what is specific to `agy` in this project. Other hosts can ignore it.

- **Host**: do not assume the host from this file, which Codex reads too. Run `"$PLUGIN_ROOT/bin/metaswarm-host.sh"` (`PLUGIN_ROOT` is agy's own install of the plugin; see "Finding the plugin directory" in the always-on rule, and never use `command -v` or `PATH` here): it prints the host and its family, and reports `antigravity` when `ANTIGRAVITY_AGENT` is set. `"$PLUGIN_ROOT/bin/metaswarm-host.sh" reviewers` lists the adapters usable for review and for coding; an adapter of the host's own family is never used.
- **Skills**: the metaswarm commands are skills on `agy`. The wrapper skills are `start-task`, `prime`, `brainstorm`, `review-design`, `handle-pr-comments`, `external-tools-health` and `update`; `setup`, `status`, `start`, `self-reflect`, `pr-shepherd`, `create-issue` and `handoff` are skills of the same name.
- **Agents**: dispatch a role with `invoke_subagent` and the generated agent `metaswarm-<role>`, never the plain role name. The tool mapping is `skills/start/references/antigravity-tools.md` in the plugin.
- **Read-only change check**: a read-only agent can still write through its shell. Bracket every dispatch of a reviewer, researcher or `citation-checker` with `"$PLUGIN_ROOT/bin/metaswarm-snapshot.sh"` and `"$PLUGIN_ROOT/bin/metaswarm-snapshot.sh" --compare '<line>'` (steps 1-4 in `skills/start/references/antigravity-tools.md`). Only exit 0 counts, and the before line is never re-taken.
- **Asking the user**: every request to decide uses the decision request format (see Decision requests in `guides/delivery-scope.md` in the metaswarm plugin).

### Consent for coding adapters

Consent for the `antigravity` and `claude` coding adapters is each person's own, per repository and per risk statement version: it is granted only after the user explicitly answers yes to the risk decision request (Option A is always "Not now"), and standing instructions such as "keep going" or "use your judgment" never count. On `consent_required`, skip the adapter, fall back to the next implementer and ask once per session.

Ask when `"$PLUGIN_ROOT/bin/metaswarm-host.sh" reviewers` lists an adapter under `excluded` with reason `consent`, before the first implement unit, or when an adapter refuses with `consent_required`:

1. Run `"$PLUGIN_ROOT/bin/metaswarm-host.sh" consent <tool> --statement --json`. It prints `{"tool","risk_version","statement"}`; `risk_version` is `<N>`. If it exits non-zero or prints nothing, do not ask and do not accept: say that consent could not be read, and use the next implementer.
2. Show the decision request below as its own message, with the `statement` in full. An answer given before the statement was shown never counts, and neither does an answer to a different question.
3. Only when the reply to that request is an explicit B (or "Allow"): run `"$PLUGIN_ROOT/bin/metaswarm-host.sh" consent <tool> --accept --risk-version <N>`, then `"$PLUGIN_ROOT/bin/metaswarm-host.sh" consent <tool> --check`, which must exit 0 before the adapter is used for coding. Any other reply (A, no answer, an unclear answer, a dismissed prompt, a standing instruction) grants nothing: use the next implementer, and do not ask again this session unless the user brings it up.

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

`"$PLUGIN_ROOT/bin/metaswarm-host.sh" consent <tool> --revoke` withdraws the acknowledgement at any time.
