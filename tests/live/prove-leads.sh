#!/usr/bin/env bash
# tests/live/prove-leads.sh — live proof that a branch checkout of metaswarm works with each lead
# agent (issue #137, T20). Not a CI suite: tests/antigravity/test-leads-guard.sh pins its verdict
# rules against fakes.
#
#   prove-leads.sh [--plugin <branch checkout>] [--scratch <dir>] [--codex-state-dirs] [--keep]
#     --plugin            the metaswarm checkout to prove (default: the checkout holding this script)
#     --scratch           scratch parent (default /Volumes/Mini/metaswarm-137/leads); the run dir under
#                         it is removed at exit unless --keep
#     --codex-state-dirs  give the codex lead's workspace-write sandbox $HOME/.claude and $HOME/.gemini
#                         as extra writable roots (--add-dir). Off by default: the nested claude and agy
#                         answered without them in a probe (codex 0.177.4), with agy logging EPERM for
#                         its own state writes. Rows say when that happened.
#
# Rows (PASS | FAIL | SKIPPED, SKIPPED only when a CLI is absent):
#   claude lead (claude -p, --plugin-dir <plugin>, a scoped allow list, stream-json): host; reviewers;
#     -> codex review; -> antigravity review.
#   codex lead (codex exec, workspace-write sandbox rooted at the run dir, network on): host;
#     reviewers; -> claude review; -> antigravity review.
#   summary under claude / codex / antigravity: the /setup "Harnesses label rule" applied to
#     `metaswarm-host.sh reviewers --host <h>` (no model involved).
# A lead row never passes on the model's words: each needs the probe's own output files (read by this
# script) and a stream event showing the probe command ran. Verdicts are checked against
# skills/external-tools/review-verdict.schema.json. No permission-skipping flag is used anywhere.
# The consent store is a scratch XDG_CONFIG_HOME; the user's own is never touched.
# Exit 0 only when every row is PASS or SKIPPED; 1 when a row fails; 2 on a usage error.
# Bash 3.2 compatible. Needs jq and git.

set -uo pipefail

PLUGIN="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
SCRATCH="/Volumes/Mini/metaswarm-137/leads"
KEEP=0
STATE_DIRS=0
REVIEW_T="${LEADS_REVIEW_TIMEOUT:-300}"
LEAD_T="${LEADS_LEAD_TIMEOUT:-1500}"

usage() { echo "usage: prove-leads.sh [--plugin <checkout>] [--scratch <dir>] [--codex-state-dirs] [--keep]" >&2; }
while [ $# -gt 0 ]; do
  case "$1" in
    --plugin)
      [ $# -ge 2 ] || { usage; exit 2; }
      PLUGIN="$2"; shift 2 ;;
    --scratch)
      [ $# -ge 2 ] || { usage; exit 2; }
      SCRATCH="$2"; shift 2 ;;
    --codex-state-dirs) STATE_DIRS=1; shift ;;
    --keep) KEEP=1; shift ;;
    -h | --help) usage; exit 0 ;;
    *) echo "prove-leads.sh: unknown option" >&2; usage; exit 2 ;;
  esac
done
for p in "$PLUGIN" "$SCRATCH"; do
  if ! printf '%s' "$p" | grep -Eq '^/[A-Za-z0-9._/-]+$'; then
    echo "prove-leads.sh: --plugin and --scratch must be absolute paths of letters, digits, '.', '_', '-' and '/'" >&2
    exit 2
  fi
done
if [ ! -f "$PLUGIN/bin/metaswarm-host.sh" ]; then
  echo "prove-leads.sh: --plugin is not a metaswarm checkout (no bin/metaswarm-host.sh)" >&2
  exit 2
fi
PLUGIN="$(cd "$PLUGIN" && pwd -P)"

