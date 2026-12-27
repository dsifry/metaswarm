# Severity by Consequence + Run Doc Snippets Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Reviewers rate a finding's severity by what happens when the defect fires, not by how likely it is, and they run every doc command a human will paste before passing it.

**Architecture:** Docs-only change to metaswarm's review contract. `guides/delivery-scope.md` stays the single source of truth for the finding contract and gets a new "Severity" subsection. The adversarial rubric, the adversarial-reviewer agent and the external-tool rubric carry the same definitions verbatim (a prompt that only summarises the rubric makes reviewers skip it: see the knowledge-base gotcha). The orchestrated-execution VALIDATE phase runs doc snippets so read-only reviewers can cite the results. Mirrors and generated Antigravity agents are regenerated with `node lib/sync-resources.js --sync` and checked with `--check`. Hand-kept twins in `skills/start/agents/` are edited by hand and keep their `./` path prefixes.

**Tech Stack:** Markdown, bash docs tests (`tests/agents/*.sh`, `assert_in` / `section` helpers), `lib/sync-resources.js`.

**Spec:** GitHub issues dsifry/metaswarm#161 (severity) and #151 (doc snippets). Epic `ms-haj`, branch `feat/161-severity-rubric`.

## Global Constraints

- `guides/delivery-scope.md` is authoritative; other files repeat the definitions word for word or point to it. No file contradicts it.
- The six core contract fields and the blocker rule (`blocker: yes` only if critical/major AND `protects` non-empty) do not change. No new finding field (user decision 2A, 2026-12-19): likelihood and mitigation go in `description` (keeps `lib/review-rule.js` and the review-history format unchanged).
- The verdict rule, the iteration rule block (`RULE_LINES`) and the Clarify signals do not change.
- Every edited source with mirrors is re-synced (`node lib/sync-resources.js --sync`); `node lib/sync-resources.js --check` passes.
- Hand-kept twins `skills/start/agents/adversarial-reviewer.md` and `skills/start/agents/issue-orchestrator.md` get the same edits as their `agents/` source, the adversarial-reviewer twin differing only in path prefixes (`tests/agents/test-review-iteration-policy.sh:751-759`), the issue-orchestrator twin byte-identical (`tests/agents/test-research-roles.sh:577,591`).
- The full test command is the loop in `.coverage-thresholds.json` (`enforcement.command`; `npm test` is not defined). Run it with the installed plugin's `bin/` removed from PATH.
- All new assertions go in `tests/agents/test-review-iteration-policy.sh` (it has `section`, `assert_in`, `readf`).
- TDD: each docs assertion is added and seen failing before the doc edit.
- The `.coverage-thresholds.json` enforcement command passes.
- Plain wording, short sentences; follow the existing style of each file.

## Review Focus

1. **More FAILs, defer path unchanged (user decision 1A, 2026-12-19).** Raising severities makes more findings block, and reviews may take more rounds. No new defer path is added: a blocker is fixed, or deferred only through rule line 5 (overengineering check), which escalates if it still names a credible scenario. The orchestrator does not re-rate or move a reviewer's finding (the optional orchestrator re-read of minor findings from #161 is out of scope: Clarify answer 1A, 2026-12-20; filed as #163). The new text must not imply the reviewer applies the "Do not expand" list. Task 1 and Task 2 tests pin that the list is applied only by the orchestrator in rule line 5. The PR body states that reviews may take more rounds.
2. **Contradiction between copies.** A definition worded differently in the rubric, the agent or the external-tool rubric than in the guide. Task 2 test compares the severity block across the four files.
3. **External reviewers.** Codex/Antigravity get the external-tool rubric, not the adversarial one. If it lacks the definitions, the two model families rate on different scales. Task 2 covers it.
4. **Read-only reviewers can't run snippets.** The snippet rule must say what a read-only reviewer does (cite VALIDATE's run results; a snippet with no recorded run is a finding), not demand something it cannot do. Task 3 pins it.
5. **Plan and design gates.** They use the same finding contract and pick up the Severity section through the guide. Their own prompts change only in the WARNING mapping sentence, so no file contradicts the guide (Task 2).
6. **Divergence from the written spec blocks (user decision 3A, 2026-12-26).** The default is the stricter rule: a failing spec example, or rejecting input an earlier spec showed working, is major, and earlier specs stay stated requirements until a later one changes them. Task 1 tests pin both lines; Task 2 copies them with the Severity block.

