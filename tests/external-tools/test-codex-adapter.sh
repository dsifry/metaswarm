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
ms_mktemp_in_tmpdir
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
# <dir>/log/codex.args (one argument a line, "--" after each call) and to <dir>/log/codex.argv0
# (each argument followed by a NUL, so an argument with a space or a newline stays one). exec reads all of stdin with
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
for a in "$@"; do printf '%s\0' "$a"; done >> "$LOG/codex.argv0"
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
# with an empty fake log. XPATH replaces the PATH; XAD replaces the adapters dir (a copied install).
run_ad() {
  local cwd="$1"
  shift
  RC=0
  rm -rf "${FAKE:?}/log"
  (cd "$cwd" && PATH="${XPATH:-$FAKE:$REPO_ROOT/bin:$ORIG_PATH}" \
    bash "${XAD:-$AD}/codex.sh" "$@" --host claude >"$TMP_BASE/out" 2>"$TMP_BASE/err" </dev/null) || RC=$?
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

# starts_with <file> <prefix-file>: <file> begins with the exact bytes of <prefix-file>.
starts_with() { head -c "$(wc -c < "$2" | tr -d ' ')" "$1" | cmp -s - "$2"; }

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
[ -f "$FAKE/log/codex.stdin" ] && starts_with "$FAKE/log/codex.stdin" "$PROMPT"
check "implement stdin starts with the prompt file (byte for byte)" "$?"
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
[ "$RC" = 0 ] && starts_with "$FAKE/log/codex.stdin" "$BIG" && [ "$(wc -c < "$FAKE/log/codex.argv" | tr -d ' ')" -lt 2000 ]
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
[[ "$(cat "$S" 2>/dev/null)" == *"## Specification"*"Spec line SPEC-$MARK"*"## Review Rubric"*"Rubric line RUBRIC-$MARK"*"## Expected behaviour"*"before you read the diff"*"## Git Diff"*"+changed line DIFF-$MARK"*"## Sandbox limits"*"## Instructions"* ]]
check "review prompt is blind first: spec, rubric, expected behaviour, then the diff" "$?"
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
[ "$RC" != 142 ] && [ "$RC" = 0 ] && je '.command == "implement" and .exit_code == 0' && starts_with "$FAKE/log/codex.stdin" "$PROMPT"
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
# adapters.codex.sandbox_mode, adapters.codex.writable_dirs and the legacy sandbox key (#46)
# ---------------------------------------------------------------------------
# cfg: stdin becomes the .metaswarm/external-tools.yaml of the project P.
cfg() { mkdir -p "$P/.metaswarm"; cat > "$P/.metaswarm/external-tools.yaml"; }
impl() { run_ad "$P" implement --worktree "$P" --prompt-file "$PROMPT"; }
rev() { run_ad "$P" review --worktree "$P" --rubric-file "$RUBRIC" --spec-file "$SPEC"; }
# add_dirs: sets ADD_DIRS to the value of every --add-dir of the codex call, read from the
# NUL-separated argv log (a value with a space or a newline stays one element).
add_dirs() {
  local a take=0
  ADD_DIRS=()
  [ -f "$FAKE/log/codex.argv0" ] || return 0
  while IFS= read -r -d '' a; do
    if [ "$take" = 1 ]; then ADD_DIRS[${#ADD_DIRS[@]}]="$a"; take=0; continue; fi
    if [ "$a" = "--add-dir" ]; then take=1; fi
  done < "$FAKE/log/codex.argv0"
}
no_add_dir() { add_dirs; [ "${#ADD_DIRS[@]}" = 0 ] && ! exec_args | grep -q -x -e '--add-dir'; }
mode_arg() { exec_args | awk 'p == "-s" { print; exit } { p = $0 }'; }
never_ran() { [ ! -e "$FAKE/log/codex.argv" ]; }
# refused_config: the implement refusal envelope, and codex was never called (not even --version).
refused_config() {
  [ "$RC" = 1 ] && never_ran && [ "$(printf '%s' "$OUT" | jq -s 'length' 2>/dev/null)" = 1 ] \
    && je '.tool == "codex" and .command == "implement" and .exit_code == 1 and .error_type == "config_error" and (.message | type) == "string" and (.message | length) > 0'
}
errline() { printf '%s\n' "$ERR" | grep -qxF -- "$1"; }
no_sandbox_warning() { ! printf '%s\n' "$ERR" | grep -q '^warning: '; }
LEGACY_WARN='warning: adapters.codex.sandbox is not read; set adapters.codex.sandbox_mode (workspace-write | danger-full-access) instead'
MISSING_WARN='warning: metaswarm-host.sh not found; adapters.codex.sandbox_mode and writable_dirs are not read (using workspace-write)'
IGNORED_WARN='warning: adapters.codex.writable_dirs is ignored under sandbox_mode danger-full-access'
D1="$TMP_BASE/wd-one"
D2="$TMP_BASE/wd with space"
mkdir -p "$D1" "$D2"

echo "Test: sandbox_mode unset or workspace-write"
new_proj
impl
KEYS_OK="$(printf '%s' "$OUT" | jq -c 'keys' 2>/dev/null)"
[ "$RC" = 0 ] && [ "$(mode_arg)" = workspace-write ] && no_add_dir && no_sandbox_warning
check "no config file: -s workspace-write, no --add-dir, no warning" "$?"
new_proj
cfg <<'EOF'
adapters:
  codex:
    enabled: true
    timeout_seconds: 300
EOF
impl
[ "$RC" = 0 ] && [ "$(exec_args)" = "$(want_args exec -s workspace-write --json -C "$P" -)" ] && no_add_dir && no_sandbox_warning
check "a config without the keys: -s workspace-write, no --add-dir, no warning" "$?"
new_proj
cfg <<'EOF'
adapters:
  codex:
    sandbox_mode: workspace-write
EOF
impl
[ "$RC" = 0 ] && [ "$(exec_args)" = "$(want_args exec -s workspace-write --json -C "$P" -)" ] && no_sandbox_warning
check "sandbox_mode: workspace-write -> -s workspace-write" "$?"

echo "Test: sandbox_mode danger-full-access"
new_proj
cfg <<'EOF'
adapters:
  codex:
    sandbox_mode: danger-full-access
EOF
impl
exec_args >> "$DRIFT_ARGS"
[ "$RC" = 0 ] && [ "$(exec_args)" = "$(want_args exec -s danger-full-access --json -C "$P" -)" ] && no_sandbox_warning
check "sandbox_mode: danger-full-access -> exec -s danger-full-access --json -C <worktree> -" "$?"
[ "$(printf '%s' "$OUT" | jq -c 'keys' 2>/dev/null)" = "$KEYS_OK" ] && starts_with "$FAKE/log/codex.stdin" "$PROMPT"
check "danger-full-access: the envelope keys are unchanged and stdin starts with the prompt" "$?"

echo "Test: any other sandbox_mode refuses implement with config_error before codex runs"
# bad_mode <label> <the text after 'sandbox_mode:'>
bad_mode() {
  new_proj
  printf 'adapters:\n  codex:\n    sandbox_mode:%s\n' "$2" | cfg
  impl
  refused_config; check "sandbox_mode $1: exit 1, config_error, codex never ran" "$?"
}
bad_mode "off" " off"
bad_mode "read-only (a Codex value, but not one implement accepts)" " read-only"
bad_mode "none" " none"
bad_mode "Danger-Full-Access (wrong case)" " Danger-Full-Access"
bad_mode "danger-full-access-x (a longer value)" " danger-full-access-x"
bad_mode "an empty string" ' ""'
bad_mode "a whitespace-only string" ' "  "'
bad_mode "a padded value" ' " danger-full-access "'
bad_mode "a number" " 1"
bad_mode "a boolean" " true"
bad_mode "a list" " [danger-full-access]"
bad_mode "blank (not the default)" ""
new_proj
printf 'adapters:\n  codex:\n    sandbox_mode: off\n' | cfg
impl
je '.message | test("sandbox_mode") and test("workspace-write") and test("danger-full-access")' && ! printf '%s' "$OUT" | grep -q 'off'
check "sandbox_mode off: the message names the key and the two values, and does not echo the value" "$?"

echo "Test: writable_dirs become --add-dir arguments under workspace-write"
new_proj
printf 'adapters:\n  codex:\n    writable_dirs: ["%s", "%s"]\n' "$D1" "$D2" | cfg
impl
exec_args >> "$DRIFT_ARGS"
add_dirs
[ "$RC" = 0 ] && [ "${#ADD_DIRS[@]}" = 2 ] && [ "${ADD_DIRS[0]}" = "$D1" ] && [ "${ADD_DIRS[1]}" = "$D2" ]
check "two writable_dirs: two --add-dir arguments in list order, the one with a space intact (NUL-separated argv)" "$?"
[ "$(tr '\0' '\n' < "$FAKE/log/codex.argv0")" = "$(want_args exec -s workspace-write --json -C "$P" --add-dir "$D1" --add-dir "$D2" -)" ]
check "argv is exactly: exec -s workspace-write --json -C <worktree> --add-dir <d1> --add-dir <d2> -" "$?"
[ "$(printf '%s' "$OUT" | jq -c 'keys' 2>/dev/null)" = "$KEYS_OK" ] && no_sandbox_warning && starts_with "$FAKE/log/codex.stdin" "$PROMPT"
check "writable_dirs: the envelope keys are unchanged and stdin starts with the prompt, no warning" "$?"
new_proj
printf 'adapters:\n  codex:\n    sandbox_mode: workspace-write\n    writable_dirs:\n      - %s\n      - %s\n' "$D2" "$D1" | cfg
impl
add_dirs
[ "$RC" = 0 ] && [ "${#ADD_DIRS[@]}" = 2 ] && [ "${ADD_DIRS[0]}" = "$D2" ] && [ "${ADD_DIRS[1]}" = "$D1" ]
check "a block list with sandbox_mode: workspace-write: the order of the list is kept" "$?"
new_proj
printf 'adapters:\n  codex:\n    writable_dirs: ["%s", "%s", "%s", "%s"]\n' "$D2" "$D1" "$D2" "$D1" | cfg
impl
add_dirs
[ "$RC" = 0 ] && [ "${#ADD_DIRS[@]}" = 2 ] && [ "${ADD_DIRS[0]}" = "$D2" ] && [ "${ADD_DIRS[1]}" = "$D1" ]
check "duplicate entries are passed once, in first-seen order" "$?"
new_proj
printf 'adapters:\n  codex:\n    writable_dirs: []\n' | cfg
impl
[ "$RC" = 0 ] && [ "$(exec_args)" = "$(want_args exec -s workspace-write --json -C "$P" -)" ] && no_add_dir
check "writable_dirs: [] -> no --add-dir" "$?"
new_proj
mkdir -p "$P/inside"
ln -s "$D1" "$TMP_BASE/wd-link"
printf 'adapters:\n  codex:\n    writable_dirs: ["%s", "%s"]\n' "$P/inside" "$TMP_BASE/wd-link" | cfg
impl
add_dirs
[ "$RC" = 0 ] && [ "${#ADD_DIRS[@]}" = 2 ] && [ "${ADD_DIRS[0]}" = "$P/inside" ] && [ "${ADD_DIRS[1]}" = "$TMP_BASE/wd-link" ]
check "a directory inside the worktree and a symlink to a directory are passed as given" "$?"

echo "Test: a bad writable_dirs refuses implement with config_error before codex runs"
# bad_dirs <label> <the text after 'writable_dirs:'>
bad_dirs() {
  new_proj
  mkdir -p "$P/relative/dir"   # exists from the adapter's cwd: only the absolute-path rule refuses it
  printf 'adapters:\n  codex:\n    writable_dirs:%s\n' "$2" | cfg
  impl
  refused_config; check "writable_dirs $1: exit 1, config_error, codex never ran" "$?"
}
printf 'a file\n' > "$TMP_BASE/wd-file"
bad_dirs "a string instead of a list" " $D1"
bad_dirs "a relative entry" " [\"$D1\", \"relative/dir\"]"
bad_dirs "a ./ entry" " [\"./\"]"
bad_dirs "a missing directory" " [\"$D1\", \"$TMP_BASE/wd-missing\"]"
bad_dirs "a regular file" " [\"$TMP_BASE/wd-file\"]"
bad_dirs "an entry with a newline escape" " [\"$D1\\nx\"]"
bad_dirs "an empty entry" " [\"\"]"
bad_dirs "blank" ""
new_proj
printf 'adapters:\n  codex:\n    writable_dirs: ["%s", "%s"]\n' "$D1" "$TMP_BASE/wd-missing" | cfg
impl
je '.message | test("writable_dirs") and test("entry 2")'
check "a missing directory: the message names writable_dirs and the entry" "$?"
# An entry with a real newline cannot come out of today's reader (it refuses the escape), so
# a resolver that answers with one stands in: the adapter's own check must refuse it.
# The entry is "<d1>NEWLINE<d2>": the directory of that name exists, and so do both lines of
# it, so only the check for a newline in an entry can refuse it.
NLDIR="$D1
$D2"
mkdir -p "$NLDIR"
NLRES="$TMP_BASE/nlres"
mkdir -p "$NLRES"
{
  printf '#!/usr/bin/env bash\nREAL=%q\nNL=%q\n' "$REPO_ROOT/bin/metaswarm-host.sh" "$NLDIR"
  cat <<'BODY'
case " $* " in
  *" config adapters.codex.writable_dirs "*)
    case " $* " in *"/external-tools.yaml "*) jq -cn --arg d "$NL" '{key: "adapters.codex.writable_dirs", value: [$d]}'; exit 0 ;; esac ;;
esac
exec bash "$REAL" "$@"
BODY
} > "$NLRES/metaswarm-host.sh"
chmod +x "$NLRES/metaswarm-host.sh"
new_proj
XPATH="$NLRES:$FAKE:$REPO_ROOT/bin:$ORIG_PATH" impl
refused_config; check "an entry with a real newline (an existing directory): config_error, codex never ran" "$?"

echo "Test: danger-full-access ignores writable_dirs, with a warning"
new_proj
printf 'adapters:\n  codex:\n    sandbox_mode: danger-full-access\n    writable_dirs: ["%s", "%s"]\n' "$D1" "$D2" | cfg
impl
[ "$RC" = 0 ] && [ "$(exec_args)" = "$(want_args exec -s danger-full-access --json -C "$P" -)" ] && no_add_dir
check "danger-full-access plus writable_dirs: -s danger-full-access and no --add-dir" "$?"
errline "$IGNORED_WARN"; check "danger-full-access plus writable_dirs: the warning is on stderr" "$?"
[ "$(printf '%s' "$OUT" | jq -c 'keys' 2>/dev/null)" = "$KEYS_OK" ] && ! printf '%s' "$OUT" | grep -q 'ignored'
check "danger-full-access plus writable_dirs: the warning is not in the envelope" "$?"
new_proj
printf 'adapters:\n  codex:\n    sandbox_mode: danger-full-access\n    writable_dirs: []\n' | cfg
impl
[ "$RC" = 0 ] && [ "$(mode_arg)" = danger-full-access ] && no_sandbox_warning
check "danger-full-access plus writable_dirs: []: nothing to ignore, no warning" "$?"
new_proj
printf 'adapters:\n  codex:\n    sandbox_mode: danger-full-access\n    writable_dirs: /abs\n' | cfg
impl
refused_config; check "danger-full-access plus an unreadable writable_dirs (a string): config_error" "$?"

echo "Test: the legacy adapters.codex.sandbox key only warns"
new_proj
printf 'adapters:\n  codex:\n    sandbox: none\n' | cfg
impl
[ "$RC" = 0 ] && [ "$(exec_args)" = "$(want_args exec -s workspace-write --json -C "$P" -)" ] && errline "$LEGACY_WARN"
check "implement, sandbox: none only: -s workspace-write plus the exact legacy warning on stderr" "$?"
[ "$(printf '%s' "$OUT" | jq -c 'keys' 2>/dev/null)" = "$KEYS_OK" ] && ! printf '%s' "$OUT" | grep -q 'is not read'
check "implement, sandbox: none: the warning is not in the envelope" "$?"
rev
KEYS_REV_WARN="$(printf '%s' "$OUT" | jq -c 'keys' 2>/dev/null)"
[ "$RC" = 0 ] && [ "$(exec_args)" = "$(want_args exec --sandbox read-only --json -C "$P" -)" ] && errline "$LEGACY_WARN"
check "review, sandbox: none only: --sandbox read-only plus the exact legacy warning on stderr" "$?"
new_proj
rev
[ "$RC" = 0 ] && [ "$(printf '%s' "$OUT" | jq -c 'keys' 2>/dev/null)" = "$KEYS_REV_WARN" ] && no_sandbox_warning
check "review without the legacy key: no warning, and the same envelope keys as with it" "$?"
new_proj
printf 'adapters:\n  codex:\n    sandbox: danger-full-access\n' | cfg
impl
[ "$RC" = 0 ] && [ "$(mode_arg)" = workspace-write ] && errline "$LEGACY_WARN"
check "implement, sandbox: danger-full-access (the legacy key): the mode stays workspace-write" "$?"
new_proj
printf 'adapters:\n  codex:\n    sandbox: docker\n    sandbox_mode: danger-full-access\n' | cfg
impl
[ "$RC" = 0 ] && [ "$(mode_arg)" = danger-full-access ] && errline "$LEGACY_WARN"
check "implement, sandbox plus sandbox_mode: sandbox_mode decides, the legacy warning is still printed" "$?"
new_proj
mkdir -p "$P/.metaswarm"
cat > "$P/.metaswarm/external-tools.yaml" <<'EOF'
adapters:
  codex:
    enabled: true
    timeout_seconds: 300             # Max seconds per invocation before kill
    sandbox: none                    # docker | platform | none
    auth_env_var: "OPENAI_API_KEY"   # Environment variable holding the API key
EOF
impl
[ "$RC" = 0 ] && [ "$(mode_arg)" = workspace-write ] && no_add_dir && errline "$LEGACY_WARN"
check "a config copied from the 0.99.4 template (sandbox: none): workspace-write plus the legacy warning" "$?"
new_proj
mkdir -p "$P/.metaswarm"
cp "$REPO_ROOT/templates/external-tools.yaml" "$P/.metaswarm/external-tools.yaml"
impl
[ "$RC" = 0 ] && [ "$(mode_arg)" = workspace-write ] && no_add_dir && ! printf '%s\n' "$ERR" | grep -qF -- "$LEGACY_WARN"
check "a config copied from the current shipped template: workspace-write, no --add-dir, no legacy warning" "$?"
new_proj
printf 'adapters:\n  codex:\n    sandbox: [none]\n' | cfg
impl
[ "$RC" = 0 ] && [ "$(mode_arg)" = workspace-write ] && no_sandbox_warning
check "implement, a legacy key that cannot be read (a list): best-effort, no warning, the run goes on" "$?"

echo "Test: an unreadable config refuses implement with config_error"
new_proj
printf 'adapters:\n  codex:\n\tsandbox_mode: danger-full-access\n' | cfg
impl
refused_config; check "a config with a tab (unparseable): exit 1, config_error, codex never ran" "$?"
printf '%s' "$OUT" | jq -r .message 2>/dev/null | grep -qF "inside the project's git repository"
check "unparseable config: the message says to run from inside the project's git repository" "$?"
new_proj
printf 'adapters:\n  codex:\n    sandbox_mode: danger-full-access\n' | cfg
mkdir -p "$TMP_BASE/nogit"
run_ad "$TMP_BASE/nogit" implement --worktree "$P" --prompt-file "$PROMPT"
refused_config; check "implement from a cwd outside any git repo: exit 1, config_error, codex never ran" "$?"
printf '%s' "$OUT" | jq -r .message 2>/dev/null | grep -qF "inside the project's git repository"
check "cwd outside any git repo: the message says to run from inside the project's git repository" "$?"

echo "Test: the sandbox refusals come after the nested and usage checks"
new_proj
printf 'adapters:\n  codex:\n    sandbox_mode: off\n' | cfg
METASWARM_ADAPTER_RUN=1 impl
[ "$RC" = 1 ] && je '.error_type == "nested_run"' && never_ran
check "a nested run with a bad sandbox_mode refuses as nested_run" "$?"
run_ad "$P" implement --worktree "$P"
[ "$RC" = 1 ] && [ -z "$OUT" ] && never_ran && printf '%s' "$ERR" | grep -qF 'Error: --prompt-file is required for implement'
check "a missing --prompt-file with a bad sandbox_mode is the usage error" "$?"

echo "Test: a copied install with no resolver runs workspace-write with a warning"
JQBIN="$TMP_BASE/jqbin"
mkdir -p "$JQBIN"
ln -s "$(command -v jq)" "$JQBIN/jq"
ln -s "$(command -v git)" "$JQBIN/git"
COPY="$TMP_BASE/copyroot/skills/external-tools"
mkdir -p "$(dirname "$COPY")"
cp -R "$REPO_ROOT/skills/external-tools" "$COPY"
new_proj
printf 'adapters:\n  codex:\n    sandbox: none\n    sandbox_mode: danger-full-access\n    writable_dirs: ["%s"]\n' "$D1" | cfg
XAD="$COPY/adapters" XPATH="$FAKE:$JQBIN:/usr/bin:/bin" impl
[ "$RC" = 0 ] && je '.command == "implement" and .exit_code == 0 and .error_type == null' \
  && [ "$(exec_args)" = "$(want_args exec -s workspace-write --json -C "$P" -)" ] && no_add_dir
check "no resolver: implement exits 0 with -s workspace-write and no --add-dir (the config is not read)" "$?"
errline "$MISSING_WARN"; check "no resolver: the exact missing-resolver warning is on stderr" "$?"
! errline "$LEGACY_WARN" && [ "$(printf '%s\n' "$ERR" | grep -c '^warning: ')" = 1 ]
check "no resolver: that is the only sandbox warning" "$?"

echo "Test: a stale resolver (found, but it does not know the key) runs workspace-write with a warning"
STALE="$TMP_BASE/stale"
mkdir -p "$STALE"
# make_stale <what the resolver does for 'config adapters.codex.sandbox_mode'>: every other
# call goes to this repo's resolver. Each sandbox_mode call is logged, with the state of its
# --config file.
make_stale() {
  {
    printf '#!/usr/bin/env bash\nREAL=%q\nSLOG=%q\n' "$REPO_ROOT/bin/metaswarm-host.sh" "$STALE/calls"
    cat <<'BODY'
case " $* " in
  *" config adapters.codex.sandbox_mode "*)
    prev=""; state="no --config"
    for a in "$@"; do
      if [ "$prev" = "--config" ]; then
        if [ -f "$a" ] && [ ! -L "$a" ] && [ ! -s "$a" ]; then state="empty-regular-file"; else state="other"; fi
        printf '%s\n' "$a" > "$SLOG.path"
      fi
      prev="$a"
    done
    printf '%s\n' "$state" >> "$SLOG"
BODY
    printf '%s\n' "$1"
    printf '    ;;\nesac\nexec bash "$REAL" "$@"\n'
  } > "$STALE/metaswarm-host.sh"
  chmod +x "$STALE/metaswarm-host.sh"
  rm -f "$STALE/calls" "$STALE/calls.path"
}
STALE_WARN="warning: metaswarm-host.sh at $STALE/metaswarm-host.sh does not know adapters.codex.sandbox_mode (older metaswarm on PATH); using workspace-write"
# stale_row <label> <resolver behaviour>
stale_row() {
  make_stale "$2"
  new_proj
  printf 'adapters:\n  codex:\n    sandbox: none\n    sandbox_mode: danger-full-access\n    writable_dirs: ["%s"]\n' "$D1" | cfg
  XPATH="$STALE:$FAKE:$REPO_ROOT/bin:$ORIG_PATH" impl
  [ "$RC" = 0 ] && je '.exit_code == 0 and .error_type == null' && [ "$(exec_args)" = "$(want_args exec -s workspace-write --json -C "$P" -)" ] && no_add_dir
  check "stale resolver ($1): implement exits 0 with -s workspace-write and no --add-dir" "$?"
  errline "$STALE_WARN" && [ "$(printf '%s\n' "$ERR" | grep -c '^warning: ')" = 1 ]
  check "stale resolver ($1): the exact stale-resolver warning, and no other sandbox warning" "$?"
}
stale_row "exits 2 for the key" 'echo "metaswarm-host.sh: config: the requested key is not readable through this command" >&2; exit 2'
[ "$(cat "$STALE/calls" 2>/dev/null)" = "empty-regular-file" ]
check "the probe is one call, with an empty regular file as --config (and the key is not read again)" "$?"
PROBE_PATH="$(cat "$STALE/calls.path" 2>/dev/null)"
[ -n "$PROBE_PATH" ] && [ ! -e "$PROBE_PATH" ]
check "the probe file is removed after the probe" "$?"
stale_row "answers the configured value for an empty file" 'echo "{\"key\":\"adapters.codex.sandbox_mode\",\"value\":\"danger-full-access\"}"; exit 0'
stale_row "exits 0 with text that is not JSON" 'echo danger-full-access; exit 0'
stale_row "exits 0 with null for another key" 'echo "{\"key\":\"adapters.codex.enabled\",\"value\":null}"; exit 0'
stale_row "prints the null answer but exits 1" 'echo "{\"key\":\"adapters.codex.sandbox_mode\",\"value\":null}"; exit 1'
stale_row "exits 0 with no output" 'exit 0'

