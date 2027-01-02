# Platform Adaptation Guide

This reference documents how metaswarm skills adapt across Claude Code, Gemini CLI, Codex CLI, Antigravity (`agy`) and pi. Skills use the Agent Skills standard (SKILL.md with YAML frontmatter) which is portable across these platforms.

## Tool Equivalents

| Capability | Claude Code | Gemini CLI | Codex CLI | Antigravity |
|---|---|---|---|---|
| Read file | `Read` tool | `read_file` | `read_file` | `read_file` |
| Write file | `Write` tool | `write_file` | `write_file` | `write_to_file` |
| Edit file | `Edit` tool | `edit_file` | `apply_diff` | `replace_file_content` |
| Run shell | `Bash` tool | `run_shell` | `shell` | `run_command` |
| Search files | `Glob` / `Grep` | `search_files` | `glob` / `grep` | `run_command` with `grep` / `find` |
| Spawn subagent | `Task()` tool | Experimental sub-agents | `spawn_agent` (see `codex-tools.md`) | `invoke_subagent` with a `metaswarm-<role>` agent |
| Invoke skill | `Skill` tool | `/extension:skill` | `$skill-name` | The skill by name |
| Plan mode | `EnterPlanMode` | Not available | Not available | Not used |

## Multi-Agent Dispatch

### Claude Code (Full Support)

Claude Code provides `Task()` for spawning independent subagents. metaswarm uses this for:
- Parallel design review (6 agents simultaneously)
- Adversarial review (fresh reviewer with no prior context)
- Background research while implementation continues

### Gemini CLI (Limited)

Gemini CLI has experimental sub-agent support. When unavailable:
- Design review runs **sequentially** — each reviewer runs in-session one at a time
- Adversarial review uses rubrics as structured checklists (the agent reviews its own work against the rubric criteria with explicit evidence requirements)
- The quality of review is maintained through the rubric structure, not agent isolation

### Codex CLI (Full Support)

Codex dispatches subagents with `spawn_agent` (checked with 0.180.0):
- Review gates and adversarial review run as fresh agents, as on Claude Code
- Pass `fork_turns="none"` to every reviewer: the default hands it the whole conversation, so it would not be a fresh reader. On the older V1 tools, leave `fork_context` out or set it to false
- Codex limits how many agents run at once, so larger gates run in waves. On the V1 tools, close each finished agent with `close_agent` before the next wave
- The tool mapping is in `codex-tools.md`. A Codex build without `spawn_agent` runs the gates one at a time in-session against the rubrics

### Antigravity (Full Support)

Antigravity (`agy`) dispatches subagents with `invoke_subagent`. The plugin generates one agent per role, named `metaswarm-<role>`, with an `agy` model tier and an explicit tool list:
- Review gates and adversarial review run as fresh agents, as on Claude Code
- Read-only agents keep a shell, so every read-only dispatch is bracketed by the read-only change check (`metaswarm-snapshot.sh`)
- The tool mapping, Team Mode fallback and the bracket steps are in `antigravity-tools.md`

### pi (Full Support with pi-subagents)

pi has no built-in subagents; the `pi-subagents` package adds a `subagent` tool. The metaswarm package generates one agent per role, named `metaswarm-<role>`, which uses the session's model:
- Review gates and adversarial review run as fresh agents, as on Claude Code
- Read-only agents keep a shell, so every read-only dispatch is bracketed by the read-only change check, as on Antigravity
- Tool names, the dispatch syntax and the bracket steps are in `pi-tools.md`

## Graceful Degradation Rules

1. **Never skip a quality gate** — if parallel dispatch is unavailable, run it sequentially
2. **Rubrics are the invariant** — the same review criteria apply regardless of whether a fresh agent or the current agent evaluates them
3. **Evidence requirements don't change** — file:line citations are required on all platforms
4. **TDD is mandatory everywhere** — write tests first, watch them fail, then implement
5. **Coverage gates are blocking everywhere** — `.coverage-thresholds.json` is enforced regardless of platform

## Command Invocation

Codex uses the `name` field from SKILL.md frontmatter for `$name` invocation — not the directory name. The `metaswarm-` prefix on directory names is for organization only.

