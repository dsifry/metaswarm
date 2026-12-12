#!/usr/bin/env bash
# tests/agents/test-clarify-rule.sh
# Issue #103: Clarify rule, misunderstanding analysis, signal fields, round history.
# Each work unit appends the files it changes to the stale-reference list.
# WU2: guides/delivery-scope.md and its mirrors.
# WU3: the three gates, rubrics, reviewer agents and external-tool adapters.
# WU4: brainstorming, orchestrator, self-reflect, commands, instruction files, docs.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
GUIDE_REL="guides/delivery-scope.md"
GUIDE="$REPO_ROOT/$GUIDE_REL"
PASS=0
FAIL=0
FIX=""
DONE=0
trap '${FIX:+rm -rf "$FIX"}; [ "$DONE" = 1 ] || { echo "ABORTED before summary" >&2; exit 1; }' EXIT

pass() { PASS=$((PASS + 1)); echo "  PASS: $1"; }
fail() { FAIL=$((FAIL + 1)); echo "  FAIL: $1"; }

# section <file> <heading-regex>: from the matching heading to the next heading of the same or higher level
section() {
  [ -f "$1" ] || return 0
  awk -v re="$2" '
    $0 ~ re && !on { on = 1; match($0, /^#+/); lvl = RLENGTH; print; next }
    on { if ($0 ~ /^```/) fence = !fence; if (!fence && match($0, /^#+ /) && RLENGTH - 1 <= lvl) exit; print }
  ' "$1"
}

assert_in() { # <label> <text> <fixed-string>...
  local label="$1" text="$2" s; shift 2
  for s in "$@"; do
    if ! grep -qF -- "$s" <<<"$text"; then fail "$label: missing '$s'"; return; fi
  done
  pass "$label"
}

assert_not_in() { # <label> <text> <fixed-string>...
  local label="$1" text="$2" s; shift 2
  for s in "$@"; do
    if grep -qF -- "$s" <<<"$text"; then fail "$label: contains '$s'"; return; fi
  done
  pass "$label"
}

G=""; [ -f "$GUIDE" ] && G="$(cat "$GUIDE")"

# ---------------------------------------------------------------------------
echo "Signal fields"
# ---------------------------------------------------------------------------
SF="$(section "$GUIDE" '^### Signal fields')"
assert_in "guide: Signal fields subsection lists the fields" "$SF" \
  'needs_user: yes | no' 'origin: implementation | requirement | assumption' \
  'assumption: <ledger id' 'theme: <short label>' 'canonicalTheme' 'fix_induced' 'mergedInto'
assert_in "guide: Signal fields explains scope and the re-request rule" "$SF" \
  'six core fields plus signal fields' \
  'optional on non-blockers' \
  'one re-request' \
  'treated as unknown' \
  'triggers nothing' \
  'already answers'

# ---------------------------------------------------------------------------
echo "Iteration rule: seven lines and signal notes"
# ---------------------------------------------------------------------------
IR="$(section "$GUIDE" '^## Iteration rule')"
assert_in "guide: seven ordered lines" "$IR" \
  '1. no blocker: yes findings            → PASS, advance' \
  '2. a Clarify signal (C1–C4) fires' \
  '3. round >= 10 (SAFETY_CAP)            → escalate; report "cap hit" as an overengineering signal' \
  '4. the same critical/major finding recurs after a fix attempt for it,' \
  '5. an overengineering signal is present → restate the DoD' \
  '6. this round fixed ≥1 critical/major, or ≥2 independent reviewers reported blockers' \
  '7. otherwise                           → fix blockers, re-validate, FRESH review'
assert_in "guide: C1-C4 signal notes" "$G" \
  '**C1**' '**C2**' '**C3**' '**C4**' \
  'needs_user: yes' 'not in the ledger' \
  'three rounds' 'diverge' 'fix_induced: yes' 'canonical theme' \
  'distinct blockers' 'windowStart' 'ackThemes' 'ackFindings'
assert_in "guide: themes note (canonical labels, orchestrator maps)" "$G" \
  'Themes' 'canonical theme' 'reuse one when it fits' 'do not see the earlier findings'
assert_in "guide: history file section" "$G" \
  '.beads/context/review-history/' 'status' 'active' 'clarify-pending' 'closed' \
  'pendingClarify' 'one file per gate occurrence' \
  'stable role names' 'never per-instance ids' 'exits 2' \
  'unreadable file' 'invalid JSON' 'integer >= 1' 'strictly increasing'
assert_in "guide: helper section" "$G" \
  'lib/review-rule.js' 'RULE_LINES' 'authoritative' 'applies the rule by hand' \
  '{line, action, signals, capHit}' 're-ask'

# ---------------------------------------------------------------------------
echo "Clarify section: misunderstanding analysis"
# ---------------------------------------------------------------------------
CL="$(section "$GUIDE" '^## Clarify')"
[ -n "$CL" ] && pass "guide: has a Clarify section" || fail "guide: has a Clarify section"
MA="$(section "$GUIDE" '^### Misunderstanding analysis')"
assert_in "guide: analysis traces each assumption to the user's words" "$MA" \
  "Trace each load-bearing assumption to the user's words" \
  'agent-proposed, never confirmed'
assert_in "guide: analysis states the goal with no mechanism" "$MA" \
  'State the goal in one sentence, with no mechanism in it'
assert_in "guide: analysis offers 1-3 reframings naming the 4 patterns" "$MA" \
  '1–3 alternative readings' \
  '**A level mismatch:**' '*what*' 'where or how' \
  '**Over-reading scope:**' \
  '**A proposal read as a decision:**' \
  '**A one-word acknowledgement taken as approval of a message with several parts.**'
assert_in "guide: analysis checks each blocker theme against each reframing" "$MA" \
  'For each blocker theme' 'each reframing' 'would this blocker disappear under that reframing?'
assert_in "guide: analysis asks at most about 3 tied questions" "$MA" \
  'Ask at most about 3 questions' \
  'names the reading it tests' \
  'which blockers'
assert_in "guide: analysis comes before the report" "$CL" 'before writing the Clarification report'

# ---------------------------------------------------------------------------
echo "Clarify section: report, options, re-entry"
# ---------------------------------------------------------------------------
REPORT="$(section "$GUIDE" '^### Clarification report')"
assert_in "guide: Clarification report template" "$REPORT" \
  '## Clarification needed:' 'Signals fired' 'cap hit' \
  'Goal, in one sentence' 'Assumption trace' 'Readings' 'Questions' \
  'Round history' 'Signals (C1–C4)' 'Themes' 'Rule decision' '### Options' '(Recommended)' 'Why recommended:'
assert_in "guide: report options A-E" "$REPORT" \
  '**Option A: Answer**' '**Option B: Keep iterating**' '**Option C: Narrow scope**' '**Option D: Defer**' '**Option E: Cancel**'
# The report offers no way to advance with open blockers.
if grep -qiE '(^|[^a-z])(approve|approved|override)([^a-z]|$)' <<<"$REPORT"; then
  fail "guide: Clarification report offers no approve or override option"
else
  pass "guide: Clarification report offers no approve or override option"
fi
# opt2_of <text>: the report's option B heading and its description line.
opt2_of() { awk '/^\*\*Option B: Keep iterating\*\*/ { print; getline; print; exit }' <<<"$1"; }
OPT2="$(opt2_of "$REPORT")"
assert_in "guide: option B continues at line 3" "$OPT2" 'continue at rule line 3'
assert_not_in "guide: option B does not advance" "$OPT2" 'advance' 'PASS'
RE="$(section "$GUIDE" '^### Options and re-entry')"
assert_in "guide: re-entry rules" "$RE" \
  'new gate occurrence' 'cap resets' \
  'Confirmed' 'The cap is not reset' \
  'C1 cannot be acknowledged by type' 'ackFindings' \
  'window start to the next round' \
  'continues at rule line 3' 'never returns to line 1' \
  'Narrow scope' 'Defer' 'Cancel' 'Clarification never approves'
STANDING_CLAUSE='"Keep going", "use your judgment" and similar standing instructions never acknowledge a signal, answer a question or default a `needs_user` question.'
assert_in "guide: standing instructions rule" "$CL" \
  'Standing instructions' "$STANDING_CLAUSE" \
  'keep working on parts the questions do not affect'
FB="$(section "$GUIDE" '^### Feed it back')"
assert_in "guide: feed it back" "$FB" \
  'Now' 're-brainstorm' 'Common misreadings' 'skills/brainstorming-extension/SKILL.md' \
  '/self-reflect' '`gotcha`' '`misunderstanding`' "each project's knowledge base" 'only when the current repo is metaswarm itself'
assert_not_in "guide: feed it back does not tell agents to append to the plugin checklist everywhere" "$FB" 'Append the misreading pattern to the'
assert_in "guide: option B re-entry is conditional on no remaining signal" "$RE" \
  'After the acknowledgement, re-run the helper on the same round' \
  'only when no signal remains' \
  'every C1 key that fired has been answered by the user (their answer is recorded as the assumption id in `confirmed`) or is in `ackFindings`, recorded from their option B choice' \
  'The orchestrator never edits or removes a recorded round'"'"'s findings to clear a signal' \
  'A `needs_user` blocker clears only through `ackFindings`; `confirmed` clears only the unconfirmed-assumption part' \
  'every C4 theme that fired is in `ackThemes`' \
  'Otherwise line 2 still holds: ask the remaining questions again'
assert_in "guide: report option B is conditional too" "$(opt2_of "$REPORT")" \
  'once no signal remains' 'any unanswered question is asked again'
assert_in "guide: waiting state" "$CL" 'waiting' 'pendingClarify'

# ---------------------------------------------------------------------------
echo "Options are exactly five; thresholds pinned"
# ---------------------------------------------------------------------------
OPT_NAMES="Answer|Keep iterating|Narrow scope|Defer|Cancel"
for pair in "Clarification report:$REPORT" "Options and re-entry:$RE"; do
  label="${pair%%:*}"; text="${pair#*:}"
  if [ "$label" = "Clarification report" ]; then
    got="$(awk '/^### Options/ { on = 1 } on' <<<"$text" | grep -oE '^\*\*Option [A-Z]: [^*]+\*\*' | sed -E 's/^\*\*Option ([A-Z]): (.*)\*\*/\1 \2/' | tr '\n' '|')"
  else
    got="$(grep -oE '^[A-Z]\. \*\*[^*]+\*\*' <<<"$text" | sed -E 's/^([A-Z])\. \*\*(.*)\*\*/\1 \2/' | sed -E 's/\.$//' | tr '\n' '|')"
  fi
  want="A Answer|B Keep iterating|C Narrow scope|D Defer|E Cancel|"
  [ "$got" = "$want" ] && pass "guide: $label lists exactly options A-E" \
                       || fail "guide: $label lists exactly options A-E (got: $got)"
  if [ "$label" = "Clarification report" ]; then o2="$(opt2_of "$text" | sed 's/never advances//')"
  else o2="$(grep -E '^B\. \*\*Keep iterating' <<<"$text" | sed 's/never advances//')"; fi
  if grep -qiE 'advances|proceeds|with open blockers' <<<"$o2"; then
    fail "guide: $label option B does not advance or proceed"
  else
    pass "guide: $label option B does not advance or proceed"
  fi
done

CS="$(section "$GUIDE" '^### Clarify signals')"
assert_in "guide: C2 threshold (non-decreasing over 3 rounds)" "$CS" \
  '**C2** (not converging)' 'non-decreasing over the last three rounds since `windowStart`' \
  't[r] ≥ t[r-1] ≥ t[r-2]' 'one reviewer reports no blockers while another reviewer'"'"'s count is higher'
assert_in "guide: C3 threshold (at least 2 distinct fix-induced blockers)" "$CS" \
  'At least 2 distinct blockers in the round have `fix_induced: yes`' 'at or after `windowStart`'
assert_in "guide: C4 threshold (3 rounds, not reset by windowStart)" "$CS" \
  'at least three rounds of the occurrence' '`windowStart` does not reset C4; only `ackThemes` does'
HS="$(section "$GUIDE" '^### The helper')"
assert_in "guide: every exit-2 bullet is present" "$HS" \
  'no argument (usage error)' \
  'an unreadable file or invalid JSON' \
  'no `rounds`, or an empty array' \
  'round numbers that are not integers >= 1 or not strictly increasing' \
  '`recurring`, `disputed`, `overengineering`, `blocker`, `needs_user` or `fix_induced` that is not yes, no, true or false' \
  '`fixedCriticalMajor` that is not a non-negative integer' \
  '`findings` that is not an array of objects' \
  '`reviewers` or `windowStart` that is not an integer >= 1' \
  '`status` other than active, clarify-pending or closed' \
  '`origin` other than implementation, requirement or assumption' \
  '`reviewer` that is not a string' \
  '`confirmed`, `ackThemes` or `ackFindings` that is not an array of strings' \
  '`mergedInto` that does not name another blocker of the same round that is itself unmerged (`null` means unmerged; merge chains and cycles are rejected)' \
  'an `assumption` that is not a non-empty string'
assert_in "guide: escalates (rule line 4) at the recurring text" "$G" \
  'Only disagreement that changes `blocker` escalates (rule line 4)'
assert_in "guide: acknowledgement clears only re-raises of the same question" "$G" \
  'An acknowledged key clears re-raises of that question, meaning the same canonical theme with `needs_user` and no assumption id, or the same assumption id' \
  'A new question fires C1, because the orchestrator gives it a new canonical theme or a new assumption id' \
  'gives a `needs_user` blocker that asks a **different question** from the acknowledged one its own new canonical theme' \
  'a new assumption gets a new ledger id'
assert_in "guide: helper usage notes" "$G" \
  'Omit a field you do not know rather than writing `null`' \
  'only `mergedInto` and `pendingClarify` accept it' \
  'fix the history file and run the helper again' \
  'Apply the rule by hand only if the helper cannot run' \
  '`action: re-ask` with `line` 2 and the current signals' \
  'Divergence needs at least 2 rounds inside the window' \
  'this round'"'"'s total distinct blockers did not fall' \
  'A falling total never counts as divergence' \
  'HISTORY is the path of the review-history file' \
  'until two new rounds exist'
assert_in "guide: ackFindings key matches the helper" "$G" \
  '`<theme>:<assumption id>` whenever `assumption` is set, whatever the origin, and `<theme>:needs_user` otherwise' \
  '`<theme>` is `canonicalTheme`, falling back to `theme`' \
  'A key with an empty theme never counts as acknowledged, so every `needs_user` blocker needs a `canonicalTheme` for its acknowledgement to stick'
assert_in "guide: reviewers and confirmed must be kept in step" "$G" \
  '`reviewers`** must be set to the number of reviewers in the gate' \
  '`confirmed`** must mirror the ids in the assumption ledger'"'"'s Confirmed section'
assert_in "guide: helper action-to-line mapping, capHit and downgrade wording" "$G" \
  '`pass` (line 1), `clarify` (line 2), `escalate` (lines 3 and 4), `overengineering-check` (line 5), `iterate` (lines 6 and 7)' \
  '`capHit` is true when the round is 10 or later, whichever line wins' \
  'or through rule line 5'"'"'s downgrade' \
  'When it says escalate (lines 3, 4 or 5), use the escalation template' \
  'Line 2 never uses this template; it uses the Clarification report.'
assert_in "guide: exit-2 list covers a non-object round; windowStart note" "$HS" \
  'a round that is not an object'
assert_in "guide: windowStart note" "$G" \
  '`windowStart`** is the next round number' \
  'may exceed the last round until a new round is recorded'
assert_in "guide: helper actions are documented" "$HS" \
  '`pass`' '`clarify`' '`escalate`' '`overengineering-check`' '`iterate`' '`re-ask`' '`closed`'

# ---------------------------------------------------------------------------
echo "Escalation template"
# ---------------------------------------------------------------------------
ET="$(section "$GUIDE" '^## Escalation template')"
assert_in "guide: escalation Rule line has lines 3-5 only" "$ET" \
  '**Rule line**: <3 cap hit | 4 recurring/disputed | 5 overengineering signal>'
assert_not_in "guide: escalation Rule line never uses line 2" "$ET" '<2 ' '2 clarify'
assert_in "guide: escalation options gain Clarify" "$ET" \
  '**Option E: Clarify the requirement / re-brainstorm**' \
  '(Recommended)' \
  'choosing from the five options above' \
  'Signals (C1–C4)' 'Themes' '7: iterate'
# Forbidden defaulting loopholes, scoped to the Clarify section, Standing instructions and the options.
FORBIDDEN_RE='unreachable|answers? (the |a )?needs_user|with the recommended option|accept the open blockers|defaults? after|re-asks?, (then )?default'
forbidden_found() { grep -iE -- "$FORBIDDEN_RE" <<<"$1" || true; }
OPTIONS_ONLY="$(grep -E '^[A-Z]\. \*\*' <<<"$RE" || true)"
[ -z "$(forbidden_found "$CL")" ] && pass "guide: Clarify section has no defaulting loophole" \
  || fail "guide: Clarify section has no defaulting loophole: $(forbidden_found "$CL")"
[ -z "$(forbidden_found "$(section "$GUIDE" '^### Standing instructions')")" ] && pass "guide: Standing instructions have no defaulting loophole" \
  || fail "guide: Standing instructions have no defaulting loophole"
[ -z "$(forbidden_found "$OPTIONS_ONLY")" ] && ! grep -qi 'proceed' <<<"$OPTIONS_ONLY" \
  && pass "guide: report and re-entry options have no loophole and never proceed" \
  || fail "guide: report and re-entry options have no loophole and never proceed"
assert_not_in "guide: no stale 'four options'" "$ET" 'four options'

# ---------------------------------------------------------------------------
echo "Stale rule-line references"
# ---------------------------------------------------------------------------
# Files scanned (.md only). WU3 added the gates, rubrics and agents; WU4 adds the instruction files.
STALE_FILES=(
  guides/delivery-scope.md
  skills/orchestrated-execution/guides/delivery-scope.md
  skills/plan-review-gate/guides/delivery-scope.md
  skills/design-review-gate/guides/delivery-scope.md
  skills/start/guides/delivery-scope.md
  skills/external-tools/guides/delivery-scope.md
  skills/orchestrated-execution/SKILL.md
  skills/plan-review-gate/SKILL.md
  skills/design-review-gate/SKILL.md
  rubrics/adversarial-review-rubric.md
  rubrics/plan-review-rubric-adversarial.md
  rubrics/external-tool-review-rubric.md
  rubrics/code-review-rubric.md
  rubrics/ux-review-rubric.md
  skills/orchestrated-execution/rubrics/adversarial-review-rubric.md
  skills/plan-review-gate/rubrics/plan-review-rubric-adversarial.md
  skills/external-tools/rubrics/external-tool-review-rubric.md
  skills/design-review-gate/rubrics/ux-review-rubric.md
  skills/start/rubrics/adversarial-review-rubric.md
  skills/start/rubrics/plan-review-rubric-adversarial.md
  skills/start/rubrics/code-review-rubric.md
  skills/start/rubrics/ux-review-rubric.md
  agents/adversarial-reviewer.md
  agents/plan-reviewer.md
  agents/design-reviewer.md
  agents/ux-reviewer-agent.md
  agents/issue-orchestrator.md
  skills/start/agents/adversarial-reviewer.md
  skills/start/agents/plan-reviewer.md
  skills/start/agents/design-reviewer.md
  skills/start/agents/ux-reviewer-agent.md
  skills/start/agents/issue-orchestrator.md
  skills/brainstorming-extension/SKILL.md
  skills/start/SKILL.md
  skills/handoff/SKILL.md
  commands/review-design.md
  .claude/commands/review-design.md
  commands/self-reflect.md
  .claude/commands/self-reflect.md
  commands/prime.md
  .claude/commands/prime.md
  commands/start-task.md
  .claude/commands/start-task.md
  CLAUDE.md
  AGENTS.md
  GEMINI.md
  templates/CLAUDE.md
  templates/CLAUDE-append.md
  templates/AGENTS.md
  templates/AGENTS-append.md
  templates/GEMINI.md
  templates/GEMINI-append.md
  README.md
  GETTING_STARTED.md
  USAGE.md
)
# keyword (ERE, case-insensitive) that must appear on a line naming rule line N
kw() {
  case "$1" in
    1) echo 'PASS|no blocker' ;;
    2) echo 'clarif' ;;
    3) echo 'cap|escalate' ;;
    4) echo 'recur|disput|disagree|blocker vs|escalate' ;;
    5) echo 'overengineering|downgrade|escalate' ;;
    6|7) echo 'iterate|fresh|fixed|otherwise|re-validate' ;;
    *) echo '^$' ;;
  esac
}
# escalate_row_problems <file>: a table row whose last cell says "N: escalate" must match its round:
# 3 = cap hit (round >= 10); 4 = recurring/disputed; 5 = overengineering (the row names the reason).
escalate_row_problems() {
  awk -F'|' '
    /^\|/ && match($0, /[0-9]: escalate/) {
      n = substr($0, RSTART, 1); r = $2; gsub(/[^0-9]/, "", r); row = tolower($0); ok = 0
      if (n == 3) ok = (r + 0 >= 10)
      else if (n == 4) ok = (row ~ /recur|disput/)
      else if (n == 5) ok = (row ~ /overengineering/)
      if (!ok) printf "[%s:%d: round %s cannot be \"%s: escalate\"] ", FILENAME, NR, r, n
    }' "$1"
}

# prose_escalate_problems <file>: a line that says a "rule line N" (N = 3..5) escalates must name N's reason:
# 3 = cap, 4 = recurring/disputed (or a blocker split), 5 = overengineering.
prose_escalate_problems() {
  awk '
    { low = tolower($0) }
    low ~ /escalates?([^a-z]|$)/ {
      t = low
      while (match(t, /rule line [0-9]/)) {
        n = substr(t, RSTART + 10, 1); t = substr(t, RSTART + RLENGTH); ok = 1
        if (n == 3) ok = (low ~ /cap/)
        else if (n == 4) ok = (low ~ /recur|disput|disagree|blocker vs/)
        else if (n == 5) ok = (low ~ /overengineering/)
        if (!ok) printf "[%s:%d: escalates at rule line %s without its reason] ", FILENAME, NR, n
      }
    }' "$1"
}

# lines_list_problems <file>: every number in a "lines N, M or K" list must fit the reason words
# in its own sentence (100 characters before, 60 after): 1 pass, 2 clarif, 3 escalat/cap, 4 escalat/recur,
# 5 escalat/overengineering/downgrade, 6 and 7 iterate/fresh.
lines_list_problems() {
  awk '
    { low = tolower($0); t = low; off = 0
      while (match(t, /lines [0-9]+(, [0-9]+| or [0-9]+| and [0-9]+)+/)) {
        start = off + RSTART; len = RLENGTH; m = substr(t, RSTART, RLENGTH)
        off = off + RSTART + RLENGTH - 1; t = substr(t, RSTART + RLENGTH)
        b = substr(low, (start > 100 ? start - 100 : 1), (start > 100 ? 100 : start - 1)); sub(/.*\. /, "", b)
        a = substr(low, start + len, 60); sub(/\. .*/, "", a)
        w = b " " m " " a; tmp = m
        while (match(tmp, /[0-9]+/)) {
          n = substr(tmp, RSTART, RLENGTH); tmp = substr(tmp, RSTART + RLENGTH); ok = 1
          if (n == 1) ok = (w ~ /pass|no blocker/)
          else if (n == 2) ok = (w ~ /clarif/)
          else if (n == 3) ok = (w ~ /escalat|cap/)
          else if (n == 4) ok = (w ~ /escalat|recur|disput|disagree/)
          else if (n == 5) ok = (w ~ /escalat|overengineering|downgrade/)
          else if (n == 6 || n == 7) ok = (w ~ /iterat|fresh/)
          if (!ok) printf "[%s:%d: line %s listed without its reason] ", FILENAME, NR, n
        }
      }
    }' "$1"
}

for f in "${STALE_FILES[@]}"; do
  bad=""
  [ -f "$REPO_ROOT/$f" ] || { fail "$f: exists"; continue; }
  while IFS= read -r hit; do
    [ -z "$hit" ] && continue
    text="${hit#*:}"
    for n in $(grep -oE 'rule line [0-9]|[Ll]ines? [0-9],|[Ll]ine [0-9] \(|[^0-9][0-9]: (PASS|clarify|escalate|iterate|downgrade)' <<<"$text" | grep -oE '[0-9]' | sort -u); do
      grep -qiE "$(kw "$n")" <<<"$text" || bad+="[line ${hit%%:*}: rule line $n] "
    done
  done < <(grep -nE 'rule line [0-9]|[Ll]ines? [0-9],|[Ll]ine [0-9] \(|[^0-9][0-9]: (PASS|clarify|escalate|iterate|downgrade)' "$REPO_ROOT/$f" || true)
  # Round-history "N: action" rows must pair each N with its action, and "N: escalate"
  # rows must agree with the round's reason (see escalate_row_problems).
  while IFS= read -r row; do
    [ -z "$row" ] && continue
    n="${row%%:*}"; act="${row#* }"
    case "$n:$act" in
      1:PASS|2:clarify|3:escalate|4:escalate|5:escalate|5:downgrade|6:iterate|7:iterate) ;;
      *) bad+="[row '$row'] " ;;
    esac
  done < <(grep -oE '(^|[^0-9])[0-9]: (PASS|clarify|escalate|iterate|downgrade)' "$REPO_ROOT/$f" | grep -oE '[0-9]: [a-zA-Z]+' || true)
  bad+="$(escalate_row_problems "$REPO_ROOT/$f")"
  bad+="$(prose_escalate_problems "$REPO_ROOT/$f")"
  bad+="$(lines_list_problems "$REPO_ROOT/$f")"
  # Old phrases from the six-line rule.
  if grep -qE 'line 2, 3 or 5|Severity rule line 6' "$REPO_ROOT/$f" \
     || grep -E 'rule line 3' "$REPO_ROOT/$f" | grep -qi 'recur'; then
    bad+="[old phrase] "
  fi
  [ -z "$bad" ] && pass "$f: rule-line references agree with the seven-line rule" \
                || fail "$f: stale rule-line references: $bad"
done

# Self-test on scratch fixtures: a stale row is flagged, valid rows pass.
FIX="$(mktemp -d)"
cat > "$FIX/stale.md" <<'FX'
| Round | Verdict | Blockers | Fixed | Rule decision |
| 3     | FAIL    | 0 / 1    | 0 / 0 | 3: escalate   |
FX
cat > "$FIX/stale4.md" <<'FX'
| 3     | FAIL    | 0 / 1    | 0 / 0 | 4: escalate   |
FX
cat > "$FIX/valid.md" <<'FX'
| 10    | FAIL    | 0 / 1    | 0 / 0 | 3: escalate (cap hit) |
| 3     | FAIL    | 0 / 1    | 0 / 0 | 4: escalate (recurring) |
| 4     | FAIL    | 0 / 1    | 0 / 0 | 5: escalate (overengineering) |
| 3     | FAIL    | 0 / 1    | 0 / 0 | 7: iterate |
FX
[ -n "$(escalate_row_problems "$FIX/stale.md")" ] && pass "self-test: '3: escalate' at round 3 is flagged" \
  || fail "self-test: '3: escalate' at round 3 is flagged"
[ -n "$(escalate_row_problems "$FIX/stale4.md")" ] && pass "self-test: '4: escalate' with no stated reason is flagged" \
  || fail "self-test: '4: escalate' with no stated reason is flagged"
MUTATED="$(sed 's/never acknowledge a signal, answer a question or default a `needs_user` question/never acknowledge a signal, but may default a `needs_user` question/' <<<"$(section "$GUIDE" '^### Standing instructions')")"
if grep -qF -- "$STANDING_CLAUSE" <<<"$MUTATED"; then
  fail "self-test: a standing-instructions clause saying 'but may default' is detected"
else
  pass "self-test: a standing-instructions clause saying 'but may default' is detected"
fi
printf '%s\n' 'When it says escalate (lines 2, 4 or 5), use the escalation template.' > "$FIX/lines-stale.md"
printf '%s\n' 'When it says escalate (lines 3, 4 or 5), use the escalation template.' 'The recurring and overengineering flags are judgements for lines 4 and 5.' 'Line 2 never uses this template; it uses the Clarification report.' > "$FIX/lines-valid.md"
[ -n "$(lines_list_problems "$FIX/lines-stale.md")" ] && pass "self-test: '(lines 2, 4 or 5)' next to escalate is flagged" \
  || fail "self-test: '(lines 2, 4 or 5)' next to escalate is flagged"
[ -z "$(lines_list_problems "$FIX/lines-valid.md")" ] && pass "self-test: valid lines lists pass" \
  || fail "self-test: valid lines lists pass"
for mut in \
  'If the user is unreachable, the orchestrator answers needs_user questions with the recommended option.' \
  'Or accept the open blockers and proceed.' \
  'After 2 re-asks the orchestrator defaults after the second round.' \
  'The orchestrator re-asks, then default the answer.'; do
  [ -n "$(forbidden_found "$mut")" ] && pass "self-test: loophole caught: ${mut:0:50}" \
    || fail "self-test: loophole caught: ${mut:0:50}"
done
grep -qi 'proceed' <<<'Or accept the open blockers and proceed.' && pass "self-test: 'proceed' in an option is caught" \
  || fail "self-test: 'proceed' in an option is caught"
printf '%s\n' 'The same finding recurs and escalates (rule line 3).' > "$FIX/prose-stale.md"
printf '%s\n' 'Only disagreement that changes blocker escalates (rule line 4).' 'A recurring finding escalates (rule line 4).' 'The cap escalates (rule line 3).' > "$FIX/prose-valid.md"
[ -n "$(prose_escalate_problems "$FIX/prose-stale.md")" ] && pass "self-test: 'escalates (rule line 3)' in a recurring context is flagged" \
  || fail "self-test: 'escalates (rule line 3)' in a recurring context is flagged"
[ -z "$(prose_escalate_problems "$FIX/prose-valid.md")" ] && pass "self-test: valid prose escalation references pass" \
  || fail "self-test: valid prose escalation references pass"
[ -z "$(escalate_row_problems "$FIX/valid.md")" ] && pass "self-test: valid escalate rows pass" \
  || fail "self-test: valid escalate rows pass"

# ---------------------------------------------------------------------------
echo "WU3: gates carry the seven-line rule, history, helper and Clarify routing"
# ---------------------------------------------------------------------------
readf() { [ -f "$REPO_ROOT/$1" ] && cat "$REPO_ROOT/$1" || true; }
OE=skills/orchestrated-execution/SKILL.md
PRG=skills/plan-review-gate/SKILL.md
DRG=skills/design-review-gate/SKILL.md
GATES=("$OE" "$PRG" "$DRG")
SIG=('theme: <short label>' 'needs_user: yes | no' 'origin: implementation | requirement | assumption' 'assumption: <ledger id')

# The guide's rule block: the first ```text fence under "## Iteration rule".
RULE_BLOCK="$(awk '/^## Iteration rule/{h=1} h&&/^```text/{on=1;next} on&&/^```/{exit} on' "$GUIDE")"
[ "$(wc -l <<<"$RULE_BLOCK")" -ge 10 ] && pass "guide: rule block extracted" || fail "guide: rule block extracted"

# The helper invocation: the one-line `RR=...` command in the guide's helper block.
HELPER_CMD="$(awk '/^### The helper/{h=1} h&&/^RR=/{print; exit}' "$GUIDE")"
case "$HELPER_CMD" in
  *'metaswarm-agents.sh'*'node "$RR" "$HISTORY"') pass "guide: helper command resolves the plugin root from metaswarm-agents.sh" ;;
  *) fail "guide: helper command resolves the plugin root from metaswarm-agents.sh"; HELPER_CMD='RR=missing' ;;
esac
assert_not_in "guide: helper command has no <history.json> redirect lookalike" "$HELPER_CMD" '<history.json>'
assert_not_in "guide: helper command does not rely on empty plugin-root variables alone" "$HELPER_CMD" '${CLAUDE_PLUGIN_ROOT:-$PLUGIN_ROOT}/lib'

# Execute the guide's snippet the way a plugin install runs it: both root variables unset, the plugin bin/ on PATH.
HFIX="$(mktemp -d)"
mkdir -p "$HFIX/plugin/bin" "$HFIX/plugin/lib" "$HFIX/work" "$HFIX/work-lib/lib"
printf '#!/bin/sh\n' > "$HFIX/plugin/bin/metaswarm-agents.sh"; chmod +x "$HFIX/plugin/bin/metaswarm-agents.sh"
printf 'console.log("PLUGIN " + process.argv[2]);\n' > "$HFIX/plugin/lib/review-rule.js"
printf 'console.log("LOCAL " + process.argv[2]);\n' > "$HFIX/work-lib/lib/review-rule.js"
run_helper() { # <cwd> <PATH-prefix or empty>
  local cmd="$HELPER_CMD"
  (cd "$1" && env -u CLAUDE_PLUGIN_ROOT -u PLUGIN_ROOT HISTORY=h.json PATH="${2:+$2:}/usr/bin:/bin:$(dirname "$(command -v node)")" bash -c "$cmd" 2>&1) || true
}
GOT_PLUGIN="$(run_helper "$HFIX/work" "$HFIX/plugin/bin")"
[ "$GOT_PLUGIN" = "PLUGIN h.json" ] \
  && pass "helper command resolves lib/review-rule.js next to the plugin bin/ on PATH (variables unset)" \
  || fail "helper command resolves lib/review-rule.js next to the plugin bin/ on PATH (variables unset): $GOT_PLUGIN"
GOT_LOCAL="$(run_helper "$HFIX/work-lib" "")"
[ "$GOT_LOCAL" = "LOCAL h.json" ] \
  && pass "helper command falls back to lib/review-rule.js in the current repo" \
  || fail "helper command falls back to lib/review-rule.js in the current repo: $GOT_LOCAL"
rm -rf "${HFIX:?}"

for g in "${GATES[@]}"; do
  T="$(readf "$g")"
  assert_in "$g: carries the same helper command as the guide" "$T" "$HELPER_CMD"
  assert_in "$g: says how <occurrence> is chosen" "$T" '`<occurrence>` is the next free integer for that gate and slug, starting at 1'
  assert_in "$g: sets fix_induced from the stored lastFix, then overwrites lastFix" "$T" \
    'matches the `lastFix` stored before this round' 'overwrite `lastFix`'
  if [[ "$T" == *"$RULE_BLOCK"* ]]; then pass "$g: carries the guide's rule block verbatim"
  else fail "$g: carries the guide's rule block verbatim"; fi
  gate_name="$(basename "$(dirname "$g")")"
  assert_in "$g: persists the round history" "$T" \
    ".beads/context/review-history/${gate_name}-" 'status: clarify-pending' '`pendingClarify`' \
    '`reviewers`' 'stable role names'
  assert_in "$g: records lastFix, fix_induced, canonicalTheme and mergedInto after each round" "$T" \
    '`lastFix`' '`fix_induced`' '`canonicalTheme`' '`mergedInto`'
  assert_in "$g: gives reviewers the canonical theme labels (labels only)" "$T" \
    'canonical theme labels' 'labels only' 'reuse one when it fits'
  assert_in "$g: runs the helper and falls back to the rule by hand" "$T" \
    "$HELPER_CMD" \
    'Set `HISTORY` to the review-history file path' \
    'apply the rule by hand'
  assert_in "$g: line 2 routes to the misunderstanding analysis and the Clarification report" "$T" \
    'misunderstanding analysis' 'Clarification report' './guides/delivery-scope.md#clarify' \
    'bd label add <task-id> waiting:human' 'never uses the escalation report'
  assert_not_in "$g: no stale six-line wording" "$T" \
    'line 2, 3 or 5' 'Severity rule line 6' '<2 cap hit' '| 3 recurring/disputed'
  assert_in "$g: escalation Rule line is lines 3-5 only" "$T" \
    '**Rule line**: <3 cap hit | 4 recurring/disputed | 5 overengineering signal>'
  ESCT="$(awk '/\*\*Rule line\*\*/{on=1} on' <<<"$T")"
  assert_in "$g: escalation round history has Signals and Themes columns" "$ESCT" 'Signals (C1–C4)' 'Themes'
done

# Recovery.
OE_REC="$(section "$REPO_ROOT/$OE" '^### Context Recovery Protocol')"
assert_in "$OE: recovery reads the history file and re-asks a pending Clarify" "$OE_REC" \
  '.beads/context/review-history/' 'clarify-pending' '`pendingClarify`' 'do not iterate'
OE_STATE="$(awk '/cat > .beads\/context\/execution-state.md/{on=1} on{print} on&&/^STATE_EOF$/{exit}' "$REPO_ROOT/$OE")"
assert_in "$OE: execution-state template points at the active history file" "$OE_STATE" '- Review history:' 'review-history'
for g in "$PRG" "$DRG"; do
  REC="$(section "$REPO_ROOT/$g" '^### Recovery')"
  assert_in "$g: recovery step reloads the history including pendingClarify" "$REC" \
    '.beads/context/review-history/' 'non-closed' 'stored `artifact` path' \
    'clarify-pending' '`pendingClarify`' 'do not iterate'
done
# Recovery after an escalation re-sends the report instead of starting a round (PR #104 review).
for g in "$PRG" "$DRG"; do
  assert_in "$g: recovery re-sends a pending escalation" "$(section "$REPO_ROOT/$g" '^### Recovery')" \
    'run the helper on the history' 're-send the escalation report' "wait for the user's choice" 'only `iterate` continues at the next round'
done
assert_in "$OE: recovery re-sends a pending escalation" "$OE_REC" \
  'run the helper on the history' 're-send the escalation report' "wait for the user's choice" 'only `iterate` continues at the next round'
assert_in "guide: recovery re-sends a pending escalation" "$(readf guides/delivery-scope.md)" \
  're-sends the escalation report' "waits for the user's choice"
for g in guides/delivery-scope.md "$PRG" "$DRG" "$OE"; do
  assert_in "$g: recovery redoes the line-5 check before escalating" "$(readf "$g")" \
    'redo the line-5 check' 'only if a blocker still names a credible scenario'
done
assert_in "start-task: recovery re-sends a pending escalation" "$(readf commands/start-task.md)" \
  're-send the escalation report'
# Fresh reviewers get the confirmed answers (PR #104 review).
for f in "$OE" agents/issue-orchestrator.md skills/start/agents/issue-orchestrator.md; do
  assert_in "$f: reviewer template passes the Confirmed answers" "$(readf "$f")" '## Confirmed Answers' '${confirmedAnswers}'
done

# Escalation trigger lists name Clarify.
assert_in "$PRG: trigger list at the workflow end names Clarify" "$(section "$REPO_ROOT/$PRG" '^## Workflow')" \
  'says clarify' 'Clarification report'
assert_in "$DRG: escalation trigger list names Clarify" "$(section "$REPO_ROOT/$DRG" '^### Escalation')" \
  'says clarify' 'Clarification report'
for a in agents/issue-orchestrator.md skills/start/agents/issue-orchestrator.md; do
  assert_in "$a: escalate trigger separates a Clarify stop from an escalation" "$(grep -F '4. **ESCALATE**' "$REPO_ROOT/$a")" \
    'when the severity rule says escalate' 'when it says clarify, stop for the user with the Clarification report'
done
assert_in "$PRG: Phase 4 splits clarify (line 2) from escalate (lines 3, 4 or 5)" "$(section "$REPO_ROOT/$PRG" '^### Phase 4')" \
  'When the severity rule says clarify (line 2)' 'escalate (lines 3, 4 or 5)'
assert_in "$DRG: Phase 4 splits clarify (line 2) from escalate (lines 3, 4 or 5)" "$(section "$REPO_ROOT/$DRG" '^### Phase 4')" \
  'When the severity rule says clarify (line 2)' 'escalate (lines 3, 4 or 5)'

# Combined FAIL / Needs Revision output shows each blocker's theme, needs_user and assumption.
CF="$(section "$REPO_ROOT/$PRG" '^### Consolidated Gate Output .Any FAIL.')"
NRV="$(section "$REPO_ROOT/$DRG" '^### Needs Revision')"
assert_in "$PRG: combined FAIL output shows theme, needs_user and assumption" "$CF" 'theme:' 'needs_user: yes' 'assumption: A'
assert_in "$DRG: Needs Revision template shows theme, needs_user and assumption" "$NRV" 'theme:' 'needs_user: yes' 'assumption: A'

assert_in "$DRG: Later Rounds names clarify" "$(awk '/^### Later Rounds/{on=1} on&&/^### Escalation/{exit} on' "$REPO_ROOT/$DRG")" 'advance, iterate, clarify or escalate'
assert_in "$OE: history file is keyed by the plan slug and the work unit" "$(readf "$OE")" \
  'orchestrated-execution-<plan-slug>-<wu-id>-<occurrence>.json' 'plan-slug' \
  'orchestrated-execution-<plan-slug>-<wu-id>-*.json'
assert_not_in "$OE: no history name without the plan slug" "$(readf "$OE")" 'orchestrated-execution-<wu-id>'

# An example block that shows needs_user: yes (or an unconfirmed assumption origin) must decide on rule line 2.
example_problems() { # <text>: blocker lines vs the Rule decision line
  local t="$1" decision
  if grep -qE 'needs_user: yes|origin: assumption' <<<"$t"; then
    decision="$(grep -F 'Rule decision**:' <<<"$t" | head -1)"
    grep -qE 'Rule decision\*\*: 2: clarify' <<<"$decision" || echo "needs_user example decides: $decision"
  fi
}
for pair in "$PRG:$CF" "$DRG:$NRV"; do
  f="${pair%%:*}"; blk="${pair#*:}"
  [ -z "$(example_problems "$blk")" ] && pass "$f: FAIL example with needs_user decides on rule line 2" \
    || fail "$f: FAIL example with needs_user decides on rule line 2: $(example_problems "$blk")"
  assert_in "$f: FAIL example blockers show origin and point to the Clarification report" "$blk" 'origin:' '2: clarify (C1)' 'Clarification report'
done
printf '%s\n' '1. [X] **a** — needs_user: yes — origin: assumption' '**Rule decision**: 6: iterate — x' > "$FIX/ex-bad.md"
printf '%s\n' '1. [X] **a** — needs_user: yes — origin: assumption' '**Rule decision**: 2: clarify (C1) — x' > "$FIX/ex-ok.md"
[ -n "$(example_problems "$(cat "$FIX/ex-bad.md")")" ] && [ -z "$(example_problems "$(cat "$FIX/ex-ok.md")")" ] \
  && pass "self-test: needs_user example with a non-2 decision is flagged" || fail "self-test: needs_user example with a non-2 decision is flagged"

# ---------------------------------------------------------------------------
echo "WU3: escalation templates offer exactly five options and never approve"
# ---------------------------------------------------------------------------
# options_of <text>: the option blocks between "### Options" and the "Reply with" line.
options_of() { awk '/^### Options/{on=1;next} on&&/^Reply with/{exit} on' <<<"$1"; }
names_of() { grep -E '^\*\*Option [A-Z]: ' <<<"$1" | sed -E 's/^\*\*Option ([A-Z]): ([^*]+)\*\*.*/\1 \2/' | tr '\n' '|'; }
WANT_ESC="A Revise|B Narrow scope|C Defer|D Cancel|E Clarify the requirement / re-brainstorm|"
GUIDE_COPIES=(guides/delivery-scope.md skills/orchestrated-execution/guides/delivery-scope.md
  skills/plan-review-gate/guides/delivery-scope.md skills/design-review-gate/guides/delivery-scope.md
  skills/start/guides/delivery-scope.md skills/external-tools/guides/delivery-scope.md)
for f in "${GUIDE_COPIES[@]}" "${GATES[@]}"; do
  case "$f" in
    */SKILL.md) ET_TEXT="$(readf "$f")" ;;
    *) ET_TEXT="$(section "$REPO_ROOT/$f" '^## Escalation template')" ;;
  esac
  OPTS="$(options_of "$ET_TEXT")"
  got="$(names_of "$OPTS")"
  [ "$got" = "$WANT_ESC" ] && pass "$f: escalation template lists exactly the five options" \
                          || fail "$f: escalation template lists exactly the five options (got: $got)"
  if grep -qiE 'approv|overrid|proceed|accept|advance (with|despite|anyway)|continue anyway' <<<"$OPTS"; then
    fail "$f: escalation options offer no approve, override or advance option"
  else
    pass "$f: escalation options offer no approve, override or advance option"
  fi
done
# Self-test: a sixth, approving option is caught.
printf '%s\n' '### Options' '**Option A: Revise**' '**Option B: Narrow scope**' '**Option C: Defer**' '**Option D: Cancel**' \
  '**Option E: Clarify the requirement / re-brainstorm**' '**Option F: Approve with open blockers**' 'Reply with a letter.' > "$FIX/opts-bad.md"
[ "$(names_of "$(options_of "$(cat "$FIX/opts-bad.md")")")" != "$WANT_ESC" ] && pass "self-test: a sixth approve option is flagged" \
  || fail "self-test: a sixth approve option is flagged"

# ---------------------------------------------------------------------------
echo "WU3: reviewer prompts, schemas, rubrics, agents and adapters ask for the signal fields"
# ---------------------------------------------------------------------------
# Every "Report every finding with the 6 fields defined in" prompt must list the signal fields within 14 lines.
prompt_problems() {
  awk '
    index($0, "Report every finding with the 6 fields defined in") { n++; seen_t = 0; seen_n = 0; seen_o = 0; seen_a = 0; start = FNR; open = 1 }
    open && FNR - start <= 14 {
      if (index($0, "theme: <short label>")) seen_t = 1
      if (index($0, "needs_user: yes | no")) seen_n = 1
      if (index($0, "origin: implementation | requirement | assumption")) seen_o = 1
      if (index($0, "assumption: <ledger id")) seen_a = 1
    }
    open && FNR - start == 14 { if (!(seen_t && seen_n && seen_o && seen_a)) printf "[%s:%d] ", FILENAME, start; open = 0 }
  ' "$1"
}
for f in $(cd "$REPO_ROOT" && git grep -lF 'Report every finding with the 6 fields defined in' -- 'skills/*/SKILL.md' 'agents/*.md' 'skills/start/agents/*.md' | grep -v issue-orchestrator); do
  bad="$(prompt_problems "$REPO_ROOT/$f")"
  [ -z "$bad" ] && pass "$f: every 6-field prompt also asks for the signal fields" || fail "$f: 6-field prompt lacks signal fields: $bad"
done
n="$(grep -cF 'Report every finding with the 6 fields defined in' "$REPO_ROOT/$PRG" || true)"
[ "$n" -eq 3 ] && pass "$PRG: three reviewer prompts carry the 6-field phrase" || fail "$PRG: three reviewer prompts carry the 6-field phrase (found $n)"
for p in 'Feasibility Reviewer Prompt' 'Completeness Reviewer Prompt' 'Scope & Alignment Reviewer Prompt'; do
  P="$(section "$REPO_ROOT/$PRG" "^### $p")"
  assert_in "$PRG $p: asks for signal fields, theme labels and the Confirmed rule" "$P" "${SIG[@]}" 'Earlier Theme Labels' '${themeLabels}' 'Confirmed section'
done
RS="$(awk 'index($0, "**Reviewer spawn template**"){on=1} on&&index($0, "**Phase 3 outcomes:**"){exit} on' "$REPO_ROOT/$OE")"
assert_in "$OE: reviewer spawn template asks for signal fields and theme labels" "$RS" "${SIG[@]}" 'Earlier Theme Labels' 'Confirmed section'
PRO="$(section "$REPO_ROOT/$PRG" '^### Per-Reviewer Output')"
assert_in "$PRG: Per-Reviewer Output lists the signal fields" "$PRO" '   - theme:' '   - needs_user:' '   - origin:' '   - assumption:'
SFR="$(section "$REPO_ROOT/$DRG" '^### Shared Finding Rules')"
assert_in "$DRG: shared finding rules ask for signal fields and theme labels" "$SFR" "${SIG[@]}" '${themeLabels}' 'Confirmed section'
IF="$(awk 'index($0, "interface Finding {"){on=1} on&&index($0, "interface ReviewResult"){exit} on' "$REPO_ROOT/$DRG")"
assert_in "$DRG: interface Finding carries the signal fields" "$IF" 'theme: string;' 'needs_user?: "yes" | "no";' \
  'origin?: "implementation" | "requirement" | "assumption";' 'assumption?: string;'
for key in '"theme": "<short label>"' '"needs_user": "yes|no"' '"origin": "implementation|requirement|assumption"' '"assumption": "<ledger id'; do
  n="$(grep -cF -- "$key" "$REPO_ROOT/$DRG" || true)"
  [ "$n" -eq 6 ] && pass "$DRG: 6 persona JSON findings carry $key" || fail "$DRG: 6 persona JSON findings carry $key (found $n)"
done
assert_in "$DRG: Phase 2 names the signal fields" "$(readf "$DRG")" 'plus the signal fields'

# Rubrics (with mirrors) and reviewer agents (with twins): signal block in the contract, fields in the output template.
SIGNAL_DOC=('Signal fields' '`theme`' '`needs_user`' '`origin`' '`assumption`' 'Confirmed section' "${SIG[@]}")
for r in rubrics/adversarial-review-rubric.md skills/orchestrated-execution/rubrics/adversarial-review-rubric.md skills/start/rubrics/adversarial-review-rubric.md \
         rubrics/plan-review-rubric-adversarial.md skills/plan-review-gate/rubrics/plan-review-rubric-adversarial.md skills/start/rubrics/plan-review-rubric-adversarial.md \
         rubrics/external-tool-review-rubric.md skills/external-tools/rubrics/external-tool-review-rubric.md \
         rubrics/ux-review-rubric.md skills/design-review-gate/rubrics/ux-review-rubric.md skills/start/rubrics/ux-review-rubric.md; do
  T="$(readf "$r")"
  assert_in "$r: Finding Contract lists the signal fields" "$T" "${SIGNAL_DOC[@]}"
  case "$r" in
    *ux-review-rubric.md)
      assert_in "$r: JSON output example carries the signal fields" "$(section "$REPO_ROOT/$r" '^## Output Format')" '"theme"' '"needs_user"' '"origin"' '"assumption"' ;;
    *)
      assert_in "$r: Output Format template lists the signal fields" "$(section "$REPO_ROOT/$r" '^## Output Format')" '   - theme:' '   - needs_user:' '   - origin:' ;;
  esac
