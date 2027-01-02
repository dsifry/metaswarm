#!/usr/bin/env bash
# metaswarm-host.sh — the single owner of host detection, the model-family map, the tested
# agy / Claude Code version ranges and the only shell reader of .metaswarm/external-tools.yaml.
#
#   metaswarm-host.sh [--host H]                 {"host","family","source","warnings":[...]}
#   metaswarm-host.sh family <tool>              {"tool","family"}
#   metaswarm-host.sh agy-range                  {"min","max_minor","installed","in_range"}
#   metaswarm-host.sh claude-range               same shape
#   metaswarm-host.sh config <key> [--config <path>]   {"key","value"}
#   metaswarm-host.sh consent <tool> --check     {"tool","granted","reason"}; exit 0 granted, 1 not, 2 could not check
#   metaswarm-host.sh consent <tool> --statement [--json]   the risk statement; --json: {"tool","risk_version","statement"}
#   metaswarm-host.sh consent <tool> --accept --risk-version N   records the user's own yes (only for the current N)
#   metaswarm-host.sh consent <tool> --revoke    removes it
#   metaswarm-host.sh consent --list             {"repo","entries"}
#   metaswarm-host.sh consent <tool>             in a terminal: shows the statement, asks for the tool name
#   metaswarm-host.sh reviewers [--config <path>]   {"host","review","implement","excluded","warnings"}
#
# --host H (claude|codex|antigravity|gemini|pi) is a global option, accepted before or after the
# subcommand. Every subcommand prints exactly one JSON line on stdout and exits 0 (yes / ok) or
# 1 (no / out of range). A usage or read error exits 2 with a message on stderr and NOTHING on
# stdout, so a caller that does not get the documented JSON must treat the answer as "no".
# (consent <tool> --statement without --json prints the statement as plain text.)
#
# Host detection steers routing only; it is never a security control. Config values are data:
# they are parsed by awk, emitted by jq and never evaluated.
# Bash 3.2 compatible (no associative arrays, no mapfile). Requires jq.

# --- Shell constants (single owner; adapters call this script and never copy these) ---
AGY_MIN=1.5.22
AGY_MAX_MINOR=1.5
CLAUDE_MIN=2.1.302
CLAUDE_MAX_MINOR=2.1
RISK_VERSION=1
UNKNOWN_HOST_WARNING="metaswarm could not detect its host; set METASWARM_HOST or pass --host (claude|codex|antigravity|gemini|pi)"
# Environment signals (tests/external-tools/fixtures/agy/runtime-findings.json .host_signals).
# No Gemini CLI signal is verified, so none is listed; the Gemini instruction files pass --host.
CODEX_SIGNALS="CODEX_THREAD_ID"
GEMINI_SIGNALS=""
MS_CONFIG_MAX_BYTES=1048576
MS_CONSENT_MAX_BYTES=1048576

# jq builds every JSON line. Checked before anything else so the answer is the same everywhere.
if ! command -v jq >/dev/null 2>&1; then
  echo "metaswarm-host.sh: jq not found (install jq; every subcommand needs it)" >&2
  exit 2
fi

# resolve_link <path>: follow a symlink chain to the real file (portable: no readlink -f).
resolve_link() {
  local p="$1" t n=0
  while [ -L "$p" ] && [ "$n" -lt 40 ]; do
    t="$(readlink "$p")"
    case "$t" in /*) p="$t" ;; *) p="$(dirname "$p")/$t" ;; esac
    n=$((n + 1))
  done
  printf '%s\n' "$p"
}
# The resolver's own physical path: messages that name this command print it in full.
MS_SELF_LINK="$(resolve_link "${BASH_SOURCE[0]}")"
MS_SELF="$(cd -P "$(dirname "$MS_SELF_LINK")" 2>/dev/null && pwd -P)/$(basename "$MS_SELF_LINK")"
# The same path quoted for a shell, for messages that print a command to run.
printf -v MS_SELF_Q '%q' "$MS_SELF"

usage() {
  cat >&2 <<EOF
usage: $MS_SELF [--host H]
       $MS_SELF [--host H] family <tool>
       $MS_SELF [--host H] agy-range | claude-range
       $MS_SELF [--host H] config <key> [--config <path>]
       $MS_SELF [--host H] consent <antigravity|claude> --check | --statement [--json] |
                                    --accept --risk-version <N> | --revoke
       $MS_SELF [--host H] consent --list
       $MS_SELF [--host H] consent <antigravity|claude>     (in a terminal: asks for the tool name)
       $MS_SELF [--host H] reviewers [--config <path>]
  H and <tool>: claude | codex | antigravity | gemini; H can also be pi
  <key>: adapters.<tool>.enabled | adapters.<tool>.timeout_seconds | adapters.<tool>.allowed_commands |
         adapters.codex.sandbox_mode | adapters.codex.writable_dirs | adapters.codex.sandbox (Codex only) |
         escalation_order | snapshot.watch_ignored | snapshot.exempt
EOF
}
# die_usage <message>: never echoes caller-supplied text.
die_usage() { echo "metaswarm-host.sh: $1" >&2; usage; exit 2; }
die() { echo "metaswarm-host.sh: $1" >&2; exit 2; }

is_host() {
  case "$1" in claude | codex | antigravity | gemini | pi) return 0 ;; esac
  return 1
}

# pi_family: pi runs any model, so the family comes from the model pi reports to its shell. "other" is a
# model none of the adapters runs (DeepSeek, GLM, ...): every adapter then counts as cross-model.
pi_family() {
  case "$(printf '%s/%s' "${PI_PROVIDER:-}" "${PI_MODEL:-}" | tr '[:upper:]' '[:lower:]')" in
    anthropic/* | *claude*) echo anthropic ;;
    openai/* | openai-codex/* | *gpt-*) echo openai ;;
    google*/* | *gemini*) echo google ;;
    *) echo other ;;
  esac
}

# family_of <tool-or-host>: prints the model family; returns 1 for an unknown name.
family_of() {
  case "$1" in
    claude) echo anthropic ;;
    codex) echo openai ;;
    antigravity | gemini) echo google ;;
    pi) pi_family ;;
    *) return 1 ;;
  esac
}

# --- resolve ---

# first_set <names...>: true when any named environment variable is set and not empty.
first_set() {
  local n
  for n in "$@"; do
    if [ -n "${!n:-}" ]; then return 0; fi
  done
  return 1
}

# emit_host <host> <family> <source> [warning...]
emit_host() {
  local host="$1" family="$2" source="$3"
  shift 3
  jq -cn --arg host "$host" --arg family "$family" --arg source "$source" \
    '{host: $host, family: $family, source: $source, warnings: $ARGS.positional}' --args "$@"
}

