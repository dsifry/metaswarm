# Codex Model Pins Implementation Plan

> **For agentic workers:** execute with the method the user chooses (metaswarm orchestrated execution, subagent-driven development or inline). Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Stop shipping and silently applying a stale Codex model: the template carries current tiered names, `/setup` refreshes them from Codex's own model list, the adapter reports the user's configured model, and `/update` and `/metaswarm:status` warn about stale pins.

**Architecture:** Three new `bin/metaswarm-agents.sh` subcommands (`codex-models`, `refresh-codex`, `stale-codex`) read `${CODEX_HOME:-$HOME/.codex}/models_cache.json` with `jq` and edit only `codex:` values in `.metaswarm/models.yaml`. `codex.sh` derives its reported default from `config.toml`. Skill docs call the subcommands.

**Tech Stack:** Bash 3.2-compatible shell, `jq`, behavioural shell tests under `tests/agents/`.

**Spec:** GitHub issue #136 ("Confirmed design" and "Acceptance criteria"); BEADS epic `ms-8vs`.

## Global Constraints

- Edit only sources; regenerate mirrors under `skills/` with `node lib/sync-resources.js --sync`. Never hand-edit mirrors.
- Bash 3.2 compatible: no associative arrays, no `mapfile`.
- Strong tier roles (exact): `design-reviewer plan-reviewer deep-researcher supercoder debugger security-coder adversarial-reviewer`. Everyday tier roles (exact): `coder mechanical-coder`.
- Template names: strong `gpt-6.2-astra`, everyday `gpt-6.2-sol`. `bin/metaswarm-agents.sh` holds them as `CODEX_TEMPLATE_STRONG` / `CODEX_TEMPLATE_EVERYDAY`, the per-tier fallback when Codex's model list has no pick for a tier; a test keeps them equal to `templates/models.yaml`.
- Cache path `${CODEX_HOME:-$HOME/.codex}/models_cache.json`; config path `${CODEX_HOME:-$HOME/.codex}/config.toml`.
- Only models with `visibility == "list"` and `supported_in_api == true` count for tier selection, ordered by ascending `priority`.
- Never rewrite `.metaswarm/models.yaml` from `/update` or `/metaswarm:status` without the user's choice.
- In `skills/status/SKILL.md`, `skills/setup/SKILL.md` and `commands/update.md`, every line that names `metaswarm-agents.sh` must also contain `command -v metaswarm-agents.sh` (enforced by `tests/agents/test-generate-agents.sh:204-208`); call the subcommands as `"$MA" <subcommand>`.
- Done means the `.coverage-thresholds.json` enforcement command passes (it runs every `tests/*/test-*.sh`, the Node coverage gate and `node lib/sync-resources.js --check`).

## Review Focus

1. **A hand-edited `models.yaml`** (quoted values, trailing `# comments` on `codex:` lines, extra roles with codex keys, blank lines) → refresh changes only the tiered `codex:` values and keeps every other byte. Test in Task 1.
2. **A cache from a newer or older Codex client** (model entries missing `description`, `priority` or `visibility`; `models` not an array) → no crash, no `jq:` error text; `codex-models` exits 1 with a reason, refresh falls back to the template names per tier, and `stale-codex` runs only its cache-free check. Test in Task 1.
3. **`config.toml` with `model` only inside a table** (`[profiles.fast]`) or single-quoted → the reported default is the top-level value or `codex-default`, never a profile's model. Test in Task 2.
4. **A deliberate, current, non-template pin** (e.g. `gpt-6.1-sol` on coder) → `stale-codex` is silent unless the cache marks it Legacy/Previous generation or it is absent from the cache. Test in Task 1.
5. **No `jq` on PATH** → `codex-models` exits 1 with `jq not found`; `refresh-codex` uses the template names and says why; `stale-codex` still flags `gpt-5.3-codex`; `/setup` continues. Test in Task 1.

## Refinements from plan review round 2 (non-blocking; apply in the named task)