done
for r in rubrics/code-review-rubric.md skills/start/rubrics/code-review-rubric.md; do
  assert_in "$r: collaborative mapping carries the signal fields" "$(readf "$r")" '`theme`' '`needs_user`' '`origin`'
done
for dir in agents skills/start/agents; do
  for ag in adversarial-reviewer plan-reviewer design-reviewer; do
    f="$dir/$ag.md"
    assert_in "$f: Finding Contract lists the signal fields" "$(readf "$f")" "${SIGNAL_DOC[@]}"
  done
  assert_in "$dir/adversarial-reviewer.md: Step A5 template lists the signal fields" \
    "$(section "$REPO_ROOT/$dir/adversarial-reviewer.md" '^### Step A5')" '   - theme:' '   - needs_user:' '   - origin:'
  assert_in "$dir/ux-reviewer-agent.md: names the signal fields and carries them in the JSON" "$(readf "$dir/ux-reviewer-agent.md")" \
    '`theme`' '`needs_user`' '"theme"' '"needs_user"' '"origin"' '"assumption"'
done

# External-tool adapters.
for a in skills/external-tools/adapters/codex.sh skills/external-tools/adapters/gemini.sh \
         skills/external-tools/adapters/antigravity.sh skills/external-tools/adapters/claude.sh; do
  # claude.sh arrives with #137 Task 7, which removes this skip. Only that one file may be absent.
  if [ "$a" = skills/external-tools/adapters/claude.sh ] && [ ! -f "$REPO_ROOT/$a" ]; then
    echo "  SKIPPED: $a does not exist yet (#137 Task 7)"
    continue
  fi
  [ -f "$REPO_ROOT/$a" ] && pass "$a exists" || fail "$a exists"
  assert_in "$a: footer asks for the signal fields" "$(readf "$a")" "${SIG[@]}"
