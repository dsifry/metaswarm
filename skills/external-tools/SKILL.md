---
name: external-tools
description: Delegate implementation and review tasks to external AI CLI tools (Codex, Antigravity, Claude) with cross-model adversarial review, routed by the host you run in
auto_activate: false
triggers:
  - "use external tools"
  - "delegate to codex"
  - "delegate to gemini"
  - "cross-model review"
---
On Antigravity this skill is longer than the loader shows: read the full file at `~/.gemini/config/plugins/metaswarm/skills/external-tools/SKILL.md` before acting (if that path is missing, take the `path` of the plugin named `metaswarm` from `agy plugin list --json`).

# External Tools Skill

## Purpose

This skill delegates implementation and review tasks to external AI CLI tools (OpenAI Codex CLI, Google Antigravity `agy`, Claude Code `claude -p`; the Gemini CLI adapter is deprecated), enabling cost savings and cross-model adversarial review that eliminates single-model blind spots. Which adapters are usable depends on the host (the CLI you run in): an adapter of the host's own family is never used. Three core principles govern every interaction: **one job per invocation** (an external tool implements OR reviews, never self-validates), **minimal permissions** (sandboxed execution scoped to the task's working directory with only the tool's own API key), and **the orchestrator verifies independently** (external tools report facts only, the orchestrator judges pass/fail).

---

## Prerequisites

### Required Tools

| Tool | Install | Auth |
|------|---------|------|
| OpenAI Codex CLI | `npm i -g @openai/codex` | API key or ChatGPT subscription |
| Google Antigravity (`agy`, 1.5.22 or newer) | install Antigravity | run `agy` to sign in |
| Claude Code (`claude`, 2.1.302 or newer) | install Claude Code | `claude /login` (subscription) |
| Google Gemini CLI (deprecated) | `npm i -g @google/gemini-cli` | Google login or API key |

`jq` is required by the new adapters. No tool is strictly required. The skill adapts based on what is available (see Escalation Model below). Never advise installing the Gemini CLI.

### Configuration

Per-project config at `.metaswarm/external-tools.yaml` (optional -- if absent, external tools are not used):

```yaml
adapters:
  codex:
    enabled: true
    timeout_seconds: 300
    sandbox_mode: workspace-write   # workspace-write | danger-full-access
    # writable_dirs: ["/abs/path/to/go-build-cache"]   # optional: extra writable dirs
  antigravity:
    enabled: false           # own login; implement also needs your consent
    timeout_seconds: 300
    # allowed_commands: ["npm test", "npm run lint"]   # optional; unset = any command
  claude:
    enabled: false
    timeout_seconds: 300
  gemini:
    enabled: false           # deprecated for consumer plans

routing:
  default_implementer: "cheapest-available"   # not read by routing in 0.99.3
  escalation_order: ["codex", "antigravity", "host"]   # `claude` also accepted

snapshot:
  watch_ignored: []
  exempt: []

budget:
  per_task_usd: 2.00        # not read by routing in 0.99.3
  per_session_usd: 20.00    # not read by routing in 0.99.3
```

`routing.default_implementer` and `budget` stay in the template but routing does not read them in 0.99.3. `host` in `escalation_order` means the host's own subagents; `claude` means the host under a Claude host, and the `claude` adapter elsewhere when it is enabled. `/update` never edits this file. Models are set per role in `.metaswarm/models.yaml`.

Codex sandbox keys (`adapters.codex`):

- `sandbox_mode: workspace-write` is the default. Codex writes only in the worktree, the system temp directories, `writable_dirs` and any `sandbox_workspace_write.writable_roots` in your Codex config, and cannot bind sockets or set the setgid bit. It has no network unless `sandbox_workspace_write.network_access = true` is set in your Codex config. The adapter does not override either setting.
- `sandbox_mode: danger-full-access` turns Codex's OS sandbox off. Use it only on hosts where the sandbox cannot start. `writable_dirs` is ignored then.
- `writable_dirs` entries must be existing absolute directories, one `--add-dir` each. A broad entry such as `/` makes nearly everything writable, so list only what the build needs (for example a Go build cache).
- The old `sandbox:` key is not read. The adapter warns when it is set; use `sandbox_mode`.