| Action | Claude Code | Gemini CLI | Codex CLI | Antigravity |
|---|---|---|---|---|
| Start task | `/start-task` or `/metaswarm:start-task` | `/metaswarm:start-task` | `$start` | `start-task` skill |
| Setup | `/setup` or `/metaswarm:setup` | `/metaswarm:setup` | `$setup` | `setup` skill (`/setup`) |
| Brainstorm | `/brainstorm` or `/metaswarm:brainstorm` | `/metaswarm:brainstorm` | `$brainstorming-extension` | `brainstorm` skill |
| Review design | `/review-design` or `/metaswarm:review-design` | `/metaswarm:review-design` | `$design-review-gate` | `review-design` skill |

## Instruction Files

| Platform | File | Purpose |
|---|---|---|
| Claude Code | `CLAUDE.md` | Project instructions loaded automatically |
| Gemini CLI | `GEMINI.md` | Extension context loaded automatically |
| Codex CLI | `AGENTS.md` | Agent instructions loaded automatically |
| pi | `AGENTS.md` (shared with Codex; its own `## metaswarm on pi` section) | Project instructions loaded automatically |
| Antigravity | `AGENTS.md` (shared with Codex; its own `## metaswarm on Antigravity` section) | Project instructions; the plugin's always-on rule carries the workflow rules |

All of them contain the same workflow enforcement rules (TDD, coverage gates, quality gates) adapted for the platform's command syntax and capabilities.

## Role types on each host

Spawn sites name a phase role through `roleType` (`guides/agent-coordination.md`, "Role type resolution"). The roster is: `design-reviewer`, `plan-reviewer`, `adversarial-reviewer`, `planner`, `codebase-researcher`, `deep-researcher`, `deep-researcher-second`, `citation-checker`, `mechanical-coder`, `coder`, `supercoder`, `debugger`, `security-coder`, `pr-shepherd-agent`, `knowledge-curator-agent`, `issue-orchestrator`, `swarm-coordinator-agent`. The Claude defaults are opus for the first four, sonnet for `codebase-researcher`, `coder`, `pr-shepherd-agent` and `knowledge-curator-agent`, haiku for `citation-checker` and `mechanical-coder`, opus for `supercoder` and `deep-researcher-second`, fable for `deep-researcher`, `debugger` and `security-coder`, and inherit for the last two. `researcher` is a deprecated alias of `codebase-researcher` for one release.

| Host | Host mechanism for a role | Model source |
|---|---|---|
| Claude Code (v2.1.251+) | `metaswarm-<role>` agent type from `.claude/agents/` | `model` in the agent file, generated from `.metaswarm/models.yaml`. Precedence: per-call `model` > agent-file `model` > `CLAUDE_CODE_SUBAGENT_MODEL` (only a default for agents with no `model`; forcing it over agent files needs `CLAUDE_CODE_SUBAGENT_MODEL_FORCE=1`, v2.1.257+) > session model |
| Codex CLI | `spawn_agent` with the role file as instructions | Codex default or `agents.default_subagent_model`; per-role TOML via `agents.<name>.config_file` exists but is not wired up |
| Gemini CLI | Subagent file in `.gemini/agents/<role>.md` (not generated by metaswarm) | `model` frontmatter, default `inherit` |
| Antigravity (`agy`) | `invoke_subagent` with the generated `metaswarm-<role>` agent (`antigravity/agents/` in the plugin) | `model` in the generated agent file: an `agy` tier (`pro`, `flash` or `inherit`) mapped from the role's Claude default |
| pi | `subagent` with the generated `metaswarm-<role>` agent (`pi/agents/` in the package) | The session model, or `subagents.agentOverrides.metaswarm-<role>.model` in pi settings |
| OpenCode | `@mention` of `.opencode/agents/<role>.md` (not generated) | `model` key, else the invoking agent's model |
| Cursor | `.cursor/agents/` (also reads `.claude/agents/`) | `model` frontmatter, default `inherit` |

See each host's reference file (`codex-tools.md`, `opencode-tools.md`, `cursor-tools.md`, `antigravity-tools.md`, `pi-tools.md`, and `GEMINI.md` at the repo root) for sources and what is unverified.

**Fallback:** on a host with no per-role model configured, pass the role name through to the host's generic spawn (Codex `spawn_agent`, an OpenCode `@mention`, a Cursor or Gemini subagent) with the role's `agents/<role>.md` as the instructions. The host's default model applies, so the Claude model defaults are not enforced. `.metaswarm/models.yaml` `roles.<role>.codex` and `roles.<role>.gemini` are used by the external-tools adapters when Claude is the host, not to configure these hosts.
