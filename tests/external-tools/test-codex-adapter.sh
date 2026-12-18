#!/usr/bin/env bash
# tests/external-tools/test-codex-adapter.sh
# The codex adapter (skills/external-tools/adapters/codex.sh) against current codex-cli
# (#149, #148): the exec argv (-s workspace-write for implement, --sandbox read-only for
# review, no --full-auto), the prompt on stdin (never in argv) from a mode-600 file, an
# open caller stdin that must not hang the run, and a drift check of every flag against the
# real "codex exec --help".
#
# A strict fake codex (make_strict_codex) is the only codex on the PATH of every adapter run;
# like the real CLI it exits 2 on an argument it does not know. This repo's bin/ comes right
# after the fake dir, so an older installed metaswarm-host.sh is never the one under test.
# CODEX_HOME, HOME and the XDG dirs are temp dirs: the real ~/.codex is never touched. The one
# call of the real codex is "codex exec --help" in the drift test (help text only, no login).
# Bash 3.2 compatible. Run it with bash.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd -P)"
AD="$REPO_ROOT/skills/external-tools/adapters"
MODELS_FIX="$REPO_ROOT/tests/agents/fixtures/adapter-models.yaml"
# The PATH before any fake is prepended: the drift test looks for the real codex here.
ORIG_PATH="$PATH"
PASS=0
FAIL=0

# shellcheck source=tests/external-tools/helpers.sh
source "$SCRIPT_DIR/helpers.sh"
ms_neutral_env
unset OPENAI_API_KEY CODEX_API_KEY CLAUDE_PLUGIN_ROOT PLUGIN_ROOT
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
export LANG=C

TMP_BASE="$(cd "$(mktemp -d)" && pwd -P)"
export CODEX_HOME="$TMP_BASE/codexhome"
mkdir -p "$CODEX_HOME"
# bash 3.2 exits with the EXIT trap's status (0) when set -u aborts the script, so a crash
# would look like a pass. DONE is set only after the summary runs.
DONE=0
HOLD_PID=""
trap '[ -z "$HOLD_PID" ] || kill "$HOLD_PID" 2>/dev/null; rm -rf "${TMP_BASE:?}" "${MS_NEUTRAL_ROOT:?}"; [ "$DONE" = 1 ] || { echo "ABORTED before summary" >&2; exit 1; }' EXIT

pass() { PASS=$((PASS + 1)); echo "  PASS: $1"; }
fail() { FAIL=$((FAIL + 1)); echo "  FAIL: $1"; }
check() { if [ "$2" = "0" ]; then pass "$1"; else fail "$1"; fi; }

# ---------------------------------------------------------------------------
# The strict fake codex.
# Its flag lists mirror "codex exec --help" of codex-cli 0.177 / 0.179; the drift test below
# fails when the real CLI no longer defines one of them. The fake is generated from these
# lists, so the lists and the fake cannot disagree.
# ---------------------------------------------------------------------------
FAKE_EXEC_FLAGS_NOARG="--json --skip-git-repo-check"   # flags that take no value
FAKE_EXEC_FLAGS_ARG="--add-dir -m -C -c"               # flags that take one value
FAKE_EXEC_FLAGS_SANDBOX="-s --sandbox"                 # take one of FAKE_SANDBOX_VALUES
FAKE_SANDBOX_VALUES="read-only workspace-write danger-full-access"