done
assert_in "antigravity.sh: JSON keys carry the signal fields" "$(readf skills/external-tools/adapters/antigravity.sh)" \
  '"theme", plus "needs_user", "origin" and "assumption" on blockers'
assert_in "gemini.sh: JSON example carries the signal fields" "$(readf skills/external-tools/adapters/gemini.sh)" \
  '"theme":' '"needs_user":' '"origin":' '"assumption":'
assert_in "codex.sh: JSON keys carry the signal fields" "$(readf skills/external-tools/adapters/codex.sh)" \
  '"theme", plus "needs_user", "origin" and "assumption" on blockers'

# ---------------------------------------------------------------------------
echo "WU4: brainstorming-extension"
# ---------------------------------------------------------------------------
BX=skills/brainstorming-extension/SKILL.md
BXT="$(readf "$BX")"
assert_in "$BX: assumption ledger sections" "$BXT" \
  'Assumptions (unconfirmed)' 'Confirmed' 'A1' 'design doc'
assert_in "$BX: confirmation rule" "$BXT" \
  'one-word acknowledgement of a message with several parts confirms nothing' \
  'restate any answer that changes the design' \
  'never label an agent proposal as a user decision'
CM="$(section "$REPO_ROOT/$BX" '^### Common misreadings')"
[ -n "$CM" ] && pass "$BX: has a Common misreadings section" || fail "$BX: has a Common misreadings section"
assert_in "$BX: checklist seeded with the 4 patterns" "$CM" \
  'Level mismatch' 'Over-reading scope' 'A proposal read as a decision' 'one-word acknowledgement taken as approval of a message with several parts'