cmd_resolve() {
  local env_host="${METASWARM_HOST:-}" env_valid=0 w1="" w2=""
  if [ -n "$env_host" ]; then
    if is_host "$env_host"; then env_valid=1; else
      # The value is not echoed: it is whatever the environment held.
      w2="METASWARM_HOST is not one of claude|codex|antigravity|gemini|pi; ignored"
    fi
  fi
  # 1. ANTIGRAVITY_AGENT wins: AGENTS.md is shared with Codex and Claude variables leak into nested hosts.
  if [ -n "${ANTIGRAVITY_AGENT:-}" ]; then
    if [ -n "$OPT_HOST" ] && [ "$OPT_HOST" != antigravity ]; then
      w1="ANTIGRAVITY_AGENT overrides --host $OPT_HOST"
    elif [ "$env_valid" = 1 ] && [ "$env_host" != antigravity ]; then
      w1="ANTIGRAVITY_AGENT overrides METASWARM_HOST=$env_host"
    fi
    emit_with_warnings antigravity env:ANTIGRAVITY_AGENT "$w1" "$w2"
    return 0
  fi
  # 2. --host, then METASWARM_HOST.
  if [ -n "$OPT_HOST" ]; then emit_with_warnings "$OPT_HOST" flag "" ""; return 0; fi
  if [ "$env_valid" = 1 ]; then emit_with_warnings "$env_host" env:METASWARM_HOST "" ""; return 0; fi
  # 3. Other environment signals.
  # pi first: it marks its own process, and it inherits the variables of a host that started it.
  if [ "${PI_CODING_AGENT:-}" = true ]; then emit_with_warnings pi env:PI_CODING_AGENT "" "$w2"; return 0; fi
  # shellcheck disable=SC2086  # word-split the signal lists on purpose
  if [ -n "$CODEX_SIGNALS" ] && first_set $CODEX_SIGNALS; then emit_with_warnings codex env:CODEX "" "$w2"; return 0; fi
  # shellcheck disable=SC2086
  if [ -n "$GEMINI_SIGNALS" ] && first_set $GEMINI_SIGNALS; then emit_with_warnings gemini env:GEMINI "" "$w2"; return 0; fi
  if [ "${CLAUDECODE:-}" = 1 ]; then emit_with_warnings claude env:CLAUDECODE "" "$w2"; return 0; fi
  # 4. Unknown: routing degrades to the anthropic family with a warning.
  emit_with_warnings unknown none "$w2" "$UNKNOWN_HOST_WARNING"
}

# emit_with_warnings <host> <source> <warning-or-empty> <warning-or-empty>
emit_with_warnings() {
  local host="$1" source="$2" family a b
  a="$3"; b="$4"
  family="$(family_of "$host")" || family=anthropic
  if [ -n "$a" ] && [ -n "$b" ]; then emit_host "$host" "$family" "$source" "$a" "$b"
  elif [ -n "$a" ]; then emit_host "$host" "$family" "$source" "$a"
  elif [ -n "$b" ]; then emit_host "$host" "$family" "$source" "$b"
  else emit_host "$host" "$family" "$source"; fi
}

# --- family ---

cmd_family() {
  local family
  [ "$#" = 1 ] || die_usage "family takes exactly one tool"
  family="$(family_of "$1")" || die_usage "unknown tool for family"
  jq -cn --arg tool "$1" --arg family "$family" '{tool: $tool, family: $family}'
}

# --- version ranges ---

