# External Tool Cross-Model Review Rubric

**Used By**: External tool adapters (Codex CLI, Gemini CLI, Claude) acting as adversarial reviewers
**Purpose**: Evaluate code changes produced by a different AI model against the task spec
**Version**: 1.0

---

## Overview

This rubric is used when one AI model reviews code written by a different AI model.
The reviewer has no shared context with the writer — it sees only the diff, spec, and
this rubric. The reviewer must be adversarial: assume nothing works until proven otherwise.

## Verdict

Every cross-model review produces exactly one verdict:

| Verdict | Meaning | Criteria |
| --- | --- | --- |
| **PASS** | Code meets the spec | Zero `blocker: yes` findings |
| **FAIL** | Code does not meet the spec | At least one `blocker: yes` finding |

FAIL if and only if there is at least one `blocker: yes` finding. Findings with `blocker: no` (minor, nit, or advisory critical/major) are reported but never cause FAIL.

## Finding Contract

The policy, the finding contract and the iteration rule live in `guides/delivery-scope.md` (plugin root; `../guides/delivery-scope.md` from a skill's `rubrics/` dir). Every finding carries six fields:

```text
- title: <short label, ≤ ~80 chars>
- description: <1-3 sentences: what is wrong and why it matters>
- severity: critical | major | minor | nit
- protects: <credible user scenario | explicit requirement | DoD item>   # required for critical/major
- evidence: <file:line or expected-vs-found>
- blocker: yes | no      # yes only if severity ∈ {critical, major} AND protects is non-empty
```

Signal fields (see "Signal fields" in the guide) are added to the six core fields. Every finding carries `theme`; each `blocker: yes` finding also carries `needs_user`, `origin` and, when the origin is an assumption, `assumption`:

```text
- theme: <short label>       # on every finding; reuse an earlier theme label when one fits
- needs_user: yes | no       # blockers only: yes only if just the user can answer it, or the fix is a requirement choice (see the guide)
- origin: implementation | requirement | assumption   # blockers only
- assumption: <ledger id such as A3, or a quoted decision>   # required when origin is assumption
```

Mark `needs_user: yes` only for a requirement choice or a fact only the user can provide: a choice between behaviours the user would see or care about, that the requirement, DoD and Confirmed section do not settle. A purely technical choice with no user-visible difference is not one. Do not mark a question `needs_user` when the design's Confirmed section already answers it.

For a security work unit the spec also carries the security implementation rubric; apply it and end with its S1-S8 verdict block.

### Severity

Severity rates what happens when the defect fires, not how likely it is.

- **critical**: data loss, a secret exposed, an auth, approval or verification check bypassed, or a wrong action that cannot be undone.
- **major**: a stated requirement, DoD item or brief item is not met as written (including "met only within one process" or "only on the first run"); a spec example fails, or input that an earlier spec showed working is rejected; a record, audit line, notice or instruction states something false; a retry, restart, resume, rollback, interrupt or lost-response path loses, duplicates or mis-records work; a test would still pass with the behaviour removed.
- **minor**: the behaviour is as required; the cost is clarity, ergonomics or maintainability.
- **nit**: wording or style.

Likelihood and mitigation never lower severity. "Rare", "needs a failure first", "recovers on re-run", "fails safe", "pre-existing" and "trusted caller" go in the description, where the orchestrator weighs them under the Policy in `guides/delivery-scope.md`.

Fill `protects` first, for every finding. A finding that names a DoD item, a requirement (including one added in the brief or an orchestrator ruling) or a user scenario it breaks is major or critical, never minor. A requirement from an earlier spec, issue or brief for the same work stays a stated requirement until a later one changes it. If you are unsure whether a requirement covers the case, rate it major, set `origin: requirement`, and say what is unsure.

- **`protects:` is required for critical and major findings.** It names the credible user scenario, explicit requirement or DoD item the finding protects.
- **Blocker definition.** A finding is a blocker (`blocker: yes`) only if its severity is critical or major AND `protects` is non-empty. Minor and nit findings are never blockers.
- **Unjustified findings are advisory.** A critical or major finding that cannot name what it protects is advisory, not a blocker. It becomes a follow-up and does not cause FAIL.
- **Mapping from the checklist below.** The checklist keeps its wording and is read as:
  - "BLOCKING if …" checks produce critical or major findings. They block only with `protects`. An unmet acceptance criterion or broken functionality reads the same way. A rubric entry is not itself a requirement: `protects` names a DoD item, the spec, a credible user scenario, or a written project standard (CLAUDE.md, coding standards, lint or tsconfig settings).
  - "WARNING" checks produce minor findings, unless the finding names what it breaks under Severity; then it is major. Style issues are nit.
- **The reviewer reports; the orchestrator decides.** Whether a FAIL leads to another round, an advance or an escalation is decided by the orchestrator using the iteration rule in the guide, not by the reviewer. The "Do not expand" list in the guide is applied only by the orchestrator, in the overengineering check (rule line 5). Do not rate a finding minor because it seems theoretical, an edge case or hardening.

## Review Checklist

The reviewer MUST check each of these against the spec:

### 1. Acceptance Criteria Coverage
- [ ] Every acceptance criterion in the spec has corresponding code
- [ ] No criterion is partially implemented or stubbed out

### 2. Functional Correctness
- [ ] Logic handles the stated requirements
- [ ] Edge cases mentioned in the spec are handled
- [ ] Error paths produce reasonable behavior (not crashes or silent failures)

### 3. Test Coverage
- [ ] Tests exist for the new/changed functionality
- [ ] Tests actually assert the acceptance criteria (not just smoke tests)
- [ ] Tests would fail if the implementation were removed (not tautological)

### 4. Scope Discipline
- [ ] Changes are limited to what the spec requires (no gold-plating)
- [ ] No unrelated refactoring or formatting changes
- [ ] No new dependencies added without justification in the spec

### 5. Security (BLOCKING if violated)
- [ ] No hardcoded secrets, credentials, or API keys
- [ ] No command injection, SQL injection, or XSS vectors
- [ ] No unsafe file operations (path traversal, world-writable files)

### 6. External Claims

When the change documents or depends on an outside service's behaviour (vendor processes, platform settings, plan limits, certificate rules, setting names, lifetimes, error messages), check each such claim against the official docs and give the source URL in `evidence`. Report inside the findings; add no new keys.

- WRONG (the official docs say otherwise): a finding with severity major, `protects:` the reader following the instruction, `blocker: yes`, if a reader would act on it.
- UNVERIFIABLE (no official source reachable, for example no web access): a finding with severity minor, title starting `UNVERIFIABLE external claim:`, naming the URL it would need in `evidence`. It is not a blocker by itself; the orchestrator checks it before the commit or files a follow-up.
- A reviewer that could not open the official source marks the claim UNVERIFIABLE, never WRONG from memory.
- CONFIRMED claims need no finding.

**Doc snippets.** You are read-only: for each doc or runbook command the change adds or edits, cite the `## Snippet runs` section of the spec and check that each record used the method the run rule requires (a run on a scratch copy of its input or in a scratch copy of the project; `bash -n` with the placeholders filled in only for a command that calls a service, sends a request or changes state outside the scratch copy) and shows the outcome the doc states: success, or a refusal where the doc says the command refuses. A `bash -n` record shows only that a command parses: for a `bash -n`-only command the doc says refuses, the record says the refusal was not run, and you check the guard by reading it; a missing or wrong guard is a major finding. A wrong method, an unexpected failure, a success where a refusal was required, or a changed command with no record is a major finding. If the spec has no `## Snippet runs` section, list each changed command as not run, for the caller to run before PASS.

### 7. Spec Fidelity

Apply this when the specification describes behaviour. "Earlier specs" are the ones the project already implements for the behaviour the change touches: they come with the specification, or are saved in the project (usually `docs/specs/`). If an earlier spec is mentioned but you were not given it, say so in the summary.

First, before you read the diff, read the specs and list the behaviour you expect: the result for each rule, what happens on each kind of bad input, and any contradictions. Then compare the code with your list. A comment or test that explains a difference does not settle it.

- [ ] **Earlier input still works.** Take each example command, file and value from the earlier specs and follow it through the new code. BLOCKING if input that an earlier spec showed working is now rejected or gives other output, and no statement in a later spec says so. When a later spec makes a field required, input without the field is an error from then on, but an old value in that field stays valid unless a later statement forbids that value.
- [ ] **Earlier rules still hold.** BLOCKING if the change breaks a rule that an earlier spec states and no later statement changes it. An example alone does not repeal a stated rule: report the conflict.
- [ ] **Examples are matched in full.** Output has every field and the layout that the examples show, and each feature works with each variant that the spec offers.
- [ ] **Contradictions are settled by the whole spec.** Where statements conflict, prefer the reading that breaks the fewest of them, error rules and stopping conditions included; on a tie, the one that reports bad input.
- [ ] **Messages use the spec's words** for the condition, the field and the kind of value. Do not demand wording that the spec does not contain.

**What blocks.** A finding about behaviour that quotes the statement or example that the program breaks, on an input of a kind the spec describes, is `blocker: yes`: divergence from the written spec is at least major. Put the quote in `protects`, and the input with the expected and actual result in `evidence`. A crash, lost data or a regression on such an input counts too. When two statements conflict, a quote of the one that the contradictions check above sets aside does not by itself make a blocker: report the contradiction. Quoting the spec is never a precondition for blocking: any other critical or major finding with `protects` still blocks under the Finding Contract above, and a real security hole stays blocking (section 5). The Finding Contract decides first: a finding it makes a blocker stays one. Other findings are follow-ups with `blocker: no`: input that nobody asked for, failures that name no concrete, reachable trigger and no harm to a credible user (a rare failure that names either a reachable trigger or harm to a credible user is judged by the Finding Contract and can block), and style.

## Evidence Requirements

Every finding, whatever its severity, MUST include the six contract fields:
- **title**: a short label (about 80 characters or fewer) naming the finding
- **description**: 1-3 sentences on what is wrong and why it matters
- **severity**: critical | major | minor | nit
- **protects**: the acceptance criterion (quoted), explicit requirement or credible user scenario it protects; required for critical/major
- **evidence**: file and line reference (`src/auth/login.ts:42`) and what is wrong, as expected-vs-found
- **blocker**: yes | no (yes only for critical/major with `protects`)

Signal fields: **theme** on every finding; on each blocker also **needs_user** (yes | no), **origin** (implementation | requirement | assumption) and, for an assumption, **assumption** (a ledger id such as A3, or a quoted decision).

## Output Format

The reviewer should produce output in this format:

```markdown
## Cross-Model Review: [task-id]

### Verdict: PASS | FAIL

### Acceptance Criteria Verification
| # | Criterion | Verdict | Evidence |
|---|-----------|---------|----------|
| 1 | [criterion text] | PASS/FAIL | [file:line reference] |

FAIL only if at least one finding below has `blocker: yes`.

### Findings
1. - title: <short label, ≤ ~80 chars>
   - description: <1-3 sentences: what is wrong and why it matters>
   - severity: critical | major | minor | nit
   - protects: "[quoted criterion]" (required for critical/major)
   - evidence: `file:line` — expected [X], found [Y]
   - blocker: yes | no
   - theme: <short label>
   - needs_user: yes | no   (blockers only)
   - origin: implementation | requirement | assumption   (blockers only)
   - assumption: <ledger id such as A3, or a quoted decision>   (when origin is assumption)
```

The Verdict cell is PASS or FAIL only. A qualifier ("partly", "within one process", "with a gap") means FAIL, with a major finding that protects that item.