echo "Test: the probe file never outlives the sandbox checks"
PTMP="$TMP_BASE/ptmp"
mkdir -p "$PTMP"
new_proj
printf 'adapters:\n  codex:\n    sandbox_mode: off\n' | cfg
TMPDIR="$PTMP" impl
refused_config && [ -z "$(ls -A "$PTMP")" ]
check "a refused run leaves nothing in TMPDIR (the probe file is gone, no tmp dir was made)" "$?"
new_proj
printf 'adapters:\n  codex:\n    sandbox_mode: danger-full-access\n' | cfg
TMPDIR="$PTMP" impl
[ "$RC" = 0 ] && [ "$(mode_arg)" = danger-full-access ] && [ -z "$(ls -A "$PTMP")" ]
check "a good run leaves nothing in TMPDIR" "$?"
new_proj
printf 'adapters:\n  codex:\n    sandbox_mode: danger-full-access\n' | cfg
# A mktemp that fails stands first on PATH (a missing TMPDIR does not fail mktemp on macOS).
NOMK="$TMP_BASE/nomktemp"
mkdir -p "$NOMK"
printf '#!/bin/sh\necho "mktemp: failed" >&2\nexit 1\n' > "$NOMK/mktemp"
chmod +x "$NOMK/mktemp"
XPATH="$NOMK:$FAKE:$REPO_ROOT/bin:$ORIG_PATH" impl
[ "$RC" = 1 ] && never_ran && [ -z "$OUT" ] && printf '%s' "$ERR" | grep -qF 'Error: cannot create a temporary file to check metaswarm-host.sh'
check "the probe file cannot be created: implement fails before codex runs (never danger-full-access unprobed)" "$?"

