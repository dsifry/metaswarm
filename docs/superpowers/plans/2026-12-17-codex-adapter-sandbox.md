# Codex adapter: current codex-cli flags, stdin prompt, configurable sandbox Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking. (In this repo the user picks the execution method; see CLAUDE.md "Execution Method Choice".)

**Goal:** Ship metaswarm 0.99.5 with a Codex adapter that works on current codex-cli (0.177+) for implement and review, never hangs on an open stdin, has a configurable sandbox (decision 1 = A), and tells Codex what its sandbox allows.

**Architecture:** `skills/external-tools/adapters/codex.sh` passes `-s <mode>` instead of the removed `--full-auto`, and sends every prompt on stdin (`-` plus `safe_invoke --stdin <file>`). Two new Codex-only keys are read through the one config reader, `bin/metaswarm-host.sh config`: `adapters.codex.sandbox_mode` and `adapters.codex.writable_dirs`. The legacy `sandbox:` key stays unused and only triggers a warning. A strict fake `codex` in a new test file rejects unknown flags with exit 2, as the real CLI does.

**Tech Stack:** Bash 3.2-compatible shell, `jq`, `git`, codex-cli ≥ 0.177 (live-tested 0.177.4 on macOS, parse-tested 0.179.0 on Linux).

**Spec:** GitHub issues #149, #148, #150, #46 (dsifry/metaswarm), and the user's decisions: one PR for P0+P1 (decision 2 = B); sandbox config Option A (decision 1 = A). Beads epic `ms-q8k` (closes `ms-8qw`).

**Live facts this plan relies on (2026-12-17, codex-cli 0.177.4):** `codex exec --full-auto` exits 2 ("unexpected argument"). `-s workspace-write` refuses a write outside the workspace ("Operation not permitted"). `--add-dir <dir>` on `exec` makes `<dir>` writable. With the prompt passed as an argument and stdin open, Codex waits for EOF; with `-` and the prompt file on stdin it ends normally even when the caller's stdin is open. Under workspace-write, shell commands have no network and binding a socket fails with EPERM (#150).

## Global Constraints

- TDD in every task: red test, watch it fail, minimal code, green, commit. Never `--no-verify`.
- Full suite (FULL below) = the `.coverage-thresholds.json` enforcement command: `bash -c "$(jq -r .enforcement.command .coverage-thresholds.json)"`. There is no `npm test` script.
- `bin/*` and `templates/*` have generated mirrors (`skills/setup/bin/`, `skills/setup/templates/`). Edit sources only, then `node lib/sync-resources.js --sync`; finish with `--check` → `All resources are in sync.`
- No `--full-auto` anywhere in shipped files (CHANGELOG and `docs/plans/`, `docs/superpowers/` history excepted).
- Envelope fixtures in `tests/external-tools/fixtures/legacy` stay byte-identical.
- Tests never touch the user's real `~/.codex` (set `CODEX_HOME`), and the strict fake is the only `codex` on PATH for adapter runs. One exception: the drift test (Task 1) runs the real `codex exec --help` (help output only, no login, `CODEX_HOME` set to a temp dir).
- Every new codex.sh test puts this repo's `bin/` right after the fake dir on PATH (`PATH="$FAKE:$REPO_ROOT/bin:$PATH"`), so an older installed `metaswarm-host.sh` on the user's PATH is never the one under test. The Task 5 live check does the same. Tests that need a missing or stale resolver build a controlled PATH (`$FAKE:$JQBIN:/usr/bin:/bin`, with `JQBIN` holding jq and git symlinks as `test-adapter-common.sh:240-244` does) and unset `CLAUDE_PLUGIN_ROOT` and `PLUGIN_ROOT`.
- CI installs the latest codex-cli (`npm i -g @openai/codex`) so the drift test runs there (user decision, plan review round 1: Option A). Locally it prints `SKIP` when no real codex is installed.
- Version 0.99.5 in exactly these five files: `package.json`, `.claude-plugin/plugin.json`, `.codex-plugin/plugin.json`, `.antigravity-plugin/plugin.json`, `gemini-extension.json` (`tests/antigravity/test-plugin-agents.sh:125` checks they agree).
- Refusals use the existing `emit_refusal <tool> <command> <model> <attempt> <error_type> <message>` (`_common.sh:1076-1094`; `cl_refuse` in claude.sh:317-320 wraps it). `_common.sh` is not changed.

