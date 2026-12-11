#!/usr/bin/env bash
# metaswarm-host.sh — the single owner of host detection, the model-family map, the tested
# agy / Claude Code version ranges and the only shell reader of .metaswarm/external-tools.yaml.
#
#   metaswarm-host.sh [--host H]                 {"host","family","source","warnings":[...]}
#   metaswarm-host.sh family <tool>              {"tool","family"}
#   metaswarm-host.sh agy-range                  {"min","max_minor","installed","in_range"}
#   metaswarm-host.sh claude-range               same shape
#   metaswarm-host.sh config <key> [--config <path>]   {"key","value"}
#
# --host H (claude|codex|antigravity|gemini) is a global option, accepted before or after the
# subcommand. Every subcommand prints exactly one JSON line on stdout and exits 0 (yes / ok) or
# 1 (no / out of range). A usage or read error exits 2 with a message on stderr and NOTHING on
# stdout, so a caller that does not get the documented JSON must treat the answer as "no".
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
UNKNOWN_HOST_WARNING="metaswarm could not detect its host; set METASWARM_HOST or pass --host (claude|codex|antigravity|gemini)"
# Environment signals (tests/external-tools/fixtures/agy/runtime-findings.json .host_signals).
# No Gemini CLI signal is verified, so none is listed; the Gemini instruction files pass --host.
CODEX_SIGNALS="CODEX_THREAD_ID"
GEMINI_SIGNALS=""
MS_CONFIG_MAX_BYTES=1048576
: "$RISK_VERSION" # used by the consent subcommand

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

usage() {
  cat >&2 <<EOF
usage: $MS_SELF [--host H]
       $MS_SELF [--host H] family <tool>
       $MS_SELF [--host H] agy-range | claude-range
       $MS_SELF [--host H] config <key> [--config <path>]
  H and <tool>: claude | codex | antigravity | gemini
  <key>: adapters.<tool>.enabled | adapters.<tool>.timeout_seconds | adapters.<tool>.allowed_commands |
         escalation_order | snapshot.watch_ignored | snapshot.exempt
EOF
}
# die_usage <message>: never echoes caller-supplied text.
die_usage() { echo "metaswarm-host.sh: $1" >&2; usage; exit 2; }
die() { echo "metaswarm-host.sh: $1" >&2; exit 2; }

is_host() {
  case "$1" in claude | codex | antigravity | gemini) return 0 ;; esac
  return 1
}

# family_of <tool-or-host>: prints the model family; returns 1 for an unknown name.
family_of() {
  case "$1" in
    claude) echo anthropic ;;
    codex) echo openai ;;
    antigravity | gemini) echo google ;;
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
      w2="METASWARM_HOST is not one of claude|codex|antigravity|gemini; ignored"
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