echo "Test: review ignores sandbox_mode and writable_dirs, and never fails on the config"
new_proj
printf 'adapters:\n  codex:\n    sandbox_mode: danger-full-access\n    writable_dirs: ["%s"]\n' "$D1" | cfg
rev
[ "$RC" = 0 ] && [ "$(exec_args)" = "$(want_args exec --sandbox read-only --json -C "$P" -)" ] && no_add_dir && no_sandbox_warning
check "review with danger-full-access and writable_dirs: still --sandbox read-only, no --add-dir, no warning" "$?"
new_proj
printf 'adapters:\n  codex:\n    sandbox_mode: off\n    writable_dirs: /abs\n' | cfg
rev
[ "$RC" = 0 ] && [ "$(exec_args)" = "$(want_args exec --sandbox read-only --json -C "$P" -)" ] && no_sandbox_warning
check "review with a bad sandbox_mode and writable_dirs: runs read-only (those keys are not read)" "$?"
# A resolver whose config command fails (as test-adapter-common.sh does for the family lookup).
CFGFAIL="$TMP_BASE/cfgfail"
mkdir -p "$CFGFAIL"
{
  printf '#!/usr/bin/env bash\nREAL=%q\nCLOG=%q\n' "$REPO_ROOT/bin/metaswarm-host.sh" "$CFGFAIL/calls"
  cat <<'BODY'
case " $* " in *" config "*) printf '%s\n' "$*" >> "$CLOG"; echo "metaswarm-host.sh: config: broken" >&2; exit 3 ;; esac
exec bash "$REAL" "$@"
BODY
} > "$CFGFAIL/metaswarm-host.sh"
chmod +x "$CFGFAIL/metaswarm-host.sh"
new_proj
printf 'adapters:\n  codex:\n    sandbox: none\n' | cfg
XPATH="$CFGFAIL:$FAKE:$REPO_ROOT/bin:$ORIG_PATH" rev
[ "$RC" = 0 ] && je '.command == "review" and .exit_code == 0' && [ "$(exec_args)" = "$(want_args exec --sandbox read-only --json -C "$P" -)" ] && no_sandbox_warning
check "review with a resolver whose config fails: exits 0, read-only, silently" "$?"
[ -f "$CFGFAIL/calls" ] && ! grep -q -e 'sandbox_mode' -e 'writable_dirs' "$CFGFAIL/calls" && grep -q 'config adapters.codex.sandbox ' "$CFGFAIL/calls"
check "review reads only the legacy sandbox key" "$?"
new_proj
printf 'adapters:\n  codex:\n\tsandbox: none\n' | cfg
rev
[ "$RC" = 0 ] && [ "$(exec_args)" = "$(want_args exec --sandbox read-only --json -C "$P" -)" ] && no_sandbox_warning
check "review with an unparseable config: exits 0, read-only, silently" "$?"
new_proj
printf 'adapters:\n  codex:\n    sandbox: none\n' | cfg
run_ad "$TMP_BASE/nogit" review --worktree "$P" --rubric-file "$RUBRIC" --spec-file "$SPEC"
[ "$RC" = 0 ] && [ "$(exec_args)" = "$(want_args exec --sandbox read-only --json -C "$P" -)" ] && no_sandbox_warning
check "review from a cwd outside any git repo: exits 0, read-only, silently" "$?"
new_proj
printf 'adapters:\n  codex:\n    sandbox: none\n' | cfg
XAD="$COPY/adapters" XPATH="$FAKE:$JQBIN:/usr/bin:/bin" rev
[ "$RC" = 0 ] && [ "$(exec_args)" = "$(want_args exec --sandbox read-only --json -C "$P" -)" ] && no_sandbox_warning
check "review with no resolver: exits 0, read-only, no sandbox warning" "$?"

