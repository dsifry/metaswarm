# Antigravity host, `agy` and `claude` adapters, and host-aware routing — design

- Issue: #137 (epic bead `ms-dkl`, child bug `ms-dkl.1`)
- Release: 0.99.3 (on `main`, untagged; the marketplace still lists 0.99.1)
- Date: 2026-12-10 (revisions 2-8: 2026-12-11)
- Status: revision 8, after design review gate occurrence 4 round 3 (escalation answered "1A"; round 2 answered "don't overengineer this", C17; round 3 answered "A", C18; Clarify answers so far: "1B 2A", "12A", "1A 2A", "1B")

## 1. Intent and why

Google retired the Gemini CLI for consumer plans and replaced it with the Antigravity CLI (`agy`). metaswarm's
`gemini.sh` adapter and its Gemini CLI extension no longer work for those users, and `agy` cannot load metaswarm
as a plugin at all today (0 components load; `agy plugin validate` says "This looks like a Claude Code plugin").

The user wants three things from this release:

1. metaswarm runs **inside** `agy` as a native plugin, with its skills, agents, rules and hooks.
2. metaswarm can **call** `agy` headless (`agy -p`) on the user's subscription, for implementation and for
   cross-model review, the way it calls `codex exec` today.
3. Any of the three CLIs can be the orchestrator, and the other two serve as cross-model reviewers or coders:
   "allow for metaswarm to configure itself to use codex or agy for cross-model review or even for coding, and
   vice versa to have agy or codex as the orchestrator and use agy and/or claude for cross model review annd coding"
   (user, 2026-12-10). That needs a `claude.sh` adapter (`claude -p` on the subscription) and routing that knows
   which host is orchestrating.

Release condition (user): "once proven (I have agy installed, you can use it to test!) should be released as 0.99.3".

## 2. Goals, non-goals, anti-goals

**Goals**

- G1. `agy plugin install https://github.com/dsifry/metaswarm` installs metaswarm with `agy plugin validate`
  passing (only warnings and errors on an explicit, test-pinned allowlist), and the workflow works in a real `agy` session.
- G2. A new `antigravity` external-tools adapter (`skills/external-tools/adapters/antigravity.sh`) with `health`,
  `implement` and `review`, emitting the existing adapter envelope.
- G3. A new `claude` adapter (`claude.sh`) on the subscription login, same contract.
- G4. Host-aware routing: the orchestrator knows its host; "cross-model" means a different model family from
  the host; an adapter for the host's own family refuses.
- G5. `ms-dkl.1` fixed: the Gemini CLI `setup`, `status` and `update` prompts set `PLUGIN_ROOT`.
- G6. Proven against the real `agy` 1.5.28 and real `claude` before tagging 0.99.3.

**Who uses what (after this release)**

| Host (orchestrator) | Cross-model reviewers / coders it can call | On by default |
|---|---|---|
| Claude Code | `codex`, `antigravity` | `codex` as today; `antigravity` off until enabled (C10) |
| Codex | `antigravity`, `claude` | both off until enabled |
| Antigravity (`agy`) | `codex`, `claude` | `codex` as today; `claude` off until enabled |
| Gemini CLI (deprecated for consumer plans) | `codex`, `claude` | `codex` as today; `claude` off until enabled |

