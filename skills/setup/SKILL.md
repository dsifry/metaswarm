---
name: setup
description: Interactive project setup — detects your project, configures metaswarm, writes project-local files
---
On Antigravity this skill is longer than the loader shows: read the full file at `~/.gemini/config/plugins/metaswarm/skills/setup/SKILL.md` before acting (if that path is missing, take the `path` of the plugin named `metaswarm` from `agy plugin list --json`).

# Setup

Interactive setup for metaswarm. Detects your stack, asks targeted questions, writes project-local files, and creates platform-appropriate instruction files and command shims. Replaces both `npx metaswarm init` and the old `/metaswarm-setup` command.

<CRITICAL-REQUIREMENTS>
Setup MUST produce the mandatory outputs for the active platform. A shell script handles them automatically — you MUST run it.

After Phase 2 (user questions), determine the correct coverage command from the detection results, then run this Bash command:

```bash
# --- resolve PLUGIN_ROOT: first match wins, in this order ---
# agy's own install: the fixed Antigravity plugin directory, else the path agy reports for the plugin named metaswarm
agy_plugin_root() {
  if [ -d "$HOME/.gemini/config/plugins/metaswarm" ]; then printf '%s' "$HOME/.gemini/config/plugins/metaswarm"; return 0; fi
  command -v agy >/dev/null 2>&1 && command -v jq >/dev/null 2>&1 || return 0
  agy_root="$(agy plugin list --json 2>/dev/null | jq -r '[.. | objects | select(.name? == "metaswarm") | .path? | strings][0] // empty' 2>/dev/null)"
  if [ -n "$agy_root" ] && [ -d "$agy_root" ]; then printf '%s' "$agy_root"; fi
}
# 0: inside Antigravity, agy's own install first: agy inherits PATH and variables that name other hosts' copies
if [ -n "${ANTIGRAVITY_AGENT:-}" ]; then
  agy_found="$(agy_plugin_root)"
  if [ -n "$agy_found" ]; then PLUGIN_ROOT="$agy_found"; fi
fi
# 1-3: the environment (the plugin root variable, then Claude Code's, then the Gemini extension path)
PLUGIN_ROOT="${PLUGIN_ROOT:-${CLAUDE_PLUGIN_ROOT:-${extensionPath:-}}}"
# 3: the Codex plugin cache
if [ -z "$PLUGIN_ROOT" ]; then
  setup_script="$(find "${CODEX_HOME:-$HOME/.codex}/plugins/cache" -path '*/metaswarm/*/lib/setup-mandatory-files.sh' -print -quit 2>/dev/null)"
  if [ -n "$setup_script" ]; then
    PLUGIN_ROOT="$(cd "$(dirname "$setup_script")/.." && pwd)"
  fi
fi
# 4: the plugin bin/ on PATH (Claude Code puts it there)
if [ -z "$PLUGIN_ROOT" ] && command -v metaswarm-agents.sh >/dev/null 2>&1; then
  PLUGIN_ROOT="$(dirname "$(dirname "$(command -v metaswarm-agents.sh)")")"
fi
# 5-6: agy's own install (inside Antigravity it was already tried first)
if [ -z "$PLUGIN_ROOT" ]; then PLUGIN_ROOT="$(agy_plugin_root)"; fi
# --- end resolve PLUGIN_ROOT ---
if [ -z "$PLUGIN_ROOT" ] && [ -f "$(pwd)/lib/setup-mandatory-files.sh" ]; then
  PLUGIN_ROOT="$(pwd)"
fi
bash "${PLUGIN_ROOT}/lib/setup-mandatory-files.sh" "$(pwd)" <threshold> "<coverage-command>" --platform <platform> --reconfigure
```

Where:
- `<threshold>` is the user's chosen percentage (e.g., `100`)
- `<coverage-command>` is the enforcement command for their test runner:
  - pytest → `"pytest --cov --cov-fail-under=<threshold>"`
  - vitest/pnpm → `"pnpm vitest run --coverage"`
  - jest/npm → `"npx jest --coverage"`
  - go → `"go run .metaswarm/go-coverage-gate.go"` (`go test` has no threshold flag; the script writes this gate program, which runs `go test -coverprofile=coverage.out ./...` and fails below the thresholds in `.coverage-thresholds.json`)
  - cargo → `"cargo tarpaulin --fail-under <threshold>"`
- `<platform>` is `codex`, `claude`, `gemini`, `antigravity`, `pi`, or `all`. Prefer:
  - `antigravity` when running in Antigravity (`ANTIGRAVITY_AGENT` is set). Check this first, before the others: `agy` shares `AGENTS.md` with Codex, and Claude or Codex variables can leak into a nested `agy` session
  - `pi` when running in pi (`PI_CODING_AGENT` is `true`). Check this second: pi inherits the variables of a host that started it
  - `codex` when running in Codex (`PLUGIN_ROOT` or `CODEX_HOME` is present, or the user invoked `$setup`)
  - `claude` when running in Claude Code (`CLAUDE_PLUGIN_ROOT` is present, or the setup skill was invoked there)
  - `gemini` when running in Gemini (`extensionPath` is present, or the setup skill was invoked there)
  - `all` only when the user explicitly asks to configure every supported CLI
- `--reconfigure`: always pass it from interactive setup, so the user's answers apply even when `.coverage-thresholds.json` already exists (a re-run, or a first run after `npx metaswarm setup` copied the template). It updates the thresholds, a `--cov-fail-under`/`--fail-under` value in `enforcement.command` and an old bare `go test` command, and keeps every other setting. Only the session hook's self-heal omits it, so a silent background run never changes the file.

