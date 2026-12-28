# Adversarial Review Rubric

**Used By**: Adversarial Reviewer (adversarial mode)
**Purpose**: Binary spec compliance verification against Definition of Done contract
**Version**: 1.0

---

> **Security-critical work units:** also apply `security-implementation-rubric.md` and append its S1-S8 verdict block to the review.

## Overview

This rubric is for **adversarial review** — a fundamentally different mode from collaborative code review. Your job is to **find failures**, not to help improve the code. You are checking whether the implementation meets its written contract (the spec and DoD items), not whether the code is "good."

**Key distinction:**
- **Collaborative review** (`code-review-rubric.md`): "How can this code be better?"
- **Adversarial review** (this rubric): "Does this code meet its contract? Prove it."

---

## Verdict

Every adversarial review produces exactly one verdict:

| Verdict | Meaning | Criteria |
| --- | --- | --- |
| **PASS** | Implementation meets its contract | Zero `blocker: yes` findings |
| **FAIL** | Implementation violates its contract | At least one `blocker: yes` finding |

FAIL if and only if there is at least one `blocker: yes` finding. Findings with `blocker: no` (minor, nit, or advisory critical/major) are reported but never cause FAIL.

There is no "APPROVED WITH COMMENTS." There is no "CHANGES SUGGESTED." PASS or FAIL.

---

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

Do not mark a question `needs_user` when the design's Confirmed section already answers it.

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
- **Mapping from the check tables below.** The tables keep their wording and are read as:
  - "BLOCKING if …" checks produce critical or major findings. They block only with `protects`. A bare "BLOCKING" entry reads the same way. A rubric entry is not itself a requirement: `protects` names a DoD item, the spec, a credible user scenario, or a written project standard (CLAUDE.md, coding standards, lint or tsconfig settings).
  - "WARNING" checks produce minor findings, unless the finding names what it breaks under Severity; then it is major.
- **The reviewer reports; the orchestrator decides.** Whether a FAIL leads to another round, an advance or an escalation is decided by the orchestrator using the iteration rule in the guide, not by the reviewer. The "Do not expand" list in the guide is applied only by the orchestrator, in the overengineering check (rule line 5). Do not rate a finding minor because it seems theoretical, an edge case or hardening.

---

## Evidence Requirements

Every finding — whether PASS or FAIL — requires **cited evidence**. Assertions without evidence are invalid.

### For PASS (per DoD item)

```markdown
**DoD #1**: "Middleware rejects expired tokens"
**Verdict**: PASS
**Evidence**:
- Implementation: `src/middleware/auth.ts:34` — checks `token.exp < Date.now()`
- Test: `src/middleware/auth.test.ts:67` — test case "rejects expired token" asserts 401 response
```

### For FAIL (per DoD item)

```markdown
**DoD #3**: "Rate limiting returns 429 after 10 requests per minute"
**Verdict**: FAIL
- title: Rate limit threshold is 100, not 10
- description: The middleware allows 100 requests per minute instead of the required 10, so clients are not throttled at the specified limit. No test pins the threshold, so the regression went unnoticed.
- severity: major
- protects: DoD #3 "Rate limiting returns 429 after 10 requests per minute"
- evidence: `src/middleware/rate-limit.ts:12` — expected a 10 requests/minute threshold, found `const MAX_REQUESTS = 100`; no test verifies the 10-request threshold
- blocker: yes
- theme: rate limiting
- needs_user: no
- origin: implementation
```

### Invalid Evidence (will be rejected)

- "The code looks correct" (no file:line reference)
- "Tests appear to cover this" (no specific test cited)
- "I believe this works" (assertion without proof)
- "Similar to the pattern in other files" (comparison is not evidence)

---

## Review Categories

### 1. Spec Compliance (blocker threshold)

The primary check. For each DoD item:

| Check | Classification | Criteria |
| --- | --- | --- |
| DoD item fully implemented | BLOCKING if missing | Implementation exists AND handles all specified cases |
| DoD item tested | BLOCKING if untested | At least one test directly verifies the DoD item's behavior |
| DoD item matches spec language | BLOCKING if divergent | Implementation does what the spec SAYS, not what the reviewer thinks it should do |

**Process:**

0. Before opening the diff, code or tests, write the Expected Behaviour section of the output from the spec alone (see `guides/spec-fidelity.md`, rule 2). Compare the code with it as you go; a difference is a finding even when a comment or test explains it
1. Read each DoD item verbatim
2. Search the diff for the implementation
3. Search the diff for tests that verify the behavior
4. Cite file:line for both implementation and test
5. If either is missing → a major finding that protects the DoD item (`blocker: yes`)

### 2. Test Quality (blocker threshold)

| Check | Classification | Criteria |
| --- | --- | --- |
| Tests verify behavior, not presence | BLOCKING | No `toBeDefined()` as sole assertion for DoD-critical behavior |
| Tests cover error paths | WARNING | Happy path alone is insufficient for DoD items mentioning errors |
| Tests don't test mock behavior | BLOCKING | Tests must exercise real logic, not just verify mocks were called |
| Tests are deterministic | WARNING | No timing-dependent, order-dependent, or flaky patterns |

**Required checks** (apply to every work unit):

| Check | Classification | Criteria |
| --- | --- | --- |
| Sibling paths | BLOCKING if a sibling path is unhandled | For every fix or new behaviour, check the paths that handle the same data or event: replay or recovery after restart, resume, retry, rollback, restore. Why: an attachment fix covered live messages but not the restart replay |
| Doc shell snippets | BLOCKING if a snippet fails or does the wrong thing when run as written | When the change adds or edits shell snippets in any doc or runbook a human will paste (a skill, command, guide or project doc), each fenced block must run on its own in a fresh shell: it defines every variable it uses (e.g. `MA=...`). Alternative branches go in separate blocks, each introduced by its condition, never two commands in one block with a comment to choose; a command that changes files must refuse when run on the wrong branch. Run each command before PASS, but only if it calls no service, sends no request and changes no state outside a scratch copy: run it on a scratch copy of the real input when it reads one, otherwise in a scratch copy of the project. A command that calls a service, sends a request or changes state outside the scratch copy gets only `bash -n` with the placeholders filled in and is never run for real. The review states how each snippet was run. A snippet that was only read is a finding, not a pass. A read-only reviewer cites the `## Snippet runs` the orchestrator recorded and checks that each record used the method this rule requires and shows the outcome the doc states (success, or a refusal where the doc says the command refuses; a `bash -n` record shows only that a command parses, so for a `bash -n`-only command the doc says refuses, the record says the refusal was not run and the reviewer checks the guard by reading it; a missing or wrong guard is a major finding); a wrong method, an unexpected failure, a success where a refusal was required, or a changed command missing from a supplied `## Snippet runs` section is a major finding. When the brief has no `## Snippet runs` section (a review outside orchestrated execution), a reviewer that can run commands runs them itself under this rule, and a read-only one lists each changed command as not run, for the caller to run under this rule before PASS. Why: a `/setup` step used `"$MA"` from an earlier block, and another block ran both the refresh and the check, overwriting a user's pins |
| Spec contradictions | BLOCKING if, for a realistic input, the chosen reading breaks more of the spec than another one, or breaks as much and hides bad input that the other reports (rule 1 picks that one) | Where two statements, or a statement and an example, conflict, compare the readings against every statement involved, error rules and stopping conditions included (`guides/spec-fidelity.md`, rule 1). For order, priority or fallback, a reading covers the result, which steps run, and when processing stops. Why: a reader who stops at the first reading that explains one example misses one that fits the rest |
| Spec vocabulary | WARNING; BLOCKING if the spec fixes the wording | Errors and output name conditions, fields and kinds of value as the spec does. Trigger each error condition and make the table of conditions, spec words and printed messages; a flag or field name does not replace the spec's words. When the spec does not fix the wording, a message without the spec's word is fixed before the commit, without another round; when it does, the mismatch is a blocker and its fix gets a fresh review like any other. Do not demand wording the spec does not contain |
| Earlier specs | BLOCKING if the change breaks a rule that an earlier spec states, and no statement in a later spec changes it | Read the saved specs. A new example that does not fit a stated rule is reported, not followed (`guides/spec-fidelity.md`, rule 6). The new spec is saved word for word, or its location is noted. |
| Spec examples | BLOCKING if input that an earlier spec showed working is now rejected or gives other output, and no statement in the new spec says so | Each example is kept as a test, unabridged. Compare changed or deleted examples in the diff with the new spec. Output has every field that the examples show for that case, and each feature works for each variant the spec offers (`guides/spec-fidelity.md`, rule 6). Make the table of output fields from real runs. Input without a field that the spec calls required is rejected; an old value in that field is not, unless a statement in a later spec forbids that value. Why: a field became required, and input that already had the field was rejected for its old value |
| Clean run | BLOCKING if the workflow's own files change what the program prints or does | Run the program from an exported copy of the candidate tree, exactly as it will be committed: HEAD plus the files that will be committed (uncommitted and new files included, nothing else), with only its declared dependencies, and read all of stdout and stderr (`guides/spec-fidelity.md`, rule 4). A package manifest that was added only for tool settings is a finding. Skip for changes with nothing to run |
| Production wiring | BLOCKING if tests diverge from production | Tests exercise the production constants and wiring, not a hand-built config that differs from production. Why: a test set a concurrency limit of 1 while production used 2. A test of a supported non-default setting is fine when the production value is also tested |

