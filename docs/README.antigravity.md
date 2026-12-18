# metaswarm on Antigravity (`agy`)

metaswarm 0.99.3 runs inside Antigravity (`agy`) as a native plugin, and can also call `agy` and `claude` as cross-model adapters from any host. For the one mental model across Claude Code, Codex and Antigravity (orchestrator and helpers, 1, 2 or 3 harnesses), see [harnesses.md](harnesses.md). This page covers the install, how metaswarm finds its host, the adapters, the accepted risk, and what changes when you upgrade.

## Contents

- [Install](#install)
- [Host detection](#host-detection)
- [Who uses what](#who-uses-what)
- [The adapters](#the-adapters)
- [Accepted risk: coding adapters run any shell command](#accepted-risk-coding-adapters-run-any-shell-command)
- [What the change check does and does not catch](#what-the-change-check-does-and-does-not-catch)
- [Things to know](#things-to-know)
- [Upgrading to 0.99.3](#upgrading-to-0993)

## Install

```bash
agy plugin install https://github.com/dsifry/metaswarm
```

`npx metaswarm init --antigravity` runs the same `agy plugin install`. It does not write project files.

Then write the project files in your project with `npx metaswarm setup --antigravity`, or run `/setup` inside `agy`.

Upgrade by running the same `agy plugin install` command again. `agy plugin list --json` shows where the plugin lives (normally `~/.gemini/config/plugins/metaswarm`).

What you get: the metaswarm skills, 31 generated agents named `metaswarm-<role>`, an always-on rule that carries the workflow rules, a SessionStart hook that prints live status, and the `E` hook that explains the latest `WAITING-ON:` line. Six skills are longer than the 24,000 bytes `agy` loads, so each starts with a line telling the agent to read the full file.

## Host detection

metaswarm decides its host in this order: `ANTIGRAVITY_AGENT` (set by `agy`), then an explicit `--host` or `METASWARM_HOST` (`claude`, `codex`, `antigravity` or `gemini`), then the other environment signals. If nothing matches, the host is `unknown`, it is treated as Claude, and a warning says so.

Run `metaswarm-host.sh` (in the plugin's `bin/`) to see the host and its model family. `metaswarm-host.sh reviewers` lists the adapters usable for review and for coding on this host, and the ones left out with the reason and the fix.

Host detection only steers routing. It is never a security control: environment variables are trivially set.

## Who uses what

An adapter of the host's own family is never used, so the writer is always reviewed by a different family. This is the order with every adapter enabled (and, for coding, consented).

| Host | Adapters it can call | Then |
|---|---|---|
| `claude` | `codex`, `antigravity`, `gemini` | the host's own subagents |
| `codex` | `antigravity`, `gemini`, `claude` | the host's own subagents |
| `antigravity` | `codex`, `claude` | the host's own subagents |
| `gemini` | `codex`, `claude` | the host's own subagents |

`metaswarm-host.sh reviewers --host <h>` is authoritative. With no adapter of another family left, metaswarm says "cross-model review unavailable: no other family" and runs the host's own reviewers.

## The adapters

| Adapter | Command | Default | Notes |
|---|---|---|---|
| `codex` | `codex` | enabled | Refuses on a Codex host (same family). |
| `antigravity` | `agy` | disabled | Its own `agy` login. |
| `claude` | `claude -p` | disabled | Your Claude subscription login; `ANTHROPIC_API_KEY` is never passed. |
| `gemini` | `gemini` | disabled | Deprecated for consumer plans: use `antigravity`. Kept for API-key and enterprise users. |

Tested versions: `agy` 1.5.22 up to the 1.5 line, Claude Code 2.1.302 up to the 2.1 line. Newer versions run with a warning in `health`; a newer `agy` also stops `antigravity` reviews (`unpinned_tools`) until metaswarm has proved it.

Enable an adapter per project in `.metaswarm/external-tools.yaml`:

```yaml
adapters:
  antigravity:
    enabled: true
    timeout_seconds: 300
    # allowed_commands: ["npm test", "npm run lint"]   # optional: narrow implement's shell
  claude:
    enabled: true
```

Models come from `.metaswarm/models.yaml` (`roles.<role>.antigravity`, `.claude`), or from the adapter's built-in tier table in `skills/external-tools/SKILL.md`. A `claude-*` model is never sent to `agy`.

Reviews through `agy` and `claude` get read tools only: no shell and no edit tools. Reviews need only `enabled: true`. Implement runs also need your own consent (next section).

## Accepted risk: coding adapters run any shell command

Before `antigravity` or `claude` can write code, you accept this risk. It is stated in `/setup` and again whenever a run needs consent.

- An `agy` or `claude` implement run can run any shell command as you, with your `HOME`. It can reach your stored `git` and `gh` credentials, push, comment on PRs, install packages, and write outside the worktree.
- metaswarm detects changes inside the worktree, commits the agent made itself, and HEAD or branch moves (the scope check). It cannot see effects outside the worktree.
- `claude` implement runs start with `--setting-sources=` empty, so your own Claude Code deny rules do not apply to them.
- What limits it: both adapters ship disabled and are enabled per project. `env -i` passes only `HOME`, `PATH`, `USER`, `LANG` and `TMPDIR` (plus proxy and certificate variables when set), so no API keys or tokens come from your environment. Reviews through adapters never get a shell or edit tools. `adapters.<tool>.allowed_commands` lets you narrow the shell to a list.
- `allowed_commands` is a narrowing, not a wall. Under `acceptEdits`, Claude Code auto-approves some file commands (for example `touch`) whatever the list says. The scope check after the run is the boundary, not the list.
- In a `claude` coding run, Claude Code's file tools (`Edit`, `Write`, `NotebookEdit`) write only inside the worktree: a write outside it, through a `..` path or through a symlink that leaves it is denied. They read anywhere, so a brief can cite a plan elsewhere on disk. With the default `allowed_commands` (any command) the shell can still read and write anywhere, as this section says: the limit matters most when `allowed_commands` is narrowed, and is not a wall.
- Host detection steers routing only. It is never a security control.

**Consent.** `.metaswarm/external-tools.yaml` is committed, so a teammate's `enabled: true` is not your consent. An implement run needs your own acknowledgement, stored outside the repository in `${XDG_CONFIG_HOME:-$HOME/.config}/metaswarm/consent.json` (directory mode 700, file mode 600), per repository and per risk statement version. It is never committed or shared. The agent asks you as a decision request and records it only after you explicitly answer yes; "keep going" never counts. Without it the run refuses with `consent_required` and metaswarm falls back to the next coder.

```bash
metaswarm-host.sh consent antigravity --statement      # read the statement
metaswarm-host.sh consent antigravity --accept --risk-version 1   # record your yes
metaswarm-host.sh consent antigravity --check          # exit 0 = granted
metaswarm-host.sh consent antigravity --revoke         # withdraw it
metaswarm-host.sh consent --list                       # this repo's entries
```

Use the same commands with `claude`. Run them by their full path from the plugin's `bin/`; that directory is not on a Claude Code or Codex terminal PATH.

Consent is recorded per repository path: the location of the repository's git directory on this machine. Linked worktrees of one repository share it. A fresh clone in another directory is a different path and needs your consent again.

**The limit of this rule.** A coding agent runs as you and could write the consent file directly. The rule stops agents that follow their instructions and error messages, not a determined one. If you do not accept that, leave the coding adapters disabled.

## What the change check does and does not catch

Every read-only run that goes through the `antigravity` or `claude` adapter (their reviews) and every read-only agent inside `agy` is bracketed by `metaswarm-snapshot.sh`. The `codex` and `gemini` adapter reviews are not bracketed by it; they rely on their own read-only mode. It takes one "before" picture, never replaced, and a review counts only when the compare against it says unchanged.

- It does catch changes to tracked and untracked files, HEAD, branch, stash, `.git/config` and `.git/hooks`. Ignored files are skipped unless listed in `snapshot.watch_ignored`; `.beads/` and test caches never count.
- It ignores a short list of harmless `.git/config` changes, because git in another worktree of the same repository writes them all the time: `branch.<name>.merge`, `.rebase` and `.description`; `branch.<name>.remote` and `.pushremote` when the value names a remote that already has a url in the config; and an added `remote.<name>.fetch` value whose destination is under `refs/remotes/<name>/` of that same remote. A run during which only these changed is kept, and an implement run adds one warning. Every other `.git/config` change (for example a `branch.<name>.remote` set to a URL, a path or `.`, an added fetch value that writes outside `refs/remotes/<name>/`, `core.hooksPath`, `alias.*`, `filter.*`, `include.path`, `remote.<name>.url`) and any change under `.git/hooks` still fails the run.
- It does not prevent a change, only detects it. A real change fails the review (`scope_violation`) and is shown to you; it is not re-run.
- It does not see anything outside the worktree: files elsewhere on disk, network calls, pushes. For implement runs the scope check has the same limit.

## Things to know

- **`brain/` conversation history.** Every `agy -p` run saves a conversation under `~/.gemini/antigravity-cli/brain/`, including adapter runs. metaswarm does not clean it, and the prompts and output stay there. To clear it, delete the folders you no longer want, for example `rm -rf ~/.gemini/antigravity-cli/brain/<conversation-id>` (check the contents first). metaswarm also keeps a mode-600 session log of adapter runs under `~/.claude/sessions/`.
- **Your other `agy` plugins still run in adapter calls.** `agy` has no per-run switch to turn off plugins, hooks or rules, and none to turn off MCP servers; `--settings` rejects those keys. Third-party hooks, rules, skills and MCP servers installed in your `agy` load in adapter runs as they do in any `agy` run. metaswarm sets `METASWARM_ADAPTER_RUN=1`, which reaches hooks and shell commands, and refuses nested adapter calls (`nested_run`).
- **Files outside the worktree in an `agy` coding run.** `agy -p` ends a run at the first denied action, and `read_file` outside the worktree is denied by default. When the brief cites files elsewhere on disk (a plan, a design doc), pass their directory: `antigravity.sh implement ... --read-dir <dir>` (repeatable). The adapter resolves the directory to its real path and adds one read-only `read_file(<dir>)` rule, which covers everything below it. It never uses `--add-dir` for this, because `agy` lets a run write to a directory added that way; `agy`'s file tools still cannot write outside the worktree. `/`, your home directory and any directory above it are refused (`usage_error`), as is a missing directory. Without the flag such a run ends with `permission_denied`, and the message names the denied file. With the default `allowed_commands` (any command) the shell can read and write anywhere, as the accepted-risk section says: `--read-dir` is there so the run works, and is not a wall. A `claude` coding run reads files outside the worktree without a flag.
- **Review reads stay in the worktree.** In `agy -p`, `read_file` outside the workspace is denied by default, and the adapter's allow and deny rules work, so an `agy` review reads only the worktree. `claude` reviews allow only `Read`, `Grep` and `Glob` on the worktree, and Claude Code refused reads outside it in the probe.
- **No per-command limit in `agy`.** `agy` sets no limit on a single shell command: a command runs in the background after 5 seconds and `-p` waits for it. The adapter `--timeout` (default 300 seconds, also `timeout_seconds` in the config) is the only bound on an `agy` run. Raise it for slow test suites.
- **Codex sandbox and network.** Run live on 2026-12-17 with codex-cli 0.177.4: `workspace-write` refuses writes outside the workspace and has no network, `--add-dir` makes a directory writable, and `danger-full-access` (set with `adapters.codex.sandbox_mode`) has network. Under Codex's read-only and workspace-write sandboxes, shell commands have no network unless `sandbox_workspace_write.network_access = true`, so a nested `agy` or `claude` adapter call from a Codex host cannot reach its API.
- **Same login under `env -i`.** `agy` and `claude` keep their own login when started with the trimmed environment.

## Upgrading to 0.99.3

Everything below is visible in 0.99.3. See the [CHANGELOG](../CHANGELOG.md) for the full list.

**Gemini CLI to `agy`.** Google retired the Gemini CLI for consumer plans, so the `gemini` adapter is deprecated and disabled by default. `gemini.sh` prints a deprecation line on stderr, and `/setup` no longer auto-enables it. Install `agy` and enable `antigravity` instead. An existing `.metaswarm/external-tools.yaml` that enables `gemini` keeps working: `/update` never edits that file.

**`escalation_order`.** The template default is now `["codex", "antigravity", "host"]`. `host` means the orchestrating CLI's own subagents. `claude` is also accepted and means `host` under a Claude host, and the `claude` adapter elsewhere when `adapters.claude.enabled: true`. Your existing file keeps its own order; copy the new default if you want it.

**New adapters are off by default.** `antigravity` and `claude` ship `enabled: false`. To turn one on, set `adapters.antigravity.enabled: true` or `adapters.claude.enabled: true` in `.metaswarm/external-tools.yaml` (or let `/setup` ask you). `/update` prints how and changes nothing.

**Coding needs your consent.** Reviews need only `enabled: true`. Implement runs also need your own acknowledgement of the accepted risk above, from `metaswarm-host.sh consent <tool> --accept --risk-version 1` (run by its full path), stored in `~/.config/metaswarm/consent.json`. Without it the run refuses with `consent_required`; `metaswarm-host.sh reviewers` lists the adapter under `excluded` with this command.

**Same-family refusals.** `codex` now refuses on a Codex host, and `gemini` on an Antigravity or Gemini CLI host. A Codex host therefore gets host-only review until you enable `antigravity` or `claude`, and says "cross-model review unavailable: no other family".

**Mixed-version teams.** A `models.yaml` with `antigravity:` keys fails to parse on metaswarm 0.99.2 and older, and the shipped `templates/models.yaml` does not add them, so copying the template is safe. If you add `antigravity:` keys yourself, upgrade the whole team together.

**Other changes you may notice.** Six skills gain a first line telling `agy` to read the full file. `session-start.sh --antigravity` no longer takes a bare `PLUGIN_ROOT` as Codex. New `error_type` values (`same_family`, `nested_run`, `unpinned_tools`, `consent_required`) and optional health keys `reason` and `warnings` appear in adapter output. A successful `implement` run is decided by the deliverable: an empty reply with an in-scope change counts as success.
