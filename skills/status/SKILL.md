---
name: status
description: Diagnostic status report — shows metaswarm installation state, project setup, and potential issues
---

# Status Skill

Generate a diagnostic report of the metaswarm installation, project configuration, and potential issues across Claude Code, Codex, Gemini and Antigravity. Useful for troubleshooting and verifying setup or migration.

---

## Checks

Run each check below and present results in a single formatted report. Detect the active platform first:

- Antigravity: `ANTIGRAVITY_AGENT` is set. Check this first, before the others: `agy` shares `AGENTS.md` with Codex, and Claude or Codex variables can leak into a nested `agy` session
- Codex: `PLUGIN_ROOT` or `CODEX_HOME` is present, `.codex-plugin/plugin.json` is the active manifest, or the user invoked `$status`
- Claude Code: `CLAUDE_PLUGIN_ROOT` is present, `.claude-plugin/plugin.json` is the active manifest, or the user invoked `$status`
- Gemini: `extensionPath` is present, `gemini-extension.json` is the active manifest, or the user invoked `$status`

Checks that run a plugin script need the plugin root. Resolve it with this block; each shell call starts fresh, so repeat it in every call that uses `$PLUGIN_ROOT`. If it is still empty afterwards, report `Plugin root: NOT FOUND` and mark the checks that need it as not run.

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
```

### 1. Plugin Version

- Codex: read `.codex-plugin/plugin.json` from the plugin root and report `version`
- Claude Code: read `.claude-plugin/plugin.json` from the plugin root and report `version`
- Gemini: read `gemini-extension.json` from the plugin root and report `version`
- Antigravity: read `.antigravity-plugin/plugin.json` from the plugin root and report `version`
- Fallback: read `package.json` at plugin root for `version`
- If neither found: `Plugin version: UNKNOWN`

### 2. Project Setup State

- Check if `.metaswarm/project-profile.json` exists in the working directory
- If present, report key fields: `distribution`, `metaswarm_version`, `language`, `framework`, `test_runner`
- If absent, report the platform-specific setup command:
  - Codex: `Project setup: NOT CONFIGURED -- run $setup`
  - Claude Code: `Project setup: NOT CONFIGURED -- run $setup`
  - Gemini: `Project setup: NOT CONFIGURED -- run $setup`
  - Antigravity: `Project setup: NOT CONFIGURED -- run /setup`

### 3. Platform Install State

**Codex**
- Check `.codex-plugin/plugin.json` exists in the plugin root
- Check `~/.codex/config.toml` for an enabled `metaswarm@...` plugin entry when accessible
- Scan `~/.codex/plugins/cache/` for `.codex-plugin/plugin.json` with `"name": "metaswarm"`
- If installed from a local marketplace, report cache version as `local`

**Claude Code**
- Check `.claude-plugin/plugin.json` exists in the plugin root
- Scan `~/.claude/plugins/cache/` for `.claude-plugin/plugin.json` with `"name": "metaswarm"`
- Report marketplace/plugin cache status when accessible

**Gemini**
- Check `gemini-extension.json` exists in the plugin root
- Report extension status when discoverable from the local Gemini config

**Antigravity**
- Check `.antigravity-plugin/plugin.json` exists in the plugin root
- Run `agy plugin list --json` and report the entry named `metaswarm`: its `path` and version, or `not installed as an agy plugin` when there is none
- Report `agy --version`

### 4. Claude Command Shims

When checking a Claude project, check these files in `.claude/commands/`:

| Shim | Expected |
|---|---|
| `start-task.md` | Routes to `/metaswarm:start-task` |
| `prime.md` | Routes to `/metaswarm:prime` |
| `review-design.md` | Routes to `/metaswarm:review-design` |
| `self-reflect.md` | Routes to `/metaswarm:self-reflect` |
| `pr-shepherd.md` | Routes to `/metaswarm:pr-shepherd` |
| `brainstorm.md` | Routes to `/metaswarm:brainstorm` |

For each: report Present/Missing. If the file exists but does not contain "metaswarm" routing, flag as `present (non-metaswarm content)`.

When checking a Codex project, report `not applicable (Codex uses $skill-name invocation)` instead of treating missing `.claude/commands/` files as errors. On Antigravity, report `not applicable (Antigravity uses the plugin's skills)`.

### 5. Legacy Embedded Plugin

- Check for `.claude/plugins/metaswarm/.claude-plugin/plugin.json`
- If found: `DETECTED -- run $migrate`
- If found alongside the marketplace plugin, flag prominently as a conflict

### 6. BEADS Plugin

- Scan `~/.claude/plugins/cache/` and `~/.codex/plugins/cache/` for a directory containing `.claude-plugin/plugin.json` or `.codex-plugin/plugin.json` with `"name": "beads"`
- If found: `installed (standalone)` -- the plugin runs `bd prime` (bd workflow context), so metaswarm's session hook skips its own `bd prime` call. Knowledge-base facts still come from `/prime`
- If not found: `not separately installed`

### 7. `bd` CLI

```bash
command -v bd && bd --version 2>/dev/null
```

- If found: report path and version
- If not found: `not installed -- BEADS task tracking requires bd. Core orchestration and /prime work without it.`

### 8. `gtg` CLI

```bash
command -v gtg && gtg --help >/dev/null 2>&1
```

- If found: report path
- If not found: `not installed -- pr-shepherd will fall back to manual gh checks.`

### 9. External Tools

- Read `.metaswarm/external-tools.yaml` -- if absent: `not configured (optional)`
- If present, run the resolver. It applies the family rule (an adapter of the host's own family is never used), the `enabled` flags, per-user consent and the tested version ranges:

```bash
"$PLUGIN_ROOT/bin/metaswarm-host.sh" reviewers
```

- It prints one JSON line. Report `host`, the `review` and `implement` lists in their order, every `warnings` entry, and every `excluded` entry with its `tool`, `reason` and `message` (the message says how to fix it)
- Exit 2 or no output: report `External tools: ERROR -- could not read the configuration` and list no adapter as usable
- Status only reports. It never enables an adapter and never grants consent: for an entry excluded with reason `consent`, show its `message` and nothing more. Consent comes only from the user's own explicit answer to the risk decision request in `/setup` or the `external-tools` skill

### 10. Coverage Thresholds

- Read `.coverage-thresholds.json` -- if absent: `not configured`
- If present, report threshold values (lines, branches, functions, statements) and enforcement command

### 11. Phase Agents (Claude Code)

```bash
# Outside Antigravity the plugin bin/ is on PATH (Claude Code); inside it, use the plugin directory
MA="${ANTIGRAVITY_AGENT:+${PLUGIN_ROOT:-$HOME/.gemini/config/plugins/metaswarm}/bin/metaswarm-agents.sh}"; MA="${MA:-$(command -v metaswarm-agents.sh || echo "${CLAUDE_PLUGIN_ROOT:-$PLUGIN_ROOT}/bin/metaswarm-agents.sh")}" # command -v metaswarm-agents.sh
"$MA" check
```

- Exit 0: `generated agents are up to date` (or `no models.yaml — using plugin defaults; run /setup to customize`)
- Exit 1: list each drifted file (`hand-edited`, `stale`, `orphan`, `missing`) and recommend `/update` (or `generate --force` for hand-edited files)
- Exit 2: report the `models.yaml:<line>: <reason>` error
- Then check the Codex pins (skip if there is no `models.yaml`): `MA="${ANTIGRAVITY_AGENT:+${PLUGIN_ROOT:-$HOME/.gemini/config/plugins/metaswarm}/bin/metaswarm-agents.sh}"; MA="${MA:-$(command -v metaswarm-agents.sh || echo "${CLAUDE_PLUGIN_ROOT:-$PLUGIN_ROOT}/bin/metaswarm-agents.sh")}"; "$MA" stale-codex`. Exit 0 with `Codex pins are current`: report `Codex pins are current`. Exit 0 with `Codex pins checked only for the retired default (<reason>)`: report that Codex's model list was unavailable, so the pins were not checked against it. On exit 1: report its lines (pins that are the retired template default, marked legacy, or missing from Codex's model list) and offer this decision request (format: Decision requests in `guides/delivery-scope.md`). Only the user's choice changes `models.yaml`; status itself never edits it. On exit 2 from `refresh-codex` or `stale-codex`, `models.yaml` has a syntax error or cannot be read: show its error (`models.yaml:<line>: <reason>` or `cannot read .metaswarm/models.yaml`) and tell the user to fix it.

**Decision 1: Update the Codex model pins in `.metaswarm/models.yaml`?**
Some `codex:` pins are the retired template default, are marked legacy, or are no longer in Codex's model list (lines above). Metaswarm never rewrites `models.yaml` without your choice.

**Option A: Refresh from Codex's model list** (Recommended)
Runs `MA="${ANTIGRAVITY_AGENT:+${PLUGIN_ROOT:-$HOME/.gemini/config/plugins/metaswarm}/bin/metaswarm-agents.sh}"; MA="${MA:-$(command -v metaswarm-agents.sh || echo "${CLAUDE_PLUGIN_ROOT:-$PLUGIN_ROOT}/bin/metaswarm-agents.sh")}"; "$MA" refresh-codex` (uses `command -v metaswarm-agents.sh`), which sets the tiered roles (7 strong, 2 everyday) to Codex's model list, or to the metaswarm template names when that list is unavailable. Exit 1 means nothing was written (`could not write <path>: <reason>`): show the message to the user.
- Pros: sets the tiered roles from Codex's model list, or from the metaswarm template names when that list is unavailable; values only. A stale pin on a role outside the tiers stays (option C removes those).
- Cons: replaces every tiered role's pin (7 strong, 2 everyday), including current ones you chose on purpose.
- Why recommended: the listed pins are stale, and Codex rejects or downgrades retired models.

**Option B: Keep the current pins**
Choose this to keep the current pins; `models.yaml` stays as it is.
- Pros: no change; keeps deliberate choices.
- Cons: Codex runs may fail or use a retired model.

**Option C: Delete the listed `codex:` lines**
Deletes the `codex:` line under each role that `stale-codex` listed, so `~/.codex/config.toml` chooses the model. Nothing needs re-running afterwards: generated agents carry only `claude:` models. `codebase-researcher` and its deprecated alias `researcher` fall back to each other's pin: if only one of the two is listed and the other has a `codex:` pin, that pin is used instead of your Codex default. Say so, and delete the other one too only if the user agrees.
- Pros: nothing is hardcoded; follows your Codex default.
- Cons: one model for every role, no per-tier choice.

Reply with a letter. If there's no answer: `models.yaml` is left unchanged.

- Also run `claude --version`; if it is older than 2.1.251, warn: `Claude Code is older than 2.1.251 -- CLAUDE_CODE_SUBAGENT_MODEL can override agent models; upgrade`. If `claude` is not found, skip the version check.

### 12. Node.js

```bash
node --version 2>/dev/null
```

- If found: report version
- If not found: `not installed -- scripts/beads-*.ts require Node.js. Core orchestration works without it.`

### 13. Stale Codex Skill Links (Antigravity)

An old clone-based Codex install left `~/.agents/skills/metaswarm-*` symlinks, which `agy` also loads. On Antigravity, run:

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

- No output: `none`
- Otherwise list each line as an issue, with the printed `rm` command. Status deletes nothing

---

## Output Format

```markdown
## Metaswarm Status Report

| Component | Status |
|---|---|
| Active platform | Codex |
| Plugin version | 0.11.0 |
| Project setup | Configured (distribution: plugin) |
| Platform install | Codex plugin installed and enabled |
| Command shims | Not applicable (Codex uses $skill-name) |
| Legacy embedded plugin | Not detected |
| BEADS plugin | Not separately installed |
| bd CLI | Available (v1.3.4) |
| gtg CLI | Available |
| External tools | review: codex, host; implement: codex, host; excluded: antigravity (consent) |
| Coverage thresholds | 100% (all categories) |
| Phase agents | Up to date |
| Codex pins | Current |
| Node.js | Available (v22.4.0) |
| Stale Codex skill links | None |

### Issues Found
- None

### Recommendations
- None
```

When issues are found:

```markdown
### Issues Found
1. Legacy embedded plugin detected alongside marketplace plugin -- run `$migrate`
2. Codex plugin not installed from a marketplace -- install from `/plugins` after adding the marketplace

### Recommendations
1. Install `bd` CLI for BEADS task tracking
2. Install `gtg` for the fastest `$pr-shepherd` readiness checks
3. Configure external tools for cross-model review (`.metaswarm/external-tools.yaml`)
```

---

## Error Handling

This skill is diagnostic-only and never fails fatally. If any individual check errors, report the failure for that check (for example, `Plugin version: ERROR -- could not read plugin.json`) and continue with remaining checks.