assert_in "$BX: checklist runs before commit or presentation" "$CM" 'before the design is committed or presented'
assert_in "$BX: checklist loads the project's misunderstanding gotchas from the KB" "$CM" \
  'find .beads/knowledge' "-name '*.jsonl'" '"misunderstanding"' 'fromjson?' 'index("misunderstanding")' '.fact' 'Skip this step'
assert_not_in "$BX: lookup works without jq and survives zsh no-match" "$CM" \
  "grep -hv '^#' .beads/knowledge/*.jsonl" 'or `jq` is missing'
assert_in "$BX: learned patterns are per project, with opt-in upstream" "$CM" \
  "each project's knowledge base" '`gotcha`' 'tagged `misunderstanding`' 'offers, without doing it automatically' 'dsifry/metaswarm' 'only when the current repo is metaswarm itself'
assert_not_in "$BX: no unconditional append-to-this-list instruction" "$CM" 'Append new patterns to this list'
RB="$(section "$REPO_ROOT/$BX" '^### Re-brainstorm after a Clarification')"
assert_in "$BX: re-brainstorm input" "$RB" \
  'Clarification report' "user's answers" "design's Confirmed section"
assert_in "$BX: ledger location for chat-only designs" "$BXT" 'chat-only' 'in the conversation' 'in the plan when one exists'
assert_in "$BX: Step 4 re-brainstorm applies to option A only" "$BXT" 'option A (Answer)' 'option B'
DB_LINE="$(grep -n '^## During brainstorming (every session)' "$REPO_ROOT/$BX" | cut -d: -f1 | head -1 || true)"
PROC_LINE="$(grep -n '^## Procedure: After' "$REPO_ROOT/$BX" | cut -d: -f1 | head -1 || true)"
if [ -n "$DB_LINE" ] && [ -n "$PROC_LINE" ] && [ "$DB_LINE" -lt "$PROC_LINE" ]; then pass "$BX: During-brainstorming section comes before the post-commit procedure"
else fail "$BX: During-brainstorming section comes before the post-commit procedure"; fi
DB="$(section "$REPO_ROOT/$BX" '^## During brainstorming')"
assert_in "$BX: During-brainstorming section holds the ledger, rule, checklist and re-brainstorm input" "$DB" \
  'Assumptions (unconfirmed)' 'confirms nothing' 'Common misreadings' 'Clarification report' 'regardless of size'