# cmd_range <binary> <min X.Y.Z> <max minor X.Y>
cmd_range() {
  local bin="$1" min="$2" max_minor="$3" raw installed="" in_range=false
  local min_maj min_min min_pat max_maj max_min
  parse_version "$min"; min_maj=$V_MAJ; min_min=$V_MIN; min_pat=$V_PAT
  parse_version "$max_minor.0"; max_maj=$V_MAJ; max_min=$V_MIN
  raw="$(installed_version "$bin")"
  if parse_version "$raw"; then
    installed="$V_MAJ.$V_MIN.$V_PAT"
    # at or above the minimum ...
    if [ "$V_MAJ" -gt "$min_maj" ] ||
      { [ "$V_MAJ" -eq "$min_maj" ] && [ "$V_MIN" -gt "$min_min" ]; } ||
      { [ "$V_MAJ" -eq "$min_maj" ] && [ "$V_MIN" -eq "$min_min" ] && [ "$V_PAT" -ge "$min_pat" ]; }; then
      # ... and not past the tested minor (patch releases stay in range).
      if [ "$V_MAJ" -lt "$max_maj" ] || { [ "$V_MAJ" -eq "$max_maj" ] && [ "$V_MIN" -le "$max_min" ]; }; then
        in_range=true
      fi
    fi
  fi
  jq -cn --arg min "$min" --arg max_minor "$max_minor" --arg installed "$installed" --argjson in_range "$in_range" \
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
  local common gitdir root
  if ! command -v git >/dev/null 2>&1; then printf '%s\n' "$PWD/.metaswarm/external-tools.yaml"; return 0; fi
  require_git_231
  common="$(git rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" || common=""
  if [ -z "$common" ]; then printf '%s\n' "$PWD/.metaswarm/external-tools.yaml"; return 0; fi
  gitdir="$(git rev-parse --path-format=absolute --git-dir 2>/dev/null)" || gitdir=""
  if [ "$gitdir" = "$common" ]; then
    # Not a linked worktree: this checkout is the main one (also right for submodules).
    root="$(git rev-parse --show-toplevel 2>/dev/null)" || root=""
  elif [ "$(basename "$common")" = .git ]; then
    root="$(dirname "$common")"
  else
    root=""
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

# cmd_config <key> [--config <path>] (--config already parsed into OPT_CONFIG / OPT_CONFIG_SET)
cmd_config() {
  local key path type file recs rc=0 out err
  [ "$#" = 1 ] || die_usage "config takes exactly one key"
  key="$1"
  # The allowlist restricts the REQUESTED key only; every other key in the file is ignored.
  case "$key" in
    adapters.codex.enabled | adapters.gemini.enabled | adapters.antigravity.enabled | adapters.claude.enabled) type=bool ;;
    adapters.codex.timeout_seconds | adapters.gemini.timeout_seconds | adapters.antigravity.timeout_seconds | adapters.claude.timeout_seconds) type=int ;;
    adapters.codex.allowed_commands | adapters.gemini.allowed_commands | adapters.antigravity.allowed_commands | adapters.claude.allowed_commands) type=list ;;
    escalation_order | snapshot.watch_ignored | snapshot.exempt) type=list ;;
    *) die_usage "config: the requested key is not readable through this command" ;;
  esac
  case "$key" in
    escalation_order) path="routing/escalation_order" ;;
    *) path="$(printf '%s' "$key" | tr . /)" ;;
  esac
  if [ "$OPT_CONFIG_SET" = 1 ]; then
    [ -n "$OPT_CONFIG" ] || die_usage "--config needs a path"
    file="$OPT_CONFIG"
  else
    file="$(default_config_path)" || exit 2
  fi

  recs=""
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

  # A refusal comes back as the JSON string "!ERR <reason>" (one of the fixed strings below).
  out="$(printf '%s\n' "$recs" | jq -Rnc --arg key "$key" --arg path "$path" --arg type "$type" '
    try (
      [inputs | split("\t") | select(.[0] == $path)] as $r
      | (if ($r | length) == 0 then {present: false, value: null}
         elif any($r[]; .[1] == "l") then {present: true, value: [$r[] | select(.[1] == "l") | .[2]]}
         elif $r[0][1] == "e" then {present: true, value: []}
         elif $r[0][1] == "b" then {present: true, value: ($r[0][2] == "true")}
         elif $r[0][1] == "i" then {present: true, value: ($r[0][2] | tonumber)}
         elif $r[0][1] == "s" or $r[0][1] == "p" then {present: true, value: $r[0][2]}
         else error("is present but has no value") end) as $v
      | if $v.present | not then .
        elif $type == "bool" then (if ($v.value | type) == "boolean" then . else error("must be true or false") end)
        elif $type == "int" then (if ($v.value | type) == "number" and $v.value >= 1 then . else error("must be a whole number of 1 or more") end)
        else (if ($v.value | type) != "array" then error("must be a list")
              elif any($v.value[]; (explode | all(.[]; . == 32))) then error("must not hold an empty entry")
              else . end)
        end
      | {key: $key, value: $v.value}
    ) catch ("!ERR " + (. | tostring))' 2>/dev/null)" || rc=$?
  case "$out" in
    '{"key":'*) [ "$rc" = 0 ] || die "config: the requested key could not be read" ;;
    '"!ERR is present'*) die "config: the requested key is present but has no value (remove the key or give it a value)" ;;
    '"!ERR must be true'*) die "config: the requested key must be true or false" ;;
    '"!ERR must be a whole'*) die "config: the requested key must be a whole number of 1 or more" ;;
    '"!ERR must be a list'*) die "config: the requested key must be a list" ;;
    '"!ERR must not hold'*) die "config: the requested key must not hold an empty entry" ;;
    *) die "config: the requested key could not be read" ;;
  esac
  printf '%s\n' "$out"
}

# --- main ---

main() {
  OPT_HOST=""
  OPT_CONFIG=""
  OPT_CONFIG_SET=0
  local sub="" have_sub=0
  local args=()
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --host)
        [ "$#" -ge 2 ] || die_usage "--host needs a value"
        is_host "$2" || die_usage "--host must be one of claude|codex|antigravity|gemini"
        OPT_HOST="$2"; shift 2 ;;
      --config)
        [ "$#" -ge 2 ] || die_usage "--config needs a path"
        OPT_CONFIG="$2"; OPT_CONFIG_SET=1; shift 2 ;;
      -h | --help) usage; exit 0 ;;
      -*) die_usage "unknown option" ;;
      *)
        if [ "$have_sub" = 0 ]; then sub="$1"; have_sub=1; else args[${#args[@]}]="$1"; fi
        shift ;;
    esac
  done
  if [ "$OPT_CONFIG_SET" = 1 ] && [ "$sub" != config ]; then die_usage "--config belongs to the config subcommand"; fi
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
    *) die_usage "unknown subcommand" ;;
  esac
}

main "$@"