- **Task 1:** "usable list" for `stale-codex` means `codex-models` exits 0; otherwise only the retired check runs. Print the stderr `checked only for the retired default` note only when a cache file exists but is unusable; with no cache file at all (no Codex installed) say nothing extra. Test: `some-pin`, no cache → exit 0 with empty stderr; `some-pin` with the odd-shape cache → exit 0.
- **Task 1:** in the jq selection, keep only entries whose `.priority` is a number before `sort_by(.priority)` (a missing priority must not become the everyday pick). Add an odd-shape entry without `priority` to the fixture.
- **Task 1:** write the temp file next to the target (`mktemp "$MS_CONFIG.XXXXXX"`) and keep the original file mode, then `mv`.
- **Task 1:** add Step 4b, `node lib/sync-resources.js --sync`, and stage `skills/setup/bin/metaswarm-agents.sh` in the Task 1 commit, because `bin/` is mirrored.
- **Task 2:** match only `^model[[:space:]]*=` (never `model_reasoning_effort`, `model_provider` or other `model_*` keys). Tests: `model_reasoning_effort = "high"` before `model = "x"` gives `x`; the no-space form `model="ns"` gives `ns`. Skip the `chmod 000` case when `id -u` is 0. Also assert the `review` JSON `model` equals the config model, with a fake `codex` on PATH.
- **Task 2:** `skills/external-tools/SKILL.md` keeps the phrase "no longer read" (checked by `test-adapter-models.sh:125-133`), and notes that the reported default ignores a top-level `profile =` selection. Update the `DEFAULT_MODEL` comments in `skills/external-tools/adapters/_common.sh:84,141` to say "the adapter's default (Codex: from config.toml)".
- **Task 3:** the docs describe the old pin as "the retired template default" and never name the slug, so the repo-wide guard needs no new exclusions. In `/setup`, when `.metaswarm/models.yaml` already exists, run `"$MA" stale-codex` and on exit 1 point the user to `/update`. In the update and status decision requests, option C (delete the `codex:` lines) is an addition the user did not ask for; keep it, because it matches the user's "don't hardcode" intent, and mark A as recommended.
- **Task 3 CHANGELOG:** the Upgrading note says that existing projects keep their old pins until the user accepts the refresh offered by `/update` or `/metaswarm:status`. It also says no Codex model is priced in `estimate-cost.sh` any more (it reports `estimated_usd: null`), and that projects holding an older copied `bin/estimate-cost.sh` should delete it and re-run `/setup` to get the new one.

---

### Task 1: Codex model subcommands in `metaswarm-agents.sh`

**Files:**
- Modify: `bin/metaswarm-agents.sh` (header comment, new functions, `main` dispatch and usage line)
- Create: `tests/agents/test-codex-models.sh`
- Create: `tests/agents/fixtures/codex-models-cache.json`, `tests/agents/fixtures/codex-models-cache-oddshape.json`, `tests/agents/fixtures/codex-models-oldtemplate.yaml`, `tests/agents/fixtures/codex-models-handedited.yaml` (a cache with no "most capable" description and the `{"models":"x"}` cache are written inline by the test)

**Interfaces:**
- Produces:
  - `CODEX_STRONG_ROLES`, `CODEX_EVERYDAY_ROLES` (space-separated, values from Global Constraints).
  - `CODEX_TEMPLATE_STRONG=gpt-6.2-astra`, `CODEX_TEMPLATE_EVERYDAY=gpt-6.2-sol`.
  - `metaswarm-agents.sh codex-models` (kept public as the debugging and test seam for tier selection) → stdout lines `strong <slug>` and/or `everyday <slug>`, each only if found. Exit 0 when at least one tier is found; a missing tier adds a stderr line (`no model described "most capable"`). Exit 1 with no stdout when the list is unusable, stderr naming why: `no Codex model cache at <path>`, `jq not found`, `cannot read Codex model cache`, or `no listed Codex models`.
  - `metaswarm-agents.sh refresh-codex` → per tier, the new value is the `codex-models` pick, else the template constant. For each tiered role that already has a `codex:` line, replace only its value. Print `strong: <slug> (from Codex's model list)` or `strong: <slug> (metaswarm template: <reason>)`, the same for everyday, then `roles.<role>.codex: <old> -> <new>` per change or `Codex models already current`. Exit 0. No `models.yaml` → `no models.yaml — nothing to refresh`, exit 0. Syntax error → exit 2 (via `parse_models`), file untouched. Writes via temp file + `mv`. Roles outside the two tiers and roles without a `codex:` line are never touched.
  - `metaswarm-agents.sh stale-codex` → one line per stale pin across all roles, `roles.<role>.codex: <model> — <reason>`, exit 1; else `Codex pins are current`, exit 0. The first matching reason wins, in this order: `retired metaswarm template default` (slug `gpt-5.3-codex`, needs no list); `marked legacy in Codex's model list` (description starts with `Legacy` or `Previous generation`); `not in Codex's model list` (list usable, slug absent from every entry). When the list is unusable, only the first check runs and stderr says `Codex model list unavailable (<reason>); checked only for the retired default`. No `models.yaml` → `no models.yaml`, exit 0.