# make_strict_codex <dir>: writes <dir>/codex. It accepts only
#   --version | login status | exec [the flags above]... [-]
# and answers anything else as the real CLI does: "error: unexpected argument '<arg>' found"
# on stderr, exit 2. Each call appends its argv to <dir>/log/codex.argv (one line a call) and to
# <dir>/log/codex.args (one argument a line, "--" after each call). exec reads all of stdin with
# cat into <dir>/log/codex.stdin (so a stdin that never closes hangs it, as it hangs the real
# CLI), then prints one turn.completed event. It also records the file its stdin is (from
# /proc on Linux, lsof on macOS) in <dir>/log/codex.stdinpath, and that file's name, mode and
# directory mode in <dir>/log/codex.promptfile: the adapter removes its tmp dir after the run,
# so only the fake can look. The adapter runs codex under env -i, so nothing reaches the fake
# by environment: the log path is written into it.
make_strict_codex() {
  local dir="$1"
  {
    printf '#!/usr/bin/env bash\n'
    printf 'LOG=%q\n' "$dir/log"
    printf 'NOARG=%q\nWITHARG=%q\nSANDBOX=%q\nVALUES=%q\n' \
      "$FAKE_EXEC_FLAGS_NOARG" "$FAKE_EXEC_FLAGS_ARG" "$FAKE_EXEC_FLAGS_SANDBOX" "$FAKE_SANDBOX_VALUES"
    cat <<'BODY'
mkdir -p "$LOG"
printf '%s\n' "$*" >> "$LOG/codex.argv"
{ for a in "$@"; do printf '%s\n' "$a"; done; printf -- '--\n'; } >> "$LOG/codex.args"
unexpected() { printf "error: unexpected argument '%s' found\n" "$1" >&2; exit 2; }
novalue() { printf "error: a value is required for '%s' but none was supplied\n" "$1" >&2; exit 2; }
has() { # <word> <list>
  local w
  for w in $2; do [ "$w" = "$1" ] && return 0; done
  return 1
}
mode_of() { if stat -c %a "$1" >/dev/null 2>&1; then stat -c %a "$1"; else stat -f %Lp "$1"; fi; }
case "${1:-}" in
  --version) [ $# -eq 1 ] || unexpected "$2"; echo "codex-cli 0.177.4"; exit 0 ;;
  login)
    [ "${2:-}" = status ] || unexpected "${2:-}"
    [ $# -eq 2 ] || unexpected "$3"
    echo "Logged in using ChatGPT"; exit 0 ;;
  exec) shift ;;
  *) unexpected "${1:-}" ;;
esac
dash=0
while [ $# -gt 0 ]; do
  a="$1"; shift
  if has "$a" "$NOARG"; then continue; fi
  if has "$a" "$WITHARG"; then [ $# -gt 0 ] || novalue "$a"; shift; continue; fi
  if has "$a" "$SANDBOX"; then
    [ $# -gt 0 ] || novalue "$a"
    has "$1" "$VALUES" || { printf "error: invalid value '%s' for '--sandbox <SANDBOX_MODE>'\n" "$1" >&2; exit 2; }
    shift; continue
  fi
  if [ "$a" = "-" ] && [ "$dash" = 0 ]; then dash=1; continue; fi
  unexpected "$a"
done
# With "-" (or with no prompt argument) the real CLI reads the prompt from stdin until EOF.
if [ -e "/proc/$$/fd/0" ]; then src="$(readlink "/proc/$$/fd/0" 2>/dev/null)"
else src="$(lsof -a -p "$$" -d 0 -Fn 2>/dev/null | sed -n 's/^n//p' | head -n 1)"; fi
printf '%s\n' "$src" > "$LOG/codex.stdinpath"
if [ -f "$src" ]; then
  printf 'name=%s mode=%s dir=%s\n' "$(basename "$src")" "$(mode_of "$src")" "$(mode_of "$(dirname "$src")")" > "$LOG/codex.promptfile"
else
  printf 'stdin is not a regular file\n' > "$LOG/codex.promptfile"
fi
cat > "$LOG/codex.stdin"
printf '%s\n' '{"type":"turn.completed","usage":{"input_tokens":1,"output_tokens":1}}'
exit 0
BODY
  } > "$dir/codex"
  chmod +x "$dir/codex"
}

FAKE="$TMP_BASE/fake"
mkdir -p "$FAKE"
make_strict_codex "$FAKE"

N=0
# new_proj: a fresh git project with one commit; sets P.
new_proj() {
  N=$((N + 1))
  P="$TMP_BASE/p$N"
  mkdir -p "$P"
  git -C "$P" init -q
  printf 'seed\n' > "$P/README.md"
  git -C "$P" add README.md
  git -C "$P" -c user.name=metaswarm-test -c user.email=noreply@example.invalid \
    -c commit.gpgsign=false -c core.hooksPath=/dev/null commit -q -m seed
}

# run_ad <cwd> <args...>: runs codex.sh with the strict fake first on PATH, this repo's bin/
# right after it, and /dev/null as stdin. Sets OUT, ERR, RC. Each run starts
# with an empty fake log. XPATH replaces the PATH.
run_ad() {
  local cwd="$1"
  shift
  RC=0
  rm -rf "${FAKE:?}/log"
  (cd "$cwd" && PATH="${XPATH:-$FAKE:$REPO_ROOT/bin:$ORIG_PATH}" \
    bash "$AD/codex.sh" "$@" --host claude >"$TMP_BASE/out" 2>"$TMP_BASE/err" </dev/null) || RC=$?
  OUT="$(cat "$TMP_BASE/out")"
  ERR="$(cat "$TMP_BASE/err")"
}
je() { printf '%s' "$OUT" | jq -e "$@" >/dev/null 2>&1; }
# exec_args: the arguments of the last "codex exec" call, one a line.
exec_args() {
  [ -f "$FAKE/log/codex.args" ] || return 0
  awk '$0 == "--" { if (n > 0 && rec[1] == "exec") { last = ""; for (i = 1; i <= n; i++) last = last rec[i] "\n" } n = 0; next }
       { rec[++n] = $0 } END { printf "%s", last }' "$FAKE/log/codex.args"
}
ran_exec() { [ -n "$(exec_args)" ]; }
want_args() { printf '%s\n' "$@"; }
# no_tmp_left: codex read its prompt from a file in an xt-* dir, and the adapter has removed
# that dir (and the prompt copy in it).
no_tmp_left() {
  local src
  src="$(cat "$FAKE/log/codex.stdinpath" 2>/dev/null)"
  case "$src" in */xt-*/prompt.md) [ ! -e "$(dirname "$src")" ] ;; *) return 1 ;; esac
}

