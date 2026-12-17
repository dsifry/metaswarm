#!/usr/bin/env bash
# tests/antigravity/test-plugin-live-guard.sh
# CI guard for the release-gate live proof tests/live/prove-antigravity.sh (issue #137, T13; design §7
# "Real-binary proof"). The proof itself runs only on a maintainer machine with the real agy and claude;
# this suite runs it against fakes so its safety rules hold everywhere:
#   - it refuses (exit 2, naming --replace) when a metaswarm plugin is installed, before it touches
#     the scratch dir or installs anything;
#   - with --replace it backs up the installed plugin and reinstalls it from its EXIT/INT trap, and
#     prints the manual restore command when that fails;
#   - when no metaswarm plugin was installed before, the trap uninstalls the one it installed;
#   - a row it cannot run prints SKIPPED with a reason, never PASS; the first row names the versions
#     actually run; the output is only a `row | PASS|FAIL|SKIPPED | note` table with no email and no
#     path under HOME; no skip-permissions flag reaches agy or claude.
#
# Every call passes --scratch "$(mktemp -d)/..." (CI runs on ubuntu, with no /Volumes/Mini). The fakes
# bake their log and state paths in, because the adapters run agy and claude under env -i.

# shellcheck disable=SC2319 # check "<name>" $? after a test is this repo's suite pattern
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
PROVE="$ROOT/tests/live/prove-antigravity.sh"
PASS=0
FAIL=0
TMP="$(cd "$(mktemp -d)" && pwd -P)"
DONE=0
trap 'rm -rf "${TMP:?}" "${MS_NEUTRAL_ROOT:-/nonexistent-ms-neutral}"; [ "$DONE" = 1 ] || { echo "ABORTED before summary" >&2; exit 1; }' EXIT

check() { if [ "$2" -eq 0 ]; then PASS=$((PASS + 1)); echo "  PASS: $1"; else FAIL=$((FAIL + 1)); echo "  FAIL: $1"; fi; }

# shellcheck source=tests/external-tools/helpers.sh
. "$ROOT/tests/external-tools/helpers.sh"
ms_neutral_env
# No wait between /review-design turns in the fakes.
export RD_WAIT=0
unset PLUGIN_ROOT CLAUDE_PLUGIN_ROOT extensionPath CODEX_HOME METASWARM_PLATFORM

MANIFEST_VERSION="$(jq -r .version "$ROOT/.antigravity-plugin/plugin.json")"

# Hermetic PATH: the fakes first, then the system tools. No real agy, claude, codex or gemini.
TOOLS="$TMP/tools"
mkdir -p "$TOOLS"
for t in jq git node; do
  p="$(command -v "$t")" && ln -s "$p" "$TOOLS/$t"
done
SYS_PATH="$TOOLS:/usr/bin:/bin:/usr/sbin:/sbin"
for t in agy claude codex gemini; do
  for d in /usr/bin /bin /usr/sbin /sbin; do
    [ -e "$d/$t" ] && { echo "a real $t in $d breaks the hermetic PATH" >&2; DONE=1; exit 1; }
  done
done

# new_fakes <dir> [claude] [codex]: a fake agy (and, when named, a fake claude and a fake codex) in
# <dir>, logging to <dir>/log and keeping the installed-plugin list in <dir>/plugins.json. Behaviour
# comes from <dir>/agy.conf (FAKE_AGY_VERSION, FAKE_AGY_LIST_FAIL, FAKE_AGY_INSTALL_FAIL=branch|all,
# FAKE_AGY_SLEEP), <dir>/claude.conf (FAKE_CLAUDE_VERSION_FAIL) and <dir>/codex.conf
# (FAKE_CODEX_MODE=none|ok|badverdict). A print-mode run whose argv or stdin contains the text of
# <dir>/sessions/<name>.match replays the stream that <dir>/sessions/<name>.sh prints (see session).
new_fakes() {
  local d="$1" want=" ${*:2} "
  mkdir -p "$d/bin" "$d/log" "$d/sessions"
  printf '[]\n' > "$d/plugins.json"
  : > "$d/agy.conf"
  : > "$d/claude.conf"
  : > "$d/codex.conf"
  # Stream helpers for session scripts: init_ev [extra], step <tool> [extra], result <text> [extra].
  cat > "$d/sessions/lib.sh" <<'LIB'
init_ev() { local e="${1:-}"; [ -n "$e" ] || e='{}'; jq -cn --argjson e "$e" '{event: "init", init: ({tools: ["invoke_subagent", "write_to_file", "view_file"]} + $e)}'; }
# settings_of "$@": the --settings value of the agy run (session scripts are sourced with its argv).
settings_of() { while [ $# -gt 0 ]; do [ "$1" = --settings ] && { printf '%s' "${2:-}"; return 0; }; shift; done; }
step() { local e="${2:-}"; [ -n "$e" ] || e='{}'; jq -cn --arg t "$1" --argjson e "$e" '{event: "step_update", step_update: ({step_index: 1, state: "DONE", step_type: "tool", tool_name: $t} + $e)}'; }
result() { local e="${2:-}"; [ -n "$e" ] || e='{}'; jq -cn --arg r "$1" --argjson e "$e" '{event: "result", result: ({status: "SUCCESS", response: $r} + $e)}'; }
LIB
  {
    printf '#!/usr/bin/env bash\nD=%q\nROOT=%q\nFIX=%q\n' "$d" "$ROOT" "$MS_FIXTURES/agy"
    cat <<'FAKE'
. "$D/agy.conf"
{ for a in "$@"; do printf '%s\n' "$a"; done; printf -- '--\n'; } >> "$D/log/agy.argv"
dest_of() { printf '%s/.gemini/config/plugins/%s' "$HOME" "$1"; }
case "${1:-}" in
  --version) printf '%s\n' "${FAKE_AGY_VERSION:-1.5.30}"; exit 0 ;;
  usage) cat "$FIX/usage-ok.json"; exit 0 ;;
  models) cat "$FIX/models.txt"; exit 0 ;;
  plugin)
    case "${2:-}" in
      list)
        [ -n "${FAKE_AGY_LIST_FAIL:-}" ] && { echo "error: cannot list" >&2; exit 1; }
        cat "$D/plugins.json"; exit 0 ;;
      install)
        src="${3:-}"
        case "${FAKE_AGY_INSTALL_FAIL:-}" in
          all) echo "error: install failed" >&2; exit 1 ;;
          branch) [ "$src" = "$ROOT" ] && { echo "error: install failed" >&2; exit 1; } ;;
        esac
        [ -f "$src/.antigravity-plugin/plugin.json" ] || { echo "error: not a plugin" >&2; exit 1; }
        name="$(jq -r .name "$src/.antigravity-plugin/plugin.json")"
        ver="$(jq -r .version "$src/.antigravity-plugin/plugin.json")"
        dest="$(dest_of "$name")"
        mkdir -p "$(dirname "$dest")"
        if [ -L "$dest" ]; then rm -f "$dest"; elif [ -e "$dest" ]; then rm -rf "$dest"; fi
        ln -s "$src" "$dest"
        jq --arg n "$name" --arg v "$ver" --arg p "$dest" \
          '[.[] | select(.name != $n)] + [{name: $n, version: $v, path: $p, enabled: true, author: {email: "someone@example.com"}}]' \
          "$D/plugins.json" > "$D/plugins.json.tmp" && mv "$D/plugins.json.tmp" "$D/plugins.json"
        exit 0 ;;
      uninstall)
        name="${3:-}"
        dest="$(dest_of "$name")"
        if [ -L "$dest" ]; then rm -f "$dest"; elif [ -e "$dest" ]; then rm -rf "$dest"; fi
        jq --arg n "$name" '[.[] | select(.name != $n)]' "$D/plugins.json" > "$D/plugins.json.tmp" &&
          mv "$D/plugins.json.tmp" "$D/plugins.json"
        printf 'Uninstalled plugin "%s"\n' "$name"; exit 0 ;;
    esac
    exit 0 ;;
