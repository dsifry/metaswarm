#!/usr/bin/env bash
# tests/antigravity/test-leads-guard.sh
# CI guard for the live proof tests/live/prove-leads.sh (issue #137, T20). The proof runs on a
# maintainer machine with the real claude, codex and agy; this suite runs it against fake CLIs and a
# fake plugin (--plugin) so its verdict rules hold everywhere:
#   - every row PASSes when the leads run the probe and the reviews return schema-valid verdicts;
#   - a lead whose probe never ran FAILs its rows, whatever the model says;
#   - a probe that ran without a matching stream event FAILs (files alone are not enough);
#   - a missing or invalid verdict FAILs its review row;
#   - an absent CLI gives SKIPPED rows with a reason and exit 0;
#   - no permission-skipping flag reaches claude or codex, and the scratch run dir is removed.

# shellcheck disable=SC2319 # check "<name>" $? after a test is this repo's suite pattern
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
PROVE="$ROOT/tests/live/prove-leads.sh"
PASS=0
FAIL=0
TMP="$(cd "$(mktemp -d)" && pwd -P)"
DONE=0
trap 'rm -rf "${TMP:?}"; [ "$DONE" = 1 ] || { echo "ABORTED before summary" >&2; exit 1; }' EXIT

check() { if [ "$2" -eq 0 ]; then PASS=$((PASS + 1)); echo "  PASS: $1"; else FAIL=$((FAIL + 1)); echo "  FAIL: $1"; fi; }

# --- fake plugin -----------------------------------------------------------
FP="$TMP/plugin"
mkdir -p "$FP/bin" "$FP/skills/external-tools/adapters"
cp "$ROOT/skills/external-tools/review-verdict.schema.json" "$FP/skills/external-tools/"
cat > "$FP/bin/metaswarm-host.sh" <<'EOF'
#!/usr/bin/env bash
host=""; sub=""; src=flag
while [ $# -gt 0 ]; do case "$1" in --host) host="$2"; shift 2 ;; *) sub="$1"; shift ;; esac; done
if [ -z "$host" ]; then
  if [ -n "${CODEX_THREAD_ID:-}" ]; then host=codex; src=env:CODEX
  elif [ "${CLAUDECODE:-}" = 1 ]; then host=claude; src=env:CLAUDECODE
  else host=unknown; src=none; fi
fi
if [ "$sub" = reviewers ]; then
  case "$host" in
    claude) r='["codex","antigravity","host"]' ;;
    codex) r='["antigravity","claude","host"]' ;;
    antigravity) r='["codex","claude","host"]' ;;
    *) r='["host"]' ;;
  esac
  printf '{"host":"%s","review":%s,"implement":["claude","host"],"excluded":[],"warnings":[]}\n' "$host" "$r"
else
  printf '{"host":"%s","family":"x","source":"%s","warnings":[]}\n' "$host" "$src"
fi
EOF
for a in claude antigravity; do
  cat > "$FP/skills/external-tools/adapters/$a.sh" <<EOF
#!/usr/bin/env bash
if [ "\${FAKE_BAD_VERDICT:-}" = $a ]; then
  echo '{"error_type":null,"verdict":{"verdict":"PASS","findings":[]}}'
else
  echo '{"error_type":null,"verdict":{"verdict":"PASS","summary":"ok","findings":[]}}'