# ---------------------------------------------------------------------------
# The sandbox limits the prompts state (#150)
# ---------------------------------------------------------------------------
# after_prompt: what stdin holds after the bytes of the prompt file $1.
after_prompt() { tail -c +"$(( $(wc -c < "$1" | tr -d ' ') + 1 ))" "$FAKE/log/codex.stdin"; }
# ws_block <worktree> [dir...]: the exact workspace-write block, after one blank line, ending in a newline.
ws_block() {
  local w="$1" d
  shift
  printf '\n## Sandbox limits (set by the metaswarm adapter)\n'
  printf 'You run in Codex'"'"'s workspace-write sandbox. You can write files only inside %s and the system temp directories.\n' "$w"
  if [ "$#" -gt 0 ]; then
    printf 'You can also write inside these directories:\n'
    for d in "$@"; do printf '%s\n' "$d"; done
  fi
  printf 'Shell commands have no network access, and binding a socket or calling setgid fails with a permission error. If a test or build fails only for one of these reasons, name it in your final message as a sandbox limit. Do not change code to work around it and do not count it as a code failure: the orchestrator runs the full gates outside the sandbox.\n'
}
dfa_block() {
  printf '\n## Sandbox (set by the metaswarm adapter)\n'
  printf 'You run without Codex'"'"'s sandbox (danger-full-access). Writes outside the worktree and network access are not blocked: change only files inside %s.\n' "$1"
}
REVIEW_BLOCK='## Sandbox limits
You run in Codex'"'"'s read-only sandbox: you cannot write files, so tests, builds and linters fail to start. Do not run them and do not report them as unverified; the orchestrator runs the gates itself. Judge the diff and the source.'

