# Installation

metaswarm works with Claude Code, Antigravity (`agy`), Gemini CLI, and Codex CLI. Install for one platform or all of them.

## Claude Code (Plugin Marketplace)

```bash
claude plugin marketplace add dsifry/metaswarm-marketplace
claude plugin install metaswarm
```

Then in Claude Code:

```text
/setup
```

## Antigravity (Plugin)

```bash
agy plugin install https://github.com/dsifry/metaswarm
```

Then in `agy`, run `/setup` in your project. Upgrade by running the same install command again. See [docs/README.antigravity.md](docs/README.antigravity.md).

## Gemini CLI (Extension)

```bash
gemini extensions install https://github.com/dsifry/metaswarm.git
```

Then in Gemini CLI:

```text
/metaswarm:setup
```

## Codex CLI (Plugin Marketplace)

```bash
codex plugin marketplace add dsifry/metaswarm-marketplace
codex
# Then open /plugins, select the metaswarm marketplace, and install metaswarm.
```

Then in Codex CLI:

```text
$setup
```

Legacy fallback: if plugin marketplaces are unavailable in your Codex build, use `.codex/install.sh` to clone metaswarm and symlink the skills manually.

## Cross-Platform Installer

Detect all installed CLIs and install metaswarm for each:

```bash
npx metaswarm init
```

Or target a specific platform:

```bash
npx metaswarm init --claude
npx metaswarm init --codex
npx metaswarm init --gemini
npx metaswarm init --antigravity
```

After installing, set up your project:

```bash
npx metaswarm setup
```

## Platform Comparison

| Feature | Claude Code | Gemini CLI | Codex CLI |
|---|---|---|---|
| Install method | Plugin marketplace | `gemini extensions install` | Plugin marketplace |
| Commands | `/start-task` | `/metaswarm:start-task` | `$start` |
| Instruction file | `CLAUDE.md` | `GEMINI.md` | `AGENTS.md` |
| Parallel agents | Full (`Task()`) | Experimental | Sequential only |
| Setup command | `/setup` | `/metaswarm:setup` | `$setup` |

## Prerequisites

1. **One of**: Claude Code, Antigravity (`agy`), Gemini CLI, or Codex CLI
2. **BEADS CLI** (`bd`) — Git-native issue tracking (recommended)
   Minimum versions: bd ≥ 1.0.4 (tested with 1.3.4); the beads plugin version matching your bd; Dolt ≥ 2.4.0 only for server mode (`bd init --server`).
   ```bash
   curl -sSL https://raw.githubusercontent.com/steveyegge/beads/main/scripts/install.sh | bash
   ```
3. **GitHub CLI** (`gh`) — For PR automation (recommended)
   ```bash
   brew install gh   # macOS
   gh auth login
   ```