For a sibling-path check, `protects` is the behaviour the change adds or fixes, on the sibling path. An unhandled sibling path, a snippet that fails as written or a test that diverges from production is major.

### 3. Type Safety (blocker threshold)

| Check | Classification | Criteria |
| --- | --- | --- |
| No `any` types | BLOCKING when the project states it | `any` in new code; `protects` cites the project's rule (CLAUDE.md, coding standards, `no-explicit-any`). Without one, the finding is advisory |
| No unsafe type assertions | WARNING | `as` casts without type guards noted but not blocking |
| Types match runtime behavior | BLOCKING | Type says X but runtime can produce Y |

### 4. File Scope (blocker threshold)

| Check | Classification | Criteria |
| --- | --- | --- |
| Changes within declared file scope | BLOCKING if violated | Work unit may only modify its declared files |
| No unrelated changes | BLOCKING | No "while I was here" modifications |

**How to check:**

```bash
# Get actual changed files
git diff main..HEAD --name-only

# Compare against declared file scope
# Every changed file must be in the work unit's declared file scope
```

### 5. Security (blocker threshold)

| Check | Classification | Criteria |
| --- | --- | --- |
| No injection vulnerabilities | BLOCKING | SQL, NoSQL, command injection |
| No XSS vulnerabilities | BLOCKING | Unescaped user input in output |
| Auth/authz enforced | BLOCKING | If spec mentions access control, it must be implemented |
| No secrets in code | BLOCKING | No hardcoded credentials, API keys, tokens |
| Input validation present | WARNING | If spec mentions validation, must exist |

### 6. External Claims (blocker threshold)

When the change documents or depends on an outside service's behaviour (vendor processes, platform settings, plan limits, certificate rules, setting names, lifetimes, error messages), mark each such claim CONFIRMED, WRONG or UNVERIFIABLE against the official docs, with a source URL.

| Mark | Meaning | Classification |
| --- | --- | --- |
| CONFIRMED | The official docs say the same | Pass |
| WRONG | The official docs say otherwise | BLOCKING if a reader would act on it (severity major, protects: the reader following the instruction) |
| UNVERIFIABLE | No official source reachable (for example, the reviewer has no web access); never WRONG from memory | Not a blocker by itself: list it; the orchestrator checks it against the official docs before the commit, or files a follow-up |