MARK="MARKER-7f3a"
PROMPT="$TMP_BASE/prompt.md"
# Starts with what looks like a flag, holds the marker, ends with two newlines (a prompt read
# with $(cat) would lose them).
printf -- '--not-a-flag at the start of the prompt\nImplement the thing. %s\n\n' "$MARK" > "$PROMPT"
RUBRIC="$TMP_BASE/rubric.md"
printf 'Rubric line RUBRIC-%s\n' "$MARK" > "$RUBRIC"
SPEC="$TMP_BASE/spec.md"
printf -- '--not-a-flag at the start of the spec\nSpec line SPEC-%s\n' "$MARK" > "$SPEC"
DRIFT_ARGS="$TMP_BASE/drift.args"
: > "$DRIFT_ARGS"

# ---------------------------------------------------------------------------
echo "Test: the strict fake rejects what the real codex-cli rejects"
RC=0; "$FAKE/codex" exec --full-auto --json - </dev/null >/dev/null 2>"$TMP_BASE/err" || RC=$?
[ "$RC" = 2 ] && grep -qF "error: unexpected argument '--full-auto' found" "$TMP_BASE/err"
check "fake: exec --full-auto exits 2 with 'unexpected argument'" "$?"
RC=0; "$FAKE/codex" exec --json "do the work" </dev/null >/dev/null 2>"$TMP_BASE/err" || RC=$?
[ "$RC" = 2 ] && grep -qF "error: unexpected argument 'do the work' found" "$TMP_BASE/err"
check "fake: a prompt as an argument exits 2 (the only positional is -)" "$?"
RC=0; "$FAKE/codex" exec --json - - </dev/null >/dev/null 2>&1 || RC=$?
[ "$RC" = 2 ]; check "fake: a second - exits 2" "$?"
RC=0; "$FAKE/codex" exec -s none - </dev/null >/dev/null 2>&1 || RC=$?
[ "$RC" = 2 ]; check "fake: an unknown sandbox value exits 2" "$?"
RC=0; "$FAKE/codex" exec -C </dev/null >/dev/null 2>&1 || RC=$?
[ "$RC" = 2 ]; check "fake: a flag without its value exits 2" "$?"
RC=0; "$FAKE/codex" bogus </dev/null >/dev/null 2>&1 || RC=$?
[ "$RC" = 2 ]; check "fake: an unknown subcommand exits 2" "$?"
RC=0; SO="$(printf 'hello' | "$FAKE/codex" exec -s workspace-write --sandbox read-only --json --skip-git-repo-check --add-dir /x -m m -C /y -c k=v - 2>/dev/null)" || RC=$?
[ "$RC" = 0 ] && [ "$(cat "$FAKE/log/codex.stdin")" = hello ] && printf '%s' "$SO" | jq -e '.type == "turn.completed"' >/dev/null 2>&1
check "fake: every accepted exec flag plus - exits 0, logs stdin and prints turn.completed" "$?"