## Decided names and values

- `adapters.codex.sandbox_mode`: string, `workspace-write` (default when unset) or `danger-full-access`. Any other value refuses implement with `config_error`.
- `adapters.codex.writable_dirs`: list of absolute paths to existing directories; each becomes one `--add-dir <dir>` on implement under workspace-write, in list order, duplicates passed once. An empty list `[]` means no extra dirs. A single string instead of a list, a relative path, a missing directory, or an entry with a newline refuses implement with `config_error` (the host reader already refuses a non-list with exit 2). A directory inside the worktree or a symlink is passed as given (Codex resolves it). In the prompt the dirs are listed one per line. Under danger-full-access the list is ignored, with a stderr warning.
- `adapters.codex.sandbox` (legacy): readable only so the adapter can warn. When it is set, implement and review print to stderr: `warning: adapters.codex.sandbox is not read; set adapters.codex.sandbox_mode (workspace-write | danger-full-access) instead`. It never changes the mode.
- Review always runs `--sandbox read-only` and gets no `--add-dir`. It reads only the legacy `sandbox` key, best-effort, for the warning: any read failure is ignored silently and review runs.
- The config is unreadable (the file does not parse, or the adapter runs outside the project's git repository) → implement refuses with `config_error`, as claude.sh:669 does. A missing file means "nothing configured" (workspace-write, no extra dirs).
- The resolver `metaswarm-host.sh` cannot be found (`ms_host` returns 98; a copied install, which `find_ms_bin` at `_common.sh:99-133` and `tests/agents/test-adapter-models.sh:203-207` support) → implement does NOT refuse: it runs workspace-write with no extra dirs and prints `warning: metaswarm-host.sh not found; adapters.codex.sandbox_mode and writable_dirs are not read (using workspace-write)`. This keeps today's behaviour on copied installs and never widens the sandbox. Detect this case before calling `ms_config_value` (check `find_ms_bin`/`ms_host` availability the way claude.sh:516-543 sets `CL_RESOLVER_DOWN`), so it is not mistaken for an unreadable config.
- A resolver is found but predates these keys (`find_ms_bin` prefers `command -v metaswarm-host.sh`, which can be an older installed plugin whose `config_key` exits 2 for unknown keys): probe it once with `ms_host config adapters.codex.sandbox_mode --config <an empty file in the adapter's tmp dir>` (created with `mktemp` and removed right after, before the refusal checks and before `create_secure_tmp`; not `/dev/null`: `config_load` refuses a non-regular file; checked 2026-12-17: today's resolver exits 2 "not readable through this command" for this key, and exits 0 with `value: null` for a known key on an empty file). A resolver that knows the key prints `{"key":…,"value":null}` and exits 0; any other result means "stale resolver", handled like a missing one: warn `warning: metaswarm-host.sh at <path> does not know adapters.codex.sandbox_mode (older metaswarm on PATH); using workspace-write` and run workspace-write with no extra dirs. Only after a successful probe does a failed read mean an unreadable config (`config_error`).
- Config paths: `ms_config_value` resolves the config from the current directory via `ms_config_path`; codex.sh never changes directory, so nothing else is needed.

## Review Focus

1. **The caller's stdin is open** (Claude Code's Bash tool, `sleep 60 | codex.sh …`): implement and review must end; a test pipes `sleep 30` in under a 20 s limit (Task 1).
2. **A large prompt, or one starting with `-`**: travels on stdin, never in argv, and is byte-identical to the prompt file (Task 1).
3. **A writable_dirs entry with a space**: arrives as one `--add-dir` argument (Task 3).
4. **An existing config copied from the old template (`sandbox: none`)**: the mode stays workspace-write, and the warning is printed (Task 3).
5. **Running the adapter outside the project's git repo**: implement refuses with `config_error` and the message says to run it from inside the repository, never silently dropping a configured danger-full-access (Task 3). A copied install with no resolver is the one exception: it warns and runs workspace-write (Task 3).

---

### Task 1: P0 — current codex-cli argv, prompt on stdin, strict fake CLI

**Files:**
- Create: `tests/external-tools/test-codex-adapter.sh`
- Modify: `.github/workflows/ci.yml` (install codex-cli)
- Modify: `skills/external-tools/adapters/codex.sh:6-7,160-185,330-400,484-517`

**Interfaces:**
- Produces: the strict fake `codex` (function `make_strict_codex <dir>` in the new test file); the argv shape `exec -s <mode> --json [-m M] -C <worktree> [--add-dir D]... -` for implement and `exec --sandbox read-only --json [-m M] -C <worktree> -` for review; the prompt file `$tmp_dir/prompt.md` (mode 600) that Tasks 3–4 extend.

- [ ] **Step 1: Write the strict fake and failing tests.** The fake logs argv (one line), stdin (to `codex.stdin`) and accepts only: `--version`; `login status`; `exec` followed by `--json`, `-s`/`--sandbox` with `read-only|workspace-write|danger-full-access`, `--add-dir <d>`, `-m <m>`, `-C <d>`, `-c <k=v>`, `--skip-git-repo-check`, and the single positional `-`. Anything else: print `error: unexpected argument '<arg>' found` to stderr, exit 2. With `-` it reads stdin with `cat` (so an unclosed stdin hangs it), then prints `{"type":"turn.completed","usage":{"input_tokens":1,"output_tokens":1}}`. Tests (each run in a fresh git project, `CODEX_HOME` set to a temp dir):
  - `implement exits 0 under the strict fake` and `review exits 0 under the strict fake`.
  - `implement argv has -s workspace-write and no --full-auto`; `review argv has --sandbox read-only`.
  - `implement/review argv ends with - and does not contain the prompt text` (prompt contains a unique marker `MARKER-7f3a` and starts with `--not-a-flag`).
  - `implement stdin equals the prompt file` (for Task 1: `cmp` against the file; Task 4 changes this to "starts with the prompt file").
  - `implement and review end within 20 s with stdin left open`: hold a FIFO open as the adapter's stdin (`mkfifo f; sleep 60 > f & pid=$!; perl -e 'alarm 20; exec @ARGV' bash codex.sh … < f; rc=$?; kill $pid`), so the test takes seconds, not the sleep's length; rc must not be 142. (Without coreutils `timeout`, e.g. stock macOS, `safe_invoke`'s background fallback already gives /dev/null as stdin, so this test goes red only where `timeout` exists, as in Linux CI; the argv checks are red everywhere.)
  - `drift: every flag the adapter passes is in the real codex exec --help`: runs when a real `codex` is on the original PATH (always in CI, see Step 3b; locally prints `SKIP` otherwise). Collect the argv the strict fake logged for the default implement and for review (Task 3 extends this to danger-full-access and `--add-dir`), keep only tokens starting with `-` other than the lone `-`, drop flag values, and require each flag to appear on an option-definition line of `codex exec --help` (lines matching `^[[:space:]]+(-[A-Za-z], )?--?[A-Za-z]`), not just anywhere in the text. Also require each `-s`/`--sandbox` value the adapter passes to appear in that option's `[possible values: …]`. Also require every flag the fake accepts after `exec` (not `--version` or `login status`) to appear there, so the fake's list cannot drift from the real CLI. When `CI=true` and no real codex is found, the test FAILS instead of printing SKIP. A comment above the fake says its list mirrors `codex exec --help` of codex-cli 0.177/0.179.
- [ ] **Step 2: Run** `bash tests/external-tools/test-codex-adapter.sh`. Expected: FAIL on the `--full-auto` and stdin checks.
- [ ] **Step 3: Implement in codex.sh.** Write the prompt to `$tmp_dir/prompt.md` (`umask 077`), call `safe_invoke "$XT_TIMEOUT" "$stdout_file" "$stderr_file" --stdin "$prompt_file" env -i … "$TOOL_CMD" exec -s workspace-write --json … -C "$XT_WORKTREE" -`; the same for review with `--sandbox read-only` and the built `review_prompt`. Follow the claude.sh:405-415 pattern. Update the header comment (lines 6-7) and usage text: implement "Run Codex in its workspace-write sandbox (see adapters.codex.sandbox_mode) on a worktree".
- [ ] **Step 3b: CI.** In `.github/workflows/ci.yml`, after the Node setup step, add a step `npm i -g @openai/codex` (latest, no login) before "Run all test suites". The test file is picked up by the FULL loop already.
- [ ] **Step 4: Run** the new test, `tests/agents/test-adapter-models.sh` and `tests/external-tools/test-adapter-common.sh`, then FULL. Expected: all PASS (the drift test runs here, since this Mac has codex 0.177.4), with the legacy fixtures unchanged.
- [ ] **Step 5: Commit** `fix(codex): replace removed --full-auto with -s workspace-write; prompt on stdin (#149, #148)`.

### Task 2: metaswarm-host.sh reads the new Codex keys

**Files:**
- Modify: `bin/metaswarm-host.sh:76,429-436` and `CONFIG_JQ_DEF` / `config_value` (469-508)
- Test: `tests/external-tools/test-host-routing.sh` (existing config key tests; :426-438 currently asserts `adapters.codex.sandbox` is outside the allowlist: remove that key from the loop at :435 and keep the others, e.g. `budget.per_task_usd`)

**Interfaces:**
- Produces: `metaswarm-host.sh config adapters.codex.sandbox_mode | adapters.codex.writable_dirs | adapters.codex.sandbox` → `{"key":…,"value":…}`; a new key type `str` (a scalar string, also an unquoted plain scalar; a list refuses with exit 2 and `config: the requested key must be a single value`; a blank value keeps the existing `present but has no value` message).

- [ ] **Step 1: Failing tests:** `sandbox_mode: danger-full-access` → `"danger-full-access"`; unset → `null`; `sandbox_mode: [a]` → exit 2; `writable_dirs: ["/a b", "/c"]` → `["/a b","/c"]`; `sandbox: none` → `"none"`; `adapters.gemini.sandbox_mode` → exit 2 (Codex-only); the current `templates/external-tools.yaml` still reads.
- [ ] **Step 2: Run** the test file. Expected: FAIL on the new keys.
- [ ] **Step 3: Implement:** add the three keys to `config_key` (`sandbox_mode` and `sandbox` → `str`, `writable_dirs` → `list`); add the `str` branch to `cfg_read` and its fixed message to `config_value`; add the keys to the usage text at :76.
- [ ] **Step 4: Run** the test file, then `node lib/sync-resources.js --sync && node lib/sync-resources.js --check`. Expected: PASS; `All resources are in sync.`
- [ ] **Step 5: Commit** `feat(host): read adapters.codex.sandbox_mode, writable_dirs and the legacy sandbox key (#46)`.

### Task 3: codex.sh honours sandbox_mode and writable_dirs (decision A)

**Files:**
- Modify: `skills/external-tools/adapters/codex.sh` (cmd_implement, cmd_review warning), using `emit_refusal` for refusals
- Test: `tests/external-tools/test-codex-adapter.sh`

**Interfaces:**
- Consumes: Task 2's keys via `ms_config_value` (`_common.sh:263-320`).
- Produces: shell vars `XT_CODEX_MODE` (`workspace-write`|`danger-full-access`) and the array `XT_CODEX_ADD_DIRS` for Task 4.

- [ ] **Step 1: Failing tests** (strict fake, real config files): unset → `-s workspace-write`, no `--add-dir`; `danger-full-access` → `-s danger-full-access`; `sandbox_mode: off` → exit 1, envelope `error_type` `config_error`, fake never ran; `writable_dirs: ["$D1", "$D with space"]` → two `--add-dir` args in order, the spaced one intact (check the logged argv with a NUL-separated log, not `$*`); a relative entry and a missing directory → `config_error`; danger-full-access plus writable_dirs → no `--add-dir`, warning on stderr; `sandbox: none` only → workspace-write plus the exact legacy warning (implement and review); a config with a tab (unparseable) → `config_error`; blank `sandbox_mode:` → `config_error` (not the default); implement run from a cwd outside any git repo → `config_error` mentioning "inside the project's git repository"; `writable_dirs: []` → no `--add-dir`; `writable_dirs: /abs` (a string) → `config_error`; duplicate entries → one `--add-dir`; copied layout with no resolver (controlled PATH, see Global Constraints) → implement exits 0 with `-s workspace-write`, no `--add-dir`, and the resolver warning; a fake stale `metaswarm-host.sh` first on PATH that exits 2 for `config adapters.codex.sandbox_mode` while a config sets `danger-full-access` → implement exits 0 with `-s workspace-write` and the stale-resolver warning; a `writable_dirs` entry that is a regular file → `config_error`; review ignores sandbox_mode (still read-only, no `--add-dir`); review with a fake `metaswarm-host.sh` that fails `config` (as `test-adapter-common.sh:263-276`) still exits 0.
- [ ] **Step 1b: Extend the drift test** from Task 1 to also collect the implement argv under `danger-full-access` and under workspace-write with `writable_dirs` set, so `-s danger-full-access` and `--add-dir` are checked against the real `codex exec --help`.
- [ ] **Step 2: Run** the test file. Expected: FAIL.
- [ ] **Step 3: Implement** the reads, validation and argv in cmd_implement, and the legacy warning (best-effort, never fails review) in both commands. The new warnings (legacy key, missing resolver, writable_dirs ignored) are printed straight to stderr with `printf … >&2`, not through `add_warning`: `print_warnings_stderr` has already run at codex.sh:134 and :297, and the envelope must not change. Refusals come after nested/same-family/usage checks, before any tmp dir or invocation, and are logged like the other envelopes.
- [ ] **Step 4: Run** the test file and FULL. Expected: PASS.
- [ ] **Step 5: Commit** `feat(codex): configurable sandbox_mode and writable_dirs; warn on the unused sandbox key (#46)`.

### Task 4: prompts state the sandbox limits (#150)

**Files:**
- Modify: `skills/external-tools/adapters/codex.sh` (implement prompt file assembly; review template `:352-382`)
- Test: `tests/external-tools/test-codex-adapter.sh`

**Interfaces:**
- Consumes: `XT_CODEX_MODE`, `XT_CODEX_ADD_DIRS` (Task 3), the prompt file (Task 1).

- [ ] **Step 1: Failing tests** on the captured stdin: implement under workspace-write starts with the prompt file's bytes followed by the block below (dirs line present only when writable_dirs is set, listing each dir); under danger-full-access the second block; the review prompt contains the review block before `## Instructions`.
- [ ] **Step 2: Run.** Expected: FAIL.
- [ ] **Step 3: Implement**, appending this exact copy (`<worktree>` filled in; the dirs line and the list below it appear only when writable_dirs is set, one dir per line):

Implement, workspace-write:
```
## Sandbox limits (set by the metaswarm adapter)
You run in Codex's workspace-write sandbox. You can write files only inside <worktree> and the system temp directories.
You can also write inside these directories:
<one dir per line>
Shell commands have no network access, and binding a socket or calling setgid fails with a permission error. If a test or build fails only for one of these reasons, name it in your final message as a sandbox limit. Do not change code to work around it and do not count it as a code failure: the orchestrator runs the full gates outside the sandbox.
```
Implement, danger-full-access:
```
## Sandbox (set by the metaswarm adapter)
You run without Codex's sandbox (danger-full-access). Writes outside the worktree and network access are not blocked: change only files inside <worktree>.
```
Review:
```
## Sandbox limits
You run in Codex's read-only sandbox: you cannot write files, so tests, builds and linters fail to start. Do not run them and do not report them as unverified; the orchestrator runs the gates itself. Judge the diff and the source.
```
- [ ] **Step 4: Run** the test file and FULL. Expected: PASS.
- [ ] **Step 5: Commit** `feat(codex): implement and review prompts state the sandbox limits (#150)`.

### Task 5: docs, template, release 0.99.5, live check

**Files:**
- Modify: `templates/external-tools.yaml:13` (codex block: `sandbox_mode: workspace-write   # workspace-write | danger-full-access (no OS sandbox: only for hosts where Codex's sandbox cannot start)` and `# writable_dirs: ["/abs/path/to/go-build-cache"]   # optional: extra writable dirs (--add-dir)`; drop the codex `sandbox:` line; leave gemini's), `templates/external-tools-setup.md:~218`, `skills/external-tools/SKILL.md:43`, `docs/README.antigravity.md:122` (replace "not run live" with the 2026-12-17 live result, and add a Task 5 doc test that the file no longer says "not run live"; no network under workspace-write; `danger-full-access` via `sandbox_mode`; keep the word `network`, which `tests/docs/test-docs-antigravity.sh:105` checks), `skills/external-tools/SKILL.md` implement usage (~:113-121: run the adapter from inside the project's git repository), `CHANGELOG.md` (0.99.5 entry with an Upgrading note: `sandbox:` is not read, use `sandbox_mode`; `codex.sh implement` now reads the config, so run it from inside the project's git repository, otherwise it refuses with `config_error`), the five version files.
- Test: `tests/external-tools/test-routing-docs.sh`

- [ ] **Step 1: Failing doc tests:** the template codex block has `sandbox_mode: workspace-write` and no `sandbox:`; `metaswarm-host.sh config adapters.codex.sandbox_mode --config templates/external-tools.yaml` → `"workspace-write"`; `grep -rn -- '--full-auto'` over the shipped paths only (the `package.json` `files` entries that hold text: `skills/ bin/ templates/ commands/ guides/ rubrics/ agents/ knowledge/ antigravity/ .codex/ AGENTS.md ORCHESTRATION.md GEMINI.md`, plus `README.md` and `docs/README*.md`; not tests/, fixtures, .beads/ or CHANGELOG) finds nothing; SKILL.md and setup doc name `sandbox_mode` and `writable_dirs`.
- [ ] **Step 2: Run.** Expected: FAIL.
- [ ] **Step 3: Edit** the docs, template and version; `node lib/sync-resources.js --sync`.
- [ ] **Step 4: Run FULL.** Expected: every test passes, `All resources are in sync.`
- [ ] **Step 5: Live check (orchestrator, logged-in Codex, from Claude Code's Bash tool with stdin open):** `codex.sh implement` on a scratch git repo with a prompt to create `hello.txt` → exit 0, a commit with the file; `codex.sh review` on it → exit 0 with a JSON verdict; with `writable_dirs` set to a dir outside the repo and outside /tmp, a prompt to write there succeeds, and without it the write is refused. Record the results in the PR body.
- [ ] **Step 6: Commit** `docs: Codex sandbox_mode and writable_dirs; 0.99.5`. Also update the note in `tests/external-tools/fixtures/agy/runtime-findings.json:194` only if a test does not pin its text (otherwise leave it).
- [ ] **Step 7: Follow-ups and PR keywords.** File the Out-of-scope items as beads under `ms-q8k`. The PR body says `Fixes #149`, `Fixes #148`, and `Refs #150`, `Refs #46` (both keep deferred parts open).

## Out of scope (follow-ups, filed as beads under ms-q8k)

- Codex health treating `OPENAI_API_KEY` as auth while codex 0.179 wants `CODEX_API_KEY` (unverified; needs a machine without ChatGPT login).
- #150's "orchestrator passes its VALIDATE output into the review prompt", which goes with #151.
- A `network_access` option for workspace-write.
- API keys in `env -i` argv (`ms-ajq`, remaining part); `verify_scope` after commit (`ms-3jw`).
- #46's "sandbox fails to start → success with `files_changed: []`" (silent success).
- Review has no escape hatch on hosts where Codex's sandbox cannot start (#46).
- `metaswarm-host.sh reviewers` does not predict codex's new `config_error`.
- Drift check for the health calls (`codex --version`, `codex login status`).
- Review prompt copy to point at gate results once #151 passes them in.
