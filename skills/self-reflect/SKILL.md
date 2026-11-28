---
name: self-reflect
description: Extract learnings from recent PR reviews, conversations and session patterns, then run the required instruction review. Run it at the end of every round of work, before the PR is created
---

# self-reflect

This skill is the Codex route to the `/self-reflect` command. The full procedure lives in `commands/self-reflect.md` in the metaswarm plugin root (set `PLUGIN_ROOT` to that directory first, so its snippets find `bin/` and `lib/`). Read that file and carry out its steps; do not paraphrase them from memory.

## When to run it

At the end of every round of work, BEFORE `gh pr create`. Learnings and approved instruction edits ship in the same PR as the code that produced them.

## What it must include

- Steps 1-6: extract learnings into the knowledge base.
- **Step 7: Instruction Review (REQUIRED, never skipped).** It lists "Instruction changes proposed" for the project's instruction file (CLAUDE.md, GEMINI.md or AGENTS.md), agent and skill prompts, and metaswarm itself, and asks them as one decision request (see Decision requests in `guides/delivery-scope.md`). Approved edits are committed in the same commit as the knowledge-base updates.

## Subagents

Only the main session asks the user and applies instruction edits. When running as a subagent, finish the analysis, RETURN the "Instruction changes proposed" list to your parent before the PR, and stop. Do not ask the user and do not apply instruction edits yourself.

On Codex, tool names follow `skills/start/references/codex-tools.md`.