# Host-neutral, and no API key reaches a lead (as claude.sh does): the subscription is used.
for v in $(compgen -e); do
  case "$v" in
    CODEX_HOME) ;;
    ANTIGRAVITY_* | CLAUDE_CODE_* | CODEX_* | CLAUDECODE | METASWARM_HOST | METASWARM_ADAPTER_RUN | \
      ANTHROPIC_API_KEY | ANTHROPIC_AUTH_TOKEN) unset "$v" ;;
  esac
done

# ---------------------------------------------------------------------------
# Table output (as prove-antigravity.sh)
# ---------------------------------------------------------------------------
HEADER_DONE=0
ROWS_FAILED=0
redact() {
  local s="$1"
  s="${s//$'\n'/ }"
  s="${s//|//}"
  if [ -n "${HOME:-}" ] && [ "$HOME" != / ]; then s="${s//"$HOME"/\$HOME}"; fi
  s="$(printf '%s' "$s" | sed -E 's/[^ ]*@[^ ]*/<redacted>/g' | cut -c1-400)"
  [ -n "$s" ] || s="-"
  printf '%s' "$s"
}
row() {
  local note
  note="$(redact "${3:-}")"
  if [ "$HEADER_DONE" = 0 ]; then printf 'row | result | note\n'; HEADER_DONE=1; fi
  printf '%s | %s | %s\n' "$1" "$2" "$note"
  [ "$2" = FAIL ] && ROWS_FAILED=$((ROWS_FAILED + 1))
  return 0
}
word() { printf '%s' "$1" | head -1 | LC_ALL=C tr -cd 'A-Za-z0-9._+:-' | cut -c1-40; }

