#!/usr/bin/env bash
# tests/external-tools/helpers.sh — shared helpers for the external-tools suites (#137).
# Source it; it defines functions only (no side effects on load). Not a suite itself
# (the enforcement glob is tests/*/test-*.sh).
#
#   ms_neutral_env            host-neutral environment (see below)
#   findings <jq-path>        jq -r of fixtures/agy/runtime-findings.json
#   file_mode <path>          octal permission bits, BSD/macOS and GNU
#   new_repo                  prints the path of a temp git repo with one commit
#   make_fake_agy <dir>       writes <dir>/agy, a fake that logs and replays fixtures
#   make_fake_claude <dir>    writes <dir>/claude, the same for claude

MS_HELPERS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MS_FIXTURES="$MS_HELPERS_DIR/fixtures"
MS_FINDINGS="$MS_FIXTURES/agy/runtime-findings.json"

# ms_neutral_env: results must not depend on the CLI that launched the suite. Unsets every
# ANTIGRAVITY_*, CLAUDE_CODE_* and CODEX_* variable plus CLAUDECODE, METASWARM_HOST and
# METASWARM_ADAPTER_RUN, and points HOME, XDG_CONFIG_HOME and XDG_STATE_HOME at fresh temp
# dirs under MS_NEUTRAL_ROOT (exported; the suite removes it in its EXIT trap). A suite that
# needs CODEX_HOME sets it after this call.
ms_neutral_env() {
  local v
  for v in $(compgen -e); do
    case "$v" in
      ANTIGRAVITY_* | CLAUDE_CODE_* | CODEX_* | CLAUDECODE | METASWARM_HOST | METASWARM_ADAPTER_RUN) unset "$v" ;;
    esac
  done
  MS_NEUTRAL_ROOT="$(mktemp -d)"
  mkdir -p "$MS_NEUTRAL_ROOT/home" "$MS_NEUTRAL_ROOT/config" "$MS_NEUTRAL_ROOT/state"
  export MS_NEUTRAL_ROOT
  export HOME="$MS_NEUTRAL_ROOT/home"
  export XDG_CONFIG_HOME="$MS_NEUTRAL_ROOT/config"
  export XDG_STATE_HOME="$MS_NEUTRAL_ROOT/state"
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
# $FAKE_LOG/<name>.argv and its environment to <name>.env; stdin goes to <name>.stdin when
# it is read. Fixtures replay as <case>.json or <case>.jsonl on stdout, <case>.stderr on
# stderr, and exit with <case>.exit (claude: 1 when the envelope has is_error true).
_ms_fake_prelude() {
  cat <<'PRELUDE'
log="${FAKE_LOG:-${TMPDIR:-/tmp}}"
mkdir -p "$log"
{ for a in "$@"; do printf '%s\n' "$a"; done; printf -- '--\n'; } >> "$log/$NAME.argv"
{ env; printf -- '--\n'; } >> "$log/$NAME.env"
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
  models) cat "$FIX/models.txt"; exit 0 ;;
  usage)
    if [ "${FAKE_AGY_USAGE:-ok}" = signed-out ]; then
      jq -r .stdout "$FIX/usage-signed-out.json"; jq -r .stderr "$FIX/usage-signed-out.json" >&2
      exit "$(jq -r .exit "$FIX/usage-signed-out.json")"
    fi
    cat "$FIX/usage-ok.json"; exit 0 ;;
esac
stream_in=0; stream_out=0; prev=""
for a in "$@"; do
  case "$prev" in
    --print-timeout)
      if ! printf '%s' "$a" | grep -Eq '^[0-9]+(\.[0-9]+)?(ns|us|ms|s|m|h)$'; then
        echo "invalid value \"$a\" for flag -print-timeout: time: missing unit in duration \"$a\"" >&2; exit 2
      fi ;;
    --input-format) [ "$a" = stream-json ] && stream_in=1 ;;
    --output-format) [ "$a" = stream-json ] && stream_out=1 ;;
  esac
  prev="$a"
done
if [ "$stream_in" = 1 ]; then
  [ "$stream_out" = 1 ] || { echo "Error: --input-format stream-json requires --output-format stream-json" >&2; exit 2; }
  : > "$log/agy.stdin.cur"
  while IFS= read -r line || [ -n "$line" ]; do
    printf '%s\n' "$line" >> "$log/agy.stdin.cur"
    [ -z "$line" ] && continue
    printf '%s' "$line" | jq -e . >/dev/null 2>&1 || { cat "$log/agy.stdin.cur" >> "$log/agy.stdin"; echo "error: failed to decode stream input" >&2; exit 2; }
  done
  cat "$log/agy.stdin.cur" >> "$log/agy.stdin"; rm -f "$log/agy.stdin.cur"
fi
if [ -n "${FAKE_AGY_TOUCH:-}" ]; then printf 'fake agy change\n' > "$FAKE_AGY_TOUCH"; fi
if [ -n "${FAKE_AGY_COMMIT:-}" ]; then
  printf 'fake agy commit\n' > "$FAKE_AGY_COMMIT"
  git add -- "$FAKE_AGY_COMMIT" >/dev/null 2>&1
  git -c user.name=fake-agy -c user.email=noreply@example.invalid -c commit.gpgsign=false \
    -c core.hooksPath=/dev/null commit -q -m "fake agy commit" >/dev/null 2>&1
fi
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
    if [ "${FAKE_CLAUDE_AUTH:-in}" = out ]; then cat "$FIX/auth-status-out.json"; exit 1; fi
    cat "$FIX/auth-status-in.json"; exit 0 ;;
esac
print=0
for a in "$@"; do case "$a" in -p | --print) print=1 ;; esac; done
# The adapter sends the prompt on stdin; a suite must give the fake a stdin (a pipe or /dev/null).
if [ "$print" = 1 ] && [ ! -t 0 ] && [ "${FAKE_NO_STDIN:-0}" != 1 ]; then
  { cat; printf '\n--\n'; } >> "$log/claude.stdin"
fi
replay "${FAKE_CLAUDE_CASE:-success}"
BODY
  } > "$f"
  chmod +x "$f"
}