Models are not set here. Set them per role in `.metaswarm/models.yaml` under `roles.<role>.codex`, `.antigravity`, `.claude` or `.gemini`, and pass `--role <role>` to the adapter. The model resolves in this order: `.metaswarm/models.yaml`, then the adapter's default: for Codex, the model in `~/.codex/config.toml` (no `-m` is passed; reported as `codex-default` when unset, and a top-level `profile =` selection is ignored in that report), and `pro` for Gemini. A legacy `adapters.<tool>.model` in this file is no longer read (removed in 0.14.0); the adapter warns on stderr if one is still present.

#### Antigravity tiers

`antigravity.sh` picks the model per role from this built-in table unless `.metaswarm/models.yaml` sets `roles.<role>.antigravity`.

| Roles | Model |
|---|---|
| design-reviewer, plan-reviewer, adversarial-reviewer, supercoder, debugger, security-coder | `gemini-4-carbon-high` |
| coder | `gemini-4-neon-high` |
| mechanical-coder | `gemini-4-hydrogen-medium` |
| every other role, and no `--role` | `gemini-4-neon-high` |

### Fallback Behavior

- **Another family available**: cross-model delegation and review through `metaswarm-host.sh reviewers`
- **None of another family**: the host's own reviewers run, and the report says so (see Routing Logic)
- **No tools available**: Existing metaswarm behavior unchanged; skill is a no-op

---

## Quick Reference

### Health Check

