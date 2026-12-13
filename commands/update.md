---
description: Check for and apply metaswarm updates, then regenerate the project's phase agents
---

# Update

Check for and apply metaswarm updates.

## Usage

```text
/update
```

## Behavior

1. Read current plugin version from `.claude-plugin/plugin.json`
2. Check if the marketplace has a newer version available
3. If an update is available, guide the user through applying it:
   - For marketplace installs: the plugin auto-updates via the marketplace system
   - For npm installs: suggest migrating to the plugin (`/metaswarm:migrate`)
4. After update, regenerate the project's phase agents: `MA="${ANTIGRAVITY_AGENT:+${PLUGIN_ROOT:-$HOME/.gemini/config/plugins/metaswarm}/bin/metaswarm-agents.sh}"; MA="${MA:-$(command -v metaswarm-agents.sh || echo "${CLAUDE_PLUGIN_ROOT:-$PLUGIN_ROOT}/bin/metaswarm-agents.sh")}"; "$MA" generate` (uses `command -v metaswarm-agents.sh` — the plugin `bin/` is on PATH) (skip if the project has no `.metaswarm/models.yaml`). Exit 1 means a generated file was hand-edited; report it and use `--force` only if the user asks.
5. Then check the Antigravity pins: `MA="${ANTIGRAVITY_AGENT:+${PLUGIN_ROOT:-$HOME/.gemini/config/plugins/metaswarm}/bin/metaswarm-agents.sh}"; MA="${MA:-$(command -v metaswarm-agents.sh || echo "${CLAUDE_PLUGIN_ROOT:-$PLUGIN_ROOT}/bin/metaswarm-agents.sh")}"; "$MA" stale-antigravity` (skip if the project has no `.metaswarm/models.yaml`). Report its lines; for a stale pin, point at `"$MA" refresh-antigravity` and change nothing yourself. Then check the Codex pins: `MA="${ANTIGRAVITY_AGENT:+${PLUGIN_ROOT:-$HOME/.gemini/config/plugins/metaswarm}/bin/metaswarm-agents.sh}"; MA="${MA:-$(command -v metaswarm-agents.sh || echo "${CLAUDE_PLUGIN_ROOT:-$PLUGIN_ROOT}/bin/metaswarm-agents.sh")}"; "$MA" stale-codex` (uses `command -v metaswarm-agents.sh`; skip if the project has no `.metaswarm/models.yaml`). Exit 0 with `Codex pins are current`: report that. Exit 0 with `Codex pins checked only for the retired default (<reason>)`: report that Codex's model list was unavailable, so the pins were checked only for the retired default, not against that list. On exit 1, show its lines (pins that are the retired template default, marked legacy, or missing from Codex's model list) and ask this one decision request (format: Decision requests in `guides/delivery-scope.md`). Only the user's choice changes `models.yaml`. On exit 2 from `refresh-codex` or `stale-codex`, `models.yaml` has a syntax error or cannot be read: show its error (`models.yaml:<line>: <reason>` or `cannot read .metaswarm/models.yaml`) and tell the user to fix it.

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

5b. Print one notice line for the external-tools change in 0.99.3. Build it from `MH="${ANTIGRAVITY_AGENT:+${PLUGIN_ROOT:-$HOME/.gemini/config/plugins/metaswarm}/bin/metaswarm-host.sh}"; MH="${MH:-$(command -v metaswarm-host.sh || echo "${CLAUDE_PLUGIN_ROOT:-$PLUGIN_ROOT}/bin/metaswarm-host.sh")}"; "$MH"` (the host) and `"$MH" reviewers` (what is routed now). Name the host, whether cross-model review changed (for example "Codex host: the codex adapter now refuses as same family; enable antigravity or claude"), how to enable the adapters (`adapters.antigravity.enabled: true` or `adapters.claude.enabled: true` in `.metaswarm/external-tools.yaml`), the absolute consent command from `excluded[].message` (coding needs your own consent), and a link to "Upgrading to 0.99.3" in `docs/README.antigravity.md`. `/update` never edits `.metaswarm/external-tools.yaml`; the user makes that change.

6. Verify all skills load correctly

## Notes

- Marketplace-installed plugins auto-update when Claude Code syncs plugins
- This command is primarily useful for checking the current version and troubleshooting
- Replaces the old `/metaswarm-update-version` command
