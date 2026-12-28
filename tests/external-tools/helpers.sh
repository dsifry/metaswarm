#!/usr/bin/env bash
# tests/external-tools/helpers.sh — shared helpers for the external-tools suites (#137).
# Source it; it defines functions only (no side effects on load). Not a suite itself
# (the enforcement glob is tests/*/test-*.sh).
#
#   ms_neutral_env            host-neutral environment (see below)
#   ms_mktemp_in_tmpdir       makes mktemp honour TMPDIR on macOS (for leftover checks)
#   findings <jq-path>        jq -r of fixtures/agy/runtime-findings.json
#   file_mode <path>          octal permission bits, BSD/macOS and GNU
#   new_repo                  prints the path of a temp git repo with one commit
#   make_fake_agy <dir>       writes <dir>/agy, a fake that logs and replays fixtures
#   make_fake_claude <dir>    writes <dir>/claude, the same for claude
#
# The adapters run agy and claude under env -i, so a FAKE_* variable in the suite's environment
# never reaches the fake. Each fake therefore also sources <dir>/<name>.conf (plain NAME=value
# shell lines, written with printf %q) when that file exists; a value there wins.

MS_HELPERS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MS_FIXTURES="$MS_HELPERS_DIR/fixtures"
MS_FINDINGS="$MS_FIXTURES/agy/runtime-findings.json"

# ms_neutral_env: results must not depend on the CLI that launched the suite. Unsets every
# ANTIGRAVITY_*, ANTHROPIC_*, CLAUDE_CODE_* and CODEX_* variable plus CLAUDECODE, METASWARM_HOST
# and METASWARM_ADAPTER_RUN, and points HOME, XDG_CONFIG_HOME, XDG_STATE_HOME and TMPDIR at fresh
# temp dirs under MS_NEUTRAL_ROOT (exported; the suite removes it in its EXIT trap). With its own
# TMPDIR, a "nothing left behind" row does not see files of a suite that runs at the same time.
# On macOS such a suite also needs ms_mktemp_in_tmpdir, called after this.
# A suite that needs CODEX_HOME sets it after this call.
ms_neutral_env() {
  local v
  for v in $(compgen -e); do
    case "$v" in
      ANTIGRAVITY_* | ANTHROPIC_* | CLAUDE_CODE_* | CODEX_* | CLAUDECODE | METASWARM_HOST | METASWARM_ADAPTER_RUN) unset "$v" ;;
    esac
  done
  MS_NEUTRAL_ROOT="$(mktemp -d)"
  mkdir -p "$MS_NEUTRAL_ROOT/home" "$MS_NEUTRAL_ROOT/config" "$MS_NEUTRAL_ROOT/state" "$MS_NEUTRAL_ROOT/tmp"
  export MS_NEUTRAL_ROOT
  export TMPDIR="$MS_NEUTRAL_ROOT/tmp"
  export HOME="$MS_NEUTRAL_ROOT/home"
  export XDG_CONFIG_HOME="$MS_NEUTRAL_ROOT/config"
  export XDG_STATE_HOME="$MS_NEUTRAL_ROOT/state"
}

# ms_mktemp_in_tmpdir: macOS mktemp ignores TMPDIR, with -t and without a template, so a row that
# looks for leftovers in TMPDIR would pass without seeing them. This wrapper puts such files in
# TMPDIR, as GNU mktemp does. It is exported, so bash scripts under test use it too, and it still
# runs the mktemp that PATH finds. Do not call it in a suite that links tools by `command -v`:
# that prints a function's name, not a path.
ms_mktemp_in_tmpdir() {
  mktemp() {
    local flags="" name=""
    while [ $# -gt 0 ]; do
      case "$1" in
        -d | -q | -u) flags="$flags $1"; shift ;;
        -t) name="${2:?mktemp -t needs a template}"; shift 2 ;;
        *) # a template with its own path, or an option this wrapper does not know
          # shellcheck disable=SC2086 # flags is a list of single options
          command mktemp $flags "$@"; return ;;
      esac
    done
    # shellcheck disable=SC2086
    command mktemp $flags "${TMPDIR:-/tmp}/${name:-tmp.XXXXXXXXXX}"
  }
  export -f mktemp
}