# parse_version <text>: sets V_MAJ V_MIN V_PAT from the first X.Y.Z in <text>; returns 1 when
# there is none or a part is longer than 9 digits (so shell arithmetic cannot overflow).
parse_version() {
  local re='([0-9]+)\.([0-9]+)\.([0-9]+)'
  [[ "$1" =~ $re ]] || return 1
  V_MAJ="${BASH_REMATCH[1]}"; V_MIN="${BASH_REMATCH[2]}"; V_PAT="${BASH_REMATCH[3]}"
  if [ "${#V_MAJ}" -gt 9 ] || [ "${#V_MIN}" -gt 9 ] || [ "${#V_PAT}" -gt 9 ]; then return 1; fi
  V_MAJ=$((10#$V_MAJ)); V_MIN=$((10#$V_MIN)); V_PAT=$((10#$V_PAT))
  return 0
}

# installed_version <binary>: prints the first line of `<binary> --version` (stdout only, stdin
# closed, at most 256 bytes), or nothing when the binary is absent, fails, or does not answer
# within MS_HOST_VERSION_TIMEOUT seconds (default 10).
installed_version() {
  local bin="$1" limit="${MS_HOST_VERSION_TIMEOUT:-10}" tmp pid dog rc=0 line=""
  command -v "$bin" >/dev/null 2>&1 || return 0
  case "$limit" in '' | *[!0-9]*) limit=10 ;; esac
  tmp="$(mktemp "${TMPDIR:-/tmp}/ms-host-ver.XXXXXX")" || return 0
  "$bin" --version </dev/null >"$tmp" 2>/dev/null &
  pid=$!
  # The watchdog must not hold the caller's stdout or stderr open after this script exits.
  ( sleep "$limit"; kill "$pid" 2>/dev/null ) </dev/null >/dev/null 2>&1 &
  dog=$!
  wait "$pid" 2>/dev/null || rc=$?
  kill "$dog" 2>/dev/null
  wait "$dog" 2>/dev/null
  if [ "$rc" = 0 ]; then IFS= read -r line < "$tmp" || true; fi
  rm -f "$tmp"
  printf '%s\n' "${line:0:256}"
}

# range_probe <binary> <min X.Y.Z> <max minor X.Y>: sets R_MIN, R_MAX_MINOR, R_INSTALLED (X.Y.Z or
# empty) and R_STATE: in | below (under the minimum) | above (past the tested minor; patch
# releases stay in range) | unknown (not installed, or the version cannot be read).
range_probe() {
  local bin="$1" raw
  local min_maj min_min min_pat max_maj max_min
  R_MIN="$2"; R_MAX_MINOR="$3"; R_INSTALLED=""; R_STATE=unknown
  parse_version "$R_MIN"; min_maj=$V_MAJ; min_min=$V_MIN; min_pat=$V_PAT
  parse_version "$R_MAX_MINOR.0"; max_maj=$V_MAJ; max_min=$V_MIN
  raw="$(installed_version "$bin")"
  parse_version "$raw" || return 0
  R_INSTALLED="$V_MAJ.$V_MIN.$V_PAT"
  if [ "$V_MAJ" -gt "$min_maj" ] ||
    { [ "$V_MAJ" -eq "$min_maj" ] && [ "$V_MIN" -gt "$min_min" ]; } ||
    { [ "$V_MAJ" -eq "$min_maj" ] && [ "$V_MIN" -eq "$min_min" ] && [ "$V_PAT" -ge "$min_pat" ]; }; then
    if [ "$V_MAJ" -lt "$max_maj" ] || { [ "$V_MAJ" -eq "$max_maj" ] && [ "$V_MIN" -le "$max_min" ]; }; then
      R_STATE=in
    else
      R_STATE=above
    fi
  else
    R_STATE=below
  fi
}

# cmd_range <binary> <min X.Y.Z> <max minor X.Y>
cmd_range() {
  local in_range=false
  range_probe "$1" "$2" "$3"
  if [ "$R_STATE" = in ]; then in_range=true; fi
  jq -cn --arg min "$R_MIN" --arg max_minor "$R_MAX_MINOR" --arg installed "$R_INSTALLED" --argjson in_range "$in_range" \
    '{min: $min, max_minor: $max_minor, installed: (if $installed == "" then null else $installed end), in_range: $in_range}'
  [ "$in_range" = true ]
}

# --- config ---

# require_git_231: exit 2 unless git is 2.31 or newer (--path-format=absolute).
require_git_231() {
  local out re='^git version ([0-9]+)\.([0-9]+)' maj min
  out="$(git --version 2>/dev/null)" || out=""
  if [[ "$out" =~ $re ]] && [ "${#BASH_REMATCH[1]}" -le 9 ] && [ "${#BASH_REMATCH[2]}" -le 9 ]; then
    maj=$((10#${BASH_REMATCH[1]})); min=$((10#${BASH_REMATCH[2]}))
    if [ "$maj" -gt 2 ] || { [ "$maj" -eq 2 ] && [ "$min" -ge 31 ]; }; then return 0; fi
  fi
  die "git 2.31 or newer is required"
}

# default_config_path: the MAIN checkout's .metaswarm/external-tools.yaml, so the resolver, the
# adapters and the snapshot agree from every linked worktree. Outside a git repository (or
# without git) it is the current directory's, as the other metaswarm tools do.
default_config_path() {
  local common gitdir root top
  if ! command -v git >/dev/null 2>&1; then printf '%s\n' "$PWD/.metaswarm/external-tools.yaml"; return 0; fi
  require_git_231
  common="$(git rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" || common=""
  if [ -z "$common" ]; then printf '%s\n' "$PWD/.metaswarm/external-tools.yaml"; return 0; fi
  gitdir="$(git rev-parse --path-format=absolute --git-dir 2>/dev/null)" || gitdir=""
  if [ "$gitdir" != "$common" ] && [ "$(basename "$common")" = .git ]; then
    # A linked worktree of a normal repository: the main checkout holds the committed config.
    root="$(dirname "$common")"
    # Git records no way back from a separate git dir that is itself named .git, so <dir>/.git
    # looks like a main checkout <dir>. When that has no config but this worktree has one, the
    # main checkout cannot be trusted: fail closed rather than read "nothing configured".
    if [ ! -e "$root/.metaswarm/external-tools.yaml" ] && [ ! -L "$root/.metaswarm/external-tools.yaml" ]; then
      top="$(git rev-parse --show-toplevel 2>/dev/null)" || top=""
      if [ -n "$top" ] && { [ -e "$top/.metaswarm/external-tools.yaml" ] || [ -L "$top/.metaswarm/external-tools.yaml" ]; }; then
        die "cannot locate the main checkout; pass --config <path>"
      fi
    fi
  else
    # The main checkout, a submodule, or a linked worktree of a bare repository or of one with a
    # separate git dir (no main checkout to find): this checkout's top level.
    root="$(git rev-parse --show-toplevel 2>/dev/null)" || root=""
  fi
  [ -n "$root" ] || die "cannot locate the main checkout of this repository; pass --config <path>"
  printf '%s\n' "$root/.metaswarm/external-tools.yaml"
}

# config_records <file>: the strict line-oriented pass. Prints "path<TAB>kind<TAB>value" records
# (path parts joined by "/"); kinds: o = key with no value on its line, s = quoted string,
# p = plain string, b = boolean, i = integer, n = null, l = list item (always a string),
# e = empty flow list. On a reject it prints "!ERR<TAB><line><TAB><reason>" and exits 2.
# The whole file must be in the subset: one reject anywhere refuses every read.
config_records() {
  LC_ALL=C awk -v SQ="'" '
    function fail(msg) { printf "!ERR\t%d\t%s\n", NR, msg; exit 2 }
    function ltrim(s) { sub(/^ +/, "", s); return s }
    function rtrim(s) { sub(/ +$/, "", s); return s }
    # rest_ok: after a closing quote or bracket only spaces or a " #comment" may follow.
    function rest_ok(s) { return (s ~ /^ *$/ || s ~ /^ +#/) }
    # parse_quoted: s starts with a quote at position i. Sets QV; returns the index after the closing quote.
    function parse_quoted(s, i,    q, n, c, c2, out) {
      q = substr(s, i, 1); n = length(s); out = ""
      for (i = i + 1; i <= n; i++) {
        c = substr(s, i, 1)
        if (q == "\"") {
          if (c == "\\") {
            c2 = substr(s, i + 1, 1)
            if (c2 != "\"" && c2 != "\\") fail("unsupported escape in a double-quoted string (only \\\" and \\\\)")
            out = out c2; i++
          } else if (c == "\"") { QV = out; return i + 1 }
          else out = out c
        } else {
          if (c == SQ) {
            if (substr(s, i + 1, 1) == SQ) { out = out c; i++ }
            else { QV = out; return i + 1 }
          } else out = out c
        }
      }
      fail("unterminated quote")
    }
    # check_plain: refuse every plain scalar this reader cannot represent faithfully.
    function check_plain(s,    c) {
      c = substr(s, 1, 1)
      if (c == "&" || c == "*") fail("anchors and aliases are not supported")
      if (c == "|" || c == ">") fail("multi-line (block) scalars are not supported")
      if (index("!{}[]%@`,\"", c) > 0 || c == SQ) fail("unsupported value")
      if (s == "-" || substr(s, 1, 2) == "- ") fail("unsupported value")
      if (index(s, ": ") > 0 || substr(s, length(s), 1) == ":") fail("unsupported value (quote a string that holds a colon)")
    }
    # parse_flow: s starts with "[". Fills FL[1..FN].
    function parse_flow(s,    i, n, c, need, item, j) {
      FN = 0; n = length(s); i = 2; need = 0
      while (1) {
        while (i <= n && substr(s, i, 1) == " ") i++
        if (i > n) fail("unterminated flow list (a list must fit on one line)")
        c = substr(s, i, 1)
        if (c == "]") {
          if (need) fail("empty item in a flow list")
          if (!rest_ok(substr(s, i + 1))) fail("unexpected text after a flow list")
          return
        }
        if (c == "\"" || c == SQ) { i = parse_quoted(s, i); item = QV }
        else {
          j = i
          while (j <= n && substr(s, j, 1) != "," && substr(s, j, 1) != "]") j++
          item = rtrim(substr(s, i, j - i))
          if (item == "") fail("empty item in a flow list")
          check_plain(item)
          if (index(item, " #") > 0 || index(item, "{") > 0 || index(item, "}") > 0 || index(item, "[") > 0) fail("unsupported value")
          i = j
        }
        FL[++FN] = item
        while (i <= n && substr(s, i, 1) == " ") i++
        if (i > n) fail("unterminated flow list (a list must fit on one line)")
        c = substr(s, i, 1)
        if (c == ",") { need = 1; i++ }
        else if (c == "]") need = 0
        else fail("unexpected text in a flow list")
      }
    }
    # scan_value: s is the text after "key:" or "- " (left-trimmed). Sets K (o s p b i n f) and V.
    function scan_value(s,    c, e, p) {
      V = ""
      if (s == "" || substr(s, 1, 1) == "#") { K = "o"; return }
      c = substr(s, 1, 1)
      if (c == "\"" || c == SQ) {
        e = parse_quoted(s, 1)
        if (!rest_ok(substr(s, e))) fail("unexpected text after a closing quote")
        K = "s"; V = QV; return
      }
      if (c == "[") { parse_flow(s); K = "f"; return }
      p = index(s, " #")
      if (p > 0) s = substr(s, 1, p - 1)
      s = rtrim(s)
      check_plain(s)
      V = s; K = "p"
      if (s == "true" || s == "True" || s == "TRUE") { K = "b"; V = "true" }
      else if (s == "false" || s == "False" || s == "FALSE") { K = "b"; V = "false" }
      else if (s == "null" || s == "Null" || s == "NULL" || s == "~") { K = "n"; V = "" }
      else if (s ~ /^(0|-?[1-9][0-9]*)$/ && length(s) <= 9) K = "i"
    }
    BEGIN { d = 0; pending = 0; inlist = 0; started = 0 }
    {
      line = $0
      if (NR == 1) sub(/^\357\273\277/, "", line)
      sub(/\r$/, "", line)
      if (index(line, "\r") > 0) fail("carriage return inside a line")
      if (line ~ /^ *$/ || line ~ /^ *#/) next
      if (line == "---" && !started) { started = 1; next }
      started = 1
      match(line, /^ */); n = RLENGTH
      rest = substr(line, n + 1)
      if (rest == "-" || substr(rest, 1, 2) == "- ") {
        if (rest == "-") fail("empty list item")
        if (inlist > 0 && inlist == d && n == listind) { }
        else if (pending > 0 && pending == d && kind[d] == "o" && n >= ind[d]) { inlist = d; listind = n; kind[d] = "l" }
        else fail("unexpected list item")
        pending = 0
        scan_value(ltrim(substr(rest, 3)))
        if (K == "o") fail("empty list item")
        if (K == "f") fail("nested lists are not supported")
        if (K == "s") v = V; else { v = ltrim(substr(rest, 3)); p = index(v, " #"); if (p > 0) v = substr(v, 1, p - 1); v = rtrim(v) }
        printf "%s\tl\t%s\n", key[d], v
        next
      }
      if (!match(rest, /^[A-Za-z0-9_][A-Za-z0-9_.-]*:/)) fail("unsupported line (expected key: value, - item, or a comment)")
      k = substr(rest, 1, RLENGTH - 1)
      after = substr(rest, RLENGTH + 1)
      if (after != "" && substr(after, 1, 1) != " ") fail("unsupported line (a space must follow the colon)")
      inlist = 0; pending = 0
      while (d > 0 && ind[d] >= n) d--
      if (d > 0) {
        if (kind[d] == "v" || kind[d] == "l") fail("a key that has a value cannot hold nested keys")
        kind[d] = "m"
      }
      if (!(d in cind)) cind[d] = n
      else if (cind[d] != n) fail("inconsistent indentation")
      path = (d > 0 ? key[d] "/" : "") k
      if (path in seen) fail("key repeated in the same map")
      seen[path] = 1
      d++; ind[d] = n; key[d] = path; delete cind[d]
      scan_value(ltrim(after))
      if (K == "o") { kind[d] = "o"; pending = d; printf "%s\to\t\n", path }
      else if (K == "f") {
        kind[d] = "v"
        if (FN == 0) printf "%s\te\t\n", path
        for (x = 1; x <= FN; x++) printf "%s\tl\t%s\n", path, FL[x]
      } else { kind[d] = "v"; printf "%s\t%s\t%s\n", path, K, V }
    }
  ' "$1"
}

# config_key <key>: sets CK_TYPE and CK_PATH for a readable key; exits 2 for any other.
# The allowlist restricts the REQUESTED key only; every other key in the file is ignored.
config_key() {
  case "$1" in
    adapters.codex.enabled | adapters.gemini.enabled | adapters.antigravity.enabled | adapters.claude.enabled) CK_TYPE=bool ;;
    adapters.codex.timeout_seconds | adapters.gemini.timeout_seconds | adapters.antigravity.timeout_seconds | adapters.claude.timeout_seconds) CK_TYPE=int ;;
    adapters.codex.allowed_commands | adapters.gemini.allowed_commands | adapters.antigravity.allowed_commands | adapters.claude.allowed_commands) CK_TYPE=list ;;
    adapters.codex.sandbox_mode | adapters.codex.sandbox) CK_TYPE=str ;;
    adapters.codex.writable_dirs) CK_TYPE=list ;;
    escalation_order | snapshot.watch_ignored | snapshot.exempt) CK_TYPE=list ;;
    *) die_usage "config: the requested key is not readable through this command" ;;
  esac
  case "$1" in
    escalation_order) CK_PATH="routing/escalation_order" ;;
    *) CK_PATH="$(printf '%s' "$1" | tr . /)" ;;
  esac
}