- [ ] **Step 1: Write fixtures.** `codex-models-cache.json`: `{"models":[...]}` with, in priority order, `new-sol` (p1, list, "Fast, go-to model…"), `new-astra` (p2, list, "Our most capable model…"), `hidden-fast` (p0, hide), `old-sol` (p5, list, "Previous generation model…"), `older-sol` (p7, list, "Legacy model…"), `noapi` (p0, list, `supported_in_api: false`). `codex-models-cache-oddshape.json`: one entry with only `slug`, plus `{"models": "x"}` variant written inline by the test. `codex-models-oldtemplate.yaml`: a frozen copy of today's `templates/models.yaml` (9 `gpt-5.3-codex` pins), so these tests don't change when Task 2 edits the live template. `codex-models-handedited.yaml`: the old template with quoted `codex: "gpt-5.3-codex"` on coder, `codex: gpt-5.3-codex  # pinned` on debugger, a `planner` role with `codex: keep-me`, and blank lines.

- [ ] **Step 2: Write the failing tests** in `test-codex-models.sh` (same harness style as `test-adapter-models.sh`: `pass`/`fail`, `DONE` trap, temp git project, `CODEX_HOME` pointed at a temp dir):
  - `codex-models` with the fixture → exactly `strong new-astra` and `everyday new-sol`, exit 0.
  - Cache with listed models but none described "most capable" → stdout only `everyday new-sol`, exit 0, stderr `no model described "most capable"`; `refresh-codex` then sets everyday roles to `new-sol`, strong roles to `gpt-6.2-astra`, and prints `strong: gpt-6.2-astra (metaswarm template: no model described "most capable")`.
  - No cache file → exit 1, stderr contains `no Codex model cache`.
  - `{"models":"x"}` and the odd-shape fixture → exit 1, no stdout, no `jq:` error text on stderr.
  - PATH without `jq` (a temp `bin` holding symlinks to `bash git sed grep awk wc tr head cut mktemp mv cat cmp dirname basename rm shasum` and nothing else; `CLAUDE_PLUGIN_ROOT` set) → `codex-models` exit 1 with `jq not found`; `refresh-codex` sets the template names; `stale-codex` on the old template still exits 1 with the retired reason.
  - `refresh-codex` on the old-template copy → 7 strong roles read `new-astra`, coder and mechanical-coder read `new-sol` (assert with `resolve <role> codex`); `claude:`/`gemini:` values unchanged.
  - `refresh-codex` on `codex-models-handedited.yaml` → `diff` against the original shows only the changed codex values; the `# pinned` comment survives; `planner` keeps `keep-me`; quoted value becomes unquoted new slug or keeps its quotes (either, but `resolve coder codex` = `new-sol`).
  - `refresh-codex` without cache on the old-template copy → exit 0; tiered roles get `gpt-6.2-astra`/`gpt-6.2-sol`; output names `metaswarm template: no Codex model cache`. On a copy that already has the template names → `Codex models already current`, file byte-identical.
  - `refresh-codex` twice with the cache → second run prints `Codex models already current`.
  - `refresh-codex` on a file with a syntax error → exit 2, file byte-identical.
  - `stale-codex`: old template, no cache → exit 1, exactly 9 lines, all `retired metaswarm template default`, plus the stderr `checked only for the retired default` note; same with the cache → still 9 retired lines (retired wins over `not in Codex's model list`). Pins `old-sol` and `older-sol` → `marked legacy`; `gone-model` → `not in Codex's model list`; `new-sol`, `new-astra` and a current non-template pin (`hidden-fast`) → exit 0 `Codex pins are current`. A current non-template pin (`some-pin`) with no cache, or with the malformed cache → exit 0 (no list, so only the retired check runs).

