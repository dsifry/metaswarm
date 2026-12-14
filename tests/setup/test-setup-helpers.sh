#!/usr/bin/env bash
# tests/setup/test-setup-helpers.sh
# #137 T16: /setup offers helpers by installed CLI (not project size), checks codex sign-in,
# and ends with one harness summary line. Pins skills/setup/SKILL.md and docs/harnesses.md.
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
PASS=0; FAIL=0; DONE=0
trap '[ "$DONE" = 1 ] || { echo "ABORTED before summary" >&2; exit 1; }' EXIT
check() { if [ "$2" -eq 0 ]; then PASS=$((PASS + 1)); echo "  PASS: $1"; else FAIL=$((FAIL + 1)); echo "  FAIL: $1"; fi; }
S="$ROOT/skills/setup/SKILL.md"
G="$ROOT/docs/harnesses.md"

q="$(grep -F '**External AI tools**' "$S")"
printf '%s' "$q" | grep -qi 'non-trivial'; [ $? -ne 0 ]; check "external-tools question has no project-size condition" $?
printf '%s' "$q" | grep -qi 'regardless of project size'; check "question is asked regardless of project size" $?
printf '%s' "$q" | grep -qi "don't ask\|do not ask\|not ask"; check "question skipped when no helper CLI is installed" $?
s3="$(grep -E '^3\. `codex`' "$S")"
printf '%s' "$s3" | grep -qF 'codex.sh" health'; check "5.1 step 3 checks codex sign-in with codex.sh health" $?
printf '%s' "$s3" | grep -qE '(exits 0|`codex login status` exits)'; [ $? -ne 0 ]; check "5.1 step 3 has no bare codex login status condition" $?
grep -qF "You're running with" "$S"; check "SKILL.md has the harness summary line" $?
grep -qF 'harness' <(sed -n '/^## Phase 6/,/^## Missing Setup/p' "$S"); check "summary line is in Phase 6" $?
grep -qiE 'very small project|only for non-trivial' "$G"; [ $? -ne 0 ]; check "harnesses.md has no project-size caveat" $?
grep -qF 'signed in (`codex login`)' "$G"; check "harnesses.md: codex needs sign-in" $?
grep -qF 'codex login status' "$G"; [ $? -ne 0 ]; check "harnesses.md: no hand-written login status condition" $?
grep -qF "You're running with" "$G"; check "harnesses.md shows the summary line" $?

# --- review-fix round 1: detection ordering and label rule ---
p1="$(sed -n '/^## Phase 1/,/^## Phase 2/p' "$S")"
printf '%s' "$p1" | grep -qF 'command -v codex'; check "Phase 1 detects helper CLIs before the Phase 2 question" $?
d_line="$(grep -n 'command -v codex' "$S" | head -1 | cut -d: -f1)"; q_line="$(grep -nF '**External AI tools**' "$S" | head -1 | cut -d: -f1)"
[ -n "$d_line" ] && [ -n "$q_line" ] && [ "$d_line" -lt "$q_line" ]; check "helper detection line precedes the External AI tools question" $?
sed -n '/^### 1.10/,/^## Phase 2/p' "$S" | grep -qF 'Helpers:'; check "1.10 detection table has a Helpers row" $?
lr="$(sed -n '/^## Phase 6/,/^## Missing Setup/p' "$S")"
printf '%s' "$lr" | grep -qF '"$MSH" reviewers'; check "label rule derives from metaswarm-host.sh reviewers" $?
printf '%s' "$lr" | grep -qF '.review' && printf '%s' "$lr" | grep -qF '.implement' && printf '%s' "$lr" | grep -qF '"host"'; check "label rule uses .review, .implement and excludes host" $?
printf '%s' "$lr" | grep -qF 'N = 1 + '; check "label rule: N = 1 + helpers" $?
printf '%s' "$lr" | grep -qF 'Antigravity' && printf '%s' "$lr" | grep -qF 'Claude Code'; check "label rule: display names" $?
printf '%s' "$lr" | grep -qi 'routing check failed'; check "label rule: failure fallback" $?
printf '%s' "$lr" | grep -qF 'external-tools.yaml'; [ $? -ne 0 ]; check "label rule no longer hand-counts the yaml" $?

# --- review-fix round 2: detection maps binary to adapter ---
d="$(sed -n '/^### 1.9.1/,/^### 1.10/p' "$S")"
printf '%s' "$d" | grep -qF 'family <adapter>'; check "1.9.1 calls family with the adapter name" $?
printf '%s' "$d" | grep -qF '`agy` of adapter `antigravity`'; check "1.9.1 maps agy to antigravity" $?
printf '%s' "$d" | grep -qF 'family <tool>'; [ $? -ne 0 ]; check "1.9.1 has no family <tool> call" $?
printf '%s' "$d" | grep -qi 'drops only that helper'; check "1.9.1: one failed check drops only that helper" $?
"$ROOT/bin/metaswarm-host.sh" family antigravity >/dev/null 2>&1; check "family antigravity succeeds" $?
"$ROOT/bin/metaswarm-host.sh" family agy >/dev/null 2>&1; [ $? -ne 0 ]; check "family agy exits non-zero (why the mapping exists)" $?
grep -qF 'codex (review and coding)' "$G"; check "harnesses.md example says codex (review and coding)" $?
grep -qF 'codex (review)' "$G"; [ $? -ne 0 ]; check "harnesses.md does not say codex (review)" $?

echo "Results: $PASS passed, $FAIL failed"
DONE=1
[ "$FAIL" -eq 0 ]
