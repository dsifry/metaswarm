# Workflow Enforcement

How metaswarm's quality gates fit around superpowers' brainstorming and writing-plans skills. This is the canonical copy; other files point here instead of restating it.

## Two pipelines

metaswarm has two entry points, and the Design Review Gate reviews a different artifact in each:

| Pipeline | Started by | Order | The Design Review Gate reviews |
|---|---|---|---|
| Brainstorming path | `/start-task`, `/brainstorm` (superpowers brainstorming and writing-plans) | brainstorming → Design Review Gate (project-sized design doc only) → writing-plans → Plan Review Gate → execution method menu | the committed design doc |
| Full orchestration | "Use the full metaswarm orchestration workflow" (issue-orchestrator, `orchestrated-execution`) | Research → Plan → Plan Review Gate → Design Review Gate → Work Unit Decomposition → orchestrated execution → Final Review → PR | the plan; there is no separate design doc |

The sections below describe the brainstorming path's triggers. In full orchestration, both gates always run, in the order shown.

**After a Design Review Gate revision.** In full orchestration, the gate reviews the plan. If the Design Review Gate revises the plan, run the Plan Review Gate again on the revised plan (fresh reviewers) before presenting it; a revision that fails it goes back through both gates. On the brainstorming path a Design Review Gate revision changes the design doc, not a plan: the Design Review Gate re-reviews the revised design doc in its usual fresh round, and the Plan Review Gate does not run an extra time; it runs once, on the plan writing-plans writes from the approved design doc.

## Supported superpowers versions

superpowers 6.4.1 or later. Tested with 7.0.2.

Brainstorming sizes its output to the work. Only project-sized work reaches the Design Review Gate.

| superpowers version | Brainstorming outcome | Design Review Gate? |
|---|---|---|
| 6.4.x spike | Probe in chat | No |
| 6.4.x Bounded | Short design in chat | No |
| 6.4.x Architectural | Written spec `docs/superpowers/specs/YYYY-MM-DD-<topic>-design.md`, committed | Yes |
| 7.x quick task | No doc | No |
| 7.0.0 small change | Description in chat | No |
| 7.0.1+ small change | Short design doc `docs/superpowers/specs/YYYY-MM-DD-<topic>-design.md`, committed | No |
| 7.x project | Full written design (builder check) `docs/superpowers/specs/YYYY-MM-DD-<topic>-design.md`, committed | Yes |

"Project-sized" means brainstorming sized the work as a project (the Architectural path in 6.4.x, "a project" in 7.x) and committed its design doc. Committing a doc alone is not enough, because 7.0.1+ also commits short docs for small changes.

## Brainstorming start intercept