---

### Task 1: Severity definitions and policy clarifications in the guide

**Files:**
- Modify: `guides/delivery-scope.md` (Policy, after the "Record worthwhile hardening…" line ~23 that closes the "Do not expand" list; Finding contract, after the bullets ending line ~70)
- Mirrors: the 7 copies listed in `lib/sync-resources.js:99-107` (regenerated)
- Test: `tests/agents/test-review-iteration-policy.sh` (append a section "Issue #161: severity by consequence")

**Interfaces:**
- Produces: a `### Severity` subsection inside `## Finding contract` of `guides/delivery-scope.md`, whose four bullets start exactly `- **critical**:`, `- **major**:`, `- **minor**:`, `- **nit**:`. Task 2 copies this block verbatim.

- [ ] **Step 1: Write the failing tests** (append to `test-review-iteration-policy.sh`, using `section "$GUIDE" '^### Severity'` and `section "$GUIDE" '^## Policy'`):
  - "Severity rates consequence": the Severity section contains `rates what happens when the defect fires, not how likely it is`.
  - "critical defined": contains `- **critical**:` and `data loss`, `secret`, `bypassed`, `cannot be undone`.
  - "major defined": contains `- **major**:`, `not met as written`, `only within one process`, `states something false`, `retry, restart, resume, rollback`, `would still pass with the behaviour removed`, `a spec example fails`, `input that an earlier spec showed working is rejected`.
  - "Earlier specs stay in force" (decision 3A, 2026-12-26): contains `A requirement from an earlier spec, issue or brief for the same work stays a stated requirement until a later one changes it.`
  - "minor and nit defined": contains `- **minor**:` with `behaviour is as required`, and `- **nit**:`.
  - "Likelihood never lowers severity": contains `Likelihood and mitigation never lower severity` and `in the description`.
  - "protects first": contains `Fill \`protects\` first` and `never minor`.
  - "Deferral list is the orchestrator's": Policy section contains `applied only by the orchestrator, in the overengineering check (rule line 5)` and `not a severity test`.
  - "Recovery-path tie-break": Policy section contains `is a recovery path, not a theoretical state`.
  - "WARNING mapping defers to Severity" (replaces the :88 assertion): the guide contains `"WARNING" checks produce minor findings, unless the finding names what it breaks under Severity; then it is major.`
  - Mirror check: `skills/orchestrated-execution/guides/delivery-scope.md` contains the Severity section (fails before the edit; `--check` covers byte identity).

- [ ] **Step 2: Run** `bash tests/agents/test-review-iteration-policy.sh` — Expected: the new assertions FAIL, the old ones PASS.

- [ ] **Step 3: Edit `guides/delivery-scope.md`.**
  - Policy, after the "Do not expand" list: one line: "This list is applied only by the orchestrator, in the overengineering check (rule line 5), which escalates any blocker that still names a credible scenario. It is not a severity test and not a separate way to defer a blocker: reviewers rate the consequence and state the likelihood." Then the tie-break: a retry, restart, resume or lost-response path of the behaviour the work unit adds is a recovery path, not a theoretical state (it belongs to the "Block delivery only for" list).
  - Finding contract: add `### Severity` with this content (exact definitions; wording of the lead sentence may be smoothed but must keep the tested phrases):
    > Severity rates what happens when the defect fires, not how likely it is.
    > - **critical**: data loss, a secret exposed, an auth, approval or verification check bypassed, or a wrong action that cannot be undone.
    > - **major**: a stated requirement, DoD item or brief item is not met as written (including "met only within one process" or "only on the first run"); a spec example fails, or input that an earlier spec showed working is rejected; a record, audit line, notice or instruction states something false; a retry, restart, resume, rollback, interrupt or lost-response path loses, duplicates or mis-records work; a test would still pass with the behaviour removed.
    > - **minor**: the behaviour is as required; the cost is clarity, ergonomics or maintainability.
    > - **nit**: wording or style.
    >
    > Likelihood and mitigation never lower severity. "Rare", "needs a failure first", "recovers on re-run", "fails safe", "pre-existing" and "trusted caller" go in the description, where the orchestrator weighs them under the Policy in `guides/delivery-scope.md`.
    >
    > Fill `protects` first, for every finding. A finding that names a DoD item, a requirement (including one added in the brief or an orchestrator ruling) or a user scenario it breaks is major or critical, never minor. A requirement from an earlier spec, issue or brief for the same work stays a stated requirement until a later one changes it. If you are unsure whether a requirement covers the case, rate it major, set `origin: requirement`, and say what is unsure.
  - Finding contract mapping bullet `"WARNING" checks produce minor findings.` becomes: `"WARNING" checks produce minor findings, unless the finding names what it breaks under Severity; then it is major.` Update the tests that pin the old wording (`tests/agents/test-review-iteration-policy.sh:88` for the guide; `:235`, a loop over the adversarial, plan-review and external rubrics, is updated in Task 2 once all three carry the new sentence).