4. **Superpowers Plugin** (optional, Claude Code and Codex; superpowers ≥ 6.4.1, tested with 7.0.2) — See [External Dependencies](#external-dependencies)
5. **GTG CLI** (`gtg`) — For the fastest PR readiness checks in `pr-shepherd`

## External Dependencies

metaswarm's skills reference external skills from the [superpowers](https://github.com/obra/superpowers) plugin. Superpowers is available for Claude Code and as a Codex plugin.

Requires superpowers **6.4.1 or later** (tested with **7.0.2**). For how metaswarm's gates map onto each superpowers version, see [guides/workflow-enforcement.md](guides/workflow-enforcement.md).

| Skill | Used By | Purpose |
|---|---|---|
| `superpowers:brainstorming` | Brainstorming Extension, Design Review Gate, `/brainstorm`, `/start-task`, `/review-design` | Collaborative design ideation before implementation |
| `superpowers:writing-plans` | Plan Review Gate (intercepts before it presents the plan), Design Review Gate | Detailed implementation plan generation |
| `superpowers:executing-plans` | Execution Method Choice (option C, Native inline execution), Before Finishing a Development Branch | Inline execution of a plan in the current session, then one fresh whole-branch review |
| `superpowers:subagent-driven-development` | Execution Method Choice (option B), Before Finishing a Development Branch | Per-task subagent execution with review between tasks |
| `superpowers:finishing-a-development-branch` | Before Finishing a Development Branch (workflow enforcement) | Merge/PR decision once implementation is complete |
| `superpowers:test-driven-development` | PR Shepherd, After Standalone TDD and Coverage Source of Truth (workflow enforcement) | RED-GREEN-REFACTOR implementation cycle |
| `superpowers:systematic-debugging` | PR Shepherd | Four-phase bug investigation framework |
| `superpowers:using-git-worktrees` | Design Review Gate | Isolated workspace creation for parallel dev |
| `superpowers:verification-before-completion` | Coverage Source of Truth (workflow enforcement) | Evidence-before-claims check, including the coverage thresholds |

**Install superpowers** (follow their README and marketplace docs for current instructions):
```bash
# See: https://github.com/obra/superpowers
# Claude Code (superpowers is in the official marketplace):
claude plugin install superpowers@claude-plugins-official

# Codex: install from the claude-plugins-official marketplace in /plugins
```

**Without superpowers**: metaswarm still works — the core orchestration (agents, BEADS, review gates, rubrics) is self-contained. The superpowers references are in skill trigger chains and can be removed or replaced with your own equivalents.

**BEADS and GTG**: metaswarm does not auto-install runtime CLIs. Install `bd` for BEADS issue tracking, and install `gtg` for consolidated PR readiness checks. The standalone Beads plugin is optional; when present, it runs `bd prime` (bd workflow context) itself and metaswarm's session hook skips its own `bd prime` call. Knowledge priming is metaswarm's own `/prime` command, which reads `.beads/knowledge/` directly.

## Optional: External AI Tools

metaswarm can delegate implementation and review tasks to **Codex CLI** (OpenAI), **Antigravity** (`agy`, Google) and **Claude Code** (`claude -p`) for cost savings and cross-model adversarial review. This is entirely optional — metaswarm works fine without any external tools. For how to run with 1, 2 or 3 harnesses from any orchestrator, see [docs/harnesses.md](docs/harnesses.md).

**Quick setup:**

```bash
npm i -g @openai/codex
# Antigravity: install agy from Google; Claude Code: install claude
```

`antigravity` and `claude` ship disabled. Enable one per project in `.metaswarm/external-tools.yaml` (`adapters.antigravity.enabled: true`). Reviews need only that flag; implement runs also need your own consent, because they can run any shell command as you. Read [docs/README.antigravity.md](docs/README.antigravity.md) first. The Gemini CLI adapter (`@google/gemini-cli`) is deprecated for consumer plans.

After installing, see [`templates/external-tools-setup.md`](templates/external-tools-setup.md) for the full configuration guide (authentication, model selection, budget controls, and routing options).

To verify your setup, run the health check command in Claude Code:

```text
/external-tools-health
```

This checks that each tool is installed, authenticated, and responsive.

## Upgrading to v0.9.0

v0.9.0 moved metaswarm from npm distribution to the Claude Code plugin marketplace. If you're on an older version, follow the instructions for your situation:

### From v0.7.x or v0.8.x (npm-installed)

This is the most common upgrade path. Your project has metaswarm files in `.claude/plugins/metaswarm/` that were copied there by `npx metaswarm init`.

1. **Install the plugin:**
   ```bash
   claude plugin marketplace add dsifry/metaswarm-marketplace
   claude plugin install metaswarm
   ```

2. **Run the migration** in Claude Code:
   ```text
   /migrate
   ```
   This detects old `.claude/plugins/metaswarm/` files, verifies content matches the plugin versions, and removes the redundant copies. Your project-specific files (CLAUDE.md, `.coverage-thresholds.json`, `.beads/`, `bin/`, `scripts/`) are never touched. All removals are staged with `git rm` — nothing is permanently deleted until you commit.

3. **Verify the migration:**
   ```text
   /metaswarm:status
   ```

4. **Review and commit** the cleanup when you're satisfied.

**Command name changes:** The old `/metaswarm-setup` and `/metaswarm-update-version` commands have been renamed to `/setup` and `/update`. Legacy aliases are preserved, so old names still work, but new projects should use the short names.

### From v0.6.x or earlier (npm-installed, no guided setup)

These versions used `npx metaswarm init --full` without the guided setup skill. Follow the same steps as v0.7.x/v0.8.x above, then re-run `/setup` to take advantage of the interactive configuration:

```text
/setup
```

This re-detects your project and applies any configuration improvements from newer versions. It won't overwrite your existing customizations — it prompts before making changes.

### Already on v0.9.0 (plugin-installed)

Just update in Claude Code:

```text
/update
```

This checks for new versions, shows what changed, and updates all component files while preserving your customizations.

### Automatic legacy detection

If you skip the manual migration, the session-start hook will detect the old npm installation when you open Claude Code and prompt you to run `/migrate`. You can also run `/metaswarm:status` at any time to check for legacy files.

## Check Installation Status

```text
/metaswarm:status
```

This runs platform-aware diagnostic checks: plugin version, project setup, platform install state, command shims where applicable, legacy install detection, BEADS plugin, bd CLI, gtg CLI, external tools, coverage thresholds, and Node.js.

## npm Package (Cross-Platform Installer)

The npm package (`npx metaswarm`) is now the cross-platform installer. It detects your installed CLIs and installs metaswarm for each.

```bash
npx metaswarm init          # Auto-detect and install for all CLIs
npx metaswarm setup         # Set up project (writes instruction files)
npx metaswarm detect        # Show which CLIs are available
```

## Customizing for Your Project

After installation, the `/setup` command handles most customization automatically. For manual customization:

### Agent Commands (in `agents/coder.md`)

| Placeholder | Example: TypeScript | Example: Python | Example: Rust |
|---|---|---|---|
| Test runner | `pnpm test` | `pytest` | `cargo test` |
| Linter | `pnpm lint` | `ruff check .` | `cargo clippy` |
| Formatter | `pnpm prettier --check .` | `ruff format --check .` | `cargo fmt --check` |
| Type checker | `pnpm typecheck` | `mypy .` | (built into `cargo check`) |
| Build | `pnpm build` | `python -m build` | `cargo build` |

### Coverage Thresholds (in `.coverage-thresholds.json`)

```json
{
  "thresholds": {
    "lines": 100,
    "branches": 100,
    "functions": 100,
    "statements": 100
  },
  "enforcement": {
    "command": "pnpm test:coverage",
    "blockPRCreation": true,
    "blockTaskCompletion": true
  }
}
```

Set `enforcement.command` to your project's coverage command (e.g., `pytest --cov --cov-fail-under=100`, `cargo tarpaulin --fail-under 100`, or for Go `go run .metaswarm/go-coverage-gate.go`, since `go test -cover` never fails). When this file exists, agents must pass all thresholds before pushing or creating PRs.

## Verify Installation

```bash
# Check BEADS is working
bd status

# Check bd workflow context
bd prime

# In Claude Code, verify commands are available (run /prime to check the knowledge base)
# Type / and you should see start-task, review-design, etc.
```

## Next Steps

- [GETTING_STARTED.md](GETTING_STARTED.md) — Run your first orchestrated workflow
- [USAGE.md](USAGE.md) — Full usage reference
