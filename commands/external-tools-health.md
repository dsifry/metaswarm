---
description: Check the status of external AI tools (Codex, Antigravity, Claude) and their configuration
---

# External Tools Health Check

Check the status of external AI tools (Codex, Antigravity, Claude; Gemini is deprecated) and their configuration.

## Usage

```text
/external-tools-health
```

## Steps

1. **Locate the adapters.** Each bash block below runs in a fresh shell, so each one sets `MS_BIN` itself. Outside Antigravity the plugin's `bin/` is on PATH (inside it, the snippet uses the plugin directory); `PLUGIN_ROOT`/`CLAUDE_PLUGIN_ROOT` often isn't set:
   ```bash
   MS_BIN="${ANTIGRAVITY_AGENT:+${PLUGIN_ROOT:-$HOME/.gemini/config/plugins/metaswarm}/bin}"; MS_BIN="${MS_BIN:-$(dirname "$(command -v metaswarm-agents.sh 2>/dev/null || echo "${CLAUDE_PLUGIN_ROOT:-${PLUGIN_ROOT:-.}}/bin/metaswarm-agents.sh")")}"
   AD="$MS_BIN/../skills/external-tools/adapters"
   ```

2. **Run each adapter's health check.** Each prints one JSON object with `"tool"`, `"status"` (`ready` or `unavailable`), `"version"` (`not_installed` if the CLI is missing), `"auth_valid"` and `"model"`. The new adapters also print `"reason"` (why it is `unavailable`) and `"warnings"` (for example a version newer than tested); show both:
   ```bash
   MS_BIN="${ANTIGRAVITY_AGENT:+${PLUGIN_ROOT:-$HOME/.gemini/config/plugins/metaswarm}/bin}"; MS_BIN="${MS_BIN:-$(dirname "$(command -v metaswarm-agents.sh 2>/dev/null || echo "${CLAUDE_PLUGIN_ROOT:-${PLUGIN_ROOT:-.}}/bin/metaswarm-agents.sh")")}"
   AD="$MS_BIN/../skills/external-tools/adapters"
   bash "$AD/codex.sh" health || echo '{"tool":"codex","status":"error","version":"unknown","auth_valid":"unknown","model":"unknown"}'
   bash "$AD/gemini.sh" health || echo '{"tool":"gemini","status":"error","version":"unknown","auth_valid":"unknown","model":"unknown"}'
   bash "$AD/antigravity.sh" health || echo '{"tool":"antigravity","status":"error","version":"unknown","auth_valid":"unknown","model":"unknown"}'
   bash "$AD/claude.sh" health || echo '{"tool":"claude","status":"error","version":"unknown","auth_valid":"unknown","model":"unknown"}'
   ```
   A `"status":"error"` row means the adapter itself failed (for example, Gemini can exit non-zero while resolving its model). Report it as an adapter error and show the adapter's stderr. Don't infer that the CLI is missing or logged out.
   To see the model for a specific role, add `--role <role>`. Models come from `.metaswarm/models.yaml` (`roles.<role>.codex|antigravity|claude|gemini`).

3. **Check configuration.** Read `.metaswarm/external-tools.yaml` if it exists, and report which adapters are enabled or disabled. If `external-tools.yaml` still has an `adapters.<tool>.model`, report that it is no longer read (removed in 0.14.0) and that the model belongs in `.metaswarm/models.yaml` `roles.<role>.<tool>`.

4. **Report status.** Show a summary table with one row per tool: `status`, `version`, `auth_valid`, `model`, and whether it's enabled in the config. Give each tool that isn't `ready` the remedy that matches its state:
   - For a `"status":"error"` row (the adapter itself failed, e.g. model resolution): show the adapter's stderr and fix that cause. Don't suggest install or login.
   - `version` is `not_installed`: install the CLI.
   - `auth_valid` is `false`: log in (`codex login`; run `agy` to sign in; `claude /login`; or set `OPENAI_API_KEY` / the Gemini credentials).
   - `reason` says "same family as host": that adapter is never used on this host; it is not a fault.
   - Disabled in `.metaswarm/external-tools.yaml`: enable it there if it's wanted.
   - An `excluded` entry with reason `consent`: show the user the risk statement (`consent <tool> --statement --json`) and run the `--accept` command in its `message` only after the user explicitly answers yes, never on a standing instruction such as "keep going".

5. **Show the routing.** Print what `metaswarm-host.sh reviewers` returns, which is what will actually be used on this host:
   ```bash
   MS_BIN="${ANTIGRAVITY_AGENT:+${PLUGIN_ROOT:-$HOME/.gemini/config/plugins/metaswarm}/bin}"; MS_BIN="${MS_BIN:-$(dirname "$(command -v metaswarm-agents.sh 2>/dev/null || echo "${CLAUDE_PLUGIN_ROOT:-${PLUGIN_ROOT:-.}}/bin/metaswarm-agents.sh")")}"
   "$MS_BIN/metaswarm-host.sh" reviewers
   ```
   Show the host, the `review` and `implement` lists, every `excluded` entry (tool, command, reason, message) and any `warnings`. An adapter that is healthy but absent from `review` is excluded for a reason; report it.

## Related

- `skills/external-tools/SKILL.md` — the external tools delegation skill
- `.metaswarm/external-tools.yaml` — configuration file
- `.metaswarm/models.yaml` — per-role models (`roles.<role>.codex|antigravity|claude|gemini`)
- `bin/external-tools-verify.sh`: the metaswarm repo's own adapter self-test (for developing metaswarm; not a health check)