# config_load <file>: prints the file's records (nothing for an absent file); exits 2 when the
# file is unreadable, too large, holds a control character or is outside the subset.
config_load() {
  local file="$1" recs="" rc=0 err
  if [ -e "$file" ] || [ -L "$file" ]; then
    if [ ! -f "$file" ] || [ ! -r "$file" ]; then die "config: cannot read the external-tools.yaml file (not a readable regular file)"; fi
    if [ "$(wc -c < "$file" | tr -d ' ')" -gt "$MS_CONFIG_MAX_BYTES" ]; then die "config: external-tools.yaml is larger than $MS_CONFIG_MAX_BYTES bytes"; fi
    # Control characters (tabs, NUL, ...) refuse the whole file; only line feeds and CRs get to awk.
    if [ "$(LC_ALL=C tr -d '\040-\176\200-\377\n\r' < "$file" | wc -c | tr -d ' ')" != 0 ]; then
      if LC_ALL=C grep -q "$(printf '\t')" "$file"; then die "config: external-tools.yaml holds a tab character; indent with spaces"; fi
      die "config: external-tools.yaml holds a control character"
    fi
    recs="$(config_records "$file")" || rc=$?
    if [ "$rc" != 0 ]; then
      # The reason is one of this script's own fixed strings; file content is never echoed.
      err="$(printf '%s\n' "$recs" | awk -F '\t' '$1 == "!ERR" { printf "%s: %s", $2, $3; exit }')"
      die "config: external-tools.yaml:${err:-0: unreadable}"
    fi
  fi
  printf '%s\n' "$recs"
}

# The one definition of "read a key from the records": cfg_read($recs; $want; $kind) gives
# {value: ...} (null when the key is absent) or the string "!ERR <fixed reason>" when the key is
# present but blank or of the wrong type. $recs is [inputs | split("\t")]. (A jq "$name"
# parameter also defines a function "name", so the parameters avoid the builtins path and type.)
CONFIG_JQ_DEF='def cfg_read($recs; $want; $kind):
    try (
      [$recs[] | select(.[0] == $want)] as $r
      | (if ($r | length) == 0 then {present: false, value: null}
         elif any($r[]; .[1] == "l") then {present: true, value: [$r[] | select(.[1] == "l") | .[2]]}
         elif $r[0][1] == "e" then {present: true, value: []}
         elif $r[0][1] == "b" then {present: true, value: ($r[0][2] == "true")}
         elif $r[0][1] == "i" then {present: true, value: ($r[0][2] | tonumber)}
         elif $r[0][1] == "s" or $r[0][1] == "p" then {present: true, value: $r[0][2]}
         else error("is present but has no value") end) as $v
      | if $v.present | not then .
        elif $kind == "bool" then (if ($v.value | type) == "boolean" then . else error("must be true or false") end)
        elif $kind == "str" then (if ($v.value | type) == "string" then . else error("must be a single value") end)
        elif $kind == "int" then (if ($v.value | type) == "number" and $v.value >= 1 then . else error("must be a whole number of 1 or more") end)
        else (if ($v.value | type) != "array" then error("must be a list")
              elif any($v.value[]; (explode | all(.[]; . == 32))) then error("must not hold an empty entry")
              else . end)
        end
      | {value: $v.value}
    ) catch ("!ERR " + (. | tostring));'

# config_value <key> <type> <path>: reads records on stdin and prints {"key","value"}; exits 2
# when the key is present but blank or of the wrong type.
config_value() {
  local key="$1" type="$2" path="$3" rc=0 out
  # A refusal comes back as the JSON string "!ERR <reason>" (one of the fixed strings above).
  out="$(jq -Rnc --arg key "$key" --arg path "$path" --arg type "$type" "$CONFIG_JQ_DEF"'
    [inputs | split("\t")] as $recs
    | cfg_read($recs; $path; $type)
    | if type == "object" then {key: $key, value: .value} else . end' 2>/dev/null)" || rc=$?
  case "$out" in
    '{"key":'*) [ "$rc" = 0 ] || die "config: the requested key could not be read" ;;
    '"!ERR is present'*) die "config: the requested key is present but has no value (remove the key or give it a value)" ;;
    '"!ERR must be true'*) die "config: the requested key must be true or false" ;;
    '"!ERR must be a whole'*) die "config: the requested key must be a whole number of 1 or more" ;;
    '"!ERR must be a single'*) die "config: the requested key must be a single value" ;;
    '"!ERR must be a list'*) die "config: the requested key must be a list" ;;
    '"!ERR must not hold'*) die "config: the requested key must not hold an empty entry" ;;
    *) die "config: the requested key could not be read" ;;
  esac
  printf '%s\n' "$out"
}