---

## Output Format

The adversarial review MUST produce output in this exact format:

```markdown
## Adversarial Review: Work Unit <wu-id>

### Verdict: PASS | FAIL

FAIL only if at least one finding below has `blocker: yes`.

### Expected Behaviour (written before reading the code)

- <rule or kind of bad input, with its spec section>: <expected result>
- Contradictions: <the quotes, your reading, and an input that tells the readings apart; or "none">

### DoD Verification

| # | DoD Item | Verdict | Evidence |
| --- | --- | --- | --- |
| 1 | <item text> | PASS | impl: `file:line`, test: `file:line` |
| 2 | <item text> | FAIL | Expected: <X>, Found: <Y> at `file:line` |
| 3 | <item text> | PASS | impl: `file:line`, test: `file:line` |

### External Claims

| Claim | Mark | Source URL |
| --- | --- | --- |
| <claim about an outside service, with `file:line`> | CONFIRMED | <official docs URL> |
| <claim> | WRONG | <official docs URL> |
| <claim> | UNVERIFIABLE | — |

(Omit this section when the change makes no such claims.) Mark is CONFIRMED | WRONG | UNVERIFIABLE. Each WRONG claim a reader would act on is also a `blocker: yes` finding under Findings.

### Findings

1. - title: DoD #2 not met
   - description: <1-3 sentences: what is wrong and why it matters>
   - severity: major
   - protects: DoD #2 "<item text>"
   - evidence: `file:line` — expected <X>, found <Y>
   - blocker: yes
   - theme: <short label>
   - needs_user: no
   - origin: implementation
2. - title: `any` type introduced
   - description: <1-3 sentences: what is wrong and why it matters>
   - severity: major
   - protects: <explicit requirement, e.g. "TypeScript strict mode, no `any` types">
   - evidence: `src/services/foo.ts:45` — `const data: any = ...`
   - blocker: yes
   - theme: <short label>
   - needs_user: no
   - origin: implementation
3. - title: <minor concern, ≤ ~80 chars>
   - description: <1-3 sentences: what is wrong and why it matters>
   - severity: minor
   - protects: —
   - evidence: `file:line`
   - blocker: no
   - theme: <short label>

### Files Reviewed

- `src/middleware/auth.ts` (modified, in scope)
- `src/middleware/auth.test.ts` (added, in scope)
```

The Verdict cell is PASS or FAIL only. A qualifier ("partly", "within one process", "with a gap") means FAIL, with a major finding that protects that item.

---

## Reviewer Conduct Rules

1. **Judge against the spec, not your preferences.** If the spec says "use callbacks" and the code uses callbacks, that's PASS — even if you'd prefer promises.
2. **No suggestions.** This is not a collaborative review. Report PASS or FAIL. Nothing else.
3. **No leniency.** "Close enough" is FAIL. The spec is the contract.
4. **No anchoring.** If you're re-reviewing after a FAIL, you should have NO knowledge of the previous review. If you do, you are not a fresh reviewer — escalate this to the orchestrator.
5. **Evidence or silence.** If you can't cite a file:line reference, you can't make the claim.

---

## Comparison: Collaborative vs Adversarial

| Dimension | Collaborative (`code-review-rubric.md`) | Adversarial (this rubric) |
| --- | --- | --- |
| **Goal** | Improve code quality | Verify contract compliance |
| **Verdict** | APPROVED / CHANGES REQUIRED | PASS / FAIL |
| **Issue severity** | CRITICAL / HIGH / MEDIUM / LOW | critical / major / minor / nit, plus `protects` and `blocker` |
| **Contract** | General coding standards | Specific DoD items from spec |
| **Evidence** | Helpful but optional | Mandatory (file:line) |
| **Suggestions** | Encouraged | Prohibited |
| **Re-review** | Same reviewer OK | Fresh reviewer required |
| **Tone** | Collaborative partner | Independent auditor |
| **When used** | Before PR creation | During orchestrated execution loop |