- [ ] **Step 3: Run** `bash tests/agents/test-codex-models.sh` — expect FAIL (`usage:` exit 64 for the new subcommands).

- [ ] **Step 4: Implement** the template constants and the three subcommands in `bin/metaswarm-agents.sh`. Use one `jq` program for tier selection: filter listed + API-supported entries, `sort_by(.priority)`, everyday = first `.slug`, strong = first whose `(.description // "")` matches `test("most capable"; "i")`; guard with `(.models | type) == "array"` and `.slug | type == "string"`. Rewrite with `awk` tracking the current level-1 role under `roles:` and substituting only the value token on `codex:` lines (preserve leading spaces and any ` # comment`). Stay with POSIX/BSD awk (no `gensub`). Update the header comment and the usage string: `generate [--force] | check | clean | resolve <role> [claude|codex|gemini] | codex-models | refresh-codex | stale-codex`.

- [ ] **Step 5: Run** `bash tests/agents/test-codex-models.sh` and `bash tests/agents/test-generate-agents.sh` — expect PASS.

- [ ] **Step 6: Commit** `feat(models): read Codex's model list to refresh and check Codex pins (#136)`.

### Task 2: Template, adapter default, cost script, docs and repo-wide guard

**Files:**
- Modify: `templates/models.yaml`, `skills/external-tools/adapters/codex.sh:26`, `bin/estimate-cost.sh`, `bin/external-tools-verify.sh:95`, `skills/external-tools/SKILL.md:55,77`, `templates/external-tools-setup.md:223`
- Modify tests: `tests/agents/test-coder-tiers.sh:60,64`, `tests/agents/test-adapter-models.sh:47,140,151`, `tests/agents/test-generate-agents.sh:185,199,212-238`, `tests/agents/fixtures/models.yaml:5`
- Extend: `tests/agents/test-codex-models.sh` (guard + estimate-cost cases)
- Regenerate mirrors: `node lib/sync-resources.js --sync`

**Interfaces:**
- Consumes: `CODEX_STRONG_ROLES`, `CODEX_EVERYDAY_ROLES` (Task 1).
- Produces: `codex_config_model` (in `codex.sh`): prints the top-level `model` from `${CODEX_HOME:-$HOME/.codex}/config.toml` (before the first `[table]`, double- or single-quoted), else `codex-default`. `DEFAULT_MODEL="$(codex_config_model)"`.

- [ ] **Step 1: Write the failing tests.**
  - `test-codex-models.sh`: sourcing `bin/metaswarm-agents.sh`, `CODEX_TEMPLATE_STRONG`/`CODEX_TEMPLATE_EVERYDAY` equal what `resolve supercoder codex` / `resolve coder codex` return for a project holding the live `templates/models.yaml`.
  - `test-coder-tiers.sh`: for every role in the strong list, `resolve <role> codex` = `gpt-6.2-astra`; for coder and mechanical-coder = `gpt-6.2-sol`.
  - `test-adapter-models.sh`: export `CODEX_HOME` to a temp dir whose `config.toml` holds `model = "codex-config-test"` above a `[profiles.fast]` table with `model = "profile-model"`; codex `DEF` becomes `codex-config-test`. New cases: no `config.toml` → `codex-default`; an unreadable `config.toml` (`chmod 000`) → `codex-default`, exit 0; single-quoted `model = 'sq-model'` → `sq-model`; `model = "tc-model"   # note` with surrounding spaces → `tc-model`; `model` only inside `[profiles.fast]` → `codex-default`. With a fake `codex` on PATH and no role, `implement` passes no `-m` and its JSON `model` is the config model. The existing "no `-m` when unconfigured" check keeps passing.
  - `test-generate-agents.sh` and `fixtures/models.yaml`: replace `gpt-5.3-codex` test values with `gpt-6.2-sol` (they test YAML quoting, not the model).
  - `test-codex-models.sh`: `estimate-cost.sh --model some-unknown --input-tokens 10 --output-tokens 10` exits 0, stdout is valid JSON with `"estimated_usd": null` and a `note` of `no pricing for some-unknown`; `--model gemini-pro` still prices. Guard: `git grep -l 'gpt-5\.3-codex'` over tracked files, excluding `CHANGELOG.md`, `docs/plans/`, `.beads/`, `bin/metaswarm-agents.sh`, `skills/setup/bin/metaswarm-agents.sh`, `tests/agents/test-codex-models.sh`, `tests/agents/fixtures/codex-models-oldtemplate.yaml`, `tests/agents/fixtures/codex-models-handedited.yaml`, returns nothing.

