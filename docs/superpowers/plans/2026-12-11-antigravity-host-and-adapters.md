# Antigravity host, `agy` and `claude` adapters, and host-aware routing Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking. (In this repo the user picks the execution method; see CLAUDE.md "Execution Method Choice".)

**Goal:** Ship metaswarm 0.99.3 with a native Antigravity (`agy`) plugin, two new external-tools adapters (`antigravity.sh`, `claude.sh`) that fail closed, and host-aware cross-model routing owned by one resolver (`bin/metaswarm-host.sh`).

**Architecture:** Two new shell tools in `bin/` own every shared rule: `metaswarm-host.sh` (host detection, family map, version ranges, the only `external-tools.yaml` reader, per-user consent, `reviewers` routing) and `metaswarm-snapshot.sh` (the read-only change check). Adapters in `skills/external-tools/adapters/` call them through one lookup helper in `_common.sh` and never copy their values; dependencies run one way (adapters → `bin/`). The `agy` plugin (manifest, root `hooks.json`/`rules.json`/`agents.json`, generated rule, wrapper skills and agents under `antigravity/`) is generated and drift-checked by `lib/sync-resources.js`.

**Tech Stack:** Bash 3.2-compatible shell, `jq` (required by the new adapters and the two `bin/` tools), Node.js ≥ 18 for `lib/` (≥ 22.8 for the coverage gate), `git`, `agy` ≥ 1.5.22 (tested 1.5.28), Claude Code ≥ 2.1.302 (tested 2.1.345).

**Spec:** `docs/superpowers/specs/2026-12-10-antigravity-host-and-adapters-design.md` (revision 8). Confirmed decisions C1-C18 are not reopened here. Section references below ("Part 1", "§7") point into that file.

## Global Constraints