# cmd_config <key> [--config <path>] (--config already parsed into OPT_CONFIG / OPT_CONFIG_SET)
cmd_config() {
  local file recs
  [ "$#" = 1 ] || die_usage "config takes exactly one key"
  config_key "$1"
  if [ "$OPT_CONFIG_SET" = 1 ]; then
    [ -n "$OPT_CONFIG" ] || die_usage "--config needs a path"
    file="$OPT_CONFIG"
  else
    file="$(default_config_path)" || exit 2
  fi
  recs="$(config_load "$file")" || exit 2
  printf '%s\n' "$recs" | config_value "$1" "$CK_TYPE" "$CK_PATH"
}

# --- consent ---
#
# Per-user acknowledgement of the risk statement (C12, C14, C16), kept OUTSIDE the repository in
# ${XDG_CONFIG_HOME:-$HOME/.config}/metaswarm/consent.json (directory 700, file 600) and keyed by
# the repository's common git directory, so every linked worktree finds it and it can never be
# committed. Read and written with jq only. Anything that is not a valid entry for this
# repository, this tool and the current RISK_VERSION is "not granted".

is_consent_tool() {
  case "$1" in antigravity | claude) return 0 ;; esac
  return 1
}

# adapter_cli <adapter>: the CLI binary an adapter runs.
adapter_cli() {
  case "$1" in antigravity) echo agy ;; *) echo "$1" ;; esac
}

# The store is valid only as ONE JSON object of {repo: {tool: {date: string, risk_version: number}}}.
# Every consent read goes through this definition; a store that fails it is never used or rewritten.
CONSENT_JQ_DEF='def store:
  if length == 1 and (.[0] | type == "object" and all(.[]; type == "object" and all(.[];
       type == "object" and (.risk_version | type) == "number" and (.date | type) == "string")))
  then .[0] else error("malformed consent store") end;'

