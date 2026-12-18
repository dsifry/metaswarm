# External Tools Setup Guide

This guide helps you install and configure external AI CLI tools for use with
metaswarm's cross-model delegation and adversarial review system.

## Overview

For the one mental model (orchestrator and helpers, 1, 2 or 3 harnesses, from any orchestrator), see [docs/harnesses.md](https://github.com/dsifry/metaswarm/blob/main/docs/harnesses.md).

metaswarm can delegate implementation and review tasks to external AI models,
enabling cost savings and cross-model adversarial review. Four tools have
adapters:

| Tool | Cost | Best For |
|------|------|----------|
| **OpenAI Codex CLI** | ChatGPT Plus ($20/mo), Pro ($200/mo), or API key (pay-per-token) | Fast implementation with structured JSON output, strong at single-file TypeScript/Python tasks |
| **Antigravity (`agy`)** | Your Google/Antigravity login | Cross-model review and implementation from a Claude or Codex host. Disabled by default. |
| **Claude Code (`claude -p`)** | Your Claude subscription login | Cross-model review and implementation from a Codex, Antigravity or Gemini host. Disabled by default. |
| **Google Gemini CLI** (deprecated) | Google login on consumer plans is retired; API key or enterprise only | Kept for API-key and enterprise users. Disabled by default; prefer `agy`. |

An adapter of the host's own family is never used, so the writer is always
reviewed by a different family. Run `metaswarm-host.sh` (in the plugin's `bin/`)
to see your host, and `metaswarm-host.sh reviewers` to see what is routed.

You can install any of them. metaswarm adapts automatically based on what is
available:

- **Several installed**: The chain follows `escalation_order` (default `["codex", "antigravity", "host"]`), skipping any adapter of the host's own family and any adapter that is disabled, not consented or not ready. Each tool is tried in turn, then the host's own subagents take over. The list actually routed is shown by `metaswarm-host.sh reviewers`, which is authoritative.
- **One installed**: The chain is that tool, then the host's own subagents. Cross-model review uses two families when the host is a different family.
- **Neither installed**: Pure metaswarm behavior, unchanged. No external tools are invoked.

---

## 1. Install OpenAI Codex CLI

### Install

```bash
npm install -g @openai/codex
```

### Verify installation

```bash
codex --version
# Expected: codex-cli 0.101.0 (or higher)
```

### Authentication (choose one)

**Option A: API Key (recommended for scripting and CI)**

```bash
# Add to your shell profile (~/.zshrc or ~/.bashrc):
export OPENAI_API_KEY="sk-your-key-here"

# Get a key at: https://platform.openai.com/api-keys
# Requires a funded OpenAI account with API access.
```

**Option B: ChatGPT Subscription Login (recommended for individual developers)**

```bash
codex login --device-auth
# Follow the browser prompts to log in with your ChatGPT account.
# Works with Plus ($20/mo) or Pro ($200/mo) subscriptions.
```

### Verify auth

```bash
codex login status
# Exit code 0 means logged in. Non-zero means auth is missing or expired.
```

### Smoke test

```bash
codex exec "print hello world in python" --ephemeral
# Expected: Codex generates and runs a Python hello-world script.
# The --ephemeral flag prevents saving history.
```

### Troubleshooting

| Problem | Cause | Solution |
|---------|-------|----------|
| `command not found: codex` | npm global bin directory is not in PATH | Run `npm bin -g` to find the path, then add it to your shell profile: `export PATH="$(npm bin -g):$PATH"` |
| `rate_limit_exceeded` or 429 errors | Free/Go API tier has low rate limits | Upgrade your OpenAI plan, or switch to ChatGPT subscription auth (Option B) which has higher limits |
| Codex hangs indefinitely | Known issue with some rate-limit responses; CLI waits instead of erroring | Press Ctrl+C, then update to the latest version: `npm update -g @openai/codex`. The metaswarm adapter wraps all invocations with a timeout to prevent hangs. |
| `OPENAI_API_KEY` is set but auth fails | Key may be revoked, expired, or from a different org | Verify at https://platform.openai.com/api-keys. Generate a new key if needed. |

---

## 2. Install Google Gemini CLI (deprecated)

The Gemini CLI adapter is deprecated and disabled by default; `/setup` does not
enable it. Use Antigravity (section 2a) unless you have a Gemini API key or an
enterprise plan.

### Install

```bash
npm install -g @google/gemini-cli
```

### Verify installation

```bash
gemini --version
# Expected: 0.28.2 (or higher)
```

### Authentication (choose one)

**Option A: Google Account Login (retired for consumer plans; deprecated, not recommended)**

Google login for the Gemini CLI on consumer plans is retired, so this option no longer
works for most users. The Gemini CLI adapter is deprecated: prefer Antigravity (`agy`),
which is the Google-side tool metaswarm now uses. Use Option B only if you still have
an API key or enterprise access.

**Option B: API Key**

```bash
# Add to your shell profile (~/.zshrc or ~/.bashrc):
export GEMINI_API_KEY="AIza-your-key-here"

# Get a key at: https://aistudio.google.com/app/apikey
# Note: The free API key tier is more limited than Google login:
#   - 250 requests/day (vs 1,000 with login)
#   - Flash model only (vs Pro with login)
# Google login (Option A) is retired for consumer plans, so this key is the remaining path.
```

### Smoke test

```bash
gemini "print hello world in python" --output-format json | jq .response
# Expected: A JSON response containing Python code that prints hello world.
# If jq is not installed: gemini "print hello world in python" --output-format json
```

### Troubleshooting

| Problem | Cause | Solution |
|---------|-------|----------|
| `command not found: gemini` | npm global bin directory is not in PATH | Run `npm bin -g` to find the path, then add it to your shell profile: `export PATH="$(npm bin -g):$PATH"` |
| Rate limit loop (CLI freezes or retries endlessly) | Exceeded daily or per-minute quota | Press Ctrl+C, wait a few minutes, and try again. Check your quota at https://aistudio.google.com/. The metaswarm adapter wraps invocations with a timeout to prevent infinite loops. |
| Node.js version error | Gemini CLI requires Node.js 20 or higher | Check your version: `node --version`. Upgrade if below v20. Use `nvm install 20` if you use nvm. |
| Google login credentials not found | OAuth tokens may have expired or `~/.gemini/` was deleted | Run `gemini` interactively and re-authenticate with "Login with Google". |

---

## 2a. Install Antigravity (`agy`) and Claude Code

Install `agy` and sign in, then check it:

```bash
agy --version        # tested: 1.5.22 up to the 1.5 line
```

Claude Code works as an adapter too (`claude -p` on your subscription login;
`ANTHROPIC_API_KEY` is never passed):

```bash
claude --version     # tested: 2.1.302 up to the 2.1 line
```

Both adapters ship `enabled: false`. Reviews need only `enabled: true` in
`.metaswarm/external-tools.yaml`. **Implement runs can run any shell command as
you**, with your `HOME`, so they also need your own consent, stored in
`~/.config/metaswarm/consent.json` and never committed. Read the full risk
statement in `docs/README.antigravity.md` (section "Accepted risk") before
you grant it. Run the commands by the full path of the plugin's `bin/`:

```bash
metaswarm-host.sh consent antigravity --statement
metaswarm-host.sh consent antigravity --accept --risk-version 1
metaswarm-host.sh consent antigravity --revoke
```

Use the same with `claude`. A coding agent runs as you and could write the
consent file directly; the rule stops agents that follow their instructions, not
a determined one.

---

## 3. Configure metaswarm

### Copy the config template

```bash
mkdir -p .metaswarm
cp templates/external-tools.yaml .metaswarm/external-tools.yaml
```

If you cloned metaswarm into a different location, use the full path:

```bash
cp /path/to/metaswarm/templates/external-tools.yaml .metaswarm/external-tools.yaml
```

### Key settings

Models are set per role in `.metaswarm/models.yaml` (`roles.<role>.codex`,
`.antigravity`, `.claude` or `.gemini`), not in this file. A `model:` under `adapters.<tool>` is
no longer read (removed in 0.14.0); the adapters print a warning if one is still present.
Pass `--role <role>` to an adapter to use that role's model.

Edit `.metaswarm/external-tools.yaml` to customize:

```yaml
adapters:
  codex:
    enabled: true                # Set to false to disable Codex
    timeout_seconds: 300         # Max seconds per invocation (5 min default)
    sandbox_mode: workspace-write   # workspace-write | danger-full-access
    # writable_dirs: ["/abs/path/to/go-build-cache"]   # optional: extra writable dirs
    auth_env_var: "OPENAI_API_KEY"
  gemini:
    enabled: false               # deprecated for consumer plans: use antigravity
    timeout_seconds: 300
    sandbox: none
    auth_env_var: "GEMINI_API_KEY"
  antigravity:
    enabled: false               # set true to allow agy reviews; implement also needs your consent
    timeout_seconds: 300         # the only bound on an agy run: agy has no per-command limit
    # allowed_commands: ["npm test", "npm run lint"]   # optional: narrows implement's shell
  claude:
    enabled: false
    timeout_seconds: 300

routing:
  # How to pick the implementer for a task:
  #   cheapest-available  — prefer the cheapest tool that passes health check
  #   round-robin         — alternate between tools
  #   codex / antigravity — always use a specific tool
  # Not read by routing in 0.99.3.
  default_implementer: "cheapest-available"

  # Order for escalation when a tool fails after max retries.
  # "host" is the orchestrating CLI's own subagents. "claude" is also accepted: it means
  # "host" under a Claude host, and the claude adapter elsewhere when it is enabled.
  escalation_order: ["codex", "antigravity", "host"]

budget:
  per_task_usd: 2.00             # Max spend per task before alerting the user
  per_session_usd: 20.00         # Max total spend per session
```

Codex sandbox keys (`adapters.codex`):

- `sandbox_mode: workspace-write` is the default. Codex writes only in the worktree, the system temp directories, `writable_dirs` and any `sandbox_workspace_write.writable_roots` in your Codex config, and cannot bind sockets or set the setgid bit. It has no network unless `sandbox_workspace_write.network_access = true` is set in your Codex config. The adapter does not override either setting.
- `sandbox_mode: danger-full-access` turns Codex's OS sandbox off. Use it only on hosts where the sandbox cannot start. `writable_dirs` is ignored then.
- `writable_dirs` entries must be existing absolute directories, one `--add-dir` each. A broad entry such as `/` makes nearly everything writable, so list only what the build needs (for example a Go build cache).
- The old `sandbox:` key is not read. The adapter warns when it is set; use `sandbox_mode`.

**Important**: If `.metaswarm/external-tools.yaml` is absent, metaswarm works
normally without any external tool invocations. The config file is entirely
optional -- you only need it if you want to customize defaults.

---

## 4. Verify Setup

Run health checks for all installed tools:

```bash
# From your metaswarm installation directory:
skills/external-tools/adapters/codex.sh health | jq .
skills/external-tools/adapters/antigravity.sh health | jq .   # if enabled
skills/external-tools/adapters/claude.sh health | jq .        # if enabled
```

**Expected output for a ready tool:**

```json
{
  "tool": "codex",
  "status": "ready",
  "version": "0.101.0",
  "auth_valid": true,
  "model": "gpt-6.2-astra"
}
```

Each enabled tool should show `"status": "ready"`. If a tool shows `"status": "unavailable"`,
check the `auth_valid` field and revisit the authentication steps above.

You can also run the full verification script:

```bash
bin/external-tools-verify.sh
```

This validates adapter syntax, health commands, JSON output, helper functions,
and config template existence.

---

## 5. How It Works

Once external tools are installed and authenticated, the metaswarm orchestrator
automatically handles everything. Here is what happens behind the scenes:

### Automatic routing

When the orchestrator receives a work unit, it:

1. **Checks availability** -- runs `health` on each adapter to see which tools
   are ready (auth can expire mid-session, so this is checked per task).
2. **Picks the cheapest available tool** as the implementer (configurable via
   `routing.default_implementer`).
3. **Packages context** into a self-contained prompt file with acceptance
   criteria, relevant source code, coding standards, and test expectations.

### Cross-model adversarial review

After implementation, the output is reviewed by **different** models:

Reviewers come from `metaswarm-host.sh reviewers`. Adapters usable per host with
every adapter enabled (and, for coding, consented):

| Host | Adapters | Then |
|------|----------|------|
| Claude Code | `codex`, `antigravity`, `gemini` | the host's own subagents |
| Codex | `antigravity`, `gemini`, `claude` | the host's own subagents |
| Antigravity | `codex`, `claude` | the host's own subagents |
| Gemini CLI | `codex`, `claude` | the host's own subagents |

On a Codex host, `codex` refuses as the same family, so you get host-only review
until you enable `antigravity` or `claude`.

The writer never reviews its own output. This catches model-specific blind spots
that same-model review would miss.

### Escalation

If a tool fails after retries, the orchestrator escalates to the next tool in
the chain:

```
First tool in escalation_order (2 attempts)
  -> Next tool in escalation_order (2 attempts)
    -> host (the host's own subagents, 1 attempt)
      -> Alert user with all branches, findings, and CI results
```

The order is `escalation_order` (default `codex`, `antigravity`, `host`). Adapters of the
host's own family and adapters that are disabled or not consented are skipped.
`metaswarm-host.sh reviewers` shows the list actually routed. With one external tool
the chain is shorter.

### What you do NOT need to do

- You do not need to manually invoke adapters -- the orchestrator calls them.
- You do not need to write prompt files -- context packaging is automatic.
- You do not need to merge branches -- the orchestrator handles worktree
  lifecycle and branch management.
- You do not need to monitor costs, but note that the `budget` block is not read by
  routing in 0.99.3: no budget circuit breaker is enforced automatically from it.

---

## 6. Further Reading

- **Design document**: `docs/plans/2026-02-14-external-tools-design.md`
- **Orchestration skill**: `skills/external-tools/SKILL.md`
- **Review rubric**: `rubrics/external-tool-review-rubric.md`
- **Config template**: `templates/external-tools.yaml`
- **Health check command**: `/external-tools-health`
