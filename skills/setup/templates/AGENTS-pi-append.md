
## metaswarm on pi

This section is for pi, which reads this `AGENTS.md`. Other hosts can ignore it.

- **Skills**: where this file says `$name`, read and follow `skills/<name>/SKILL.md` in the metaswarm plugin directory (`$METASWARM_PLUGIN_ROOT`).
- **Agents**: dispatch a role with the `subagent` tool and the agent `metaswarm-<role>`, with `async: false` and `context: "fresh"`. Read `skills/start/references/pi-tools.md` in the plugin directory before the first dispatch.
- **Read-only change check**: bracket every dispatch of a reviewer, researcher or `citation-checker` with `metaswarm-snapshot.sh` (steps in `pi-tools.md`).
- **Host**: `metaswarm-host.sh` reports `pi` and the family of the model you run on. An adapter of the same family is never used for review.