# consent_store_path: sets CONSENT_DIR and CONSENT_FILE. A relative XDG_CONFIG_HOME is ignored
# (XDG base directory rule), so the store can never land inside the working directory.
consent_store_path() {
  local base="${XDG_CONFIG_HOME:-}"
  case "$base" in /*) ;; *) base="" ;; esac
  if [ -z "$base" ]; then
    case "${HOME:-}" in
      /*) base="$HOME/.config" ;;
      *) die "consent: neither XDG_CONFIG_HOME nor HOME names a directory for the consent store" ;;
    esac
  fi
  CONSENT_DIR="$base/metaswarm"
  CONSENT_FILE="$CONSENT_DIR/consent.json"
}

# consent_repo_key: sets CONSENT_REPO to the physical path of the repository's common git
# directory (the same from the main checkout, a subdirectory, a linked worktree or a symlink).
consent_repo_key() {
  local out dir
  command -v git >/dev/null 2>&1 || die "consent: git is required (consent is recorded per repository)"
  require_git_231
  # The trailing "x" keeps a path's own trailing newline from being stripped.
  out="$(git rev-parse --path-format=absolute --git-common-dir 2>/dev/null && printf x)" ||
    die "consent: not inside a git repository (consent is recorded per repository)"
  out="${out%x}"
  out="${out%$'\n'}"
  dir="$(cd -P -- "$out" 2>/dev/null && pwd -P && printf x)" ||
    die "consent: cannot resolve the repository's git directory"
  dir="${dir%x}"
  dir="${dir%$'\n'}"
  case "$dir" in /*) ;; *) die "consent: cannot resolve the repository's git directory" ;; esac
  CONSENT_REPO="$dir"
}

# consent_jq <filter> [jq options...]: runs "<filter>" on the validated store (an absent store is
# {}) and prints the result. Exits 2 when the store is unreadable, too large or malformed.
consent_jq() {
  local filter="$1"
  shift
  consent_store_path
  if [ ! -e "$CONSENT_FILE" ] && [ ! -L "$CONSENT_FILE" ]; then
    printf '{}\n' | jq -cs "$CONSENT_JQ_DEF $filter" "$@" 2>/dev/null || die "consent: internal error reading an empty store"
    return 0
  fi
  if [ ! -f "$CONSENT_FILE" ] || [ ! -r "$CONSENT_FILE" ]; then
    die "consent: cannot read the consent store (not a readable regular file): $CONSENT_FILE"
  fi
  if [ "$(wc -c < "$CONSENT_FILE" | tr -d ' ')" -gt "$MS_CONSENT_MAX_BYTES" ]; then
    die "consent: the consent store is larger than $MS_CONSENT_MAX_BYTES bytes: $CONSENT_FILE"
  fi
  jq -cs "$CONSENT_JQ_DEF $filter" "$@" < "$CONSENT_FILE" 2>/dev/null ||
    die "consent: the consent store is malformed, so nothing is granted and it is not rewritten; fix or remove it: $CONSENT_FILE"
}

# consent_lock / consent_unlock: one writer at a time for the shared store. The lock is the
# empty regular file $CONSENT_DIR/.lock, created with noclobber (a shell-builtin O_CREAT|O_EXCL; macOS
# has no flock). An external mkdir is not atomic everywhere: uutils coreutils (Ubuntu 25.10+/26.04)
# exits 0 even when it loses the race, so no external tool's exit status is used. A writer retries
# for about 5 s, then fails with exit 2 and writes nothing. A stale lock (a writer killed with
# SIGKILL) is never removed automatically, because a slow live writer cannot be told apart from a
# dead one; the error names the lock to remove. The EXIT trap removes only a lock we took.
consent_lock() {
  local tries=0
  CONSENT_LOCK="$CONSENT_DIR/.lock"
  until (set -o noclobber; : > "$CONSENT_LOCK") 2>/dev/null; do
    tries=$((tries + 1))
    [ "$tries" -lt 50 ] || die "consent: the consent store is locked by another metaswarm process; if none is running, remove the stale lock: $CONSENT_LOCK"
    sleep 0.1
  done
  trap consent_lock_remove EXIT
  trap 'exit 2' HUP INT TERM
}
# The lock is an empty file (or, from an older release, an empty directory); rm -rf removes either.
consent_lock_remove() { rm -rf -- "${CONSENT_LOCK:?}" 2>/dev/null; }
consent_unlock() {
  consent_lock_remove
  trap - EXIT HUP INT TERM
}

# consent_write <filter> [jq options...]: replaces the store with "<filter>" applied to the
# validated store. The lock is held from before the read until after the move, so concurrent
# sessions never lose each other's changes. The new content is computed first; then a mode 600
# temp file in the same mode 700 directory is moved over the store, so a failure never leaves a
# half-written file.
consent_write() {
  consent_store_path
  mkdir -p "$CONSENT_DIR" 2>/dev/null || die "consent: cannot create the consent directory: $CONSENT_DIR"
  chmod 700 "$CONSENT_DIR" 2>/dev/null || die "consent: cannot set mode 700 on the consent directory: $CONSENT_DIR"
  consent_lock
  consent_write_locked "$@"
  consent_unlock
}
# consent_write_locked <filter> [jq options...]: the body of consent_write; the caller holds the lock.
consent_write_locked() {
  local new tmp
  new="$(consent_jq "$@")" || exit 2
  [ -n "$new" ] || die "consent: internal error building the consent store"
  tmp="$(umask 077 && mktemp "$CONSENT_DIR/.consent.json.XXXXXX" 2>/dev/null)" ||
    die "consent: cannot write in the consent directory: $CONSENT_DIR"
  if ! printf '%s\n' "$new" > "$tmp" || ! chmod 600 "$tmp" || ! mv -f "$tmp" "$CONSENT_FILE" 2>/dev/null; then
    rm -f "$tmp"
    die "consent: cannot write the consent store: $CONSENT_FILE"
  fi
}

# consent_emit <tool> <granted true|false> <reason>
consent_emit() {
  jq -cn --arg tool "$1" --argjson granted "$2" --arg reason "$3" '{tool: $tool, granted: $granted, reason: $reason}'
}

# consent_check <tool>: the ONE decision point for "is implement acknowledged here". Prints
# {"tool","granted","reason"}; returns 0 (granted) or 1 (not granted); exits 2 when it cannot
# check (no git, not a repository, no work tree, unreadable or malformed store).
consent_check() {
  local tool="$1" state tracked
  consent_repo_key
  state="$(consent_jq 'store | .[$repo][$tool] as $e
      | if $e == null then "no_entry" elif $e.risk_version == ($rv | tonumber) then "granted" else "risk_version" end' \
    -r --arg repo "$CONSENT_REPO" --arg tool "$tool" --arg rv "$RISK_VERSION")" || exit 2
  # A consent-like file tracked by git means someone tried to share consent: nobody is granted.
  [ "$(git rev-parse --is-inside-work-tree 2>/dev/null)" = true ] ||
    die "consent: cannot list this repository's tracked files (a work tree is needed)"
  tracked="$(git ls-files -- ':(top).metaswarm/consent.json' ':(top).metaswarm/consent.yaml' \
    ':(top).metaswarm/external-tools.local.yaml' 2>/dev/null)" ||
    die "consent: cannot list this repository's tracked files (a work tree is needed)"
  if [ -n "$tracked" ]; then consent_emit "$tool" false tracked_file; return 1; fi
  case "$state" in
    granted) consent_emit "$tool" true granted; return 0 ;;
    no_entry | risk_version) consent_emit "$tool" false "$state"; return 1 ;;
  esac
  die "consent: the consent store could not be read"
}

# consent_grant <tool>: writes this repository's entry for <tool> at the current RISK_VERSION.
consent_grant() {
  consent_write 'store | .[$repo] = ((.[$repo] // {}) + {($tool): {date: (now | strftime("%Y-%m-%dT%H:%M:%SZ")), risk_version: ($rv | tonumber)}})' \
    --arg repo "$CONSENT_REPO" --arg tool "$1" --arg rv "$RISK_VERSION"
}

# consent_statement <tool>: prints the risk statement (design "Accepted risk", C12) for <tool>.
consent_statement() {
  local tool="$1" template extra=""
  template="$(cat <<'STATEMENT'
Risk statement version @RV@: the @TOOL@ coding adapter (the @CLI@ command).

- An implement run of @CLI@ can run any command as you, with your HOME: it can reach your stored git and gh credentials, push, comment on PRs, install packages, and write outside the worktree.
- metaswarm detects changes inside the worktree, commits the agent made itself, and HEAD or branch moves, but it cannot see effects outside the worktree.@EXTRA@
- What limits it: the adapter ships disabled and is enabled per project; it passes only HOME, PATH, USER, LANG and TMPDIR from your environment (no API keys or tokens from the environment); reviews through adapters never get a shell or edit tools; and adapters.@TOOL@.allowed_commands in .metaswarm/external-tools.yaml lets you narrow the shell to a list.
- Host detection steers routing only. It is never a security control.
- This acknowledgement is yours alone, for this repository on this machine; it is never committed or shared. Remove it at any time with: @SELF@ consent @TOOL@ --revoke
STATEMENT
)"
  if [ "$tool" = claude ]; then
    extra=" Your own Claude Code deny rules do not apply to these runs (they start with --setting-sources= empty)."
  fi
  # Literal split/join: no value is ever read as a pattern or evaluated.
  jq -rn --arg t "$template" --arg tool "$tool" --arg cli "$(adapter_cli "$tool")" --arg rv "$RISK_VERSION" \
    --arg extra "$extra" --arg self "$MS_SELF_Q" \
    '$t | split("@EXTRA@") | join($extra) | split("@TOOL@") | join($tool) | split("@CLI@") | join($cli)
        | split("@RV@") | join($rv) | split("@SELF@") | join($self)'
}

# cmd_consent [<tool>]: the mode comes from OPT_MODE (set by main).
cmd_consent() {
  local tool answer
  if [ "$OPT_MODE" = list ]; then
    [ "$#" = 0 ] || die_usage "consent --list takes no tool"
    [ "$OPT_RISK_SET" = 0 ] && [ "$OPT_JSON" = 0 ] || die_usage "consent --list takes no other option"
    consent_repo_key
    consent_jq 'store | {repo: $repo, entries: (.[$repo] // {})}' --arg repo "$CONSENT_REPO" || exit 2
    return 0
  fi
  [ "$#" = 1 ] || die_usage "consent takes exactly one tool"
  is_consent_tool "$1" || die_usage "consent applies to the antigravity and claude adapters only"
  tool="$1"
  if [ "$OPT_JSON" = 1 ] && [ "$OPT_MODE" != statement ]; then die_usage "--json belongs to consent <tool> --statement"; fi
  if [ "$OPT_RISK_SET" = 1 ] && [ "$OPT_MODE" != accept ]; then die_usage "--risk-version belongs to consent <tool> --accept"; fi
  case "$OPT_MODE" in
    check)
      consent_check "$tool" ;;
    statement)
      if [ "$OPT_JSON" = 1 ]; then
        jq -cn --arg tool "$tool" --arg rv "$RISK_VERSION" --arg statement "$(consent_statement "$tool")" \
          '{tool: $tool, risk_version: ($rv | tonumber), statement: $statement}'
      else
        consent_statement "$tool"
      fi ;;
    accept)
      [ "$OPT_RISK_SET" = 1 ] || die_usage "--accept needs --risk-version <N> (N comes from consent <tool> --statement --json)"
      case "$OPT_RISK" in '' | *[!0-9]*) die_usage "--risk-version needs a whole number" ;; esac
      [ "${#OPT_RISK}" -le 9 ] || die_usage "--risk-version needs a whole number"
      consent_repo_key
      consent_jq 'store | true' >/dev/null || exit 2
      if [ "$OPT_RISK" != "$RISK_VERSION" ]; then
        echo "metaswarm-host.sh: risk statement changed: run $MS_SELF_Q consent $tool --statement, show it to the user, and accept only its current version" >&2
        consent_emit "$tool" false risk_version
        return 1
      fi
      consent_grant "$tool"
      consent_emit "$tool" true accepted ;;
    revoke)
      consent_repo_key
      consent_store_path
      # The existence check runs under the lock, so a grant another writer is creating is
      # waited for and then revoked. No consent directory: no writer has started, nothing to do.
      if [ -d "$CONSENT_DIR" ]; then
        consent_lock
        if [ -e "$CONSENT_FILE" ] || [ -L "$CONSENT_FILE" ]; then
          consent_write_locked 'store | if (.[$repo] | type) == "object"
              then (.[$repo] |= del(.[$tool])) | (if .[$repo] == {} then del(.[$repo]) else . end) else . end' \
            --arg repo "$CONSENT_REPO" --arg tool "$tool"
        fi
        consent_unlock
      fi
      consent_emit "$tool" false revoked ;;
    "")
      # By hand, in a terminal: show the statement and ask for the tool name. Never waits without one.
      if [ ! -t 0 ]; then
        die "consent: no terminal and no mode. Get the statement and its version with: $MS_SELF_Q consent $tool --statement --json ; show it to the user as a decision request; only after their explicit yes run: $MS_SELF_Q consent $tool --accept --risk-version <N>"
      fi
      consent_repo_key
      consent_jq 'store | true' >/dev/null || exit 2
      {
        consent_statement "$tool"
        printf '\nTo allow the %s adapter to write code in this repository, type the tool name (%s) and press Enter.\n' "$tool" "$tool"
        printf 'Anything else grants nothing.\n> '
      } >&2
      answer=""
      IFS= read -r answer || true
      if [ "$answer" != "$tool" ]; then
        echo "metaswarm-host.sh: nothing granted" >&2
        consent_emit "$tool" false not_confirmed
        return 1
      fi
      consent_grant "$tool"
      consent_emit "$tool" true accepted ;;
  esac
}

# --- reviewers ---

ADAPTERS="codex gemini antigravity claude"
DEFAULT_ESCALATION_ORDER='["codex","antigravity","host"]'

# rv_exclude <tool> <command> <reason> <message>: records one excluded entry.
rv_exclude() {
  RV_EXCL[${#RV_EXCL[@]}]="$1"
  RV_EXCL[${#RV_EXCL[@]}]="$2"
  RV_EXCL[${#RV_EXCL[@]}]="$3"
  RV_EXCL[${#RV_EXCL[@]}]="$4"
}

# rv_emit <host JSON>: prints the reviewers line from RV_REVIEW, RV_IMPLEMENT, RV_WARN and RV_EXCL.
# Positional arguments: the warnings, then four per excluded entry; nothing is evaluated.
rv_emit() {
  jq -cn --argjson h "$1" --arg review "$RV_REVIEW" --arg implement "$RV_IMPLEMENT" --arg nwarn "${#RV_WARN[@]}" \
    '($nwarn | tonumber) as $n
     | {host: $h.host,
        review: ($review | split(" ") | map(select(. != ""))),
        implement: ($implement | split(" ") | map(select(. != ""))),
        excluded: [$ARGS.positional[$n:] as $x | range(0; $x | length; 4) as $i
                   | {tool: $x[$i], command: $x[$i + 1], reason: $x[$i + 2], message: $x[$i + 3]}],
        warnings: ($h.warnings + $ARGS.positional[:$n])}' \
    --args ${RV_WARN[@]+"${RV_WARN[@]}"} ${RV_EXCL[@]+"${RV_EXCL[@]}"}
}

# cmd_reviewers: the ordered adapters usable for review and for implement on this host, plus one
# excluded entry per command for every ENABLED adapter left out. Cheap checks only (the CLI on
# PATH and its --version); adapter health is never run. Routing is not a security control: each
# adapter repeats its own refusals. Unreadable input never widens the lists.
cmd_reviewers() {
  [ "$#" = 0 ] || die_usage "reviewers takes no argument"
  local hostjson family file a t r cli order dropped missing new placed line
  local en_states order_state ac_states ac_antigravity ac_claude ac recs e1 e2 e3 e4
  local enabled=" " rev_ok=" " imp_ok=" " seen=" " order_ok=1 claude_is_adapter=0
  local rev_reason rev_msg imp_reason imp_msg not_ready cj crc afam
  RV_REVIEW=""; RV_IMPLEMENT=""; RV_EXCL=(); RV_WARN=()
  hostjson="$(cmd_resolve)" || die "reviewers: host resolution failed"
  family="$(printf '%s' "$hostjson" | jq -r '.family')" || die "reviewers: host resolution failed"

  # Inside an adapter run there is nothing to orchestrate: no adapter and no host fallback.
  if [ -n "${METASWARM_ADAPTER_RUN:-}" ]; then rv_emit "$hostjson"; return 0; fi

  if [ "$OPT_CONFIG_SET" = 1 ]; then
    [ -n "$OPT_CONFIG" ] || die_usage "--config needs a path"
    file="$OPT_CONFIG"
  else
    file="$(default_config_path)" || exit 2
  fi
  if [ ! -e "$file" ] && [ ! -L "$file" ]; then
    RV_REVIEW="host"; RV_IMPLEMENT="host"
    rv_emit "$hostjson"
    return 0
  fi

  # Every key reviewers needs, read in one pass through the same cfg_read the config subcommand
  # uses. Five lines: the four enabled flags (true | false | err), the order's state (ok | err),
  # its known tokens, the positions of its unknown tokens (their text is never echoed), and the
  # allowed_commands state of antigravity and claude (ok | err). A file the reader refuses as a
  # whole leaves every line empty, which reads as "err" below.
  en_states=""; order_state=""; order=""; dropped=""; ac_states=""
  recs="$(config_load "$file" 2>/dev/null)" && {
    IFS= read -r en_states
    IFS= read -r order_state
    IFS= read -r order
    IFS= read -r dropped
    IFS= read -r ac_states
  } <<EOF
$(printf '%s\n' "$recs" | jq -Rnr --argjson default "$DEFAULT_ESCALATION_ORDER" "$CONFIG_JQ_DEF"'
    def known: IN("codex", "gemini", "antigravity", "claude", "host");
    def state: if type != "object" then "err" elif .value == true then "true" else "false" end;
    [inputs | split("\t")] as $recs
    | cfg_read($recs; "routing/escalation_order"; "list") as $o
    | ([("codex", "gemini", "antigravity", "claude") | cfg_read($recs; "adapters/\(.)/enabled"; "bool") | state] | join(" ")),
      (if ($o | type) == "object" then
         ($o.value // $default) as $list
         | "ok", ([$list[] | select(known)] | join(" ")),
           ([$list | to_entries[] | select(.value | known | not) | (.key + 1 | tostring)] | join(", "))
       else "err", "", "" end),
      ([("antigravity", "claude") | cfg_read($recs; "adapters/\(.)/allowed_commands"; "list")
        | if type == "object" then "ok" else "err" end] | join(" "))' 2>/dev/null)
EOF
  e1=""; e2=""; e3=""; e4=""
  read -r e1 e2 e3 e4 <<EOF
$en_states
EOF
  for a in $ADAPTERS; do
    case "$e1" in
      true) enabled="$enabled$a " ;;
      false) ;;
      *) RV_WARN[${#RV_WARN[@]}]="adapters.$a.enabled could not be read, so the $a adapter is treated as disabled (to see why, run: $MS_SELF_Q config adapters.$a.enabled)" ;;
    esac
    e1="$e2"; e2="$e3"; e3="$e4"; e4=""
  done
  ac_antigravity="${ac_states%% *}"
  ac_claude="${ac_states##* }"

  if [ "$order_state" = ok ]; then
    if [ -n "$dropped" ]; then
      RV_WARN[${#RV_WARN[@]}]="routing.escalation_order: entry $dropped is not one of codex|gemini|antigravity|claude|host and was dropped"
    fi
  else
    order_ok=0; order=""
    RV_WARN[${#RV_WARN[@]}]="routing.escalation_order could not be read, so no adapter is routed to until it is fixed (to see why, run: $MS_SELF_Q config escalation_order)"
  fi

  # claude in the order means the claude adapter only when it is enabled and the host is of
  # another family (C10); otherwise the token means the host.
  case "$enabled" in *" claude "*) if [ "$family" != anthropic ]; then claude_is_adapter=1; fi ;; esac

  # An enabled adapter the order does not name (an old config) goes just before the first token
  # that means the host, or at the end when there is none.
  if [ "$order_ok" = 1 ]; then
    missing=""
    for a in $ADAPTERS; do
      case "$enabled" in *" $a "*) ;; *) continue ;; esac
      case " $order " in *" $a "*) continue ;; esac
      new=""; placed=0
      for t in $order; do
        if [ "$placed" = 0 ] && { [ "$t" = host ] || { [ "$t" = claude ] && [ "$claude_is_adapter" = 0 ]; }; }; then
          new="$new $a"; placed=1
        fi
        new="$new $t"
      done
      if [ "$placed" = 0 ]; then new="$new $a"; fi
      order="${new# }"
      missing="$missing${missing:+, }$a"
    done
    if [ -n "$missing" ]; then
      line=""
      for t in $order; do line="$line${line:+, }\"$t\""; done
      RV_WARN[${#RV_WARN[@]}]="routing.escalation_order does not name the enabled adapter(s) $missing; routed before the host. To make the order explicit, set this line under routing: in .metaswarm/external-tools.yaml: escalation_order: [$line]"
    fi
  fi

  # One verdict per enabled adapter and command; the first failing check names the reason
  # (the adapters' pre-run refusal order: same_family, config_error, not installed, consent, unpinned).
  for a in $ADAPTERS; do
    case "$enabled" in *" $a "*) ;; *) continue ;; esac
    rev_reason=""; rev_msg=""; imp_reason=""; imp_msg=""; not_ready=""
    afam="$(family_of "$a")"
    cli="$(adapter_cli "$a")"
    if [ "$afam" = "$family" ]; then
      rev_reason=same_family; imp_reason=same_family
      rev_msg="the $a adapter is the same model family ($afam) as the host, so it never reviews or codes for it"
      imp_msg="$rev_msg"
    elif [ "$order_ok" = 0 ]; then
      rev_reason=config_error; imp_reason=config_error
      rev_msg="routing.escalation_order could not be read (to see why, run: $MS_SELF_Q config escalation_order)"
      imp_msg="$rev_msg"
    else
      case "$a" in
        antigravity | claude)
          ac="$ac_claude"
          if [ "$a" = antigravity ]; then ac="$ac_antigravity"; fi
          if [ "$ac" != ok ]; then
            imp_reason=config_error
            imp_msg="adapters.$a.allowed_commands could not be read, so implement is refused (never 'any command'); to see why, run: $MS_SELF_Q config adapters.$a.allowed_commands"
          fi ;;
      esac
      if ! command -v "$cli" >/dev/null 2>&1; then
        not_ready="the $cli command is not on PATH"
      else
        R_STATE=in
        case "$a" in
          antigravity) range_probe agy "$AGY_MIN" "$AGY_MAX_MINOR" ;;
          claude) range_probe claude "$CLAUDE_MIN" "$CLAUDE_MAX_MINOR" ;;
        esac
        case "$R_STATE" in
          in) ;;
          below) not_ready="$cli $R_INSTALLED is below the minimum $R_MIN" ;;
          above)
            # A newer minor is not "not ready". Only agy review needs the tested range (its pinned tool list).
            if [ "$a" = antigravity ]; then
              rev_reason=unpinned_tools
              rev_msg="agy $R_INSTALLED is newer than the tested $R_MAX_MINOR.x, so its review tool list is not pinned"
            fi ;;
          *) not_ready="the $cli version could not be read" ;;
        esac
      fi
      if [ -n "$not_ready" ]; then
        rev_reason=not_ready; rev_msg="$not_ready"
        if [ -z "$imp_reason" ]; then imp_reason=not_ready; imp_msg="$not_ready"; fi
      fi
      if [ -z "$imp_reason" ]; then
        case "$a" in
          antigravity | claude)
            crc=0
            cj="$(consent_check "$a" 2>/dev/null)" || crc=$?
            if [ "$crc" != 0 ]; then
              imp_reason=consent
              if [ "$crc" = 1 ] && [ "$(printf '%s' "$cj" | jq -r '.reason' 2>/dev/null)" = tracked_file ]; then
                imp_msg="a consent file under .metaswarm/ is tracked by git; consent is per user and is never committed. Remove it from the repository (git rm --cached), then: $MS_SELF_Q consent $a --check"
              elif [ "$crc" = 1 ]; then
                imp_msg="$a implement needs your own acknowledgement of the risk statement on this machine. Show the user the statement from: $MS_SELF_Q consent $a --statement --json ; only after their explicit yes run: $MS_SELF_Q consent $a --accept --risk-version <N>"
              else
                imp_msg="consent for $a could not be checked, so implement is refused. To see why, run: $MS_SELF_Q consent $a --check ; the statement is at: $MS_SELF_Q consent $a --statement --json ; only after the user's explicit yes run: $MS_SELF_Q consent $a --accept --risk-version <N>"
              fi
            fi ;;
        esac
      fi
    fi
    if [ -n "$rev_reason" ]; then rv_exclude "$a" review "$rev_reason" "$rev_msg"; else rev_ok="$rev_ok$a "; fi
    if [ -n "$imp_reason" ]; then rv_exclude "$a" implement "$imp_reason" "$imp_msg"; else imp_ok="$imp_ok$a "; fi
  done

  # Resolve the alias, drop duplicates (first wins) and end with the host when the order omits it.
  for t in $order host; do
    r="$t"
    if [ "$t" = claude ] && [ "$claude_is_adapter" = 0 ]; then r=host; fi
    case "$seen" in *" $r "*) continue ;; esac
    seen="$seen$r "
    if [ "$r" = host ]; then
      RV_REVIEW="$RV_REVIEW host"; RV_IMPLEMENT="$RV_IMPLEMENT host"
      continue
    fi
    case "$rev_ok" in *" $r "*) RV_REVIEW="$RV_REVIEW $r" ;; esac
    case "$imp_ok" in *" $r "*) RV_IMPLEMENT="$RV_IMPLEMENT $r" ;; esac
  done
  rv_emit "$hostjson"
}

# --- main ---

main() {
  OPT_HOST=""
  OPT_CONFIG=""
  OPT_CONFIG_SET=0
  OPT_MODE=""
  OPT_RISK=""
  OPT_RISK_SET=0
  OPT_JSON=0
  local sub="" have_sub=0 consent_opts=0
  local args=()
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --host)
        [ "$#" -ge 2 ] || die_usage "--host needs a value"
        is_host "$2" || die_usage "--host must be one of claude|codex|antigravity|gemini|pi"
        OPT_HOST="$2"; shift 2 ;;
      --config)
        [ "$#" -ge 2 ] || die_usage "--config needs a path"
        OPT_CONFIG="$2"; OPT_CONFIG_SET=1; shift 2 ;;
      --check | --accept | --revoke | --statement | --list)
        [ -z "$OPT_MODE" ] || die_usage "consent takes one of --check, --accept, --revoke, --statement, --list"
        OPT_MODE="${1#--}"; consent_opts=1; shift ;;
      --risk-version)
        [ "$#" -ge 2 ] || die_usage "--risk-version needs a value"
        [ "$OPT_RISK_SET" = 0 ] || die_usage "--risk-version given twice"
        OPT_RISK="$2"; OPT_RISK_SET=1; consent_opts=1; shift 2 ;;
      --json) OPT_JSON=1; consent_opts=1; shift ;;
      -h | --help) usage; exit 0 ;;
      -*) die_usage "unknown option" ;;
      *)
        if [ "$have_sub" = 0 ]; then sub="$1"; have_sub=1; else args[${#args[@]}]="$1"; fi
        shift ;;
    esac
  done
  if [ "$OPT_CONFIG_SET" = 1 ] && [ "$sub" != config ] && [ "$sub" != reviewers ]; then
    die_usage "--config belongs to the config and reviewers subcommands"
  fi
  if [ "$consent_opts" = 1 ] && [ "$sub" != consent ]; then
    die_usage "--check, --accept, --risk-version, --revoke, --statement, --json and --list belong to the consent subcommand"
  fi
  if [ "$have_sub" = 0 ]; then cmd_resolve; return; fi
  case "$sub" in
    family) cmd_family ${args[@]+"${args[@]}"} ;;
    agy-range)
      [ "${#args[@]}" = 0 ] || die_usage "agy-range takes no argument"
      cmd_range agy "$AGY_MIN" "$AGY_MAX_MINOR" ;;
    claude-range)
      [ "${#args[@]}" = 0 ] || die_usage "claude-range takes no argument"
      cmd_range claude "$CLAUDE_MIN" "$CLAUDE_MAX_MINOR" ;;
    config) cmd_config ${args[@]+"${args[@]}"} ;;
    consent) cmd_consent ${args[@]+"${args[@]}"} ;;
    reviewers) cmd_reviewers ${args[@]+"${args[@]}"} ;;
    *) die_usage "unknown subcommand" ;;
  esac
}

main "$@"