# findings <jq-path>: one recorded runtime fact, raw.
findings() {
  jq -r "$1" "$MS_FINDINGS"
}

# file_mode <path>: permission bits in octal (e.g. 600), never a bare stat.
file_mode() {
  if stat -c %a "$1" >/dev/null 2>&1; then
    stat -c %a "$1"
  else
    stat -f %Lp "$1"
  fi
}

# new_repo: temp git repo with one commit; prints its path. Works without a global git config.
new_repo() {
  local d
  d="$(mktemp -d)"
  git -C "$d" init -q
  printf 'seed\n' > "$d/README.md"
  git -C "$d" add README.md
  git -C "$d" -c user.name=metaswarm-test -c user.email=noreply@example.invalid \
    -c commit.gpgsign=false -c core.hooksPath=/dev/null commit -q -m seed
  printf '%s\n' "$d"
}

# Shared body of both fakes. Each call appends its argv (one arg per line, then "--") to
# $FAKE_LOG/<name>.argv, its environment to <name>.env and its physical cwd to <name>.cwd;
# stdin goes to <name>.stdin when it is read. FAKE_<NAME>_REPLAY_FILE replays any file on stdout
# and FAKE_<NAME>_EXIT sets the exit code, for cases no fixture covers. Fixtures replay as <case>.json or <case>.jsonl on stdout, <case>.stderr on
# stderr, and exit with <case>.exit (claude: 1 when the envelope has is_error true).
_ms_fake_prelude() {
  cat <<'PRELUDE'
{ env; printf -- '--\n'; } > "${TMPDIR:-/tmp}/.fake-$NAME-env.$$"
conf="$(cd "$(dirname "$0")" && pwd)/$NAME.conf"
# shellcheck source=/dev/null
[ -f "$conf" ] && . "$conf"
log="${FAKE_LOG:-${TMPDIR:-/tmp}}"
mkdir -p "$log"
{ for a in "$@"; do printf '%s\n' "$a"; done; printf -- '--\n'; } >> "$log/$NAME.argv"
cat "${TMPDIR:-/tmp}/.fake-$NAME-env.$$" >> "$log/$NAME.env"; rm -f "${TMPDIR:-/tmp}/.fake-$NAME-env.$$"
pwd -P >> "$log/$NAME.cwd"
replay() {
  local base="$FIX/$1" rc=0
  if [ -f "$base.json" ]; then cat "$base.json"; elif [ -f "$base.jsonl" ]; then cat "$base.jsonl"; fi
  [ -f "$base.stderr" ] && cat "$base.stderr" >&2
  if [ -f "$base.exit" ]; then rc="$(tr -d '[:space:]' < "$base.exit")"
  elif [ "$NAME" = claude ] && [ -f "$base.json" ] && jq -e '.is_error == true' "$base.json" >/dev/null 2>&1; then rc=1; fi
  if [ ! -f "$base.json" ] && [ ! -f "$base.jsonl" ] && [ ! -f "$base.stderr" ]; then
    echo "fake $NAME: no fixture for case '$1'" >&2; rc=99
  fi
  exit "$rc"
}
replay_file() {
  cat "$1"
  exit "${2:-0}"
}
PRELUDE
}