# ---------------------------------------------------------------------------
echo "Test: implement under the strict fake"
new_proj
run_ad "$P" implement --worktree "$P" --prompt-file "$PROMPT"
[ "$RC" = 0 ] && ran_exec && je '.tool == "codex" and .command == "implement" and .exit_code == 0'
check "implement exits 0 under the strict fake" "$?"
exec_args >> "$DRIFT_ARGS"
[ "$(exec_args)" = "$(want_args exec -s workspace-write --json -C "$P" -)" ]
check "implement argv is exactly: exec -s workspace-write --json -C <worktree> -" "$?"
ran_exec && [ "$(exec_args | awk 'p == "-s" { print; exit } { p = $0 }')" = workspace-write ] && ! grep -q -e '--full-auto' "$FAKE/log/codex.argv"
check "implement argv has -s workspace-write and no --full-auto" "$?"
ran_exec && [ "$(exec_args | tail -n 1)" = "-" ] && ! grep -q -e "$MARK" -e 'not-a-flag' "$FAKE/log/codex.argv" "$FAKE/log/codex.args"
check "implement argv ends with - and does not contain the prompt text" "$?"
[ -f "$FAKE/log/codex.stdin" ] && cmp -s "$FAKE/log/codex.stdin" "$PROMPT"
check "implement stdin equals the prompt file (byte for byte)" "$?"
[ "$(cat "$FAKE/log/codex.promptfile" 2>/dev/null)" = "name=prompt.md mode=600 dir=700" ]
check "implement prompt travels from a mode-600 prompt.md in the adapter's mode-700 tmp dir" "$?"
ran_exec && no_tmp_left
check "implement removes its tmp dir (and the prompt copy) after the run" "$?"

new_proj
mkdir -p "$P/.metaswarm"
cp "$MODELS_FIX" "$P/.metaswarm/models.yaml"
run_ad "$P" implement --role coder --worktree "$P" --prompt-file "$PROMPT"
exec_args >> "$DRIFT_ARGS"
[ "$RC" = 0 ] && [ "$(exec_args)" = "$(want_args exec -s workspace-write --json -m codex-coder-test -C "$P" -)" ]
check "implement with a configured model: exec -s workspace-write --json -m <model> -C <worktree> -" "$?"

new_proj
BIG="$TMP_BASE/big-prompt.md"
{ printf -- '--big prompt %s\n' "$MARK"; head -c 300000 /dev/zero | tr '\0' 'x'; printf '\nend\n'; } > "$BIG"
run_ad "$P" implement --worktree "$P" --prompt-file "$BIG"
[ "$RC" = 0 ] && cmp -s "$FAKE/log/codex.stdin" "$BIG" && [ "$(wc -c < "$FAKE/log/codex.argv" | tr -d ' ')" -lt 2000 ]
check "a 300 KB prompt arrives intact on stdin and never in argv" "$?"

new_proj
NOREAD="$TMP_BASE/noread-prompt.md"
printf 'unreadable prompt %s\n' "$MARK" > "$NOREAD"
chmod 000 "$NOREAD"
if [ -r "$NOREAD" ]; then
  echo "  SKIP: unreadable prompt file (running as a user that can read a mode-000 file)"