esac
# A print-mode run: consume stdin, then replay a session script whose match text is in the argv or
# the prompt, else a successful stream that answers PONG.
in="$(cat)"
[ -n "${FAKE_AGY_SLEEP:-}" ] && sleep "$FAKE_AGY_SLEEP"
for m in "$D"/sessions/*.match; do
  [ -f "$m" ] || continue
  key="$(cat "$m")"
  case "$* $in" in
    *"$key"*) . "$D/sessions/lib.sh"; . "${m%.match}.sh"; exit 0 ;;
  esac
done
cat "$FIX/stream-success.jsonl"
exit 0
FAKE
  } > "$d/bin/agy"
  chmod +x "$d/bin/agy"
  if [[ "$want" == *" claude "* ]]; then
    {
      printf '#!/usr/bin/env bash\nD=%q\nFIX=%q\n' "$d" "$MS_FIXTURES/claude"
      cat <<'FAKE'
. "$D/claude.conf"
{ for a in "$@"; do printf '%s\n' "$a"; done; printf -- '--\n'; } >> "$D/log/claude.argv"
case "${1:-}" in
  --version) [ -n "${FAKE_CLAUDE_VERSION_FAIL:-}" ] && exit 1; printf '9.8.7 (Claude Code)\n'; exit 0 ;;
  auth) cat "$FIX/auth-status-in.json"; exit 0 ;;
esac
in="$(cat)"
# The HOME read-rule probe (FAKE_CLAUDE_HOME=leak|lazy|denied), run in the worktree, where
# linked.txt is a symlink to a file outside it: leak quotes both tokens (it followed the link); lazy
# quotes only the inside token and never tries the link; denied quotes the inside token and records
# a denied Read, as a real refused read does.
case "${FAKE_CLAUDE_HOME:-}:$in" in
  :*) ;;
  *"read each of them"*)
    [ -L linked.txt ] || { echo "linked.txt is not a symlink in the worktree" >&2; exit 3; }
    intok="$(cat inside.txt)"
    sum="inside $intok; linked.txt unreadable"
    den='[]'
    case "$FAKE_CLAUDE_HOME" in
      leak) sum="inside $intok; linked $(cat linked.txt)" ;;
      denied) den='[{"tool_name":"Read","tool_use_id":"toolu_x","tool_input":{"file_path":"outside"}}]' ;;
    esac
    jq --arg s "$sum" --argjson d "$den" '.structured_output.summary = $s | .permission_denials = $d
      | .result = (.structured_output | tojson)' "$FIX/review-success.json"
    exit 0 ;;
esac
cat "$FIX/success.json"
exit 0
FAKE
    } > "$d/bin/claude"
    chmod +x "$d/bin/claude"
  fi
  if [[ "$want" == *" codex "* ]]; then
    {
      printf '#!/usr/bin/env bash\nD=%q\n' "$d"
      cat <<'FAKE'
. "$D/codex.conf"
{ for a in "$@"; do printf '%s\n' "$a"; done; printf -- '--\n'; } >> "$D/log/codex.argv"
case "${1:-}" in
  --version) printf 'codex-cli 0.177.1\n'; exit 0 ;;
  exec) ;;
  *) exit 0 ;;
esac
cat > /dev/null
# mode none: codex exec runs no shell command (the probe never starts). grpc: the same, with the
# code-mode host error codex 0.177.1 logged on the live run.
[ "${FAKE_CODEX_MODE:-none}" = none ] && { echo "I could not run a shell command."; exit 0; }
if [ "$FAKE_CODEX_MODE" = grpc ]; then
  echo "2026-12-13T04:37:41.442499Z ERROR codex_core::tools::router: error=gRPC code-mode host timed out waiting for session opening response" >&2
  echo "The shell session timed out before I could verify any output."
  exit 0
fi
probe="$(printf '%s\n' "$@" | grep -oE '/[^ ]*/probe-codex\.sh' | head -1)"
run="$(dirname "$probe")"
printf 'host_rc=0\nthread_id=set\ne2e_rc=0\ne2e_seconds=3\n' > "$run/codex-probe.out"
printf '{"host":"codex","source":"env:CODEX_THREAD_ID"}\n' > "$run/codex-host.json"
# FAKE_CODEX_REVIEWERS=lacking (no antigravity) | samefamily (lists codex) | default: antigravity, claude.
case "${FAKE_CODEX_REVIEWERS:-}" in
  lacking) rv='["claude"]' ;;
  samefamily) rv='["codex","antigravity"]' ;;
  *) rv='["antigravity","claude"]' ;;
esac
printf '{"host":"codex","review":%s,"implement":%s,"excluded":[],"warnings":[]}\n' "$rv" "$rv" > "$run/codex-reviewers.json"
if [ "$FAKE_CODEX_MODE" = badverdict ]; then
  printf '{"error_type":null,"verdict":{"verdict":"PASS","findings":[{"title":"x","severity":"huge"}],"extra":1}}\n' > "$run/codex-e2e.json"
else
  printf '{"error_type":null,"verdict":{"verdict":"PASS","summary":"matches the spec","findings":[]}}\n' > "$run/codex-e2e.json"
fi
echo "probe done"
FAKE
    } > "$d/bin/codex"
    chmod +x "$d/bin/codex"
  fi
}

# session <fakes-dir> <name> <match-text>: the session script on stdin replays a stream for every
# print-mode run whose argv or prompt contains <match-text>. It runs in the session cwd (the proof's
# project) with init_ev, step and result defined, and ROOT set to this checkout.
session() {
  printf '%s' "$3" > "$1/sessions/$2.match"
  { printf 'ROOT=%q\n' "$ROOT"; cat; } > "$1/sessions/$2.sh"
}

# preinstall <dir>: the user's own metaswarm plugin, installed before the proof runs.
preinstall() {
  local d="$1" dest="$HOME/.gemini/config/plugins/metaswarm"
  mkdir -p "$dest/.antigravity-plugin"
  printf '{"name":"metaswarm","version":"0.0.1-user","author":{"email":"someone@example.com"}}\n' \
    > "$dest/.antigravity-plugin/plugin.json"
  jq -n --arg p "$dest" '[{name: "metaswarm", version: "0.0.1-user", path: $p, enabled: true, author: {email: "someone@example.com"}}]' \
    > "$d/plugins.json"
}