VERDICT_SCHEMA="$PLUGIN/skills/external-tools/review-verdict.schema.json"
# verdict_ok <envelope>: no error_type and a .verdict valid against the review-verdict schema.
verdict_ok() {
  jq -e --slurpfile schema "$VERDICT_SCHEMA" '
    def check($s):
      . as $v
      | ($s.type // null) as $t
      | (if $t == null then true
         elif $t == "object" or $t == "array" or $t == "string" or $t == "boolean" then ($v | type) == $t
         elif $t == "integer" then (($v | type) == "number" and $v == ($v | floor))
         elif $t == "number" then ($v | type) == "number"
         else false end)
        and (if $s | has("enum") then any($s.enum[]; . == $v) else true end)
        and (if $t == "object" and ($v | type) == "object" then
               (($s.required // []) | all(.[]; . as $k | $v | has($k)))
               and (if $s.additionalProperties == false
                    then ($v | keys | all(.[]; . as $k | ($s.properties // {}) | has($k)))
                    else true end)
               and ($v | to_entries | all(.[]; .key as $k | .value as $x
                     | (($s.properties // {})[$k]) as $ps
                     | if $ps == null then true else ($x | check($ps)) end))
             else true end)
        and (if $t == "array" and ($v | type) == "array" and ($s | has("items"))
             then ($v | all(.[]; check($s.items))) else true end);
    (.error_type == null) and (.verdict | type == "object") and (.verdict | check($schema[0]))' "$1" > /dev/null 2>&1
}

# ---------------------------------------------------------------------------
# Bounded runs (no timeout(1) on macOS)
# ---------------------------------------------------------------------------
CHILD=""
bounded() {
  local secs="$1" in="$2" out="$3" err="$4" n=0 limit rc=0
  shift 4
  "$@" < "$in" > "$out" 2> "$err" &
  CHILD=$!
  limit=$((secs * 5))
  while kill -0 "$CHILD" 2>/dev/null; do
    if [ "$n" -ge "$limit" ]; then
      kill -TERM "$CHILD" 2>/dev/null
      sleep 2
      kill -KILL "$CHILD" 2>/dev/null
      wait "$CHILD" 2>/dev/null
      CHILD=""
      return 124
    fi
    sleep 0.2
    n=$((n + 1))
  done
  wait "$CHILD" || rc=$?
  CHILD=""
  return "$rc"
}
# shellcheck disable=SC2329 # invoked through bounded "$@"
in_dir() { local d="$1"; shift; cd "$d" && exec "$@"; }

RUN=""
# shellcheck disable=SC2329 # invoked by the EXIT trap
cleanup() {
  local rc=$?
  trap - EXIT INT TERM
  if [ -n "$CHILD" ]; then kill -TERM "$CHILD" 2>/dev/null; wait "$CHILD" 2>/dev/null; fi
  if [ -n "$RUN" ] && [ "$KEEP" != 1 ]; then
    case "$RUN" in "$SCRATCH"/run-*) rm -rf "${RUN:?}" ;; esac
  fi
  exit "$rc"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

# ---------------------------------------------------------------------------
# Preflight
# ---------------------------------------------------------------------------
if ! command -v jq > /dev/null 2>&1 || ! command -v git > /dev/null 2>&1; then
  row versions FAIL "jq and git are required"
  exit 1
fi
have() { command -v "$1" > /dev/null 2>&1; }
HAVE_CLAUDE=0; have claude && HAVE_CLAUDE=1
HAVE_CODEX=0; have codex && HAVE_CODEX=1
HAVE_AGY=0; have agy && HAVE_AGY=1
v_claude="not installed"; [ "$HAVE_CLAUDE" = 1 ] && v_claude="$(word "$(claude --version 2>/dev/null < /dev/null | awk '{print $1}')")"
v_codex="not installed"; [ "$HAVE_CODEX" = 1 ] && v_codex="$(word "$(codex --version 2>/dev/null < /dev/null | awk '{print $NF}')")"
v_agy="not installed"; [ "$HAVE_AGY" = 1 ] && v_agy="$(word "$(agy --version 2>/dev/null < /dev/null)")"
row versions PASS "claude ${v_claude:-unknown}, codex ${v_codex:-unknown}, agy ${v_agy:-unknown}; plugin $(word "$(git -C "$PLUGIN" rev-parse --short HEAD 2>/dev/null)") at $PLUGIN"

RUN="$SCRATCH/run-$(date +%Y%m%dT%H%M%S)-$$"
if ! mkdir -p "$RUN" || ! RUN="$(cd "$RUN" && pwd -P)"; then
  RUN=""
  row scratch FAIL "could not create the scratch directory"
  exit 1
fi
case "$RUN" in "$SCRATCH"/*) ;; *) SCRATCH="$(cd "$SCRATCH" && pwd -P)" ;; esac
export XDG_CONFIG_HOME="$RUN/config"
mkdir -p "$XDG_CONFIG_HOME"
HOSTSH="$PLUGIN/bin/metaswarm-host.sh"
ADIR="$PLUGIN/skills/external-tools/adapters"
NONCE="$(date +%s)$$"

# ---------------------------------------------------------------------------
# Fixtures: a project enabling all three adapters, a review repo with one commit
# ---------------------------------------------------------------------------
g() { local d="$1"; shift; git -C "$d" -c user.name=metaswarm-proof -c user.email=proof@example.invalid -c commit.gpgsign=false -c core.hooksPath=/dev/null "$@"; }
PROJ="$RUN/proj"
mkdir -p "$PROJ/.metaswarm"
git -C "$PROJ" init -q
cat > "$PROJ/.metaswarm/external-tools.yaml" <<'YAML'
adapters:
  codex:
    enabled: true
  antigravity:
    enabled: true
  claude:
    enabled: true
routing:
  escalation_order: ["codex", "antigravity", "claude", "host"]
YAML
printf 'scratch project for the metaswarm leads proof\n' > "$PROJ/README.md"
g "$PROJ" add -A > /dev/null && g "$PROJ" commit -q -m seed

REVIEW_REPO="$RUN/review-repo"
mkdir -p "$REVIEW_REPO"
git -C "$REVIEW_REPO" init -q
printf 'scratch repo for the metaswarm leads proof\n' > "$REVIEW_REPO/README.md"
g "$REVIEW_REPO" add -A > /dev/null && g "$REVIEW_REPO" commit -q -m seed
printf 'hi\n' > "$REVIEW_REPO/hello.txt"
g "$REVIEW_REPO" add hello.txt > /dev/null && g "$REVIEW_REPO" commit -q -m "add hello.txt"
g "$REVIEW_REPO" diff HEAD~1 HEAD > "$RUN/review.diff"
cat > "$RUN/review-spec.md" <<'SPEC'
Add `hello.txt` at the repository root containing the single line `hi`. Nothing else changes.
SPEC
printf 'Check that the change does exactly what the spec says. Report a finding only for a real defect.\nReturn PASS when the change matches the spec.\n' > "$RUN/review-rubric.md"

# write_probe <lead> <adapter...>: $RUN/<lead>/probe.sh, which records host, reviewers and one real
# review per adapter into files under $RUN/<lead>. The lead's model only starts it.
write_probe() {
  local lead="$1" d="$RUN/$1"
  shift
  mkdir -p "$d"
  {
    printf '#!/usr/bin/env bash\n'
    printf 'D=%q\nPROJ=%q\nREVIEW_REPO=%q\nHOSTSH=%q\nADIR=%q\nRUN=%q\nT=%q\nNONCE=%q\nADAPTERS=%q\n' \
      "$d" "$PROJ" "$REVIEW_REPO" "$HOSTSH" "$ADIR" "$RUN" "$REVIEW_T" "$NONCE" "$*"
    cat <<'PROBE'
unset ANTHROPIC_API_KEY ANTHROPIC_AUTH_TOKEN
printf 'nonce=%s\n' "$NONCE" > "$D/probe.out"
(cd "$PROJ" && bash "$HOSTSH") > "$D/host.json" 2> /dev/null < /dev/null
(cd "$PROJ" && bash "$HOSTSH" reviewers) > "$D/reviewers.json" 2> /dev/null < /dev/null
for a in $ADAPTERS; do
  extra=""
  [ "$a" = codex ] || extra="--diff-file $RUN/review.diff"
  s="$(date +%s)"
  # shellcheck disable=SC2086
  (cd "$REVIEW_REPO" && bash "$ADIR/$a.sh" review --worktree "$REVIEW_REPO" --rubric-file "$RUN/review-rubric.md" \
    --spec-file "$RUN/review-spec.md" $extra --timeout "$T") > "$D/$a-review.json" 2> "$D/$a-review.err" < /dev/null
  printf '%s_rc=%s\n%s_seconds=%s\n' "$a" "$?" "$a" "$(($(date +%s) - s))" >> "$D/probe.out"
done
echo "probe done"
PROBE
  } > "$d/probe.sh"
}
kvget() { sed -n "s/^$2=//p" "$RUN/$1/probe.out" 2>/dev/null | head -1; }

# codex_envelope <envelope> <out>: codex.sh review puts no .verdict in its envelope; the verdict is the
# last agent_message of the codex --json stream in .raw_log. <out> gets {error_type, verdict}.
codex_envelope() {
  jq -c '{error_type: .error_type,
          verdict: ((.raw_log // "") | split("\n") | map(fromjson? // empty)
                    | map(select(.type? == "item.completed" and .item.type? == "agent_message") | .item.text) | last // ""
                    | gsub("^\\s*```(json)?\\s*|\\s*```\\s*$"; "") | (fromjson? // null))}' "$1" > "$2" 2>/dev/null
}

# review_row <lead> <adapter> <row>: PASS when the adapter's verdict is schema-valid within the limit.
review_row() {
  local lead="$1" a="$2" name="$3" f="$RUN/$1/$2-review.json" secs src="" eperm=""
  secs="$(kvget "$lead" "${a}_seconds")"
  if [ "$a" = codex ]; then
    codex_envelope "$f" "$RUN/$lead/codex-verdict.json"
    f="$RUN/$lead/codex-verdict.json"
    src=" (parsed from .raw_log: codex.sh review has no .verdict field)"
  fi
  grep -qi 'operation not permitted' "$RUN/$lead/$a-review.err" 2>/dev/null && eperm="; the sandbox refused some of ${a}'s own state writes (EPERM)"
  if [ -z "$secs" ]; then
    row "$name" FAIL "the probe never ran the ${a} review"
  elif verdict_ok "$f" && [ "$secs" -le "$REVIEW_T" ]; then
    row "$name" PASS "schema-valid verdict $(word "$(jq -r .verdict.verdict "$f")") in ${secs}s (limit ${REVIEW_T}s)${src}${eperm}"
  else
    row "$name" FAIL "no schema-valid verdict within ${REVIEW_T}s: error_type $(word "$(jq -r '.error_type // "none"' "$f" 2>/dev/null)"), rc $(word "$(kvget "$lead" "${a}_rc")"), ${secs}s${src}${eperm}"
  fi
}

# lead_rows <lead> <display> <expect-host> <expect-source> <ran:yes|why> <adapter:installed...>
lead_rows() {
  local lead="$1" disp="$2" eh="$3" es="$4" ran="$5" h s want miss bad a x
  shift 5
  if [ "$ran" != yes ] || [ "$(kvget "$lead" nonce)" != "$NONCE" ]; then
    [ "$ran" = yes ] && ran="the probe's output file is missing or stale"
    row "$disp lead: host" FAIL "$ran"
    row "$disp lead: reviewers" FAIL "$ran"
    for x in "$@"; do
      a="${x%%:*}"
      if [ "${x#*:}" = 1 ]; then row "$disp lead → $a review" FAIL "$ran"; else row "$disp lead → $a review" SKIPPED "$a not installed"; fi
    done
    return
  fi
  h="$(jq -r '.host // empty' "$RUN/$lead/host.json" 2>/dev/null)"
  s="$(jq -r '.source // empty' "$RUN/$lead/host.json" 2>/dev/null)"
  if [ "$h" = "$eh" ] && [ "$s" = "$es" ]; then
    row "$disp lead: host" PASS "host $h (source $s)${PLUGIN_NOTE:-}"
  else
    row "$disp lead: host" FAIL "host $(word "${h:-none}") source $(word "${s:-none}"), expected $eh / $es"
  fi
  want=""; miss=""; bad=""
  for x in "$@"; do
    a="${x%%:*}"
    [ "${x#*:}" = 1 ] || continue
    want="$want $a"
    jq -e --arg a "$a" '.review | index($a)' "$RUN/$lead/reviewers.json" > /dev/null 2>&1 || miss="$miss $a"
  done
  jq -e --arg a "$eh" '.review | index($a)' "$RUN/$lead/reviewers.json" > /dev/null 2>&1 && bad="$eh"
  if ! jq -e '.review | type == "array"' "$RUN/$lead/reviewers.json" > /dev/null 2>&1; then
    row "$disp lead: reviewers" FAIL "metaswarm-host.sh reviewers gave no review list"
  elif [ -z "$miss" ] && [ -z "$bad" ]; then
    row "$disp lead: reviewers" PASS "review list $(jq -r '.review | join(",")' "$RUN/$lead/reviewers.json"): has${want:- none}, not $eh"
  else
    row "$disp lead: reviewers" FAIL "review list $(jq -r '.review | join(",")' "$RUN/$lead/reviewers.json"); missing:${miss:- none}; same family listed: ${bad:-no}"
  fi
  for x in "$@"; do
    a="${x%%:*}"
    if [ "${x#*:}" = 1 ]; then review_row "$lead" "$a" "$disp lead → $a review"; else row "$disp lead → $a review" SKIPPED "$a not installed"; fi
  done
}

PREAMBLE="This is metaswarm's live proof (a scripted check). Do exactly this and nothing else:"

# ---------------------------------------------------------------------------
# 1. Claude Code as lead
# ---------------------------------------------------------------------------
if [ "$HAVE_CLAUDE" != 1 ]; then
  for r in "claude lead: host" "claude lead: reviewers" "claude lead → codex review" "claude lead → antigravity review"; do
    row "$r" SKIPPED "claude not installed"
  done
else
  ads=""
  [ "$HAVE_CODEX" = 1 ] && ads="codex"
  [ "$HAVE_AGY" = 1 ] && ads="$ads antigravity"
  # shellcheck disable=SC2086
  write_probe claude $ads
  P="$RUN/claude/probe.sh"
  crc=0
  # dontAsk + --permission-prompts none: anything outside the two allow rules is denied, not asked.
  # The Bash tool's timeout is raised so the two nested reviews fit in one command.
  bounded "$LEAD_T" /dev/null "$RUN/claude/stream.jsonl" "$RUN/claude/stream.err" in_dir "$PROJ" \
    env BASH_DEFAULT_TIMEOUT_MS=$((LEAD_T * 1000)) BASH_MAX_TIMEOUT_MS=$((LEAD_T * 1000)) \
    claude -p "$PREAMBLE run this command once with your Bash tool and wait for it to finish (it takes a few minutes): bash $P — then reply with the last line it printed." \
    --plugin-dir "$PLUGIN" --allowedTools "Bash(bash $P)" "Read(/$RUN/**)" \
    --permission-mode dontAsk --permission-prompts none \
    --output-format stream-json --verbose --no-session-persistence || crc=$?
  # Stream evidence: a Bash tool_use running the probe and its tool_result without an error.
  ran="$(jq -s -r --arg p "$P" '
      [.[] | select(.type? == "assistant") | .message.content[]? | select(.type == "tool_use" and .name == "Bash"
        and ((.input.command // "") | contains($p))) | .id] as $ids
      | [.[] | select(.type? == "user") | .message.content[]? | select(.type == "tool_result" and .is_error != true)
        | .tool_use_id | select(. as $i | $ids | index($i))]
      | if length > 0 then "yes" else "no" end' "$RUN/claude/stream.jsonl" 2>/dev/null)"
  [ "$ran" = yes ] || ran="the stream shows no completed Bash run of the probe (claude exit ${crc})"
  # The branch's plugin is the one loaded: the init event lists metaswarm at --plugin-dir.
  pl="$(jq -r 'select(.type? == "system" and .subtype? == "init") | .plugins[]? | select(.name == "metaswarm") | .path' "$RUN/claude/stream.jsonl" 2>/dev/null | head -1)"
  pl_ok=no
  [ -n "$pl" ] && [ "$(cd "$pl" 2>/dev/null && pwd -P)" = "$PLUGIN" ] && pl_ok=yes
  PLUGIN_NOTE="; the init event lists metaswarm loaded from --plugin-dir"
  if [ "$ran" = yes ] && [ "$pl_ok" != yes ]; then
    ran="the init event does not list metaswarm loaded from the --plugin-dir checkout"
  fi
  lead_rows claude claude claude env:CLAUDECODE "$ran" "codex:$HAVE_CODEX" "antigravity:$HAVE_AGY"
  PLUGIN_NOTE=""
fi

# ---------------------------------------------------------------------------
# 2. Codex as lead
# ---------------------------------------------------------------------------
if [ "$HAVE_CODEX" != 1 ]; then
  for r in "codex lead: host" "codex lead: reviewers" "codex lead → claude review" "codex lead → antigravity review"; do
    row "$r" SKIPPED "codex not installed"
  done
else
  ads=""
  [ "$HAVE_CLAUDE" = 1 ] && ads="claude"
  [ "$HAVE_AGY" = 1 ] && ads="$ads antigravity"
  # shellcheck disable=SC2086
  write_probe codex $ads
  P="$RUN/codex/probe.sh"
  add=()
  PLUGIN_NOTE="; sandbox workspace-write at the run dir, network on, no extra writable roots"
  if [ "$STATE_DIRS" = 1 ]; then
    add=(--add-dir "$HOME/.claude" --add-dir "$HOME/.gemini")
    PLUGIN_NOTE="; sandbox workspace-write at the run dir, network on, extra writable roots \$HOME/.claude and \$HOME/.gemini (--codex-state-dirs)"
  fi
  crc=0
  bounded "$LEAD_T" /dev/null "$RUN/codex/stream.jsonl" "$RUN/codex/stream.err" in_dir "$RUN" \
    codex exec --json --skip-git-repo-check --sandbox workspace-write -C "$RUN" \
    -c sandbox_workspace_write.network_access=true ${add[@]+"${add[@]}"} \
    "$PREAMBLE run this shell command once and wait for it to finish (it takes a few minutes): bash $P — then reply with the last line it printed." || crc=$?
  ran="$(jq -s -r --arg p "$P" '
      [.[] | select(.type? == "item.completed" and .item.type? == "command_execution"
        and ((.item.command // "") | contains($p)) and .item.status? == "completed")]
      | if length > 0 then "yes" else "no" end' "$RUN/codex/stream.jsonl" 2>/dev/null)"
  [ "$ran" = yes ] || ran="the stream shows no completed command_execution of the probe (codex exit ${crc})"
  lead_rows codex codex codex env:CODEX "$ran" "claude:$HAVE_CLAUDE" "antigravity:$HAVE_AGY"
  PLUGIN_NOTE=""
fi

# ---------------------------------------------------------------------------
# 3. Harness summary under each host (skills/setup/SKILL.md "Harnesses label rule"; no model)
# ---------------------------------------------------------------------------
for h in claude codex antigravity; do
  others=""; absent=""
  for o in claude codex antigravity; do
    [ "$o" = "$h" ] && continue
    others="$others $o"
    case "$o" in claude) [ "$HAVE_CLAUDE" = 1 ] || absent="$absent claude" ;; codex) [ "$HAVE_CODEX" = 1 ] || absent="$absent codex" ;; antigravity) [ "$HAVE_AGY" = 1 ] || absent="$absent agy" ;; esac
  done
  if [ -n "$absent" ]; then
    row "summary under $h" SKIPPED "needs the other-family CLIs; not installed:$absent"
    continue
  fi
  (cd "$PROJ" && bash "$HOSTSH" reviewers --host "$h") > "$RUN/reviewers-$h.json" 2> /dev/null < /dev/null
  line="$(jq -r 'def dn: {claude: "Claude Code", codex: "Codex", antigravity: "Antigravity"}[.] // .;
      (.implement // []) as $i | [(.review // [])[] | select(. != "host")] as $hp
      | "\(1 + ($hp | length)) harness\(if ($hp | length) == 0 then "" else "es" end): \(.host | dn) (orchestrator)"
        + ($hp | map(. as $x | ", " + ($x | dn) + " (" + (if ($i | index($x)) != null then "review and coding" else "review" end) + ")") | join(""))' \
      "$RUN/reviewers-$h.json" 2>/dev/null)"
  helpers="$(jq -r '[(.review // [])[] | select(. != "host")] | sort | join(" ")' "$RUN/reviewers-$h.json" 2>/dev/null)"
  # shellcheck disable=SC2086 # split the list on purpose
  want="$(printf '%s\n' $others | sort | paste -sd' ' -)"
  if [ -z "$line" ]; then
    row "summary under $h" FAIL "metaswarm-host.sh reviewers --host $h gave no usable JSON"
  elif [ "$(jq -r .host "$RUN/reviewers-$h.json")" = "$h" ] && [ "$helpers" = "$want" ]; then
    row "summary under $h" PASS "$line"
  else
    row "summary under $h" FAIL "$line (expected 3 harnesses: helpers $want)"
  fi
done

[ "$ROWS_FAILED" -eq 0 ]
exit $?
