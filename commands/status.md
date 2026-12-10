---
description: Show metaswarm diagnostic information
---

# Status

Show metaswarm diagnostic information.

## Usage

```text
/metaswarm:status
```

## Behavior

Invokes the `metaswarm:status` skill, which reports:

- Installed plugin version
- Project setup state
- Command shims status
- Legacy install detection
- BEADS plugin status
- External tools configuration
- Coverage threshold configuration
- Phase agent drift (`metaswarm-agents.sh check`) and a warning when Claude Code is older than 2.1.251
- Codex pins (`metaswarm-agents.sh stale-codex`); offers a refresh, never edits `models.yaml` itself
- Node.js availability

Use this to troubleshoot installation or configuration issues.

## Related

- `/metaswarm:setup` — configure metaswarm for a project
- `/metaswarm:migrate` — migrate from npm-installed metaswarm
