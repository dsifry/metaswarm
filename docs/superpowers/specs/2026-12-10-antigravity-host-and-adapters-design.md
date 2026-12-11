# Antigravity host, `agy` and `claude` adapters, and host-aware routing — design

- Issue: #137 (epic bead `ms-dkl`, child bug `ms-dkl.1`)
- Release: 0.99.3 (on `main`, untagged; the marketplace still lists 0.99.1)
- Date: 2026-12-10 (revision 2: 2026-12-11)
- Status: revision 2, after design review gate occurrence 1 (round 1 Clarify answered: "1B 2A", "12A")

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
  passing (warnings allowed only from an explicit allowlist), and the workflow works in a real `agy` session.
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
--model <id> --print-timeout <adapter timeout − 15 s> --disable-slash-commands --settings '<json>'`. No `--effort`,
no `-c`/`--conversation`, no `--add-dir`, no `--dangerously-skip-permissions`. Prompts over a size threshold go
through `--input-format stream-json --output-format stream-json` on stdin (builder: threshold and the final-event
parse). `--settings` JSON is built with `jq` from data, never by string interpolation. The first work unit verifies
that `agy` under this `env -i` picks the same login as an interactive run (the `claude` probes showed a dropped `USER`
silently switches logins).

**Implement (decision 1B: any shell command, an accepted and documented risk — see "Accepted risk" below).**
`--mode accept-edits --settings '{"permissions":{"allow":["command(*)"]}}'`, cwd = worktree. If the user sets
`adapters.antigravity.allowed_commands` (optional, unset by default), the allow list is built from it instead
(`command(<cmd>*)` per entry, built with `jq`; the exact `agy` wildcard syntax is verified in the first work unit).
A worktree snapshot is taken before the run (see "Worktree snapshot"); then the
existing commit + `verify_scope` path (always, as `gemini.sh` does), commit author
`Antigravity CLI <noreply@google.com>`, message `feat: antigravity implement (attempt N)`, commit only if changes
are staged (as `codex.sh`).

**Review.** `--mode accept-edits` (never the default `auto`, which wrote outside the workspace in probes) with
`--settings` denying every edit tool named in the test-pinned `agy` tool list (at least `write_file(*)`) and
`command(*)`, plus `--json-schema` for the verdict. The diff, test output and spec go in the prompt (as `gemini.sh`
does today), and the prompt states that shell and edit tools are unavailable. `structured_output` is copied into
`raw_log` unchanged. A worktree snapshot is taken before the run and compared after it; any difference is
`error_type:"scope_violation"` and the verdict is discarded.

**Worktree snapshot (shared helper `worktree_snapshot` in `_common.sh`).** Reviews run on uncommitted work, so the
tree is usually dirty before the reviewer starts; the check compares before with after, never "must be clean". The
snapshot records `git rev-parse HEAD`, the current branch (or detached state), `git stash list | wc -l`,
`git status --porcelain=v1 --ignored -z`, and a content hash of every modified, untracked and ignored file outside
`.git` (ignored directories that are large build outputs, e.g. `node_modules`, are hashed by listing, not content).
Any difference between the two snapshots is a change. The same helper is used by both adapters' review paths and by
the orchestrator's check after every read-only agent inside `agy` (Part 3 item 7).

**Success test (keyed on the deliverable).** Implement: exit 0, `status=="SUCCESS"`, non-empty `response`, and
`verify_scope` passes; denied actions are recorded in the envelope's `warnings` and `raw_log`, and make the run fail
(`permission_denied`) only when the run produced no change. Review: exit 0, `status=="SUCCESS"`,
`structured_output` present and schema-valid, and the snapshot unchanged; denied actions are recorded, not fatal.
Otherwise `emit_error` with:

| Signal | `error_type` |
|---|---|
| exit 3 or `finished_reason=="print_timeout"`, or 124 from `safe_invoke` | `timeout` |
| exit 127 | `tool_not_installed` |
| exit 2 | `usage_error` (new) |
| non-empty `denied_actions` | `permission_denied` (new) |
| `error` matches auth/sign in | `auth_expired` |
| `error` matches quota / `NON_RETRYABLE_QUOTA_EXCEEDED` / rate | `rate_limited` |
| `error` matches "invalid model selection" | `model_unavailable` (new) |
| empty `response`, exit 0 | `empty_response` (new) |
| snapshot changed during review, or `verify_scope` reverts during implement | `scope_violation` (new) |
| adapter of the host's own family called | `same_family` (new) |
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
| `model_unavailable` | retry once with the fallback tier |
| `empty_response` | retry once, then skip |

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
`gemini-4-neon-high`. A user's `antigravity:` key, when present, wins. Before invoking, the adapter checks the chosen
id against `agy models` (cached per day under `$HOME/.cache/metaswarm/`) and applies the "best listed tier"
fallback below at run time, so C3 holds for existing and new configs alike.

Fallback: `metaswarm-agents.sh antigravity-models` lists `agy models` ids; `refresh-antigravity [--if-template]` and
`stale-antigravity` mirror the Codex mechanism (`bin/metaswarm-agents.sh` 295-481): a pinned id not in the list is
replaced by the best listed tier in the order Carbon > Neon > Hydrogen at the same or nearest lower effort. Any id
starting `claude-` is rejected for the `antigravity:` key (validation error). Setup and update run the refresh as
they do for Codex.

**`gemini.sh` deprecation.** `gemini.sh` prints one stderr line on every call ("gemini.sh is deprecated for consumer
plans: set adapters.antigravity.enabled: true in .metaswarm/external-tools.yaml and see docs/README.antigravity.md")
and otherwise behaves as today. `templates/external-tools.yaml` gains an
`adapters.antigravity` block; `adapters.gemini` stays, `enabled: false` by default in the template.

### Part 2 — `claude` adapter (`skills/external-tools/adapters/claude.sh`)

**Common invocation.** cwd = worktree; `env -i HOME="$HOME" PATH="$PATH" USER="$USER"
CLAUDE_CODE_DISABLE_CLAUDE_MDS=1 CLAUDE_CODE_DISABLE_AUTO_MEMORY=1 claude -p --output-format json
--setting-sources= --strict-mcp-config --no-session-persistence --model <m>` with the prompt on stdin.
`ANTHROPIC_API_KEY` is never forwarded.

**Implement (decision 1B).** `--permission-mode acceptEdits --allowedTools "Bash,Read,Grep,Glob,Edit,Write"` (any
shell command; the same accepted risk as `agy`). If `adapters.claude.allowed_commands` is set (optional, unset by
default), `Bash` is replaced by `Bash(<cmd>*)` per entry, built as argv elements, never interpolated. Worktree
snapshot before; then commit + `verify_scope`, author `Claude Code <noreply@anthropic.com>`.

**Review.** `--tools "Read,Grep,Glob"`, diff and test output in the prompt, worktree snapshot compared before/after.

**Success test (keyed on the deliverable).** exit 0, `is_error==false`, a non-empty `result`; implement also needs
`verify_scope` to pass, review a parseable verdict and an unchanged snapshot. `permission_denials` are recorded in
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
- metaswarm detects changes inside the worktree (snapshot, `verify_scope`) and HEAD or branch moves, but cannot see
  effects outside the worktree.
- What limits it: both adapters ship disabled (C10) and are enabled per project; `env -i` passes only `HOME`, `PATH`,
  `USER`, `LANG`, `TMPDIR` (no API keys or tokens from the environment); reviewers through adapters never get a shell
  or edit tools; and `adapters.<tool>.allowed_commands` lets a user narrow the shell to a list.
- Host detection steers routing only. It is never a security control (environment variables are trivially set).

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
     write tools (decision 10A). Because a shell can still write, the orchestrator takes a worktree snapshot (Part 1
     helper, run as `metaswarm-agents.sh snapshot` so the orchestrator can call it from `run_command`) before each
     read-only agent and compares after it returns; any change — files, ignored files, HEAD, branch or stash — fails
     that review (`scope_violation`) and is reported, never counted (C9's "any change", implemented without a
     clean-tree assumption). The exact names are taken from a runtime check in the first work unit (the spike showed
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
   `AGENTS.md` (it does not replace the Codex content), and the `AGENTS.md` template names no host (Part 4).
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
  `metaswarm-host.sh reviewers [--config <path>]` prints the resolved, ordered list of usable reviewer/coder adapters
  for this host (applying same-family refusal, `enabled` flags and the `claude`/`host` alias), so C10 routing is
  tested in code, not by reading SKILL.md. Adapters gain a `--host` flag in `parse_args`, passed through to the
  resolver.
- **Family map**: `claude` → anthropic, `codex` → openai, `antigravity` → google, `gemini` → google.
- **Rules**: an adapter whose family equals the host's reports `unavailable` ("same family as host") in health and
  refuses `implement`/`review` with `error_type:"same_family"`. Cross-model review picks from adapters of other
  families in `escalation_order`. When none is available the orchestrator says so in its report
  ("cross-model review unavailable: no other family") and falls back to the host's own reviewers; it never labels
  that as cross-model.
- **`escalation_order`**: gains a `host` token (the orchestrating CLI's own subagents). `claude` stays accepted as an
  alias: it means `host` under a Claude host and the `claude` adapter elsewhere. Template:
  `["codex","antigravity","host"]` with `claude` documented.
- **Defaults (decision 11A)**: the template ships `adapters.antigravity.enabled: false` and
  `adapters.claude.enabled: false`. `claude` in `escalation_order` means the `claude` adapter only when
  `adapters.claude.enabled: true`; otherwise it means `host`, so an existing config never starts spending the
  Claude subscription on its own. `/update` never rewrites `.metaswarm/external-tools.yaml`; it prints one line
  naming the new adapters and how to enable them. `/setup` asks (a decision request) when it finds `agy` or `claude`
  installed and logged in.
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
- **Worktree snapshot**: a pre-dirty tree with no change passes; each of a file edit, a new untracked file, a write
  to an ignored file, `git checkout <other>`, `git commit`, `git stash` and a branch switch is detected.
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
  runs a short session checking the hook, rule, a wrapper skill, `/setup`'s plugin-root resolution, a read-only
  reviewer refusing a write, and `metaswarm-agents.sh` via `command -v`; runs `antigravity.sh
  health|implement|review` and `claude.sh health|implement|review` against a scratch repo on `/Volumes/Mini`;
  checks `metaswarm-host.sh` inside a real `agy` session and, when `codex` is installed, inside `codex exec`
  (confirming the Codex signal); uninstalls; prints a pass/fail table. Before replacing anything it records the
  `agy plugin list --json` entry, restores it from an `EXIT`/`INT` trap, and on failure prints the manual restore
  command. Its output is pasted into the PR.

## 8. Rollout and release

- One branch `feat/137-antigravity-host`, one PR. If runtime checks in the first work unit find a blocker in Part 3,
  the user is offered moving Part 3 to 0.99.4 (decision request), with Parts 1, 2 and 4 shipping in 0.99.3.
- **Failure criteria.** Any row of the live proof that fails blocks the tag. The user then gets a decision request:
  fix and re-prove, or move the failing part (Part 1, 2, 3 or 4) to 0.99.4 with its docs; nothing ships unproven.
- **Documentation (C11)** is its own work unit, reviewed like code: the github.io page `docs/index.html`, README,
  INSTALL, GETTING_STARTED, USAGE, `templates/external-tools-setup.md`, new `docs/README.antigravity.md` (install,
  host detection, adapters, the accepted risk, the `brain/` conversation history and how to clear it), the "Who uses
  what" table, and an "Upgrading to 0.99.3" section (Gemini CLI → `agy`, `escalation_order` and the `claude`/`host`
  alias, adapters off by default and how to enable them). The CHANGELOG 0.99.3 entry and the `/update` notice link
  to it. The user reviews a screenshot of the site page before the tag.
- **Breaking or visible changes (for the CHANGELOG):** the template `escalation_order` becomes
  `["codex","antigravity","host"]`; `adapters.gemini` disabled in the template; `gemini.sh` prints a deprecation line
  on stderr; the five oversized skills gain a first line for all hosts; `session-start.sh` auto-detection no longer
  takes a bare `PLUGIN_ROOT` as Codex when `--antigravity` is passed; new `error_type` values and optional health
  keys `reason`/`warnings`.

**Risks**

| Risk | Mitigation | Work unit |
|---|---|---|
| `agy` changes headless flags or JSON weekly | minimum version in health, recorded envelopes, live proof before tag | WU2, WU8 |
| Coding adapters run any command (accepted, C12) | off by default, `/setup` states the risk, optional `allowed_commands`, docs | WU2, WU3, WU9 |
| Codex host signal unverified | verified in WU1 and in the live proof; `unknown` warns | WU1, WU8 |
| `claude -p` subscription policy changes (`--bare` default) | health warning outside the tested range | WU3 |
| Read-only agent in `agy` changes the tree through its shell | before/after snapshot, review discarded | WU1, WU5 |
| `agy` login selection under `env -i` | verified in WU1 | WU1 |
- After merge (only when the user asks): tag `v0.99.3`, GitHub release, bump `dsifry/metaswarm-marketplace`.

## 9. Assumption ledger

### Assumptions (unconfirmed)

- A2. Review through either adapter has no shell and no edit tools (`agy`: `--mode accept-edits` plus deny rules;
  `claude`: `--tools "Read,Grep,Glob"`), gets the diff and test output in the prompt, and succeeds on its verdict;
  denials are recorded, not fatal. — source: agent-proposed (revised after design gate round 1)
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
- A18. The worktree snapshot (HEAD, branch, stash count, porcelain with ignored files, content hashes) is the single
  change check for adapter reviews and read-only `agy` agents. — source: agent-proposed (design gate round 1)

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

## 10. Left to the builder

- The large-ignored-directory rule for the snapshot hash (listing vs content), within the behaviour in Part 1.
- The stream-json size threshold and parse; the `claude -p` error mapping details (from recorded envelopes).
- The exact `tools:` names for read-only `agy` agents (from the first work unit's runtime check, pinned by a test).
- The subagent marker for skipping `SessionStart` in subagents, and the "E" de-dup key (behaviour is fixed above).
- Wording of the always-on rule, wrapper skills and `antigravity-tools.md`, within the content listed.
- Work-unit split (suggested: WU1 runtime checks + host resolver; WU2 `antigravity.sh` + models; WU3 `claude.sh`;
  WU4 routing in SKILL.md/templates; WU5 plugin packaging, generated agents/skills/rule; WU6 hooks; WU7 setup/status/
  installer + `ms-dkl.1`; WU8 live proof script; WU9 documentation pass and release notes (C11)).