Load `metaswarm:brainstorming-extension` at the start of brainstorming, not only after the design doc is committed. It supplies the assumption ledger, the confirmation rule and the Common misreadings checklist (the 4 built-in patterns plus the project's `misunderstanding` gotchas). They apply to every brainstorming session regardless of size, including quick tasks, chat-only designs and short design docs, before any design is presented or committed.

When the brainstorm is about a user-facing feature, a new major capability or another design that matters, the extension also has research run before options are presented: dual-arm deep research (`deep-researcher` on fable and `deep-researcher-second` on opus, lenses chosen per the kind of work) alongside a `codebase-researcher`, in parallel, then a `citation-checker` and a context check on each report whose findings feed the design. A small or low-stakes design may use a single `deep-researcher` arm in place of two. Code-only work, and a small change with no design choice, needs only the `codebase-researcher`; its findings still get both checks when they feed a design, plan or decision. See `guides/research-selection.md`.

## Design Review Gate trigger

Run the Design Review Gate only for project-sized work: brainstorming sized the work as a project (superpowers 6.4.x Architectural path; 7.x "a project", the full written design) and committed its design doc. Quick tasks, chat-only designs and short design docs for small changes (superpowers 7.0.1+) skip the gate.

The gate watches two locations:

`docs/plans/*-design.md` and `docs/superpowers/specs/*-design.md`

A short design doc in a watched folder does not trigger the gate on its own; the size brainstorming stated decides. `/review-design <path>` can still review any doc on request.

`/review-design --latest` picks the newest dated design doc across both. Review any other design doc manually with `/review-design <path>`.

The gate runs before writing-plans, even if brainstorming says to invoke writing-plans next.

## Plan Review Gate intercept

Run the Plan Review Gate after the plan is written and before writing-plans presents the plan: do not link the plan, ask the user to review it, or offer an execution choice until all 3 reviewers PASS.

writing-plans ends with its own "Execution Handoff" (present in superpowers 6.4.1 and in 7.x). It links the plan, asks the user to review it and offers Subagent-driven or Native execution. metaswarm intercepts after the plan file is written and before that handoff. Once the gate passes, metaswarm presents the plan and its own execution menu.

## Execution method menu

metaswarm's 3-option menu, kept in the project's CLAUDE.md ("Execution Method Choice"), replaces writing-plans' 2-option handoff. It is a decision request (see Decision requests in `guides/delivery-scope.md`): each option is its own lettered block with its pros and cons, and only the recommended option carries Why recommended. The user still chooses; never auto-select. Option C is the one that maps to writing-plans' Native choice.

**Decision 1: How would you like to execute this plan?**
The plan is ready; the options differ in cost, speed and how much independent review you get.

**Option A: Metaswarm orchestrated execution** (Recommended)
4-phase loop per work unit (IMPLEMENT → VALIDATE → ADVERSARIAL REVIEW → COMMIT) with independent quality gates, fresh adversarial reviewers, coverage enforcement and pre-PR knowledge capture.
- Pros: more thorough and broader coverage; independent review of every work unit.
- Cons: uses more tokens and takes longer.
- Why recommended: <chosen from the plan's size and risk and the priorities the user has stated; move the (Recommended) tag and this line to option B or C when it fits better>

**Option B: Subagent-driven development** (`superpowers:subagent-driven-development`)
Dispatch subagents per task in this session with code review between tasks.
- Pros: faster, lighter-weight, lower token cost; still has review between tasks.
- Cons: less independent review (no fresh adversarial reviewer per work unit or independent VALIDATE phase); the coverage gate and pre-PR knowledge capture still apply.

**Option C: Native inline execution** (`superpowers:executing-plans`)
I implement every task myself in this session, then one fresh reviewer checks the whole branch.
- Pros: cheapest and fastest.
- Cons: no independent review until the end.

Reply with a letter. If there's no answer: nothing starts; the plan stays ready and I wait for your choice.

## Instruction review (required)

`/self-reflect` runs before every PR (pre-PR capture in orchestrated execution, and before finishing a development branch), and every run includes the instruction review: Step 7 of `commands/self-reflect.md`. It is required and never skipped.

1. **Propose.** Produce an "Instruction changes proposed" list covering the project's CLAUDE.md, agent and skill prompts, and metaswarm itself. For metaswarm itself, offer an issue or PR on `dsifry/metaswarm`; never file one automatically. The list may be "none, because ...".
2. **Ask.** Unless the list is `none, because ...` (then ask nothing), present the list as one decision request (see Decision requests in `guides/delivery-scope.md`): items 1, 2, 3, each with options A, B, C and a default.
3. **Commit.** Commit the approved project-instruction edits together with the knowledge-base updates, so they land in the same PR. Rejected items are recorded as rejected.

Do not create the PR, or present merge or PR options, until this step has run. The default leaves edits unapplied: an item the user has not approved is not applied, and is listed in the PR body as an open question. The decision-request format is in `guides/delivery-scope.md`. A subagent returns the list to its parent before the PR; only the main session asks and applies (see "When running as a subagent" in `commands/self-reflect.md`).