else
  run_ad "$P" implement --worktree "$P" --prompt-file "$NOREAD"
  [ "$RC" != 0 ] && ! ran_exec && [ -z "$OUT" ] && printf '%s' "$ERR" | grep -q 'cannot read the prompt file'
  check "an unreadable prompt file: implement fails before codex runs, with a message" "$?"
fi
chmod 600 "$NOREAD"

# ---------------------------------------------------------------------------
echo "Test: review under the strict fake"
new_proj
printf 'changed line DIFF-%s\n' "$MARK" >> "$P/README.md"
run_ad "$P" review --worktree "$P" --rubric-file "$RUBRIC" --spec-file "$SPEC"
[ "$RC" = 0 ] && ran_exec && je '.tool == "codex" and .command == "review" and .exit_code == 0'
check "review exits 0 under the strict fake" "$?"
exec_args >> "$DRIFT_ARGS"
[ "$(exec_args)" = "$(want_args exec --sandbox read-only --json -C "$P" -)" ]
check "review argv is exactly: exec --sandbox read-only --json -C <worktree> -" "$?"
ran_exec && [ "$(exec_args | awk 'p == "--sandbox" { print; exit } { p = $0 }')" = read-only ] \
  && ! exec_args | grep -q -x -e '--add-dir' -e '-s' -e 'workspace-write' -e 'danger-full-access'
check "review argv has --sandbox read-only (no -s, no --add-dir, no writable mode)" "$?"
ran_exec && [ "$(exec_args | tail -n 1)" = "-" ] && ! grep -q -e "$MARK" -e 'not-a-flag' -e 'code reviewer' "$FAKE/log/codex.argv" "$FAKE/log/codex.args"
check "review argv ends with - and does not contain the prompt text" "$?"
S="$FAKE/log/codex.stdin"
[ -f "$S" ] && [ "$(head -n 1 "$S")" = "You are a code reviewer. Review the following code changes against the provided rubric and specification." ] \
  && grep -qF "+changed line DIFF-$MARK" "$S" && grep -qF "Rubric line RUBRIC-$MARK" "$S" \
  && grep -qxF -- "--not-a-flag at the start of the spec" "$S" && grep -qF "Spec line SPEC-$MARK" "$S" \
  && [ "$(tail -n 1 "$S" | grep -c '"summary"\.$')" = 1 ]
check "review stdin holds the whole review prompt (template, diff, rubric, spec, instructions)" "$?"
[ "$(cat "$FAKE/log/codex.promptfile" 2>/dev/null)" = "name=prompt.md mode=600 dir=700" ]
check "review prompt travels from a mode-600 prompt.md in the adapter's mode-700 tmp dir" "$?"
ran_exec && no_tmp_left
check "review removes its tmp dir (and the prompt copy) after the run" "$?"

new_proj
mkdir -p "$P/.metaswarm"
cp "$MODELS_FIX" "$P/.metaswarm/models.yaml"
run_ad "$P" review --role adversarial-reviewer --worktree "$P" --rubric-file "$RUBRIC" --spec-file "$SPEC"
exec_args >> "$DRIFT_ARGS"
[ "$RC" = 0 ] && [ "$(exec_args)" = "$(want_args exec --sandbox read-only --json -m codex-adv-test -C "$P" -)" ]
check "review with a configured model: exec --sandbox read-only --json -m <model> -C <worktree> -" "$?"