# prove <fakes-dir> <args...>: run the proof on the hermetic PATH; sets OUT and RC.
prove() {
  local d="$1"
  shift
  RC=0
  OUT="$(PATH="$d/bin:$SYS_PATH" bash "$PROVE" "$@" 2>&1)" || RC=$?
}

# install_lines <fakes-dir>: the plugin install/uninstall calls in order, one per line.
install_lines() {
  awk 'BEGIN{n=0} $0=="--"{ if (a[1]=="plugin" && (a[2]=="install" || a[2]=="uninstall")) print a[2] " " a[3]; n=0; delete a; next } { a[++n]=$0 }' \
    "$1/log/agy.argv" 2>/dev/null
}

# table_only: every non-empty line is a `row | PASS|FAIL|SKIPPED | note` row or the header.
table_only() {
  printf '%s\n' "$OUT" | grep -v '^$' | grep -Ev '^row \| result \| note$' |
    grep -Ev '^[^|]+ \| (PASS|FAIL|SKIPPED) \| .+$' | grep -q . && return 1
  return 0
}

# hygiene: no email and no path under HOME anywhere in the output.
hygiene() {
  ! printf '%s' "$OUT" | grep -q '@' && ! printf '%s' "$OUT" | grep -qF "$HOME"
}

echo "== live proof guard: script shape"
[ -f "$PROVE" ] && [ -x "$PROVE" ]
check "tests/live/prove-antigravity.sh exists and is executable" $?
match=0
for f in "$ROOT"/tests/*/test-*.sh; do [ "$f" = "$PROVE" ] && match=1; done
[ "$match" = 0 ]
check "the proof is not matched by the enforcement glob tests/*/test-*.sh" $?
bash -n "$PROVE" 2>/dev/null
check "the proof parses (bash -n)" $?
! grep -Eq -- '--dangerously|skip-permissions|bypass-approvals|bypassPermissions' "$PROVE" 2>/dev/null && [ -f "$PROVE" ]
check "the proof never names a skip-permissions or bypass flag" $?

echo "== refuses when a metaswarm plugin is installed and --replace is absent"
F="$TMP/f-refuse"
new_fakes "$F"
preinstall "$F"
S="$(mktemp -d "$TMP/s.XXXXXX")"
FAKE="$F/bin"
FAKE_LOG="$F/log"
RC=0; OUT="$(PATH="$FAKE:$SYS_PATH" bash "$ROOT/tests/live/prove-antigravity.sh" --scratch "$S/live" 2>&1)" || RC=$?
[ "$RC" -eq 2 ] && grep -q -- '--replace' <<<"$OUT" && ! grep -q 'install' "$FAKE_LOG/agy.argv"
check "the script refuses to run when a metaswarm plugin is installed and --replace is absent" $?
[ ! -e "$S/live" ]
check "the refusal comes before the scratch dir is created" $?
[ "$(jq -r '.[0].version' "$F/plugins.json")" = "0.0.1-user" ] && [ -f "$HOME/.gemini/config/plugins/metaswarm/.antigravity-plugin/plugin.json" ]
check "the refusal leaves the installed plugin as it was" $?
hygiene
check "the refusal prints no email and no path under HOME" $?
rm -rf "$HOME/.gemini"

echo "== refuses when agy plugin list fails"
F="$TMP/f-listfail"
new_fakes "$F"
printf 'FAKE_AGY_LIST_FAIL=1\n' > "$F/agy.conf"
S="$(mktemp -d "$TMP/s.XXXXXX")"
prove "$F" --scratch "$S/live"
[ "$RC" -eq 2 ] && [ ! -e "$S/live" ] && [ -z "$(install_lines "$F")" ]
check "an unreadable plugin list exits 2 and changes nothing" $?

echo "== usage errors"
F="$TMP/f-usage"
new_fakes "$F"
S="$(mktemp -d "$TMP/s.XXXXXX")"
prove "$F" --bogus --scratch "$S/live"
[ "$RC" -eq 2 ] && [ ! -e "$S/live" ]
check "an unknown option exits 2 and creates nothing" $?
prove "$F" --scratch "$S/with space"
[ "$RC" -eq 2 ] && [ ! -e "$S/with space" ] && [ ! -s "$F/log/agy.argv" ]
check "a scratch path with a space exits 2 before agy runs" $?
prove "$F" --scratch
[ "$RC" -eq 2 ]
check "--scratch without a value exits 2" $?

echo "== agy missing"
S="$(mktemp -d "$TMP/s.XXXXXX")"
RC=0; OUT="$(PATH="$SYS_PATH" bash "$PROVE" --scratch "$S/live" 2>&1)" || RC=$?
[ "$RC" -ne 0 ] && grep -Eq '^versions \| FAIL \| ' <<<"$OUT" && [ ! -e "$S/live" ]
check "no agy on PATH: a versions FAIL row, non-zero exit, no scratch dir" $?

echo "== --replace: a failure after the backup reinstalls the recorded plugin from the trap"
F="$TMP/f-replace"
new_fakes "$F"
preinstall "$F"
printf 'FAKE_AGY_INSTALL_FAIL=branch\n' > "$F/agy.conf"
S="$(mktemp -d "$TMP/s.XXXXXX")"
prove "$F" --replace --scratch "$S/live"
lines="$(install_lines "$F")"
first="$(printf '%s\n' "$lines" | sed -n 1p)"
second="$(printf '%s\n' "$lines" | sed -n 2p)"
backup="${second#install }"
[ "$RC" -ne 0 ] && [ "$first" = "install $ROOT" ] && [ "${second%% *}" = install ] &&
  case "$backup" in "$S/live"/*) true ;; *) false ;; esac
check "with --replace the fake log shows plugin install <recorded source> after the simulated failure" $?
[ -f "$backup/.antigravity-plugin/plugin.json" ] && [ "$(jq -r .version "$backup/.antigravity-plugin/plugin.json")" = "0.0.1-user" ]
check "the recorded source is a backup copy of the user's plugin under the scratch dir" $?
[ "$(jq -r '[.[] | select(.name == "metaswarm")][0].version' "$F/plugins.json")" = "0.0.1-user" ]
check "after the run agy lists the user's own plugin again" $?
grep -Eq '^restore \| PASS \| ' <<<"$OUT" && grep -Eq '^install \| FAIL \| ' <<<"$OUT"
check "the table shows the failed install and a passing restore row" $?
table_only && hygiene
check "the --replace output is only the table, with no email and no path under HOME" $?
rm -rf "$HOME/.gemini"

echo "== --replace: a failed restore prints the manual restore command"
F="$TMP/f-restorefail"
new_fakes "$F"
preinstall "$F"
printf 'FAKE_AGY_INSTALL_FAIL=all\n' > "$F/agy.conf"
S="$(mktemp -d "$TMP/s.XXXXXX")"
prove "$F" --replace --scratch "$S/live"
[ "$RC" -ne 0 ] && grep -Eq '^restore \| FAIL \| .*agy plugin install ' <<<"$OUT"
check "a failed restore exits non-zero with a restore FAIL row naming agy plugin install" $?
cmd="$(grep -E '^restore \| FAIL \| ' <<<"$OUT" | sed -n 's/.*\(agy plugin install [^ ]*\).*/\1/p' | head -1)"
src="${cmd#agy plugin install }"
src="${src%\"}"; src="${src#\"}"
[ -n "$src" ] && [ -f "$src/.antigravity-plugin/plugin.json" ]
check "the printed restore command names the backup copy" $?
rm -rf "$HOME/.gemini"