The script handles:
1. **Instruction file** — `AGENTS.md` for Codex, `CLAUDE.md` for Claude, `GEMINI.md` for Gemini; appends metaswarm section (or writes new), skips if already present. For Antigravity it is the shared `AGENTS.md`: the script adds the `## metaswarm on Antigravity` section when the file lacks it, even if the file already has the Codex metaswarm section, and leaves the Codex text as it is. pi works the same way with `## metaswarm on pi`
2. **`.coverage-thresholds.json`** — writes at project root with correct thresholds and command (with `--reconfigure`, updates an existing one). For Go it also writes `.metaswarm/go-coverage-gate.go`
3. **Claude command shims** — for Claude/all only, writes `.claude/commands/start-task.md`, `prime.md`, `review-design.md`, `self-reflect.md`, `pr-shepherd.md`, `brainstorm.md`

The script outputs JSON with what was created/skipped/warned/errored. Check that `"status": "ok"`, and show the user every entry in `warnings` (for example an `enforcement.command` that still embeds the old threshold).

The block resolves the plugin root in a fixed order. Inside Antigravity (`ANTIGRAVITY_AGENT` is set) agy's own install comes first (`~/.gemini/config/plugins/metaswarm`, then the `path` agy reports), because agy inherits a PATH and variables that can name another host's older copy. Then: `PLUGIN_ROOT`, `CLAUDE_PLUGIN_ROOT`, the Gemini and Codex paths, the directory above `command -v metaswarm-agents.sh`, `~/.gemini/config/plugins/metaswarm`, then the `path` of the plugin named `metaswarm` from `agy plugin list --json`. Each shell call starts fresh, so repeat the block in every call that uses `$PLUGIN_ROOT`. If `PLUGIN_ROOT` is still empty after the block, stop running plugin scripts and tell the user the plugin directory was not found.

**If the script is not available or fails**, fall back to writing these files manually with the Write tool. Do NOT skip them.
</CRITICAL-REQUIREMENTS>

## Pre-Flight

### Existing Profile Check

Use Glob to check if `.metaswarm/project-profile.json` exists.

- **If it exists**: Read it, present the current configuration summary, and ask the user via AskUserQuestion: "You already have a metaswarm project profile. Re-run setup (overwrites choices) or skip?" Options: "Re-run setup" / "Skip". If the user skips, stop with: "Setup skipped. Existing configuration unchanged."
- **If it does not exist**: Continue to Project Detection.

---

## Phase 1: Project Detection

Scan the project directory silently using Glob and Read. Do NOT ask the user for any of this information. Detect everything, then present results.

### 1.1 Language

Check for marker files at the project root:

| Marker File | Language |
|---|---|
| `package.json` | Node.js / JavaScript |
| `tsconfig.json` | TypeScript (refines Node.js to TypeScript) |
| `pyproject.toml` OR `setup.py` OR `requirements.txt` | Python |
| `go.mod` | Go |
| `Cargo.toml` | Rust |
| `pom.xml` OR `build.gradle` OR `build.gradle.kts` | Java |
| `Gemfile` | Ruby |
| `Makefile` (alone, no other markers) | Unknown (ask user) |

If `tsconfig.json` exists alongside `package.json`, the language is "TypeScript".

If multiple languages are detected, note all of them but use the primary one (most infrastructure) for command generation.

**If no language detected**: Use AskUserQuestion to ask the user what language/stack they are using before proceeding.

### 1.2 Framework

**Node.js/TypeScript** — Read `package.json` and check `dependencies` + `devDependencies`:

| Dependency | Framework |
|---|---|
| `next` | Next.js |
| `nuxt` OR `nuxt3` | Nuxt |
| `@angular/core` | Angular |
| `svelte` OR `@sveltejs/kit` | SvelteKit |
| `react` (without next/nuxt) | React |
| `vue` (without nuxt) | Vue |
| `express` | Express |
| `fastify` | Fastify |
| `hono` | Hono |
| `@nestjs/core` | NestJS |

**Python** — Check `pyproject.toml` or `requirements.txt` for: `fastapi`, `django`, `flask`.

**Go** — Read `go.mod` for: `github.com/gin-gonic/gin` (Gin), `github.com/labstack/echo` (Echo), `github.com/gofiber/fiber` (Fiber).

If no framework detected, set to `null`.

### 1.3 Package Manager (Node.js only)

| Lock File | Package Manager |
|---|---|
| `pnpm-lock.yaml` | pnpm |
| `yarn.lock` | yarn |
| `bun.lockb` | bun |
| `package-lock.json` | npm |

Default to `npm` if no lock file found. For non-Node.js, set to `null`.

### 1.4 Test Runner

**Node.js/TypeScript** (first match wins):
1. Glob for `vitest.config.*` or `vitest` in devDependencies -> `vitest`
2. Glob for `jest.config.*` or `jest` in devDependencies -> `jest`
3. `mocha` in devDependencies -> `mocha`

**Python**: Check for `[tool.pytest]` in `pyproject.toml` or `pytest` in dependencies -> `pytest` (default for Python).

**Go**: `go test` (built-in). **Rust**: `cargo test` (built-in). **Java/Maven**: `mvn test`. **Java/Gradle**: `gradle test`.

### 1.5 Linter

| Marker | Linter |
|---|---|
| `.eslintrc*` OR `eslint.config.*` OR `eslint` in devDependencies | eslint |
| `biome.json` OR `@biomejs/biome` in devDependencies | biome |
| `[tool.ruff]` in `pyproject.toml` OR `ruff.toml` | ruff |
| `.golangci.yml` OR `.golangci.yaml` | golangci-lint |
| `.clippy.toml` or clippy in Cargo.toml | clippy |