FM="$(awk 'NR==1{next} /^---$/{exit} {print}' "$REPO_ROOT/$BX")"
assert_in "$BX: frontmatter applies at the start of brainstorming and keeps the gate trigger" "$FM" \
  'start of brainstorming' 'project-sized design doc committed'
assert_in "$BX: How Enforcement Works mentions start-of-brainstorming loading" "$(section "$REPO_ROOT/$BX" '^## How Enforcement Works')" \
  'start of brainstorming' 'routing lines'
assert_not_in "$BX: no doubled rule" "$(awk 'prev=="---" && $0=="" {getline n; if (n=="---") print "dup"} {prev=$0}' "$REPO_ROOT/$BX")" 'dup'
assert_in "$BX: re-brainstorm cross-reference matches the heading" "$BXT" 'see Re-brainstorm after a Clarification'
assert_in "$BX: Step 4 names clarify" "$(section "$REPO_ROOT/$BX" '^### Step 4')" \
  'Clarify the requirement / re-brainstorm' 'Clarification report'

# ---------------------------------------------------------------------------
echo "WU4: routing loads the extension at the start of brainstorming"
# ---------------------------------------------------------------------------
for f in commands/start-task.md .claude/commands/start-task.md commands/brainstorm.md .claude/commands/brainstorm.md skills/start/SKILL.md \
         CLAUDE.md AGENTS.md GEMINI.md templates/CLAUDE.md templates/AGENTS.md templates/GEMINI.md \
         templates/CLAUDE-append.md templates/AGENTS-append.md templates/GEMINI-append.md \
         skills/setup/templates/CLAUDE-append.md skills/setup/templates/AGENTS-append.md skills/setup/templates/GEMINI-append.md; do
  assert_in "$f: loads brainstorming-extension at the start of brainstorming" "$(readf "$f")" \
    'at the start of brainstorming' 'brainstorming-extension' 'misreadings'