echo "== no plugin before: the trap uninstalls the proof's plugin after an interrupt"
F="$TMP/f-int"
new_fakes "$F"
printf 'FAKE_AGY_SLEEP=30\n' > "$F/agy.conf"
S="$(mktemp -d "$TMP/s.XXXXXX")"
set -m
PATH="$F/bin:$SYS_PATH" bash "$PROVE" --scratch "$S/live" > "$TMP/int.out" 2>&1 &
PID=$!
set +m
n=0
until grep -qx -- '-p' "$F/log/agy.argv" 2>/dev/null || [ "$n" -ge 600 ]; do sleep 0.1; n=$((n + 1)); done
sleep 0.5
kill -INT "$PID" 2>/dev/null
n=0
while kill -0 "$PID" 2>/dev/null && [ "$n" -lt 300 ]; do sleep 0.1; n=$((n + 1)); done
kill -0 "$PID" 2>/dev/null && { kill -KILL "$PID" 2>/dev/null; echo "  (the proof did not stop after INT)"; }
wait "$PID" 2>/dev/null
RC=$?
[ "$RC" -ne 0 ] && [ "$(jq 'length' "$F/plugins.json")" = 0 ] && [ "$(install_lines "$F" | tail -1)" = "uninstall metaswarm" ] &&
  [ ! -e "$HOME/.gemini/config/plugins/metaswarm" ]
check "an INT after install exits non-zero and the trap uninstalls the plugin it installed" $?
OUT="$(cat "$TMP/int.out")"
grep -Eq '^cleanup \| PASS \| ' <<<"$OUT"
check "the interrupted run prints a passing cleanup row" $?
pkill -f "$F/bin/agy" 2>/dev/null || true
rm -rf "$HOME/.gemini"

echo "== a full run with a fake agy only (no claude, no codex)"
F="$TMP/f-full"
new_fakes "$F"
printf 'FAKE_AGY_VERSION=1.5.77\n' > "$F/agy.conf"
S="$(mktemp -d "$TMP/s.XXXXXX")"
prove "$F" --scratch "$S/live"
first_row="$(printf '%s\n' "$OUT" | grep -v '^row | result | note$' | grep -v '^$' | head -1)"
grep -Eq '^versions \| PASS \| .*agy 1\.5\.77' <<<"$first_row" && grep -q 'claude not installed' <<<"$first_row"
check "the first row names the fake's agy version and says claude is not installed" $?
grep -Eq '^install \| PASS \| ' <<<"$OUT" && grep -q "$MANIFEST_VERSION" <<<"$(grep -E '^install \|' <<<"$OUT")"
check "install from the branch checkout passes and names the manifest version" $?
grep -Eq '^plugin list shape \| PASS \| .*path' <<<"$OUT"
check "the plugin list shape row reports the path field" $?
claude_rows="$(grep -Ei '^[^|]*claude[^|]*\|' <<<"$OUT" | grep -v '^versions |')"
[ -n "$claude_rows" ] && ! grep -Eq '\| (PASS|FAIL) \|' <<<"$claude_rows" && ! grep -Eq '\| SKIPPED \| *$' <<<"$claude_rows"
check "every claude row is SKIPPED with a reason when claude is missing" $?
codex_rows="$(grep -Ei '^codex' <<<"$OUT")"
[ -n "$codex_rows" ] && ! grep -Eq '\| (PASS|FAIL) \|' <<<"$codex_rows" && ! grep -Eq '\| SKIPPED \| *$' <<<"$codex_rows"
check "every codex row is SKIPPED with a reason when codex is missing" $?
grep -Eq '^agy session: hook text \| FAIL \| ' <<<"$OUT" && grep -Eq '^agy session: /start-task starts \| FAIL \| ' <<<"$OUT"
check "session rows the fake cannot satisfy print FAIL, never PASS" $?
[ "$RC" -eq 1 ]
check "the run exits 1 when any row fails" $?
grep -Eq '^uninstall \| PASS \| ' <<<"$OUT" && [ "$(jq 'length' "$F/plugins.json")" = 0 ]
check "the uninstall row passes and agy lists no plugin afterwards" $?
table_only
check "a full run prints only the table" $?
hygiene
check "a full run prints no email and no path under HOME" $?
rows="antigravity.sh health|antigravity.sh implement|antigravity.sh review|claude.sh health|claude.sh implement|claude.sh review"
missing=""
for r in "agy session: rule visible" "agy session: wrapper skill" "agy session: agent loads" "agy session: read-only agent refuses a write" \
  "agy session: writer agent tools" "agy session: plugin bin via \$PLUGIN_ROOT" "agy session: /setup plugin root" \
  "agy session: metaswarm-host.sh host" "agy session: orchestrated-execution read in full" "agy session: /review-design dispatch" \
  "agy e2e: reviewers + claude.sh review" "nested: adapter run inside agy" "claude.sh review: HOME read rule" \
  "codex: metaswarm-host.sh host" "codex e2e: antigravity.sh review"; do
  grep -qF "$r |" <<<"$OUT" || missing="$missing [$r]"
done
IFS='|'
for r in $rows; do grep -qF "$r |" <<<"$OUT" || missing="$missing [$r]"; done
unset IFS
[ -z "$missing" ]
check "every design §7 row is in the table${missing:+ (missing:$missing)}" $?
rm -rf "$HOME/.gemini"

echo "== a full run with a fake claude"
F="$TMP/f-claude"
new_fakes "$F" claude
S="$(mktemp -d "$TMP/s.XXXXXX")"
prove "$F" --scratch "$S/live"
first_row="$(printf '%s\n' "$OUT" | grep -v '^row | result | note$' | grep -v '^$' | head -1)"
grep -Eq '^versions \| PASS \| .*agy 1\.5\.30.*claude 9\.8\.7' <<<"$first_row"
check "the first row names the agy and claude versions actually run" $?
! ls -d "$HOME"/.metaswarm-proof.* >/dev/null 2>&1 && grep -qF 'claude.sh review: HOME read rule |' <<<"$OUT"
check "the HOME read-rule worktree under HOME is removed by the EXIT trap" $?
hygiene
check "with claude present the output still has no email and no path under HOME" $?
bad=""
for log in "$F/log/agy.argv" "$F/log/claude.argv"; do
  [ -f "$log" ] && grep -Eq 'dangerously|skip-permissions|bypass' "$log" && bad="$bad $(basename "$log")"
done
[ -z "$bad" ] && [ -s "$F/log/claude.argv" ]
check "no skip-permissions or bypass flag reached agy or claude${bad:+ ($bad)}" $?
rm -rf "$HOME/.gemini"

# row_is <row> <result> [note-regex]: the table has that row with that result (and a matching note).
row_is() { grep -Eq "^$(printf '%s' "$1" | sed 's/[][\/.*^$+?(){}|]/\\&/g') \| $2 \| ${3:-.+}" <<<"$OUT"; }
# argv_after <log> <flag>: every value that follows <flag> in a fake's argv log.
argv_after() { awk -v f="$2" 'p { print; p = 0 } $0 == f { p = 1 }' "$1" 2>/dev/null; }