# ---------------------------------------------------------------------------
echo "Test: implement and review end within 20 s with stdin left open"
# The caller's stdin is a FIFO whose writer (a sleep) never writes and never closes, as under
# Claude Code's Bash tool. perl's alarm ends a hung run after 20 s (rc 142); a good run takes
# about a second, and the sleep is killed right after it.
# safe_invoke hands the caller's stdin to codex only in its timeout/gtimeout branches (its
# fallback runs codex as a background job, whose stdin is /dev/null). Where neither tool is
# installed (stock macOS) a pass-through "timeout" goes on the PATH, so this test runs the
# same branch as Linux CI.
OPEN_PATH="$FAKE:$REPO_ROOT/bin:$ORIG_PATH"
if ! PATH="$OPEN_PATH" command -v timeout >/dev/null 2>&1 && ! PATH="$OPEN_PATH" command -v gtimeout >/dev/null 2>&1; then
  mkdir -p "$TMP_BASE/shim"
  printf '#!/bin/sh\n# timeout <secs> <cmd...> without the limit: stdin is inherited, as with coreutils timeout\nshift\nexec "$@"\n' > "$TMP_BASE/shim/timeout"
  chmod +x "$TMP_BASE/shim/timeout"
  OPEN_PATH="$FAKE:$TMP_BASE/shim:$REPO_ROOT/bin:$ORIG_PATH"
fi
# run_open_stdin <cwd> <args...>: as run_ad, with the held-open FIFO as stdin and a 20 s alarm.
run_open_stdin() {
  local cwd="$1" fifo="$TMP_BASE/open-stdin.fifo"
  shift
  RC=0
  rm -rf "${FAKE:?}/log"
  rm -f "$fifo"
  mkfifo "$fifo"
  sleep 60 > "$fifo" &
  HOLD_PID=$!
  (cd "$cwd" && PATH="$OPEN_PATH" \
    perl -e 'alarm 20; exec @ARGV' bash "$AD/codex.sh" "$@" --host claude >"$TMP_BASE/out" 2>"$TMP_BASE/err" <"$fifo") || RC=$?
  kill "$HOLD_PID" 2>/dev/null
  wait "$HOLD_PID" 2>/dev/null
  HOLD_PID=""
  OUT="$(cat "$TMP_BASE/out")"
  ERR="$(cat "$TMP_BASE/err")"
}
new_proj
run_open_stdin "$P" implement --worktree "$P" --prompt-file "$PROMPT"
[ "$RC" != 142 ] && [ "$RC" = 0 ] && je '.command == "implement" and .exit_code == 0' && cmp -s "$FAKE/log/codex.stdin" "$PROMPT"
check "implement ends within 20 s with stdin left open (rc $RC, not 142)" "$?"
new_proj
run_open_stdin "$P" review --worktree "$P" --rubric-file "$RUBRIC" --spec-file "$SPEC"
[ "$RC" != 142 ] && [ "$RC" = 0 ] && je '.command == "review" and .exit_code == 0' && grep -qF "Spec line SPEC-$MARK" "$FAKE/log/codex.stdin"
check "review ends within 20 s with stdin left open (rc $RC, not 142)" "$?"

# ---------------------------------------------------------------------------
echo "Test: codex.sh no longer names the removed --full-auto"
! grep -q 'full-auto' "$AD/codex.sh"
check "codex.sh does not contain full-auto (argv, header comment or usage)" "$?"
RC=0; USAGE="$(bash "$AD/codex.sh" 2>&1 </dev/null)" || RC=$?
[ "$RC" = 1 ] && printf '%s' "$USAGE" | grep -qF "Run Codex in its workspace-write sandbox (see adapters.codex.sandbox_mode) on a worktree"
check "usage describes implement as the workspace-write sandbox" "$?"