- TDD in every task: red test, watch it fail, minimal code, green, commit. Never `--no-verify`. Never commit `.goodtogo`.
- Full-suite command (there is no `npm test` script in `package.json`; this is the `.coverage-thresholds.json` enforcement command and the blocking gate): `bash -c "$(jq -r .enforcement.command .coverage-thresholds.json)"` — written **FULL** below. It runs every `tests/*/test-*.sh`, `tests/lib/coverage-gate.sh` and `node lib/sync-resources.js --check`.
- Mirrors are generated: `bin/*` → `skills/setup/bin/`, `templates/*` → `skills/setup/templates/`, `commands/*.md` → `.claude/commands/`, `guides/*`/`rubrics/*` → per-skill copies, `commands/metaswarm/*.toml` from `TOML_COMMAND_MAP`, and (new) everything under `antigravity/`. Edit sources only, then `node lib/sync-resources.js --sync`; any task touching a source with a mirror ends with `node lib/sync-resources.js --check` → `All resources are in sync.`
- New suites live under `tests/external-tools/`, `tests/antigravity/`, `tests/docs/` and are named `test-*.sh` (enforcement glob `tests/*/test-*.sh`). Shared helpers go in `tests/external-tools/helpers.sh` (not matched by the glob). Each suite follows the `tests/agents/test-adapter-models.sh` pattern: `pass`/`fail`/`check`, `DONE` guard in the `EXIT` trap, fake binaries in a temp `PATH` dir that log argv and env and replay fixtures chosen by an env variable.
- **Host-neutral test rule:** every new and touched adapter/routing/hook suite sources `helpers.sh` and calls `ms_neutral_env`, which unsets `ANTIGRAVITY_*`, `CLAUDECODE`, `CLAUDE_CODE_*`, `CODEX_*` (except a `CODEX_HOME` the suite sets itself), `METASWARM_HOST`, `METASWARM_ADAPTER_RUN`, and sets `HOME`, `XDG_CONFIG_HOME` and `XDG_STATE_HOME` to fresh `mktemp -d` dirs, so consent files and session logs never touch the real home. Adapter calls pass `--host` explicitly. File-mode assertions use the portable `file_mode <path>` helper in `helpers.sh` (`stat -f %Lp` on BSD/macOS, `stat -c %a` on GNU), never a bare `stat`.
- `git` ≥ 2.31 (for `git rev-parse --path-format=absolute --git-common-dir`); `metaswarm-host.sh` exits 2 with "git 2.31 or newer is required" on older git.
- Scratch work (probe repos, `agy` conversations, live proof repos) goes under `/Volumes/Mini/metaswarm-137/`, never the main disk.
- `agy` is never run with `--dangerously-skip-permissions`, never with `--effort`, never in the default `auto` mode for implement or review; permissions come from `--settings` JSON built with `jq`.
- Version floors and ranges (owned by `bin/metaswarm-host.sh` only): `agy` min `1.5.22`, tested max minor `1.5`; Claude Code min `2.1.302`, tested max minor `2.1`. Risk statement version `1`.
- Family map (owned by `bin/metaswarm-host.sh` only): `claude`→`anthropic`, `codex`→`openai`, `antigravity`→`google`, `gemini`→`google`; host `unknown` → family `anthropic` plus the warning "metaswarm could not detect its host; set METASWARM_HOST or pass --host (claude|codex|antigravity|gemini)".
- Model ids passed to `--model` match `^[A-Za-z0-9][A-Za-z0-9._-]*$`; `antigravity` ids starting `claude-` are rejected.
- Adapter `env -i` allowlist: `HOME PATH USER LANG TMPDIR METASWARM_ADAPTER_RUN=1`, plus `HTTPS_PROXY HTTP_PROXY NO_PROXY SSL_CERT_FILE NODE_EXTRA_CA_CERTS` only when set in the caller. `ANTHROPIC_API_KEY` is never forwarded. `claude` also gets `CLAUDE_CODE_DISABLE_CLAUDE_MDS=1 CLAUDE_CODE_DISABLE_AUTO_MEMORY=1`.
- Every prompt sent by `antigravity.sh`/`claude.sh` starts with the marker line `[metaswarm adapter run: do not orchestrate]`.
- `codex.sh` and `gemini.sh` keep today's implement/review behaviour and classification; their only changes are listed in Task 5. Their pre-existing scope defect is `ms-3jw`, not fixed here.
- **Confirmed by the user ("1A", 2026-12-11): `templates/models.yaml` does NOT gain `antigravity:` keys** (deviation from design Part 1 "Models", which adds them). Reason: metaswarm parsers up to 0.99.2, including marketplace 0.99.1, exit 2 on an unknown host key, so a template key would break mixed-version teams on first copy. The parser in `bin/metaswarm-agents.sh` still accepts a user-added `antigravity:` key; `antigravity.sh`'s built-in role → tier map is the default; the drift test compares the built-in map with the tier table in `skills/external-tools/SKILL.md` instead of the template.
- **Plan decision (single owner):** the Claude Code version range lives beside the `agy` range in `bin/metaswarm-host.sh` (`claude-range` subcommand, same shape as `agy-range`), because `reviewers` needs it for `not_ready` and the design forbids copies.
- **Plan decision (review minor):** `reviewers` derives `not_ready` from cheap checks only (binary on `PATH`, version in range, `jq` present); it never runs adapter `health`.
- Messages that name a metaswarm command print its absolute path (the resolver's own physical path), never a bare name.

## Review Focus

- A user whose worktree path, repo path or `allowed_commands` entry contains spaces, quotes, `;`, `$()` or a colon: config reads, `--settings` JSON, consent keys and argv stay intact and nothing extra runs (owned by Tasks 2, 3, 6, 7: "hostile strings" rows added there).
- A repo where the reviewer starts on an already dirty tree with untracked files, a stash and a linked worktree: the review passes when nothing changes and fails on any change (Task 4 "pre-dirty linked worktree" row).
- `agy` or `claude` newer than tested (a weekly `agy` release, a 2.2 Claude Code): health says `ready` with a warning, review refuses `unpinned_tools` for `agy` only, implement still runs (Task 6/7 "newer minor" rows).
- A user running the suites or the adapters from inside Claude Code, Codex or `agy` (leaking `CLAUDECODE`, `CODEX_*`, `ANTIGRAVITY_*`): results do not depend on the launching CLI (host-neutral rule; Task 5 also converts `tests/agents/test-adapter-models.sh`).
- A user whose `~/.claude/sessions` already exists with mode 755 from an older metaswarm: the first log write tightens it to 700 and new files are 600 (Task 5 "existing log dir" row).

---

## File map

| Path | Task | Responsibility |
|---|---|---|
| `tests/external-tools/fixtures/agy/*`, `tests/external-tools/fixtures/claude/*` | 1 | Recorded envelopes and hook inputs |
| `tests/external-tools/fixtures/agy/runtime-findings.json` | 1 | Runtime facts later suites branch on |
| `tests/external-tools/helpers.sh` | 1 | `ms_neutral_env`, fake-binary builders, `findings <jq-path>` |
| `bin/metaswarm-host.sh` | 2, 3 | Host, family, ranges, config reader, consent, reviewers |
| `bin/metaswarm-snapshot.sh` | 4 | Read-only change check |
| `skills/external-tools/review-verdict.schema.json` | 4 | Shared verdict schema |
| `skills/external-tools/adapters/_common.sh` | 5 | Lookup helper, envelope extension, logs, same-family, base-relative scope check |
| `skills/external-tools/adapters/antigravity.sh` | 6 | `agy` adapter |
| `bin/metaswarm-agents.sh` | 6 | `antigravity:` key, `antigravity-models`, `refresh-antigravity`, `stale-antigravity` |
| `skills/external-tools/adapters/claude.sh` | 7 | `claude -p` adapter |
| `skills/external-tools/SKILL.md`, `templates/external-tools.yaml`, `commands/external-tools-health.md`, `commands/update.md` | 8 | Routing docs, template, health, update notice |
| `lib/sync-resources.js` | 9, 10, 12 | Generators and drift checks |
| `.antigravity-plugin/plugin.json`, `agents.json`, `antigravity/agents/*` | 9 | Manifest, generated agents |
| `rules.json`, `antigravity/rules/metaswarm.md`, `antigravity/skills/*`, `templates/antigravity-rule-head.md`, `skills/start/references/antigravity-tools.md` | 10 | Rule, wrapper skills, guard lines |
| `hooks.json` (root), `hooks/session-start.sh`, `hooks/explain-waiting.sh` | 11 | `agy` hooks |
| `lib/platform-detect.js`, `cli/metaswarm.js`, `lib/setup-mandatory-files.sh`, `skills/setup/SKILL.md`, `skills/status/SKILL.md`, templates | 12 | Setup, status, installer, consent wiring, `ms-dkl.1` |
| `tests/live/prove-antigravity.sh` | 13 | Release-gate live proof |
| Docs (C11) | 14 | Documentation and release notes |

## Task order and dependencies

```
T1 (WU1a probes) ──┬─> T2 (WU1b resolver+config) ──> T3 (WU1b consent+reviewers) ──┐
                   └─> T4 (WU1b snapshot+schema; needs T2 config) ─────────────────┤
                                                                                   v
                                    T5 (WU2a _common.sh + old adapters; needs T2,T3,T4)
                                      ├─> T6 (WU2b antigravity.sh + models)
                                      └─> T7 (WU3 claude.sh; after T6, which owns the shared contract-loop test edits)
T8 (WU4 routing docs; needs T3, T6, T7)
T9 (WU5a manifest + agents; needs T1)  ∥  T11 (WU6 hooks; needs T1)
T10 (WU5b rule + wrappers + guard lines; needs T4, T9)
T12 (WU7 setup/status/installer/consent wiring; needs T3, T8, T10, T11)
T13 (WU8 live proof; needs all of T1-T12)
T14 (WU9 docs; needs T8, T12; may run beside T13)
```

T6 then T7 run in sequence (T6 adds both adapters to the contract loops in `tests/agents/test-review-iteration-policy.sh` and `tests/agents/test-clarify-rule.sh`). T8, T9, T10 and T12 all edit `lib/sync-resources.js`: run them one after another on the same branch, never in parallel worktrees.

**Security-boundary tasks (route to the security-coder):** T2 (config reader, `env`-free parsing), T3 (consent, reviewers' allow decisions), T4 (snapshot), T5 (scope check, log permissions, same-family and fail-closed lookup), T6 (`agy` allow lists, `env -i`, review tool control), T7 (`claude` allow lists, read-path rules, `env -i`), T12 (consent granted only after an explicit yes). T10 carries the read-only agent `tools:` list and bracket instructions; route it to the security-coder too if the orchestrator treats instruction carriers as boundaries.

---

### Task 1 (WU1a): Runtime probes and recorded fixtures

Manual/live steps run against the real `agy` 1.5.28, `claude` and (if installed) `codex` on this machine; the deliverable is data plus one validation suite. No product code.

**Files:**
- Create: `tests/external-tools/fixtures/agy/runtime-findings.json`
- Create: `tests/external-tools/fixtures/agy/` envelopes: `success.json`, `denied.json`, `model-error.json`, `auth-error.json`, `print-timeout.stderr` (+ `print-timeout.exit` containing `3`), `flag-misuse.stderr` (exit 2), `empty-response.json`, `usage-ok.json`, `usage-signed-out.json`, `models.txt`, `stream-success.jsonl`, `review-success.json` (with `structured_output`), `hook-sessionstart.json`, `hook-sessionstart-subagent.json`, `hook-preinvocation.json`, `hook-preinvocation-subagent.json`, `hook-preinvocation-wake.json`
- Create: `tests/external-tools/fixtures/claude/` envelopes: `success.json`, `review-success.json`, `denied.json`, one `error-<error_type>.json` per mapped type, `auth-status-in.json`, `auth-status-out.json`
- Create: `tests/external-tools/helpers.sh`
- Modify: `tests/commands/test-command-sources.sh:144-158` and `tests/agents/test-design-gate-reviewers.sh:253-259` — add `':!docs/superpowers/'` to both exclude lists (design and plan docs are historical records like `docs/plans/`; today they name `bin/metaswarm-host.sh`/`metaswarm-snapshot.sh` before they exist and quote the old reviewer wording, so **FULL** is red on this branch before T1 starts). Row: **FULL** exits 0 after this edit, before any other T1 work.
- Test: `tests/external-tools/test-runtime-findings.sh`

**Interfaces:**
- Produces `runtime-findings.json`, read by T4-T13 through `findings <jq-path>` in `helpers.sh` and by the adapters at build time (values copied into code are pinned by tests that compare against this file):
  ```json
  {"agy_version":"1.5.28","claude_version":"2.1.345","recorded":"YYYY-MM-DD",
   "plugin_json_skills_array":true,"skills_fallback":"<path or null>",
   "agents_json_registers_dir":true,"agents_fallback":"<path or null>",
   "isolation":{"mechanism":"<flag|settings-key|null>","disables":["plugins","hooks","rules","mcp"]},
   "mcp_disable":"<settings key or null>",
   "adapter_env_reaches":{"hooks":false,"run_command":true},
   "hook_inputs":{"sessionstart_keys":[],"preinvocation_keys":[],"subagent_marker":"<jq boolean expr>","e_dedup_key":"<jq expr>","prompt_field":{"sessionstart":null,"preinvocation":"lastUserInput"}},
   "review_tool_control":"allowlist | registry_command:<cmd> | none",
   "review_read_tools":["read_file","..."],"local_only_notes":{"<tool>":"<why it is local>"},
   "review_path_rules":true,
   "readonly_agent_tools":["read_file","run_command","..."],"omitted_tools_means":"inherit|none",
   "allow_wildcard_syntax":"command(<cmd>*)","agy_allow_blocks_chaining":false,"claude_bash_pattern_blocks_chaining":false,
   "claude_outside_read_blocked":true,"claude_verdict_path":".structured_output",
   "prompt_transport":"stdin_stream_json | argv","stdin_message_template":"<jq expr building one NDJSON user message from $prompt>","print_timeout_format":"<n>s","stdin_invocation":["-p","..."],"argv_threshold_bytes":0,
   "env_i_same_login":{"agy":true,"claude":true},
   "agy_command_timeout_seconds":0,
   "host_signals":{"codex":["CODEX_THREAD_ID"],"gemini":null},
   "codex_sandbox_network":"<text>",
   "other_loaders_ignore_root_json":{"codex":true,"cursor":true,"opencode":true,"claude":true,"gemini":true}}
  ```
- Produces `helpers.sh`: `ms_neutral_env`, `findings <jq-path>` (prints `jq -r` of the findings file), `make_fake_agy <dir>` and `make_fake_claude <dir>` (fakes that append argv to `$FAKE_LOG/<name>.argv`, `env` to `.env`, stdin to `.stdin`, and replay `$FAKE_AGY_CASE`/`$FAKE_CLAUDE_CASE` fixtures with the fixture's exit code; `--version` prints `$FAKE_AGY_VERSION` / `$FAKE_CLAUDE_VERSION`; `agy usage --json`, `agy models`, `claude auth status` replay their fixtures; `$FAKE_AGY_TOUCH` / `$FAKE_AGY_COMMIT` make the fake write or commit files in cwd to simulate an agent; the fake exits 2 on a unitless `--print-timeout`, and when `--input-format stream-json` is present it exits 2 unless every stdin line parses as JSON), `new_repo` (temp git repo with one commit), `file_mode <path>` (portable octal mode, see Global Constraints).

- [ ] **Step 1: Write the failing test** `tests/external-tools/test-runtime-findings.sh`

  Assertions: the findings file parses with `jq`; every top-level key above exists; `review_tool_control` matches `^(allowlist|registry_command:.+|none)$`; `prompt_transport` ∈ {`stdin_stream_json`,`argv`}; no name in `review_read_tools` or `readonly_agent_tools` matches `url|fetch|web|search_web|browser|http|mcp` unless it has a `local_only_notes` entry, and `review_read_tools` contains no `command|shell` name at all; every fixture under `fixtures/agy` and `fixtures/claude` parses (`.json` with `jq`, `.jsonl` line by line); no fixture contains an email (`[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[a-z]{2,}` except `noreply@`), `sk-ant-`, or a path under the recording user's home; every synthesized fixture carries `"_synthesized": true`.

- [ ] **Step 2: Run it to verify it fails**

  Run: `bash tests/external-tools/test-runtime-findings.sh`
  Expected: FAIL (findings file missing).

- [ ] **Step 3: Run the probes (live, scratch under `/Volumes/Mini/metaswarm-137/probes/`) and record each answer in `runtime-findings.json`**

  One probe per key; record raw output under the scratch dir, then scrub and copy the envelope into fixtures:
  1. Plugin loading: install a copy of the repo with a draft `.antigravity-plugin/plugin.json` whose `skills` is an array `["./skills/","./antigravity/skills/"]` and a root `agents.json` pointing at `antigravity/agents/`; check `agy plugin validate --json` and a session listing; record `plugin_json_skills_array`, `agents_json_registers_dir` and a fallback location for each.
  2. Isolation: look for a flag or `--settings` key that disables plugins, hooks, rules and MCP for one `-p` run; record `isolation` and `mcp_disable`. Check whether `METASWARM_ADAPTER_RUN=1` passed through `env -i` reaches a hook process and the agent's `run_command`.
  3. Hook inputs: capture stdin of `SessionStart` (main, subagent) and `PreInvocation` (turn start, wake after subagent replies, subagent); record keys, a subagent marker expression and an "E" de-dup key expression; save them as `hook-*.json`.
  4. Review tool control: does `--settings` support deny-by-default with an allow list? If not, is there a command that lists the run's tool registry? Record `review_tool_control`, the local read-only tool names (`review_read_tools`) and whether path patterns restrict reads (`review_path_rules`).
  5. Read-only agents: an agent with `tools: [<read tools>, run_command]` can read and run a shell but not edit; record `readonly_agent_tools` and what omitting `tools:` means.
  6. Allow syntax: exact wildcard for `command(...)`; whether `command(npm test*)` matches `npm test; curl x`, `npm test && x`, `npm test $(x)` (`agy_allow_blocks_chaining`); same for `claude --allowedTools "Bash(npm test*)"` (`claude_bash_pattern_blocks_chaining`).
  7. `claude` review reads (user answer "1A", plan gate round 3): with only an allow rule for `Read(<worktree>/**)` (no `~/**` deny; in Claude Code a deny always beats an allow), a worktree under a scratch `HOME`, and `-p` (no one to approve prompts), record `claude_outside_read_blocked` (true when a read of `$HOME/secret.txt` outside the worktree is refused and a read inside succeeds) and where `--json-schema` output lands (`claude_verdict_path`).
  8. Prompt transport: does `agy -p` with `--input-format stream-json --output-format stream-json` accept every prompt on stdin? Record `prompt_transport`, the exact argv (`stdin_invocation`), the `jq` expression that builds the NDJSON user message (`stdin_message_template`), and, if argv is used, the size threshold.
  9. Login under `env -i` (the allowlist in Global Constraints): same account as an interactive run for `agy` and `claude` (`env_i_same_login`). Compare by a non-identifying field (plan tier or expiry), never record the email.
  10. `agy` `run_command` timeout (`agy_command_timeout_seconds`); Codex sandbox and network behaviour for a nested adapter call (`codex_sandbox_network`).
  11. Host signals: which of `CODEX_THREAD_ID`, `CODEX_CI`, `CODEX_SANDBOX`, `CODEX_SANDBOX_NETWORK_DISABLED` a `codex exec` shell sees; whether the Gemini CLI exports one (skip with `null` if `gemini` is absent).
  12. Other loaders: read `.codex-plugin/plugin.json`, `.cursor-plugin/README.md`, `.opencode/README.md` and the loaders they describe; for Codex also install from the branch checkout and confirm no root `hooks.json`/`agents.json`/`rules.json` content loads. Also confirm Claude Code (`.claude-plugin`, `claude --plugin-dir <checkout>`) and the Gemini CLI extension (if `gemini` is installed, else from its docs) load nothing from root `hooks.json`/`agents.json`/`rules.json` or `antigravity/`. Record `other_loaders_ignore_root_json` (keys `codex`, `cursor`, `opencode`, `claude`, `gemini`).
  13. Record envelopes for each fixture name above (provoke where possible: bad model id, signed-out `HOME`, `--print-timeout 1s` (record the accepted duration format as `print_timeout_format`, e.g. `"<n>s"`), a flag after `-p` with no value, a denied write); synthesize only what cannot be provoked and mark it.

- [ ] **Step 4: Stop conditions.** If `review_tool_control` is `none`, or probe 1/3/5 shows a blocker for Part 3, stop and report to the orchestrator as a Clarify stop (design §8 decision request: move the affected part to 0.99.4). Do not continue to Step 5.

- [ ] **Step 5: Write `helpers.sh`, run the suite**

  Run: `bash tests/external-tools/test-runtime-findings.sh` → all PASS. Then **FULL** → exit 0.

- [ ] **Step 6: Commit**

  ```bash
  git add tests/external-tools/
  git commit -m "test: record agy and claude runtime findings and fixtures (#137)"
  ```

---

### Task 2 (WU1b-i): Host resolver, family, version ranges and config reader — security boundary

**Files:**
- Create: `bin/metaswarm-host.sh` (mirrored to `skills/setup/bin/metaswarm-host.sh` by `buildDirSync('bin', …)`, `lib/sync-resources.js:196`)
- Test: `tests/external-tools/test-host-routing.sh` (this task owns sections "resolve", "family", "ranges", "config"; T3 appends "consent" and "reviewers")

**Interfaces:**
- Consumes: `runtime-findings.json` `.host_signals` (T1) to choose the Codex/Gemini env signals.
- Produces (every subcommand accepts the global option `--host H` anywhere before or after the subcommand; every subcommand prints exactly one JSON line; exit 0 = yes/ok, 1 = no, 2 = usage or read error):
  - `metaswarm-host.sh [--host H]` → `{"host":"antigravity|claude|codex|gemini|unknown","family":"google|anthropic|openai","source":"env:ANTIGRAVITY_AGENT|flag|env:METASWARM_HOST|env:CODEX|env:GEMINI|env:CLAUDECODE|none","warnings":[...]}`. Order: `ANTIGRAVITY_AGENT` set → `antigravity` (warning when `--host`/`METASWARM_HOST` named something else: "ANTIGRAVITY_AGENT overrides --host codex"); `--host`; `METASWARM_HOST` (invalid value → warning, continue); the Codex signals from findings → `codex`; a verified Gemini signal → `gemini`; `CLAUDECODE=1` → `claude`; else `unknown` + the unknown warning. Invalid `--host` → exit 2 with usage.
  - `family <tool>` → `{"tool","family"}`; unknown tool → exit 2.
  - `agy-range` → `{"min":"1.5.22","max_minor":"1.5","installed":"<ver>|null","in_range":bool}`; exit 1 when not installed, below min, or minor above `1.5`.
  - `claude-range` → same shape with `"min":"2.1.302","max_minor":"2.1"`.
  - `config <key> [--config <path>]` → `{"key","value"}`; keys allowed: `adapters.<codex|gemini|antigravity|claude>.enabled|timeout_seconds|allowed_commands`, `escalation_order` (reads `routing.escalation_order`), `snapshot.watch_ignored`, `snapshot.exempt`. Default path `$(git rev-parse --show-toplevel)/.metaswarm/external-tools.yaml`. The allowlist restricts the *requested* `<key>` argument only: a requested key outside it exits 2; every other key in the file (`sandbox`, `auth_env_var`, `routing.default_implementer`, `budget.*`, anything else) is ignored. Absent file or key → `value: null`, exit 0. Accepts block maps, YAML flow lists `["a", "b"]`, block lists `- a`, single/double-quoted and plain scalars, `#` comment lines; a trailing ` # comment` is stripped from an unquoted scalar, while a `#` inside quotes is kept; `true/false` → JSON booleans, integers → numbers. Whole-file rejects (exit 2, wherever they appear): anchors/aliases (`&`, `*`), block scalars (`|`, `>`), tabs, a repeated key in the same map, an unterminated quote. Values are emitted with `jq --arg`, never evaluated.
  - Shell constants (single owner): `AGY_MIN=1.5.22 AGY_MAX_MINOR=1.5 CLAUDE_MIN=2.1.302 CLAUDE_MAX_MINOR=2.1 RISK_VERSION=1`; family map as in Global Constraints.
  - Requires `jq`; without it every subcommand exits 2 with "jq not found".

- [ ] **Step 1: Write the failing test** (first red test named in design §10)

  ```bash
  # resolve
  out="$(ANTIGRAVITY_AGENT=1 CLAUDECODE=1 bash "$HOSTSH")"
  [ "$(jq -r .host <<<"$out")" = antigravity ] && [ "$(jq -r .source <<<"$out")" = env:ANTIGRAVITY_AGENT ]
  check "ANTIGRAVITY_AGENT and CLAUDECODE both set → antigravity" $?
  ```
  Further rows in the same section: `ANTIGRAVITY_AGENT=1 --host codex` → antigravity + warning containing `overrides`; `--host bogus` → exit 2; `METASWARM_HOST=bogus CLAUDECODE=1` → claude + warning; `--host gemini` → family google; each Codex signal from findings → codex; nothing set → `unknown`, family `anthropic`, the exact unknown warning; `--host` accepted after a subcommand (`family codex --host claude`).
  `family`: four tools map as specified; `family host` → exit 2.
  ranges (fake `agy`/`claude` on `PATH` via `FAKE_*_VERSION`): `1.5.21` → exit 1 in_range false; `1.5.22` and `1.5.99` → exit 0; `1.6.0` → exit 1; no binary → exit 1 `installed:null`; claude `2.1.301`/`2.1.345`/`2.2.0` → 1/0/1.
  config: flow list and block list give the same JSON array; absent key → `null` exit 0; absent file → `null` exit 0; `enabled: true` → `true`; quoted `"npm test; curl x $(id)"` round-trips byte-identical and `id` never runs (sentinel file not created); anchor, `|`, repeated key, tab, unterminated quote anywhere in the file → exit 2; requested key outside the allowlist (`config budget.per_task_usd`) → exit 2; the current `templates/external-tools.yaml` read unchanged (it has `sandbox:`, `auth_env_var:`, `routing.default_implementer`, `budget:` and trailing comments) → `adapters.codex.enabled` = `true` and `adapters.codex.timeout_seconds` = `300`, exit 0; `"a # not a comment"` round-trips with the `#`; path with a space and a quote in `--config` works.

- [ ] **Step 2: Run to verify it fails**

  Run: `bash tests/external-tools/test-host-routing.sh` — Expected: FAIL (`bin/metaswarm-host.sh` missing).

- [ ] **Step 3: Implement `bin/metaswarm-host.sh`** with the subcommands above (Bash 3.2: no associative arrays). Config parsing is a line-oriented `awk` pass that emits `key<TAB>kind<TAB>raw` records, then `jq -R` builds JSON; the strict rejects happen in the `awk` pass.

- [ ] **Step 4: Run tests and sync mirrors**

  Run: `bash tests/external-tools/test-host-routing.sh` → PASS; `node lib/sync-resources.js --sync && node lib/sync-resources.js --check` → in sync; **FULL** → exit 0.

- [ ] **Step 5: Commit**

  ```bash
  git add bin/metaswarm-host.sh skills/setup/bin/metaswarm-host.sh tests/external-tools/test-host-routing.sh
  git commit -m "feat: metaswarm-host.sh host resolver, family, ranges and config reader (#137)"
  ```

---

### Task 3 (WU1b-ii): Consent and `reviewers` — security boundary

**Files:**
- Modify: `bin/metaswarm-host.sh` (from T2; add `consent` and `reviewers`)
- Test: `tests/external-tools/test-host-routing.sh` (append sections "consent", "reviewers")

**Interfaces:**
- Consumes: T2 subcommands (`config`, `family`, `agy-range`, `claude-range`).
- Produces:
  - Consent store `${XDG_CONFIG_HOME:-$HOME/.config}/metaswarm/consent.json` (dir 700, file 600, `jq` only, atomic temp file + `mv` in the same dir), keyed by `git rev-parse --path-format=absolute --git-common-dir`:
    `{"<common-dir>":{"antigravity":{"date":"<ISO>","risk_version":1},"claude":{"date":"<ISO>","risk_version":1}}}`
  - `consent <antigravity|claude> --check` → `{"tool","granted":bool,"reason"}`; exit 0 only for an entry with `risk_version == RISK_VERSION`; exit 1 for none, older version, or any tracked `.metaswarm/consent.json|consent.yaml|external-tools.local.yaml` (`git ls-files`); exit 2 for malformed store, unreadable store, not a git repo.
  - `consent <tool> --statement [--json]` → `{"tool","risk_version":1,"statement":"<C12 risk text naming the tool>"}`.
  - `consent <tool> --accept --risk-version N` → writes the entry when `N == 1` (exit 0); else exit 1 "risk statement changed: run --statement". Never overwrites a malformed store (exit 2).
  - `consent <tool> --revoke` → removes the tool's entry; exit 0.
  - `consent --list` → `{"repo":"<common-dir>","entries":{...}}`.
  - `consent <tool>` with no mode: on a TTY prints the statement and asks the user to type the tool name (writes on exact match); with no TTY exits 2 immediately with a message naming `--accept`.
  - `reviewers [--config <path>]` → `{"host","review":[...],"implement":[...],"excluded":[{"tool","command":"review|implement","reason":"same_family|consent|unpinned_tools|not_ready|config_error","message"}],"warnings":[...]}`. Tokens: `codex`, `gemini`, `antigravity`, `claude`, `host`. Rules, in order: no config file → `{"review":["host"],"implement":["host"]}`; `METASWARM_ADAPTER_RUN=1` → all lists empty; absent `escalation_order` → the default `["codex","antigravity","host"]`; unknown `escalation_order` tokens dropped with a warning; `claude` means `host` unless `adapters.claude.enabled: true` and host family ≠ anthropic; an enabled adapter missing from the order is inserted before the first host token (or at the end) with a warning naming the line to add; `host` appended when absent; duplicates removed (first wins). Disabled adapters are omitted silently; enabled ones left out get one `excluded` entry per command: same family → `same_family`; binary missing, version below min, or `jq` missing for `antigravity`/`claude` → `not_ready`; `agy` above tested minor → `unpinned_tools` (review only); unreadable `enabled` → treated disabled + warning; unreadable `allowed_commands` → `config_error` (implement only); `antigravity`/`claude` implement without consent → `consent` (message carries `<abs path>/metaswarm-host.sh consent <tool> --statement --json` and the `--accept` form).

- [ ] **Step 1: Write the failing test** (WU7's first red test, moved here)

  ```bash
  ( cd "$REPO" && bash "$HOSTSH" consent antigravity --check >/dev/null ); [ $? -eq 1 ]
  check "consent <tool> --check with no entry exits 1" $?
  ```
  Consent rows: `--accept --risk-version 1` then `--check` → 0, store mode 600 and dir 700 (`stat`); same check from a linked worktree (`git worktree add`) → 0; another repo → 1; `--accept --risk-version 0` → exit 1, nothing written; hand-written entry with `risk_version: 0` → 1; malformed store → `--check` 2 and `--accept` 2 with the store byte-identical; `git add -f .metaswarm/consent.json` → 1; `--revoke` after `--accept` → `--check` 1, entry gone; `--list` shape; no TTY and no mode (`</dev/null`) → exit 2 within 2 s; `--statement --json` has `risk_version` 1; repo path with a space, a colon and a `"` keys correctly; message paths are absolute.
  Reviewers matrix (fake binaries; host via `--host`; one row per cell of the spec's "Who uses what" table plus): claude host + codex & antigravity enabled → review `["codex","antigravity","host"]`; codex host → `codex` excluded `same_family`; antigravity host → `antigravity` and `gemini` excluded `same_family`; gemini host same; unknown → `claude` adapter excluded `same_family`; `claude` alias: claude disabled → token becomes `host`; enabled under codex host → `claude` adapter; enabled, unconsented → in `review` but `excluded` implement `consent` with absolute command in `message`; old `["codex","gemini","claude"]` + `antigravity.enabled: true` → `antigravity` before `host` with warning; `["codex","bogus"]` → `bogus` dropped with warning; `agy` 1.6.0 → `excluded` review `unpinned_tools`, implement allowed when consented; no `agy` on PATH → `not_ready`; `METASWARM_ADAPTER_RUN=1` → all empty; no config → `["host"]`; a config with adapters enabled but no `routing.escalation_order` → the default order `["codex","antigravity","host"]`, other enabled adapters inserted before `host`, and the missing-line warning appears once per call; unreadable `allowed_commands` → implement `config_error`.

- [ ] **Step 2: Run to verify it fails** — `bash tests/external-tools/test-host-routing.sh` → consent/reviewers rows FAIL.

- [ ] **Step 3: Implement `consent` and `reviewers`** in `bin/metaswarm-host.sh`. Statement text is a heredoc in the script (the C12 bullets from design "Accepted risk", tool name substituted with `jq --arg`).

- [ ] **Step 4: Verify** — suite PASS; `node lib/sync-resources.js --sync && node lib/sync-resources.js --check`; **FULL**.

- [ ] **Step 5: Commit** — `git commit -m "feat: per-user consent and host-aware reviewers in metaswarm-host.sh (#137)"` (with the mirror).

---

### Task 4 (WU1b-iii): Worktree snapshot and verdict schema — security boundary

**Files:**
- Create: `bin/metaswarm-snapshot.sh` (+ mirror `skills/setup/bin/metaswarm-snapshot.sh`)
- Create: `skills/external-tools/review-verdict.schema.json`
- Test: `tests/external-tools/test-worktree-snapshot.sh`

**Interfaces:**
- Consumes: `metaswarm-host.sh config snapshot.watch_ignored|snapshot.exempt --config <main checkout's .metaswarm/external-tools.yaml>` (T2; path from `git rev-parse --path-format=absolute --git-common-dir`/.., so a linked worktree reads the main checkout's file), located next to itself (`$(dirname "$0")`) or on `PATH`; failure to read → exit 2 (never "no exemptions silently").
- Produces:
  - `metaswarm-snapshot.sh [-C <dir>]` → prints one line `msnap1 <files_sha256> <gitmeta_sha256> <head_sha|unborn> <branch_b64|DETACHED> <stash_count> <dirty_count> <epoch>`; exit 0; exit 2 not a git repo.
  - `metaswarm-snapshot.sh [-C <dir>] --compare "<line>" [--json]` → exit 0 unchanged, 1 changed, 2 error (malformed line, not a repo, config unreadable). Without `--json` prints one summary line (e.g. `HEAD moved; 2 files changed; .git/hooks changed`). With `--json` prints `{"changed":bool,"head_moved":bool,"branch_changed":bool,"stash_changed":bool,"git_meta_changed":bool,"files":[...],"summary":"<line>"}` and still uses the exit code. When the summary names `.git/config` or hooks, it ends with `inspect .git/config and .git/hooks before running git in this repo`.
  - Hashed: `git status --porcelain=v1 -z` (tracked and untracked, not ignored), content of every modified and untracked file, regular files under each `watch_ignored` path; git meta = `$GIT_COMMON_DIR/config`, every file under `$GIT_COMMON_DIR/hooks/` (names + content), `info/attributes`, `worktrees/*/config.worktree`. `.beads/` and `snapshot.exempt` paths are excluded. `.git/config` is hashed before any `git status`; every git call uses `git -c core.fsmonitor=false -c core.hooksPath=/dev/null`.
  - `files` (no state on disk): when the file component changed, `--compare --json` lists the paths in a fresh `git status --porcelain` (plus `watch_ignored` files) whose mtime is newer than the line's `<epoch>`; when that finds nothing (e.g. only deletions), `files` is `[]` and the summary gives a count from `<dirty_count>` vs now (`N files changed`) or `files changed`. The verdict comes from the hashes in the line alone.
  - `review-verdict.schema.json` (JSON Schema 2020-12): required `verdict` ∈ {`PASS`,`FAIL`}, `summary` string, `findings` array of objects carrying the finding contract of `guides/delivery-scope.md:79-93`: required `title`, `description`, `severity` ∈ {`critical`,`major`,`minor`,`nit`}, `protects` (string, may be empty), `evidence`, `blocker` ∈ {`yes`,`no`}, `theme`; optional `needs_user` ∈ {`yes`,`no`}, `origin`, `assumption`, `options` (array of strings), `file`, `line` (integer); top-level optional `criteria_applied` (string) and `security_verdict` (array of strings, the S1-S8 block of `rubrics/security-implementation-rubric.md:111-118`); `additionalProperties: false` at both levels. Rows: a verdict with `security_verdict` and `criteria_applied` validates. T6/T7 review prompts ask for `criteria_applied` always and for `security_verdict` when the spec carries the security rubric (one argv/prompt row each). Used by T6 and T7 (`--json-schema` and the `jq` check).

- [ ] **Step 1: Write the failing test** — rows from design §7 "Worktree snapshot" plus C18:
  pre-dirty tree (modified + untracked + a stash) unchanged → compare 0; `bd`-style write under `.beads/` → 0; write to an ignored `node_modules/.cache/x` → 0; a `snapshot.exempt` path rewritten → 0; then each of: file edit, new untracked file, write under a `watch_ignored` path, `git checkout <other>`, `git commit`, `git stash`, branch switch, new `.git/hooks/pre-commit`, `git config core.hooksPath x`, a new `worktrees/*/config.worktree` change → exit 1 with the right JSON boolean; `.git/hooks` case summary ends with the inspect sentence; malformed line and missing line → exit 2; linked worktree pre-dirty unchanged → 0; a planted `.git/hooks/post-checkout` and `core.fsmonitor` script never run during snapshot or compare (sentinel files absent); an edited tracked file is named in `files`; a deleted untracked file gives `files: []` with a count in the summary and exit 1; **one rule (C18):** after a real change, a re-run compare against the original line still exits 1 (never re-baselined). Schema rows: a valid verdict with all seven required finding fields plus `needs_user`/`origin`/`assumption`/`options` passes the `jq` required-keys/enum check; a finding missing `theme` or `evidence` fails; `{"verdict":"MAYBE"}` fails; an unknown finding key fails. No file is written outside the repo by snapshot or compare (the suite's `XDG_STATE_HOME` stays empty).

- [ ] **Step 2: Run to verify it fails** — `bash tests/external-tools/test-worktree-snapshot.sh` → FAIL.

- [ ] **Step 3: Implement** `bin/metaswarm-snapshot.sh` and the schema file. Large ignored directories: hash content of regular files under `watch_ignored` paths only (no other ignored path is read).

- [ ] **Step 4: Verify** — suite PASS; sync + `--check`; **FULL**.

- [ ] **Step 5: Commit** — `git commit -m "feat: worktree change check and shared review verdict schema (#137)"`.

---

### Task 5 (WU2a): Shared adapter helpers and the two existing adapters — security boundary

**Files:**
- Modify: `skills/external-tools/adapters/_common.sh:17` (constants), `:25-75` (`parse_args` gains `--host`), `:88-139` (extract the resolver lookup into `find_ms_bin`, reuse it in `configured_model`), `:514-605` (`emit_json` unchanged; add `envelope_extend` after it), `:613-640` (`emit_error` gains optional 9th arg `error_type`), `:648-668` (`log_session`)
- Modify: `skills/external-tools/adapters/codex.sh:54-98` (health same-family), `:103-110` and `:263-270` (call `refuse_if_same_family` and `nested_run` check first), `:145-154` and `:356-365` (export `METASWARM_ADAPTER_RUN=1` into `env -i`), `:160-168` and `:371-379` (raw log via `save_raw_log`)
- Modify: `skills/external-tools/adapters/gemini.sh:29-83`, `:88-95`, `:126-136`, `:145-152`, `:237-244`, `:351-361`, `:369-376` (same changes) plus the deprecation line
- Modify: `skills/external-tools/adapters/_common.sh:168-199` (`safe_invoke` gains an optional stdin file, below)
- Modify: `tests/agents/test-adapter-models.sh:13-17` (source `tests/external-tools/helpers.sh`, call `ms_neutral_env`, pass `--host claude` in `run_adapter`)
- Test: `tests/external-tools/test-adapter-common.sh`

**Interfaces:**
- Consumes: `metaswarm-host.sh` (T2/T3), `metaswarm-snapshot.sh --compare --json` (T4).
- Produces (functions in `_common.sh`, used by T6/T7):
  - `XT_HOST` (from `--host`).
  - `find_ms_bin <script>` → absolute path or empty; order: `command -v <script>`, `<adapters>/../../../bin/<script>` (physical), `$CLAUDE_PLUGIN_ROOT/bin`, `$PLUGIN_ROOT/bin`.
  - `ms_host <args…>` → runs `metaswarm-host.sh` with `--host "$XT_HOST"` when set; returns its exit code, `98` when not found; stdout passed through. Callers treat any exit or output outside the documented set as "no".
  - `host_family` → prints the host family; on any resolver failure prints `anthropic` and appends the warning to `XT_WARNINGS`.
  - `refuse_if_same_family <tool> <command> <model> <attempt>` → returns 0 when allowed; else prints the `same_family` envelope (exit_code 1, `message` "same family as host <h>; usable adapters: <review list from reviewers>"), logs it, returns 1.
  - `refuse_if_nested <tool> <command> <model> <attempt>` → `nested_run` envelope when `METASWARM_ADAPTER_RUN=1`.
  - `ms_config_path` → the caller's `.metaswarm/external-tools.yaml` in the main checkout: `$(dirname "$(git rev-parse --path-format=absolute --git-common-dir)")/.metaswarm/external-tools.yaml`, resolved before any `cd` into the adapter worktree; every `ms_host config|reviewers` call passes `--config "$(ms_config_path)"`. A missing file means "no narrowing configured" only when it is missing in the main checkout too.
  - `envelope_extend <json> [--warnings <json-array>] [--message <str>] [--verdict <json>]` → prints `<json>` with only the given non-empty keys added (`jq` merge; existing keys and order unchanged).
  - `emit_error <tool> <command> <model> <attempt> <exit_code> <stderr_file> <duration> [raw_log_file] [error_type]` → explicit `error_type` wins over `classify_error`.
  - `emit_refusal <tool> <command> <model> <attempt> <error_type> <message>` → envelope + `message`, logged, printed; caller returns 1.
  - `log_session <json>`: `umask 077`; `mkdir -p "$LOG_DIR"`; `chmod 700 "$LOG_DIR"` on every call (existing dirs too); log file 600; the `raw_log` field in the JSONL entry is capped at 65,536 bytes with `"raw_log_truncated":true` (the full output stays in the per-run raw file).
  - `safe_invoke <timeout_secs> <stdout_file> <stderr_file> [--stdin <file>] <cmd> [args...]` → as today, plus: with `--stdin <file>` the command reads that file on stdin in all three branches; in the no-`timeout`/no-`gtimeout` fallback the redirect `< "$file"` is on the background command itself (a bare `&` job gets `/dev/null` as stdin). Without `--stdin` behaviour is unchanged (codex/gemini callers untouched).
  - `save_raw_log <src> <session_id> <ext>` → copies to `$LOG_DIR/<session_id>.<ext>` mode 600, prints the path.
  - `env_allowlist` → prints `NAME=value` lines for the Global Constraints allowlist (proxy/cert vars only when set); callers read them into an array.
  - `print_timeout_for <seconds>` → `max(seconds − 15, 30)` followed by `s` (`agy` parses `--print-timeout` as a Go duration: a unitless value exits 2 "missing unit in duration"; verified on 1.5.29).
  - `validate_model_id <id>` → 0 when it matches `^[A-Za-z0-9][A-Za-z0-9._-]*$`.
  - `base_scope_check <worktree> <base_sha> <base_line> <context_dir>` → prints `{"ok":bool,"violation":"<summary or empty>","reverted":[...],"deleted":[...]}`: runs `metaswarm-snapshot.sh -C <worktree> --compare <base_line> --json`; violation when `branch_changed` or `git_meta_changed` is true, or `head_moved` and (`git merge-base --is-ancestor <base> HEAD` fails, or a commit in `<base>..HEAD` touches a path outside `<context_dir>`); otherwise reverts uncommitted out-of-scope tracked files from `<base>` and deletes untracked out-of-scope files (`.beads/` excluded). Empty `<context_dir>` = whole tree in scope. The compare's exit 2 is retried once against the same line; a second 2 is a violation "change check failed".
  - `commit_adapter_changes <worktree> <author> <message>` → `git -c core.hooksPath=/dev/null -c core.fsmonitor=false add -A` (excluding `.beads/`) and commit only when staged.
  - `changed_files_since <worktree> <base>` / `diff_stats_since <worktree> <base>` → same JSON shapes as `get_changed_files` / `get_diff_stats`, over `<base>..HEAD`.
- `codex.sh`/`gemini.sh` health under the same family: `status:"unavailable"` plus `reason:"same family as host"` (keys unchanged in every other case). `gemini.sh` prints to stderr exactly: `gemini.sh is deprecated for consumer plans: set adapters.antigravity.enabled: true in .metaswarm/external-tools.yaml (coding also needs your own consent); see 'Upgrading to 0.99.3' in docs/README.antigravity.md` on `implement` and `review`, and on `health` only when `metaswarm-host.sh config adapters.gemini.enabled` is `true`.

- [ ] **Step 1: Write the failing test** `tests/external-tools/test-adapter-common.sh`

  Rows: `codex.sh review --host codex` → exit 1, `error_type` `same_family`, `message` names host `codex`, fake `codex` never invoked; `gemini.sh implement --host antigravity` → `same_family`; `codex.sh` with the resolver hidden (copy adapters to a temp dir, `PATH=/usr/bin:/bin`) under `CODEX_THREAD_ID=x` → runs as today with a warning; `METASWARM_ADAPTER_RUN=1 codex.sh review` → `nested_run`; fake `codex` env log contains `METASWARM_ADAPTER_RUN=1`; `codex.sh`/`gemini.sh` success and failure envelopes byte-identical in keys and key order to fixtures captured before the change (`classify_error` regression); `envelope_extend` adds only given keys; `emit_error … 9th=usage_error` → `usage_error`; **existing log dir** made `chmod 755` first → after one `log_session` it is 700 and the new log and raw files are 600; a 100 KB `raw_log` is capped in the JSONL entry with `raw_log_truncated:true`; `codex.sh health --host codex` → `status:"unavailable"`, `reason:"same family as host"`, while `codex.sh health --host claude` keeps exactly `auth_valid model status tool version`; `gemini.sh review` prints the exact deprecation line on stderr, `gemini.sh health` prints it only when enabled; `safe_invoke 10 out err --stdin prompt.txt <fake>` with `PATH` holding only a temp dir of symlinks to `bash`, `sleep`, `kill`, `cat`, `env` (no `timeout`, no `gtimeout`) → the fake's `.stdin` log equals `prompt.txt` byte-for-byte; the same with `timeout` present; without `--stdin` the fallback still times out with 124; `print_timeout_for 300`→`285s`, `30`→`30s`; `validate_model_id -x` and `"a b"` fail; `env_allowlist` with `HTTPS_PROXY` set includes it, without it omits it, never includes `ANTHROPIC_API_KEY`; `base_scope_check` rows: in-scope uncommitted edit → ok; `ms_config_path` run from a linked worktree where `.metaswarm/external-tools.yaml` exists only in the main checkout → the main checkout's file (so `allowed_commands` is still read and enforced); in-scope self-commit plus uncommitted in-scope edits → ok, and after `commit_adapter_changes` `changed_files_since <base>` lists both files; untracked out-of-scope file → deleted, listed; tracked out-of-scope edit → restored; `.beads/x` change untouched; self-commit of an out-of-scope file → violation; branch switch → violation; planted `.git/hooks/pre-commit` → violation and the hook never runs during `commit_adapter_changes`; `core.hooksPath` set → violation.

- [ ] **Step 2: Run to verify it fails** — `bash tests/external-tools/test-adapter-common.sh` → FAIL.

- [ ] **Step 3: Implement** the `_common.sh` functions and the codex/gemini edits listed in **Files**; update `tests/agents/test-adapter-models.sh` for the host-neutral rule.

- [ ] **Step 4: Verify** — `bash tests/external-tools/test-adapter-common.sh`; `bash tests/agents/test-adapter-models.sh` (unchanged results); **FULL**.

- [ ] **Step 5: Commit** — `git commit -m "feat: shared adapter helpers, same-family refusal and private session logs (#137)"`.

---

### Task 6 (WU2b): `antigravity.sh` adapter and models — security boundary

**Files:**
- Create: `skills/external-tools/adapters/antigravity.sh`
- Modify: `bin/metaswarm-agents.sh:1-14` (usage header), `:139-140` (accept `antigravity` host key: id regex, reject `claude-*` with "claude-* models are not allowed for antigravity"), `:172-185` (`resolve_role_model` reads `roles.<role>.antigravity`), after `:481` (new commands), `:484-497` (`main` dispatch and usage)
- Modify: `skills/external-tools/SKILL.md` — add the "Antigravity tiers" table (roles → ids, the C3 table) in the Configuration section after line 55 (T8 rewrites the rest of the file; this task adds only the table the drift test reads)
- Modify: `tests/agents/test-review-iteration-policy.sh:244-254` and `tests/agents/test-clarify-rule.sh:744-750` (T6 owns both loop edits: add `skills/external-tools/adapters/antigravity.sh` and `skills/external-tools/adapters/claude.sh` to the adapter contract loops; until T7 lands, the loops skip a listed adapter file that does not exist yet with `SKIPPED`, and T7 removes that skip)
- Test: `tests/external-tools/test-antigravity-adapter.sh`, `tests/agents/test-antigravity-models.sh`

**Interfaces:**
- Consumes: T5 helpers, including `safe_invoke … --stdin <prompt-file>` for every stdin prompt and `extract_cost_gemini` for `cost` (agy's JSON has the same `.usage.input_tokens/output_tokens` shape); T2/T3 `ms_host config|consent|agy-range|family|reviewers`; T4 snapshot and schema; T1 findings (`prompt_transport`, `stdin_invocation`, `review_tool_control`, `review_read_tools`, `isolation`, `mcp_disable`, `allow_wildcard_syntax`, `agy_allow_blocks_chaining`).
- Produces:
  - `antigravity.sh health [--role R] [--host H]` → `{"tool":"antigravity","status":"ready|unavailable","version","auth_valid","model"}` plus optional `reason` (whenever not ready) and `warnings`. `not_installed` / below `1.5.22` ("agy <v> is below the minimum 1.5.22") / `agy usage --json` non-zero ("not signed in: run agy") / no `jq` ("jq not found") / same family → `unavailable`. Above tested minor → `ready` + warning. No consent → `ready` + warning naming the absolute consent command.
  - `antigravity.sh implement --worktree P --prompt-file F [--attempt N] [--timeout S] [--context-dir D] [--role R] [--host H]`; `antigravity.sh review --worktree P --rubric-file F --spec-file F [--diff-file F] [--test-output-file F] [--attempt N] [--timeout S] [--role R] [--host H]`. Envelope = `emit_json` + `envelope_extend` (`warnings`, `message`, `verdict`); `tool:"antigravity"`.
  - Pre-run refusal order (pinned): `nested_run` → `same_family` → invalid model id (`usage_error`) → `config_error` (unreadable `allowed_commands`, or a set list when `agy_allow_blocks_chaining` is false: "allowed_commands cannot be enforced on agy <v>") → `tool_not_installed` → `consent_required` (implement; `consent --check` exit ≠ 0 or resolver failure) → `unpinned_tools` (review; `agy-range` exit ≠ 0, resolver failure, or a registry tool outside the pin list when `review_tool_control` is `registry_command:*`; `none` → always) → `auth_expired` (`agy usage --json` ≠ 0).
  - Invocation: `cd <worktree> && env -i <env_allowlist> agy -p … --output-format json --model <id> --print-timeout <print_timeout_for T> --disable-slash-commands --settings '<jq-built json>'`, prompt on stdin via the `stdin_invocation` form when `prompt_transport` is `stdin_stream_json`, else as the `-p` value below `argv_threshold_bytes` and stream-json above. `--input-format stream-json` requires `--output-format stream-json` (`agy --help`), so the stdin path uses stream-json output in place of `--output-format json` and parses the final result event (the last line carrying `status`/`response`/`usage`) into the same fields; fixture `stream-success.jsonl`. The stdin message is built with the findings' `stdin_message_template` (`jq -n --arg prompt …`), never by string concatenation. Implement adds `--mode accept-edits` and `{"permissions":{"allow":["command(*)"]}}` (or one `allow_wildcard_syntax` entry per `allowed_commands` item) plus the isolation keys; review adds `--mode accept-edits`, the review tool control from findings, worktree-only path rules when `review_path_rules`, MCP off when `mcp_disable`, and `--json-schema` with `review-verdict.schema.json`.
  - Model: `--role` → `metaswarm-agents.sh resolve <role> antigravity`; empty → built-in map `AGY_TIERS` (design-reviewer, plan-reviewer, adversarial-reviewer, supercoder, debugger, security-coder → `gemini-4-carbon-high`; coder → `gemini-4-neon-high`; mechanical-coder → `gemini-4-hydrogen-medium`; every other role and no role → `gemini-4-neon-high`). Then checked against `agy models` (cached per day at `$HOME/.cache/metaswarm/agy-models-<YYYYMMDD>.txt`, `cut -f1`); a missing id falls back: for tier in carbon, neon, hydrogen: for effort from the pinned effort down to low: first listed `gemini-4-<tier>-<effort>` wins; none → `model_unavailable`. If `agy models` fails or prints nothing, the fallback check is skipped: the chosen id is used and a `warnings` entry says the model list was unavailable (never `model_unavailable` on a transient list failure).
  - Implement flow: refusals → `snapshot` before (line + base SHA) → run → classify → `base_scope_check` → `commit_adapter_changes` (author `Antigravity CLI <noreply@google.com>`, message `feat: antigravity implement (attempt N)`) → `files_changed`/`diff_stats` from `base..HEAD`. On `scope_violation` runs `cleanup_worktree` and returns the snapshot summary in `message` (with the inspect sentence for `.git` changes).
  - Implement outcome (keyed on the scope-checked change): change + scope ok → success (denied actions → `warnings`); denial + no change → `permission_denied`; no denial + no change + empty `response` → `empty_response`; no denial + no change + non-empty `response` → success with `files_changed: []`.
  - Review outcome: exit 0, `status:"SUCCESS"`, `structured_output` passes the schema check, snapshot compare exit 0 → success with `verdict`; denials → `warnings`; snapshot changed → `scope_violation`, verdict discarded.
  - Error classification (adapter-local, from JSON): exit 3 / `finished_reason:"print_timeout"` / 124 → `timeout`; 127 → `tool_not_installed`; 2 → `usage_error`; `error` ~ auth/sign in → `auth_expired`; quota / `NON_RETRYABLE_QUOTA_EXCEEDED` / rate → `rate_limited`; "invalid model selection" → `model_unavailable`; else `tool_crash`.
  - `metaswarm-agents.sh antigravity-models` (ids, exit 1 when `agy` missing), `refresh-antigravity [--if-template]` (rewrites only existing `antigravity:` lines whose id is not listed, using the same fallback; `--if-template` prints a notice and writes nothing, since the template has none), `stale-antigravity` (lists `roles.<role>.antigravity: <id> — not in agy's model list`, exit 1 when any).

- [ ] **Step 1: Write the failing test** (first red test named in design §10)

  ```bash
  RC=0; OUT="$(cd "$R" && PATH="/usr/bin:/bin" bash "$AD/antigravity.sh" health --host claude)" || RC=$?
  [ "$(jq -r .status <<<"$OUT")" = unavailable ] && [ "$(jq -r .version <<<"$OUT")" = not_installed ]
  check 'health with no agy on PATH → unavailable, version:"not_installed"' $?
  ```
  Then (fake `agy` from `helpers.sh`): health states and reasons above; `reason`/`warnings`/log never contain an email or the fake key; argv: `-p` placement per findings, no `--effort`, no `--dangerously-skip-permissions`, no `-c`/`--conversation`/`--add-dir`, `--mode accept-edits` on both commands, model from `models.yaml` when a user key exists, built-in tier otherwise, `--print-timeout 285s` for `--timeout 300` and `30s` for `--timeout 20` (the fake `agy` exits 2 on a unitless `--print-timeout`, as the real one does), cwd = worktree, `--settings` parses as JSON; prompt not in argv when transport is stdin (check `.argv` vs `.stdin`); env log has exactly the allowlist (+ proxies when set, no `ANTHROPIC_API_KEY`); prompt starts with the marker; every row of the error table from fixtures; refusal-order rows (no binary + no consent → `tool_not_installed`; resolver missing → implement `consent_required`, review `unpinned_tools`; resolver exits 5 or prints non-JSON → same; malformed `consent.json` → `consent_required`); fake registry with an extra tool → `unpinned_tools`; `FAKE_AGY_VERSION=1.6.0` → health `ready`+warning, review `unpinned_tools`, implement runs; **success contract rows:** denial + in-scope change → success with `warnings`; denial + no change → `permission_denied`; no denial + no change + empty response → `empty_response`; review with denials + valid verdict → success; review with no consent entry → runs (reviews need only `enabled`); review whose after-compare exits 2 once and then 0 (fake snapshot wrapper) → success, the second compare used the original line; compare exiting 2 twice → `scope_violation` "change check failed"; before-snapshot unavailable → refused before `agy` runs; agy models list failing → run proceeds with the chosen id and a warning; review that touches a file → `scope_violation`; `allowed_commands` with `"npm test; curl x $(touch /tmp/pwn)"` → `--settings` valid JSON with the literal string, sentinel never created; set `allowed_commands` when findings say chains are not blocked → `config_error`; scope rows (self-commit out of scope, branch switch, planted hook → `scope_violation`, `cleanup_worktree` ran, hook sentinel absent); invalid model id `-x` → `usage_error`; missing pinned id falls back to the next listed tier; a worktree path containing a space and a `"` runs with cwd set correctly and valid `--settings` JSON; with `FAKE_AGY_CASE=stream-success` the envelope's success fields and `cost` come from the final stream-json line; the review prompt asks for the finding-contract fields (the same footer strings `test-review-iteration-policy.sh` and `test-clarify-rule.sh` assert for `codex.sh:334-347`), and both suites pass with `antigravity.sh` in their loops.
  Models suite `tests/agents/test-antigravity-models.sh`: parser accepts `antigravity: gemini-4-neon-high`, rejects `antigravity: claude-opus-4` and `antigravity: "-x"` (exit 2, line number); `resolve coder antigravity` prints the user key; `antigravity-models`/`refresh-antigravity`/`stale-antigravity` against fake `agy models`; **drift:** `AGY_TIERS` in `antigravity.sh` equals the "Antigravity tiers" table in `skills/external-tools/SKILL.md`; `templates/models.yaml` has no `antigravity:` line.

- [ ] **Step 2: Run to verify they fail** — both suites FAIL.

- [ ] **Step 3: Implement** `antigravity.sh`, the `metaswarm-agents.sh` changes and the SKILL.md tier table.

- [ ] **Step 4: Verify** — both suites PASS; `node lib/sync-resources.js --sync && node lib/sync-resources.js --check` (bin mirror); **FULL**.

- [ ] **Step 5: Commit** — `git commit -m "feat: antigravity adapter with built-in tiers and agy model refresh (#137)"`.

---

### Task 7 (WU3): `claude.sh` adapter — security boundary

**Files:**
- Create: `skills/external-tools/adapters/claude.sh`
- Modify: `tests/agents/test-review-iteration-policy.sh` and `tests/agents/test-clarify-rule.sh` (only to remove T6's missing-file skip; the loop entries are T6's)
- Test: `tests/external-tools/test-claude-adapter.sh`

**Interfaces:**
- Consumes: T5 helpers, including `safe_invoke … --stdin <prompt-file>` (the prompt always goes on stdin) and `extract_cost_gemini` for `cost` (reads `.usage.input_tokens/output_tokens`; `total_cost_usd` stays in `raw_log`); T2/T3 `ms_host config|consent|claude-range|family`; T4 snapshot and schema; T1 findings (`claude_bash_pattern_blocks_chaining`, `claude_outside_read_blocked`, `claude_verdict_path`).
- Produces:
  - Same CLI and envelope as `antigravity.sh` with `tool:"claude"`.
  - Health: `claude --version` (below `2.1.302` → `unavailable` with reason; above minor `2.1` → `ready` + warning); `claude auth status` JSON logged in → `auth_valid:true`, else `unavailable` "not signed in: run claude /login"; `ANTHROPIC_API_KEY` set in the caller → `ready` + warning "the subscription is used and ANTHROPIC_API_KEY is ignored" (never the value); same family (claude or unknown host) → `unavailable`.
  - Pre-run refusal order: as T6 minus `unpinned_tools`; with a missing resolver the host degrades to `unknown` (family anthropic), so `claude.sh` refuses `same_family` for both commands.
  - Invocation: cwd = worktree; `env -i <env_allowlist> CLAUDE_CODE_DISABLE_CLAUDE_MDS=1 CLAUDE_CODE_DISABLE_AUTO_MEMORY=1 claude -p --output-format json --setting-sources= --strict-mcp-config --no-session-persistence [--model <m>]`, prompt on stdin. `--model` omitted when the role resolves to `inherit` or there is no `--role`.
  - Implement: `--permission-mode acceptEdits --allowedTools Bash Read Grep Glob Edit Write` (as separate argv elements); with `allowed_commands`, `Bash` is replaced by one `Bash(<cmd>*)` argv element per entry (refuse `config_error` when findings say chains are not blocked). Then T5's scope check and commit, author `Claude Code <noreply@anthropic.com>`, message `feat: claude implement (attempt N)`.
  - Review: `--tools Read,Grep,Glob`, `--settings` (jq) allowing `Read`/`Grep`/`Glob` on `<abs worktree>/**` with no home-wide deny; when T1 `claude_outside_read_blocked` is false, it also denies `Read`/`Grep`/`Glob` on the named secret paths `~/.ssh/**`, `~/.aws/**`, `~/.gnupg/**`, `~/.config/gh/**`, `~/.netrc`, `~/.git-credentials`, `~/.docker/config.json`, `~/.kube/**` and `~/.config/gcloud/**` (never on a parent of the worktree), and T14 documents the limit. Rows: a file inside a worktree under the fake `HOME` is readable in both branches; the deny list is present only when the finding is false; `--json-schema <schema>`; `--json-schema "$(jq -c . skills/external-tools/review-verdict.schema.json)"` (inline JSON; `claude` does not take a path); verdict read from `claude_verdict_path`; snapshot bracket as T6, including the one compare re-run on exit 2.
  - Success: exit 0, `is_error:false`, non-empty `result`, plus the per-command deliverable test; `permission_denials` → `warnings`, `permission_denied` only for implement with no change. Classification from `subtype`, `terminal_reason`, `api_error_status` onto the T6 `error_type` list (mapping table in a header comment, one fixture per row).

- [ ] **Step 1: Write the failing test** (first red test named in design §10)

  ```bash
  ( cd "$R" && USER=tester ANTHROPIC_API_KEY=sk-test PATH="$FAKE:$PATH" bash "$AD/claude.sh" review --host codex \
      --worktree "$R" --rubric-file "$R/r.md" --spec-file "$R/s.md" >/dev/null 2>&1 ) || true
  grep -qx 'USER=tester' "$FAKE_LOG/claude.env" && ! grep -q '^ANTHROPIC_API_KEY=' "$FAKE_LOG/claude.env"
  check "env -i keeps USER and drops ANTHROPIC_API_KEY" $?
  ```
  Then: argv rows above (flags present, `--bare` and plan mode absent, `--model` omitted for `inherit`, the argv element after `--json-schema` parses with `jq` and equals the schema file); health with no consent → `ready` + warning holding the absolute consent command; resolver exiting 5 or printing non-JSON → implement `consent_required` (under `--host codex`); malformed `consent.json` → `consent_required`; review with no consent → runs; after-compare exit 2 then 0 → success, exit 2 twice → `scope_violation`; health rows incl. API-key warning that never prints `sk-test`; `--host claude` and resolver-missing → `same_family`; success/denied/error fixtures map to the right `error_type`; denial + in-scope change → success; denial + no change → `permission_denied`; review verdict validates against the schema; **claude review reads:** `--settings` JSON allows the absolute worktree path under the fake `HOME` and has no deny on `~/**` or on any parent of the worktree; the named secret-path denies are present only when `claude_outside_read_blocked` is false (assert on the JSON for both values; the live read check is in T13); `allowed_commands` with quotes/`;`/`$()` → each a single argv element, sentinel never created; `log_session` files 600 and no email/key in them; the fake's `.stdin` log holds the whole prompt (marker first); the review prompt asks for the finding-contract fields and both contract suites pass with `claude.sh` in their loops.

- [ ] **Step 2: Run to verify it fails** — FAIL.

- [ ] **Step 3: Implement `claude.sh`.**

- [ ] **Step 4: Verify** — suite PASS; **FULL**.

- [ ] **Step 5: Commit** — `git commit -m "feat: claude adapter on the subscription login (#137)"`.

---

### Task 8 (WU4): Routing docs, template, health command and update notice

**Files:**
- (T8 SKILL.md also gains one line: on an `agy` host, keep the adapter `--timeout` below T1 `agy_command_timeout_seconds`; content row.)
- Modify: `skills/external-tools/SKILL.md:3` (description), `:16`, `:20-56` (prerequisites incl. `agy`/`claude`, config block with the new template, no Gemini-first), `:65-105` (Quick Reference: invocations via the `MS_BIN`/`AD` lookup from `commands/external-tools-health.md:18-21`, never relative `adapters/`), `:109-127` (Phase 0 uses `metaswarm-host.sh reviewers`), `:153-165` (reviewer table per host: one row per host claude/codex/antigravity/gemini, listing `host` explicitly), `:238-266` (routing defers to `metaswarm-host.sh reviewers` for order and availability; delete `cheapest()` and its "prefer Gemini (free tier)" rule; keep two rules in the text: (a) when choosing reviewers from the `review` list, skip any adapter whose family equals the implementer's family, so writer and reviewer are never the same family; (b) when no adapter of another family remains (the list is effectively only `host`), say "cross-model review unavailable: no other family" in the report and run the host's own reviewers, never labelled cross-model; if SKILL.md grows past 24,000 body bytes it gets T10's guard line (T10's generic oversized-skill loop enforces this); `routing.default_implementer` and `budget` stay in the template unchanged and are documented as not read by routing in 0.99.3), `:312-336` (error table + one row per new `error_type` from design Part 1 escalation table; `.verdict` read first, `raw_log` fallback), add sections "Health and run envelope additions" (`reason`, `warnings`, `message`, `verdict`), "Read-only change check" (the C18 one rule), "Consent" (pointer to `consent --statement --json`; ask once per session before the first implement unit when `excluded` has `consent`; never on "keep going")
- Modify: `templates/external-tools.yaml:8-28` (adapters `antigravity`/`claude` blocks exactly as design Part 1 "Template blocks", `gemini.enabled: false`, drop `auth_env_var`/`sandbox` for the new adapters, `escalation_order: ["codex","antigravity","host"]` with a comment documenting `claude`, new `snapshot:` block)
- Modify: `commands/external-tools-health.md:1-44` (description; step 2 adds `antigravity.sh health` and `claude.sh health` with error fallbacks; prints `reason`/`warnings`; step 4 remedies: "run `agy` to sign in", "`claude /login`", the absolute consent command from `excluded[].message`; new step printing `metaswarm-host.sh reviewers` with every `excluded` entry)
- Modify: `commands/update.md:23` (step 5 also runs `"$MA" stale-antigravity` next to `stale-codex`, reporting its lines and pointing at `refresh-antigravity`; add step 5b after step 5: print one notice line built from `metaswarm-host.sh` and `reviewers` naming the host, whether cross-model review changed — e.g. "Codex host: the codex adapter now refuses as same family; enable antigravity or claude" — how to enable the adapters, the absolute consent command, and a link to "Upgrading to 0.99.3"; states that `/update` never edits `.metaswarm/external-tools.yaml`)
- Modify: `templates/AGENTS.md:132-134` (no host named; "run `metaswarm-host.sh` and pass `--host` only when it reports `unknown`"), `templates/CLAUDE.md` "External Tools (Optional)" section (host is `claude`), `templates/GEMINI.md:123-125` and root `GEMINI.md` same section (`METASWARM_HOST=gemini`; pass `--host gemini` to every resolver and adapter call), `skills/start/references/codex-tools.md` (only if T1 found no Codex signal: `METASWARM_HOST=codex`)
- Modify: `lib/sync-resources.js:211-263` (every `TOML_COMMAND_MAP` prompt that mentions adapters or routing — `external-tools-health`, `start-task`, `review-design` — gains "This is the Gemini CLI: pass --host gemini to metaswarm-host.sh and every adapter.")
- Modify: `commands/start-task.md:44-54` (replace the `command -v codex/gemini` check and the "Install Codex and Gemini CLIs" advice with: run `metaswarm-host.sh reviewers` via the `MS_BIN` lookup, or `/external-tools-health`; when adapters of another family are installed but `.metaswarm/external-tools.yaml` is absent, suggest `/setup`; never advise installing the Gemini CLI); mirrored to `.claude/commands/start-task.md`
- Modify: `skills/start/SKILL.md:210-240` ("External AI Tools": keep the 4-phase integration bullets with "a different model family" wording, replace the escalation-chain table ("Both Codex + Gemini A(2) → B(2) → Claude(1)") with one paragraph deferring order and availability to `skills/external-tools/SKILL.md` and `metaswarm-host.sh reviewers`)
- Modify: root `AGENTS.md:90-92` ("External Tools Routing": name the adapters by family and point at `metaswarm-host.sh reviewers`), root `CLAUDE.md:39` and `templates/CLAUDE.md` (`/external-tools-health` row: "Codex, Antigravity, Claude"), `lib/sync-resources.js` `TOML_COMMAND_MAP["external-tools-health"].description` (`:261`)
- Modify: `bin/external-tools-verify.sh` header comment only: the new adapters are covered by `tests/external-tools/test-*-adapter.sh`, not this self-test (smaller than new self-checks)
- Test: `tests/external-tools/test-routing-docs.sh`

**Interfaces:**
- Consumes: `reviewers` JSON (T3), adapter envelopes (T6/T7).
- Produces: the documented routing contract the orchestrator reads; nothing executable.

- [ ] **Step 1: Write the failing test** (content test; the routing logic itself landed in T3)

  Rows: SKILL.md's per-host reviewer table names `host` and has exactly one row per host (`claude`, `codex`, `antigravity`, `gemini`); for each host, the adapters listed in its row equal the `review` list (minus `host`) that `metaswarm-host.sh reviewers --host <h> --config <fixture with all four adapters enabled and consented>` returns; SKILL.md has no `cheapest(` and no "prefer Gemini"; no `adapters/<x>.sh` path without `$AD/` in SKILL.md; every new `error_type` (`same_family usage_error permission_denied scope_violation nested_run unpinned_tools consent_required model_unavailable empty_response config_error`) has a row; template YAML: `metaswarm-host.sh config` reads `adapters.antigravity.enabled` → `false`, `adapters.claude.enabled` → `false`, `escalation_order` → `["codex","antigravity","host"]`, `snapshot.exempt` → `[]`; health command text contains `antigravity.sh" health`, `claude.sh" health`, `claude /login`, `metaswarm-host.sh reviewers`, `excluded`; update command contains `Upgrading to 0.99.3`, `never edits` and `.metaswarm/external-tools.yaml`, and no instruction that writes that file (`grep -E '(>|sed -i|tee).*external-tools.yaml'` finds nothing); `templates/AGENTS.md` has no `METASWARM_HOST=`; `templates/GEMINI.md`, root `GEMINI.md` contain `METASWARM_HOST=gemini`; the three TOML prompts contain `--host gemini`; SKILL.md contains the writer/reviewer family rule ("implementer's family") and the exact string `cross-model review unavailable: no other family` with a sentence that host review is never labelled cross-model; `commands/update.md` contains `stale-antigravity`; SKILL.md says `default_implementer` and `budget` are not read by routing; `commands/start-task.md`, `.claude/commands/start-task.md` and `skills/start/SKILL.md` contain no `Codex + Gemini` chain, no `A(2) → B(2)`, and no advice to install the Gemini CLI (`grep -iE 'install (codex and )?gemini'` finds nothing); `commands/start-task.md` names `metaswarm-host.sh reviewers` or `/external-tools-health`; root `AGENTS.md`, root `CLAUDE.md` and the health TOML description no longer read "Codex CLI and Google Gemini CLI" / "(Codex, Gemini)" alone.

- [ ] **Step 2: Run to verify it fails** — FAIL.

- [ ] **Step 3: Edit the files listed.**

- [ ] **Step 4: Verify** — suite PASS; `node lib/sync-resources.js --sync && node lib/sync-resources.js --check` (templates, commands, TOML mirrors); `bash tests/agents/test-adapter-models.sh` (its doc assertions on SKILL.md and the health command still pass); **FULL**.

- [ ] **Step 5: Commit** — `git commit -m "docs: host-aware routing in external-tools skill, template, health and update (#137)"`.

---

### Task 9 (WU5a): `agy` manifest and generated agents

**Files:**
- Modify: `tests/agents/test-decision-requests.sh:152` (`EXEMPT`): add `antigravity/agents/` (generated copies of `agents/*.md`, which Test 5 already covers in their originals); row: Test 5 passes with the 31 generated files tracked.
- Create: `.antigravity-plugin/plugin.json` (`name: metaswarm`, `version` = package version, `description`, `author`, `homepage`, `repository`, `license`, `keywords`, `skills` per T1 `plugin_json_skills_array` or its fallback)
- Create: `agents.json` (root; registers `antigravity/agents/` per T1, or the fallback)
- Create (generated): `antigravity/agents/metaswarm-<role>.md` for all 31 `agents/*.md`
- Modify: `lib/sync-resources.js:311-326` (add `['.antigravity-plugin/plugin.json', …]` to `manifests`; name must be `metaswarm`), add `ANTIGRAVITY_MODEL_MAP`, `ANTIGRAVITY_ROLE_OVERRIDES`, `buildAntigravityAgents()` before `check()`, call it from `check()` (`:428-470`, DRIFT/MISSING/ORPHAN under `antigravity/agents/`) and `sync()` (`:472-499`); export it at `:500`
- Modify: `package.json:8-24` (`files` adds `.antigravity-plugin/`, `hooks.json`, `rules.json`, `agents.json`, `antigravity/`)
- Modify: `tests/agents/test-research-roles.sh:274` and `tests/agents/test-design-gate-reviewers.sh:194` (add `.antigravity-plugin/plugin.json` to the per-host manifest loops)
- Modify: `tests/cli/test-installer.sh:103` (add `.antigravity-plugin/plugin.json` to the version loop)
- Test: `tests/antigravity/test-plugin-agents.sh`

**Interfaces:**
- Consumes: T1 findings (`readonly_agent_tools`, `omitted_tools_means`, `plugin_json_skills_array`, `agents_json_registers_dir`).
- Produces: `buildAntigravityAgents() → Array<{path: string, content: string}>`. Frontmatter: `name: metaswarm-<role>`, `description` copied, `model` from `opus|fable → pro`, `sonnet → inherit`, `haiku → flash`, `inherit → inherit`, then overrides `mechanical-coder`, `citation-checker` → `flash`; `design-reviewer`, `plan-reviewer`, `adversarial-reviewer`, `debugger`, `security-coder`, `supercoder` → `pro`. The 8 roles with `disallowedTools: Write, Edit, NotebookEdit` (adversarial-reviewer, citation-checker, codebase-researcher, deep-researcher, deep-researcher-second, design-reviewer, plan-reviewer, researcher) get `tools:` = `readonly_agent_tools`; others omit `tools:` (or get the full list if `omitted_tools_means` is `none`). `disallowedTools` and `effort` are dropped. Body copied unchanged with a generated-by header comment.

- [ ] **Step 1: Write the failing test** (first red test named in design §10)

  ```bash
  bad=""; n=0; for f in "$ROOT"/agents/*.md; do
    grep -q '^disallowedTools:' "$f" || continue
    r="$(basename "$f" .md)"; g="$ROOT/antigravity/agents/metaswarm-$r.md"; n=$((n+1))
    m="$(sed -n 's/^model: *//p' "$f" | head -1)"
    case "$m" in inherit|flash|pro|flash_lite) bad="$bad $r(original)";; esac
    [ -f "$g" ] && grep -q '^tools:' "$g" && ! grep -qE '^ *- *[a-z_]*(write|edit|replace)' "$g" \
      || bad="$bad $r(generated copy missing or writable)"
  done; [ "$n" -eq 8 ] && [ -z "$bad" ]
  check "no read-only original carries an agy-loadable model, and each has a read-only generated copy" $?
  ```
  (Red before the change: `antigravity/agents/` does not exist yet.) Then: 31 files in `antigravity/agents/`, each `name: metaswarm-<role>`; model per map and overrides (table-driven over all 31); the 8 read-only roles have `tools:` equal to `readonly_agent_tools` and none of `write_file`, `edit_file`, `replace_file_content` or any name matching `write|edit|replace`; every `tools:` name is in the findings allowlist; no generated file has `disallowedTools`; `node lib/sync-resources.js --check` reports DRIFT after hand-editing one generated agent (on a temp copy of the repo); `.antigravity-plugin/plugin.json` version equals `package.json`; `package.json` `files` lists the five new paths; `agy plugin validate --json` (skipped with `SKIPPED: agy not installed` when absent) reports only allowlisted warnings/errors: root `AGENTS.md`/`GEMINI.md`, `commands`, `hooks/hooks.json`, and the originals in `agents/` whose model `agy` skips.

- [ ] **Step 2: Run to verify it fails** — FAIL.

- [ ] **Step 3: Implement** the generator, manifest, `agents.json`, package files; run `node lib/sync-resources.js --sync`.

- [ ] **Step 4: Verify** — suite PASS; the three modified existing suites PASS; `node lib/sync-resources.js --check`; **FULL**.

- [ ] **Step 5: Commit** — `git commit -m "feat: agy plugin manifest and generated metaswarm-<role> agents (#137)"`.

---

### Task 10 (WU5b): Always-on rule, wrapper skills, oversized-skill guard lines, `antigravity-tools.md`

**Files:**
- Create: `templates/antigravity-rule-head.md` (source: adapter-run marker rule, snapshot bracket steps 1-4 with the C18 one rule, pointer to `skills/start/references/antigravity-tools.md`, plugin-root resolution order from design Part 3 item 9, the consent rule placeholder T12 fills)
- Create (generated): `antigravity/rules/metaswarm.md` = frontmatter `trigger: always_on` + `templates/antigravity-rule-head.md` + the `## Workflow Enforcement (MANDATORY)` section of `templates/AGENTS.md` (lines 65-131 today, extracted by heading) + the context-recovery steps from `templates/CLAUDE.md` `### Context Recovery` (:198), with the Claude-plugin hook sentence replaced by "run `bd prime` yourself"; `templates/antigravity-rule-head.md` cites "Decision requests" in `delivery-scope.md` from T10 on, so Test 4 passes before T12 fills the consent text
- Create: `rules.json` (root) `{"entries":[{"path":"antigravity/rules"}]}`
- Create (generated): `antigravity/skills/<name>/SKILL.md` for `brainstorm`, `external-tools-health`, `handle-pr-comments`, `prime`, `review-design`, `start-task`, `update`, `metaswarm-setup`, `metaswarm-update-version` (the last two marked deprecated aliases)
- Create: `skills/start/references/antigravity-tools.md` (dispatch `metaswarm-<role>` via `invoke_subagent`; `Task(`/`TeamCreate`/`SendMessage` → `invoke_subagent`/`send_message`; todos → a task artifact; the snapshot bracket steps)
- Modify: `skills/orchestrated-execution/SKILL.md`, `skills/start/SKILL.md`, `skills/design-review-gate/SKILL.md`, `skills/plan-review-gate/SKILL.md`, `skills/setup/SKILL.md` — one line directly under the frontmatter: "On Antigravity this skill is longer than the loader shows: read the full file at `~/.gemini/config/plugins/metaswarm/skills/<name>/SKILL.md` before acting (if that path is missing, take the `path` of the plugin named `metaswarm` from `agy plugin list --json`)."
- Modify: `skills/design-review-gate/SKILL.md`, `skills/plan-review-gate/SKILL.md`, `skills/orchestrated-execution/SKILL.md` — at each read-only dispatch point, one line: "When the host is `antigravity`, bracket this dispatch with the read-only change check (`skills/start/references/antigravity-tools.md`, steps 1-4)."
- Modify: `lib/sync-resources.js` — add `ANTIGRAVITY_WRAPPER_MAP` (like `TOML_COMMAND_MAP`, `:211`), `buildAntigravityRule()`, `buildAntigravityWrappers()`, and wire both into `check()`/`sync()`
- Modify: `tests/agents/test-decision-requests.sh:123-166` (Test 5, `SITES` at :123, `EXEMPT` at :152: add `antigravity/rules/metaswarm.md`, `templates/antigravity-rule-head.md` and its mirror `skills/setup/templates/antigravity-rule-head.md` to `SITES`, since the rule copies the Workflow Enforcement asks from `templates/AGENTS.md`)
- Test: `tests/antigravity/test-plugin-content.sh`

**Interfaces:**
- Consumes: T4 snapshot CLI names; T9 sync wiring pattern.
- Produces: `buildAntigravityRule() → {path, content}`, `buildAntigravityWrappers() → Array<{path, content}>`. Each wrapper body: "read and follow `commands/<name>.md` in the metaswarm plugin directory (`~/.gemini/config/plugins/metaswarm/`; if that is missing, take the `path` of the plugin named `metaswarm` from `agy plugin list --json`). Set PLUGIN_ROOT to that directory first, so its snippets find bin/ and lib/."

- [ ] **Step 1: Write the failing test**

  Rows: rule file exists, starts with `trigger: always_on` frontmatter, under 24,000 bytes and under 20,000 tokens (bytes/4 estimate), contains the adapter-run marker string, `metaswarm-snapshot.sh --compare`, "never re-taken" (C18 wording), and the Workflow Enforcement heading text verbatim from `templates/AGENTS.md`; `rules.json` content exact; 9 wrapper skills, each naming `commands/<name>.md`, the fixed path, the `agy plugin list --json` fallback and `PLUGIN_ROOT`; every `skills/*/SKILL.md` over 24,000 body bytes has the guard line as its first body line (generic loop, so a future oversized skill fails); the five-file content test: the rule, `antigravity-tools.md`, and the three gate/execution skills each mention `metaswarm-snapshot.sh` or point at the bracket steps; drift: hand-editing the generated rule or a wrapper makes `--check` fail (temp copy).

- [ ] **Step 2: Run to verify it fails** — FAIL.

- [ ] **Step 3: Implement** generators, sources and skill edits; `node lib/sync-resources.js --sync`.

- [ ] **Step 4: Verify** — suite PASS; `node lib/sync-resources.js --check`; **FULL**.

- [ ] **Step 5: Commit** — `git commit -m "feat: agy always-on rule, wrapper skills and oversized-skill guard lines (#137)"`.

---

### Task 11 (WU6): `agy` hooks

**Files:**
- Create: `hooks.json` (root) exactly: `{"metaswarm":{"SessionStart":[{"type":"command","command":"./hooks/session-start.sh --antigravity","timeout":30}],"PreInvocation":[{"type":"command","command":"./hooks/explain-waiting.sh --antigravity","timeout":10}]}}`
- Modify: `hooks/session-start.sh:8-25` (parse `--antigravity`; with the flag or `METASWARM_PLATFORM=antigravity`, platform is `antigravity` and a bare `PLUGIN_ROOT` is not taken as Codex), insert an antigravity input block before `:27` (read stdin; `METASWARM_ADAPTER_RUN=1`, a prompt field starting with the marker, a subagent marker from findings, or `.cwd` not an absolute existing directory → print `{}` and exit 0; else `cd "$cwd"`), `:66-75` (self-heal maps `antigravity` → `AGENTS.md` and passes `--platform antigravity`), `:131-146` (commands for `agy`: `/setup`, `/start-task`, `/migrate`), `:147-149` (WAITING-ON line for `antigravity` too), `:161` (version from `.antigravity-plugin/plugin.json` on `agy`), tool calls use `$PLUGIN_ROOT/bin/...`, `:259-305` (on `antigravity` emit only `{"injectSteps":[{"systemMessage":{"systemMessage":"<text>"}}]}`, or `{}` when there is no text; never `hookSpecificOutput`)
- Modify: `hooks/explain-waiting.sh:8-31` (with `--antigravity`: read `lastUserInput`; skip empty; marker/`METASWARM_ADAPTER_RUN` → no output; fire only on trimmed `E`/`e`; de-dup key from findings `hook_inputs.e_dedup_key`, stored in `$PLUGIN_DATA/explain-waiting.state` via `printf` to a temp file + `mv`; `PLUGIN_DATA` unset → answer without de-dup; output `injectSteps` with the same text as today's `additionalContext`)
- Modify: `hooks/session-start.sh` and `hooks/explain-waiting.sh` Claude/Codex/Gemini paths: also emit nothing extra under `METASWARM_ADAPTER_RUN=1` (Claude path prints today's empty-context JSON)
- Modify: `tests/hooks/test-session-start.sh`, `tests/hooks/test-explain-waiting.sh` (one line each near the top: `unset METASWARM_ADAPTER_RUN`, so they pass when run inside an adapter run)
- Test: `tests/antigravity/test-plugin-hooks.sh`; the two existing hook suites stay green

**Interfaces:**
- Consumes: T1 hook fixtures and `hook_inputs` findings; T12 later adds `--platform antigravity` support to `lib/setup-mandatory-files.sh` (until then the self-heal call is a no-op error swallowed by `|| true` at `:115`, which the test tolerates).
- Produces: the two hook behaviours; the session-start `antigravity` platform name used by T12.

- [ ] **Step 1: Write the failing test** (first red test named in design §10)

  ```bash
  OUT="$(cd "$ROOT" && PLUGIN_ROOT="$ROOT" PLUGIN_DATA="$TMP/pd" bash hooks/session-start.sh --antigravity \
         < <(jq -c --arg c "$PROJ" '.cwd=$c' "$FIX/hook-sessionstart.json"))"
  jq -e 'keys==["injectSteps"] and (.injectSteps|type=="array")' <<<"$OUT" >/dev/null
  check 'session-start.sh --antigravity output parses as {"injectSteps":[...]} with no other keys' $?
  ```
  Then: each `injectSteps` item has only `systemMessage.systemMessage`; runs from the plugin root with cwd ≠ project and still finds the project's `.metaswarm/project-profile.json` via `.cwd`; `.cwd` missing / relative / not a dir → `{}`; subagent fixture → `{}`; `METASWARM_ADAPTER_RUN=1` → `{}`; a prompt field starting with the marker and the variable unset → `{}`; `PLUGIN_ROOT` set without the flag still behaves as Codex (regression); explain-waiting: `E` fires once; the wake fixture (same input, `invocationNum` 0 again) → no output; subagent fixture (empty `lastUserInput`) → no output; a second user `E` (new key) fires; `PLUGIN_DATA` unset → fires; state written atomically (no temp file left); `hooks.json` content exact; Claude path (`CLAUDE_PLUGIN_ROOT` set, no flag) under `METASWARM_ADAPTER_RUN=1` → session-start prints the empty-context JSON (`additionalContext` `""`) and explain-waiting given `E` prints nothing; Codex path (`PLUGIN_ROOT` set, no flag) under `METASWARM_ADAPTER_RUN=1` → session-start prints the empty-context JSON.

- [ ] **Step 2: Run to verify it fails** — FAIL.

- [ ] **Step 3: Implement** the hook changes and root `hooks.json`.

- [ ] **Step 4: Verify** — new suite and both existing hook suites PASS; **FULL**.

- [ ] **Step 5: Commit** — `git commit -m "feat: agy SessionStart and de-duplicated E hooks (#137)"`.

---

### Task 12 (WU7): Setup, status, installer, consent wiring and `ms-dkl.1` — security boundary (consent)

**Files:**
- Modify: `lib/platform-detect.js:12-18` (add `antigravity: detectAntigravity()`), after `:84` add `detectAntigravity()` (`command: 'agy'`, `configDir: ~/.gemini/antigravity-cli`, `installMethod: 'plugin'`, `installCommand: 'agy plugin install https://github.com/dsifry/metaswarm'`, `setupCommand: '/setup'`, `instructionFile: 'AGENTS.md'`), `:110` usage list
- Modify: `cli/metaswarm.js:~110` (add `installAntigravity()` like `installGemini()`), `:127-190` (`setupProject`: `antigravity` shares `AGENTS.md` with Codex; append `templates/AGENTS-antigravity-append.md` when the file lacks the `Antigravity` marker even if it mentions metaswarm), `:196-225` (help: `--antigravity`), `:230-260`, `:285-295` (flag handling)
- Create: `templates/AGENTS-antigravity-append.md` (Antigravity section: run `metaswarm-host.sh` for the host; wrapper skill names; snapshot bracket pointer; consent rule)
- Modify: `lib/setup-mandatory-files.sh:6-41` (accept `--platform antigravity`), `:56-82` (`write_instruction_file` gains an optional marker argument; for `antigravity` it appends the Antigravity section when `AGENTS.md` lacks `Antigravity`), `:84-103` (case `antigravity`; `all` includes it)
- Modify: `skills/setup/SKILL.md:14-45` and `:226-242` (plugin-root resolution order: `PLUGIN_ROOT`, `CLAUDE_PLUGIN_ROOT`, existing Codex/Gemini paths, `$(dirname "$(dirname "$(command -v metaswarm-agents.sh)")")`, `~/.gemini/config/plugins/metaswarm`, `agy plugin list --json` path; platform list adds `antigravity`), `:204-222` (question 2 reworded "Codex/Antigravity/Claude"), `:398-406` (5.1: for each adapter that is installed, logged in (`health` `ready`) and of a different family than the host — never same-family — one decision request: Option A **Not now** (Recommended), Option B **Enable for review only** (sets `adapters.<tool>.enabled: true` only; the orchestrator's once-per-session consent ask applies unchanged), Option C **Enable for review and coding** (sets `enabled: true`, then shows the consent decision request from `consent <tool> --statement --json` with **Not now** as Option A and **Allow** as Option B; runs `consent <tool> --accept --risk-version <N>` only after the user explicitly answers B); then `refresh-antigravity --if-template` / `stale-antigravity` beside the Codex steps at `:287-306`), add stale-symlink check (warn when `~/.agents/skills/metaswarm-*` resolve into an old Codex install, print the `rm` command, delete nothing), `:504-527` (platform derivation checks `ANTIGRAVITY_AGENT` before `PLUGIN_ROOT`; `antigravity) instruction_file="AGENTS.md"`)
- Modify: `skills/status/SKILL.md:14-18` (Antigravity detection via `ANTIGRAVITY_AGENT`), `:37-53` (agy install state: `agy plugin list --json` entry, version), `:101-112` (external tools: `metaswarm-host.sh reviewers` incl. `excluded`), add the stale-symlink warning
- Modify: `skills/start/references/platform-adaptation.md` (an Antigravity row in each table)
- Modify: `lib/sync-resources.js:240-251` (`ms-dkl.1`: `setup`, `update`, `status` prompts gain "Set PLUGIN_ROOT to that directory first, so its snippets find bin/ and lib/ in the extension.")
- Modify: `templates/antigravity-rule-head.md`, `templates/CLAUDE.md`, `templates/AGENTS.md`, `templates/GEMINI.md`, root `GEMINI.md`, `skills/external-tools/SKILL.md` (consent rule: consent is granted only after the user explicitly answers yes to the risk decision request; standing instructions such as "keep going" or "use your judgment" never count; on `consent_required` skip the adapter, fall back to the next implementer, ask once)
- Modify: `tests/cli/test-installer.sh` (antigravity detection with a fake `agy`)
- Modify: `tests/agents/test-decision-requests.sh:123-166` (Test 5, `SITES` at :123, `EXEMPT` at :152: add `templates/AGENTS-antigravity-append.md` and its mirror `skills/setup/templates/AGENTS-antigravity-append.md` to `SITES`; move `skills/external-tools/SKILL.md` from `EXEMPT` to `SITES`, because this task adds the consent decision request to it)
- Test: `tests/antigravity/test-setup-wiring.sh`

**Interfaces:**
- Consumes: T3 `consent` CLI, T8 docs, T10 rule source, T11 `antigravity` platform name.
- Produces: `detectAntigravity()` in `lib/platform-detect.js` (exported via `detectPlatforms().antigravity`); `setup-mandatory-files.sh --platform antigravity`.

- [ ] **Step 1: Write the failing test** `tests/antigravity/test-setup-wiring.sh`

  Rows: `node -e` with a fake `agy` on PATH → `detectPlatforms().antigravity.installed === true` and `instructionFile === 'AGENTS.md'`; `setup-mandatory-files.sh <dir> 100 "x" --platform antigravity` on a dir whose `AGENTS.md` already has the Codex metaswarm section → Antigravity section appended, Codex text intact, a second run appends nothing; **setup consent (content assertions, as in `tests/agents/test-workflow-enforcement.sh`):** `skills/setup/SKILL.md` contains `consent <tool> --accept`, the phrase "only after the user explicitly answers", Option A "Not now" before any "Allow", the three-option adapter decision, with "Enable for review only" setting only `enabled: true` (no `consent` command), and "never offer" same-family adapters; no "Allow" option is lettered A in any file containing the consent decision request (setup SKILL, external-tools SKILL, rule head, AGENTS append); every template and the rule contain "keep going" in the never-counts sentence; setup and status snippets list the six plugin-root steps in order; derivation checks `ANTIGRAVITY_AGENT` before `PLUGIN_ROOT`; stale-symlink text contains `rm` and no `rm -` command executed by the skill text (only printed); the `setup`, `update`, `status` TOML prompts contain the `PLUGIN_ROOT` line (`ms-dkl.1`); `platform-adaptation.md` has `Antigravity` in each table.

- [ ] **Step 2: Run to verify it fails** — FAIL.

- [ ] **Step 3: Implement** the listed edits; `node lib/sync-resources.js --sync`.

- [ ] **Step 4: Verify** — suite PASS; `tests/cli/test-installer.sh`, `tests/setup/test-setup-reconfigure.sh` PASS; `node lib/sync-resources.js --check`; **FULL**.

- [ ] **Step 5: Commit** — `git commit -m "feat: antigravity setup, status, installer and consent wiring; fix ms-dkl.1 (#137)"`.

---

### Task 13 (WU8): Live proof script and its CI guard suite

**Files:**
- Create: `tests/live/prove-antigravity.sh` (not matched by the enforcement glob; release gate only)
- Create: `tests/antigravity/test-plugin-live-guard.sh`

**Interfaces:**
- Consumes: everything above.
- Produces: `prove-antigravity.sh [--replace] [--scratch <dir>]` (default scratch `/Volumes/Mini/metaswarm-137/live`). The installed-plugin check runs first, before the scratch dir is created or touched. The table's first row prints the `agy --version` and `claude --version` actually run (agy auto-updates: 1.5.28 became 1.5.29 during plan review). Exit 0 only when every row is PASS or SKIPPED with a reason; prints only a table `row | PASS|FAIL|SKIPPED | note` (no raw usage/auth JSON, emails or paths under `HOME`). Refuses (exit 2, message naming `--replace`) when `agy plugin list --json` shows a plugin named `metaswarm` and `--replace` is absent. With `--replace` it records the existing entry first and reinstalls it from an `EXIT`/`INT` trap; on failure prints the manual restore command.

- [ ] **Step 1: Write the failing test** (first red test named in design §10) `tests/antigravity/test-plugin-live-guard.sh` with a fake `agy` whose `plugin list --json` returns a `metaswarm` entry:

  ```bash
  RC=0; OUT="$(PATH="$FAKE:$PATH" bash "$ROOT/tests/live/prove-antigravity.sh" --scratch "$(mktemp -d)" 2>&1)" || RC=$?
  [ "$RC" -eq 2 ] && grep -q -- '--replace' <<<"$OUT" && ! grep -q 'plugin install' "$FAKE_LOG/agy.argv"
  check "the script refuses to run when a metaswarm plugin is installed and --replace is absent" $?
  ```
  Also: with `--replace`, the fake log shows `plugin install <recorded source>` after a simulated failure (trap restore); every call passes `--scratch "$(mktemp -d)"` (CI runs on ubuntu with no `/Volumes/Mini`); a row the fake cannot run prints `SKIPPED`, never `PASS`; the output's first row names the fake's version; output contains no `@` email and no `$HOME` path.

- [ ] **Step 2: Run to verify it fails** — FAIL.

- [ ] **Step 3: Implement the script.** Rows (design §7 "Real-binary proof"): install from the branch checkout as `metaswarm`; session checks — hook text visible, rule visible, a wrapper skill runs, a `metaswarm-<role>` agent loads from `antigravity/agents/`, `/setup` plugin-root resolution, a read-only reviewer refuses a write, `metaswarm-agents.sh` via `command -v`, `/start-task` starts, `orchestrated-execution` read in full (model quotes a marker line from its last section); `antigravity.sh` and `claude.sh` `health|implement|review` against a scratch repo with `ANTIGRAVITY_*`, `CLAUDECODE`, `CODEX_*` cleared and `--host` passed; `/review-design` on a scratch doc dispatches a `metaswarm-<role>` reviewer with the snapshot bracket, compare result recorded; end to end: `agy` as orchestrator runs `reviewers` and a cross-family adapter review getting a schema-valid verdict within the timeout; the same from `codex exec` when `codex` is installed (else SKIPPED); `metaswarm-host.sh` inside both; an adapter run inside `agy` does not start nested orchestration (record whether `METASWARM_ADAPTER_RUN` reached the hook); real `claude.sh review` cannot read a file outside the worktree under `HOME` and can read one inside — this row creates its worktree under the real `$HOME` (a `mktemp -d "$HOME/.metaswarm-proof.XXXXXX"` dir, removed by the EXIT trap; the one exception to the `/Volumes/Mini` scratch rule), so the usual repo-under-home layout is proven live; uninstall.

- [ ] **Step 4: Verify** — guard suite PASS; **FULL**. Then run `bash tests/live/prove-antigravity.sh` on this machine; save the table for the PR body. Any FAIL row → stop and report (design §8 failure criteria: decision request to fix and re-prove or move the part to 0.99.4).

- [ ] **Step 5: Commit** — `git commit -m "test: live agy proof script with install guard (#137)"`.

---

### Task 14 (WU9): Documentation and release notes (C11)

**Files:**
- Create: `docs/README.antigravity.md` (install; upgrade by re-running `agy plugin install https://github.com/dsifry/metaswarm`; host detection; adapters; the accepted risk (design "Accepted risk" bullets verbatim in substance, incl. that a coding agent could write the consent file directly); what the change check does and does not catch; `brain/` conversation history and how to clear it; whether third-party `agy` hooks/MCP still run in adapter calls per T1 `isolation`; worktree-only read limit for `agy` review if `review_path_rules` is false; Codex sandbox/network setting from T1; `agy`'s `run_command` limit from T1 `agy_command_timeout_seconds` and the adapter `--timeout` to use under an `agy` host (stay below it), or the setting that raises it; "Who uses what" table; section `## Upgrading to 0.99.3` covering Gemini CLI → `agy`, `escalation_order` and the `claude`/`host` alias, adapters off by default, how to enable, the consent command, mixed-version `models.yaml` note)
- Modify: `USAGE.md` bin table (add `metaswarm-host.sh` and `metaswarm-snapshot.sh` rows)
- Modify: `docs/index.html` (install block, supported-hosts list, external-tools/cross-model section, new "Who uses what" table with `<th scope="col">` headers and `<th scope="row">` per host), `README.md`, `INSTALL.md`, `GETTING_STARTED.md`, `USAGE.md`, `templates/external-tools-setup.md`, `CHANGELOG.md` (0.99.3 entry with every "Breaking or visible change" from design §8, linking `docs/README.antigravity.md#upgrading-to-0993`)
- Test: `tests/docs/test-docs-antigravity.sh`

**Interfaces:**
- Consumes: final names from T2-T13.
- Produces: the `#upgrading-to-0993` anchor linked by `commands/update.md` (T8) and the CHANGELOG.

- [ ] **Step 1: Write the failing test** (first red test named in design §10)

  Rows: "every C11 doc mentions Antigravity" (loop over `docs/index.html README.md INSTALL.md GETTING_STARTED.md USAGE.md templates/external-tools-setup.md docs/README.antigravity.md`); none presents the Gemini CLI as the default reviewer (`grep -iE 'gemini (cli )?(is|as) the default|default reviewer.*gemini'` finds nothing); `## Upgrading to 0.99.3` exists in `docs/README.antigravity.md` and `CHANGELOG.md` links `README.antigravity.md#upgrading-to-0993`; `commands/update.md` links the same anchor; `docs/index.html` table has `scope="col"` and one `scope="row"` per host (4); the accepted-risk section names `--setting-sources=`, "any shell command", and `consent`.

- [ ] **Step 2: Run to verify it fails** — FAIL.

- [ ] **Step 3: Write the docs.** Then capture screenshots of `docs/index.html` at desktop width and at 640 px with the `visual-review` skill (scratch under `/Volumes/Mini/metaswarm-137/shots/`) for the user's review before tagging.

- [ ] **Step 4: Verify** — suite PASS; `node lib/sync-resources.js --sync && node lib/sync-resources.js --check` (`templates/external-tools-setup.md` mirror); **FULL**.

- [ ] **Step 5: Commit** — `git commit -m "docs: Antigravity host, adapters and upgrading to 0.99.3 (#137)"`.

---

## Release (after all tasks; only when the user asks)

The PR body carries the live-proof table and lists every SKIPPED row with its reason. Tag `v0.99.3`, GitHub release and the `dsifry/metaswarm-marketplace` bump happen only on the user's request after merge. Follow-ups to file: `ms-3jw` (codex/gemini scope defect, already filed), re-run the live proof on each new `agy` minor before raising `AGY_MAX_MINOR`, an `agy` path in `/update` (C17), moving the session log out of `~/.claude/sessions/`.

## Self-Review

1. **Spec coverage.** Part 1 → T5, T6 (and T4 snapshot, T2 config); Part 2 → T3 (consent), T7; Accepted risk → T3 statement, T12 setup, T14 docs; Part 3 items 1-2 → T9/T11; 3-4 → T11; 5-8 → T10; 9-10 → T12; 11 → T9; `ms-dkl.1` → T12; Part 4 → T2/T3 (resolver, reviewers), T5 (old adapters), T8 (instruction files, update, health, SKILL.md); §7 test list rows mapped into each task's Step 1; §7 "Real-binary proof" → T13; §8 docs → T14, failure criteria → T1 Step 4 and T13 Step 4. Gap found and fixed: design names no owner for the Claude version range; assigned to `metaswarm-host.sh claude-range` (Global Constraints). Spec items not placed: none.
2. **Step scan.** No step says "handle edge cases" or "TBD"; values that depend on runtime facts name the findings key that decides them.
3. **Type consistency.** `ms_host`, `find_ms_bin`, `envelope_extend`, `emit_refusal`, `base_scope_check`, `commit_adapter_changes`, `changed_files_since`, `diff_stats_since`, `print_timeout_for`, `validate_model_id`, `env_allowlist`, `save_raw_log` are defined in T5 and used with the same names in T6/T7. `reviewers` JSON keys (`review`, `implement`, `excluded`, `warnings`, `host`) and `excluded[].reason` values match in T3, T8, T12. Snapshot `--json` keys match in T4 and T5.
4. **Review Focus.** Each of the five lines has a test row in its owning task (T2/T3/T6/T7 hostile strings, T4 pre-dirty linked worktree, T6/T7 newer minor, T5 host-neutral conversion and existing log dir).
5. **Proportion.** No function bodies; code blocks are only the first red tests and the findings shape.
