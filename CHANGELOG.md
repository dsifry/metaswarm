# Changelog

## Unreleased

### Added

- **pi is a supported host.** `pi install git:github.com/dsifry/metaswarm` adds the skills, the commands, the session-start context and one `metaswarm-<role>` agent per role (dispatch needs `pi install npm:pi-subagents`). `metaswarm-host.sh` takes the model family from the model pi runs, so an adapter of the same family is never its reviewer.

## 0.99.6

### Added

- **Spec fidelity rules** ([`guides/spec-fidelity.md`](guides/spec-fidelity.md)): settle spec contradictions by comparing readings against every statement, review blind first, use the spec's own terms in errors and output, and run the finished program from a clean copy.
- **A third independent reading** when author and reviewer read the spec differently and nobody can answer.
- **The clean copy is the candidate tree, exactly as it will be committed**: HEAD plus only the files that will be committed (in orchestrated execution, the work unit's file scope), new, changed and deleted files included, so a stray file that will not ship cannot make the run pass (the guide exports it through a temporary index, and removes its temporary directories when the export fails), and it runs before anything is removed for comparison. It needs a failure run only when the program has a failure case. Tool settings no longer justify creating a package manifest.
- **Each spec is saved word for word in the project** where the coder's file scope allows (otherwise the report says where it lives), and a rule that an earlier spec states stands until a later spec states a change; a new example alone does not repeal it.
- **Spec examples are kept as tests, unabridged.** Input that an earlier spec showed working keeps working unless the new spec clearly says otherwise, output has every field the examples show, and features are tested with each variant.
- **Printed messages and output fields are checked in tables from real runs**, input without a field the spec calls required is rejected, and another review round needs a blocker to have been fixed first.
- **Outside reviewers (Codex, Antigravity, Claude) get the same spec rules:** input from earlier specs keeps working, and a behaviour finding that quotes a spec statement the program breaks blocks. Quoting the spec adds a way to block and never replaces the usual rule: any critical or major finding with `protects` still blocks. Where two statements conflict, a quote of the one that rule 1 sets aside is reported as the contradiction. Their prompt gives the spec and rubric first and asks for the expected behaviour before the diff, and the earlier specs they get are the ones that govern the behaviour the change touches.
- **Review rows follow the spec more closely.** A message whose wording the spec fixes is a blocker whose fix gets a fresh review; a later spec can forbid an old field value; and when two readings of a contradiction break as much of the spec, the one that reports bad input wins.
- **Ambiguity adds a review.** A task in the simple flow gets one blind review when its spec contradicts itself or the author chose between readings.

### Fixed

- **Codex as the host uses its subagents for review gates.** `platform-adaptation.md` still said Codex had none and told it to review its own work. The Codex notes now also say to start reviewers with `fork_turns="none"`, because the default hands them the whole conversation (on the older V1 tools: leave `fork_context` out, and close each finished agent with `close_agent` before the next wave). A build without `spawn_agent` runs the gates one at a time in-session. That rule is in the `AGENTS.md` templates and the start skill, where Codex always reads it.
- **The test suites no longer depend on the session that runs them.** They ignore the caller's `ANTHROPIC_*` variables, use their own temp folder (on macOS too, where `mktemp` ignores `TMPDIR`), and read YAML as UTF-8 whatever `LANG` is.

### Changed

- **Adversarial reviewers write down the expected behaviour before they read the code,** and their brief leaves out the author's interpretation. The orchestrator marks the work unit's new files with `git add -N` (skipping scope files that were never created) and the reviewer runs `git diff main`, so the uncommitted work unit is in the diff; the issue orchestrator's template and the simple flow's blind review do the same.

## 0.99.5

### Fixed

- **`codex.sh implement` works with current Codex again** (#149, #148). Codex removed `--full-auto`, so every implement run failed with "unexpected argument". The adapter now passes `-s workspace-write` and sends the prompt on stdin instead of argv.

### Added

- **`adapters.codex.sandbox_mode` and `adapters.codex.writable_dirs`** (#46). `sandbox_mode` is `workspace-write` (default) or `danger-full-access`, which turns Codex's OS sandbox off and is only for hosts where it cannot start. `writable_dirs` lists existing absolute directories that implement may also write (one `--add-dir` each, for example a Go build cache). The adapter warns when the old `sandbox:` key is set.
- **CI installs codex-cli** so the flag-drift test runs against the real `codex exec --help`.

### Changed

- **Codex implement and review prompts state the sandbox limits** (#150): where writes are allowed, that there is no network, and that socket bind and setgid fail.

### Upgrading

- `adapters.codex.sandbox:` is no longer documented and is not read; use `sandbox_mode`.
- `codex.sh implement` now reads the config, so run it from inside the project's git repository. Outside it, implement refuses with `config_error`.
- CI now installs codex-cli for the flag-drift test.

## 0.99.4

### Fixed

- **A linked worktree whose main checkout cannot be located now stops instead of reading no config.** In a linked worktree where metaswarm cannot be sure where the main checkout is (for example a repository whose separate git directory is itself named `.git`, such as `git init --separate-git-dir=<dir>/.git`), the host (`metaswarm-host.sh`), the adapters and the change check (`metaswarm-snapshot.sh`) now stop with "cannot locate the main checkout" (the host adds "pass --config <path>"; the adapters refuse with `config_error`) instead of silently reading no config, which could drop a narrowed `allowed_commands`. Git keeps no link back to that checkout, so metaswarm treats the case as unknown: it stops when the computed main checkout has no `.metaswarm/external-tools.yaml` but the worktree has one. A config at the computed path is still read.
- **Adapter coding runs are no longer discarded when another worktree changes branch-tracking config** (#145). `antigravity` and `claude` implement runs were thrown away with ".git/config or .git/hooks changed during the run" whenever git in a sibling worktree wrote to the shared `.git/config` (`git branch --set-upstream-to`, `git push -u`, `git worktree add -b`). The change check (`metaswarm-snapshot.sh`) now compares the parsed config and ignores a fixed list of harmless changes: `branch.<name>.merge`, `.rebase` and `.description`; `branch.<name>.remote` and `.pushremote` when the value names a remote that already has a url in the config; and an added `remote.<name>.fetch` value whose destination is under `refs/remotes/<name>/` of that same remote. A `branch.<name>.remote` or `.pushremote` set to a URL, a path, `.` or an unknown name, and an added fetch value that writes anywhere else (or has no destination), still discard the run. Such a run is kept with one warning, and `--compare --json` reports it in a new `git_meta_benign_changed` field. Any other git config or hooks change still discards the run. Reviews bracketed by the same check no longer fail on these changes either. A snapshot line taken by an older version compares as changed, so take the line and compare it with the same version.
- **An `agy` coding run can now read files outside the worktree that its brief cites: `antigravity.sh implement --read-dir <dir>`.** Headless `agy` ends a run at the first denied action, and `read_file` outside the worktree is denied by default, so a brief that cited a plan file elsewhere on disk ended after a few seconds with `permission_denied` and nothing done. `--read-dir <dir>` (repeatable) lets `agy` read below that directory and nothing more: the adapter resolves it to its real path and adds one `read_file(<dir>)` allow rule. It does not add the directory to the workspace, because `agy` would then let the run write there; writing with `agy`'s file tools outside the worktree stays denied. A directory that is missing, is not a directory, or is `/`, your home directory or a directory above it is refused with `usage_error`. A `permission_denied` message now names the denied file or command when `agy` reports it, and says to pass its directory with `--read-dir` or put the content in the prompt. The `claude` adapter does not need the flag: its coding runs already read files outside the worktree.
- **A `claude` coding run's file tools can no longer write outside the worktree.** `claude.sh implement` passed bare `Edit` and `Write` allow rules, which let Claude Code create or change a file anywhere on disk, even with a narrowed `adapters.claude.allowed_commands`, and the scope check only looks inside the worktree. The run now gets no allow rule for the file-writing tools (`--allowedTools Bash Read Grep Glob`), so `acceptEdits` approves writes inside the worktree and a headless run denies the rest: a path outside it, a `..` path and a symlink that leaves it (checked on Claude Code 2.1.347). Reads stay allowed anywhere, so a brief can still cite a plan elsewhere. A `permission_denied` message now names the denied tool and its target. With the default `allowed_commands` (any command) the shell can still write anywhere, as the accepted-risk section says; the fix matters most when the list is narrowed.
- **The change check now covers a conditional include that only the global config turns on, and the executable bit of `.git/config`.** A file that `.git/config` includes with `includeIf "hasconfig:remote.*.url:..."`, where the matching remote url is set only in the global config, was left out of the comparison, so a changed alias or `core.hooksPath` in it went unreported. `metaswarm-snapshot.sh` now reads every config scope in one `git config` call and applies the `.git/config` rules to every value git reports with scope `local`. A change to only the executable bit of `.git/config` is now a git metadata change.
- **The 0.99.3 changelog now lists the fixes made during PR review.**

## 0.99.3

### Added

- **metaswarm runs natively in Antigravity (`agy`)** (#137). `agy plugin install https://github.com/dsifry/metaswarm` installs it: a `.antigravity-plugin/plugin.json` manifest, 31 generated `metaswarm-<role>` agents with read-only roles that have no file-edit tools, wrapper skills for the commands, an always-on rule that carries the workflow rules, a SessionStart hook for live status, and an `E` hook that answers once per user turn. `npx metaswarm init --antigravity` and `/setup` and `/metaswarm:status` know the host. Host detection (`bin/metaswarm-host.sh`) checks `ANTIGRAVITY_AGENT` first, then `--host` or `METASWARM_HOST`, then other signals, and steers routing only: it is never a security control. Six skills longer than `agy`'s 24,000-byte load limit start with a line telling the agent to read the full file. A read-only agent in `agy` can still write through its shell, so every dispatch is bracketed by the new `bin/metaswarm-snapshot.sh` change check. Docs: [`docs/README.antigravity.md`](docs/README.antigravity.md).
- **Two new cross-model adapters, `antigravity` (`agy -p`) and `claude` (`claude -p`).** Both ship **disabled by default**, are enabled per project in `.metaswarm/external-tools.yaml`, and take their model per role from `.metaswarm/models.yaml` or a built-in tier table. Reviews through them get read tools only, and `agy` or `claude` newer than the tested range runs with a warning (a newer `agy` stops reviews with `unpinned_tools`). Implement success is decided by the deliverable: an in-scope change counts even when the final text is empty. `metaswarm-host.sh reviewers` lists, for the host, which adapters may review and code and which were left out and why.
- **Coding adapters run any shell command, and need your own consent.** An `antigravity` or `claude` implement run can run any command as you, with your `HOME`, so it needs your own acknowledgement of that risk, stored outside the repository in `~/.config/metaswarm/consent.json` (`metaswarm-host.sh consent <tool> --accept --risk-version 1`; withdraw with `--revoke`). Without it the run refuses with `consent_required`. The agent asks you as a decision request and records it only after an explicit yes. A coding agent could write that file directly; see the accepted-risk section of the docs. Under `acceptEdits`, Claude Code auto-approves some file commands whatever `allowed_commands` says, so the scope check after the run is the boundary, not the list.
- **One guide for running metaswarm with 1, 2 or 3 harnesses** ([`docs/harnesses.md`](docs/harnesses.md)). From Claude Code, Codex or Antigravity as the orchestrator, with the other two as helpers; the same three steps for every combination.
- **`/setup` offers helpers whatever the project size.** It asks about helpers whenever a helper CLI of another model family is installed, enables `codex` only when `codex.sh health` reports it ready (signed in with `codex login`), and ends with a "You're running with N harnesses: orchestrator ...; helpers: ..." line built from `metaswarm-host.sh reviewers`.
- **Reviewers fact-check claims about outside services** (#142). Each claim is marked CONFIRMED, WRONG or UNVERIFIABLE with source URLs. A WRONG claim a reader would act on blocks; UNVERIFIABLE goes to the orchestrator, which checks it against the official docs or files a follow-up before commit.
- **Live proof scripts:** `tests/live/prove-antigravity.sh` (agy as the host) and `tests/live/prove-leads.sh` (agy, Claude Code and Codex as the lead agent).

### Changed

- **Gemini CLI adapter is deprecated and disabled by default.** `gemini.sh` prints a deprecation line on stderr, `adapters.gemini` is `enabled: false` in the template, and `/setup` no longer auto-enables it. Use `antigravity` instead.
- **`escalation_order` defaults to `["codex", "antigravity", "host"]`.** `host` is the orchestrating CLI's own subagents. `claude` is also accepted and means `host` under a Claude host, and the `claude` adapter elsewhere when `adapters.claude.enabled: true`.
- **Same-family adapters refuse.** `codex` now refuses on a Codex host and `gemini` on an Antigravity or Gemini CLI host (`same_family`), so a Codex-host user gets host-only review, reported as "cross-model review unavailable: no other family", until they enable `antigravity` or `claude`.
- **New adapter output.** New `error_type` values (`same_family`, `nested_run`, `unpinned_tools`, `consent_required`), optional health keys `reason` and `warnings`, and an optional run-envelope `warnings`.
- **`session-start.sh` detection.** With `--antigravity`, a bare `PLUGIN_ROOT` is no longer taken as Codex.
- **`/update` never edits `.metaswarm/external-tools.yaml`.** It prints a notice with how to enable the new adapters and links "Upgrading to 0.99.3".
- **Mixed-version teams:** a `.metaswarm/models.yaml` with `antigravity:` keys fails to parse on metaswarm 0.99.2 and older. The shipped `templates/models.yaml` does not add them, so copying it is safe; upgrade the whole team before adding your own.

**Upgrading.** Read [Upgrading to 0.99.3](docs/README.antigravity.md#upgrading-to-0993): moving from the Gemini CLI to `agy`, `escalation_order` and the `claude`/`host` alias, enabling the adapters, the consent command, and the `models.yaml` note.

### Fixed

- **Inside Antigravity, metaswarm resolves `agy`'s own installed plugin first**, never another host's copy on `PATH`, `CLAUDE_PLUGIN_ROOT` or a cache.
- **An adapter's run-log write that the environment refuses no longer fails the run** (for example Codex's workspace-write sandbox and `~/.claude/sessions`). The result carries one warning.
- **Setup, update and status prompts on Gemini CLI and `agy` set `PLUGIN_ROOT`** before they look up `metaswarm-agents.sh`, which exited 127 without it (ms-dkl.1).
- **Adapter commits no longer fail without a git identity.** On a machine with no `user.name`/`user.email` (fresh Linux, CI, containers, a sandboxed `HOME`), an `antigravity` or `claude` implement run failed with `tool_crash` "the adapter could not commit the run's changes". The commit now uses the tool's author identity for that one commit; a configured identity is still the committer.
- **The consent store is locked from read to write.** Two sessions accepting or revoking at once could lose an update, including a just-revoked consent. The lock is a file created with an exclusive open, because `mkdir` is not atomic everywhere (uutils coreutils on Ubuntu 25.10 and later).
- **Config, snapshot and cleanup agree on the main checkout** (except when the separate git directory is itself named `.git`; see 0.99.4). Submodules and linked worktrees of bare or `--separate-git-dir` repositories read their own `.metaswarm/external-tools.yaml`; before, a submodule silently dropped a narrowed `allowed_commands`, and those worktrees refused to run.
- **The read-only change check sees re-staged content.** A partially staged file whose staged content changed, with the same working-tree bytes, now counts as a change, with no command-line length limit for large staged sets.
- **Antigravity's research roles get web search and page reading** (`search_web`, `read_url_content`). `/external-tools-health` sets its variables in every shell block, and adapter health reports a failed environment build as such, not as "not found on PATH".

- **`bin/pr-comments-check.sh` works again with current `gh`, and now checks that review threads are resolved.** `gh` 2.106 prints a `hint:` about `gh event listen` on stderr for `gh api` calls. The script captured stderr together with the JSON, so `jq` failed with a parse error, and the check that the PR-comment and PR-shepherd skills require before a PR is called ready could never pass. It now keeps stderr apart and shows it only when a `gh` call fails. Replies on a later page of comments were also missed, because each page was counted on its own; pages are now merged first. The script also exits 1 for any unresolved review thread (listed with file, line and author), not only for an inline comment with no reply, and lists reviews whose body carries "Outside diff range" comments as a reminder. Exit 2 now means the check could not run: no PR found (this was exit 1), a missing `jq`, or a failed inline-comments or review-threads fetch, including output that is empty, malformed or of an unexpected shape, which never reads as "no comments" and passes. A failed reviews or discussion-comments fetch only prints a warning. The threads query now sends the owner and repo names as strings, so a repo named like a number (for example `2048`) no longer makes it fail. Tested with a fake `gh` in `tests/cli/test-pr-comments-check.sh`.

**Upgrading.** `/setup` copies `bin/pr-comments-check.sh` into your project and never overwrites it, and `/update` does not refresh it, so a project set up before 0.99.3 keeps the broken copy. If your project holds a copied `bin/pr-comments-check.sh`, delete it and re-run `/setup` to get the new one.

## 0.99.2

### Fixed

- **Codex pins no longer default to a retired model** (#136). The shipped `templates/models.yaml` pinned `gpt-5.3-codex`, which is no longer in Codex's model list, and because a configured model is passed with `-m`, it overrode the newer default in your `~/.codex/config.toml`. The template now uses the current tiers (`gpt-6.2-astra` for the strong roles, `gpt-6.2-sol` for `coder` and `mechanical-coder`). `/setup` runs `refresh-codex --if-template` right after copying the template: it sets the tiered roles' pins from Codex's own model list (falling back to the template names when Codex's model list is unavailable) and shows the result, and it refreshes only an unmodified copy of the template, so re-running `/setup` never changes pins you chose. `metaswarm-agents.sh` gains `codex-models`, `refresh-codex` and `stale-codex`. `refresh-codex` never reports a change it did not make: exit 1 means nothing was written and says why (for example a read-only file). It keeps CRLF line endings, and rewrites a symlinked `models.yaml` at its target, keeping the link. The refresh never picks a model Codex marks `Legacy` or `Previous generation`, and a blank line in a CRLF `models.yaml` no longer stops it partway. When Codex's model list is unavailable, `stale-codex` says the pins were checked only for the retired default instead of calling them current. The Codex adapter now reports the model from `~/.codex/config.toml` (also when `model` is indented) instead of a hardcoded name, and passes a custom `CODEX_HOME` through to Codex so it runs with that same config. `bin/estimate-cost.sh` no longer prices any Codex model: an unpriced model returns `estimated_usd: null` with a note instead of an invented figure.

**Upgrading.** Existing projects keep their old pins until you accept the refresh that `/update` or `/metaswarm:status` offers when `stale-codex` finds retired, legacy or unknown pins (or run `metaswarm-agents.sh refresh-codex` from the plugin's `bin/` by full path). Neither command rewrites `.metaswarm/models.yaml` without your choice. Because no Codex model is priced in `estimate-cost.sh` any more, cost estimates for Codex show `estimated_usd: null`. If your project holds an older copied `bin/estimate-cost.sh`, delete it and re-run `/setup` to get the new one.

### Changed

- **The `WAITING-ON:` line is shown only when it says something new** (`guides/waiting-on.md`). Agents used to end every turn with it, so the same unchanged list repeated turn after turn. Now it appears when an item is added, changed or removed (a new `YOU:` item always shows at once; an item the human resolved counts as removed, so `E` never explains a finished item), or as a reminder when it has not been shown in the last hour. `E` still explains the latest line shown.

## 0.99.1

### Fixed

- **`metaswarm-agents.sh` reads its version from `package.json` when the plugin manifest is missing** (#128). The npm package ships `bin/` but not `.claude-plugin/`, so `generate` run from an npm install printed a missing-file error and wrote agent headers with an empty version. The script now reads `.claude-plugin/plugin.json` first and the package's `package.json` second. If neither gives a version, `generate` and `check` exit 3 with a message and write nothing; `resolve` and `clean` do not need the version and still run. Found in the review of the 0.99.0 release PR. Sourcing the script (as the tests do) keeps working when no version can be read. Still open in #128: the script is not on PATH after an npm install, so call it by its full path from the project root.

### Changed

- **Key-shaped test fixtures are built at run time.** `tests/agents/test-research-roles.sh` held made-up strings in the shape of Google, GitHub, Anthropic and AWS keys as literals, and GitHub's secret scanner raised an alert on the Google one. None was a real key. The fixtures are now assembled from parts, and the test that enforces "No Live-Shaped Credentials in Fixtures" (`guides/testing-patterns.md`) checks these shapes as well as the Stripe one.

## 0.99.0

The version jumps from 0.16 to 0.99 because this is the last release planned before 1.0. 1.0 waits for host-native per-role models on Codex, Gemini, OpenCode and Cursor (#56) and per-role reasoning effort (#121).

### Added

- **The instruction review is a required step of every `/self-reflect` run.** `commands/self-reflect.md` gains numbered Step 7 (Instruction Review, REQUIRED, never skipped; the report is now Step 8, the commit Step 9, and Phase C config reflection is no longer optional). It (a) proposes an "Instruction changes proposed" list covering the project's CLAUDE.md, agent and skill prompts, and metaswarm itself (an issue or PR on `dsifry/metaswarm` is offered, never filed automatically; the list may say "none, because ..."), (b) asks the user as one decision request (items 1, 2, 3, options A, B, C, with a default), and (c) commits the approved project-instruction edits with the knowledge-base updates so they land in the same PR, recording rejected items as rejected. Orchestrated execution's pre-PR capture (section 8.5 and its checklist), `guides/workflow-enforcement.md` ("Instruction review (required)"), the CLAUDE, GEMINI and `-append` templates, `/start-task`, the `/pr-shepherd` fallback note, the README and USAGE all say the step is required. `tests/commands/test-instruction-review.sh` checks the step, its order and every place that describes it.

- **Three coder tiers** with one selection rubric in `guides/coder-selection.md`. `mechanical-coder` (haiku) is for small, fully specified, behaviour-preserving edits and stops with "needs coder" when the brief needs a design decision or a production behaviour change. `coder` (sonnet) stays the default. `supercoder` (opus) is for particularly hard work units: security boundaries, concurrency or locking, crypto or auth, cross-component protocols, fix-induced (C3) or twice-repeated review blockers, repeated VALIDATE failures, or a coder that reported BLOCKED. When unsure, use `coder`; never step down within a round. The agent count is now 27.
- **`roles.mechanical-coder` and `roles.supercoder`** in `.metaswarm/models.yaml` (and the shipped template), with Claude, Codex and Gemini models. The setup scripts and `metaswarm-agents.sh` generate and resolve both roles.

- **`debugger` agent** (fable) for root-cause investigation of tricky bugs: recurring defects (C4), flaky or racy failures, integrated-only failures, cross-component failures, and a coder stuck on "can't find why". It is read-only on the repo, writes only to a scratch directory, and returns the root cause with evidence, the bug class, a structural test and a complete fix design for a coder. It never implements the fix. Fable costs 2x Opus per token, so each run gets one narrow question. The selection rubric has a debugger section.

- **Type `E` to have the agent explain what is waiting on you.** Agents end turns with a `WAITING-ON:` line, human items first and prefixed `YOU:` (`guides/waiting-on.md`). A new `UserPromptSubmit` hook (`hooks/explain-waiting.sh`) recognises a prompt of exactly `E` or `e` and tells the agent to explain the next `YOU:` item (what, why, numbered choices or the exact command, what happens if you do nothing), one per press. Any other prompt is untouched.

- **Process changes from the soak (2026-11-21).** (1) Coder hand-back checklist: the brief lists the exact gate commands for the files in scope, including registration gates (lint allow-lists, service inventories, CI gate tables); coders run all of them and paste the raw last lines; "passes" without pasted output is not a hand-back (`coder`, `supercoder`, `mechanical-coder` and the spawn template). (2) The adversarial rubric and reviewer template require two checks: sibling paths (replay or recovery after restart, resume, retry, rollback, restore) and production wiring (tests use production constants, not a hand-built config). (3) Blocker graph before any date: the orchestrator walks the transitive open dependencies, lists unwired placeholders and sums estimates before giving a milestone date. (4) `guides/coder-selection.md` gains a fixed spawn log (`ts, wu, round, role, model, tokens, outcome, claim_matched`) and the head-to-head method for comparing models.

- **`security-coder` tier** (fable) for security-critical work units: trust boundaries, keys and signatures, tokens and secrets, auth and permissions, isolation, and security fixes. It takes precedence over `supercoder`, has a `roles.security-coder` entry in `.metaswarm/models.yaml`, and escalation of a security-critical work unit goes to it. If Fable is unavailable the orchestrator uses `supercoder` and logs the substitution.
- **Security implementation rubric** (`rubrics/security-implementation-rubric.md`, sections S1-S8): the reviewer brief for a security-critical work unit names it, and the review appends the S1-S8 verdict block. The adversarial rubric points to it.

- **Research roles: `codebase-researcher`, `deep-researcher` and `citation-checker`.** `researcher` is renamed `codebase-researcher` (sonnet; a brief may ask for haiku for a narrow lookup): read-only code facts with file:line citations. The new `deep-researcher` (fable, read-only, web search and fetch) researches designs of user-facing features, new major capabilities and other high-stakes work, using `rubrics/deep-research-rubric.md`: Product, Design and Capability lenses chosen by the brief, and five mandatory parts for every brief (a session-history search of past transcripts, memory, BEADS, the knowledge base and specs, with a `python3 -I` recipe; web research with dated links; numbered assumptions and open questions with suggested defaults; a size estimate anchored to past work; "challenge the brief" with an attribution self-check), plus a scoring checklist. The new `citation-checker` (haiku, read-only) opens every citation in a research report and returns MATCH, NEAR, WRONG, COUNT or UNREACHABLE; the orchestrator runs it after any research report whose findings feed a design, plan or decision, and applies the corrections first. It cannot catch a contextually wrong attribution, which stays in the deep-research self-check. `guides/research-selection.md` says which role to use, with the 2026-11-23 evidence (Opus vs Fable on design research, Sonnet vs Haiku on codebase research, the citation checker against a blind judge). Brainstorming a user-facing feature or new major capability, and the issue orchestrator's research phase for one, now spawn a `deep-researcher` alongside a `codebase-researcher` before options are presented. `.metaswarm/models.yaml` gains `roles.codebase-researcher`, `roles.deep-researcher`, `roles.deep-researcher-second` and `roles.citation-checker`. The agent count is now 31 (including the deprecated alias), and there are 12 rubrics.
- **Dual-arm deep research by default.** For designs that matter, two deep researchers run the same brief in parallel, `deep-researcher` (fable) and the new `deep-researcher-second` (opus, its own role type so its model is set in `models.yaml` like every other role), and the orchestrator merges them. The founder's rationale: getting the facts right in design research is critical, and the two arms were complementary in a blind test. A single arm (fable) remains the option for small or low-stakes designs.
- **Context check of research reports.** After the citation check, the orchestrator runs a `codebase-researcher` in its new context check mode: for each MATCH or NEAR citation it reads the surrounding section and flags SCOPE, ACTOR, TENSE or STRENGTH errors, load-bearing claims first. For a plan or spec line that describes code, it must find and follow the actual code path (entry point, then each fallback) before accepting it. Pipeline: researcher(s) → citation check → context check → apply corrections → design. It is a mode, not a role, because it needs the same model, tools and skill as `codebase-researcher`. The guide records the live test (47 claims, all 3 judge-found context errors caught, about 20 more found, one TENSE miss as the worked example).
- **Open-ended requirements get a pass bar before the first review** (`guides/delivery-scope.md`): what the artifact claims to cover, a failing case inside the claim blocks, a case outside it is a follow-up. `guides/testing-patterns.md` adds: build credential-shaped fixture strings at run time, because a literal in a live-key shape is rejected by the host's secret scanner on push.
- **Research pipeline fixes from the second PR #119 review.** The context check now covers COUNT rows and the UNREACHABLE rows the orchestrator resolved itself, so those rows no longer reach a plan with only the citation check. Counts are recounted in the unit the claim uses (call sites, not matching lines). The legacy `roles.researcher` key is read for the `codex` and `gemini` values too. The rosters in `agents/issue-orchestrator.md`, `guides/agent-coordination.md` and `guides/workflow-enforcement.md` use the guide's full selection rule (a design that matters, both arms, one arm for a small design). `guides/research-selection.md` is bundled into the plan-review-gate skill. The architect is told that corrected findings come only from the orchestrator's prompt. The researcher's examples and the spawn example in `skills/start/SKILL.md` use no pipes and show both arms with every report checked. A corrected WRONG citation is context-checked too. A point sent back to the researcher goes through both checks again. The pass-bar rule for open-ended requirements states that it does not excuse a regression.
- **Research pipeline changes from the first live run (2026-11-24) and the PR #119 review.** (1) `citation-checker` gains an UNREACHABLE verdict: a source it could not read (a directory outside the session's readable ones, a private URL, a refused command) is no longer reported as WRONG. The orchestrator grants access and re-runs those rows, or checks them itself; the brief names every directory the report cites outside the repo (`--add-dir` in a headless run). In the live run 4 of 35 citations were marked WRONG only because their logs were unreadable, and all four held. (2) The checker and the context check use one plain command per Bash call: compound commands are refused in an unattended session (13 of 44 and 5 of 73 tool calls in the live run). (3) The session-history recipe in `rubrics/deep-research-rubric.md` masks before it prints, as best effort and not as a guarantee (the rubric lists known gaps and forbids repeating anything credential-like that still shows): key and token shapes, authorization headers (the scheme and the one value after it), the user part of a URL, the value after any name that contains secret, password, token, credential, key, auth, cookie or session anywhere in it (`STRIPE_SECRET_KEY=`, `accessToken`, `PGPASSWORD`) or that has pass, pw, sig or dsn as a whole part (`SMTP_PASS=`), `-p<value>` after a mysql or mariadb command (elsewhere only when the value has a digit or a capital letter), `.netrc` `login … password …` entries, and any long unbroken string mixing upper case, lower case and digits. Its patterns are length-bounded, so the time grows linearly with the line (measured: megabyte-sized prose, base64 and stack-trace lines take seconds; an unbroken megabyte made only of secret words takes about a minute). It keeps the name, skips the output of the user's shell commands and the compaction summaries the model wrote, prints the text around the match instead of the first 600 characters, and uses no pipe or shell variable. (4) In Team Mode, research reports go to the orchestrator, which runs both checks and sends only the corrected findings to the architect; the old direct researcher-to-architect handoff is removed from `agents/issue-orchestrator.md` and `guides/agent-coordination.md`. (5) `guides/research-selection.md` is now also bundled into the orchestrated-execution, design-review-gate and pr-shepherd skills, whose guides link to it, and a test checks every relative link in every guide copy. (6) Root-cause work is routed to `debugger`, and a root-cause report that feeds a decision gets the same citation and context checks. (7) The orchestrator's citation-check and context-check briefs name the UNREACHABLE verdict and the readable directories, and `codebase-researcher` hands its report to the orchestrator, never to the architect. (8) `guides/research-selection.md` gains an "Other hosts" section: that roles run on the host's default model outside Claude Code and what the `codex` and `gemini` values are for, that dual-arm research needs two different models, what a model router changes, and that the transcript recipe is Claude Code only. The Task Mode spawn example in `skills/start/SKILL.md` now runs both checks and gives the planner the corrected findings.

### Deprecated

- **`researcher`: Deprecated alias for `codebase-researcher`, for one release.** `agents/researcher.md` is a thin pointer with the same model and tools, role type resolution maps `researcher` to `codebase-researcher`, `metaswarm-agents.sh` still generates it, and `roles.researcher` in `.metaswarm/models.yaml` is still read (it sets the `codebase-researcher` model when `roles.codebase-researcher` is not set). Spawn sites now name `codebase-researcher`. An agent spawned under the old name starts its report with a `DEPRECATED:` line naming the two renames (the spawn and the `roles.researcher` key), so remaining uses are seen before the alias is removed in the release after this one.

### Changed

- **One decision-request format for every ask to the user.** `guides/delivery-scope.md` gains a "Decision requests" section, the only definition. The questions or items are numbered 1, 2, 3 and the options inside each are lettered A, B, C, so the user replies `1 A 2 C` instead of "1. 1 2 1 3 3" (the founder's rule, 11-27). Each option is its own block, lettered everywhere (the `Option X` headings, the reply instruction, and options relayed from reviewers or coders; never numbers for options): one line on what it does, **Pros**, **Cons**, and **Why recommended** on the recommended option only, which is listed first as Option A (tied to the user's goals or constraints). Each request ends with "Reply with a letter" (or "1 A 2 C" for several questions) and an "If there's no answer" default. The Clarification report (one `Question N` per ask) and the escalation reports (guide, plan and design gates, orchestrated execution, the VALIDATE escalation) use these option blocks, and the finding contract's optional `options` field is numbered. The execution-method menu is three option blocks with pros and cons and a Why recommended on one, and the user still chooses; the `/pr-shepherd` templates follow the same shape. The issue orchestrator, `/start-task`, `/pr-shepherd`, `/review-design`, the gate, setup, migrate, create-issue and PR-comment skills, the specialist agents' escalations, and the `templates/` CLAUDE, AGENTS and GEMINI files (and `-append` variants, which reach user projects) point at the definition instead of restating it. Fact-only questions (a repo URL, a name, the language) are exempt. `tests/agents/test-decision-requests.sh` checks that the definition exists once with the option-block shape and the numbering rule, that every decision-ask site references it (a scan fails on any unlisted file), that the templates match the shape, that no numbered-option or old Choices/Recommended/Rationale layout remains, and, with negative fixtures, that a missing Why recommended, Pros, Cons, reply line or no-answer default, numbered options, or a Why recommended on a non-recommended option fails.
- **At C4, the recommended answer is to close the whole class.** When one theme recurs across three rounds, `guides/delivery-scope.md` now offers "close the whole class" as the recommended option in the Clarification report (unless the theme rests on a requirement choice, which asks C1's question first). The next fix brief names the class, lists every instance seen so far, requires a structural test that fails for any member of the class (with a negative test), and requires the coder to hunt for further members and report every source it checked. Two recurrences alone do not trigger this. `skills/orchestrated-execution/SKILL.md` adds this to the fix-brief checklist. Evidence: in one work unit, rounds 3, 4 and 5 each failed on a different instance of "the tool depends on a command that does not exist as written"; at C4 the user chose to close the whole class in one round.
- **Reviews ask the user as soon as a blocker rests on a requirement choice**, instead of waiting for C4 to see the theme three times. `guides/delivery-scope.md` defines a requirement choice once (a fix that needs a choice between acceptable behaviours, levels or trade-offs that the requirement, DoD, design and Confirmed answers do not settle) and every `needs_user` definition copy now points at it. The orchestrator classifies each blocker against the definition before it runs the helper, sets `needs_user: yes`, `origin: requirement` and `classifiedBy: orchestrator` even when the reviewer said no, and C1 fires that same round. `lib/review-rule.js` accepts and validates `classifiedBy`. The Clarification report's questions now give each option with pros and cons and a recommended option with a reason. Planners and coders STOP and report an unsettled requirement choice as options with pros/cons and a recommendation instead of picking silently. Questions still never block independent work. Evidence: in one plan gate a "how much proof" blocker was tagged `needs_user: no`, recurred in rounds 3 to 5, and cost about 3 extra rounds before C4 asked the user, who answered in one line.
- **Coder escalation re-spawns `supercoder`** instead of `coder` with a per-call `model` override, so there is one definition of the Opus coder. `escalation.coder.after_failures` is unchanged. `escalation.coder.claude` still works: it is the `supercoder` Claude model when `roles.supercoder.claude` is not set (`roles.supercoder.claude` wins when both are set).
- **Each review-fix round spawns a fresh coder** of the chosen tier with a complete fix brief (work-unit contract as file pointers, start SHA, blocker findings verbatim with the fix design, minors, validation commands). A coder is never resumed for a new round, except to message an old agent to resend a lost report. This replaces the Team Mode note that a coder may be a persistent teammate.
- **Fix handoffs always go to a fresh coder.** Team Mode no longer treats the coder as persistent, and `pr-shepherd` and `handling-pr-comments` spawn a fresh coder of the right tier with a fix brief (comment verbatim with file:line, PR head SHA, contract pointers, validation commands) instead of asking the PR's original coder. A new test rejects any doc that says a coder retains context.

### Upgrading

- **Regenerate the phase agents.** Projects that generated them (`.claude/agents/metaswarm-*.md`, from `/setup` or `metaswarm-agents.sh generate`) must run `/update` to get the new roles (in Claude Code the plugin's `bin/` is on PATH, so `metaswarm-agents.sh generate` does the same): `codebase-researcher`, `deep-researcher`, `deep-researcher-second`, `citation-checker` and the coder tiers. Role type resolution uses the local copies first; a role with no local copy falls back to the plugin default.
- **Rename `roles.researcher` to `roles.codebase-researcher`** in `.metaswarm/models.yaml`, and rename any spawn of `researcher` in your own prompts. The old name works in this release and is removed in the next one (#124).
- **Update the instruction file by hand.** `/setup` skips instruction files (CLAUDE.md, AGENTS.md, GEMINI.md) that already have a metaswarm section, and `/update` does not rewrite them. Copy these from the new templates (`templates/CLAUDE.md`, `templates/AGENTS.md` and `templates/GEMINI.md` in the metaswarm plugin):
  1. CLAUDE.md only: "Execution Method Choice", where the menu is now a decision request with lettered options.
  2. "Delivery Scope & Review Iteration": the new "Asking the user" bullet.
  3. "Before Finishing a Development Branch" and "Pre-PR Knowledge Capture": the instruction review in `/self-reflect` is required. AGENTS.md gains both sections.
  4. The workflow paragraph that describes research before a design (deep researcher, codebase researcher, citation check).

## 0.16.0

### Added

- **Reviews now stop and ask when the requirement is the problem** (#103). The review iteration rule gains a Clarify line (line 2, after the clean pass). It fires on four signals:
  - C1: a blocker needs the user (`needs_user`) or rests on an unconfirmed assumption;
  - C2: blocker totals are not converging over three rounds, or reviewers diverge (the total did not fall, one reviewer dropped to no blockers and another rose; a falling total never counts);
  - C3: fixes keep causing new blockers;
  - C4: the same theme recurs across rounds.
  Instead of a plain escalation, the gate writes a Clarification report with a misunderstanding analysis and five options. There is no approve or override option. "Keep going" never defaults a `needs_user` question. The escalation lines (3-5) gain a "Clarify the requirement / re-brainstorm" option, and the rule lines are now numbered 1 to 7 (they ran 1 to 6).
- **A deterministic helper applies the rule** (#103). `lib/review-rule.js` reads a per-gate review-history file under `.beads/context/review-history/` and prints the rule line, action and signals, so the orchestrator no longer does the signal arithmetic by hand. In the metaswarm repo it runs the working copy, elsewhere the installed plugin's copy.
- **Reviewers report signal fields** (#103). Every finding carries `theme`. Blockers also carry `needs_user`, `origin` (implementation, requirement or assumption) and, when the blocker rests on an assumption, the ledger id. Only blockers feed the signals.
- **Brainstorming keeps an assumption ledger** (#103). `brainstorming-extension` loads at the start of every brainstorming session with an assumption ledger, a confirmation rule and a Common misreadings checklist. The no-superpowers `/brainstorm` fallback applies them too.
- **Misreadings are learned per project** (#103). A confirmed misunderstanding is stored in the project's knowledge base as a gotcha tagged `misunderstanding`, with an opt-in upstream issue.
- **Review history is recovered on resume** (#103). `/prime`, `/start-task`, `/start` and `/handoff` read `.beads/context/review-history/` so a clarify-pending gate re-asks its questions after compaction or in a new session, and the handoff names the open history files.

### Fixed

- **Reviewers get their criteria even when the orchestrator paraphrases the prompt** (#105). Orchestrators often summarise the gate templates, or send "read this brief and follow it exactly", and reviewers then skipped their rubric. In one session only 1 of 73 design reviewers opened theirs.
  - `design-reviewer` now carries every role's Review Criteria checklist and fills in a `### Criteria check` table, one row per item.
  - `plan-reviewer` carries the adversarial plan rubric's Review Categories and fills in the same kind of table over its category's checks.
  - `adversarial-reviewer` now starts with the receipt and reads its mode's rubric file, because the rubric's classification tables set severity.
  - All three reviewer types put a `Criteria applied:` line right after the verdict heading, naming the rubric they applied. A review without it is re-requested once, then accepted with a follow-up, so it never blocks a gate.
  - A test fails when an embedded checklist drifts from its source.
  - `evals/reviewer-rubric/` holds the eval behind the change. It runs by hand, never in CI. With planted defects, the missing test plan went from 0/3 to 3/3 caught, the missing API contract from 0/3 to 3/3, and the `any` type rated as the rubric requires from 0/3 to 3/3.
- **A rubric entry is not itself a requirement** (#112). A "BLOCKING" row sets severity; the finding blocks only when `protects` names a DoD item, the spec, a credible user scenario, or a written project standard (CLAUDE.md, coding standards, lint or tsconfig settings). The adversarial, plan, external-tool and UX rubrics state this in their mapping line, so Codex and Gemini reviewers, which get the rubric but not the guide, see it too. The no-`any` row now blocks only when the project states the rule, and is advisory otherwise. Before, reviewers split on `any` in projects with no such rule.
- **The reviewer eval scores replies with a Haiku judge** (#109). Regex scoring got cells wrong in both directions; a tool-less Haiku call now judges whether each planted defect is reported, for about $0.001 a trial. Calibration against 282 hand labels agreed on 279. Three published cells were corrected (see `evals/reviewer-rubric/README.md`).

### Changed

- **The overengineering check now comes before the "two or more reviewers, so iterate" line** (#103). The rule is: pass, clarify, cap, recurring or disputed, overengineering, then iterate (line 6 for a fixed critical/major finding or two or more reviewers, line 7 otherwise). Before, a round with blockers from two or more reviewers iterated before the overengineering check could run. This is a behaviour change: a round flagged `overengineering` now gets the check first.

### Upgrading

`/setup` skips instruction files (CLAUDE.md, AGENTS.md, GEMINI.md) that already have a metaswarm section, and `/update` does not rewrite them. Re-running `/setup` will not do it either. Existing projects must update their instruction file by hand from the new templates (`templates/CLAUDE.md`, `templates/AGENTS.md` and `templates/GEMINI.md` in the metaswarm plugin):

1. Replace "Delivery Scope & Review Iteration": the new bullet order, with Clarify after the clean pass.
2. Add the new "During Brainstorming" section: it loads the brainstorming extension at the start of every session.
3. CLAUDE.md only: replace the Context Recovery line, which now names the review history and `clarify-pending`.

Projects that generated phase agents (`.claude/agents/metaswarm-*.md`, from `/setup` or `metaswarm-agents.sh generate`) must run `/update`, or `metaswarm-agents.sh generate`, to pick up the reviewer criteria and the `Criteria applied:` receipt (#105). Role-type resolution uses those local copies first. Until they are regenerated, each review is re-requested once for the missing receipt. `metaswarm-agents.sh check` reports the copies as stale.

## 0.15.0

### Fixed

- **The Go coverage gate now fails below the threshold** (#78). `go test` has no threshold flag, so the `go test -coverprofile=coverage.out ./...` command that `/setup` wrote never failed. Setup now writes `.metaswarm/go-coverage-gate.go`, a standard-library Go program, and sets `enforcement.command` to `go run .metaswarm/go-coverage-gate.go`. It reads `.coverage-thresholds.json` on every run, compares exact statement counts (2,499 of 2,500 fails at 100%, though `go tool cover` shows 100.0%), enforces `lines` and `statements`, and reports `branches` and `functions` as not enforced. It passes the CI template's command guard. Existing Go projects: re-run `/setup`, which replaces the old `go test` command with the gate and writes the gate file, or set the command by hand (see `docs/coverage-enforcement.md`).
- **Re-running `/setup` with a new threshold updates `.coverage-thresholds.json`** (#79). With the new `--reconfigure` flag, which interactive `/setup` always passes, `lib/setup-mandatory-files.sh` updates an existing file's four thresholds and a `--cov-fail-under`/`--fail-under` value in `enforcement.command`, and keeps every other setting. This also applies the user's answers on a first `/setup` after `npx metaswarm setup` copied the template. It replaces the old bare `go test` command with the Go gate, keeping that command's own flags and packages, and warns when the command still embeds the old threshold in another form or names a different test runner than the one detected. The session hook's silent self-heal never changes an existing file. The script's JSON output gains a `warnings` array and escapes messages properly.
- **Test suites with an EXIT trap fail when they abort** (#75). On macOS bash 3.2 a `set -u` abort exited with the trap's status 0, so a crashed suite looked like a pass.
- **Gemini commands point at skills and files that exist** (#50). Eight generated `commands/metaswarm/*.toml` prompts told the agent to invoke a metaswarm skill that doesn't exist (`start-task`, `prime`, `review-design`, `self-reflect`, `brainstorm`, `update`, `handle-pr-comments`, `external-tools-health`). They now name the real skill (`design-review-gate`, `handling-pr-comments`) or tell the agent to follow the command's `commands/<name>.md` in the extension directory, with `PLUGIN_ROOT` set to it (for `/start-task` that is `commands/start-task.md`, the same flow Claude runs; Gemini's `/update` also names `gemini extensions update metaswarm`). A test checks every TOML target.
- **No more `npx metaswarm install`** (#74). The migrate skill's rollback notes named a command that doesn't exist. They now say to restore the old files from git, and what `npx metaswarm init` and `setup` actually do today. A test fails on any `metaswarm install` in tracked docs.
- **The two pipelines are stated, and every order statement matches** (#73). `guides/workflow-enforcement.md` now shows both: on the brainstorming path (`/start-task`, `/brainstorm`) the Design Review Gate reviews the design doc before writing-plans. In full orchestration it reviews the plan, after the Plan Review Gate. The CLAUDE/AGENTS/GEMINI templates, README, GETTING_STARTED, USAGE, the start and orchestrated-execution skills, the issue-orchestrator diagram and the landing page now name the Plan Review Gate and say which pipeline they describe. GETTING_STARTED's `/start-task` list had the gates in the wrong order. A line-level guard with self-test fixtures catches chains that skip the Plan Review Gate.
- **CI and hook templates fit the project** (#83).
  - `/setup` renders `.github/workflows/ci.yml` with the new `lib/render-ci.sh`. It keeps the toolchain steps for the detected stack (Node with npm, Python, Go or Rust) and drops the others. Other stacks (and pnpm, yarn, bun, Poetry, uv or Pipenv projects) are pointed at `templates/ci-coverage-job.yml`, and the required-check offer is skipped for them.
  - The workflow runs on pushes to the repo's default branch, read from `origin/HEAD` or `gh repo view`, instead of a hard-coded `main`. It checks pull requests into any branch.
  - After writing CI, `/setup` asks whether to make the `CI checks` job required on the default branch. On yes, `lib/require-ci-check.sh` adds a ruleset through `gh api`, leaving existing branch protection alone, and prints the manual steps if it can't.
  - The CI template and `templates/pre-push` run `lint` and `typecheck` only when `package.json` defines them. A failing script, or a `package.json` that can't be parsed, still fails the build or blocks the push. The hook now blocks on a failing typecheck, and uses pnpm when the project does.
  - The plan-review gate always runs for a plan that builds user-facing UI, whatever its size, so the check for a UI integration work unit isn't skipped.
- **PR skills no longer call scripts that don't exist** (#91). `handling-pr-comments` told the agent to run `bin/pr-comments-out-of-scope.sh`. Phase 2c now lists the out-of-scope comments itself: unresolved threads GitHub marks outdated or that no longer map to a diff line, and general PR discussion comments. `pr-shepherd`, the start skill and the issue-orchestrator offered `bin/create-pr-with-shepherd.sh`. They now say to run `gh pr create`, then `/pr-shepherd <pr-number>` (the orchestrator delegates it to a background shepherd). Phase 2c prints every comment in full, replies included. Neither script ever shipped. A test fails when a tracked doc, skill, command, agent or template references a `bin/` script that isn't in `bin/`.
- **Migrate backs up untracked legacy files instead of deleting them** (#90). Step 7 removed untracked copies with `rm -f`, which git can't undo. It now moves them to `.metaswarm/migrate-backup-<timestamp>/`, keeping their paths, and the summary names the folder. Rollback shows how to copy them back (symbolic links as links; a file already back counts as restored, a different file at the path is never overwritten, and a conflict or failed copy keeps the backup), Step 7 reports any file it couldn't move instead of counting it, and the "Reversible" note says so. A test runs the skill's own backup and restore snippets against a scratch repo.
- **The issue-orchestrator runs the Plan Review Gate** (#89). Phase 2 went Research → Plan → a lone CTO review, so neither the Plan Review Gate nor the 6-reviewer Design Review Gate ran, although its diagram showed both. Phase 2 now runs the `plan-review-gate` skill (3 adversarial reviewers), then the `design-review-gate` skill on the plan, both blocking, before work unit decomposition. The same change is made in `skills/start/agents/issue-orchestrator.md`. The order guard now splits each chain into steps, so it also catches emphasis (`**Design Review Gate**`), other arrows (`⇒`, `=>`), `/review-design`, an intermediate step (`Plan → Plan Validation → Design Review Gate`) and, on the brainstorming path, a Plan Review Gate before the Design Review Gate. The #73 regex still runs on every line, so nothing it caught is missed. Each variant has a self-test fixture.
- **The fallback CI job and the pre-push hook fit more projects** (#97).
  - `templates/ci-coverage-job.yml`, where `/setup` sends stacks it can't render a full workflow for, picks pnpm, yarn (classic or Berry), bun or npm from the lockfile instead of always running `npm ci`. Without a `package.json` it fails with a message to add the project's toolchain, and its header shows Poetry, uv, Pipenv and Java install lines.
  - `/setup` asks those stacks whether to add the coverage job, not whether to "create a CI pipeline" it won't write.
  - The pre-push hook stops the push when a project has a `package.json` but `node` isn't on PATH, instead of skipping lint and typecheck. Its format step uses pnpm only with a `pnpm-lock.yaml`, like lint and typecheck.
  - The rendered `ci.yml` passes actionlint with shellcheck (the coverage step's literal `$` pattern is annotated).
- **A plan revised in design review goes back through the Plan Review Gate** (#94). `guides/workflow-enforcement.md` and the design-review-gate skill now state what the issue-orchestrator already does: in full orchestration, a plan the Design Review Gate revises gets a fresh Plan Review Gate round, and a revision that fails it goes back through both gates. On the brainstorming path the Design Review Gate re-reviews a revised design doc in its usual fresh round, and the Plan Review Gate runs once, on the plan writing-plans writes. The order guard now treats a leading `/start-task` as the brainstorming path, splits chains on `➡`, `⮕`, `⟹`, `──►`, `─►`, plain `──` and a spaced ` > `, counts "Plans" as a plan step, and sees formatted gate names after an adjacent comma or semicolon. Prose with `;`, HTML, and `writing-plans` are not flagged. Each form has a self-test fixture.
- **Session start restores a missing Go coverage gate** (#87). When `.coverage-thresholds.json` runs `.metaswarm/go-coverage-gate.go` and the file is gone, the session hook's self-heal now writes it back from the plugin. When the gate is the only thing missing, it copies the file back without the full setup run, so customized command shims, the thresholds and the enforcement command are left as they are.

## 0.14.0

### Added

- **UX Reviewer is the 6th Design Review Gate reviewer** (#12). The gate now spawns PM, Architect, Designer, Security, UX Reviewer and CTO. The UX Reviewer has its own persona (`agents/ux-reviewer-agent.md`) and rubric (`rubrics/ux-review-rubric.md`). It checks that every user flow has a trigger and a visible outcome, that screens have a component hierarchy, that empty, loading and error states are defined, and that the design describes how the components are wired into the app shell. The integration work unit itself is checked at plan review (new Completeness row in `plan-review-rubric-adversarial.md`). A design with no user-facing UI is approved when the task needs none. Issue #12 had described this reviewer in the docs, but it was never added to the gate until now. There are now 23 agents and 10 rubrics, and a test ties the stated counts to the real files.

### Changed

- **Review findings carry `title` and `description`** (#58). Every finding uses six fields, `title`, `description`, `severity`, `protects`, `evidence` and `blocker`, and context recovery matches recurring findings by title and description.
- **Execution state splits "Retries" into VALIDATE attempts and review rounds** (#59). The VALIDATE counter counts consecutive failures and resets on PASS; review rounds follow the severity rule (cap 10). A pre-split state file's `Retries` value is read as VALIDATE attempts.
- **Escalation never approves** (#68). A review gate advances only when a fresh round has no `blocker: yes` finding, or when rule line 5's overengineering check downgrades every remaining blocker to a follow-up. Escalating to the human never approves: the options are Revise / Narrow scope / Defer / Cancel, and Override and `--force-override` are removed.
- **Workflow enforcement reconciled with superpowers >= 6.4.1** (#67). The canonical rules live in `guides/workflow-enforcement.md`; skills and the CLAUDE.md/AGENTS.md/GEMINI.md templates point to it.
- **Design Review Gate runs only for project-sized work** (#67). Quick tasks, chat-only designs and short design docs for small changes (superpowers 7.0.1+) skip it.
- **`docs/superpowers/specs/` is watched** (#67) alongside `docs/plans/`, and `/review-design --latest` searches both folders.
- **Plan Review Gate intercepts before writing-plans presents the plan** (#67), ahead of its own Execution Handoff.
- **Execution menu option 3 is now "Native inline execution"** (#67, `superpowers:executing-plans`), replacing "Parallel session"; the 3-option menu replaces writing-plans' 2-option handoff.
- **INSTALL.md lists all 9 referenced superpowers skills** (#67) and states the minimum version (superpowers >= 6.4.1, tested with 7.0.2).
- **The session hook surfaces metaswarm's knowledge base** (#70), with or without the beads plugin. At session start and compaction it inlines the MUST FOLLOW rules from `.beads/knowledge/` (capped at 10 rules or about 2 KB) and points to `/prime <topic>` for the rest. Without a working `jq` it adds only the pointer. Existing `bd prime` behaviour is unchanged.
- **Orphaned command mirrors are caught** (#64). `node lib/sync-resources.js --check` reports any `.claude/commands/*.md` that has no source in `commands/` and isn't on the exclusion list, and `--sync` removes it. Excluded names and non-`.md` files are never touched.
- **`/metaswarm-setup` and `/metaswarm-update-version` are now short deprecated aliases** for `/setup` and `/update` (#64). Their old npm-era bodies called CLI commands that don't exist (`install`, `changelog`), set the version even when agent regeneration failed, offered CI creation they never performed, and had a Go coverage gate that never failed.
- **`/external-tools-health` runs each adapter's `health` check** (#64) and reports `status`, `version`, `auth_valid` and `model`. It no longer relies on `command -v` and the repo's own self-test script.

### Fixed

- **`.claude/commands/` mirrors `commands/`** (#61), so this repo's unprefixed commands no longer serve stale copies. `node lib/sync-resources.js --check` blocks drift. `status.md` (it would shadow the built-in `/status`) and the two legacy commands are excluded.
- **bd/beads dependency drift** (#62). Removed `bd prime --work-type/--keywords/--files` flags (they never existed), `bd sync` (now `bd dolt push/pull`, only with a Dolt remote) and other nonexistent bd commands. The docs no longer claim `bd prime` loads metaswarm's knowledge base. Minimum versions are stated: bd ≥ 1.0.4 (tested with 1.3.4), and Dolt ≥ 2.4.0 only for server mode. `tests/deps/test-dependency-drift.sh` guards against regressions.
- **The plugin hook works when the plugin path contains a space.** `hooks/hooks.json` now quotes `${CLAUDE_PLUGIN_ROOT}`.
- **Every command has `description:` frontmatter**, so plugin installs list all 16 commands for the model, not only 4.
- **Documentation fixes from a pre-release review.**
  - `docs/coverage-enforcement.md` no longer documents the removed `init --with-husky --with-ci` flags.
  - INSTALL's superpowers command is now `claude plugin install superpowers@claude-plugins-official`.
  - The landing page and USAGE no longer list the removed Code Reviewer.
  - The skill, command, guide and rubric counts are corrected.
  - The templates use `/metaswarm:status` rather than the built-in `/status`.
  - The pr-shepherd agents name `metaswarm:pr-shepherd` instead of a `your-project:` placeholder.
  - The manual Husky steps install `husky` before `husky init`, and the CI coverage steps name the real job keys (`coverage-simple` / `coverage-merge`) in `templates/ci-coverage-job.yml` too.
  - CONTRIBUTING loads a local checkout with `claude --plugin-dir` (there is no `claude plugin add`).
  - The code-review and adversarial-review rubrics name the Adversarial Reviewer as their user.

### Removed

- **Deprecated agent stubs `coder-agent`, `researcher-agent` and `code-review-agent`** (deprecated in 0.13.0) are removed from `agents/` and `skills/start/agents/`. Use `metaswarm:coder`, `metaswarm:researcher` and `metaswarm:adversarial-reviewer`. `bin/metaswarm-usage` still recognises the old names in historical transcripts.
- **Legacy `adapters.<tool>.model` in `.metaswarm/external-tools.yaml`** (deprecated in 0.13.0) is no longer read. The adapters warn if it's still present; set `roles.<role>.codex|gemini` in `.metaswarm/models.yaml` instead.

### Upgrade note

Neither `/update` (marketplace plugin update) nor `npx metaswarm setup` (skips an instruction file that already mentions metaswarm) rewrites a project's own CLAUDE.md, AGENTS.md or GEMINI.md. Projects that already copied metaswarm's CLAUDE.md, AGENTS.md or GEMINI.md templates (or their `-append` variants) should refresh the "Workflow Enforcement" and "Quality Gates" sections from the new templates by hand.

## 0.13.0

### Added
- **Phase-named subagent types with per-phase default models** (#53): every phase now spawns a role type instead of `general-purpose`. Roster: `design-reviewer`, `plan-reviewer`, `adversarial-reviewer`, `planner` (opus); `researcher`, `coder`, `pr-shepherd-agent`, `knowledge-curator-agent` (sonnet); `issue-orchestrator`, `swarm-coordinator-agent` (inherit). Every `agents/*.md` and `skills/start/agents/*.md` now has frontmatter with `name`, `description`, `model` (22 agents, +3 deprecated).
- **`roleType("<role>")` and a resolution rule** (`guides/agent-coordination.md`, "Role type resolution"): spawn sites name a role, resolved as: use `metaswarm-<role>` if `.claude/agents/metaswarm-<role>.md` exists, otherwise `metaswarm:<role>` (the plugin default, which carries the same model), so an unconfigured project still works.
- **`.metaswarm/models.yaml`** (from `templates/models.yaml`) is the per-project override file. Setup, `/update`, `/status` and migrate generate and check `.claude/agents/metaswarm-<role>.md` from it via `bin/metaswarm-agents.sh`.
- **Per-call model for coder escalation**: coder retries can escalate to a stronger model by passing `model` on the spawn call, rather than via a different agent type.
- **`bin/metaswarm-usage`**: report of subagent cost by agent type, model, phase and type × model (which type actually ran on which model), plus review-gate rounds, from Claude Code transcripts; maps legacy agent types for a pre-rollout baseline.
- **Host docs**: "Role types on this host" tables for Codex, Gemini, OpenCode and Cursor in `skills/start/references/` and `GEMINI.md`, with research sources and what is unverified. Hosts without a per-role model get the role name passed through to their generic spawn, and the host default model applies.
- **README "Per-phase models"** section.
- **Delivery Scope and Overengineering policy** (#54, `guides/delivery-scope.md`): one source of truth for what may block delivery (a credible normal-usage failure, a missing or contradictory requirement, a broken key happy path, an important error or recovery-path failure), what must not expand a work unit, and the overengineering signals. Synced to the skills that need it; root and template `CLAUDE.md`/`AGENTS.md`/`GEMINI.md` carry the core rule inline plus a reference to the guide.
- **Finding contract** (#54): every review finding carries `severity` (critical | major | minor | nit), `protects`, `evidence` and `blocker`. A finding blocks only if it is critical or major AND names what it protects; otherwise it is advisory. FAIL (or NEEDS_REVISION) requires at least one `blocker: yes` finding. Minor/nit findings become follow-ups (BEADS tasks, else a `### Follow-ups` list in the PR body). Rubrics, reviewer agents, gates and the issue-orchestrator's reviewer prompt use it.

### Changed
- **Severity-gated review iteration replaces the fixed 3-iteration cap** (#54): after each review round the orchestrator applies an ordered rule (PASS when no blockers; escalate at the 10-round `SAFETY_CAP`, or when a blocker recurs or reviewers disagree on it; otherwise fix and run a FRESH review, with an overengineering check that can downgrade blockers to follow-ups). Applies to orchestrated execution, the plan review gate, the design review gate, `/review-design`, `/start-task`, `start`, `brainstorming-extension` and the issue-orchestrator. Escalation reports group findings by severity and include round history and a recommendation; `/review-design --force-override` is offered on any escalation.
- **VALIDATE retries are scoped** (#54): the 3-attempt Recovery Protocol (and coder model escalation) now applies only to VALIDATE failures (tests, coverage, lint, typecheck); review FAILs follow the severity rule.
- **External-tool adapters** (#54): the Codex and Gemini review prompts ask for the 4 contract fields and return FAIL only on a `blocker: yes` finding (prompt text only; no parser change).
- **Design review gate result schema** (#54): `ReviewResult.blockers: string[]` and the gate's inline persona schemas' `"blockers"` arrays are replaced by `findings: Finding[]` (`{ severity, protects, evidence, blocker }`); `suggestions` and `questions` are kept. Verdict words (APPROVED/NEEDS_REVISION, PASS/FAIL) are unchanged.
- **Codex adapter passes the configured model**: `codex exec` now receives `-m <model>` when a model is configured for the role (`.metaswarm/models.yaml`) or via the legacy `adapters.codex.model`. Previously the configured model was reported but never passed. With nothing configured, no `-m` is passed and your `~/.codex/config.toml` model still applies.
- **No validator type, deliberately**: VALIDATE is always run by the orchestrator itself ("trust nothing, verify everything" — it never delegates quality gates to a subagent and never trusts a subagent's report), so a validator agent would never be spawned. The issue's initial roster listed one; the design refined it out.
- **Coverage gate**: `.coverage-thresholds.json` `enforcement.command` now runs the bash test suites (`tests/*/test-*.sh`), since the project has no `pnpm test:coverage`. The gate (and CI) also runs `node --test --experimental-test-coverage` for `bin/metaswarm-usage` with `--test-coverage-{lines,branches,functions}=100` (via `tests/lib/coverage-gate.sh`), so a coverage drop fails it. Developing metaswarm therefore needs Node.js >= 22.8 (the gate says so explicitly); the installer's Node 18+ runtime requirement is unchanged. The bash scripts are covered by behavioural suites; line coverage is not measured for shell (would need kcov/bashcov).
- **CI** runs every `tests/*/test-*.sh` suite in one step plus the usage tests with coverage.

### Deprecated
- `coder-agent`, `researcher-agent` and `code-review-agent` are stubs pointing at `coder`, `researcher` and `adversarial-reviewer`. They are removed in 0.14.0.
- `adapters.*.model` in the external-tools config is deprecated in favour of `roles.<role>.codex|gemini` in `.metaswarm/models.yaml`; the legacy key still works in 0.13.x with a stderr deprecation warning and is removed in 0.14.0.

### Upgrade notes
- **Restart Claude Code** after `.claude/agents/` is first created; agent types are loaded at session start.
- **Claude Code v2.1.251 or later is required** for the per-agent model frontmatter behavior.

## 0.12.0

### Added
- **`/handoff` command and `handoff` skill**: Analyzes the current session and writes a self-contained handoff document to `docs/handoffs/handoff-<YYYY-MM-DD-HHmm>.md` capturing the objective, current status, working-tree state, required reading (specs/designs/plans/code `file:line`/tests), and key decisions — so a fresh agent with zero prior context can resume the work. Emits a single closing sentence of the form `Read <file>.md and do <concrete next action>.` Wired across all platforms: Claude command (`commands/handoff.md`, `.claude/commands/handoff.md`), Gemini/Codex TOML (`commands/metaswarm/handoff.toml`, generated from `lib/sync-resources.js`), and skill definition (`skills/handoff/SKILL.md`)
- **First-class Codex CLI plugin support** (#44): Native `.codex-plugin/plugin.json` manifest and marketplace entry, platform-aware setup/status skills, and expanded session-start hook handling so Codex CLI is a first-class target alongside Claude Code and Gemini CLI

## 0.11.0

### Changed
- **Beads integration updated for standalone plugin (v0.63.3+)**: Metaswarm now defers to the standalone beads plugin (`/plugin install beads` from steveyegge/beads marketplace) for context priming, semantic summarization, and config management
- **Context recovery simplified**: `bd prime` now runs automatically via the beads plugin's SessionStart and PreCompact hooks — agents no longer need to call it manually
- **`/self-reflect` references `bd compact`**: Semantic summarization of closed issues now uses the beads plugin's native `bd compact` command instead of the former custom script
- **`bd decision` for persistent decision tracking**: Key Decisions sections in CLAUDE.md templates, orchestrated-execution, and worktree-development guide now reference `bd decision` for recording architectural decisions that survive compaction
- **Developer setup and README templates**: Updated to recommend standalone beads plugin installation from marketplace as the primary path

### Removed
- `scripts/beads-self-reflect.ts` — replaced by `bd compact` in the standalone beads plugin
- `templates/beads-config.yaml` — beads plugin manages its own configuration
- Setup copies of both files (`skills/setup/scripts/`, `skills/setup/templates/`)

### Added
- `tests/templates/test-beads-cleanup.sh` — 27-assertion regression test for beads integration cleanup
- 2 new test cases in `tests/hooks/test-session-start.sh` — verify dedup behavior (bd prime skipped when standalone beads detected, called when not)

## 0.10.0

### Added
- **Native Gemini CLI extension**: Install with `gemini extensions install https://github.com/dsifry/metaswarm.git`. Includes extension manifest (`gemini-extension.json`), context file (`GEMINI.md`), and 12 TOML commands in `commands/metaswarm/`
- **Native Codex CLI package**: Install with `curl -sSL .../install.sh | bash`. Clones repo and symlinks skills into `~/.agents/skills/`. Skills are invoked by their SKILL.md `name` field (e.g., `$start`, `$setup`). Includes install script (`.codex/install.sh`) and usage guide (`.codex/README.md`)
- **YAML frontmatter added** to 3 skills that lacked it: `create-issue`, `handling-pr-comments`, `pr-shepherd`. All 13 skills now have proper frontmatter for Codex discoverability
- **Cross-platform installer**: `npx metaswarm init` detects installed CLIs (claude, codex, gemini) and installs metaswarm for each. Supports `--claude`, `--codex`, `--gemini` flags for targeted install
- **Platform detection module** (`lib/platform-detect.js`): Detects installed CLIs, returns config paths and install methods for each platform
- **Platform adaptation reference** (`skills/start/references/platform-adaptation.md`): Documents tool equivalents, graceful degradation, and command syntax across all three platforms
- **Instruction file templates**: `templates/AGENTS.md`, `templates/AGENTS-append.md`, `templates/GEMINI.md`, `templates/GEMINI-append.md` for Codex and Gemini project setup
- **Multi-platform setup**: `lib/setup-mandatory-files.sh` now supports `--platform claude|codex|gemini|all` flag to write platform-appropriate instruction files
- **Platform-aware session-start hook**: `hooks/session-start.sh` self-locates its plugin root using `$CLAUDE_PLUGIN_ROOT`, `$extensionPath`, or script directory fallback
- **TOML command sync**: `lib/sync-resources.js` now generates and validates Gemini TOML commands, checks version sync across all manifests (package.json, plugin.json, gemini-extension.json)
- **Test suites**: `tests/gemini/`, `tests/codex/`, `tests/cli/` with validation for extension structure, skill symlinks, and installer behavior
- **`AGENTS.md` at repo root**: Codex CLI instruction file with metaswarm workflow, quality gates, and session completion rules
- **`GEMINI.md` at repo root**: Gemini CLI extension context with commands, quality gates, and platform notes

### Changed
- **npm package un-deprecated**: `package.json` no longer has `deprecated` field. The npm package is now the cross-platform installer
- **npm package description**: Updated to "Cross-platform installer for metaswarm"
- **CLI rewritten** (`cli/metaswarm.js`): Now supports `init`, `setup`, `detect` commands with platform flags. Replaces old deprecation-warning-only behavior
- **Version bumped to 0.10.0** across: `package.json`, `.claude-plugin/plugin.json`, `gemini-extension.json`
- README.md, INSTALL.md, GETTING_STARTED.md updated with Codex and Gemini installation paths
- `package.json` `files` array updated to include `lib/`, `.codex/`, `AGENTS.md`, `GEMINI.md`, `gemini-extension.json`
- `package.json` `keywords` updated to include `codex-cli` and `gemini-cli`

## 0.9.2

### Changed
- Updated plugin.json description with Gemini/Codex and accurate counts

## 0.9.1

### Fixed
- Corrected plugin install commands throughout docs

## 0.9.0

### Added
- **Claude Code marketplace plugin distribution**: metaswarm is now installed via `claude plugin marketplace add dsifry/metaswarm-marketplace && claude plugin install metaswarm`, replacing the npm `npx metaswarm init` method. The npm package is deprecated and prints a deprecation warning
- **Setup skill** (`skills/setup/`): Interactive guided project setup that replaces `npx metaswarm init`. Detects language, framework, test runner, linter, and CI, then configures everything automatically
- **Migrate skill** (`skills/migrate/`): Automated migration from npm installation to plugin. Detects old `.claude/plugins/metaswarm/` files, verifies content matches, removes stale copies, and creates project-local command shims
- **Status skill** (`skills/status/`): 9 diagnostic checks — plugin version, project setup, command shims, legacy install detection, BEADS plugin, bd CLI, external tools, coverage thresholds, and Node.js
- **Session-start hook** (`hooks/session-start.sh`): Context priming, legacy npm installation detection with migration prompt, BEADS dedup, and self-healing mandatory file writes
- **`/start` alias command**: Shorthand for `/start-task`
- **`/setup` command**: Routes to the setup skill (replaces `/metaswarm-setup`)
- **`/update` command**: Routes to plugin update (replaces `/metaswarm-update-version`)
- **`/status` command**: Routes to the status diagnostic skill
- **Shell script for mandatory files**: `hooks/session-start.sh` writes CLAUDE.md and other required files if the agent skips them, ensuring projects always have the correct configuration
- **Marketplace repository**: Created `dsifry/metaswarm-marketplace` for plugin distribution
- **Cross-CLI validation**: Setup and migration workflows validated across Claude Code, Gemini CLI, and Codex CLI

### Changed
- **Primary installation method**: Plugin marketplace (`claude plugin install metaswarm`) replaces npm (`npx metaswarm init`)
- **npm package deprecated**: `package.json` includes deprecation notice pointing to plugin marketplace
- **Command names simplified**: `/metaswarm-setup` → `/setup`, `/metaswarm-update-version` → `/update` (legacy aliases preserved)
- Updated counts: 13 skills (was 9), 15 commands (was 9), 8 rubrics

### Upgrade Instructions
- **From v0.7.x / v0.8.x**: Run `claude plugin marketplace add dsifry/metaswarm-marketplace && claude plugin install metaswarm`, then `/metaswarm:migrate` in Claude Code to clean up old npm-installed files. See [INSTALL.md](INSTALL.md#upgrading-to-v090) for details
- **From v0.6.x or earlier**: Same as above, then run `/setup` to get the interactive configuration
- **Already on plugin**: Run `/update` in Claude Code

## 0.8.0

### Added
- **Workflow enforcement rules** in CLAUDE.md templates: mandatory intercepts at every superpowers handoff point (brainstorming → writing-plans → executing-plans → finishing-a-branch) to ensure quality gates are never bypassed
- **Execution method choice**: agents now always ask the user whether to use metaswarm orchestrated execution (more thorough, more tokens) or superpowers execution skills (faster, lighter-weight) — no default, user decides
- **BEADS context persistence**: approved plans, project context, and execution state are written to `.beads/plans/` and `.beads/context/` so agents can recover after context compaction or session interruption
- **Context recovery protocol** (`bd prime --work-type recovery`): reloads approved plan, completed work, and current execution position from disk after context loss
- **Start-task recovery check**: detects interrupted executions at startup, asks user to resume or start fresh
- **Pre-PR self-reflect**: knowledge capture moved from post-merge to before PR creation; KB updates are committed as part of the PR so learnings land atomically with the code
- **Subagent discipline rules**: `--no-verify` prohibition, TDD enforcement, file scope rules, and no-self-certify rules added to coder-agent and orchestrated-execution spawn templates
- **EnterPlanMode intercept**: CLAUDE.md instructs agents to use `/start-task` instead of `EnterPlanMode` for tasks touching 3+ files (EnterPlanMode bypasses all quality gates)
- **Standalone TDD review**: after TDD sessions modifying 3+ files, agent asks user if they want adversarial review before committing
- **Coverage source of truth unification**: `.coverage-thresholds.json` is now explicitly the single source of truth across all skills including `verification-before-completion`
- **Plan persistence in plan-review-gate**: approved plans are written to `.beads/plans/active-plan.md` after gate approval + user approval
- **Execution state tracking**: `.beads/context/execution-state.md` tracks current work unit, phase, and retry count across phase transitions

### Changed
- **Command namespace simplified**: removed `/project:` prefix from 259 references across 52 files — commands now use `/start-task`, `/review-design`, `/self-reflect`, etc.
- **Brainstorming-extension rewritten**: replaced aspirational YAML triggers with documentation of the actual 3-layer enforcement mechanism (CLAUDE.md instructions, start-task command, skill documents)
- **Project Context Document now persisted to disk**: written to `.beads/context/project-context.md` and updated after each work unit commit
- **PR shepherd self-reflect timing**: post-merge knowledge capture is now a fallback only (primary capture happens pre-PR)
- **Cross-platform sed syntax**: cleanup commands use `OSTYPE` detection for macOS vs GNU/Linux compatibility
- **Gitignore template**: added `!.env.example` negation, BEADS runtime exclusions, and execution state exclusions
- **Code fence language specifiers**: added `text` language to all bare fenced code blocks for markdown lint compliance
- Updated counts: 9 skills (was 8), 9 commands, 8 rubrics

## 0.7.1

### Fixed
- `npx metaswarm init --full` crashed because npm strips `.gitignore` files from packages. Renamed template to `gitignore` (no dot) so it ships correctly.

## 0.7.0

### Added
- **Claude-guided installation** (`/metaswarm-setup`): Interactive setup that detects your project's language, framework, test runner, linter, formatter, package manager, CI system, and git hooks — then customizes everything automatically. Supports 7 languages (TypeScript, Python, Go, Rust, Java, Ruby, JavaScript), 15+ frameworks, and all major toolchains
- **Self-update command** (`/metaswarm-update-version`): Check for new metaswarm versions, show changelog, update files, re-detect project context, and refresh the project profile
- **Project profile** (`.metaswarm/project-profile.json`): Stores detection results, user choices, and derived commands for future reference and updates
- **`npx metaswarm install`** CLI command: Separate heavy file-copy operation that can be invoked by the setup skill or run directly

### Changed
- **`npx metaswarm init` is now a thin bootstrap**: Copies only 3 files (metaswarm-setup command, metaswarm-update-version command, minimal CLAUDE.md reference) instead of 60+ files. Points user to `/metaswarm-setup` for interactive guided setup
- **`npx metaswarm init --full`** preserves the legacy behavior (init + install in one step) for CI/scripting environments
- README.md install section rewritten around two-step guided flow
- INSTALL.md restructured: "Recommended: Claude-Guided Setup" as primary, "Manual / CI Installation" as fallback
- GETTING_STARTED.md quickstart updated to the new flow
- CLAUDE.md template updated with both new commands

## 0.6.0

### Added
- **External AI tool delegation** (`skills/external-tools/`): Delegate implementation and review tasks to OpenAI Codex CLI and Google Gemini CLI. Cross-model adversarial review ensures the writer is always reviewed by a different model. Availability-aware escalation chain: Model A (2 tries) → Model B (2 tries) → Claude (1 try) → user alert
- **Codex CLI adapter** (`skills/external-tools/adapters/codex.sh`): Shell adapter for OpenAI Codex CLI with health, implement, and review commands
- **Gemini CLI adapter** (`skills/external-tools/adapters/gemini.sh`): Shell adapter for Google Gemini CLI with health, implement, and review commands
- **Shared adapter helpers** (`skills/external-tools/adapters/_common.sh`): 14 shared helper functions including `safe_invoke()` with macOS-compatible timeout fallback, worktree management, cost extraction, structured JSON output, and error classification
- **Cross-model review rubric** (`rubrics/external-tool-review-rubric.md`): Binary PASS/FAIL rubric for cross-model adversarial review with file:line evidence requirements
- **External tools config template** (`templates/external-tools.yaml`): Per-project configuration for adapter settings, routing strategy, and budget limits
- **External tools setup guide** (`templates/external-tools-setup.md`): User-facing installation and authentication guide for Codex and Gemini CLI
- **`/external-tools-health` command** (`commands/external-tools-health.md`): Slash command to check external tool availability and authentication status
- **External tools verification script** (`bin/external-tools-verify.sh`): End-to-end verification with 15 checks covering shared helpers, both adapters, and file existence
- **External tools detection in start-task**: `/start-task` now auto-detects installed external tools and suggests enabling them
- **External tools onboarding**: Added external tools sections to INSTALL.md, GETTING_STARTED.md, and CLAUDE.md template
- **`metaswarm init` copies external-tools.yaml**: Copies config template to `.metaswarm/` during project initialization (disabled by default)

### Changed
- Updated counts: 8 skills (was 7), 8 commands (was 8), 7 rubrics (was 7)
- CLAUDE.md template now includes external tools section
- Start-task command includes external tools availability check as step 0.5

## 0.5.1

### Added
- **Visual review skill** (`skills/visual-review/SKILL.md`): Playwright-based screenshot capture for reviewing web UIs, presentations (Reveal.js slides), and rendered pages. Supports local files, localhost servers, and deployed URLs with responsive viewport testing
- **Visual review remote support**: HTTP file server fallback for headless/remote environments where `open` command is unavailable

### Changed
- CLAUDE.md template now includes visual review reference

## 0.5.0

### Added
- **Team Mode** support with dual-mode coordination: uses `TeamCreate`/`SendMessage` when available, falls back to `Task` mode automatically
- **Plan Review Gate** (`skills/plan-review-gate/SKILL.md`): 3 adversarial reviewers (Feasibility, Completeness, Scope & Alignment) validate every implementation plan before execution begins
- **6 development guides** (`guides/`): agent-coordination, git-workflow, testing-patterns, coding-standards, worktree-development, build-validation
- **Adversarial plan review rubric** (`rubrics/plan-review-rubric.md`)
- Previously untracked framework files now included (commands, plugin copies, rubrics, templates, scripts)

### Fixed
- 132 "(example path)" rendering bugs across 19 agent files

### Changed
- Updated counts: 7 skills (was 6), 8 commands (was 7), 7 rubrics (was 6)
- CLI scaffolding updated with new templates and guides

## 0.4.1

### Changed
- Site updates for v0.4.0 process improvements

## 0.4.0

### Added
- **Plan validation pre-flight checklist**: Catches structural issues (architecture, dependencies, API contracts, security, UI/UX, external dependencies) before design review
- **UX Reviewer**: Added as 6th design review agent to verify user flows and integration work units
- **Project context document**: Maintained by orchestrator, passed to each coder subagent to prevent context loss
- **`SERVICE-INVENTORY.md` tracking**: Tracks services, factories, and shared modules across work units
- **External dependency detection**: Scans specs for API keys/credentials and prompts users before implementation
- **New templates**: `.gitignore`, `.env.example`, `SERVICE-INVENTORY.md`, `UI-FLOWS.md`, `CLAUDE.md`, `CLAUDE-append.md`, `ci.yml`

### Changed
- Quality gates converted from advisory recommendations to **blocking state transitions** with explicit state machine
- Coverage enforcement reads `.coverage-thresholds.json` as a blocking gate
- 12 anti-patterns documented (up from 8), including: skipping coverage, building UI in isolation, advisory quality gates, proceeding without external credentials

## 0.3.2

### Added
- "One-Shot Build" recipe in GETTING_STARTED.md: end-to-end example from empty repo to working app in one prompt
- "One Prompt. Full App." section on docs site with copyable setup and prompt
- Quick one-shot example in README.md install section
- Tips for writing effective one-shot specs (DoD items, tech stack, file scope, checkpoints)

## 0.3.1

### Changed
- Updated `docs/index.html` site to reflect v0.3.0 changes: 9-phase pipeline with orchestrated execution loop, "Trust Nothing, Verify Everything" section, dual-mode code reviewer, updated component counts (6 skills, 6 rubrics), proactive human checkpoints

## 0.3.0

### Added
- **Orchestrated Execution skill** (`skills/orchestrated-execution/SKILL.md`): 4-phase execution loop (IMPLEMENT → VALIDATE → ADVERSARIAL REVIEW → COMMIT) for rigorous, spec-driven implementation of complex tasks
- **Adversarial Review rubric** (`rubrics/adversarial-review-rubric.md`): Binary PASS/FAIL spec compliance verification with evidence requirements (file:line citations), distinct from collaborative code review
- **Dual-mode Code Review Agent**: Collaborative mode (existing, APPROVED/CHANGES REQUIRED) and Adversarial mode (new, PASS/FAIL against DoD contract with fresh reviewer rule)
- **Work Unit Decomposition** in Issue Orchestrator: Break implementation plans into discrete work units with DoD items, file scopes, and dependency graphs
- **Final Comprehensive Review** phase: Cross-unit integration check after all work units pass individually
- **Problem Definition Phase** in start-task command: Ensures clear scope, DoD items, file scope, and human checkpoints before implementation
- **"Choosing a Workflow" decision guide** in USAGE.md: Helps users pick the right level of process for their task
- **Recovery protocol**: Structured DIAGNOSE → CLASSIFY → RETRY (max 3) → ESCALATE with failure history

### Changed
- Issue Orchestrator workflow now uses 4-phase orchestrated execution loop instead of linear implementation flow (backward compatible — linear flow still works for tasks without DoD items)
- Workflow phases expanded from 8 to 9 (added Work Unit Decomposition, Orchestrated Execution, Final Review)
- README architecture diagram updated to show orchestrated execution loop
- Design principles updated: added "Trust Nothing, Verify Everything" and expanded "Human-in-the-Loop" to include proactive checkpoints
- GETTING_STARTED.md: added Step 4.5 explaining orchestrated execution with when-to-use and when-not-to-use guidance
- Updated counts: 6 skills (was 5), 6 rubrics (was 5)

## 0.2.0

### Added
- `--with-coverage` flag: copies `coverage-thresholds.json` to project root
- `--with-husky` flag: initializes Husky and installs pre-push coverage enforcement hook (implies `--with-coverage`)
- `--with-ci` flag: creates `.github/workflows/coverage.yml` for CI coverage gating (implies `--with-coverage`)
- Pre-publish check for `package.json` before attempting `npx husky init`
- `templates/pre-push`: Husky-compatible pre-push hook with lint, typecheck, format, and coverage checks
- `templates/ci-coverage-job.yml`: GitHub Actions workflow for coverage enforcement
- `docs/coverage-enforcement.md`: documentation for the three enforcement gates

### Changed
- `metaswarm init` without flags still works as before (no breaking changes)
- Husky recommendation message now suggests `metaswarm init --with-husky`
- Summary output reports only what was actually set up (not just what was requested)
- Updated `INSTALL.md`, `GETTING_STARTED.md`, and `docs/coverage-enforcement.md` with flag-based setup instructions

## 0.1.0

- Initial release
- CLI scaffolding via `metaswarm init`
- 18 agents, 5 skills, 7 commands, 5 rubrics
- BEADS knowledge base templates
- Auto-detection of `.husky/` for pre-push hook installation