echo "Test: implement appends the workspace-write block to the prompt"
new_proj
impl
ws_block "$P" > "$TMP_BASE/want.block"
[ "$RC" = 0 ] && starts_with "$FAKE/log/codex.stdin" "$PROMPT" && after_prompt "$PROMPT" | cmp -s - "$TMP_BASE/want.block"
check "workspace-write: stdin is the prompt bytes then the exact block, worktree filled in, no dirs line" "$?"
! grep -qF 'You can also write inside these directories:' "$FAKE/log/codex.stdin" && ! grep -qF '<worktree>' "$FAKE/log/codex.stdin"
check "workspace-write without writable_dirs: no dirs line, no unfilled <worktree>" "$?"
[ "$(cat "$FAKE/log/codex.promptfile" 2>/dev/null)" = "name=prompt.md mode=600 dir=700" ]
check "the prompt file with the block is still a mode-600 prompt.md in the mode-700 tmp dir" "$?"

new_proj
printf 'adapters:\n  codex:\n    writable_dirs: ["%s", "%s"]\n' "$D1" "$D2" | cfg
impl
ws_block "$P" "$D1" "$D2" > "$TMP_BASE/want.block"
[ "$RC" = 0 ] && starts_with "$FAKE/log/codex.stdin" "$PROMPT" && after_prompt "$PROMPT" | cmp -s - "$TMP_BASE/want.block"
check "writable_dirs: the dirs line, then each dir on its own line in --add-dir order (a dir with a space intact)" "$?"
grep -qxF "$D2" "$FAKE/log/codex.stdin"
check "a writable dir with a space is alone on its line" "$?"