Same-family adapters always refuse (`gemini`/`antigravity` under Antigravity or Gemini CLI, `claude` under Claude
Code, `codex` under Codex). `host` (the orchestrator's own subagents) is always available as the last fallback, and is
never labelled cross-model.

**Non-goals**

- Marketplace listing for `agy` (needs a logo and a clean `--strict` validate). Default no; follow-up.
- Removing `gemini.sh` or the Gemini CLI extension. Both stay, marked deprecated (decision 2A).
- Per-role effort as a separate `models.yaml` key (that is the 1.0 work). Effort rides inside the `agy` model id.
- `agy` Agent Plugins 1.1.0 "portable" hooks (`UserPromptSubmit`): flag-gated, not used.
- A project-level `.agents/agents/` emitter for per-project `agy` agent overrides. Follow-up if asked.
- Moving the external-tools session log out of `~/.claude/sessions/` (follow-up).
- An `agy`-specific path in `/update` (C17: an edge case, follow-up). In 0.99.3 `agy` users upgrade by re-running
  `agy plugin install https://github.com/dsifry/metaswarm`, as `docs/README.antigravity.md` says.

**Anti-goals (a failure even if it technically works)**

- A reviewer (inside `agy` or through an adapter) that has write tools, or whose in-worktree changes go unnoticed. (Today the 8 read-only roles do not load in `agy` at all: each names
  opus, sonnet, haiku or fable, which `agy` skips. A naive port that maps their models would load them with write
  access, because `agy` ignores `disallowedTools`.)
- A "cross-model" review that silently uses the host's own model family.
- `claude-*` models running inside `agy` (decision 3A).
- An adapter that reports success without its deliverable (a change that passes scope checks, or a valid verdict):
  `agy` and `claude -p` both exit 0 on a denied tool.
- Breaking Claude Code, Codex or Gemini CLI users. Every existing test stays green.

## 3. Constraints

- TDD is mandatory; coverage gate is `.coverage-thresholds.json` (the enforcement command runs every
  `tests/*/test-*.sh`, `tests/lib/coverage-gate.sh` and `node lib/sync-resources.js --check`).
- Mirrored files under `skills/` (guides, rubrics, templates, bin, scripts) and `.claude/commands/` are generated by
  `lib/sync-resources.js`; edit sources and run `node lib/sync-resources.js --sync`. Never hand-edit mirrors.
- `.goodtogo` stays out of git.
- `agy` facts below come from `agy` 1.5.28 on this machine. `agy` ships breaking headless changes most weeks, so the
  adapter's health check pins a minimum version and the tests use recorded envelopes.
- Claude Code facts come from Claude Code 2.1.345.

## 4. Evidence this design rests on

Research reports (dual-arm deep research, codebase research, citation check, context check) and a runtime spike:

- Headless `agy`: `research-arm1.md`, `research-arm2.md`; codebase map `research-codebase.md`.
- `agy` as host: `research-host-arm1.md`, `research-host-arm2.md`, `research-host-codebase.md`.
- `claude -p`: `research-claude-adapter.md`.
- Runtime spike in a real `agy` session (2026-12-10, `gemini-4-hydrogen-low`): `/Volumes/Mini/metaswarm-agy-spike/FINDINGS.md`.

(Reports are in the session scratchpad; the spike folder is on the user's Mini disk. Key findings are restated
below so this document stands alone.)

### 4.1 Headless `agy` (verified by probes)

| Fact | Consequence |
|---|---|
| `-p` takes the prompt as its own value; flag misuse exits 2 | Prompt immediately after `-p`; large prompts via `--input-format stream-json` (needs `--output-format stream-json`) |
| `--output-format json` gives `{conversation_id,status,response,duration_seconds,num_turns,usage{input_tokens,output_tokens,thinking_tokens,cache_read_tokens,total_tokens}}` | New cost extractor (or reuse `extract_cost_gemini`, which reads `.usage.input_tokens/output_tokens`) |
| Denied tool: exit 0, `status:"SUCCESS"`, empty `response`, `denied_actions:[...]` | Success is judged on the deliverable (a change or a verdict), never on exit 0 alone; denials are recorded (Part 1 success test) |
| Unknown model, bad effort, auth failure: exit 1, `status:"ERROR"`, `error:"..."` | Classify from the JSON `error`, not only stderr |
| `--print-timeout` hit: exit 3, `AGY_ERROR` JSON line on stderr, `finished_reason:"print_timeout"` | Map exit 3 to `timeout`; set `--print-timeout` a little under the adapter timeout |
| Default mode is `auto`; it wrote outside the workspace in probes (temp paths) | Never run implement in `auto` |
| `--mode accept-edits` edits in cwd, denies shell unless `--settings` allows it | Implement mode |
| `--mode plan` turns the prompt into a planning request | Not usable for review |
| A session `deny` rule held even under `--dangerously-skip-permissions` | Review uses deny rules |
| `--model gemini-4-neon-high` and `--effort` together is an error; Carbon tops out at `high` | Effort lives in the model id; never pass `--effort` |
| `agy models` prints `id<TAB>name`, no `--json` | Model refresh parses `cut -f1` |
| `agy usage --json` (since 1.5.22) spends no turn, exits 1 when signed out; an unauthenticated `-p` waits 60 s | Health uses `agy usage --json`; minimum `agy` 1.5.22 |
| Every `-p` run saves a conversation under `~/.gemini/antigravity-cli/brain/` | Documented side effect; not cleaned automatically |

### 4.2 `agy` as host (runtime spike, verified)

- Install from a local path or URL works. Manifest `.antigravity-plugin/plugin.json`; components load from the
  plugin root: `skills/<n>/SKILL.md`, `agents/*.md` (always scanned) plus root `agents.json`, rules via root
  `rules.json` (`{"entries":[{"path":"antigravity/rules"}]}`), hooks only from root `hooks.json`. No commands.
- Reinstall replaces files and keeps `PLUGIN_DATA` (`~/.gemini/antigravity-cli/plugin_data/<name>`). Uninstall
  leaves `PLUGIN_DATA` behind.
- `SessionStart` fires once per new session **and once in every subagent**. It does not fire on resume (`-r`), but
  the text it injected stays in the resumed conversation. `{"injectSteps":[{"systemMessage":{"systemMessage":"..."}}]}`
  reaches the model. Compaction could not be forced in `-p`, so it is untested.
- Hook process: cwd = plugin root; `PLUGIN_ROOT` and `PLUGIN_DATA` set; stdin JSON `.cwd` = the project directory.
  The plugin `bin/` is **not** on the hook's PATH.
- The agent's `run_command` **does** have the plugin `bin/` on PATH, but not `PLUGIN_ROOT`. It does export
  `ANTIGRAVITY_AGENT`, `ANTIGRAVITY_CONVERSATION_ID` and other `ANTIGRAVITY_*` variables. (When `agy` itself was
  started from Claude Code, the `CLAUDECODE`/`CLAUDE_CODE_*` variables leaked through too.)
- `PreInvocation`: `invocationNum` restarts at 0 on each user turn and on resume; it also hits 0 again in the main
  conversation when it wakes after subagent replies (same `lastUserInput`), and in each subagent (empty
  `lastUserInput`).
- An always-on rule loaded through `rules.json` is visible to the main agent and to subagents.
- A wrapper skill (`/prime`) works. A plugin skill named `metaswarm-start` won over the stale
  `~/.agents/skills/metaswarm-start` symlink (Codex install, metaswarm 0.12.0).
- A skill over the 24,000-byte body limit is truncated. A first-line instruction to read the full file by path made
  the model read it and follow the final section; with reads denied it could not.
- Agents: `model` accepts only `inherit|flash|pro|flash_lite`; anything else is skipped silently in sessions (the
  validator reports an error, install still succeeds). A `tools:` YAML list is enforced: an agent with
  `[read_file, grep_search]` could not write, and reported only `read_file`, `send_message`, `manage_task` (so
  `grep_search` was silently unavailable). An unknown tool name fails fast ("tool not found in registry"); no hang.
  `disallowedTools` and `effort` are ignored.
- `invoke_subagent` runs plugin agents by name and the built-in read-only `research` type; three ran in parallel.

### 4.3 Headless `claude -p` (verified by probes, Claude Code 2.1.345)

- `--output-format json` returns `is_error`, `subtype`, `terminal_reason`, `api_error_status`,
  `permission_denials`, `total_cost_usd`, `usage`, `modelUsage`. A denied tool exits 0; failure exit codes were
  not recorded, so classification reads the JSON.
- A default run loads the user's plugins and fires their hooks at about 5× the tokens.
  `--setting-sources=` (empty) plus `--strict-mcp-config` gives a clean run.
- `--bare` ignores the subscription login; plan mode switched model and wrote a plan file. Neither is used.
- `env -i` must keep `USER`, or a different stored login is picked silently (verified: expiry 2027-01-05 without
  `USER`, 2027-01-08 with it). `ANTHROPIC_API_KEY` always beats the subscription in `-p`, so it is dropped.
- Health: `claude auth status` (JSON).
- Terms: Anthropic's legal page allows an end user to run the unmodified binary with their own subscription for
  ordinary individual use. The policy changed during 2026 and `--bare` may become the `-p` default; health warns
  when the version is outside the tested range.

## 5. Approaches considered

The user chose each part in conversation; the options are recorded here.

- **Scope (decision 1).** A: adapter only. **B: adapter + `ms-dkl.1` + native plugin (chosen).** C: plugin only.
- **Adapter shape (decision 2).** **A: new `antigravity` adapter beside `gemini.sh`, which is deprecated with a
  warning and kept for API-key and enterprise users (chosen).** B: replace `gemini.sh` in place (breaks the
  `pro`/`flash` config and remaining Gemini CLI users). C: one adapter detecting either binary (two flag sets,
  two output shapes in one file).
- **Models (decision 3).** **A: per-role tiers with the effort suffix in the id, falling back to the best tier
  the plan lists, never `claude-*` inside `agy` (chosen).** B: one model for every role.
- **Other direction (decision 4).** **A: `claude.sh` plus host-aware routing (chosen).** B: `agy` adapter only.
- **Agents inside `agy` (decision 7).** **A: generated `agy` copies with tiers and tools mapped (chosen).**
  B: only the 15 agents that load unchanged (reviewers can write; 16 missing). C: no plugin agents.
- **Oversized skills (decision 8).** **A: a "read the full file" line at the top (chosen).** B: split each skill.
- **Session start and "E" (decision 9).** **A: always-on rule for the workflow rules + `SessionStart` hook for live
  status + a de-duplicated "E" hook (chosen).** B: always-on rule only.

## 6. Design

### Part 1 — `antigravity` adapter (`skills/external-tools/adapters/antigravity.sh`)

Same contract as `codex.sh`/`gemini.sh`: `health | implement | review`, `parse_args` flags, `emit_json` /
`emit_error` envelope, `safe_invoke` timeout, `log_session`. Tool key `antigravity` everywhere (config,
`models.yaml`, `resolve`, envelope `tool`).

**Health.** `agy --version` (not installed → `unavailable`, `version:"not_installed"`); version below 1.5.22 →
`unavailable`; `agy usage --json` exit 0 → `auth_valid:true`, else `unavailable`. `model` = the resolved model for
`--role` (or the default). Under an `antigravity` or `gemini` host → `unavailable` with reason "same family as host"
(Part 4).

**Health envelope (both new adapters, backward compatible).** The existing keys `{tool,status,version,auth_valid,model}`
stay. Two optional keys are added and documented in `skills/external-tools/SKILL.md`: `reason` (string, set whenever
`status` is not `ready`, e.g. "same family as host", "agy 1.5.20 is below the minimum 1.5.22", "not signed in: run
agy") and `warnings` (array of strings, may accompany `ready`). Routing still selects only `ready`; anything that
works is `ready`, with warnings, never `degraded`. `/external-tools-health` prints `reason` and `warnings`.

**Common invocation.** `cd <worktree> && env -i HOME="$HOME" PATH="$PATH" USER="$USER" LANG="$LANG" TMPDIR="$TMPDIR"
agy -p "<prompt>" --output-format json
--model <id> --print-timeout <max(adapter timeout − 15 s, 30 s)> --disable-slash-commands --settings '<json>'`. No `--effort`,
no `-c`/`--conversation`, no `--add-dir`, no `--dangerously-skip-permissions`. Prompts over a size threshold go
through `--input-format stream-json --output-format stream-json` on stdin (builder: threshold and the final-event
parse). `--settings` JSON is built with `jq` from data, never by string interpolation. The first work unit verifies
that `agy` under this `env -i` picks the same login as an interactive run (the `claude` probes showed a dropped `USER`
silently switches logins).

**Logs (both new adapters).** `log_session` in `_common.sh` creates `~/.claude/sessions` with mode 700 and writes the
summary and per-run raw files under `umask 077` (mode 600), for every adapter, since prompts and output can hold
source code.

**Isolation from the user's `agy` setup.** Headless `agy -p` runs fire installed plugins' hooks and load their rules
(spike), which would include metaswarm itself once installed, plus third-party hooks and MCP servers. Adapter runs
must stay a single bounded call:
1. WU1 looks for an `agy` flag or `--settings` key that disables plugins, hooks, rules and MCP for one run, and uses
   it if it exists.
2. Always, the adapter passes `METASWARM_ADAPTER_RUN=1` through `env -i`, and starts every prompt with the marker
   line `[metaswarm adapter run: do not orchestrate]`. WU1 verifies whether the variable reaches `agy`'s hook
   processes and the agent's `run_command`; the hooks also emit `{}` when the hook input's prompt starts with the
   marker, so isolation holds even if the variable does not reach them. metaswarm's hooks emit `{}` under either
   signal, the always-on rule tells the agent that a conversation starting with the marker is an adapter run with no
   orchestration, and `metaswarm-host.sh reviewers`
   returns an empty list under it (no nested routing; every adapter also refuses `implement`/`review` under it with
   `error_type:"nested_run"`).
3. If step 1 finds nothing, `docs/README.antigravity.md` states that third-party `agy` hooks and MCP servers still
   run inside adapter calls.

The `agy` common invocation also passes `METASWARM_ADAPTER_RUN=1` through `env -i`.

Model ids from `models.yaml` or the built-in map must match `^[A-Za-z0-9][A-Za-z0-9._-]*$` (no leading `-`, no
whitespace); anything else is a validation error, never passed to `--model`.

**Implement (decision 1B: any shell command, an accepted and documented risk — see "Accepted risk" below).**
`--mode accept-edits --settings '{"permissions":{"allow":["command(*)"]}}'`, cwd = worktree. If the user sets
`adapters.antigravity.allowed_commands` (optional, unset by default), the allow list is built from it instead
(`command(<cmd>*)` per entry, built with `jq`; the exact `agy` wildcard syntax is verified in the first work unit).
WU1 also records whether such a pattern matches a chained command (`npm test; curl …`, `npm test && …`, `$(…)`). If
`agy` (or `claude`'s `Bash(<cmd>*)`) cannot keep a narrowed list narrow, the adapter refuses implement when
`allowed_commands` is set, with `error_type:"config_error"` and a `message` saying the list cannot be enforced on this
version; it never silently widens to any command. The value is read through `metaswarm-host.sh config` (Part 4).
**Scope check against the pre-run base (fixes a defect in today's path).** Today `codex.sh` and `gemini.sh` commit
first and then run `verify_scope`, which diffs against the new HEAD and so never sees anything; an agent that runs
`git commit` itself also moves HEAD past it. The new adapters instead:
1. record the base SHA and branch before the run (part of the snapshot);
2. after the run, refuse with `scope_violation` if the branch changed, HEAD is not the base or a descendant of it,
   a commit the agent made itself touches files outside `--context-dir` scope, or `.git/config` or `.git/hooks/`
   changed (planted hooks would otherwise run in the adapter's own commit); on `scope_violation` the adapter runs
   `cleanup_worktree` (as the existing adapters do on failure), so nothing the run left is committed later by
   accident;
3. compute the uncommitted change set (staged, unstaged and untracked, excluding `.beads/`) and revert out-of-scope
   files as `verify_scope` does today: tracked files are restored from the base, untracked out-of-scope files are
   deleted; the run still succeeds, with a `warnings` entry naming the reverted and deleted files (today's SKILL.md
   Phase 1 behaviour);
4. only then commit, with `git -c core.hooksPath=/dev/null -c core.fsmonitor=false` (author `Antigravity CLI <noreply@google.com>`, message `feat: antigravity implement (attempt
   N)`, only if changes are staged), and report `files_changed` and `diff_stats` from `base..HEAD`.
`codex.sh` and `gemini.sh` keep today's behaviour in this release; their defect is filed as a separate issue
(`ms-3jw`).

**Pre-run refusal order (both adapters).** Checks run in this order and the first that fails decides the
`error_type`: `nested_run` → `same_family` → invalid model id (`usage_error`) → unreadable config (`config_error`) →
`tool_not_installed` → `consent_required` (implement) → `unpinned_tools` (review, `agy`) → `auth_expired`. Checks
that need the CLI binary come after `tool_not_installed`, so a machine without `agy` gets that answer and not a
misleading one. Tests pin the order.

**Fail closed on the shared resolver.** Every adapter call to `metaswarm-host.sh` (`consent <tool> --check`,
`family`, `agy-range`, `config`) fails closed: a missing or non-executable resolver, an exit code outside the
documented ones, output that is not the documented JSON, or a malformed `consent.json` means "no" — `consent_required`
for implement, `unpinned_tools` for review, `config_error` for a config read — with a `message` naming the cause.
Only host detection degrades (to `unknown` plus a warning, Part 4), because it steers routing and is not a control.

**Run envelope additions.** Two optional keys, documented in SKILL.md beside the existing fields: `warnings` (array)
and `message` (string, set on every error: the consent command, the usable adapters for `same_family`, the
snapshot summary for `scope_violation`, the unpinned tool names and version). A review verdict is returned in an
optional `verdict` key by both adapters (the schema-checked object), and `raw_log` keeps the raw output. `emit_json`
adds the optional keys by a `jq` merge onto today's object, so existing keys and their order are unchanged for
`codex.sh` and `gemini.sh`. SKILL.md tells the orchestrator to read `.verdict` when present and fall back to parsing
`raw_log` (the existing adapters). The new
adapters require `jq` (health is `unavailable` with `reason` "jq not found" without it); schema checking is a `jq`
check of the schema's required keys and enum values, on top of the CLIs' own `--json-schema` enforcement.

**Review (decision 2A of the second clarification: allow list).** `--mode accept-edits` (never the default `auto`,
which wrote outside the workspace in probes). The run may use only the read tools in the test-pinned `agy` tool
list. That list holds local, read-only file tools only: no tool that fetches a URL, searches the web, drives a
browser, calls an MCP server or runs a command may be on it, because a prompt-injected diff could otherwise send the
code it reads to the network. A test fails if any pinned name matches a network pattern (`url`, `fetch`, `web`,
`search_web`, `browser`, `http`, `mcp`, `command`, `shell`) unless that name is listed with a WU1 note showing it is
local-only: if `agy` settings support deny-by-default with an allow list (verified in WU1), that is used; otherwise the
adapter reads `agy`'s tool registry for the run and refuses the review (`error_type:"unpinned_tools"`) when it lists
any tool not in the pinned list, and also refuses when `agy --version` is above the newest tested version (health
reports that as `ready` with a warning; only review refuses). MCP servers are disabled for the run if `agy` supports
it (WU1). `--json-schema` carries the shared verdict schema `skills/external-tools/review-verdict.schema.json`,
used by both adapters. The diff, test output and spec go in the prompt (as `gemini.sh`
does today), and the prompt states that shell and edit tools are unavailable. `structured_output` is copied into
`raw_log` unchanged. A worktree snapshot is taken before the run and compared after it; any difference is
`error_type:"scope_violation"` and the verdict is discarded.

**Worktree snapshot (standalone `bin/metaswarm-snapshot.sh`; `_common.sh` calls it through the same lookup chain
as `configured_model`, so dependencies run one way).** Reviews run on uncommitted work, so the tree is usually dirty
before the reviewer starts; the check compares before with after, never "must be clean". Scope (decision 2A of the
second clarification):
- recorded: `git rev-parse HEAD`, the branch (or detached state), `git stash list | wc -l`,
  `git status --porcelain=v1 -z` (tracked and untracked, not ignored), a content hash of every modified and
  untracked file, and a hash of `.git/config` and `.git/hooks/` (the common dir for linked worktrees), so a planted
  hook or `core.hooksPath` is caught;
- ignored files are not checked, except under paths listed in `snapshot.watch_ignored` in
  `.metaswarm/external-tools.yaml` (default empty). Paths on the exempt list are never checked: built in, `.beads/`
  (so reviewers can run `bd close`/`bd update` as their prompts require); added by the user, `snapshot.exempt`
  (default empty, e.g. a tracked coverage report a test run rewrites). Ignored test caches are already outside the
  check;
- the snapshot detects changes; it does not prevent them or undo effects outside the worktree. The docs say so;
- CLI: `metaswarm-snapshot.sh` prints one opaque line (a hash plus the base SHA and branch) and exits 0;
  `metaswarm-snapshot.sh --compare <line>` exits 0 when unchanged, 1 when changed (printing one summary line of
  what changed, e.g. "HEAD moved", "2 files changed", ".git/hooks changed") and 2 on an error (not a git repo,
  malformed line).
- **The one rule (C18), for every read-only bracket (adapter reviews and read-only agents inside `agy`):** the
  "before" line is taken once, before the reviewer starts, and is never replaced. A review counts only when
  `--compare` against that original line exits 0. Exit 1 (a real change) fails the review with `scope_violation`;
  the user is shown the summary (files, HEAD, branch, stash) and nothing is re-run automatically, because the tree is
  no longer the one under review. Only a check error with the tree untouched (exit 2, or a missing or garbled
  "before" line) gets one automatic re-run, and that re-run is compared against the original line; with no original
  line there is no re-run and the review fails. When the summary names `.git/config` or `.git/hooks`, the `message`
  adds "inspect .git/config and .git/hooks before running git in this repo". One test drives every path: an edit, a
  `git stash`, a branch switch, exit 2, a missing line, and a re-run after a real change (which must still fail).
- It hashes `.git/config` first and runs every git command with `-c core.fsmonitor=false
  -c core.hooksPath=/dev/null`, so a planted hook or fsmonitor never runs during the check;
- concurrency: a snapshot pair brackets a batch of read-only agents that share the tree with no writer running
  (e.g. the 6 design reviewers launched together); a change fails the whole batch and is reported as such. A writing
  agent is never run inside a read-only bracket; The orchestrator keeps the "before" line
  in its own context, never in a file the reviewer can write.
The same command is used by both adapters' review paths and by the orchestrator around every read-only agent inside
`agy` (Part 3 item 7).

**Success test (keyed on the deliverable).** Implement: exit 0, `status=="SUCCESS"`, non-empty `response`, and the
base-relative scope check passes; denied actions are recorded in the envelope's `warnings` (a new optional array in
the `emit_json` run envelope, documented in SKILL.md; existing consumers ignore it) and `raw_log`, and make the run fail
(`permission_denied`) only when the run produced no change. Review: exit 0, `status=="SUCCESS"`,
`structured_output` present and schema-valid, and the snapshot unchanged; denied actions are recorded, not fatal.
Otherwise `emit_error` with:

| Signal | `error_type` |
|---|---|
| exit 3 or `finished_reason=="print_timeout"`, or 124 from `safe_invoke` | `timeout` |
| exit 127 | `tool_not_installed` |
| exit 2 | `usage_error` (new) |
| non-empty `denied_actions` **and** an implement run with no change (otherwise recorded as `warnings`) | `permission_denied` (new) |
| `error` matches auth/sign in | `auth_expired` |
| `error` matches quota / `NON_RETRYABLE_QUOTA_EXCEEDED` / rate | `rate_limited` |
| `error` matches "invalid model selection" | `model_unavailable` (new) |
| empty `response`, exit 0 | `empty_response` (new) |
| snapshot changed during review; branch switch, non-descendant HEAD or out-of-scope files during implement | `scope_violation` (new) |
| adapter of the host's own family called (exit 1; message names the host and the usable adapters from `metaswarm-host.sh reviewers`) | `same_family` (new) |
| `METASWARM_ADAPTER_RUN=1` set (a nested call from inside an adapter run) | `nested_run` (new) |
| review only: tool registry lists unpinned tools, or `agy` above the tested range | `unpinned_tools` (new) |
| implement only: no per-user acknowledgement (decision 1A of the second clarification), or the check could not be made | `consent_required` (new) |
| `external-tools.yaml` value unreadable, or an `allowed_commands` list this CLI version cannot enforce | `config_error` (new) |
| anything else | `tool_crash` |

`emit_error` gains an optional explicit `error_type` argument; each new adapter classifies from its own JSON
(adapter-local classifier). The shared `classify_error(exit_code, stderr)` keeps its current exit-code mapping, so
`codex.sh` and `gemini.sh` behave exactly as before. Escalation in `skills/external-tools/SKILL.md` gets one row per
new type:

| `error_type` | Orchestrator action |
|---|---|
| `same_family` | skip the adapter, no retry (deterministic) |
| `usage_error` | skip, no retry; report as a metaswarm bug |
| `permission_denied` | skip, no retry |
| `scope_violation` | discard the result, skip the adapter for this work unit, report it |
| `nested_run` | skip, no retry |
| `unpinned_tools` | skip, no retry; report the tool names and version |
| `consent_required` | skip for this run, fall back to the next coder, and ask the user (the consent decision request, Part 2); grant only on an explicit yes |
| `model_unavailable` | retry once with the fallback tier |
| `empty_response` | retry once, then skip |
| `config_error` | skip, no retry; report the key and the problem |

**Models (decision 3A).** New `antigravity:` key per role in `templates/models.yaml`, accepted by the
`metaswarm-agents.sh` parser and `resolve <role> antigravity`:

| Roles | `antigravity:` |
|---|---|
| design-reviewer, plan-reviewer, adversarial-reviewer, supercoder, debugger, security-coder | `gemini-4-carbon-high` |
| coder | `gemini-4-neon-high` |
| mechanical-coder | `gemini-4-hydrogen-medium` |
| all other roles in the template | `gemini-4-neon-high` (agent call, A-ledger A3) |

**Built-in tier map.** Existing users' `.metaswarm/models.yaml` files never gain the new keys (setup does not
rewrite an existing file and the Codex-style refresh only rewrites existing lines). So `antigravity.sh` carries the
same role → tier table built in, used whenever `resolve <role> antigravity` returns empty; with no `--role` it uses
`gemini-4-neon-high`. A user's `antigravity:` key, when present, wins. A drift test keeps the built-in table and `templates/models.yaml`
identical. Before invoking, the adapter checks the chosen
id against `agy models` (cached per day under `$HOME/.cache/metaswarm/`) and applies the "best listed tier"
fallback below at run time, so C3 holds for existing and new configs alike.

Fallback: `metaswarm-agents.sh antigravity-models` lists `agy models` ids; `refresh-antigravity [--if-template]` and
`stale-antigravity` mirror the Codex mechanism (`bin/metaswarm-agents.sh` 295-481): a pinned id not in the list is
replaced by the best listed tier in the order Carbon > Neon > Hydrogen at the same or nearest lower effort. Any id
starting `claude-` is rejected for the `antigravity:` key (validation error). Setup and update run the refresh as
they do for Codex.

**`gemini.sh` deprecation.** On `implement` and `review`, and on `health` only when `adapters.gemini.enabled` is
true, `gemini.sh` prints one stderr line ("gemini.sh is deprecated for consumer plans: set
adapters.antigravity.enabled: true in .metaswarm/external-tools.yaml (coding also needs your own consent); see
'Upgrading to 0.99.3' in docs/README.antigravity.md") and otherwise
behaves as today. Routing picks up an enabled adapter even when an old `escalation_order` does not list it (Part 4).

**Template blocks.** `templates/external-tools.yaml` gains:
```yaml
  antigravity:
    enabled: false
    timeout_seconds: 300
    # allowed_commands: ["npm test", "npm run lint"]   # optional: limits implement's shell; unset = any command
  claude:
    enabled: false
    timeout_seconds: 300
    # allowed_commands: ["npm test"]                   # optional: limits implement's shell; unset = any command, [] = none
snapshot:
  watch_ignored: []        # ignored paths the review change check should still watch
  exempt: []               # tracked or untracked paths the change check skips (.beads/ is always skipped)
```
No `auth_env_var` or `sandbox` keys: both CLIs use their own login. `adapters.gemini` stays, `enabled: false`.

### Part 2 — `claude` adapter (`skills/external-tools/adapters/claude.sh`)

**Common invocation.** cwd = worktree; `env -i HOME="$HOME" PATH="$PATH" USER="$USER" LANG="$LANG"
TMPDIR="$TMPDIR" METASWARM_ADAPTER_RUN=1 CLAUDE_CODE_DISABLE_CLAUDE_MDS=1 CLAUDE_CODE_DISABLE_AUTO_MEMORY=1 claude -p --output-format json
--setting-sources= --strict-mcp-config --no-session-persistence --model <m>` with the prompt on stdin.
`ANTHROPIC_API_KEY` is never forwarded.

**Implement (decision 1B).** `--permission-mode acceptEdits --allowedTools "Bash,Read,Grep,Glob,Edit,Write"` (any
shell command; the same accepted risk as `agy`). If `adapters.claude.allowed_commands` is set (optional, unset by
default), `Bash` is replaced by `Bash(<cmd>*)` per entry, built as argv elements, never interpolated. Worktree
snapshot before; then the same base-relative scope check and commit as Part 1, author
`Claude Code <noreply@anthropic.com>`. `--setting-sources=` also drops the user's own Claude permission deny rules
for the run (stated in the accepted-risk text).

**Review.** `--tools "Read,Grep,Glob"` (an allow list) and `--settings` (built with `jq`) allowing `Read`/`Grep`/
`Glob` only under the worktree, with no home-wide deny (in Claude Code a deny always beats an allow, so a `~` deny
would hide a worktree inside `HOME`). A headless run cannot approve reads outside its working folder; WU1 verifies
that on the real `claude`, and if an outside read is allowed the adapter also denies the named secret paths
(`~/.ssh`, `~/.aws`, `~/.gnupg`, `~/.config/gh`, `~/.netrc` and similar) and the README states the limit (C19). A
positive test reads a file in a worktree under the fake `HOME`, so a prompt-injected diff cannot make the
reviewer quote `~/.config/gh` or `~/.ssh` into the verdict; the `agy` review gets the same worktree-only read rule
if its settings support path patterns (WU1), else the README states the limit; `--json-schema` with the shared verdict schema, diff and
test output in the prompt, worktree snapshot compared before/after.

**Success test (keyed on the deliverable).** exit 0, `is_error==false`, a non-empty `result`; implement also needs
the base-relative scope check to pass, review a schema-valid verdict and an unchanged snapshot. `permission_denials` are recorded in
`warnings`, and fail the run (`permission_denied`) only when an implement run produced no change. Errors are
classified from `subtype`, `terminal_reason` and `api_error_status` (builder maps them onto the same `error_type`
list; recorded probe envelopes seed the fixtures).

**Health.** `claude --version` (below 2.1.302 → `unavailable` with `reason`); `claude auth status` JSON logged in →
`auth_valid:true`, else `unavailable` ("not signed in: run claude /login"); `ANTHROPIC_API_KEY` in the caller's
environment → still `ready`, with a `warnings` entry that the subscription is used and the key ignored; version
newer than the tested range → `ready` with a `warnings` entry. Under a `claude` host (or `unknown`, Part 4) →
`unavailable`, "same family as host". Neither `reason` nor `warnings` ever contains the key value or account email
(tested).

**Models.** The existing `claude:` keys in `models.yaml` (sonnet/opus/haiku/fable or `claude-*` ids). When the role
resolves to `inherit`, or there is no `--role`, `--model` is omitted (the subscription default applies).

### Accepted risk: coding adapters run any shell command (decision 1B)

The user accepted this risk (C12). What it means, stated in the docs (C11), in `/setup`'s decision request before
either adapter is enabled, and in `docs/README.antigravity.md`:

- An `agy` or `claude` implement run can run any command as the user, with the user's `HOME`: it can reach stored
  `git`/`gh` credentials, push, comment on PRs, install packages, and write outside the worktree.
- metaswarm detects changes inside the worktree, commits the agent made itself, and HEAD or branch moves (the
  base-relative scope check), but cannot see effects outside the worktree. `--setting-sources=` means the user's own
  Claude deny rules do not apply to `claude` implement runs.
- What limits it: both adapters ship disabled (C10) and are enabled per project; `env -i` passes only `HOME`, `PATH`,
  `USER`, `LANG`, `TMPDIR` (no API keys or tokens from the environment); reviewers through adapters never get a shell
  or edit tools; and `adapters.<tool>.allowed_commands` lets a user narrow the shell to a list.
- Host detection steers routing only. It is never a security control (environment variables are trivially set).

**Per-user consent (decision 1A of the second clarification).** `.metaswarm/external-tools.yaml` is committed, so a
teammate's `enabled: true` is not consent from everyone on the repo. An `implement` run of the `antigravity` or
`claude` adapter therefore also needs the person's own acknowledgement, stored **outside the repository** in
`${XDG_CONFIG_HOME:-$HOME/.config}/metaswarm/consent.json` (directory mode 700, file mode 600; JSON read and written
only with `jq`, so paths with spaces, colons or quotes cannot corrupt or forge entries), keyed by the
repository's common git directory (`git rev-parse --path-format=absolute --git-common-dir`), so it can never be
committed, is never shared with teammates, and is found from every linked worktree where orchestrated implement
runs. Entry: `{"<common-dir>": {"antigravity": {"date", "risk_version"}, "claude": {...}}}`.
- **How the yes is given (decision 1B of the third clarification: a yes in chat counts).** The agent (in `/setup`,
  or when it meets `consent_required`) shows the risk statement to the user as a decision request. Only after the
  user explicitly answers yes to that request does it run `metaswarm-host.sh consent <tool> --accept
  --risk-version <N>`, which writes the entry only when `<N>` is the current risk statement version. The agent gets
  the statement and `<N>` from `metaswarm-host.sh consent <tool> --statement --json` (`{"tool","risk_version",
  "statement"}`), so the text it shows is always the current one. Instruction
  files (the always-on rule, `CLAUDE.md`/`AGENTS.md`/`GEMINI.md` templates, the external-tools skill) state that
  consent is never granted without that explicit answer, and that standing instructions such as "keep going" or
  "use your judgment" never count as one. On `consent_required` the orchestrator skips the adapter for that run,
  falls back to the next coder in `reviewers`' implement list, and asks the user; it never retries the adapter
  until the user has answered.
- **Reaching the ask.** `reviewers` leaves an unconsented adapter out of the implement list, so the orchestrator would
  never call it and never meet `consent_required`. So `reviewers` also returns `excluded`: one entry per enabled
  adapter it left out, `{"tool","command","reason","message"}`, with `reason` one of `same_family`, `consent`,
  `unpinned_tools`, `not_ready`, `config_error`. When an adapter is excluded from implement only for `consent`, the
  orchestrator asks the consent decision request once per session (and again only if the user asks), before the
  first implement work unit; `/external-tools-health` prints every `excluded` entry with its `message`.
- **Sample wording** (the decision request; the builder may polish it, the parts are fixed):
  > **Decision 1: Allow the `antigravity` adapter to write code on this machine?**
  > This project has `adapters.antigravity.enabled: true`. When it implements a work unit, `agy` can run any shell
  > command as you, with your `HOME`: it can use your stored `git`/`gh` logins, push, comment on PRs, install
  > packages and write outside the worktree. metaswarm checks changes inside the worktree only. (Risk statement
  > version 1.)
  > **Option A: Not now** (Recommended) — Pros: nothing runs. Cons: coding stays on the host and the other adapters;
  > I ask again next session.
  > Why recommended: this grants any-shell access as you; choose Allow only after reading the statement.
  > **Option B: Allow** — Pros: cross-model coding with `agy`. Cons: the risk above, on this machine, for this repo.
  > Reply with a letter. With no answer, nothing is granted.
  The safe option is always Option A and "Allow" is never A (a test pins this), so a habitual "A" never grants
  consent.
- The same command also works by hand: run in a terminal without `--accept`, it prints the statement and asks the
  user to type the tool name. With no terminal and no `--accept` it exits 2 with a message, never waits.
- `metaswarm-host.sh consent <tool> --revoke` removes the entry; `metaswarm-host.sh consent --list` prints one JSON
  line of this repo's entries; `metaswarm-host.sh consent <tool> --check` exits 0 (granted), 1 (not granted) or 2
  (could not check), and is what adapters call; anything but 0 is "no" (fail closed, Part 1).
- Every message that names the command prints its absolute path (resolved by the Part 3 item 9 order), not a bare
  name, because the plugin `bin/` is not on a Claude Code or Codex user's terminal PATH.
- The limit, stated in `docs/README.antigravity.md`: a coding agent runs as the user and could write the consent
  file directly; the rule stops agents that follow their instructions and error messages, not a determined one.
- `risk_version` is the version of the risk statement; when the statement changes, older acknowledgements stop
  counting and the user is asked again.
- Without a valid entry the adapter refuses `implement` with `consent_required`, and `message` carries the command.
  As defence in depth, the adapter also refuses if any file named `consent.json`, `consent.yaml` or `external-tools.local.yaml` under
  `.metaswarm/` is tracked by git (`git ls-files`), since that would mean someone tried to share consent.
- Reviews have no shell, so they need only the committed `enabled` flag. Health reports a missing acknowledgement as
  a `warnings` entry, and `metaswarm-host.sh reviewers` leaves the adapter out of the implement list and lists it in
  `excluded` (above).

### Part 3 — metaswarm as a native `agy` plugin

New and changed files (all at the repo root, which is the plugin root):

1. **`.antigravity-plugin/plugin.json`**: `name: metaswarm`, `version` (joins the version sync in
   `lib/sync-resources.js` `validateManifests`, today hardcoded at lines 320-325), `description`, `author`,
   `homepage`, `repository`, `license`, `keywords`, `skills` pointing also at `antigravity/skills`.
2. **Root `hooks.json`**:
   `{"metaswarm":{"SessionStart":[{"type":"command","command":"./hooks/session-start.sh --antigravity","timeout":30}],
   "PreInvocation":[{"type":"command","command":"./hooks/explain-waiting.sh --antigravity","timeout":10}]}}`.
   Claude Code keeps `hooks/hooks.json` unchanged.
3. **`hooks/session-start.sh --antigravity`** (or `METASWARM_PLATFORM=antigravity`): reads stdin; requires `.cwd`
   to be an absolute path to an existing directory, else emits `{}` and exits 0; `cd` to it before any cwd-relative
   work (today lines 54 and 115), resolves the plugin root from `PLUGIN_ROOT`, calls
   bundled tools by path (`$PLUGIN_ROOT/bin/...`, not PATH), uses `/start-task`-style skill names for `agy`, emits
   `injectSteps` protojson only (no unknown keys; output validated by a test), and never prints
   `hookSpecificOutput`. Auto-detection order changes so a bare `PLUGIN_ROOT` is no longer taken as Codex when the
   `--antigravity` flag is present. It skips itself in subagents when that can be detected (builder: check stdin for
   a subagent marker such as `conversationId != rootConversationId`; if present, emit `{}`), since the always-on rule
   already reaches subagents.
4. **`hooks/explain-waiting.sh --antigravity`**: reads `lastUserInput`; fires only when it trims to `E`/`e`, and only
   once per user turn: it skips empty `lastUserInput` (subagents) and records the last
   `(rootConversationId, transcript user-message count)` it answered in `$PLUGIN_DATA/explain-waiting.state`, so the
   repeat `invocationNum==0` after subagent replies is skipped (builder may pick an equivalent key, but the
   behaviour is fixed: one injection per user "E"). The state file is written with `printf` to a temp file and an
   atomic `mv`; when `PLUGIN_DATA` is unset the hook fails open (answers the "E" without de-duplication). Output is
   `injectSteps` protojson.
5. **Always-on rule `antigravity/rules/metaswarm.md`** (`trigger: always_on`, under 24,000 bytes and within the
   20,000-token always-on budget), registered by root `rules.json`. Content: the workflow-enforcement rules from
   `templates/AGENTS.md` (gates, TDD, decision requests, WAITING-ON), the context-recovery steps, and a pointer to
   `skills/start/references/antigravity-tools.md`. Generated by `lib/sync-resources.js` from a source under
   `templates/` and drift-checked; not hand-maintained.
6. **Wrapper skills `antigravity/skills/<command>/SKILL.md`** for the 9 commands with no same-named skill
   (`brainstorm`, `external-tools-health`, `handle-pr-comments`, `prime`, `review-design`, `start-task`, `update`,
   plus `metaswarm-setup` and `metaswarm-update-version` as deprecated aliases). Each says "read and follow
   `commands/<name>.md` in the metaswarm plugin directory (`~/.gemini/config/plugins/metaswarm/`; if that is missing,
   take the `path` of the plugin named `metaswarm` from `agy plugin list --json`)". The install directory follows the
   plugin name (verified: `agy plugin install` printed `Installed to ~/.gemini/config/plugins/metaswarm-probe` for the
   probe), so the fixed path holds for a normal install. Generated from
   a table in `lib/sync-resources.js` (like `TOML_COMMAND_MAP`) and drift-checked. Only `agy` loads this directory.
7. **Generated agents `antigravity/agents/metaswarm-<role>.md`** for all 31 agents, registered by root
   `agents.json`, generated by `lib/sync-resources.js` from `agents/*.md` and drift-checked:
   - `name: metaswarm-<role>` (the same names Claude Code projects already use), so they never clash with the
     originals in `agents/`, which `agy` always scans and which keep loading under their plain names.
   - `model:` map: `opus`/`fable` → `pro`; `sonnet` → `inherit`; `haiku` → `flash`; `inherit` → `inherit`; then the
     role overrides `mechanical-coder`, `citation-checker` → `flash`; reviewers, `debugger`, `security-coder`,
     `supercoder` → `pro`.
   - `tools:` for the 8 roles with `disallowedTools: Write, Edit, NotebookEdit`: a read-and-shell list with no
     write tools (decision 10A). Because a shell can still write, the orchestrator runs `metaswarm-snapshot.sh`
     (Part 1; on PATH from the plugin `bin/`) before each read-only agent and `--compare` after it returns; any
     change in its scope — tracked or untracked files, `.git/config`/hooks, HEAD, branch or stash — fails that review
     (`scope_violation`) and is reported, never counted (C9's "any change", implemented without a clean-tree
     assumption; `bd` writes under `.beads/` are allowed, C15). **Who tells the orchestrator to do it:** the
     always-on rule (item 5) and `skills/start/references/antigravity-tools.md` carry the bracket steps: (1) run
     `metaswarm-snapshot.sh` and keep the line in context; (2) dispatch the read-only agent or batch; (3) run
     `metaswarm-snapshot.sh --compare <line>`; (4) apply the one rule in Part 1 (only exit 0 counts; the "before" line is
     never re-taken). The dispatch points in
     `design-review-gate`, `plan-review-gate` and `orchestrated-execution` (adversarial review) each get one line
     pointing at those steps when the host is `antigravity`. A content test checks all five files. The exact names are taken from a runtime check in the first work unit (the spike showed
     `read_file` works and `grep_search` is silently absent); every name in the list must appear in a test-pinned
     allowlist of names verified on 1.5.28. Other roles omit `tools:` (inherit) unless that check shows omission
     means "no tools".
   - A test fails if any `agents/*.md` with `disallowedTools` names a model `agy` can load (`inherit`, `flash`,
     `pro`, `flash_lite`), so a future model change cannot load a read-only original with write access.
   - `skills/start/references/antigravity-tools.md` tells the orchestrator to dispatch `metaswarm-<role>` agents via
     `invoke_subagent`, maps `Task(`/`TeamCreate`/`SendMessage` to `invoke_subagent`/`send_message`, and todos to a
     task artifact.
8. **Oversized skills**: the 5 skills over 24,000 body bytes (`orchestrated-execution`, `start`,
   `design-review-gate`, `plan-review-gate`, `setup`) get one line directly under the frontmatter: "On Antigravity
   this skill is longer than the loader shows: read the full file at
   `~/.gemini/config/plugins/metaswarm/skills/<name>/SKILL.md` before acting" (with the same `agy plugin list --json`
   fallback). A test fails any skill over 24,000
   body bytes without that line.
9. **Host detection and setup**: `lib/platform-detect.js`, `cli/metaswarm.js`, `lib/setup-mandatory-files.sh` and
   `skills/setup/SKILL.md` gain an `antigravity` platform (detected by `command -v agy`; install command
   `agy plugin install https://github.com/dsifry/metaswarm`; instruction file `AGENTS.md`, which `agy` reads in
   project directories). `skills/status/SKILL.md` gains `agy` checks. `skills/start/references/platform-adaptation.md`
   gains an Antigravity row in each table. On `agy`, `/setup` adds an Antigravity section to the shared
   `AGENTS.md` (it does not replace the Codex content; `write_instruction_file` checks for a distinct
   "Antigravity" marker, since it skips any file that already mentions metaswarm), and the `hooks/session-start.sh`
   self-heal maps `antigravity` to `AGENTS.md`, not the `CLAUDE.md` default, and the `AGENTS.md` template names no host (Part 4).
   **Plugin root on `agy`**: `agy`'s `run_command` has no `PLUGIN_ROOT`, `CLAUDE_PLUGIN_ROOT` or extension path, so
   every snippet in `skills/setup/SKILL.md`, `skills/status/SKILL.md`, the wrapper skills and the always-on rule that
   needs the plugin root resolves it in this order: `PLUGIN_ROOT`, `CLAUDE_PLUGIN_ROOT`, the existing Codex/Gemini
   paths, `$(dirname "$(dirname "$(command -v metaswarm-agents.sh)")")`, `~/.gemini/config/plugins/metaswarm`, then
   the `path` from `agy plugin list --json`. Platform derivation in those skills checks `ANTIGRAVITY_AGENT` before
   `PLUGIN_ROOT`, so `agy` is never taken for Claude (which would check `CLAUDE.md`).
10. **Stale Codex skills**: setup and status on `agy` warn when `~/.agents/skills/metaswarm-*` symlinks point at an
    old Codex install, and print the `rm` command; they do not delete them.
11. **Packaging**: `package.json` `files` adds `.antigravity-plugin/`, `hooks.json`, `rules.json`, `agents.json`,
    `antigravity/`. `agy plugin validate --json` runs in a test (skipped with a message when `agy` is absent) with an
    allowlist of expected warnings (root `AGENTS.md`/`GEMINI.md`, `commands`, `hooks/hooks.json`, the 15 originals
    in `agents/` whose models `agy` skips are expected errors).

**`ms-dkl.1`.** The `setup`, `status` and `update` entries in `TOML_COMMAND_MAP` get the "Set PLUGIN_ROOT to that
directory first, so its snippets find bin/ and lib/" line the other entries carry. The wrapper skills (item 6) carry
the same line for `agy`, pointing at the resolution order in item 9. `MA=` resolves through `command -v
metaswarm-agents.sh` because plugin `bin/` is on the agent's PATH (verified).

### Part 4 — host-aware routing

- **Host resolution (decision 2A)** (`bin/metaswarm-host.sh`; `_common.sh` finds it through the same lookup chain
  `configured_model` uses, and a missing resolver yields `unknown` plus a warning). Order:
  1. `ANTIGRAVITY_AGENT` set → `antigravity` (the one host signal the spike verified; it beats everything because
     `AGENTS.md` is shared with Codex and Claude variables leak into nested hosts). If `--host` or `METASWARM_HOST`
     names something else, a warning says it was overridden.
  2. `--host` argument, then `METASWARM_HOST`.
  3. `CODEX_THREAD_ID` or `CODEX_CI` → `codex` (third-party evidence only; verified in the first work unit and in the
     live proof); `CLAUDECODE=1` → `claude`.
  4. Otherwise `unknown`.
  Instruction files: the `AGENTS.md` template (shared by Codex and `agy`) names no host; it tells the orchestrator to
  run `metaswarm-host.sh`. `CLAUDE.md` names `claude`; `GEMINI.md` and the Gemini TOML prompts set
  `METASWARM_HOST=gemini` (no env signal is verified for the Gemini CLI), so under the Gemini CLI `antigravity.sh`
  refuses as same-family and `claude.sh` is allowed. The always-on rule needs no host line (step 1 covers it).
- **`metaswarm-host.sh` CLI contract.** `metaswarm-host.sh [--host H]` prints one JSON line
  `{"host","family","source","warnings":[]}` (`source` is `env:ANTIGRAVITY_AGENT`, `flag`, `env:METASWARM_HOST`,
  `env:CODEX`, `env:CLAUDECODE` or `none`) and exits 0; an invalid `--host` value exits 2 with a usage message.
  `metaswarm-host.sh reviewers [--config <path>]` prints one JSON line `{"review":[...],"implement":[...],
  "excluded":[...]}` (`excluded` as in Part 2): the
  ordered adapters usable for each command on this host, applying same-family refusal, `enabled` flags, the
  `claude`/`host` alias, per-user consent (implement only) and the `agy` tested-version range (review only), so C10
  routing is tested in code, not by reading SKILL.md, and a ready-but-refusing adapter is never routed to. Under
  `METASWARM_ADAPTER_RUN=1` all three lists are empty. Other subcommands, each printing one JSON line and exiting 0,
  1 for "no", or 2 for a usage or read error:
  - `family <tool>` → `{"tool","family"}`;
  - `agy-range` → `{"min","max_minor","installed","in_range"}` (exit 1 when out of range);
  - `config <key> [--config <path>]` → `{"key","value"}` for `adapters.<tool>.enabled`, `.timeout_seconds`,
    `.allowed_commands`, `escalation_order`, `snapshot.watch_ignored` and `snapshot.exempt`; it accepts YAML flow
    lists (`["a", "b"]`) and block lists (`- a`), quoted and unquoted scalars, and comments, and exits 2 on anything
    else (anchors, multi-line strings, a key repeated). This is the only shell reader of `external-tools.yaml`; an
    unreadable `enabled` counts as `false`, and an unreadable `allowed_commands` refuses implement with
    `config_error` (never "any command"). A test feeds it both list styles, an absent key, a malformed file and a
    value with quotes, `;` and `$()`;
  - `consent …` (Part 2). Instruction files that declare a host (`GEMINI.md`, the Gemini
  TOML prompts, the Codex fallback) tell the agent to pass `--host <h>` on every resolver and adapter call, since
  each shell call starts fresh. Adapters gain a `--host` flag in `parse_args`, passed through to the
  resolver.
- Host signals still to verify in WU1: the Codex variables (`CODEX_THREAD_ID`, `CODEX_CI`, `CODEX_SANDBOX`,
  `CODEX_SANDBOX_NETWORK_DISABLED`), and whether the Gemini CLI exports one to shell
  commands (e.g. `GEMINI_CLI`); a verified Gemini signal joins step 3. If the Codex signal is absent, the Codex
  instruction files (`AGENTS.md` Codex section, `skills/start/references/codex-tools.md`) set `METASWARM_HOST=codex`,
  as `GEMINI.md` does for the Gemini CLI. An invalid `METASWARM_HOST` value is ignored with a warning (resolution
  continues at step 3); under `unknown`, the JSON reports `"host":"unknown","family":"anthropic"`.
- **Single owner of shared rules.** `bin/metaswarm-host.sh` owns the family map, the consent check, the risk
  statement version and the `agy` tested-version range (min 1.5.22; max counted per minor release, e.g. 1.5.x, so
  `agy` patch releases do not trigger `unpinned_tools`). Adapters call it (`consent <tool> --check`, `family`,
  `agy-range`, `config`) and never copy these values. `codex.sh` and `gemini.sh` gain the same-family refusal
  through one `_common.sh` helper, `refuse_if_same_family <tool>`, which calls `metaswarm-host.sh family` and
  emits the same `same_family` envelope and `message` as the new adapters. If that lookup fails, the old adapters
  behave as today with a warning (like an `unknown` host), so existing Codex reviews never start refusing. `codex.sh` and `gemini.sh` also export `METASWARM_ADAPTER_RUN=1` to their child CLI (a
  one-line change that does not alter their classification).
- **Family map**: `claude` → anthropic, `codex` → openai, `antigravity` → google, `gemini` → google.
- **Rules**: an adapter whose family equals the host's reports `unavailable` ("same family as host") in health and
  refuses `implement`/`review` with `error_type:"same_family"`. Cross-model review picks from adapters of other
  families in `escalation_order`; an adapter with `enabled: true` that the list does not name (an old config) is
  inserted just before the first token that means the host (`host`, or `claude` when it is the host alias), or at
  the end when there is none, with one warning naming the line to add. When none is available the orchestrator says so in its report
  ("cross-model review unavailable: no other family") and falls back to the host's own reviewers; it never labels
  that as cross-model.
- **`escalation_order`**: gains a `host` token (the orchestrating CLI's own subagents). `claude` stays accepted as an
  alias: it means `host` under a Claude host and the `claude` adapter elsewhere. Template:
  `["codex","antigravity","host"]` with `claude` documented.
- **Defaults (decision 11A)**: the template ships `adapters.antigravity.enabled: false` and
  `adapters.claude.enabled: false`. `claude` in `escalation_order` means the `claude` adapter only when
  `adapters.claude.enabled: true`; otherwise it means `host`, so an existing config never starts spending the
  Claude subscription on its own. `/update` never rewrites `.metaswarm/external-tools.yaml`; it prints one line
  naming the user's host, whether their cross-model review changed (e.g. "Codex host: the codex adapter now
  refuses as same family; enable antigravity or claude"), how to enable the new adapters and the per-user
  `consent` command, and linking "Upgrading to 0.99.3".
  `/setup` asks (a decision request that states the C12 risk) when it finds `agy` or `claude` installed and logged
  in, and writes the per-user acknowledgement on a yes. `/external-tools-health` also prints `metaswarm-host.sh
  reviewers`, so the user sees which adapters will actually be used.
- **`unknown` host**: routes as a Claude host (so `claude.sh` refuses as same-family; `codex` and `antigravity` are
  allowed), and prints one warning: "metaswarm could not detect its host; set METASWARM_HOST or pass --host
  (claude|codex|antigravity|gemini)".
- `skills/external-tools/SKILL.md`: reviewer table per host, routing pseudo-code, and the `cheapest()` tie-break that
  still names the Gemini free tier, updated.

## 7. Testing strategy (TDD)

- **Fake binaries** (the `tests/agents/test-adapter-models.sh` pattern): fake `agy` and `claude` scripts that log
  argv/env and replay recorded envelopes chosen by an env variable: success, denied, model error, auth error,
  print-timeout (exit 3 + stderr line), flag misuse, empty response; `claude` success, denied, error, API-key-present.
  Recorded envelopes come from the probe outputs.
- **Adapter tests**: argv (`-p` placement, no `--effort`, model id from `models.yaml`, `--mode accept-edits`, deny
  rules on review, cwd = worktree, `env -i` keeps `USER` for `claude` and drops `ANTHROPIC_API_KEY`), success test,
  every `error_type` row, health states, same-family refusal, review leaves the worktree snapshot unchanged.
- **Models**: parser accepts `antigravity:`, rejects `claude-*` there; refresh/stale against a fake `agy models`.
- **Hooks**: `session-start.sh --antigravity` output parses as `{"injectSteps":[...]}` with no other keys, works
  from a plugin root with cwd ≠ project, finds the project from stdin `.cwd`; `explain-waiting.sh --antigravity`
  fires once per "E", skips subagents and the repeat call; existing Claude/Codex/Gemini hook tests unchanged.
- **Sync/drift**: generated agents (tier and tool maps), wrapper skills, the always-on rule, manifest version sync,
  the oversized-skill guard line.
- **Routing**: host resolution order (decision 2A), leak case (`ANTIGRAVITY_AGENT` and `CLAUDECODE` both set →
  antigravity), `ANTIGRAVITY_AGENT` overriding `--host codex` with a warning, invalid `--host` exit 2, family refusal,
  `metaswarm-host.sh reviewers` for every host × enabled-flag combination in the "Who uses what" table, and the
  `claude`/`host` alias.
- **Worktree snapshot** (`tests/external-tools/test-worktree-snapshot.sh`): a pre-dirty tree with no change passes;
  `bd`-style writes under `.beads/` and a test cache pass; each of a file edit, a new untracked file, a write under a
  `watch_ignored` path, `git checkout <other>`, `git commit`, `git stash`, a branch switch, a new `.git/hooks/` file
  and a `core.hooksPath` change is detected; `--compare` exit codes and summary line.
- **Scope against base**: an agent that commits an out-of-scope file itself → `scope_violation`; an agent that
  switches branch → `scope_violation`; in-scope self-commit plus uncommitted edits → success with the right
  `files_changed`.
- **Isolation and consent**: `METASWARM_ADAPTER_RUN=1` makes the hooks emit `{}`, `reviewers` return empty lists and
  every adapter refuse with `nested_run`; implement without an acknowledgement → `consent_required`, with it → runs,
  also from a linked worktree; an acknowledgement for another repo or an older `risk_version` does not count; a
  tracked `.metaswarm/consent.json` → `consent_required`; `consent` (interactive, `--accept --risk-version` with the
  current and an old version, no-terminal-no-`--accept` exits 2 without waiting), `--check`, `--revoke` and `--list` behave as specified and
  write mode 600 under a mode 700 directory; `/setup` writes it only after a yes; review needs no acknowledgement;
  the pre-run refusal order.
- **Implement hardening**: an agent that plants `.git/hooks/pre-commit` or sets `core.hooksPath` → `scope_violation`
  and the hook never runs; uncommitted out-of-scope files are reverted with a warning; `claude` review cannot read a
  file under a fake `HOME` outside the worktree.
- **Host-neutral tests**: every new and existing adapter suite unsets `ANTIGRAVITY_*`, `CLAUDECODE`, `CODEX_*`,
  `METASWARM_HOST` and `METASWARM_ADAPTER_RUN` and passes `--host` explicitly, so the suites pass when run from
  inside Claude Code, Codex or `agy`.
- **Fixtures**: one recorded `claude -p` envelope per mapped `error_type` where it can be provoked, each synthesized
  one marked as such; `agy` and `claude` health, `log_session` and `raw_log` never contain an account email or key.
- **Logs**: the new adapters create `~/.claude/sessions` mode 700 and their summary and per-run raw files mode 600.
- **WU1 findings**: WU1 writes `tests/external-tools/fixtures/agy/runtime-findings.json` (recorded envelopes also
  live under `tests/external-tools/fixtures/`) (whether `plugin.json` `skills` accepts
  extra directories and root `agents.json` registers `antigravity/agents/`, with a fallback location for each; a
  `review_tool_control` outcome `allowlist | registry_command:<cmd> | none`, where `none` means `agy` review is refused
  and the §8 decision request runs; tool names, isolation flag, allow-list
  support, wildcard and chaining semantics, host signals, `env -i` login, command timeout, Codex sandbox and
  network) and later suites read it, so the branch each WU takes is pinned by tests.
- **Review allow list**: a fake `agy` whose registry lists an unpinned tool, or whose version is above the tested
  range → `unpinned_tools`; no pinned name matches a network pattern; both adapters' verdicts validate against
  `review-verdict.schema.json`.
- **Fail closed**: with `metaswarm-host.sh` removed from the lookup chain, made to exit 5, made to print non-JSON, or
  with a malformed `consent.json`, implement → `consent_required`, review → `unpinned_tools`, and nothing runs.
- **Config reader**: `metaswarm-host.sh config` cases above; an unreadable `allowed_commands` → `config_error`, an
  unreadable `enabled` → disabled with a warning; an `allowed_commands` list on a CLI version WU1 marked as not
  enforcing chains → `config_error`.
- **Consent reachability**: `reviewers` with an enabled, unconsented adapter lists it in `excluded` with `reason:
  "consent"` and a `message` holding the absolute consent command; `consent <tool> --statement --json` returns the
  current version; `/external-tools-health` prints the entry.
- **Scope cleanup**: an untracked out-of-scope file is deleted, `.beads/` changes are left alone, and
  `cleanup_worktree` runs on `scope_violation`.
- **Refusal order with no binary**: no `agy` on PATH and no consent → `tool_not_installed`, not `consent_required`.
- **Same-family for old adapters**: `codex.sh` under `--host codex` and `gemini.sh` under `--host antigravity` refuse
  through `refuse_if_same_family` with the shared envelope.
- **Prompt marker**: hooks given input whose prompt starts with the marker emit `{}` with `METASWARM_ADAPTER_RUN`
  unset.
- **Claude review reads**: a file inside a worktree under the fake `HOME` is readable; a file elsewhere under it is
  not.
- **Routing upgrade path**: an old `["codex","gemini","claude"]` config with `antigravity.enabled: true` routes to
  `antigravity` with a warning; invalid `METASWARM_HOST` is ignored with a warning.
- **Validation**: model ids with a leading `-` or whitespace are rejected; `--print-timeout` never below 30 s.
- **Manifests**: `.antigravity-plugin/plugin.json` joins the per-host manifest checks in
  `tests/agents/test-research-roles.sh` and `tests/agents/test-design-gate-reviewers.sh`.
- **Test files**: new suites live at `tests/external-tools/test-antigravity-adapter.sh`, `test-claude-adapter.sh`,
  `test-host-routing.sh`, `test-worktree-snapshot.sh`, `tests/antigravity/test-plugin-*.sh` and `tests/docs/test-docs-antigravity.sh`, all matching
  the enforcement glob `tests/*/test-*.sh`.
- **Success contract**: implement with denials that still produced a change succeeds with `warnings`; denials and
  no change → `permission_denied`; review with denials and a valid verdict succeeds; `same_family` and
  `scope_violation` envelopes; `codex.sh`/`gemini.sh` classification unchanged (regression test).
- **Models**: the built-in tier map is used when `models.yaml` has no `antigravity:` key; a user key wins; a missing
  pinned id falls back at run time; `claude.sh` omits `--model` for `inherit`.
- **Config as data**: an `allowed_commands` entry containing quotes, `;` and `$()` yields valid `--settings` JSON
  and argv, and runs nothing extra.
- **Health**: `reason`/`warnings` fields; API-key-present is `ready` with a warning and never prints the key.
- **Setup/installer/packaging (Part 3 items 9-11)**: `lib/platform-detect.js` detects `antigravity`
  (`tests/cli/test-installer.sh` extended); `AGENTS.md` gains an Antigravity section without losing Codex content;
  the plugin-root resolution order; the stale-symlink warning prints `rm` and deletes nothing; `package.json` `files`
  lists the new paths; `ms-dkl.1` lines present in the three TOML entries; `gemini.sh` deprecation stderr line;
  `/update` prints the one-line notice and leaves `external-tools.yaml` byte-identical.
- **Hooks input**: `.cwd` missing, relative or not a directory → `{}`; `PLUGIN_DATA` unset → fails open.
- **Agents**: no read-only original carries an `agy`-loadable model.
- **Docs (C11)**: every public doc in the C11 list mentions Antigravity, none presents the Gemini CLI as the default
  reviewer, and the "Upgrading to 0.99.3" anchor exists and is linked from the CHANGELOG.
- **Real-binary proof (release gate, not CI)**: a script `tests/live/prove-antigravity.sh` (not run by the
  enforcement loop) that, on this machine: installs the plugin from the branch checkout into `agy` as `metaswarm`
  (so the fixed paths are exercised; it refuses to run if a `metaswarm` plugin is already installed, unless
  `--replace`, in which case it reinstalls the previous source afterwards),
  runs a short session checking the hook, rule, a wrapper skill, a generated `metaswarm-<role>` agent loading from
  `antigravity/agents/`, `/setup`'s plugin-root resolution, a read-only reviewer refusing a write,
  `metaswarm-agents.sh` via `command -v`, `/start-task` starting the workflow in `agy`, and an oversized skill
  (`orchestrated-execution`) read in full (the model quotes a marker line from its last section); runs `antigravity.sh health|implement|review` and `claude.sh
  health|implement|review` against a scratch repo on `/Volumes/Mini`, with `ANTIGRAVITY_*`, `CLAUDECODE` and
  `CODEX_*` cleared and `--host` passed explicitly so the result does not depend on the CLI that launched the script;
  inside `agy`, a skill (`/review-design` on a scratch doc) dispatches a `metaswarm-<role>` reviewer through
  `invoke_subagent` with the snapshot bracket around it and the compare result recorded; **end to end**: an `agy` session acting as orchestrator runs
  `metaswarm-host.sh reviewers` and a cross-family adapter review (`codex.sh` or `claude.sh`) through its own
  command tool and gets a schema-valid verdict back within the adapter timeout, and, when `codex` is installed, a
  `codex exec` session does the same with `antigravity.sh` or `claude.sh` (WU1 records `agy`'s command timeout and
  Codex's sandbox and network behaviour; any needed setting goes in `docs/README.antigravity.md`); checks
  `metaswarm-host.sh` inside both (confirming the Codex signal); checks that an adapter run inside `agy` does not
  start nested orchestration (and records whether `METASWARM_ADAPTER_RUN` reached the hook); checks that a real
  `claude.sh review` cannot read a file outside the worktree under `HOME` but can read one inside it; uninstalls; prints a pass/fail table. It prints only that table: no raw usage or auth
  JSON, emails or paths under `HOME`. Before replacing anything it records the
  `agy plugin list --json` entry, restores it from an `EXIT`/`INT` trap, and on failure prints the manual restore
  command. Its output is pasted into the PR.

## 8. Rollout and release

- One branch `feat/137-antigravity-host`, one PR. If runtime checks in the first work unit find a blocker in Part 3,
  the user is offered moving Part 3 to 0.99.4 (decision request), with Parts 1, 2 and 4 shipping in 0.99.3.
- **Failure criteria.** Any row of the live proof that fails blocks the tag. The user then gets a decision request:
  fix and re-prove, or move the failing part (Part 1, 2, 3 or 4) to 0.99.4 with its docs; nothing ships unproven.
- **Documentation (C11)** is its own work unit, reviewed like code: the github.io page `docs/index.html` (the
  install block, the supported-hosts list, the external-tools/cross-model section and a new "Who uses what" table), README,
  INSTALL, GETTING_STARTED, USAGE, `templates/external-tools-setup.md`, new `docs/README.antigravity.md` (install,
  host detection, adapters, the accepted risk, the `brain/` conversation history and how to clear it), the "Who uses
  what" table, and an "Upgrading to 0.99.3" section (Gemini CLI → `agy`, `escalation_order` and the `claude`/`host`
  alias, adapters off by default and how to enable them). The CHANGELOG 0.99.3 entry and the `/update` notice link
  to it. The new "Who uses what" table in `docs/index.html` uses `<th scope="col">` header cells and `<th scope="row">` for
  each host. The user reviews screenshots of the site page at desktop width and at 640 px or less before the tag.
- **Breaking or visible changes (for the CHANGELOG):** the template `escalation_order` becomes
  `["codex","antigravity","host"]`; `adapters.gemini` disabled in the template; `gemini.sh` prints a deprecation line
  on stderr; the five oversized skills gain a first line for all hosts; `session-start.sh` auto-detection no longer
  takes a bare `PLUGIN_ROOT` as Codex when `--antigravity` is passed; new `error_type` values, optional health keys
  `reason`/`warnings` and an optional run-envelope `warnings`; `codex.sh` now refuses under a Codex host and
  `gemini.sh` under an Antigravity or Gemini CLI host (same family), so a Codex-host user gets host-only review until
  they enable `antigravity` or `claude` (said in "Upgrading to 0.99.3"); coding adapters need a per-user
  acknowledgement stored in `~/.config/metaswarm/consent.json`; a `models.yaml` with `antigravity:` keys fails to
  parse on metaswarm 0.99.2 and older (mixed-version teams upgrade together).
- **Coverage note**: new logic in `lib/sync-resources.js` and `lib/platform-detect.js` is covered by behavioural
  suites, as today; `tests/lib/coverage-gate.sh` line coverage stays limited to its current files.
- **After release**: re-run `tests/live/prove-antigravity.sh` on each new `agy` minor version (a recurring
  follow-up task), and raise the tested-range maximum only after it passes.

**Risks**

| Risk | Mitigation | Work unit |
|---|---|---|
| `agy` changes headless flags or JSON weekly | minimum version in health, recorded envelopes, live proof before tag | WU2, WU8 |
| Coding adapters run any command (accepted, C12) | off by default, `/setup` states the risk, optional `allowed_commands`, docs | WU2, WU3, WU9 |
| Codex host signal unverified | verified in WU1 and the live proof; fallback `METASWARM_HOST=codex` from Codex instruction files | WU1, WU8 |
| Adapter runs load the user's `agy` plugins (nested orchestration) | WU1 isolation flag; `METASWARM_ADAPTER_RUN` marker; `nested_run` | WU1, WU2, WU6 |
| Shared config turns on any-shell adapters for teammates | per-user acknowledgement (`consent_required`) | WU2, WU3, WU7 |
| Session log keeps full prompts and output | log file created mode 600; `raw_log` capped in the session log | WU2, WU3 |
| `claude -p` subscription policy changes (`--bare` default) | health warning outside the tested range | WU3 |
| Read-only agent in `agy` changes the tree through its shell | before/after snapshot, review discarded | WU1, WU5 |
| `agy` login selection under `env -i` | verified in WU1 | WU1 |
- After merge (only when the user asks): tag `v0.99.3`, GitHub release, bump `dsifry/metaswarm-marketplace`.

## 9. Assumption ledger

### Assumptions (unconfirmed)

- A2. Review through either adapter gets the diff and test output in the prompt and succeeds on its verdict;
  denials are recorded, not fatal (tool limits are C15). — source: agent-proposed (revised after design gate round 1)
- A3. Roles not named in decision 3A (researchers, planner, pr-shepherd, knowledge-curator, citation-checker, …) get
  `gemini-4-neon-high` in the `antigravity:` key. — source: agent-proposed
- A4. Minimum versions: `agy` 1.5.22, Claude Code 2.1.302. — source: agent-proposed
- A5. Health for `agy` is `agy usage --json`; for `claude`, `claude auth status`. — source: agent-proposed
- A6. The family map is the one in Part 4; `escalation_order` gains `host` and keeps `claude` as an alias (host order
  itself is C13). — source: agent-proposed
- A7. Adapters for the host's own family refuse (`same_family`), including `claude.sh` under Claude Code.
  — source: agent-proposed
- A8. Generated `agy` agents are named `metaswarm-<role>`, with the tier map in Part 3 item 7. — source:
  agent-proposed
- A9. The `antigravity` platform's project instruction file is `AGENTS.md`, shared with Codex; `/setup` on `agy` adds
  an Antigravity section to it (host naming is C13). — source: agent-proposed
- A13. The Gemini CLI is a host (`gemini`, family google), declared explicitly in `GEMINI.md` and the TOML prompts.
  — source: agent-proposed (builder check)
- A10. Stale `~/.agents/skills/metaswarm-*` symlinks are warned about, not deleted. — source: agent-proposed
- A11. `gemini.sh` stays enabled-by-config but the template ships `adapters.gemini.enabled: false`. — source:
  agent-proposed
- A12. Real-binary proof is a manual release-gate script, not part of CI. — source: agent-proposed
- A14. `adapters.<tool>.allowed_commands` is an optional narrowing of the shell for implement, unset by default (C12
  keeps the default at any command). — source: agent-proposed
- A15. Implement succeeds on its deliverable: denials that still left a change are warnings; denials with no change
  are `permission_denied`. — source: agent-proposed (design gate round 1)
- A16. `antigravity.sh` carries the C3 role → tier table built in, used when `models.yaml` has no `antigravity:` key.
  — source: agent-proposed (design gate round 1)
- A17. A working adapter reports `ready` with `warnings`, never `degraded`; health gains optional `reason` and
  `warnings` keys. — source: agent-proposed (design gate round 1)
- A19. Adapter runs are isolated by an `agy` flag if one exists, and always by `METASWARM_ADAPTER_RUN=1` with the
  `nested_run` refusal. — source: agent-proposed (design gate occurrence 2)
- A21. Consent is stored outside the repo in `~/.config/metaswarm/consent.json` (jq), keyed by the repo's common git
  directory, with a `risk_version`, a revoke command, and a refusal when a consent file is tracked by git (moved
  from the gitignored in-repo file after design gate occurrence 3: that file could be committed by upgraders and is
  not present in linked worktrees). — source: agent-proposed
- A22. One shell reader of `external-tools.yaml` (`metaswarm-host.sh config`) that fails closed; a narrowed
  `allowed_commands` the CLI cannot enforce refuses implement (`config_error`). — source: agent-proposed (design gate
  occurrence 4)
- A23. `reviewers` reports `excluded` adapters with reasons, and the orchestrator asks the consent decision request
  once per session when an enabled adapter is excluded only for consent. — source: agent-proposed (design gate
  occurrence 4)
- A20. New adapters check scope against the pre-run base SHA before committing; `codex.sh`/`gemini.sh` keep today's
  path in 0.99.3 and their defect is filed separately. — source: agent-proposed (design gate occurrence 2)

### Confirmed

- C1. Scope: `agy` adapter + `ms-dkl.1` fix + native Antigravity plugin support. — confirmed by the user: "1B"
- C2. New `antigravity` adapter beside `gemini.sh`; `gemini.sh` deprecated with a warning, kept for API-key and
  enterprise users. — confirmed by the user: "2A"
- C3. Tiers: Carbon-high for reviewers, supercoder, debugger, security-coder; Neon-high for coder; Hydrogen-medium for
  mechanical-coder; fall back to the best tier the plan lists; never `claude-*` inside `agy`. — confirmed by the
  user: "3A"
- C4. Add a `claude.sh` adapter (headless `claude -p` on the subscription) and host-aware cross-model routing.
  — confirmed by the user: "4A"
- C5. Release as 0.99.3, once proven with the real `agy`. — confirmed by the user: "should be released as 0.99.3"
- C6. Generated `agy` agent copies with tiers and tools mapped. — confirmed by the user: "7A"
- C7. Oversized skills get a "read the full file" line at the top. — confirmed by the user: "8A"
- C8. Always-on rule for the workflow rules, a `SessionStart` hook for live status, and a de-duplicated "E" hook.
  — confirmed by the user: "9A"
- C9. Read-only `agy` agents keep a shell but get no file-edit tools; the orchestrator runs `git status --porcelain`
  after each one and fails the review on any change. — confirmed by the user: "10A"
- C10. New `antigravity` and `claude` adapters ship disabled; `claude` in `escalation_order` means the adapter only
  when `adapters.claude.enabled: true`, otherwise the host; `/update` doesn't rewrite configs, it prints how to
  enable; `/setup` asks. — confirmed by the user: "11A"
- C11. A full documentation pass is its own work unit in 0.99.3: the github.io page (`docs/index.html`), README,
  INSTALL, GETTING_STARTED, USAGE, `templates/external-tools-setup.md`, a new `docs/README.antigravity.md`, an
  "Upgrading to 0.99.3" section linked from the CHANGELOG and the `/update` notice, a host x adapter table, a docs test
  (every public doc covers Antigravity; none presents the Gemini CLI as the default), and a screenshot review of the
  site page by the user before release. — confirmed by the user: "12A"
- C12. The `agy` and `claude` coding adapters may run any shell command, as an accepted risk documented in the docs and
  in `/setup` (not narrowed by default). — confirmed by the user: "1B" (option text: "any command for both, accepted
  as a documented risk")
- C13. Host resolution: `ANTIGRAVITY_AGENT` wins; then an explicit `--host` / `METASWARM_HOST`; then the other
  environment signals. `AGENTS.md` names no host and tells the orchestrator to run `metaswarm-host.sh`; `CLAUDE.md`
  and `GEMINI.md` name theirs; `/setup` on `agy` adds an Antigravity section to the shared `AGENTS.md`; host
  detection is routing only, never a security control. — confirmed by the user: "2A"
- C14. An `implement` run of the `antigravity` or `claude` adapter needs each person's own acknowledgement on their
  machine, given after the risk statement; without it the run refuses with `consent_required`; reviews need only the
  committed `enabled` flag (where it is stored is A21). — confirmed by the user: "1A" (second clarification; option text: "each person says yes once on
  their own machine")
- C15. Reviewer isolation: adapter reviews through `agy` use only listed read tools (allow list, or refusal when
  `agy` shows an unpinned tool or a version above the tested range), MCP off where supported; the change check covers
  tracked and untracked files, HEAD, branch, stash, `.git/config` and `.git/hooks`, skips ignored files except
  listed paths (`.beads/` and test caches never count), and the orchestrator keeps the "before" picture itself.
  — confirmed by the user: "2A" (second clarification)
- C16. A yes in chat counts as a person's consent: the agent shows the risk statement as a decision request and
  grants consent (`consent <tool> --accept --risk-version N`) only after the user explicitly answers yes; instruction
  files forbid granting it otherwise, and "keep going" never counts. — confirmed by the user: "1B" (third
  clarification; option text: "a yes in chat counts")

- C17. Delivery scope after design gate occurrence 4 round 2: fix the snapshot's fail-closed handling (the one real
  blocker), the consent sample order and the snapshot instruction carriers; an `agy` path in `/update` is an edge case
  and a follow-up; don't overengineer. — confirmed by the user: "don't overengineer this. the only real blocker appears
  ti be the security issue - the others should be accepted (i.e. we should do them) except for #4 which is an edge
  case."

- C18. The read-only change check is one rule: the "before" picture is taken once and never replaced; a review counts
  only when a compare against it says unchanged; a real change fails the review and is shown to the user, never
  re-run; only a check error gets one re-run, against the original picture. — confirmed by the user: "A" (option
  text: "fix the rule once, as a whole")

- C19. The `claude` review read rule: allow the worktree only, rely on Claude Code's headless default to refuse
  outside reads (verified in WU1), and fall back to denying named secret folders if it does not. — confirmed by the
  user: "1A" (plan review gate round 3; option text: "use Claude Code's default limits, with a backstop")

## 10. Left to the builder

- The large-ignored-directory rule for the snapshot hash (listing vs content), within the behaviour in Part 1.
- The stream-json size threshold and parse; the `claude -p` error mapping details (from recorded envelopes).
- The exact `tools:` names for read-only `agy` agents (from the first work unit's runtime check, pinned by a test).
- The subagent marker for skipping `SessionStart` in subagents, and the "E" de-dup key (behaviour is fixed above).
- Wording of the always-on rule, wrapper skills and `antigravity-tools.md`, within the content listed.
- Work-unit split (suggested), each with the first failing test it starts from:
  - WU1 runtime checks + host resolver (`config`, `family`, `agy-range`, `reviewers` with `excluded`), snapshot,
    verdict schema — first red test: `test-host-routing.sh` "ANTIGRAVITY_AGENT and CLAUDECODE both set → antigravity".
  - WU2 `antigravity.sh` + models — "health with no `agy` on PATH → `unavailable`, `version:"not_installed"`".
  - WU3 `claude.sh` — "`env -i` keeps `USER` and drops `ANTHROPIC_API_KEY`" (argv/env log of the fake `claude`).
  - WU4 routing in SKILL.md/templates — "old `["codex","gemini","claude"]` config with `antigravity.enabled: true`
    routes to `antigravity` with a warning".
  - WU5 plugin packaging, generated agents/skills/rule — "no read-only original carries an `agy`-loadable model".
  - WU6 hooks — "`session-start.sh --antigravity` output parses as `{"injectSteps":[...]}` with no other keys".
  - WU7 setup/status/installer, consent + `ms-dkl.1` — "`consent <tool> --check` with no entry exits 1".
  - WU8 live proof script — "the script refuses to run when a `metaswarm` plugin is installed and `--replace` is
    absent".
  - WU9 documentation and release notes (C11) — "`tests/docs/test-docs-antigravity.sh`: every C11 doc mentions
    Antigravity".
  WU1's snapshot and verdict schema are used by WU2, WU3 and WU5.