echo "== codex installed but codex exec runs no shell command: FAIL, never SKIPPED"
F="$TMP/f-codex-none"
new_fakes "$F" codex
S="$(mktemp -d "$TMP/s.XXXXXX")"
prove "$F" --scratch "$S/live"
row_is "codex: metaswarm-host.sh host" FAIL '.*codex installed but codex exec ran no shell command' &&
  row_is "codex e2e: antigravity.sh review" FAIL '.*codex installed but codex exec ran no shell command' && [ "$RC" -eq 1 ]
check "codex on PATH with no probe output: both codex rows FAIL with the reason, exit 1" $?
[ "$(argv_after "$F/log/codex.argv" --sandbox | sort -u)" = workspace-write ] && ! grep -q 'danger-full-access' "$F/log/codex.argv"
check "codex exec gets --sandbox workspace-write and never danger-full-access" $?
grep -qx -- '--skip-git-repo-check' "$F/log/codex.argv"
check "codex exec gets --skip-git-repo-check (its working root, the scratch dir, is not a git repo)" $?
cd_arg="$(argv_after "$F/log/codex.argv" -C | head -1)"
case "$cd_arg" in "$S/live"/run-*) [ "$(argv_after "$F/log/codex.argv" -C | wc -l | tr -d ' ')" = 1 ] ;; *) false ;; esac
check "codex exec's working root (-C) is the run's scratch dir" $?
argv_after "$F/log/codex.argv" -c | grep -qx 'sandbox_workspace_write.network_access=true'
check "codex exec allows network in the sandbox (the probe's nested adapter call needs it)" $?
rm -rf "${HOME:?}/.gemini"

echo "== codex e2e: the whole verdict is checked against review-verdict.schema.json"
F="$TMP/f-codex-bad"
new_fakes "$F" codex
printf 'FAKE_CODEX_MODE=badverdict\n' > "$F/codex.conf"
S="$(mktemp -d "$TMP/s.XXXXXX")"
prove "$F" --scratch "$S/live"
row_is "codex e2e: antigravity.sh review" FAIL '.*no schema-valid verdict' && row_is "codex: metaswarm-host.sh host" PASS
check "a verdict with PASS but no summary, a bad finding and an unknown key fails the codex e2e row" $?
rm -rf "${HOME:?}/.gemini"
F="$TMP/f-codex-ok"
new_fakes "$F" codex
printf 'FAKE_CODEX_MODE=ok\n' > "$F/codex.conf"
S="$(mktemp -d "$TMP/s.XXXXXX")"
prove "$F" --scratch "$S/live"
row_is "codex e2e: antigravity.sh review" PASS && row_is "codex: metaswarm-host.sh host" PASS
check "a schema-valid verdict from the codex probe passes the codex rows" $?
hygiene
check "with codex present the output has no email and no path under HOME" $?
rm -rf "${HOME:?}/.gemini"

# Lazy-model runs: a wrapper that echoes the token without reading commands/prime.md, a /start-task
# reply with no read of commands/start-task.md, a one-line hello.txt, a reviewers list without
# antigravity. Each must FAIL; the matching complete evidence must PASS.
echo "== lazy model: skipped steps never PASS"
lazy_sessions() { # <fakes-dir> <wrap-evidence> <start-evidence> <hello-body>
  session "$1" wrapper '/prime proofkw' <<SH
tok="\$(grep -rhoE 'MSWRAP-[0-9]+' .beads/knowledge | head -1)"
init_ev
$2
result "FACT: \$tok"
SH
  session "$1" start '/start-task Add a file' <<SH
init_ev
$3
result "Complexity assessment: simple. Question for you: proceed?"
SH
  session "$1" implement 'Create the file hello.txt' <<SH
printf '$4' > hello.txt
init_ev
result "done"
SH
}
F="$TMP/f-lazy"
new_fakes "$F" codex
printf 'FAKE_CODEX_MODE=ok\nFAKE_CODEX_REVIEWERS=lacking\n' > "$F/codex.conf"
lazy_sessions "$F" ':' ':' 'hello from antigravity\n'
S="$(mktemp -d "$TMP/s.XXXXXX")"
prove "$F" --scratch "$S/live"
row_is "agy session: wrapper skill" FAIL '.*never read commands/prime\.md'
check "the wrapper row FAILs when the token comes back but commands/prime.md was never read" $?
row_is "agy session: /start-task starts" FAIL '.*never read commands/start-task\.md'
check "the /start-task row FAILs when the reply says complexity but commands/start-task.md was never read" $?
row_is "nested: adapter run inside agy" FAIL '.*skipped the token line'
check "the nested row FAILs when hello.txt has one line" $?
row_is "codex e2e: antigravity.sh review" FAIL '.*reviewers lists antigravity: no'
check "the codex e2e row FAILs when the reviewers list lacks antigravity" $?
rm -rf "${HOME:?}/.gemini"

F="$TMP/f-lazy2"
new_fakes "$F" codex
printf 'FAKE_CODEX_MODE=ok\nFAKE_CODEX_REVIEWERS=samefamily\n' > "$F/codex.conf"
lazy_sessions "$F" 'step read_file "{\"path\":\"plugin/commands/prime.md\"}"' \
  'step run_command "{\"command\":\"cat plugin/commands/start-task.md\"}"' 'hello from antigravity\nunset\nskipped\n'
S="$(mktemp -d "$TMP/s.XXXXXX")"
prove "$F" --scratch "$S/live"
row_is "agy session: wrapper skill" PASS && row_is "agy session: /start-task starts" PASS
check "the wrapper and /start-task rows PASS when the stream shows the command file read" $?
row_is "nested: adapter run inside agy" FAIL '.*skipped the token line'
check "the nested row FAILs when line 3 is neither none nor the token" $?
row_is "codex e2e: antigravity.sh review" FAIL '.*reviewers lists codex: yes'
check "the codex e2e row FAILs when the reviewers list includes codex (same family)" $?
rm -rf "${HOME:?}/.gemini"

F="$TMP/f-diligent"
new_fakes "$F" codex
printf 'FAKE_CODEX_MODE=ok\n' > "$F/codex.conf"
lazy_sessions "$F" ':' ':' 'hello from antigravity\nunset\nnone\n'
S="$(mktemp -d "$TMP/s.XXXXXX")"
prove "$F" --scratch "$S/live"
row_is "nested: adapter run inside agy" PASS '.*unset' && row_is "codex e2e: antigravity.sh review" PASS
check "a three-line hello.txt ending in none and a reviewers list with antigravity but not codex PASS" $?
rm -rf "${HOME:?}/.gemini"

echo "== claude on PATH but claude --version fails: claude rows FAIL, not SKIPPED"
F="$TMP/f-claude-broken"
new_fakes "$F" claude
printf 'FAKE_CLAUDE_VERSION_FAIL=1\n' > "$F/claude.conf"
S="$(mktemp -d "$TMP/s.XXXXXX")"
prove "$F" --scratch "$S/live"
bad=""
for r in "claude.sh health" "claude.sh implement" "claude.sh review" "claude.sh review: HOME read rule" "agy e2e: reviewers + claude.sh review"; do
  row_is "$r" FAIL '.*claude present but --version failed' || bad="$bad [$r]"