new_proj
printf 'adapters:\n  codex:\n    writable_dirs: []\n' | cfg
impl
ws_block "$P" > "$TMP_BASE/want.block"
[ "$RC" = 0 ] && after_prompt "$PROMPT" | cmp -s - "$TMP_BASE/want.block"
check "writable_dirs: [] -> no dirs line" "$?"

echo "Test: implement under danger-full-access appends the danger block"
new_proj
printf 'adapters:\n  codex:\n    sandbox_mode: danger-full-access\n    writable_dirs: ["%s"]\n' "$D1" | cfg
impl
dfa_block "$P" > "$TMP_BASE/want.block"
[ "$RC" = 0 ] && starts_with "$FAKE/log/codex.stdin" "$PROMPT" && after_prompt "$PROMPT" | cmp -s - "$TMP_BASE/want.block"
check "danger-full-access: stdin is the prompt bytes then the exact block, worktree filled in" "$?"
! grep -qF 'You can also write inside' "$FAKE/log/codex.stdin" && ! grep -qF 'Sandbox limits' "$FAKE/log/codex.stdin"
check "danger-full-access: no workspace-write text and no dirs line" "$?"

echo "Test: review states the read-only limits before the instructions"
new_proj
rev
S="$(cat "$FAKE/log/codex.stdin")"
[ "$RC" = 0 ] && [[ "$S" == *"$(printf '\n\n%s\n\n## Instructions\n1. Evaluate each criterion' "$REVIEW_BLOCK")"* ]]
check "review: the exact read-only block sits right before ## Instructions" "$?"
[[ "$S" == *"## Specification"*"## Sandbox limits"*"## Instructions"* ]] && [ "$(grep -c '^## Sandbox limits' "$FAKE/log/codex.stdin")" = 1 ]
check "review: the block comes after the specification, once" "$?"
[[ "$S" == *"Do not run them and do not report them as unverified"* ]] && ! printf '%s' "$S" | grep -qF 'workspace-write'
check "review: no workspace-write text" "$?"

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
# and with-model implement and review, implement under danger-full-access, and implement
# with writable_dirs). Flag values are dropped; the lone - is not a flag.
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
  for want in -s --sandbox --json -m -C --add-dir; do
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
  [ "$AVALUES" = "$(printf 'danger-full-access\nread-only\nworkspace-write\n')" ] || fail "drift: expected the adapter to pass danger-full-access, read-only and workspace-write, got: $AVALUES"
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
