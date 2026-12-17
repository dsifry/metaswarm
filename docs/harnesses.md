# Running metaswarm with 1, 2 or 3 harnesses

One mental model covers every setup.

- **Orchestrator**: the harness you type into: Claude Code, Codex or Antigravity (`agy`). metaswarm is installed into it as a plugin, and it runs the workflow.
- **Helpers**: 0, 1 or 2 other harnesses that metaswarm calls as agents, for cross-model review and, if you allow it, coding. The adapters are `codex`, `antigravity` (`agy`) and `claude` (`claude -p`).

A helper must be a different model family than the orchestrator. A same-family helper is never offered, so the writer is always reviewed by another family.

The steps are the same for every orchestrator.

1. **Step 1: install metaswarm into your orchestrator.** See the section for your orchestrator below.
2. **Step 2: install and sign in to any helper CLIs you want.** Skip this to run with one harness.
3. **Step 3: run `/setup`** in your project (`$setup` in Codex). It detects which helpers are installed, of another family and signed in, and walks you through enabling each one. `/external-tools-health` checks the result later.

To go from 1 harness to 2 or 3, install another helper CLI, sign in, and run `/setup` again. On a re-run, choose to re-run setup, and answer yes when it asks about external AI tools: the helper steps below run only after that yes. `/setup` asks whenever a helper CLI of another family is installed, whatever the project size, and ends with one line such as "You're running with 2 harnesses: orchestrator Claude Code; helpers: codex (review and coding)." With no helper installed it does not ask and says 1 harness.

## 1, 2 or 3 harnesses

| Harnesses | What you get |
|---|---|
| 1 (orchestrator only) | Everything runs in the orchestrator's own model. No external tools are called. |
| 2 (orchestrator + 1 helper) | Cross-model review from the helper's family. Coding by the helper is optional. |
| 3 (orchestrator + 2 helpers) | Two independent cross-family reviewers, and more choices of who implements. |

Which helpers each orchestrator can use. "—" means same family, never offered.

| Orchestrator | Helper: `claude` | Helper: `codex` | Helper: `antigravity` |
|---|---|---|---|
| Claude Code | — | yes | yes |
| Codex | yes | — | yes |
| Antigravity | yes | yes | — |

To see what is routed on your machine, run `metaswarm-host.sh reviewers` (in the plugin's `bin/`). It is authoritative.

## What `/setup` does for helpers

When you say yes to external tools (`/setup` asks whenever a helper CLI of another family is installed), `/setup` does this (`skills/setup/SKILL.md`, section 5.1).

1. Checks which of `codex`, `agy` and `claude` are installed, and tells you how to install a missing one.
2. Finds your orchestrator and its family, and skips every helper of the same family without asking.
3. Turns on `codex` if it is installed, of another family and signed in (`codex login`). No question; if it is not signed in, `codex` stays off and `/setup` says why.
4. For `antigravity` and `claude`, if installed, of another family and signed in, asks one question each: not now (default), review only, or review and coding.
5. If you pick review and coding, shows the risk statement and asks for your explicit consent.

`antigravity` and `claude` ship `enabled: false` in `templates/external-tools.yaml`, and so does the deprecated Gemini CLI adapter. Only `codex` ships enabled, so `/setup` turns it on without a question when you are signed in to it, and it runs on your OpenAI login. Nothing runs on your `agy` or `claude` login until you answer.

Coding with `antigravity` or `claude` can run any shell command as you, so it needs your own consent. Read [the accepted risk](README.antigravity.md#accepted-risk-coding-adapters-run-any-shell-command) first. Consent is yours alone, per repository, and `metaswarm-host.sh consent <tool> --revoke` withdraws it.

## Install the orchestrator

### Claude Code

Install metaswarm as a Claude Code plugin, then run `/setup` in your project. Details: [INSTALL.md](../INSTALL.md).

Helpers you can add: `codex`, `antigravity`.

### Codex

Install metaswarm from the Codex plugin marketplace, then run `$setup` in your project. Details: [README.codex.md](README.codex.md).

Helpers you can add: `claude`, `antigravity`.

### Antigravity

Run `agy plugin install https://github.com/dsifry/metaswarm`, then `/setup` inside `agy` in your project. Details: [README.antigravity.md](README.antigravity.md).

Helpers you can add: `claude`, `codex`.

## Install and sign in to a helper

- `codex`: `npm i -g @openai/codex`, then run `codex login` once to sign in with your ChatGPT account.
- `antigravity`: install `agy` from Google, then run `agy` once to sign in.
- `claude`: install Claude Code, then run `claude` once to sign in.

Authentication, model choice, budgets and routing: [external-tools-setup.md](../templates/external-tools-setup.md).

The Gemini CLI adapter is deprecated and off by default. Prefer `antigravity`.