done

# The 9 instruction files: assumption discipline in the workflow enforcement text.
for f in CLAUDE.md AGENTS.md GEMINI.md templates/CLAUDE.md templates/CLAUDE-append.md templates/AGENTS.md templates/AGENTS-append.md templates/GEMINI.md templates/GEMINI-append.md; do
  assert_in "$f: never label your own proposal as a user decision; restate an answer that changes the design" "$(readf "$f")" \
    'never label your own proposal as a user decision' 'restate an answer that changes the design'
done

# No doc lists the four-option escalation without clarify.
for f in README.md GETTING_STARTED.md USAGE.md skills/start/SKILL.md agents/issue-orchestrator.md skills/start/agents/issue-orchestrator.md \
         commands/review-design.md .claude/commands/review-design.md skills/brainstorming-extension/SKILL.md; do
  BAD="$(readf "$f" | grep -E 'Revise' | grep -E 'Cancel' | grep -vi 'clarif' || true)"
  [ -z "$BAD" ] && pass "$f: no four-option escalation list without clarify" || fail "$f: four-option escalation list without clarify: $BAD"
  BAD="$(readf "$f" | grep -iE 'iterate, advance,? or escalate' | grep -vi 'clarif' || true)"
  [ -z "$BAD" ] && pass "$f: 'iterate, advance or escalate' summaries name clarify" || fail "$f: summary without clarify: $BAD"