- [ ] **Step 4: Sync and run.** `node lib/sync-resources.js --sync && <the .coverage-thresholds.json enforcement command>` — Expected: all PASS.

- [ ] **Step 5: Commit** `docs(review): define severity by consequence in the finding contract (#161)`.

### Task 2: Same definitions in the adversarial rubric, the reviewer agent and the external-tool rubric

**Files:**
- Modify: `rubrics/adversarial-review-rubric.md` (Finding Contract section, lines ~29-66; DoD Verification table in Output Format, ~206-212; Required checks note, line ~146)
- Modify: `agents/adversarial-reviewer.md` (Finding Contract, lines ~75-105, including the WARNING mapping at :101; the "exact format" DoD table at ~395-409) and its hand-kept twin `skills/start/agents/adversarial-reviewer.md` (same edits)
- Modify: `rubrics/external-tool-review-rubric.md` (contract block, ~30-58; Acceptance Criteria table ~118)
- Modify (WARNING mapping sentence only, so no file contradicts the guide): `rubrics/plan-review-rubric-adversarial.md:63`, `rubrics/ux-review-rubric.md:46`, `agents/plan-reviewer.md:148`, `agents/design-reviewer.md:243` and their twins `skills/start/agents/plan-reviewer.md`, `skills/start/agents/design-reviewer.md`, `skills/plan-review-gate/SKILL.md:46` (becomes `"WARNING" checks produce minor findings, recorded as follow-ups, unless the finding names what it breaks under Severity; then it is major.`; a test asserts the file does not contain `major, recorded as follow-ups`); Antigravity agents and rubric mirrors regenerated
- Mirrors: `skills/orchestrated-execution/rubrics/`, `skills/start/rubrics/`, `skills/external-tools/rubrics/` (regenerated)
- Test: `tests/agents/test-review-iteration-policy.sh` (new section "Issue #161: severity in reviewer files")

**Interfaces:**
- Consumes: the guide's `### Severity` block from Task 1 (the four bullets, the likelihood sentence, the `protects`-first paragraph).

- [ ] **Step 1: Write the failing tests.**
  - For each of `rubrics/adversarial-review-rubric.md`, `agents/adversarial-reviewer.md`, `skills/start/agents/adversarial-reviewer.md`, `rubrics/external-tool-review-rubric.md`: the four severity bullet lines from the guide appear verbatim (extract them from the guide with `grep -E '^- \*\*(critical|major|minor|nit)\*\*:'` and `grep -qxF` each in the file), plus `Likelihood and mitigation never lower severity` and `Fill \`protects\` first`.
  - WARNING mapping: every `*.md` outside `docs/` and `.claude/` that contains `checks produce minor findings` also contains `unless the finding names what it breaks under Severity; then it is major` (one loop over `git ls-files '*.md'`). Update `:235` (CONTRACT_RUBRICS loop) to the new sentence.
  - Adversarial rubric, both agent copies and the external-tool rubric: contain `The Verdict cell is PASS or FAIL only` and `A qualifier` … `means FAIL`; the Required checks note contains `\`protects\` is the behaviour the change adds or fixes, on the sibling path`.
  - Adversarial rubric, both agent copies and the external-tool rubric: contain `The "Do not expand" list in the guide is applied only by the orchestrator, in the overengineering check (rule line 5)`.

- [ ] **Step 2: Run** the test — Expected: new assertions FAIL.