- [ ] **Step 2: Run** the four test files — expect FAIL.

- [ ] **Step 3: Implement.**
  - `templates/models.yaml`: strong roles `codex: gpt-6.2-astra`, everyday roles `codex: gpt-6.2-sol`; a comment above `roles:` saying `/setup` refreshes `codex:` values from Codex's model list, `/update` warns about stale ones, and deleting a `codex:` line lets `~/.codex/config.toml` choose.
  - `codex.sh`: add `codex_config_model`, set `DEFAULT_MODEL` from it; `-m` behaviour unchanged. The script runs under `set -euo pipefail`, so the function must always return 0 (no bare `grep` that can fail as its last command).
  - `estimate-cost.sh`: drop the `gpt-5.3-codex` case; unknown model → JSON with `estimated_usd: null`, `note`, exit 0 (keep `gemini-pro` for PR 2).
  - `external-tools-verify.sh:95`: use `codex-default` as the sample model.
  - Docs: `skills/external-tools/SKILL.md` lines 55 and 77 say the Codex default is the model in `~/.codex/config.toml` (no `-m` is passed), reported as `codex-default` when unset; `templates/external-tools-setup.md:223` sample shows `"model": "gpt-6.2-astra"`.
  - Run `node lib/sync-resources.js --sync`.

- [ ] **Step 4: Run** the four test files and `node lib/sync-resources.js --check` — expect PASS.

- [ ] **Step 5: Commit** `fix(models): ship current Codex tiers and report the user's Codex default (#136)`.

### Task 3: Wire `/setup`, `/update` and `/metaswarm:status`; CHANGELOG

**Files:**
- Modify: `skills/setup/SKILL.md:284-296`, `commands/update.md:22`, `skills/status/SKILL.md:117-129`, `CHANGELOG.md` (Unreleased)
- Extend: `tests/agents/test-codex-models.sh` (doc wiring assertions)

**Interfaces:**
- Consumes: `refresh-codex`, `stale-codex` and their exit codes (Task 1).

- [ ] **Step 1: Write the failing doc assertions** in `test-codex-models.sh`:
  - `skills/setup/SKILL.md` runs `"$MA" refresh-codex` right after copying the template (same step, before `generate`), shows its tier lines to the user, and says an existing `.metaswarm/models.yaml` is never refreshed by `/setup`: stale pins there are handled by `/update`.
  - `commands/update.md` runs `"$MA" stale-codex` after `generate`; on exit 1 it shows the lines and asks one decision request: A refresh (runs `"$MA" refresh-codex`, recommended), B keep the current pins, C delete the listed `codex:` lines so `~/.codex/config.toml` chooses. It states it never rewrites `models.yaml` without the choice.
  - `skills/status/SKILL.md` section 11 runs `"$MA" stale-codex`; on exit 1 it reports the lines and offers the same decision request as `/update` (same three options, same no-silent-rewrite statement).
  - The three docs pass `test-generate-agents.sh` Test 14 (every `metaswarm-agents.sh` line also contains `command -v metaswarm-agents.sh`).
  - `CHANGELOG.md` Unreleased has a `### Fixed` entry naming `gpt-5.3-codex` and `#136`, and an Upgrading note telling existing projects to run `/update` (or `metaswarm-agents.sh refresh-codex`).

- [ ] **Step 2: Run** `bash tests/agents/test-codex-models.sh` — expect FAIL.

- [ ] **Step 3: Implement** the doc changes, then `node lib/sync-resources.js --sync`.

- [ ] **Step 4: Run** the full enforcement command from `.coverage-thresholds.json` — expect PASS.

- [ ] **Step 5: Commit** `docs(setup): refresh Codex pins on setup, warn on stale pins in update and status (#136)`.