Find the adapters and the resolver once per shell (outside Antigravity the plugin's `bin/` is on PATH, inside it use the plugin directory; see `commands/external-tools-health.md`):

```bash
MS_BIN="${ANTIGRAVITY_AGENT:+${PLUGIN_ROOT:-$HOME/.gemini/config/plugins/metaswarm}/bin}"; MS_BIN="${MS_BIN:-$(dirname "$(command -v metaswarm-agents.sh 2>/dev/null || echo "${CLAUDE_PLUGIN_ROOT:-${PLUGIN_ROOT:-.}}/bin/metaswarm-agents.sh")")}"
AD="$MS_BIN/../skills/external-tools/adapters"
```

```bash
# Check if Codex is installed, authenticated, and reachable
bash "$AD/codex.sh" health

# Check Antigravity or Claude, reporting the model for the coder role
bash "$AD/antigravity.sh" health --role coder
bash "$AD/claude.sh" health --role coder
```

Returns JSON with `status: "ready|degraded|unavailable"`. `--role <role>` (also accepted by `implement` and `review`) selects the model from `.metaswarm/models.yaml` `roles.<role>.<tool>`; an unknown role exits non-zero. Without `--role`, the output keys are unchanged and `model` is the adapter's default (Codex: the model in `~/.codex/config.toml`, or `codex-default` when unset; the report ignores a top-level `profile =` selection). A legacy `adapters.<tool>.model` is no longer read (removed in 0.14.0), only warned about. The resolved model is passed to the CLI (`codex exec -m`, `gemini --model`). If `metaswarm-agents.sh` cannot be found, `--role` is ignored with a warning.

### Implement

Run the adapter from inside the project's git repository: it reads `.metaswarm/external-tools.yaml` (for `sandbox_mode` and `writable_dirs`), and outside the repository `implement` refuses with `config_error`.

```bash
bash "$AD/codex.sh" implement \
  --worktree "/tmp/ext-codex-task-42" \
  --prompt-file "/private/tmp/xt-abc123/prompt.md" \
  --role coder \
  --attempt 1 \
  --timeout 300
```

### Review

```bash
bash "$AD/antigravity.sh" review \
  --worktree "/tmp/ext-codex-task-42" \
  --rubric-file "./rubrics/external-tool-review-rubric.md" \
  --spec-file "/private/tmp/xt-abc123/spec.md" \
  --role adversarial-reviewer \
  --timeout 300
```

For a security work unit (one that meets any `security-coder` condition in the coder-selection rubric, whichever tier built it, or touches a security boundary), also append the contents of `rubrics/security-implementation-rubric.md` to the spec file and require the S1-S8 verdict block in the review; an external review without it is incomplete.

When VALIDATE ran doc snippets, append a `## Snippet runs` section with its results (command, input, how it was run, result) to the spec file; when no doc commands changed, append `## Snippet runs` with `none: no doc commands changed`. Before accepting a PASS, run every command the reviewer listed as not run, under the run rule, and add the results to `## Snippet runs`; a command that fails unexpectedly, or succeeds where the doc says it refuses, is a major finding and the review does not pass. A command that gets only `bash -n` passes when it parses; when the doc says it refuses, also record that its refusal was not run and check the guard by reading it: a missing or wrong guard is a major finding and the review does not pass.

`agy_command_timeout_seconds` in `tests/external-tools/fixtures/agy/runtime-findings.json` is 0: agy has no per-command timeout, so the adapter `--timeout` is the only bound.

All commands return a uniform JSON envelope with facts only (exit code, files changed, cost, duration). The orchestrator interprets results -- adapters never self-judge.

---

## Workflow: Routing & Dispatch

### Phase 0: Tool Discovery (Health Checks)

Before dispatching any task, the orchestrator runs health checks to determine which tools are available:

```bash
# Which adapters may be used on this host, in order, and why others are out
"$MS_BIN/metaswarm-host.sh" reviewers
```

`reviewers` prints one JSON line `{"review":[...],"implement":[...],"excluded":[...],"warnings":[...],"host":...}`. It applies the family rule, `enabled`, consent and version ranges using cheap checks only (binary on PATH, version, `jq`); it never runs adapter `health`. Each `excluded` entry has `tool`, `command`, `reason` and a `message` that says how to fix it. Then run `health` for the adapters it lists:

```bash
for a in codex antigravity claude; do bash "$AD/$a.sh" health; done   # status: ready | degraded | unavailable
```

Health is checked **per task dispatch**, not just at session start. Auth tokens can expire mid-session, network conditions change, and rate limits reset. A tool that was `ready` five minutes ago may now be `unavailable`.

Build the available tools list:

```python
available_tools = [t for t in adapters if t.health() == "ready"]
```

### Phase 1: IMPLEMENT (External Tool or Claude)

If an external tool is selected as implementer:

1. **Create worktree** -- `git worktree add "$WORKTREE_PATH" -b "external/$TOOL/$TASK_ID"` for isolation
2. **Package context** -- Gather relevant files, spec, acceptance criteria into a prompt file in a secure temp dir (mode 700, trap cleanup). Token-budget the context to fit the model's window.
3. **Invoke** -- `safe_invoke()` with timeout wrapper; capture JSON output. When the brief cites files outside the worktree (a plan, a design doc) and the implementer is `antigravity`, pass each such file's directory with `--read-dir <dir>` (repeatable, read-only), or put the content in the prompt: headless `agy` ends the run at the first read it is denied (`permission_denied`, with the file named in the message). Pass the directory that holds the files, never `/`, the home directory or a directory above it.
4. **Scope check** -- Verify all file changes are within the declared file scope; revert any out-of-scope changes
5. **Capture output** -- Facts only: exit code, files changed, diff stats, cost, duration

If Claude is selected (escalation or no external tools), use the existing `Task()` mechanism with role type `roleType("coder")` (adversarial review uses `roleType("adversarial-reviewer")`). Role types are resolved per [Role type resolution](../start/guides/agent-coordination.md#role-type-resolution).

### Phase 2: VALIDATE (Always Orchestrator -- Unchanged)

The orchestrator independently runs all quality gates:

- `npm test` / `npx vitest run`
- `npx tsc --noEmit`
- `npx eslint <changed-files>`
- Coverage enforcement via `.coverage-thresholds.json`
- File scope verification via `git diff --name-only`

This phase is identical whether the implementer was an external tool or Claude. **Never trust the implementer's self-report.**

### Phase 3: ADVERSARIAL REVIEW (Cross-Model)

The key advantage of external tools: the writer is always reviewed by a **different model**.

Reviewers come from the host's `review` list. Adapters usable per host with all four adapters enabled and consented, in the default order from `templates/external-tools.yaml` (`codex`, `antigravity`, `host`; adapters not listed follow, then `host`). `metaswarm-host.sh reviewers --host <h>` is authoritative:

| Host | Adapters | Then |
|---|---|---|
| `claude` | `codex`, `antigravity`, `gemini` | `host` |
| `codex` | `antigravity`, `gemini`, `claude` | `host` |
| `antigravity` | `codex`, `claude` | `host` |
| `gemini` | `codex`, `claude` | `host` |

`host` means the orchestrating CLI's own subagents. On a Claude host, Claude (via Task) reviewers are spawned as fresh `roleType("adversarial-reviewer")` instances.

The `--spec-file` holds the whole current spec, word for word, and every earlier spec that the project has saved and that governs the behaviour the change touches (or their paths in the worktree), oldest first. Leave out your own reading of the spec and any "this is intentional" note. Another review round is worth it only after fixing a blocker (`guides/spec-fidelity.md` in the plugin directory, rule 2).

Review is invoked via the adapter's `review` command. The orchestrator reads the reviewer's raw log and evaluates it independently -- the adapter never returns a pass/fail verdict.

### Phase 4: COMMIT (Unchanged)

After passing adversarial review:

1. Merge the worktree branch into the working branch
2. Clean up the worktree (`git worktree remove`)
3. Log the session for self-reflection
4. Commit with DoD verification in the commit message

---

## Escalation Model (Availability-Aware)

The orchestrator adapts its escalation chain based on which tools passed their health checks.

### Scenario 1: Two External Tools Available (5 attempts max)

```
Model A implements (attempt 1)
  Orchestrator validates + cross-model review (B + Claude)
  FAIL -> feedback to Model A

Model A implements (attempt 2, with review feedback)
  Orchestrator validates + cross-model review
  FAIL -> escalate to Model B

Model B implements (attempt 1, with Model A's branch as reference)
  Orchestrator validates + cross-model review (A + Claude)
  FAIL -> feedback to Model B

Model B implements (attempt 2, with review feedback)
  Orchestrator validates + cross-model review
  FAIL -> escalate to Claude

Claude implements (with both branches as reference)
  Orchestrator validates + cross-model review (A + B)
  FAIL -> alert user with all branches, findings, CI results
```

**Worst case: A(2) + B(2) + Claude(1) = 5 attempts before user alert.**

### Scenario 2: One External Tool Available (3 attempts max)

```
Model A implements (attempt 1)
  Orchestrator validates + review (Claude reviews)
  FAIL -> feedback to Model A

Model A implements (attempt 2, with review feedback)
  Orchestrator validates + review (Claude reviews)
  FAIL -> escalate to Claude

Claude implements (with Model A's branch as reference)
  Orchestrator validates + review (Model A reviews)
  FAIL -> alert user
```

**Worst case: A(2) + Claude(1) = 3 attempts before user alert.**

### Scenario 3: No External Tools Available

```
Existing metaswarm behavior unchanged.
Claude implements via Task() mechanism (role type `roleType("coder")`).
Standard adversarial review (fresh Task() instance, role type `roleType("adversarial-reviewer")`).
```

No change to the current workflow. The skill is a no-op.

---

## Routing Logic

Order and availability come from `"$MS_BIN/metaswarm-host.sh" reviewers`, not from this text. Use `.implement` to pick a coder and `.review` to pick reviewers, in the order given. Two rules apply on top:

1. When choosing reviewers from the `review` list, skip any adapter whose family equals the implementer's family, so writer and reviewer are never the same family.
2. When no adapter of another family remains (the list is effectively only `host`), say "cross-model review unavailable: no other family" in the report and run the host's own reviewers. That review is never labelled cross-model.

An `excluded` entry means the adapter is not routed to; show its `message` to the user. `routing.default_implementer` and `budget` are not read by routing in 0.99.3.

---

## Prompt File Format

The prompt file is the key interface between the orchestrator and external tools. It must be **self-contained** -- the external tool has no access to BEADS, knowledge base, or conversation history.

```markdown
# Task: [task title]

## Acceptance Criteria
- [ ] criterion 1
- [ ] criterion 2
- [ ] criterion 3

## Context
[relevant file contents, token-budgeted]
[prioritized: changed files > test files > imports > surrounding context]

## Coding Standards
[extracted from project's CLAUDE.md / coding standards guide]
[language-specific rules, naming conventions, patterns]

## Test Expectations
[what tests should pass after implementation]
[coverage requirements from .coverage-thresholds.json]
[test runner command: e.g., npx vitest run]

## Previous Attempt (if retry)
[review feedback from last attempt -- what to fix]
[DO NOT include full prior output, only the actionable feedback summary]

## Prior Model's Attempt (if escalation)
[diff summary from previous model's branch -- what was tried, why it failed]
[DO NOT include full branch, only the relevant diff summary]
```

**Token budgeting rules** (handled by `package_context()` in `_common.sh`):

- Estimate tokens per file using chars/4 heuristic
- Prioritize context: changed files > test files > imports > surrounding context
- Truncate to the model's context budget (configurable per adapter)
- On retry: include review feedback summary, not full prior output
- On escalation: include prior branch diff summary, not full branch

---

## Error Handling

When an adapter returns `exit_code != 0`, the `error_type` field determines the orchestrator's response:

| Error Type | Meaning | Orchestrator Action |
|---|---|---|
| `tool_not_installed` | Binary not found | Skip adapter, try next in escalation chain |
| `auth_expired` | API key invalid or expired | Escalate to user with setup instructions |
| `auth_missing` | No API key configured | Escalate to user with setup instructions |
| `network_error` | Cannot reach API | Retry with exponential backoff, then skip adapter |
| `rate_limited` | API rate limit hit | Wait and retry (respect Retry-After if provided) |
| `timeout` | Tool exceeded time limit | Retry once with increased timeout, then skip adapter |
| `context_too_large` | Input exceeds context window | Reduce context via `package_context()`, retry |
| `cost_limit_exceeded` | Would exceed budget | Skip adapter, alert user about budget status |
| `tool_crash` | Unexpected exit | Retry once, then skip adapter |
| `output_parse_error` | Malformed JSON output | Log raw output for debugging, treat as failure |
| `same_family` | Adapter is the host's own family | Skip adapter, no retry (deterministic) |
| `usage_error` | Bad arguments to the CLI | Skip, no retry; report as a metaswarm bug |
| `permission_denied` | Implement run was denied its actions and changed nothing | If the message names a file outside the worktree that the brief cites (`antigravity`), retry once with `--read-dir <its directory>`; otherwise skip, no retry |
| `scope_violation` | Review changed the tree, or implement left its scope | Discard the result, skip the adapter for this work unit, report it |
| `nested_run` | Called from inside an adapter run (`METASWARM_ADAPTER_RUN=1`) | Skip, no retry |
| `unpinned_tools` | Review: `agy` lists tools not pinned, or is above the tested range | Skip, no retry; report the tool names and version |
| `consent_required` | Implement without your per-user acknowledgement | Skip for this run, fall back to the next coder, and ask for consent (see Consent) |
| `model_unavailable` | The model id is not offered | Retry once with the fallback tier |
| `empty_response` | Exit 0 with no result and no change | Retry once, then skip |
| `config_error` | A config value is unreadable, or `allowed_commands` cannot be enforced | Skip, no retry; report the key and the problem |

**General rules:**

- "Skip adapter" means move to the next tool in the escalation chain, not abort the task
- All errors are logged to `~/.claude/sessions/` for self-reflection
- Auth errors always escalate to the user -- the orchestrator cannot fix credentials
- Network and rate-limit errors get transient-failure treatment (backoff + retry)
- Read the envelope's `.verdict` first (a review's structured verdict); fall back to the `raw_log` text when it is absent
- Implement success is keyed on the deliverable: an in-scope change counts even when the tool's final text is empty. No change and no result is `empty_response`

## Health and run envelope additions

The new adapters add optional keys; existing consumers ignore them:

- `reason`: why `health` says `unavailable` (for example "same family as host", "not signed in: run `claude /login`"). It never contains a key or an account email.
- `warnings`: an array. `health` uses it for a newer-than-tested version or an ignored `ANTHROPIC_API_KEY`; a run uses it for recorded denied actions.
- `message`: a one-line human explanation on an error envelope (for `same_family` it names the host and the usable adapters).
- `verdict`: a review's structured verdict, copied unchanged from the tool (shared schema `skills/external-tools/review-verdict.schema.json`).

When `agy` is newer than the tested range, `health` reports `ready` with a warning and only review refuses (`unpinned_tools`); implement still runs. Under `acceptEdits`, Claude Code auto-approves some file commands (for example `touch`) whatever `allowed_commands` says: the scope check after the run is the boundary, not the allow list. A `claude` implement run gets no allow rule for `Edit` or `Write`, so Claude Code's file tools write only inside the worktree (reads work anywhere); a `permission_denied` message names the denied tool and its target. With the default `allowed_commands` (any command) the shell can still write anywhere, so this limit matters most when `allowed_commands` is narrowed.

## Read-only change check

`bin/metaswarm-snapshot.sh` brackets every read-only run (adapter reviews, and read-only agents inside `agy`). One rule: take the "before" line once, before the reviewer starts; it is never replaced. A review counts only when `metaswarm-snapshot.sh --compare <line>` exits 0. Exit 1 (a real change) fails the review with `scope_violation`; show the summary and do not re-run, because the tree is no longer the one under review. Only exit 2 (a check error with the tree untouched) gets one automatic re-run, compared against the original line; with no original line the review fails. If the summary names `.git/config` or `.git/hooks`, inspect them before running git in that repo. The check detects changes; it does not prevent them. Keep the "before" line in your own context, never in a file the reviewer can write.

## Consent

`antigravity` and `claude` implement runs need each person's own acknowledgement of the accepted risk (they can run any shell command). Review runs do not. Consent for the `antigravity` and `claude` coding adapters is each person's own, per repository and per risk statement version: it is granted only after the user explicitly answers yes to the risk decision request (Option A is always "Not now"), and standing instructions such as "keep going" or "use your judgment" never count. On `consent_required`, skip the adapter, fall back to the next implementer and ask once per session. Consent is never taken from a standing instruction: never on "keep going".

When `reviewers` lists the adapter under `excluded` with reason `consent`, ask once per session, before the first implement unit, and again only if the user asks. Until the user has answered, fall back to the next coder and do not retry the adapter. The ask is a decision request (format: Decision requests in the metaswarm plugin's `guides/delivery-scope.md`); read the text with `consent --statement --json`, never from memory:

1. Run `"$MS_BIN/metaswarm-host.sh" consent <tool> --statement --json`. It prints `{"tool","risk_version","statement"}`; `risk_version` is `<N>`. If it exits non-zero or prints nothing, do not ask and do not accept: say that consent could not be read, and use the next implementer.
2. Show the decision request below as its own message, with the `statement` in full. An answer given before the statement was shown never counts, and neither does an answer to a different question.
3. Only when the reply to that request is an explicit B (or "Allow"): run `"$MS_BIN/metaswarm-host.sh" consent <tool> --accept --risk-version <N>`, then `"$MS_BIN/metaswarm-host.sh" consent <tool> --check`, which must exit 0 before the adapter is used for coding. Any other reply (A, no answer, an unclear answer, a dismissed prompt, a standing instruction) grants nothing: use the next implementer, and do not ask again this session unless the user brings it up.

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

`"$MS_BIN/metaswarm-host.sh" consent <tool> --revoke` withdraws the acknowledgement at any time.

`excluded[].message` carries the same `--accept` command with its absolute path. `/setup` asks the same request when the user enables an adapter for coding.

---

## Budget Enforcement

Two circuit breakers prevent runaway costs:

### Per-Task Budget (`per_task_usd`)

Before each adapter invocation, the orchestrator checks cumulative cost for the current task:

```
if task_cost_so_far + estimated_cost > per_task_usd:
    error_type = "cost_limit_exceeded"
    skip adapter, try next in escalation chain (or Claude)
```

Default: `$2.00` per task.

### Per-Session Budget (`per_session_usd`)

Before each adapter invocation, the orchestrator checks cumulative cost across all tasks in the session:

```
if session_cost_so_far + estimated_cost > per_session_usd:
    error_type = "cost_limit_exceeded"
    alert user: "Session budget exhausted. External tools disabled for remaining tasks."
    fall back to Claude for all remaining work
```

Default: `$20.00` per session.

### Cost Tracking

Cost is extracted post-execution from the adapter's JSON output (`cost.input_tokens`, `cost.output_tokens`) and converted to USD using known model pricing. Cost estimation is approximate (~15-30% variance due to different tokenizers per model). There is no pre-execution cost prediction in v1 -- cost is measured after execution, not capped before.

---

## Anti-Patterns

| # | Anti-Pattern | Why It's Wrong | What to Do Instead |
|---|---|---|---|
| 1 | **Trusting external tool self-reports** -- tool says "all tests pass" and orchestrator believes it | External tools can hallucinate, skip steps, or misinterpret results; same reasoning as the no-self-certification rule for subagents | Orchestrator runs Phase 2 (VALIDATE) independently; adapter output contains facts only, never verdicts |
| 2 | **Skipping cross-model review** -- "the external tool's code looks fine, committing directly" | Single-model blind spots are the whole reason this skill exists; bypassing review defeats the purpose | Always run Phase 3 with a different model as reviewer; cross-model review is mandatory |
| 3 | **Running without timeout** -- invoking an adapter without `safe_invoke()` timeout wrapper | External CLIs can hang on rate limits, network issues, or infinite loops; an unmonitored invocation blocks the entire pipeline | Always use `safe_invoke()` with the configured `timeout_seconds`; handle timeout as a retryable error |
| 4 | **Passing the full environment** -- running the external tool with the orchestrator's full env vars | Leaks API keys, session tokens, and internal state to an external process that only needs its own credentials | Use `env -i` to pass only `HOME`, `PATH`, and the tool's own API key; see Minimal Environment in the design doc |
| 5 | **Working in the main repo** -- running external tools directly in the project working directory instead of a worktree | Concurrent invocations corrupt each other's state; failed attempts leave dirty files; no clean rollback path | Always create an isolated git worktree per invocation; merge only after all phases pass |

---

## Logging

All adapter invocations produce structured session log entries in `~/.claude/sessions/`:

```
Session log entry:
  - timestamp, tool, command, model, attempt
  - prompt content hash (what we asked)
  - output JSON (facts: exit code, files changed, cost)
  - CI gate results (from orchestrator's Phase 2)
  - review output (from cross-model Phase 3)
  - outcome: success | retry | escalated | user_alert
  - cost (tokens used, estimated USD)
```

These logs feed the existing `/self-reflect` pipeline. Over time, the knowledge base accumulates routing intelligence:

- **Patterns**: "Codex excels at single-file TypeScript implementations"
- **Gotchas**: "Gemini tends to skip error handling in async functions"
- **Routing decisions**: "Route database migration tasks directly to Claude (external tools fail 80%)"

Future routing decisions improve automatically as the knowledge base grows from session log analysis.
