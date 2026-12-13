# Antigravity (agy) Tool Mapping

This file maps Claude Code tool names to Antigravity (`agy`) equivalents. Use these mappings when a metaswarm skill or agent prompt names a Claude Code tool and the host is `antigravity`.

| Claude Code | Antigravity |
|-------------|-------------|
| `Task(...)` with `roleType("<role>")` | `invoke_subagent` with the generated agent `metaswarm-<role>` |
| `TeamCreate(...)` | `invoke_subagent` for each teammate, named `metaswarm-<role>` |
| `SendMessage(...)` | `send_message` to the running subagent |
| Todo list (`TodoWrite`) | A task artifact in the conversation's artifact directory |
| `Read` / `Write` / `Edit` | `read_file` / `write_to_file` / `replace_file_content` (or `multi_replace_file_content`) |
| `Bash` | `run_command` |
| `WebSearch` | `search_web` (the research roles only) |
| `WebFetch` | `read_url_content` (the research roles only) |
| Task completion | `finish` |

## Dispatching agents

Every metaswarm role is available as `metaswarm-<role>` (for example `metaswarm-coder`, `metaswarm-adversarial-reviewer`, `metaswarm-design-reviewer`). They are generated from `agents/*.md` in the plugin and are registered by the plugin's `agents.json`. Dispatch them with `invoke_subagent`, never by the plain role name: the originals in `agents/` keep Claude model names that `agy` skips.

The read-only roles (the reviewers, researchers and `citation-checker`) have no write tools (`metaswarm-deep-researcher` and `metaswarm-deep-researcher-second` also have `search_web` and `read_url_content`); the writer roles have the write tools, `run_command` and `invoke_subagent`.

## Team Mode

Team Mode needs `send_message` between the orchestrator and a running subagent. The generated agents do not list `send_message` in their `tools:` and whether `agy` adds it implicitly is unconfirmed. When `send_message` is unavailable, Team Mode falls back to Task Mode: dispatch a fresh `invoke_subagent` per task, and pass what a teammate would have kept in context in the new brief.

## Todos

`agy` has no todo tool. Keep the task list as a task artifact and update it as work moves; BEADS tasks (`bd`) stay the system of record.

## Read-only change check (bracket steps 1-4)

A read-only agent can still change the tree through `run_command`. When the host is `antigravity`, bracket every dispatch of a read-only agent, or of a batch of read-only agents that share the tree with no writer running (for example the six design reviewers), like this:

1. Run `metaswarm-snapshot.sh` and keep its one output line in your own context. Do not write it to a file the agent can read or write.
2. Dispatch the read-only agent or batch with `invoke_subagent`.
3. When it returns, run `metaswarm-snapshot.sh --compare '<line>'` with the line from step 1. Add `--json` for a structured result.
4. Apply the one rule: only exit 0 (`unchanged`) counts. The before line is taken once, before the first dispatch, and is never re-taken.
   - Exit 1 means a real change (files, HEAD, branch, stash, `.git/config` or `.git/hooks`). The review fails with `scope_violation`. Show the user the summary and re-run nothing automatically, because the tree is no longer the one under review. When the summary names `.git/config` or `.git/hooks`, add: inspect .git/config and .git/hooks before running git in this repo.
   - Exit 2 means the check itself failed. Re-run the dispatch once, compare against the original line from step 1, and fail the review with `scope_violation` if the second compare is not exit 0. With no original line there is no re-run and the review fails.

For a batch, one change fails the whole batch and is reported as such. A writing agent never runs inside a read-only bracket. Writes by `bd` under `.beads/` are allowed.

Call it as `"$PLUGIN_ROOT/bin/metaswarm-snapshot.sh"`, with `PLUGIN_ROOT` set to agy's own plugin directory as the always-on rule describes. Do not take it from the `PATH`: `agy` can inherit another host's (older) copy there.

The snapshot detects changes; it does not prevent them or undo effects outside the worktree.