make_fake_agy() {
  local f="$1/agy"
  {
    printf '#!/usr/bin/env bash\nNAME=agy\nFIX=%q\n' "$MS_FIXTURES/agy"
    _ms_fake_prelude
    cat <<'BODY'
case "${1:-}" in
  --version) printf '%s\n' "${FAKE_AGY_VERSION:-$(jq -r .agy_version "$FIX/runtime-findings.json")}"; exit 0 ;;
  models)
    case "${FAKE_AGY_MODELS:-}" in
      "") cat "$FIX/models.txt" ;;
      fail) echo "error: could not list models" >&2; exit 1 ;;
      empty) ;;
      *) cat "$FAKE_AGY_MODELS" ;;
    esac
    exit 0 ;;
  usage)
    if [ "${FAKE_AGY_USAGE:-ok}" = signed-out ]; then
      jq -r .stdout "$FIX/usage-signed-out.json"; jq -r .stderr "$FIX/usage-signed-out.json" >&2
      exit "$(jq -r .exit "$FIX/usage-signed-out.json")"
    fi
    cat "$FIX/usage-ok.json"; exit 0 ;;
esac
stream_in=0; stream_out=0; prev=""; agent=""; adddir=""
check_duration() {
  if ! printf '%s' "$1" | grep -Eq '^[0-9]+(\.[0-9]+)?(ns|us|ms|s|m|h)$'; then
    echo "invalid value \"$1\" for flag -print-timeout: time: missing unit in duration \"$1\"" >&2; exit 2
  fi
}
for a in "$@"; do
  case "$a" in --print-timeout=*) check_duration "${a#--print-timeout=}" ;; esac
  case "$prev" in
    --print-timeout) check_duration "$a" ;;
    --input-format) [ "$a" = stream-json ] && stream_in=1 ;;
    --output-format) [ "$a" = stream-json ] && stream_out=1 ;;
    --agent) agent="$a" ;;
    --add-dir) adddir="$a" ;;
  esac
  prev="$a"
done
# The real agy exits 1 in -p when --agent names an agent it cannot find. The agent file is
# copied into the log, because the adapter removes its temp dir after the run.
if [ -n "$agent" ]; then
  if [ -n "$adddir" ] && [ -f "$adddir/.agents/agents/$agent.md" ]; then
    cp "$adddir/.agents/agents/$agent.md" "$log/agy.agent.md"
  else
    echo "error: unknown agent \"$agent\"" >&2; exit 1
  fi
fi
if [ "$stream_in" = 1 ]; then
  [ "$stream_out" = 1 ] || { echo "Error: --input-format stream-json requires --output-format stream-json" >&2; exit 2; }
  : > "$log/agy.stdin.cur"
  while IFS= read -r line || [ -n "$line" ]; do
    printf '%s\n' "$line" >> "$log/agy.stdin.cur"
    [ -z "$line" ] && continue
    printf '%s' "$line" | jq -e . >/dev/null 2>&1 || { cat "$log/agy.stdin.cur" >> "$log/agy.stdin"; echo "error: failed to decode stream input" >&2; exit 1; }
  done
  cat "$log/agy.stdin.cur" >> "$log/agy.stdin"; rm -f "$log/agy.stdin.cur"
fi
if [ -n "${FAKE_AGY_SLEEP:-}" ]; then sleep "$FAKE_AGY_SLEEP"; fi
if [ -n "${FAKE_AGY_RUN:-}" ]; then bash "$FAKE_AGY_RUN" >/dev/null 2>&1; fi
if [ -n "${FAKE_AGY_TOUCH:-}" ]; then printf 'fake agy change\n' > "$FAKE_AGY_TOUCH"; fi
if [ -n "${FAKE_AGY_COMMIT:-}" ]; then
  printf 'fake agy commit\n' > "$FAKE_AGY_COMMIT"
  git add -- "$FAKE_AGY_COMMIT" >/dev/null 2>&1
  git -c user.name=fake-agy -c user.email=noreply@example.invalid -c commit.gpgsign=false \
    -c core.hooksPath=/dev/null commit -q -m "fake agy commit" >/dev/null 2>&1