- [ ] **Step 3: Edit the three files.** Insert the guide's Severity block verbatim after each file's contract code block. Rubric: replace the `:146` note ("As with every blocker…") with the sibling-path `protects` sentence plus "An unhandled sibling path, a snippet that fails as written or a test that diverges from production is major."; under the DoD Verification table (rubric) and the agent's "exact format" DoD table (both copies) add: "The Verdict cell is PASS or FAIL only. A qualifier ("partly", "within one process", "with a gap") means FAIL, with a major finding that protects that item." Replace the WARNING mapping sentence in every file listed under Files with Task 1's (agents keep their `Rubric checks marked "BLOCKING if …" produce critical or major findings;` lead-in). Rubric, external-tool rubric (their "The reviewer reports; the orchestrator decides" bullet) and both agent copies (the "You report findings. The orchestrator, not you, decides" bullet at ~:103): add "The \"Do not expand\" list in the guide is applied only by the orchestrator, in the overengineering check (rule line 5). Do not rate a finding minor because it seems theoretical, an edge case or hardening." In the agent, put the Severity block under a `#### Severity` heading so it stays inside `### Finding Contract`. Put each DoD Verdict-cell note after the closing fence of the output template, not inside it. The external-tool rubric also gets the Verdict-cell note, after the closing fence of its output template (tested like the others). Insert the Severity block after the second (signal-field) code block of each contract section. In the external-tool rubric's mapping bullet, the tail "Style issues and non-critical concerns are minor or nit." becomes "Style issues are nit."

- [ ] **Step 4: Sync and run** `node lib/sync-resources.js --sync && <the .coverage-thresholds.json enforcement command>` — Expected: all PASS (existing `test-codex-models.sh:600` snippet assertion still PASS).

- [ ] **Step 5: Commit** `docs(review): carry the severity definitions into reviewer rubrics and agent (#161)`.

### Task 3: Run doc snippets before PASS (#151)

**Files:**
- Modify: `rubrics/adversarial-review-rubric.md` (Required checks table, "Doc shell snippets" row, line ~143)
- Modify: `skills/orchestrated-execution/SKILL.md` (Phase 2 VALIDATE orchestrator actions after step 5, ~line 283; reviewer spawn template after `## What to Review`, line 333; Transition rule 2 "VALIDATE → REVIEW" check list, ~:431)
- Modify: `agents/issue-orchestrator.md` (Phase 3.2 VALIDATE list, ~line 251-256; Adversarial Reviewer spawn template, ~line 301) and its twin `skills/start/agents/issue-orchestrator.md`; `antigravity/agents/metaswarm-issue-orchestrator.md` is regenerated by `--sync`
- Modify: `rubrics/external-tool-review-rubric.md` (one line: the snippet rule, read-only form: cite the `## Snippet runs` section of the spec; a snippet with no recorded run is a finding)
- Modify: `skills/external-tools/SKILL.md` (Review section, after the security-rubric paragraph ~:142): "When VALIDATE ran doc snippets, append a `## Snippet runs` section with its results (command, input, result) to the spec file; when no doc commands changed, append `## Snippet runs` with `none: no doc commands changed`." Mirrors of this skill, if any, regenerated
- Modify: `skills/orchestrated-execution/SKILL.md`, new paragraph after **Security work units** (~:368): "**External review.** When review is routed to external tools, append the Snippet runs to the spec file (see Review in `skills/external-tools/SKILL.md`)."
- Mirrors: rubric mirrors and the Antigravity agent (regenerated)
- Test: new section in `tests/agents/test-review-iteration-policy.sh`; the existing `tests/agents/test-codex-models.sh:600` assertions must stay green