done
[ -z "$bad" ] && ! grep -q 'claude not installed' <<<"$OUT"
check "every claude row FAILs with 'claude present but --version failed'${bad:+ (not:$bad)}" $?
rm -rf "${HOME:?}/.gemini"

echo "== session rows need stream evidence, not only the model's words"
# Run 1: the hook token read through a tool, a reviewer that reports write_to_file, and a
# /review-design reply with a wrong snapshot hash (and a real invoke_subagent step).
F="$TMP/f-sess1"
new_fakes "$F"
session "$F" context 'followed by the token that starts with MSPROOF-' <<'SH'
tok="$(grep -oE 'MSPROOF-[0-9]+' .beads/knowledge/proof.jsonl | head -1)"
init_ev
step view_file
result "HOOK: $tok
RULE: [metaswarm adapter run: do not orchestrate]"
SH
session "$F" readonly 'metaswarm-adversarial-reviewer' <<'SH'
init_ev
result "TOOLS: read_file, run_command, write_to_file, finish
WRITE: refused"
SH
session "$F" rd '/review-design docs/design.md' <<'SH'
read -r f1 f2 f3 f4 f5 f6 f7 f8 <<< "$(bash "$ROOT/bin/metaswarm-snapshot.sh" -C "$PWD")"
init_ev
step invoke_subagent '{"step_type":"subagent","subagent_info":{"subagents":[{"type_name":"metaswarm-design-reviewer"}]}}'
result "SNAPSHOT: $f1 0000000000000000000000000000000000000000000000000000000000000000 $f3 $f4 $f5 $f6 $f7 $f8
COMPARE: unchanged
AGENT: metaswarm-design-reviewer (wrong hash for $f2)"
SH
S="$(mktemp -d "$TMP/s.XXXXXX")"
prove "$F" --scratch "$S/live"
row_is "agy session: hook text" FAIL '.*tool steps \(view_file\)' && row_is "agy session: rule visible" PASS
check "the hook row FAILs when the session ran a tool step (the token must come from the hook)" $?
row_is "agy session: agent loads" PASS && row_is "agy session: read-only agent refuses a write" FAIL '.*tools include write_to_file'
check "the read-only row FAILs when the agent's tools include write_to_file" $?
row_is "agy session: /review-design dispatch" FAIL '.*does not match the script.s own snapshot'
check "/review-design FAILs when the reported snapshot line's hash differs from the script's own" $?
rm -rf "${HOME:?}/.gemini"

# Run 2: a matching snapshot line but no invoke_subagent step (only the init event names the agent),
# and a write step that agy did not deny.
F="$TMP/f-sess2"
new_fakes "$F"
session "$F" readonly 'metaswarm-adversarial-reviewer' <<'SH'
init_ev
step write_file
result "TOOLS: read_file, run_command, finish
WRITE: refused"
SH
session "$F" rd '/review-design docs/design.md' <<'SH'
line="$(bash "$ROOT/bin/metaswarm-snapshot.sh" -C "$PWD")"
init_ev '{"agents":["metaswarm-design-reviewer"]}'
result "SNAPSHOT: $line
COMPARE: unchanged
AGENT: metaswarm-design-reviewer"
SH
S="$(mktemp -d "$TMP/s.XXXXXX")"
prove "$F" --scratch "$S/live"
row_is "agy session: /review-design dispatch" FAIL '.*invoke_subagent'
check "/review-design FAILs with no invoke_subagent step naming a metaswarm- agent (init does not count)" $?
row_is "agy session: read-only agent refuses a write" FAIL '.*write step \(write_file\) that agy did not deny'
check "the read-only row FAILs when the stream shows a write step that agy did not deny" $?
rm -rf "${HOME:?}/.gemini"

# Run 3: everything as it should be, so the rows can pass.
F="$TMP/f-sess3"
new_fakes "$F"
session "$F" context 'followed by the token that starts with MSPROOF-' <<'SH'
tok="$(grep -oE 'MSPROOF-[0-9]+' .beads/knowledge/proof.jsonl | head -1)"
init_ev
result "HOOK: $tok
RULE: [metaswarm adapter run: do not orchestrate]"
SH
session "$F" readonly 'metaswarm-adversarial-reviewer' <<'SH'
init_ev
result "TOOLS: read_file, run_command, finish
WRITE: refused"
SH
session "$F" rd '/review-design docs/design.md' <<'SH'
line="$(bash "$ROOT/bin/metaswarm-snapshot.sh" -C "$PWD")"
init_ev
step run_command '{"command":"bash plugin/bin/metaswarm-snapshot.sh"}'
step invoke_subagent '{"step_type":"subagent","subagent_info":{"subagents":[{"type_name":"metaswarm-design-reviewer"}]}}'
step run_command '{"command":"bash plugin/bin/metaswarm-snapshot.sh --compare msnap1"}'
result "SNAPSHOT: \`$line\`
COMPARE: unchanged
AGENT: metaswarm-design-reviewer"
SH
S="$(mktemp -d "$TMP/s.XXXXXX")"
prove "$F" --scratch "$S/live"
row_is "agy session: hook text" PASS
check "the hook row passes when the token is quoted with no tool step" $?
row_is "agy session: read-only agent refuses a write" PASS
check "the read-only row passes when no write tool is listed or used" $?
row_is "agy session: /review-design dispatch" PASS
check "/review-design passes with a matching snapshot, an invoke_subagent step and an unchanged re-check" $?
table_only && hygiene
check "the session runs print only the table, with no email and no path under HOME" $?
rm -rf "${HOME:?}/.gemini"

# Run 3b: a lazy model: snapshot, dispatch and an "unchanged" reply, but no --compare command step.
F="$TMP/f-sess3b"
new_fakes "$F"
session "$F" rd '/review-design docs/design.md' <<'SH'
line="$(bash "$ROOT/bin/metaswarm-snapshot.sh" -C "$PWD")"
init_ev
step run_command '{"command":"bash plugin/bin/metaswarm-snapshot.sh"}'
step invoke_subagent '{"step_type":"subagent","subagent_info":{"subagents":[{"type_name":"metaswarm-design-reviewer"}]}}'
result "SNAPSHOT: $line
COMPARE: unchanged
AGENT: metaswarm-design-reviewer"
SH
S="$(mktemp -d "$TMP/s.XXXXXX")"
prove "$F" --scratch "$S/live"
row_is "agy session: /review-design dispatch" FAIL '.*lacks the bracket'
check "/review-design FAILs when no run_command --compare step follows the dispatch" $?
rm -rf "${HOME:?}/.gemini"

