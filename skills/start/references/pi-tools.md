# pi Tool Mapping

What to use on pi when a metaswarm skill or agent prompt names a Claude Code tool. metaswarm on pi needs the `pi-subagents` package (`pi install npm:pi-subagents`) to dispatch agents.

| Claude Code | pi |
|---|---|
| `Task(...)` with `roleType("<role>")` | `subagent` with the generated agent `metaswarm-<role>` |
| Several `Task(...)` calls at once | One `subagent` call with `runs.all([...])` |
| `TeamCreate(...)`, `SendMessage(...)` | Not used: dispatch a fresh agent per task and put what it needs in its brief |
| Todo list (`TodoWrite`) | A task list in `.beads/context/execution-state.md`; BEADS tasks (`bd`) stay the system of record |
| `Read` / `Write` / `Edit` / `Bash` | `read` / `write` / `edit` / `bash` |
| `Glob` / `Grep` | `find` / `grep` |
| `Skill` | Read `skills/<name>/SKILL.md` in the plugin directory |
| `WebSearch` / `WebFetch` | `web_search` / `fetch_content` (only with the `pi-web-access` package) |

The plugin directory is `$METASWARM_PLUGIN_ROOT`, in your shell and in every agent you dispatch. metaswarm's scripts are on the `PATH`.

## Dispatching agents

One agent:

```js
subagent({ async: false, context: "fresh", workflowScript: `
  return (await runs.run("review", { agent: "metaswarm-adversarial-reviewer", task: "..." })).output;
` })
```

Several at the same time, for example the three plan reviewers:

```js
subagent({ async: false, context: "fresh", workflowScript: `
  const r = await runs.all([
    { key: "feasibility", agent: "metaswarm-plan-reviewer", task: "..." },
    { key: "completeness", agent: "metaswarm-plan-reviewer", task: "..." },
    { key: "scope", agent: "metaswarm-plan-reviewer", task: "..." },
  ]);
  return r.map((x) => x.output);
` })
```

- **`async: false`**: the default runs agents in the background. A gate needs the result before you go on, and in print mode (`pi -p`) pi exits when your turn ends, so a background agent's work is lost.
- **`context: "fresh"`**: a reviewer must not see your conversation. Never use `fork` for a review.
- **The brief is all an agent gets** besides its role file and the project's `AGENTS.md`. Give the spec and every file by absolute path.
- **Time limit**: a foreground run stops after 30 minutes. For longer work pass `timeoutMs`, or split the task.
- Use the `metaswarm-<role>` agents, not pi-subagents' own `reviewer` or `worker`: those do not carry metaswarm's rubrics and output contract.
- A failed or empty run is not a PASS. Dispatch it again once, then report it.

Agents use your session's model. To give a role another model, set `subagents.agentOverrides.metaswarm-<role>.model` in `.pi/settings.json`.

## Read-only change check

The reviewers, researchers and `citation-checker` have no `write` or `edit` tool, but `bash` can still change files. Around each such dispatch, or a batch of them:

1. Run `metaswarm-snapshot.sh` and keep its one output line in your own context, not in a file.
2. Dispatch the agents.
3. Run `metaswarm-snapshot.sh --compare '<line>'`.
4. Only exit 0 counts. Exit 1 means the tree changed: the review fails with `scope_violation`, show the summary and re-run nothing. Exit 2 means the check failed: dispatch once more and compare with the same first line.

No agent that writes may run inside the bracket. `bd` writes under `.beads/` are allowed. So are the run logs that pi-subagents keeps in `.pi/subagents/`; do not commit those.

## Differences from Claude Code

- Slash commands (`/start-task`, `/setup`, ...) work when typed. pi has no way for the model to run one, so read the command's file instead.
- The hook that explains an unanswered `WAITING-ON:` item is not available on pi.