fi
EOF
done
cat > "$FP/skills/external-tools/adapters/codex.sh" <<'EOF'
#!/usr/bin/env bash
t='```json
{"verdict":"PASS","summary":"ok","findings":[]}
```'
[ "${FAKE_BAD_VERDICT:-}" = codex ] && t='looks fine to me'
raw="$(jq -cn '{type:"thread.started"}'; jq -cn --arg t "$t" '{type:"item.completed",item:{type:"agent_message",text:$t}}')"
jq -cn --arg raw "$raw" '{error_type:null, raw_log:$raw}'
EOF
chmod +x "$FP/bin/"*.sh "$FP/skills/external-tools/adapters/"*.sh

# --- fake CLIs ---------------------------------------------------------------
FB="$TMP/fakebin"
mkdir -p "$FB"
ARGLOG="$TMP/args.log"
cat > "$FB/claude" <<EOF
#!/usr/bin/env bash
printf '%s\n' "claude \$*" >> "$ARGLOG"
[ "\${1:-}" = --version ] && { echo "2.1.345 (Claude Code)"; exit 0; }
prompt=""; pdir=""
while [ \$# -gt 0 ]; do case "\$1" in -p) prompt="\$2"; shift 2 ;; --plugin-dir) pdir="\$2"; shift 2 ;; *) shift ;; esac; done
probe="\$(printf '%s' "\$prompt" | grep -oE 'bash /[^ ]+probe[.]sh' | head -1 | sed 's/^bash //')"
jq -cn --arg p "\$pdir" '{type:"system",subtype:"init",plugins:[{name:"metaswarm",path:\$p}]}'
if [ "\${FAKE_NOPROBE:-}" = claude ]; then
  echo '{"type":"result","subtype":"success","result":"host claude; reviewers codex, antigravity; both verdicts PASS"}'
  exit 0
fi
CLAUDECODE=1 bash "\$probe" > /dev/null 2>&1
[ "\${FAKE_NOSTREAM:-}" = claude ] && exit 0
jq -cn --arg c "bash \$probe" '{type:"assistant",message:{content:[{type:"tool_use",id:"t1",name:"Bash",input:{command:\$c}}]}}'
echo '{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"t1","is_error":false}]}}'
echo '{"type":"result","subtype":"success"}'
EOF
cat > "$FB/codex" <<EOF
#!/usr/bin/env bash
printf '%s\n' "codex \$*" >> "$ARGLOG"
[ "\${1:-}" = --version ] && { echo "codex-cli 0.177.4"; exit 0; }
for prompt in "\$@"; do :; done
probe="\$(printf '%s' "\$prompt" | grep -oE 'bash /[^ ]+probe[.]sh' | head -1 | sed 's/^bash //')"
[ "\${FAKE_NOPROBE:-}" = codex ] && { echo '{"type":"item.completed","item":{"type":"agent_message","text":"probe done"}}'; exit 0; }
CODEX_THREAD_ID=fake bash "\$probe" > /dev/null 2>&1
[ "\${FAKE_NOSTREAM:-}" = codex ] && exit 0
jq -cn --arg c "/bin/zsh -lc 'bash \$probe'" '{type:"item.completed",item:{type:"command_execution",command:\$c,exit_code:0,status:"completed"}}'
EOF
printf '#!/usr/bin/env bash\necho 1.5.30\n' > "$FB/agy"
chmod +x "$FB/claude" "$FB/codex" "$FB/agy"
TOOLS="$TMP/tools"
mkdir -p "$TOOLS"
for t in jq git; do ln -s "$(command -v "$t")" "$TOOLS/$t"; done
BASEPATH="$TOOLS:/usr/bin:/bin:/usr/sbin:/sbin"

# run_prove <name> [VAR=value...]: runs the proof against the fakes; output in $TMP/<name>.out.
run_prove() {
  local name="$1"
  shift
  mkdir -p "$TMP/scratch-$name"
  env "$@" PATH="${FAKE_PATH:-$FB:$BASEPATH}" LEADS_REVIEW_TIMEOUT=30 LEADS_LEAD_TIMEOUT=60 \
    bash "$PROVE" --plugin "$FP" --scratch "$TMP/scratch-$name" > "$TMP/$name.out" 2> "$TMP/$name.err"
}
result() { awk -F' [|] ' -v r="$2" '$1 == r { print $2 }' "$TMP/$1.out"; }

echo "prove-leads.sh against fakes"

run_prove allpass; rc=$?
[ "$rc" -eq 0 ]; check "all rows pass: exit 0" $?
n="$(grep -c ' | PASS | ' "$TMP/allpass.out")"
[ "$n" -eq 12 ] && ! grep -qE ' [|] (FAIL|SKIPPED) [|] ' "$TMP/allpass.out"; check "all rows pass: 12 PASS rows, no FAIL/SKIPPED (got $n)" $?
grep -q '^summary under antigravity | PASS | 3 harnesses: Antigravity (orchestrator), Codex (review), Claude Code (review and coding)$' "$TMP/allpass.out"
check "summary line follows the Harnesses label rule" $?
grep -q '^claude lead → codex review | PASS | .*parsed from .raw_log' "$TMP/allpass.out"; check "codex verdict parsed from raw_log" $?
[ -z "$(ls -A "$TMP/scratch-allpass")" ]; check "the scratch run dir is removed" $?
! grep -qiE 'dangerously|bypass|skip-permissions' "$ARGLOG"; check "no permission-skipping flag reaches claude or codex" $?
grep -q -- '--allowedTools Bash(bash /.*/claude/probe.sh) Read(/' "$ARGLOG"; check "claude gets only the scoped allow rules" $?

run_prove noprobe FAKE_NOPROBE=claude; rc=$?
[ "$rc" -eq 1 ]; check "claude probe never ran: exit 1" $?
for r in "claude lead: host" "claude lead: reviewers" "claude lead → codex review" "claude lead → antigravity review"; do
  [ "$(result noprobe "$r")" = FAIL ]; check "claude probe never ran: '$r' FAILs (the model's words alone)" $?
done
[ "$(result noprobe "codex lead: host")" = PASS ]; check "claude probe never ran: codex rows unaffected" $?

run_prove nostream FAKE_NOSTREAM=codex; rc=$?
[ "$rc" -eq 1 ] && [ "$(result nostream "codex lead: host")" = FAIL ] && [ "$(result nostream "codex lead → claude review")" = FAIL ]
check "codex probe files without a stream event: rows FAIL" $?

run_prove badagy FAKE_BAD_VERDICT=antigravity; rc=$?
[ "$rc" -eq 1 ] && [ "$(result badagy "claude lead → antigravity review")" = FAIL ] &&
  [ "$(result badagy "codex lead → antigravity review")" = FAIL ] && [ "$(result badagy "codex lead → claude review")" = PASS ]
check "a verdict missing a required key FAILs its review rows only" $?

run_prove badcodex FAKE_BAD_VERDICT=codex; rc=$?
[ "$rc" -eq 1 ] && [ "$(result badcodex "claude lead → codex review")" = FAIL ]
check "a codex review with no JSON verdict FAILs" $?

NOCODEX="$TMP/nocodex"
mkdir -p "$NOCODEX"
ln -s "$FB/claude" "$NOCODEX/claude"
ln -s "$FB/agy" "$NOCODEX/agy"
FAKE_PATH="$NOCODEX:$BASEPATH" run_prove absent; rc=$?
[ "$rc" -eq 0 ] && [ "$(result absent "codex lead: host")" = SKIPPED ] && [ "$(result absent "claude lead → codex review")" = SKIPPED ] &&
  [ "$(result absent "summary under claude")" = SKIPPED ] && [ "$(result absent "claude lead: host")" = PASS ]
check "an absent CLI gives SKIPPED rows and exit 0" $?
grep -q '^codex lead: host | SKIPPED | codex not installed$' "$TMP/absent.out"; check "SKIPPED rows carry a reason" $?

DONE=1
echo ""
echo "Results: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