- [ ] **Step 1: Write the failing tests.**
  - Rubric "Doc shell snippets" row contains: `any doc or runbook`, `a scratch copy of the real input`, `bash -n`, `placeholders filled in`, `states how each snippet was run`, `A snippet that was only read is a finding`, and `read-only` (the reviewer cites VALIDATE's runs).
  - The existing assertions (`^| Doc shell snippets | BLOCKING`, `fresh shell`, `separate blocks`) still hold.
  - Orchestrated-execution Phase 2 (`section` from `^### Phase 2: VALIDATE` to the next `###`) contains `Doc snippets` and `scratch copy` and `hand the results to the reviewer`; the reviewer spawn template contains `## Snippet runs`; Transition rule 2 (`between` with the fixed strings `2. **VALIDATE → REVIEW**` and `3. **REVIEW`; `between` matches fixed strings, not regexes) contains `Doc snippets`; the new **External review** paragraph sits between `**Security work units.**` and `**Phase 3 outcomes:**`.
  - `agents/issue-orchestrator.md` and its twin: the Phase 3.2 VALIDATE block contains `Doc snippets` and the Adversarial Reviewer spawn template contains `## Snippet runs`.
  - `rubrics/external-tool-review-rubric.md` contains `snippet with no recorded run is a finding`.
  - `skills/external-tools/SKILL.md` Review section contains `## Snippet runs` and `to the spec file`; orchestrated-execution contains `append the Snippet runs to the spec file`.
  - The reviewer spawn template Rules contain `Required check, doc snippets:`.

  - Phase 2 also contains `bash -n`; the spawn template contains `none: no doc commands changed`; the issue-orchestrator reviewer template (both copies) contains `Required check, doc snippets:`.

- [ ] **Step 2: Run** — Expected: new assertions FAIL.

- [ ] **Step 3: Edit.**
  - Rubric row: widen scope from "a skill, command or guide" to any doc or runbook a human will paste (project docs included). Each command is run before PASS: on a scratch copy of the real input when it reads one, otherwise `bash -n` with the placeholders filled in. The review states how each snippet was run. A snippet that was only read is a finding, not a pass. A read-only reviewer cites the orchestrator's VALIDATE runs; a snippet with no recorded run is a finding. Keep the existing self-contained-block rules and Why lines.
  - VALIDATE: add step 6 "Doc snippets": when the diff adds or edits commands in docs or runbooks a human will paste, run each one that reads a local input on a scratch copy of that input; check any that calls a service, sends a request or changes state outside the scratch copy with `bash -n` (placeholders filled) instead of running it. Record command, input, how it was run and the result, and hand the results to the reviewer. A snippet that fails, or does something other than what the doc says, is a VALIDATE failure; a command the doc says refuses must refuse.
  - issue-orchestrator (both copies): add `├── Doc snippets: run each changed doc command on a scratch copy (or bash -n); record results for the reviewer` to Phase 3.2 and a `## Snippet runs` section to its reviewer template. External-tool rubric: the read-only snippet line.
  - Transition rule 2: add `- Doc snippets run and recorded (when the diff changes doc commands)` to its check list.
  - Spawn template: add a `## Snippet runs` section (`${snippetRuns}` — the VALIDATE results, or "none: no doc commands changed") and a Rules line: "Required check, doc snippets: cite the Snippet runs for each changed doc command; a command with no recorded run is a finding." Same Rules line in the issue-orchestrator reviewer template (both copies).

- [ ] **Step 4: Sync and run** `node lib/sync-resources.js --sync && <the .coverage-thresholds.json enforcement command>` — Expected: all PASS.

- [ ] **Step 5: Commit** `docs(review): run doc and runbook snippets before PASS (#151)`.

---

## Verification (final)

- The `.coverage-thresholds.json` enforcement command (test loop + coverage gate + `sync-resources.js --check`) passes, with the installed plugin's `bin/` removed from PATH.
- PR: `bin/pr-comments-check.sh <PR>` passes before calling it ready.
- `git diff --stat main` lists only the files above and their mirrors, plus this plan and knowledge-base updates from `/self-reflect`.
- PR body: `Closes #151`, `Closes #161`; `### Follow-ups`: (1) #161 optional AC — re-run a sample of the old review pairs with the new rubric (filed as a linked issue if over a day); (2) `rubrics/code-review-rubric.md` maps a "minor bug" to minor in collaborative mode, align it with the Severity definitions; (3) plan- and design-gate reviewers pick up the Severity section through the guide; their own rubric contract copies (`rubrics/plan-review-rubric-adversarial.md:41-59`) do not repeat it — decide whether to; (4) `rubrics/security-implementation-rubric.md:30` ("Theoretical hardening … becomes a follow-up") reads as reviewer-applied deferral, reword to match; (5) the copied Severity text points to the Policy in `guides/delivery-scope.md`, which external reviewers are not sent; (6) copy the recovery-path tie-break into the rubric if reviewers miss it; (7) the minor findings from plan-review rounds not folded in; (8) the optional orchestrator re-read of minor findings from #161, left out by Clarify answer 1A (2026-12-20), filed as #163.
- PR body states that the guide change also applies to the plan and design gates, so their reviewers may block more often, that reviews may take more rounds (decision 1A), and that projects with generated agents keep the old reviewer prompt until they run `/update`.