done
assert_in "USAGE.md: Delivery Scope summary names clarify" "$(readf USAGE.md | grep 'Delivery Scope' | tr 'A-Z' 'a-z')" 'clarif'

for g in guides/workflow-enforcement.md skills/brainstorming-extension/guides/workflow-enforcement.md skills/start/guides/workflow-enforcement.md; do
  assert_in "$g: start-of-brainstorming intercept" "$(readf "$g")" \
    '## Brainstorming start intercept' 'at the start of brainstorming' 'brainstorming-extension' 'Common misreadings'
done

# ---------------------------------------------------------------------------
echo "WU4: issue-orchestrator twins"
# ---------------------------------------------------------------------------
for o in agents/issue-orchestrator.md skills/start/agents/issue-orchestrator.md; do
  T="$(readf "$o")"
  assert_in "$o: keeps the ledger in the plan's Assumptions section" "$T" 'Assumptions (unconfirmed)' "plan's Assumptions section"
  assert_in "$o: standing-instructions rule" "$T" \
    '"Keep going"' 'never acknowledge a signal, answer a question or default a `needs_user` question'
  assert_in "$o: restates the user's answers" "$T" "restate the user's answer" 'Confirmed'
  assert_in "$o: reviewer prompt asks for signal fields" "$T" "${SIG[@]}" 'Earlier Theme Labels'
  assert_in "$o: escalation options list clarify" "$T" 'Clarify the requirement / re-brainstorm'
  P7="$(awk '/^# 7\. Spawn Architect Agent/{on=1} on&&/^# 8\./{exit} on' "$REPO_ROOT/$o")"
  assert_in "$o: planner spawn step requires the plan's ledger sections" "$P7" \
    'Assumptions (unconfirmed)' 'Confirmed' 'Never label' 'user decision'
  assert_in "$o: Agent Request template is scoped to the non-Clarify triggers and never approves a Clarify" "$T" \
    'For triggers 1-5' 'Clarify uses the Clarification report and is never approved'
  assert_in "$o: Clarify is a stop, not an escalation" "$T" 'a stop, not an escalation'
  assert_in "$o: Clarify sits in its own stop-for-the-user list, not under Escalate" "$T" 'Stop for the user (not an escalation) when:'
  assert_not_in "$o: Clarify is not listed under Escalate to human" "$(section "$REPO_ROOT/$o" '^## Human Escalation' | sed -n '/^Escalate to human when:/,/^Stop for the user/p')" 'Clarify Signal'
  assert_not_in "$o: no four-option escalation list" "$T" '**Revise**, **Narrow scope**, **Defer** and **Cancel**'
done
norm() { sed -E 's#(\.\./|\./|\.claude/)(guides|rubrics)/#\2/#g' "$1"; }
TWIN_DIFF="$(diff <(norm "$REPO_ROOT/skills/start/agents/issue-orchestrator.md") <(norm "$REPO_ROOT/agents/issue-orchestrator.md") || true)"
if [ -n "$TWIN_DIFF" ]; then fail "orchestrator twins differ beyond path prefixes"
else pass "orchestrator twins differ only in path prefixes"; fi

# ---------------------------------------------------------------------------
echo "WU4: escalation summaries and trigger lists name clarify"
# ---------------------------------------------------------------------------
SS="$(readf skills/start/SKILL.md)"
assert_in "skills/start/SKILL.md: design gate escalation options name clarify" "$(grep -n 'Escalation options' <<<"$SS")" 'Clarify'
assert_in "skills/start/SKILL.md: escalation trigger list names Clarify" "$(section "$REPO_ROOT/skills/start/SKILL.md" '^### When to Escalate')" 'Clarify'
assert_in "skills/start/SKILL.md: Clarify is a stop, not an escalation" "$SS" 'a stop for the user, not an escalation'
assert_in "skills/start/SKILL.md: escalation template options name clarify" "$(section "$REPO_ROOT/skills/start/SKILL.md" '^### How to Escalate')" \
  'Clarify the requirement / re-brainstorm' 'Clarification report'
for rd in commands/review-design.md .claude/commands/review-design.md; do
  T="$(readf "$rd")"
  assert_in "$rd: iteration, escalated and stuck text name clarify" "$T" 'Clarif'
  [ "$(grep -c -i 'clarif' <<<"$T")" -ge 3 ] && pass "$rd: clarify named in all three places" || fail "$rd: clarify named in all three places"
  assert_not_in "$rd: no four-option escalation list" "$T" 'Revise / Narrow scope / Defer / Cancel' 'chooses Revise, Narrow scope, Defer or Cancel'