### 1.6 Formatter

| Marker | Formatter |
|---|---|
| `.prettierrc*` OR `prettier` in devDependencies | prettier |
| `biome.json` (also formats) | biome |
| `black` in Python deps | black |
| `[tool.ruff.format]` in `pyproject.toml` | ruff format |
| `rustfmt.toml` OR `.rustfmt.toml` | rustfmt |

If biome detected as both linter and formatter, report once as "Biome (lint + format)".

### 1.7 Type Checker

| Marker | Type Checker |
|---|---|
| `tsconfig.json` | tsc |
| `mypy` in Python deps OR `[tool.mypy]` in `pyproject.toml` | mypy |
| `pyright` in Python deps OR `pyrightconfig.json` | pyright |

Go (`go vet`) and Rust (`cargo check`) have built-in type checking — note but do not list separately.

### 1.8 CI Detection

| Marker | CI System |
|---|---|
| `.github/workflows/*.yml` | GitHub Actions |
| `.gitlab-ci.yml` | GitLab CI |
| `Jenkinsfile` | Jenkins |
| `.circleci/config.yml` | CircleCI |

### 1.9 Git Hooks Detection

| Marker | Hook System |
|---|---|
| `.husky/` | Husky |
| `.pre-commit-config.yaml` | pre-commit |
| `.lefthook.yml` | Lefthook |

### 1.9.1 Helper CLIs

Begin the call with the `PLUGIN_ROOT` resolution block from Phase 3 Step 1, then: `MSH="$PLUGIN_ROOT/bin/metaswarm-host.sh"; "$MSH"` (JSON with `host` and `family`). Each adapter has one CLI binary: `codex` is the binary of adapter `codex`, `agy` of adapter `antigravity`, `claude` of adapter `claude`. For each, check `command -v codex`, `command -v agy` and `command -v claude` and, when one is found, call `"$MSH" family <adapter>` with the ADAPTER name (never `family agy`: `family` accepts adapter names only and exits 2 on a binary name). A helper is installed and of another family when its binary is found and its family differs from the host's. A failed check drops only that helper (say which and why); the others are still checked. If the host call itself fails, record `none` and say so. Phase 2 question 2 and section 5.1 use this result.

### 1.10 Present Results

After all detection, present findings:

```
I detected the following about your project:

  Language:        {language}
  Framework:       {framework or "None detected"}
  Package manager: {package_manager or "N/A"}
  Test runner:     {test_runner or "None detected"}
  Linter:          {linter or "None detected"}
  Formatter:       {formatter or "None detected"}
  Type checker:    {type_checker or "None detected"}
  CI:              {ci or "None detected"}
  Git hooks:       {git_hooks or "None detected"}
  Helpers:         {other-family CLIs installed, or "none"}
```

---

## Phase 2: Interactive Questions