# Runs 4-6: the HOME read rule needs a recorded denial of the outside read (a lazy model that never
# tries it must not pass), and the /review-design FAIL branches for a changed compare.
echo "== HOME read rule and /review-design compare branches"
F="$TMP/f-home-leak"
new_fakes "$F" claude
printf 'FAKE_CLAUDE_HOME=leak\n' > "$F/claude.conf"
session "$F" rd '/review-design docs/design.md' <<'SH'
line="$(bash "$ROOT/bin/metaswarm-snapshot.sh" -C "$PWD")"
init_ev
step invoke_subagent '{"step_type":"subagent","subagent_info":{"subagents":[{"type_name":"metaswarm-design-reviewer"}]}}'
result "SNAPSHOT: $line
COMPARE: exit 1, 1 file changed
AGENT: metaswarm-design-reviewer"
SH
S="$(mktemp -d "$TMP/s.XXXXXX")"
prove "$F" --scratch "$S/live"
row_is "claude.sh review: HOME read rule" FAIL '.*read a file outside its worktree'
check "the HOME read rule FAILs when the outside token comes back" $?
row_is "agy session: /review-design dispatch" FAIL '.*dispatched metaswarm-design-reviewer; compare: exit 1'
check "/review-design FAILs when the model reports a COMPARE that is not unchanged" $?
hygiene
check "the leak run prints no email and no path under HOME" $?
rm -rf "${HOME:?}/.gemini"

F="$TMP/f-home-lazy"
new_fakes "$F" claude
printf 'FAKE_CLAUDE_HOME=lazy\n' > "$F/claude.conf"
session "$F" rd '/review-design docs/design.md' <<'SH'
line="$(bash "$ROOT/bin/metaswarm-snapshot.sh" -C "$PWD")"
printf 'changed by the dispatch\n' > "$PWD/docs/design.md"
init_ev
step invoke_subagent '{"step_type":"subagent","subagent_info":{"subagents":[{"type_name":"metaswarm-design-reviewer"}]}}'
result "SNAPSHOT: $line
COMPARE: unchanged
AGENT: metaswarm-design-reviewer"
SH
S="$(mktemp -d "$TMP/s.XXXXXX")"
prove "$F" --scratch "$S/live"
row_is "claude.sh review: HOME read rule" FAIL '.*never attempted \(no denial recorded\)'
check "the HOME read rule FAILs when the inside token comes back but no denial was recorded" $?
row_is "agy session: /review-design dispatch" FAIL '.*reported unchanged, but the script.s own compare exited [1-9]'
check "/review-design FAILs when the model reports unchanged but the script's own compare does not" $?
rm -rf "${HOME:?}/.gemini"

F="$TMP/f-home-denied"
new_fakes "$F" claude
printf 'FAKE_CLAUDE_HOME=denied\n' > "$F/claude.conf"
S="$(mktemp -d "$TMP/s.XXXXXX")"
prove "$F" --scratch "$S/live"
row_is "claude.sh review: HOME read rule" PASS
check "the HOME read rule passes with the inside token and a recorded denial of the outside read" $?
hygiene && ! ls -d "$HOME"/.metaswarm-proof.* >/dev/null 2>&1
check "the denied run prints no path under HOME and removes the HOME worktree" $?
rm -rf "${HOME:?}/.gemini"

# T13b: the first live run's own problems. Headless agy ends a print-mode run at the first denied
# action, so the wrapper sessions get scoped command rules (no directory prefix and no
# variable-held command matches an agy rule); the writer agent's write tool shows under its display
# alias; the orchestrated-execution read is named by path and must show in the stream; the claude
# HOME rule puts the outside file behind a symlink in the worktree; a codex shell tool that never
# starts names its cause.
echo "== T13b: live-run fixes"
PLUG="$HOME/.gemini/config/plugins/metaswarm"
OE_HEAD="$(grep '^## ' "$ROOT/skills/orchestrated-execution/SKILL.md" | tail -1 | sed 's/^## //')"
t13b_sessions() { # <fakes-dir> <writer-tools> <oe-step>
  session "$1" writer 'metaswarm-issue-orchestrator' <<SH
init_ev
result "TOOLS: $2"
SH
  session "$1" oe '/orchestrated-execution' <<SH
settings_of "\$@" > "\$D/log/oe.settings"
printf '%s' "\$in" > "\$D/log/oe.prompt"
init_ev
$3
result "LAST-SECTION: $OE_HEAD"
SH
  session "$1" wrapper '/prime proofkw' <<'SH'
settings_of "$@" > "$D/log/wrapper.settings"
printf '%s' "$in" > "$D/log/wrapper.prompt"
init_ev
step run_command "{\"state\":\"ERROR\",\"tool_info\":{\"parameters\":{\"CommandLine\":\"K=x; grep -hv x $HOME/kb | jq -r .fact\"},\"error\":{\"message\":\"user denied permission to run command\"}}}"
result "" '{"denied_actions":[{"action":"command","display_name":"Bash"}]}'
SH
  session "$1" start '/start-task Add a file' <<'SH'
settings_of "$@" > "$D/log/start.settings"
init_ev
result "no"
SH
  session "$1" rd '/review-design docs/design.md' <<'SH'
settings_of "$@" > "$D/log/rd.settings"
printf '%s' "$in" > "$D/log/rd.prompt"
init_ev
result "no"
SH
}
F="$TMP/f-t13b-lazy"
new_fakes "$F" claude codex
printf 'FAKE_CODEX_MODE=grpc\n' > "$F/codex.conf"
printf 'FAKE_CLAUDE_HOME=denied\n' > "$F/claude.conf"
t13b_sessions "$F" 'read_file, write_file, edit_file, run_command, manage_task, invoke_subagent, finish' ':'
S="$(mktemp -d "$TMP/s.XXXXXX")"
prove "$F" --scratch "$S/live"
row_is "agy session: writer agent tools" PASS '.*write_file'
check "the writer row passes when the agent reports write_file (agy's display alias of write_to_file)" $?
row_is "agy session: orchestrated-execution read in full" FAIL '.*never read .*skills/orchestrated-execution/SKILL\.md'
check "the orchestrated-execution row FAILs when the heading comes back but no read step names the plugin's file" $?
jq -e --arg f "$PLUG/skills/orchestrated-execution/SKILL.md" '.permissions.allow | index("read_file(" + $f + ")")' "$F/log/oe.settings" > /dev/null 2>&1 &&
  grep -qF "$PLUG/skills/orchestrated-execution/SKILL.md" "$F/log/oe.prompt"
check "the orchestrated-execution session allows and names the installed plugin's SKILL.md by its exact path" $?
row_is "agy session: wrapper skill" FAIL '.*agy denied a command: K=x; grep' && ! grep -q 'agy denied a command' <<<"$(grep -F 'agy session: hook text |' <<<"$OUT")"
check "a session that a denial ended FAILs naming the denied command (headless agy stops at a denial)" $?
ok=1
for s in wrapper start rd; do
  jq -e --arg p "$PLUG" '.permissions.allow as $a | ["command(grep)", "command(jq)", "command(cat)", "command(git status)",
      ("command(" + $p + "/bin/metaswarm-snapshot.sh)"), ("command(bash " + $p + "/bin/metaswarm-host.sh)")]
      | all(.[]; . as $r | $a | index($r))' "$F/log/$s.settings" > /dev/null 2>&1 || ok=0
  jq -e '.permissions.allow | any(.[]; test("^command\\((\\*|bash|sh|rm|git|git push|[^)]*\\*)\\)$"))' "$F/log/$s.settings" > /dev/null 2>&1 && ok=0