done
for d in README.md GETTING_STARTED.md USAGE.md; do
  assert_in "$d: escalation text names clarify" "$(readf "$d" | tr 'A-Z' 'a-z')" 'clarif'
done
KBF="$(grep -F '"id": "decision-ms-escalation-never-approves"' "$REPO_ROOT/.beads/knowledge/decisions.jsonl" || true)"
assert_in "KB fact decision-ms-escalation-never-approves lists the clarify option" "$KBF" 'Clarify the requirement / re-brainstorm'
if node -e "require('fs').readFileSync('$REPO_ROOT/.beads/knowledge/decisions.jsonl','utf8').split('\n').filter(Boolean).forEach(l=>JSON.parse(l))" 2>/dev/null; then
  pass "decisions.jsonl is valid JSONL"; else fail "decisions.jsonl is valid JSONL"; fi

# ---------------------------------------------------------------------------
echo "WU4: self-reflect captures misreading patterns"
# ---------------------------------------------------------------------------
for sr in commands/self-reflect.md .claude/commands/self-reflect.md; do
  T="$(readf "$sr")"
  assert_in "$sr: misreading capture" "$T" 'misunderstanding' '`gotcha`' 'Common misreadings' 'skills/brainstorming-extension/SKILL.md'
  MC="$(section "$REPO_ROOT/$sr" '^## Misreading Capture')"
  [ -n "$MC" ] && pass "$sr: has its own Misreading Capture section" || fail "$sr: has its own Misreading Capture section"
  assert_not_in "$sr: Misreading Capture heading is not optional" "$(grep '^## Misreading Capture' "$REPO_ROOT/$sr" || true)" 'Optional'
  assert_in "$sr: capture always runs and is not code-filtered" "$MC" 'always runs' 'not filtered by "codebase-specific"'
  assert_in "$sr: records the pattern per project and offers the upstream issue" "$MC" \
    '.beads/knowledge/gotchas.jsonl' 'tag `misunderstanding`' 'offer' 'without doing it automatically' 'dsifry/metaswarm' 'only when the current repo is metaswarm itself'
  assert_not_in "$sr: never says to edit the plugin checklist outside the metaswarm repo" "$T" 'Then append the pattern to the "Common misreadings"'
  assert_not_in "$sr: capture is not inside the optional Phase B" "$(section "$REPO_ROOT/$sr" '^## Phase B')" 'Misreadings of the user'
done

# ---------------------------------------------------------------------------
echo "WU4: instruction-file Clarify bullet"
# ---------------------------------------------------------------------------
for f in CLAUDE.md AGENTS.md GEMINI.md templates/CLAUDE.md templates/CLAUDE-append.md templates/AGENTS.md templates/AGENTS-append.md templates/GEMINI.md templates/GEMINI-append.md; do
  CB="$(grep -E '^- \*\*Clarify\*\*' "$REPO_ROOT/$f" || true)"
  assert_in "$f: Clarify bullet names C1-C4 and the keep-going rule" "$CB" \
    'C1' 'C2' 'C3' 'C4' \
    'A standing instruction such as "keep going" never defaults a `needs_user` question; only the user'"'"'s answer does.'
done

# ---------------------------------------------------------------------------
echo "WU4: recovery text lists the review history"
# ---------------------------------------------------------------------------
for f in CLAUDE.md templates/CLAUDE.md templates/CLAUDE-append.md commands/prime.md .claude/commands/prime.md; do
  assert_in "$f: Context Recovery lists the review history and clarify-pending" "$(readf "$f")" \
    '.beads/context/review-history/' 'non-closed' 'clarify-pending'
done
for f in commands/prime.md .claude/commands/prime.md; do
  assert_in "$f: What Gets Read lists the review history" "$(section "$REPO_ROOT/$f" '^### What Gets Read')" 'review-history' 'non-closed'
done
assert_in "skills/start/SKILL.md: Context Recovery lists the review history" "$(section "$REPO_ROOT/skills/start/SKILL.md" '^### Context Recovery')" \
  'review-history' 'non-closed' 'clarify-pending'
assert_in "skills/handoff/SKILL.md: resume lists the review history" "$(readf skills/handoff/SKILL.md)" \
  'review-history' 'non-closed' 'clarify-pending'
for st in commands/start-task.md .claude/commands/start-task.md; do
  assert_in "$st: resume check treats a non-closed review history as an interrupted gate" "$(readf "$st")" \
    'review-history' 'non-closed' 'interrupted'
  RC="$(section "$REPO_ROOT/$st" '^\*\*Context Recovery Check')"
  RH_LINE="$(grep -n 'review-history' <<<"$RC" | head -1 | cut -d: -f1 || true)"
  IY_LINE="$(grep -n 'If YES' <<<"$RC" | head -1 | cut -d: -f1 || true)"
  if [ -n "$RH_LINE" ] && [ -n "$IY_LINE" ] && [ "$RH_LINE" -lt "$IY_LINE" ]; then pass "$st: review-history check sits outside the active-plan branch"
  else fail "$st: review-history check sits outside the active-plan branch"; fi
done
DOC="$(readf docs/index.html)"
assert_not_in "docs/index.html: reviewer disagreement is not attributed to Clarify" "$DOC" "If they cannot agree, if the rounds stop converging"
for pat in 'severity rule decide' 'design review gate iterates'; do
  assert_in "docs/index.html: '$pat' paragraph names clarify" "$(grep -i "$pat" <<<"$DOC" | tr 'A-Z' 'a-z')" 'clarif'
done

# ---------------------------------------------------------------------------
echo "WU5: helper resolution order, example tables, brainstorm fallback"
# ---------------------------------------------------------------------------
HFIX2="$(mktemp -d)"
mkdir -p "$HFIX2/plugin/bin" "$HFIX2/plugin/lib" "$HFIX2/self/lib" "$HFIX2/other/lib" "$HFIX2/bare"
printf '#!/bin/sh\n' > "$HFIX2/plugin/bin/metaswarm-agents.sh"; chmod +x "$HFIX2/plugin/bin/metaswarm-agents.sh"
printf 'console.log("PLUGIN " + process.argv[2]);\n' > "$HFIX2/plugin/lib/review-rule.js"
printf 'console.log("LOCAL " + process.argv[2]);\n' > "$HFIX2/self/lib/review-rule.js"
printf 'console.log("LOCAL " + process.argv[2]);\n' > "$HFIX2/other/lib/review-rule.js"
printf '{\n  "name": "metaswarm",\n  "version": "1.0.0"\n}\n' > "$HFIX2/self/package.json"
printf '{\n  "name": "someapp"\n}\n' > "$HFIX2/other/package.json"
run_helper2() { # <cwd> <PATH-prefix or empty>
  local cmd="$HELPER_CMD"
  (cd "$1" && env -u CLAUDE_PLUGIN_ROOT -u PLUGIN_ROOT HISTORY=h.json PATH="${2:+$2:}/usr/bin:/bin:$(dirname "$(command -v node)")" bash -c "$cmd" 2>&1) || true
}
GOT="$(run_helper2 "$HFIX2/self" "$HFIX2/plugin/bin")"
[ "$GOT" = "LOCAL h.json" ] && pass "helper: the metaswarm repo uses its local copy even with a plugin on PATH" \
  || fail "helper: the metaswarm repo uses its local copy even with a plugin on PATH: $GOT"
GOT="$(run_helper2 "$HFIX2/other" "$HFIX2/plugin/bin")"
[ "$GOT" = "PLUGIN h.json" ] && pass "helper: a non-metaswarm project with a plugin on PATH uses the plugin" \
  || fail "helper: a non-metaswarm project with a plugin on PATH uses the plugin: $GOT"
GOT="$(run_helper2 "$HFIX2/bare" "")"
case "$GOT" in
  *"lib/review-rule.js"*) pass "helper: with nothing available it falls back to lib/review-rule.js" ;;
  *) fail "helper: with nothing available it falls back to lib/review-rule.js: $GOT" ;;
esac
rm -rf "${HFIX2:?}"
assert_in "guide: helper command prefers the local copy in the metaswarm repo" "$HELPER_CMD" '"name": *"metaswarm"' './lib/review-rule.js'

# No example round-history table repeats one theme placeholder across 3 or more rows.
for f in guides/delivery-scope.md "${GATES[@]}"; do
  REPEATS="$(readf "$f" | grep -E '^\| [0-9]+ ' | grep -oE '<theme[^>]*>' | sort | uniq -c | awk '$1>=3' || true)"
  [ -z "$REPEATS" ] && pass "$f: no example table repeats one theme placeholder in 3 rows" \
    || fail "$f: an example table repeats one theme placeholder in 3 rows: $REPEATS"
done
for f in "${GATES[@]}"; do
  assert_in "$f: example table uses distinct theme placeholders" "$(readf "$f")" '<theme-a>' '<theme-b>' '<theme-c>'
done

BS="$(readf commands/brainstorm.md)"
FALLBACK="$(awk '/If superpowers is not installed/{on=1} on' <<<"$BS")"
assert_in "commands/brainstorm.md: the no-superpowers fallback applies the ledger, confirmation rule and checklist" "$FALLBACK" \
  'metaswarm:brainstorming-extension' 'assumption ledger' 'confirmation rule' 'Common misreadings'

echo ""
echo "Results: $PASS passed, $FAIL failed"
DONE=1
[ "$FAIL" -eq 0 ]