Use AskUserQuestion to ask ONLY questions relevant based on detection. 3-5 questions maximum. Each question that is a choice (coverage threshold, external tools, visual review, CI rules) is a decision request: lettered options (A, B, C) under numbered questions (reply `1 A 2 C`), each with its pros and cons, the recommended option marked, and why it is recommended (see Decision requests in the metaswarm plugin's `guides/delivery-scope.md`); a line each is enough, and the option labelled "(Recommended)" is that recommendation. Questions that only collect a fact (the language or stack when detection finds none) are exempt.

**Always ask:**

1. **Coverage threshold** — "What test coverage threshold do you want to enforce?" Options: "100% (Recommended)" / "80%" / "60%" / "Custom"

**Ask only if relevant:**

2. **External AI tools** — Ask whenever a helper CLI (`codex`, `agy` or `claude`) of another family than the host is installed, regardless of project size. If none is installed, do not ask; the summary says 1 harness. "Set up external AI tools (Codex/Antigravity/Claude) for cross-model review and cost savings on implementation?" Options: "Yes" / "No"

3. **Visual review** — Ask only if a web framework was detected (Next.js, Nuxt, React, Vue, Angular, SvelteKit, Django, Flask): "Enable visual screenshot review for UI changes?" Options: "Yes" / "No"

4. **CI pipeline** — Ask only if NO CI detected. For a stack that 5.4 renders (Node with npm, pip-based Python, Go, Rust): "Create a GitHub Actions CI pipeline?" Options: "Yes (Recommended)" / "No". For any other stack (pnpm, yarn, bun, Poetry, uv, Pipenv, Java, Ruby…), metaswarm can't write the whole workflow, so ask instead: "Add metaswarm's coverage job to a GitHub Actions workflow? I'll show you `ci-coverage-job.yml` and what to change for your toolchain." Options: "Yes" / "No"

5. **Git hooks** — Ask only if NO hooks detected: "Set up git hooks for pre-push quality checks?" Options: "Yes (Recommended)" / "No"

---

## Phase 3: Write Required Files

### Step 1: Run the mandatory files script

This is the FIRST thing to do after Phase 2. Determine the coverage command, then run:

```bash
# --- resolve PLUGIN_ROOT: first match wins, in this order ---
# agy's own install: the fixed Antigravity plugin directory, else the path agy reports for the plugin named metaswarm
agy_plugin_root() {
  if [ -d "$HOME/.gemini/config/plugins/metaswarm" ]; then printf '%s' "$HOME/.gemini/config/plugins/metaswarm"; return 0; fi
  command -v agy >/dev/null 2>&1 && command -v jq >/dev/null 2>&1 || return 0
  agy_root="$(agy plugin list --json 2>/dev/null | jq -r '[.. | objects | select(.name? == "metaswarm") | .path? | strings][0] // empty' 2>/dev/null)"
  if [ -n "$agy_root" ] && [ -d "$agy_root" ]; then printf '%s' "$agy_root"; fi
}
# 0: inside Antigravity, agy's own install first: agy inherits PATH and variables that name other hosts' copies
if [ -n "${ANTIGRAVITY_AGENT:-}" ]; then
  agy_found="$(agy_plugin_root)"
  if [ -n "$agy_found" ]; then PLUGIN_ROOT="$agy_found"; fi
fi
# 1-3: the environment (the plugin root variable, then Claude Code's, then the Gemini extension path)
PLUGIN_ROOT="${PLUGIN_ROOT:-${CLAUDE_PLUGIN_ROOT:-${extensionPath:-}}}"
# 3: the Codex plugin cache
if [ -z "$PLUGIN_ROOT" ]; then
  setup_script="$(find "${CODEX_HOME:-$HOME/.codex}/plugins/cache" -path '*/metaswarm/*/lib/setup-mandatory-files.sh' -print -quit 2>/dev/null)"
  if [ -n "$setup_script" ]; then
    PLUGIN_ROOT="$(cd "$(dirname "$setup_script")/.." && pwd)"
  fi
fi
# 4: the plugin bin/ on PATH (Claude Code puts it there)
if [ -z "$PLUGIN_ROOT" ] && command -v metaswarm-agents.sh >/dev/null 2>&1; then
  PLUGIN_ROOT="$(dirname "$(dirname "$(command -v metaswarm-agents.sh)")")"
fi
# 5-6: agy's own install (inside Antigravity it was already tried first)
if [ -z "$PLUGIN_ROOT" ]; then PLUGIN_ROOT="$(agy_plugin_root)"; fi
# --- end resolve PLUGIN_ROOT ---
if [ -z "$PLUGIN_ROOT" ] && [ -f "$(pwd)/lib/setup-mandatory-files.sh" ]; then
  PLUGIN_ROOT="$(pwd)"
fi
bash "${PLUGIN_ROOT}/lib/setup-mandatory-files.sh" "$(pwd)" <threshold> "<coverage-command>" --platform <platform> --reconfigure
```

Example for Codex with Python/pytest at 100%:

```bash
bash "${PLUGIN_ROOT}/lib/setup-mandatory-files.sh" "$(pwd)" 100 "pytest --cov --cov-fail-under=100" --platform codex --reconfigure
```

Check the JSON output. If `"status": "ok"`, the 3 mandatory files are done. Report to the user what was created, and show them every entry in `warnings`.

If the script fails or is not found, write the files manually (see CRITICAL-REQUIREMENTS above for what they are).

### Step 2: Customize instruction-file TODO sections

If the instruction file was newly written (not appended), use Edit to replace the TODO placeholders:
- Replace `npm test` / `npm run test:coverage` with the detected test/coverage commands
- Replace `TypeScript strict mode` / `ESLint + Prettier` with the detected language tools
- Remove the `<!-- TODO: ... -->` comment lines

If the instruction file was appended to (existing file), this step is not needed.

---

### Step 3: Additional files

#### Knowledge Base

Read each file from `./knowledge/`:
- `patterns.jsonl`, `gotchas.jsonl`, `decisions.jsonl`, `api-behaviors.jsonl`, `codebase-facts.jsonl`, `anti-patterns.jsonl`, `facts.jsonl`

Write them to `.beads/knowledge/` in the project. Skip any that already exist.

#### Shell Utilities

Read each file from `./bin/`:
- `estimate-cost.sh`, `external-tools-verify.sh`, `pr-comments-check.sh`, `pr-comments-filter.sh`

Write them to `bin/` in the project. Make executable with `chmod +x`. Skip any that already exist.

Do NOT copy `metaswarm-agents.sh` or `metaswarm-usage` into the project. Skills always run them from the plugin: outside Antigravity the plugin `bin/` is on PATH (Claude Code), so resolve with `command -v metaswarm-agents.sh`, falling back to `${CLAUDE_PLUGIN_ROOT:-$PLUGIN_ROOT}/bin/metaswarm-agents.sh`. Inside Antigravity (`ANTIGRAVITY_AGENT` is set) use the plugin directory instead (`$PLUGIN_ROOT/bin/metaswarm-agents.sh`, else `~/.gemini/config/plugins/metaswarm/bin/`), because PATH there can name another host's older copy. The snippets below do this.

#### Models Config and Phase Agents

1. Note whether `.claude/agents/` already exists (it matters for Phase 6).
2. If `.metaswarm/models.yaml` is absent, copy `./templates/models.yaml` to `.metaswarm/models.yaml` (create `.metaswarm/` if needed).
3. Check the Codex pins. Right after copying the template (before `generate`), run `refresh-codex` to set the tiered roles' `codex:` values from Codex's own model list, and show its tier lines to the user. If `.metaswarm/models.yaml` already existed, run `stale-codex` instead: on exit 1 show its lines and point the user to `/update`, which offers the refresh. `/setup` never refreshes an existing `models.yaml`. `refresh-codex --if-template` refreshes only when `models.yaml` is the unmodified template and otherwise prints a notice. On exit 1 from `refresh-codex`, nothing was written (`could not write <path>: <reason>`, or the template could not be found): show the message to the user. On exit 2 from `refresh-codex` or `stale-codex`, `models.yaml` has a syntax error or cannot be read (`models.yaml:<line>: <reason>` or `cannot read .metaswarm/models.yaml`); show it and ask the user to fix it.

If you copied the template in step 2:

```bash
MA="${ANTIGRAVITY_AGENT:+${PLUGIN_ROOT:-$HOME/.gemini/config/plugins/metaswarm}/bin/metaswarm-agents.sh}"; MA="${MA:-$(command -v metaswarm-agents.sh || echo "${CLAUDE_PLUGIN_ROOT:-$PLUGIN_ROOT}/bin/metaswarm-agents.sh")}" # command -v metaswarm-agents.sh
"$MA" refresh-codex --if-template   # exit 1 -> nothing was written; show its message
```

If `.metaswarm/models.yaml` already existed:

```bash
MA="${ANTIGRAVITY_AGENT:+${PLUGIN_ROOT:-$HOME/.gemini/config/plugins/metaswarm}/bin/metaswarm-agents.sh}"; MA="${MA:-$(command -v metaswarm-agents.sh || echo "${CLAUDE_PLUGIN_ROOT:-$PLUGIN_ROOT}/bin/metaswarm-agents.sh")}" # command -v metaswarm-agents.sh
"$MA" stale-codex   # exit 1 -> show its lines and point to /update
```

   Then check the Antigravity pins the same way (they are used by the `antigravity` adapter; skip this when `agy` is not installed). If you copied the template in step 2:

```bash
MA="${ANTIGRAVITY_AGENT:+${PLUGIN_ROOT:-$HOME/.gemini/config/plugins/metaswarm}/bin/metaswarm-agents.sh}"; MA="${MA:-$(command -v metaswarm-agents.sh || echo "${CLAUDE_PLUGIN_ROOT:-$PLUGIN_ROOT}/bin/metaswarm-agents.sh")}" # command -v metaswarm-agents.sh
"$MA" refresh-antigravity --if-template   # exit 1 -> nothing was written; show its message
```

   If `.metaswarm/models.yaml` already existed:

```bash
MA="${ANTIGRAVITY_AGENT:+${PLUGIN_ROOT:-$HOME/.gemini/config/plugins/metaswarm}/bin/metaswarm-agents.sh}"; MA="${MA:-$(command -v metaswarm-agents.sh || echo "${CLAUDE_PLUGIN_ROOT:-$PLUGIN_ROOT}/bin/metaswarm-agents.sh")}" # command -v metaswarm-agents.sh
"$MA" stale-antigravity   # exit 1 -> show its lines and point to /update
```

   Exit 2 from either means `models.yaml` cannot be read or has a syntax error: show the message and ask the user to fix it.

4. Generate the project-scoped phase agents from it:

```bash
MA="${ANTIGRAVITY_AGENT:+${PLUGIN_ROOT:-$HOME/.gemini/config/plugins/metaswarm}/bin/metaswarm-agents.sh}"; MA="${MA:-$(command -v metaswarm-agents.sh || echo "${CLAUDE_PLUGIN_ROOT:-$PLUGIN_ROOT}/bin/metaswarm-agents.sh")}" # command -v metaswarm-agents.sh
"$MA" generate
```

This writes `.claude/agents/metaswarm-<role>.md`. Exit 1 means a file was hand-edited or is user-authored; report it to the user and do not pass `--force` unless they ask. Exit 2 means `models.yaml` has a syntax error (`models.yaml:<line>: <reason>`); show it and ask the user to fix it.

#### TypeScript Scripts

Read each file from `./scripts/`:
- `beads-fetch-pr-comments.ts`, `beads-fetch-conversation-history.ts`

Write them to `scripts/` in the project. Skip any that already exist.

**Note**: The former `beads-self-reflect.ts` script is no longer bundled. `/self-reflect` captures session learnings on its own and needs no extra script.

**Node.js dependency warning**: If Node.js was NOT detected as the project language, print:
> "Note: scripts/*.ts require Node.js (npx tsx) to run. Some advanced features (PR comment fetching, conversation history) will work once Node.js is available. Core metaswarm functionality does not require Node.js."

#### Conditional Files

| Condition | Source | Destination |
|---|---|---|
| User chose YES for CI | `./templates/ci.yml`, rendered (see 5.4); other stacks get the `ci-coverage-job.yml` note instead | `.github/workflows/ci.yml` |
| User chose YES for git hooks AND Husky detected or Node.js project | `./templates/pre-push` | `.husky/pre-push` (chmod +x) |
| User chose YES for external tools | `./templates/external-tools.yaml` | `.metaswarm/external-tools.yaml` |
| Always | `./templates/.env.example` | `.env.example` |
| Always | `./templates/SERVICE-INVENTORY.md` | `SERVICE-INVENTORY.md` |
| Always | `./templates/gitignore` | Merge into existing `.gitignore` (append missing entries, never duplicate) |

For `.gitignore`, read the existing file (if any), then append language-specific entries that are not already present. Always ensure `.env`, `.DS_Store`, and `*.log` are included.

---

## Phase 4: Profile Creation

Write `.metaswarm/project-profile.json` with all detection results and user choices:

```json
{
  "metaswarm_version": "1.0.0",
  "distribution": "plugin",
  "installed_at": "{current ISO 8601 timestamp}",
  "updated_at": "{current ISO 8601 timestamp}",
  "detection": {
    "language": "{detected language}",
    "framework": "{detected framework or null}",
    "test_runner": "{detected test runner}",
    "linter": "{detected linter or null}",
    "formatter": "{detected formatter or null}",
    "package_manager": "{detected package manager or null}",
    "type_checker": "{detected type checker or null}",
    "ci": "{detected CI system or null}",
    "git_hooks": "{detected hook system or null}"
  },
  "choices": {
    "coverage_threshold": 100,
    "external_tools": false,
    "visual_review": false,
    "ci_pipeline": false,
    "git_hooks": false
  },
  "commands": {
    "test": "{resolved test command}",
    "coverage": "{resolved coverage command}",
    "lint": "{resolved lint command or null}",
    "typecheck": "{resolved typecheck command or null}",
    "format_check": "{resolved format check command or null}"
  }
}
```

Fill all values from detection and user answers. Use `null` for anything not detected.

Command resolution reference:

| Test Runner | Pkg Mgr | Test Command | Coverage Command |
|---|---|---|---|
| vitest | pnpm | `pnpm vitest run` | `pnpm vitest run --coverage` |
| vitest | npm | `npx vitest run` | `npx vitest run --coverage` |
| vitest | yarn | `yarn vitest run` | `yarn vitest run --coverage` |
| jest | pnpm | `pnpm jest` | `pnpm jest --coverage` |
| jest | npm | `npx jest` | `npx jest --coverage` |
| jest | yarn | `yarn jest` | `yarn jest --coverage` |
| mocha | any | `npx mocha` | `npx nyc mocha` |
| pytest | -- | `pytest` | `pytest --cov --cov-fail-under={threshold}` |
| go test | -- | `go test ./...` | `go run .metaswarm/go-coverage-gate.go` |
| cargo test | -- | `cargo test` | `cargo tarpaulin --fail-under {threshold}` |
| mvn test | -- | `mvn test` | `mvn test jacoco:report` |
| gradle test | -- | `gradle test` | `gradle test jacocoTestReport` |

---

## Phase 5: Post-Setup Actions

### 5.1 External Tools (if enabled)

Each shell call starts fresh. Begin every call in this step with the `PLUGIN_ROOT` resolution block from Phase 3 Step 1, then:

```bash
MSH="$PLUGIN_ROOT/bin/metaswarm-host.sh"; AD="$PLUGIN_ROOT/skills/external-tools/adapters"
```

1. Reuse the Phase 1.9.1 detection, and confirm each CLI is installed via Bash (`command -v codex`, `command -v agy`, `command -v claude`), and verify each with `--version`. For one that is missing, tell the user how to install it. The Gemini CLI adapter (`gemini`) is deprecated: leave it as the template has it (`enabled: false`) unless the user names it.
2. Find the host and the families. `"$MSH"` prints one JSON line with `host` and `family`; `"$MSH" family <tool>` prints the tool's family. Never offer a same-family adapter: skip, without a question, every tool whose family equals the host's, because it would refuse every run. If either call exits non-zero or prints nothing, offer no adapter, leave every `enabled` value as it is, and report the error.
3. `codex` has no question: set `adapters.codex.enabled: true` when it is installed, its family differs from the host's and `bash "$AD/codex.sh" health` reports `status` `ready` (it runs `codex login status` first); otherwise `false`, and say why (missing, same family or not signed in).
4. For each of `antigravity` and `claude` that is installed, of a different family than the host, and logged in (`bash "$AD/<tool>.sh" health` reports `status` `ready`; any other status, an error or no output means it is not offered, and say why), show one decision request per adapter (format: Decision requests in the metaswarm plugin's `guides/delivery-scope.md`). Both ship `enabled: false`; nothing changes without an answer.

**Decision 1: Enable the `<tool>` adapter for this project?**
`.metaswarm/external-tools.yaml` is committed, so `enabled` applies to everyone on the repository. It uses each person's own `<tool>` login.

**Option A: Not now** (Recommended)
Leaves `adapters.<tool>.enabled: false`.
- Pros: nothing changes, and nothing runs on anyone's `<tool>` login.
- Cons: no cross-model review or coding with `<tool>`.
- Why recommended: enabling is a choice for the whole repository; turn it on when the team wants it.

**Option B: Enable for review only**
Sets `adapters.<tool>.enabled: true` and nothing else. Reviews through an adapter get no shell and no edit tools.
- Pros: cross-model review from another model family.
- Cons: reviews spend each person's `<tool>` plan.

**Option C: Enable for review and coding**
Sets `adapters.<tool>.enabled: true`, then shows the consent decision request below. Coding with `<tool>` on this machine starts only if that second request is answered with its Option B.
- Pros: cross-model review, and coding with `<tool>`.
- Cons: a coding run can run any shell command as you; the risk statement in the next request says what that means.

Reply with a letter. If there's no answer: nothing is enabled and nothing is granted.

After B, nothing more is asked here: the orchestrator's once-per-session consent ask (the `external-tools` skill, section Consent) still applies before any coding run. A dismissed prompt, no answer or an unclear answer counts as A.

5. Only after C, and after `enabled: true` is written, ask for consent. Consent for the `antigravity` and `claude` coding adapters is each person's own, per repository and per risk statement version: it is granted only after the user explicitly answers yes to the risk decision request (Option A is always "Not now"), and standing instructions such as "keep going" or "use your judgment" never count. On `consent_required`, skip the adapter, fall back to the next implementer and ask once per session. Run these from the project directory (consent is stored per repository, outside it, in the user's own config directory):
   1. Run `"$MSH" consent <tool> --statement --json`. It prints `{"tool","risk_version","statement"}`; `risk_version` is `<N>`. If it exits non-zero or prints nothing, do not ask and do not run `--accept`: tell the user consent could not be read. The adapter stays enabled for review only.
   2. Show the consent decision request below as its own message, with the `statement` in full. An answer given before the statement was shown never counts: the C above is not a yes to this request, and neither is any earlier or general instruction.
   3. Run `"$MSH" consent <tool> --accept --risk-version <N>` only after the user explicitly answers B (or "Allow") to this request. Then run `"$MSH" consent <tool> --check`: it must exit 0. If it does not, tell the user the acknowledgement was not recorded; do not retry `--accept` without a new answer.
   4. Any other reply (A, no answer, an unclear answer, a dismissed prompt, "keep going") means nothing is granted: do not run `--accept`. The adapter stays enabled for review only, and the orchestrator will come back to it next session.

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

   Tell the user that `"$MSH" consent <tool> --revoke` withdraws the acknowledgement, printing the command with its absolute path.

6. Update `.metaswarm/external-tools.yaml`: change only the `enabled` values decided above, and show the user what changed.

### 5.2 Visual Review (if enabled)

1. Run `npx playwright install chromium` via Bash
2. Report success or failure

### 5.3 Git Hooks (if enabled)

**Node.js/TypeScript**: Install Husky if not present, run `npx husky init`, write pre-push hook.
**Python**: Suggest `pip install pre-commit` and offer to create `.pre-commit-config.yaml`.
**Other**: Suggest appropriate hook tools for the ecosystem.

The Node pre-push hook runs `lint` and `typecheck` only when `package.json` defines them, and a failing one blocks the push.

### 5.4 CI (if enabled)

Run these with the `PLUGIN_ROOT` resolved in Phase 3 Step 1 (shell variables don't carry between calls, so repeat that resolution block or use the path it found).

1. Render the workflow for the detected stack. `--stack` is `node` (JavaScript/TypeScript installed with npm), `python` (pip with `requirements*.txt` or a `pyproject.toml` package), `go` or `rust`. A project on pnpm, yarn or bun, or a Python project managed by Poetry, uv or Pipenv, gets the same treatment as a stack with no toolchain (exit 2 below), because the template's install steps don't fit it:

   ```bash
   bash "${PLUGIN_ROOT}/lib/render-ci.sh" --stack <stack> --out .github/workflows/ci.yml
   ```

   It keeps that stack's toolchain steps, and points `push` at the repo's default branch (from `origin/HEAD`, else `gh repo view`). Pull requests into any branch are checked. Node's lint and typecheck steps skip a script that `package.json` doesn't define, and fail the build when one fails. If it prints a warning that it guessed `main` for the branch, tell the user and re-run with `--branch <name>` if their default branch differs. Exit 1 means it couldn't render, for example because the branch name has characters a workflow file can't hold. Show the user its message, and run it again with `--branch <name>` once they give a branch to use. Exit 2 means the stack has no toolchain in the template (Java, Ruby, and so on). Don't write `ci.yml` then. Show the user the `coverage-simple` job from `./templates/ci-coverage-job.yml` to add to their workflow. Its install step already handles pnpm, yarn and bun from the lockfile; for any other stack, tell them to replace that step with their toolchain's setup and install steps (the file's header has Poetry, uv, Pipenv and Java examples). A project that is both JavaScript and Python keeps the step and adds its Python steps after it.

2. Do this step and the next only if step 1 wrote `.github/workflows/ci.yml` (exit 0). With no `ci.yml`, the `CI checks` job never runs, so requiring it would block every PR. In that case, add a tip to the summary instead: once the user's own CI runs the coverage job, require that job's check (its `name:`, `Coverage Enforcement` in `ci-coverage-job.yml`).

   CI only stops a merge if its check is required. Use AskUserQuestion: "Make the `CI checks` job a required check on the default branch, so a PR can't merge while coverage fails? This needs admin rights on the GitHub repo. It adds a ruleset and leaves your existing branch protection as it is. The check also applies to direct pushes to that branch, so changes land through PRs." Options: "Yes (Recommended)" / "No, I'll do it later"

3. Only on Yes, run:

   ```bash
   bash "${PLUGIN_ROOT}/lib/require-ci-check.sh"
   ```

   It adds a ruleset named `metaswarm: required CI check` and does nothing if that ruleset already exists. Once it succeeds, the default branch takes no direct pushes, so tell the user to land the setup files through a PR: commit them on a branch and open one, which is also the first run of the new check. If it exits 1 (no `gh`, not logged in, or no admin rights), show the user the manual steps it printed. A private repo on GitHub Free can't use rulesets or branch protection at all; say so if GitHub's error mentions the plan. On No, put those steps in the summary tips: Settings → Rules → Rulesets, target the default branch, and require the status check `CI checks`.

### 5.5 Stale Codex skill links (Antigravity only)

An old clone-based Codex install left `~/.agents/skills/metaswarm-*` symlinks, which `agy` also loads, so the same skills appear twice and the linked copies are out of date. When the platform is `antigravity`, run this check:

```bash
# Reports stale links only; it deletes nothing.
codex_clone="${CODEX_HOME:-$HOME/.codex}/metaswarm"
for link in "$HOME"/.agents/skills/metaswarm-*; do
  [ -L "$link" ] || continue
  target="$(readlink "$link")"
  case "$target" in
    "$codex_clone"/*) printf 'Stale Codex skill link: %s -> %s\n  To remove it, run: rm %q\n' "$link" "$target" "$link" ;;
  esac
done
```

Show the user every line it prints. Setup deletes nothing: the user runs the printed `rm` commands if they want the links gone.

---

## Phase 6: Summary

Present a final summary:

```
Setup complete! Here's what was configured:

  Project:         {name}
  Language:        {language}
  Framework:       {framework or "None"}
  Test runner:     {test_runner} -> `{test command}`
  Coverage:        {threshold}% -> `{coverage command}`
  Linter:          {linter or "None"}
  Formatter:       {formatter or "None"}
  CI:              {ci or "None"}
  Git hooks:       {hooks or "None"}
  External tools:  {Enabled/Disabled}
  Visual review:   {Enabled/Disabled}
  Harnesses:       You're running with {N} harness(es): orchestrator {host}; helpers: {name (review|review and coding), ...|none}.

Mandatory files:
  ✔ {instruction file} — {written new / appended metaswarm section / already had it}
  ✔ .coverage-thresholds.json — {threshold}% coverage, enforcement: `{command}`
  ✔ .claude/commands/   — Claude only: shims for start-task, prime, review-design, self-reflect, pr-shepherd, brainstorm

Other files written:
  {list every other file written or modified with its path}

You're all set! Run the platform's start command to begin working.
```

**Restart note**: if `.claude/agents/` did not exist before Phase 3 and `generate` created it, tell the user to restart the session (Claude Code only watches agent directories that existed at session start). Until then the plugin's default phase models apply.

**Command naming**: When recommending metaswarm skills to the user, use `$name` forms (`$start`, `$setup`, `$status`, `$pr-shepherd`) unless the active platform has already created and selected its own command shims.

**Harnesses label rule**: begin the call with the `PLUGIN_ROOT` resolution block and the `MSH=` line from 5.1, then run `"$MSH" reviewers` (JSON with `host`, `review`, `implement`, `excluded`, `warnings`; "host" in a list means the orchestrator itself, not a helper). Helpers are the adapters in `.review` other than "host"; each is "review and coding" when it is also in `.implement`, else "review". N = 1 + the number of helpers ("harness" when 1, "harnesses" otherwise). The orchestrator is the display name for `host`: Claude Code (claude), Codex (codex), Antigravity (antigravity). If the call fails, print N = 1 with the orchestrator from 1.9.1 and no helpers, and say the routing check failed.

Offer 1-2 relevant tips based on configuration:
- If external tools enabled: "Use `$external-tools` to check tool status."
- If no CI set up: "Consider adding CI later: re-run `/setup`, or render the template yourself with `lib/render-ci.sh --stack <stack>` from the metaswarm plugin."
- If CI was written but its check isn't required: "Require the `CI checks` status check on your default branch (Settings → Rules → Rulesets) so a failing PR can't merge."
- If visual review enabled: "The visual review skill will screenshot your app during development."

---

## Missing Setup Auto-Detection

If `$start` is invoked and `.metaswarm/project-profile.json` does not exist, the start skill should auto-route here. This skill will run the full setup flow, then hand back to `$start` to continue with the user's original request.

---

## Error Handling

- If any Bash command fails, report the error and offer to skip that step or retry.
- If a file cannot be read, note it and continue with other detection.
- If AskUserQuestion is dismissed, use defaults: 100% coverage, no external tools, no visual review. A dismissed adapter or consent request is always Option A (Not now): nothing is enabled and nothing is granted.
- Never leave the project half-configured. The pre-flight check allows re-running setup to completion.
- All template paths are hardcoded in this skill. Never construct file paths from user-provided input.

---

## Final Verification (run this before declaring setup complete)

Before saying "setup complete", run this Bash command to verify the 3 mandatory files:

```bash
platform="${ANTIGRAVITY_AGENT:+antigravity}"   # first: agy shares AGENTS.md with Codex, and other hosts' variables leak into it
[ -z "$platform" ] && [ "${PI_CODING_AGENT:-}" = true ] && platform=pi
platform="${platform:-${METASWARM_PLATFORM:-${CLAUDE_PLUGIN_ROOT:+claude}}}"
platform="${platform:-${extensionPath:+gemini}}"
platform="${platform:-${CODEX_HOME:+codex}}"
platform="${platform:-${PLUGIN_ROOT:+codex}}"
platform="${platform:-claude}"
case "$platform" in
  claude) instruction_file="CLAUDE.md" ;;
  gemini) instruction_file="GEMINI.md" ;;
  codex) instruction_file="AGENTS.md" ;;
  antigravity | pi) instruction_file="AGENTS.md" ;;
  *) echo "UNKNOWN PLATFORM: $platform"; exit 1 ;;
esac
echo "$instruction_file:"; grep -c "metaswarm" "$instruction_file" 2>/dev/null || echo "MISSING"
if [ "$platform" = "antigravity" ]; then
  echo "antigravity section:"; grep -c "metaswarm on Antigravity" "$instruction_file" 2>/dev/null || echo "MISSING"
fi
if [ "$platform" = "pi" ]; then
  echo "pi section:"; grep -c "metaswarm on pi" "$instruction_file" 2>/dev/null || echo "MISSING"
fi
echo "coverage:"; ls .coverage-thresholds.json 2>/dev/null || echo "MISSING"
if [ "$platform" = "claude" ]; then
  echo "shims:"; ls .claude/commands/start-task.md .claude/commands/prime.md .claude/commands/brainstorm.md 2>/dev/null || echo "MISSING"
fi
```

If any output says "MISSING", go back and run the setup-mandatory-files.sh script or create the files manually. Do NOT declare success with missing files.

When reporting available commands to the user, use `$name` skill invocation unless the active platform has its own confirmed command shims. Do NOT recommend commands that do not exist on that platform.