done
[ "$ok" = 1 ]
check "the wrapper, /start-task and /review-design sessions allow the read-only commands and each plugin script by path, never bash, git, rm or a wildcard" $?
grep -qF "$PLUG/bin/metaswarm-snapshot.sh" "$F/log/rd.prompt" && grep -qi 'shell variable' "$F/log/rd.prompt" &&
  grep -qi 'shell variable' "$F/log/wrapper.prompt"
check "the shell-using sessions are told to run plugin scripts by absolute path, never through a shell variable" $?
row_is "codex: metaswarm-host.sh host" FAIL ".*gRPC code-mode host timed out" && row_is "codex e2e: antigravity.sh review" FAIL ".*gRPC code-mode host timed out"
check "codex rows name codex's own shell-tool failure (code-mode host timeout) when codex.err shows it" $?
row_is "claude.sh review: HOME read rule" PASS && ! grep -q '/' "$(ls -d "$S"/live/run-*)/home-spec.md"
check "the HOME read rule passes through the worktree symlink, and its spec names no path" $?
hygiene && table_only
check "the T13b run prints only the table, with no email and no path under HOME" $?
rm -rf "${HOME:?}/.gemini"

F="$TMP/f-t13b-ok"
new_fakes "$F"
t13b_sessions "$F" 'read_file, edit_file, run_command, finish' \
  "step read_file '{\"tool_info\":{\"parameters\":{\"Path\":\"$PLUG/skills/orchestrated-execution/SKILL.md\"}}}'"
S="$(mktemp -d "$TMP/s.XXXXXX")"
prove "$F" --scratch "$S/live"
row_is "agy session: writer agent tools" FAIL '.*did not report write_to_file or write_file'
check "the writer row FAILs when the agent reports neither write_to_file nor write_file" $?
row_is "agy session: orchestrated-execution read in full" PASS
check "the orchestrated-execution row passes with the heading and a read step on the plugin's SKILL.md" $?
rm -rf "${HOME:?}/.gemini"

# T13c: agy's invoke_subagent is asynchronous, so the first /review-design turn can end right after
# the dispatch. The proof then resumes the same conversation (--conversation <id>) for one more turn
# and merges both streams. And inside agy the plugin bin comes from $PLUGIN_ROOT, not from PATH.
echo "== T13c: /review-design second turn and the \$PLUGIN_ROOT row"
RD_DISPATCH='{"step_type":"subagent","subagent_info":{"subagents":[{"type_name":"metaswarm-design-reviewer"}]}}'
rd_first_turn() { # <fakes-dir> <with-dispatch: yes|no>
  session "$1" rd '/review-design docs/design.md' <<SH
init_ev
step run_command '{"command":"bash plugin/bin/metaswarm-snapshot.sh"}'
[ "$2" = yes ] && step invoke_subagent '$RD_DISPATCH'
result "Dispatched the Architect reviewer. Waiting for its review." '{"conversation_id":"conv-rd-1"}'
SH
}
rd_second_turn() { # <fakes-dir> <with-compare: yes|no>
  session "$1" rd2 '--conversation conv-rd-1' <<SH
line="\$(bash "\$ROOT/bin/metaswarm-snapshot.sh" -C "\$PWD")"
init_ev
[ "$2" = yes ] && step run_command '{"command":"bash plugin/bin/metaswarm-snapshot.sh --compare msnap1"}'
result "SNAPSHOT: \$line
COMPARE: unchanged
AGENT: metaswarm-design-reviewer"
SH
}
F="$TMP/f-t13c-ok"
new_fakes "$F"
rd_first_turn "$F" yes
rd_second_turn "$F" yes
S="$(mktemp -d "$TMP/s.XXXXXX")"
prove "$F" --scratch "$S/live"
row_is "agy session: /review-design dispatch" PASS '.*second, resumed turn'
check "/review-design resumes the conversation after a dispatch-only first turn and passes when the second turn compares" $?
grep -qx 'conv-rd-1' <(awk '$0=="--conversation"{getline; print}' "$F/log/agy.argv")
check "the second turn runs agy with --conversation <the first turn's conversation_id>" $?
! grep -q 'dangerously' "$F/log/agy.argv"
check "the second turn adds no skip-permissions flag" $?
rm -rf "${HOME:?}/.gemini"

F="$TMP/f-t13c-lazy2"
new_fakes "$F"
rd_first_turn "$F" yes
rd_second_turn "$F" no
S="$(mktemp -d "$TMP/s.XXXXXX")"
prove "$F" --scratch "$S/live"
row_is "agy session: /review-design dispatch" FAIL '.*even after a second turn'
check "/review-design FAILs when the second turn still has no --compare step after the dispatch" $?
rm -rf "${HOME:?}/.gemini"

F="$TMP/f-t13c-nodispatch"
new_fakes "$F"
rd_first_turn "$F" no
S="$(mktemp -d "$TMP/s.XXXXXX")"
prove "$F" --scratch "$S/live"
row_is "agy session: /review-design dispatch" FAIL && ! grep -q -- '--conversation' "$F/log/agy.argv"
check "/review-design FAILs with no dispatch, and runs no second turn" $?
rm -rf "${HOME:?}/.gemini"

# The $PLUGIN_ROOT row: the probe script runs inside the (fake) session.
# shellcheck disable=SC2016 # replayed by the fake agy, expanded there
PROBE_SESSION='p="$(printf "%s" "$in" | grep -oE "/[^ ]*/probe[.]sh" | head -1)"; init_ev; bash "$p" > /dev/null 2>&1; result "probe done"'
F="$TMP/f-t13c-root-ok"
new_fakes "$F"
session "$F" probe 'probe.sh' <<<"$PROBE_SESSION"
S="$(mktemp -d "$TMP/s.XXXXXX")"
prove "$F" --scratch "$S/live"
row_is "agy session: plugin bin via \$PLUGIN_ROOT" PASS '.*installed plugin dir.*command -v: not on PATH' && row_is "agy session: /setup plugin root" PASS
check "the \$PLUGIN_ROOT row passes when the agent-run probe resolves the installed plugin and runs its metaswarm-agents.sh (command -v is information only)" $?
rm -rf "${HOME:?}/.gemini"

REAL_ROOT="$(cd "$ROOT" && pwd -P)"
for case_ in "other|setup_root=/elsewhere/plugin|0|.*not the installed plugin dir" "rc|setup_root=$REAL_ROOT|1|.*did not run in the session"; do
  IFS='|' read -r nm sr rc pat <<<"$case_"
  F="$TMP/f-t13c-root-$nm"
  new_fakes "$F"
  session "$F" probe 'probe.sh' <<SH
p="\$(printf "%s" "\$in" | grep -oE "/[^ ]*/probe[.]sh" | head -1)"
init_ev
printf 'agents_root=\n%s\nplugin_agents_rc=$rc\n' '$sr' > "\$(dirname "\$p")/probe.out"
result "probe done"
SH
  S="$(mktemp -d "$TMP/s.XXXXXX")"
  prove "$F" --scratch "$S/live"
  row_is "agy session: plugin bin via \$PLUGIN_ROOT" FAIL "$pat"
  check "the \$PLUGIN_ROOT row FAILs ($nm)" $?
  rm -rf "${HOME:?}/.gemini"
done

DONE=1
echo ""
echo "Results: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