# ---------------------------------------------------------------------------
echo "Test: drift: every flag the adapter passes is in the real codex exec --help"
REAL_CODEX="$(PATH="$ORIG_PATH" command -v codex 2>/dev/null || true)"
# Option-definition lines only ("  -s, --sandbox <SANDBOX_MODE>", "      --json"): a flag that
# is merely mentioned in some description does not count.
DEF_RE='^[[:space:]]+(-[A-Za-z], )?--?[A-Za-z]'
help_defines() { # <flag>: the flag is the short or the long name on a definition line
  printf '%s\n' "$HELP" | grep -E -- "$DEF_RE" | awk -v f="$1" '
    { a = $1; sub(/,$/, "", a); if (a == f) ok = 1; if ($1 ~ /^-[A-Za-z],$/ && $2 == f) ok = 1 }
    END { exit ok ? 0 : 1 }'
}
help_sandbox_values() { # the [possible values: ...] of -s, --sandbox, one a line
  printf '%s\n' "$HELP" | awk '
    /^[[:space:]]+(-[A-Za-z], )?--?[A-Za-z]/ { insb = ($0 ~ /^[[:space:]]+-s, --sandbox( |$)/) ? 1 : 0 }
    insb && /\[possible values: / { s = $0; sub(/.*\[possible values: /, "", s); sub(/\].*/, "", s); gsub(/, /, "\n", s); print s }'
}
# adapter_flags / adapter_sandbox_values: from the argv the strict fake logged above (default
# and with-model implement and review). Flag values are dropped; the lone - is not a flag.
adapter_flags() {
  awk -v witharg=" $FAKE_EXEC_FLAGS_ARG $FAKE_EXEC_FLAGS_SANDBOX " '
    skip { skip = 0; next }
    $0 == "-" || $0 !~ /^-/ { next }
    { print; if (index(witharg, " " $0 " ")) skip = 1 }' "$DRIFT_ARGS" | sort -u
}
adapter_sandbox_values() {
  awk -v sb=" $FAKE_EXEC_FLAGS_SANDBOX " 'take { print; take = 0; next } index(sb, " " $0 " ") { take = 1 }' "$DRIFT_ARGS" | sort -u
}
if [ -z "$REAL_CODEX" ]; then
  if [ "${CI:-}" = true ]; then
    fail "drift: no real codex on PATH in CI (the workflow installs it with npm i -g @openai/codex)"
  else
    echo "  SKIP: drift (no real codex-cli on PATH; CI installs it)"
  fi
else
  mkdir -p "$TMP_BASE/drift-home"
  HELP="$(CODEX_HOME="$TMP_BASE/drift-home" PATH="$ORIG_PATH" "$REAL_CODEX" exec --help 2>/dev/null </dev/null)" || HELP=""
  [ -n "$(printf '%s\n' "$HELP" | grep -E -- "$DEF_RE")" ]
  check "drift: the real codex exec --help lists options ($(CODEX_HOME="$TMP_BASE/drift-home" PATH="$ORIG_PATH" "$REAL_CODEX" --version 2>/dev/null </dev/null | head -n 1))" "$?"
  AFLAGS="$(adapter_flags)"
  for want in -s --sandbox --json -m -C; do
    printf '%s\n' "$AFLAGS" | grep -qx -- "$want" || fail "drift: the adapter runs above did not pass $want (the drift list would be incomplete)"
  done
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    help_defines "$f"; check "drift: adapter flag $f is defined in codex exec --help" "$?"
  done <<EOF
$AFLAGS
EOF
  HVALUES="$(help_sandbox_values)"
  AVALUES="$(adapter_sandbox_values)"
  [ "$AVALUES" = "$(printf 'read-only\nworkspace-write\n')" ] || fail "drift: expected the adapter to pass read-only and workspace-write, got: $AVALUES"
  for v in $AVALUES; do
    printf '%s\n' "$HVALUES" | grep -qx -- "$v"; check "drift: adapter sandbox value $v is a possible value of -s, --sandbox" "$?"
  done
  for f in $FAKE_EXEC_FLAGS_NOARG $FAKE_EXEC_FLAGS_ARG $FAKE_EXEC_FLAGS_SANDBOX; do
    help_defines "$f"; check "drift: fake flag $f is defined in codex exec --help" "$?"
  done
  for v in $FAKE_SANDBOX_VALUES; do
    printf '%s\n' "$HVALUES" | grep -qx -- "$v"; check "drift: fake sandbox value $v is a possible value of -s, --sandbox" "$?"
  done
  # The parser itself: it must refuse a flag the help does not define.
  ! help_defines --full-auto; check "drift: --full-auto is not defined in codex exec --help (the check can fail)" "$?"
  ! help_defines --model-not-a-real-flag && ! help_defines -Z; check "drift: an invented flag is not defined" "$?"
fi

echo ""
echo "Results: $PASS passed, $FAIL failed"
DONE=1
[ "$FAIL" -eq 0 ]