fi
if [ -n "${FAKE_AGY_REPLAY_FILE:-}" ]; then replay_file "$FAKE_AGY_REPLAY_FILE" "${FAKE_AGY_EXIT:-0}"; fi
replay "${FAKE_AGY_CASE:-success}"
BODY
  } > "$f"
  chmod +x "$f"
}

make_fake_claude() {
  local f="$1/claude"
  {
    printf '#!/usr/bin/env bash\nNAME=claude\nFIX=%q\n' "$MS_FIXTURES/claude"
    _ms_fake_prelude
    cat <<'BODY'
case "${1:-}" in
  --version) printf '%s (Claude Code)\n' "${FAKE_CLAUDE_VERSION:-$(jq -r .claude_version "$FIX/../agy/runtime-findings.json")}"; exit 0 ;;
  auth)
    # FAKE_CLAUDE_AUTH: in (default) | out | garbage (exit 0, not JSON) | in-exit1 (logged-in
    # JSON, exit 1) | a file to replay with exit 0 (a logged-in answer that holds an email).
    case "${FAKE_CLAUDE_AUTH:-in}" in
      in) cat "$FIX/auth-status-in.json"; exit 0 ;;
      out) cat "$FIX/auth-status-out.json"; exit 1 ;;
      garbage) echo "Logged in"; exit 0 ;;
      in-exit1) cat "$FIX/auth-status-in.json"; exit 1 ;;
      *) cat "$FAKE_CLAUDE_AUTH"; exit 0 ;;
    esac ;;
esac
print=0; prev=""
for a in "$@"; do
  case "$a" in -p | --print) print=1 ;; esac
  # The real claude exits 1 on a --json-schema that is not JSON, or whose $schema is the
  # 2020-12 URI (runtime-findings.json claude_json_schema_notes), and on --settings that is
  # neither JSON nor a file.
  if [ "$prev" = --json-schema ]; then
    if ! printf '%s' "$a" | jq -e 'type == "object" and (has("$schema") | not)' >/dev/null 2>&1; then
      echo "Error: --json-schema: no schema with key or ref" >&2; exit 1
    fi
  fi
  if [ "$prev" = --settings ] && [ ! -f "$a" ]; then
    printf '%s' "$a" | jq -e 'type == "object"' >/dev/null 2>&1 || { echo "Error: --settings is not valid JSON" >&2; exit 1; }
  fi
  prev="$a"
done
# The adapter sends the prompt on stdin; a suite must give the fake a stdin (a pipe or /dev/null).
if [ "$print" = 1 ] && [ ! -t 0 ] && [ "${FAKE_NO_STDIN:-0}" != 1 ]; then
  { cat; printf '\n--\n'; } >> "$log/claude.stdin"
fi
if [ -n "${FAKE_CLAUDE_SLEEP:-}" ]; then sleep "$FAKE_CLAUDE_SLEEP"; fi
if [ -n "${FAKE_CLAUDE_RUN:-}" ]; then bash "$FAKE_CLAUDE_RUN" >/dev/null 2>&1; fi
if [ -n "${FAKE_CLAUDE_TOUCH:-}" ]; then printf 'fake claude change\n' > "$FAKE_CLAUDE_TOUCH"; fi
if [ -n "${FAKE_CLAUDE_COMMIT:-}" ]; then
  printf 'fake claude commit\n' > "$FAKE_CLAUDE_COMMIT"
  git add -- "$FAKE_CLAUDE_COMMIT" >/dev/null 2>&1
  git -c user.name=fake-claude -c user.email=noreply@example.invalid -c commit.gpgsign=false \
    -c core.hooksPath=/dev/null commit -q -m "fake claude commit" >/dev/null 2>&1
fi
if [ -n "${FAKE_CLAUDE_REPLAY_FILE:-}" ]; then replay_file "$FAKE_CLAUDE_REPLAY_FILE" "${FAKE_CLAUDE_EXIT:-0}"; fi
replay "${FAKE_CLAUDE_CASE:-success}"
BODY
  } > "$f"
  chmod +x "$f"
}
