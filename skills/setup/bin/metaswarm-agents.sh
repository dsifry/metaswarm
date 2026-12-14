#!/usr/bin/env bash
# metaswarm-agents.sh — generate project-scoped phase agents from .metaswarm/models.yaml
#
#   metaswarm-agents.sh generate [--force]   write .claude/agents/metaswarm-<role>.md
#   metaswarm-agents.sh check                report hand-edited, stale, orphan, missing files
#   metaswarm-agents.sh clean                remove generated files (header-bearing only)
#   metaswarm-agents.sh resolve <role> [claude|codex|gemini|antigravity]   print the configured model
#   metaswarm-agents.sh codex-models         print the strong/everyday Codex models from Codex's model list
#   metaswarm-agents.sh refresh-codex [--if-template]   set the tiered roles' codex: values from that list
#                                            (--if-template: only when models.yaml is the unmodified plugin template)
#   metaswarm-agents.sh stale-codex          list codex: pins that are retired, legacy or unknown (exit 1)
#   metaswarm-agents.sh antigravity-models   print the model ids agy lists (agy models; exit 1 without agy)
#   metaswarm-agents.sh refresh-antigravity [--if-template]   replace antigravity: pins agy no longer lists
#                                            (--if-template: a notice only; the template has no antigravity: keys)
#   metaswarm-agents.sh stale-antigravity    list antigravity: pins that are not in agy's model list (exit 1)
#
# Can be sourced: resolve_role_model <role> <host> prints the configured model.
# Bash 3.2 compatible (no associative arrays, no mapfile).

ROLES="design-reviewer plan-reviewer codebase-researcher deep-researcher deep-researcher-second citation-checker researcher planner mechanical-coder coder supercoder debugger security-coder adversarial-reviewer pr-shepherd-agent knowledge-curator-agent"
# Codex model tiers. refresh-codex sets these roles' codex: values; the template names are the
# per-tier fallback when Codex's model list has no pick (a test keeps them equal to templates/models.yaml).
CODEX_STRONG_ROLES="design-reviewer plan-reviewer deep-researcher supercoder debugger security-coder adversarial-reviewer"
CODEX_EVERYDAY_ROLES="coder mechanical-coder"
CODEX_TEMPLATE_STRONG="gpt-6.2-astra"
CODEX_TEMPLATE_EVERYDAY="gpt-6.2-sol"
CODEX_RETIRED_DEFAULT="gpt-5.3-codex"
HEADER_RE='^<!-- generated-by: metaswarm '

# --- Locate plugin root, project root, version ---

# resolve_link <path>: follow a symlink chain (relative or absolute) to the real file.
# Portable: no readlink -f. Stops after 40 hops and returns what it has.
resolve_link() {
  local p="$1" t n=0
  while [ -L "$p" ] && [ "$n" -lt 40 ]; do
    t="$(readlink "$p")"
    case "$t" in /*) p="$t" ;; *) p="$(dirname "$p")/$t" ;; esac
    n=$((n + 1))
  done
  printf '%s\n' "$p"
}

find_plugin_root() {
  local d c self
  for d in "${PLUGIN_ROOT:-}" "${CLAUDE_PLUGIN_ROOT:-}" "${extensionPath:-}"; do
    if [ -n "$d" ]; then echo "$d"; return 0; fi
  done
  self="$(resolve_link "${BASH_SOURCE[0]}")"
  d="$(cd -P "$(dirname "$self")" && pwd -P)"
  while [ "$d" != "/" ]; do
    if [ -f "$d/agents/coder.md" ]; then echo "$d"; return 0; fi
    d="$(dirname "$d")"
  done
  c="$(ls -d "$HOME"/.claude/plugins/cache/*/metaswarm/*/ 2>/dev/null | sort -V | while read -r d; do
    [ -f "${d}agents/coder.md" ] && echo "${d%/}"
  done | tail -1)"
  if [ -n "$c" ]; then echo "$c"; return 0; fi
  echo "cannot locate metaswarm plugin; set CLAUDE_PLUGIN_ROOT" >&2
  exit 3
}

init_env() {
  [ -n "${MS_PLUGIN:-}" ] && return 0
  MS_PLUGIN="$(find_plugin_root)" || exit 3
  MS_PROJECT="$(git rev-parse --show-toplevel 2>/dev/null || pwd)"
  MS_CONFIG="$MS_PROJECT/.metaswarm/models.yaml"
  MS_AGENTS="$MS_PROJECT/.claude/agents"
  # The plugin manifest carries the version. The npm package does not ship .claude-plugin/, so
  # fall back to its package.json.
  local vf
  MS_VERSION=""
  for vf in "$MS_PLUGIN/.claude-plugin/plugin.json" "$MS_PLUGIN/package.json"; do
    [ -f "$vf" ] || continue
    MS_VERSION="$(sed -n 's/.*"version"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$vf" | head -1)"
    if [ -n "$MS_VERSION" ]; then break; fi
  done
  return 0
}

# generate and check write or compare the version in each header; resolve and clean do not need it.
need_version() {
  [ -n "$MS_VERSION" ] && return 0
  echo "cannot read the metaswarm version from $MS_PLUGIN/.claude-plugin/plugin.json or $MS_PLUGIN/package.json" >&2
  exit 3
}

sha() { if command -v shasum >/dev/null 2>&1; then shasum -a 256; else sha256sum; fi | cut -d' ' -f1; }

is_role() { case " $ROLES " in *" $1 "*) return 0 ;; esac; return 1; }

# --- models.yaml reader ---
# Fills MS_CFG with lines "role.host=value". Exits 2 with "models.yaml:<line>: <reason>".

parse_error() { echo "models.yaml:$1: $2" >&2; exit 2; }

parse_models() {
  local line n=0 body indent level key val section="" role="" prev=0
  MS_CFG=""
  [ -f "$MS_CONFIG" ] || return 0
  while IFS= read -r line || [ -n "$line" ]; do
    n=$((n + 1))
    case "$line" in *$'\t'*) parse_error "$n" "tabs are not allowed" ;; esac
    body="$(printf '%s' "$line" | sed -e 's/^[[:space:]]*#.*$//' -e 's/[[:space:]]#.*$//' -e 's/[[:space:]]*$//')"
    [ -z "$body" ] && continue
    case "$body" in *"{"*) parse_error "$n" "flow maps are not supported; use block style" ;; esac
    indent="$(printf '%s' "$body" | sed 's/[^ ].*$//' | wc -c | tr -d ' ')"
    [ $((indent % 2)) -eq 0 ] || parse_error "$n" "indentation must be a multiple of 2 spaces"
    level=$((indent / 2))
    [ "$level" -le 2 ] || parse_error "$n" "nesting too deep (max 3 levels)"
    [ "$level" -le "$prev" ] || [ "$level" -eq $((prev + 1)) ] || parse_error "$n" "unexpected indentation"
    prev=$level
    body="${body# }"; body="${body# }"; body="${body# }"; body="${body# }"
    key="${body%%:*}"; val="${body#*:}"
    val="${val#"${val%%[![:space:]]*}"}"  # trim all leading separator whitespace
    # Decode a quoted YAML scalar ("x" or 'x')
    case "$val" in
      \"*\") val="${val#\"}"; val="${val%\"}" ;;
      \'*\') val="${val#\'}"; val="${val%\'}" ;;
    esac
    printf '%s' "$body" | grep -Eq '^[A-Za-z0-9_-]+:( .*)?$' || parse_error "$n" "expected 'key: value'"
    case $level in
      0)
        case "$key" in roles|escalation) section="$key" ;; *) parse_error "$n" "unknown top-level key '$key'" ;; esac
        [ -z "$val" ] || parse_error "$n" "'$key' takes nested keys, not a value"
        ;;
      1)
        if [ "$section" = roles ]; then
          is_role "$key" || parse_error "$n" "unknown role '$key'"
        else
          [ "$key" = coder ] || parse_error "$n" "unknown escalation role '$key'"
        fi
        [ -z "$val" ] || parse_error "$n" "'$key' takes nested keys, not a value"
        role="$key"
        ;;
      2)
        [ -n "$val" ] || parse_error "$n" "'$key' needs a value"
        case "$key" in
          claude)
            case "$val" in sonnet|opus|haiku|fable|inherit) ;; *)
              printf '%s' "$val" | grep -Eq '^claude-[a-z0-9.-]+$' || parse_error "$n" "invalid claude model '$val'" ;;
            esac ;;
          codex|gemini)
            [ "$section" = roles ] || parse_error "$n" "unknown key '$key' under escalation" ;;
          antigravity)
            # The value goes to agy --model: an id only (no leading dash, no whitespace), and
            # never a Claude model (agy lists them, metaswarm does not run them there).
            [ "$section" = roles ] || parse_error "$n" "unknown key '$key' under escalation"
            case "$val" in claude-*) parse_error "$n" "claude-* models are not allowed for antigravity" ;; esac
            printf '%s' "$val" | LC_ALL=C grep -Eq '^[A-Za-z0-9][A-Za-z0-9._-]*$' || parse_error "$n" "invalid antigravity model id" ;;
          after_failures)
            [ "$section" = escalation ] || parse_error "$n" "unknown host key '$key'"
            printf '%s' "$val" | grep -Eq '^[0-9]+$' || parse_error "$n" "after_failures must be an integer" ;;
          *) parse_error "$n" "unknown host key '$key'" ;;
        esac
        MS_CFG="${MS_CFG}${section}.${role}.${key}=${val}
"
        ;;
    esac
  done < "$MS_CONFIG"
}

# cfg_get <section.role.host> prints the configured value, if any
cfg_get() { printf '%s' "$MS_CFG" | sed -n "s/^$1=//p" | head -1; }

plugin_field() { sed -n "s/^$2: //p" "$MS_PLUGIN/agents/$1.md" | head -1; }

# claude_model <role>: roles.<role>.claude, else a legacy key: escalation.coder.claude for
# supercoder; for the deprecated researcher alias and codebase-researcher, each other's key
# (roles.researcher is read for one release). Else empty. Needs parse_models to have run.
claude_model() {
  local m
  m="$(cfg_get "roles.$1.claude")"
  if [ -z "$m" ] && [ "$1" = supercoder ]; then m="$(cfg_get "escalation.coder.claude")"; fi
  if [ -z "$m" ] && [ "$1" = codebase-researcher ]; then m="$(cfg_get "roles.researcher.claude")"; fi
  if [ -z "$m" ] && [ "$1" = researcher ]; then m="$(cfg_get "roles.codebase-researcher.claude")"; fi
  printf '%s' "$m"
}

# resolve_role_model <role> <host>: configured model, else the plugin default
# (agents/<role>.md frontmatter for claude; empty for codex/gemini/antigravity = adapter built-in).
resolve_role_model() {
  local m
  init_env
  parse_models
  if [ "$2" = claude ]; then m="$(claude_model "$1")"; else m="$(cfg_get "roles.$1.$2")"; fi
  # The deprecated researcher alias and codebase-researcher read each other's key on every host.
  if [ -z "$m" ] && [ "$2" != claude ] && [ "$1" = codebase-researcher ]; then m="$(cfg_get "roles.researcher.$2")"; fi
  if [ -z "$m" ] && [ "$2" != claude ] && [ "$1" = researcher ]; then m="$(cfg_get "roles.codebase-researcher.$2")"; fi
  if [ -z "$m" ] && [ "$2" = claude ]; then m="$(plugin_field "$1" model)"; fi
  [ -z "$m" ] || echo "$m"
}

# --- Rendering ---

# render <role>: write the full generated file to stdout
render() {
  local role="$1" model tmp hash
  model="$(claude_model "$role")"
  tmp="$(mktemp)"
  awk -v name="metaswarm-$role" -v model="$model" '
    /^---$/ { print; if (++dashes == 2) exit; next }
    /^name:/ { print "name: " name; next }
    /^model:/ && model != "" { print "model: " model; next }
    { print }
  ' "$MS_PLUGIN/agents/$role.md" > "$tmp"
  # body = everything after the closing ---
  awk 'c >= 2 { print } /^---$/ { c++ }' "$MS_PLUGIN/agents/$role.md" >> "$tmp"
  hash="$(sha < "$tmp")"
  awk -v h="<!-- generated-by: metaswarm v$MS_VERSION sha256:$hash — edit .metaswarm/models.yaml, not this file -->" \
    '{ print } /^---$/ { c++; if (c == 2) print h }' "$tmp"
  rm -f "$tmp"
}

has_header() { grep -q "$HEADER_RE" "$1" 2>/dev/null; }
header_field() { sed -n "s/^<!-- generated-by: metaswarm v\([^ ]*\) sha256:\([0-9a-f]*\) .*/\\$2/p" "$1" | head -1; }
strip_header() { awk '!d && /^<!-- generated-by: metaswarm /{d=1;next}1' "$1"; }
is_hand_edited() { [ "$(strip_header "$1" | sha)" != "$(header_field "$1" 2)" ]; }
role_of() { local b; b="$(basename "$1" .md)"; echo "${b#metaswarm-}"; }

# --- Subcommands ---

cmd_generate() {
  need_version
  local force=0 role f tmp problems=0
  [ "${1:-}" = "--force" ] && force=1
  if [ ! -f "$MS_CONFIG" ]; then
    echo "no models.yaml — using plugin defaults; run /setup to customize"
    return 0
  fi
  parse_models
  # Refuse before writing anything if a target is user-authored or hand-edited
  for role in $ROLES; do
    f="$MS_AGENTS/metaswarm-$role.md"
    [ -f "$f" ] || continue
    if ! has_header "$f"; then
      echo "refusing to overwrite user-authored file (no generated-by header): $f" >&2; problems=1
    elif [ "$force" -eq 0 ] && is_hand_edited "$f"; then
      echo "hand-edited (use --force to overwrite): $f" >&2; problems=1
    fi
  done
  [ "$problems" -eq 0 ] || return 1
  mkdir -p "$MS_AGENTS"
  for role in $ROLES; do
    tmp="$(mktemp)"
    render "$role" > "$tmp"
    mv "$tmp" "$MS_AGENTS/metaswarm-$role.md"
    echo "wrote $MS_AGENTS/metaswarm-$role.md"
  done
  for f in "$MS_AGENTS"/metaswarm-*.md; do
    [ -f "$f" ] && has_header "$f" || continue
    is_role "$(role_of "$f")" && continue
    rm -f "$f"
    echo "removed orphan $f"
  done
}

cmd_check() {
  need_version
  local role f drift=0 tmp
  if [ ! -f "$MS_CONFIG" ]; then
    for f in "$MS_AGENTS"/metaswarm-*.md; do
      [ -f "$f" ] && has_header "$f" || continue
      echo "leftover generated agent (no models.yaml; it still overrides the plugin default): $f"; drift=1
    done
    if [ "$drift" -ne 0 ]; then
      echo "restore .metaswarm/models.yaml and run generate, or run: metaswarm-agents.sh clean"
      return 1
    fi
    echo "no models.yaml — using plugin defaults; run /setup to customize"
    return 0
  fi
  parse_models
  for role in $ROLES; do
    f="$MS_AGENTS/metaswarm-$role.md"
    if [ ! -f "$f" ]; then
      echo "missing: $f"; drift=1
    elif ! has_header "$f"; then
      echo "conflict (user-authored file blocks generation): $f"; drift=1
    elif is_hand_edited "$f"; then
      echo "hand-edited: $f"; drift=1
    else
      tmp="$(mktemp)"; render "$role" > "$tmp"
      cmp -s "$tmp" "$f" || { echo "stale: $f"; drift=1; }
      rm -f "$tmp"
    fi
  done
  for f in "$MS_AGENTS"/metaswarm-*.md; do
    [ -f "$f" ] && has_header "$f" || continue
    is_role "$(role_of "$f")" || { echo "orphan: $f"; drift=1; }
  done
  [ "$drift" -eq 0 ] || return 1
  echo "generated agents are up to date"
}

cmd_clean() {
  local f
  for f in "$MS_AGENTS"/metaswarm-*.md; do
    [ -f "$f" ] && has_header "$f" || continue
    rm -f "$f"
    echo "removed $f"
  done
}

# --- Codex model list (${CODEX_HOME:-$HOME/.codex}/models_cache.json) ---

# Only listed, API-supported entries with a numeric priority count, in ascending priority.
# Prints "strong <slug>" (first described "most capable") and "everyday <slug>" (first), each if found.
CODEX_JQ_SELECT='
  (.models? // null) as $m
  | if ($m | type) != "array" then empty else
      [ $m[] | select(type == "object"
          and ((.slug | type) == "string") and (.slug | test("^[A-Za-z0-9][A-Za-z0-9._-]*$"))
          and .visibility == "list" and .supported_in_api == true
          and ((.priority | type) == "number")
          and ((.description | if type == "string" then . else "" end) | test("^(Legacy|Previous generation)") | not)) ]
      | sort_by(.priority)
      | if length == 0 then empty else
          ([ .[] | select((.description | if type == "string" then . else "" end) | test("most capable"; "i")) ] | .[0]) as $s
          | (if $s then "strong " + $s.slug else empty end), "everyday " + .[0].slug
        end
    end'

# codex_select: sets CM_OUT (the tier lines), CM_REASON (why unusable), CM_NOTE (missing strong tier),
# CM_CACHE (1 when the cache file exists). Returns 0 when at least one tier was found.
codex_select() {
  local cache="${CODEX_HOME:-$HOME/.codex}/models_cache.json" out
  CM_OUT=""; CM_REASON=""; CM_NOTE=""; CM_CACHE=0
  if [ ! -f "$cache" ]; then CM_REASON="no Codex model cache at $cache"; return 1; fi
  CM_CACHE=1
  if ! command -v jq >/dev/null 2>&1; then CM_REASON="jq not found"; return 1; fi
  out="$(jq -r "$CODEX_JQ_SELECT" "$cache" 2>/dev/null)" || { CM_REASON="cannot read Codex model cache"; return 1; }
  if [ -z "$out" ]; then CM_REASON="no listed Codex models"; return 1; fi
  CM_OUT="$out"
  printf '%s\n' "$out" | grep -q '^strong ' || CM_NOTE='no model described "most capable"'
  return 0
}

cmd_codex_models() {
  if codex_select; then
    printf '%s\n' "$CM_OUT"
    [ -z "$CM_NOTE" ] || echo "$CM_NOTE" >&2
    return 0
  fi
  echo "$CM_REASON" >&2
  return 1
}

cmd_refresh_codex() {
  local flag="${1:-}" strong_model="" everyday_model="" strong_line everyday_line temp_file="" changes_file="" real_path real_dir template_path
  case "$flag" in ""|--if-template) ;; *) echo "usage: metaswarm-agents.sh refresh-codex [--if-template]" >&2; return 64 ;; esac
  if [ ! -f "$MS_CONFIG" ]; then
    # A dangling link, a symlink loop or a directory is not a file we can refresh; a truly absent path is a no-op.
    if [ -e "$MS_CONFIG" ] || [ -L "$MS_CONFIG" ]; then
      echo ".metaswarm/models.yaml is a broken symlink or not a regular file; not refreshing" >&2
      return 1
    fi
    echo "no models.yaml — nothing to refresh"; return 0
  fi
  if [ ! -r "$MS_CONFIG" ]; then echo "cannot read .metaswarm/models.yaml (permission denied)" >&2; return 2; fi
  # A symlinked models.yaml is rewritten in place at its real location; the link stays a link.
  real_path="$(resolve_link "$MS_CONFIG")"
  real_dir="$(dirname "$real_path")"
  if [ "$flag" = "--if-template" ]; then
    template_path="$MS_PLUGIN/templates/models.yaml"
    if [ ! -f "$template_path" ]; then echo "cannot find the metaswarm template at $template_path; not refreshing" >&2; return 1; fi
    if ! cmp -s "$real_path" "$template_path"; then
      echo "models.yaml is not the unmodified template; not refreshing (run /update to review Codex pins)"
      return 0
    fi
  fi
  parse_models
  if codex_select; then
    strong_model="$(printf '%s\n' "$CM_OUT" | sed -n 's/^strong //p' | head -1)"
    everyday_model="$(printf '%s\n' "$CM_OUT" | sed -n 's/^everyday //p' | head -1)"
    if [ -n "$strong_model" ]; then strong_line="strong: $strong_model (from Codex's model list)"
    else strong_model="$CODEX_TEMPLATE_STRONG"; strong_line="strong: $strong_model (metaswarm template: $CM_NOTE)"; fi
    everyday_line="everyday: $everyday_model (from Codex's model list)"
  else
    strong_model="$CODEX_TEMPLATE_STRONG"; everyday_model="$CODEX_TEMPLATE_EVERYDAY"
    strong_line="strong: $strong_model (metaswarm template: $CM_REASON)"
    everyday_line="everyday: $everyday_model (metaswarm template: $CM_REASON)"
  fi
  # Every write step is checked; on any failure models.yaml is left as it was.
  refresh_fail() {
    rm -f "$temp_file" "$changes_file"
    echo "could not write $real_path: $1" >&2
    return 1
  }
  temp_file="$(mktemp "$real_path.XXXXXX" 2>/dev/null)" || { temp_file=""; refresh_fail "cannot create a temporary file in $real_dir"; return 1; }
  changes_file="$(mktemp 2>/dev/null)" || { changes_file=""; refresh_fail "cannot create a temporary file"; return 1; }
  # cp -p gives the temp file the original mode; the awk redirect below keeps it.
  cp -p "$real_path" "$temp_file" 2>/dev/null || { refresh_fail "cannot copy the file mode"; return 1; }
  # Rewrite only the value token of codex: lines under tiered roles; everything else passes through.
  # A trailing CR (CRLF files) is set aside while the line is rewritten and put back.
  awk -v SR="$CODEX_STRONG_ROLES" -v ER="$CODEX_EVERYDAY_ROLES" -v SV="$strong_model" -v EV="$everyday_model" -v CHG="$changes_file" '
    function inlist(l, r) { return index(" " l " ", " " r " ") > 0 }
    /^[^ #\r]/ { in_roles = ($0 ~ /^roles:/); role = "" }
    in_roles && /^  [A-Za-z0-9_-]+:/ { r = $0; sub(/^  /, "", r); sub(/:.*/, "", r); role = r }
    in_roles && role != "" && /^    codex:/ {
      nv = ""
      if (inlist(SR, role)) nv = SV; else if (inlist(ER, role)) nv = EV
      if (nv != "") {
        line = $0; cr = ""
        if (line ~ /\r$/) { cr = "\r"; sub(/\r$/, "", line) }
        rest = substr(line, 11)
        match(rest, /^ */); sp = substr(rest, 1, RLENGTH); rest = substr(rest, RLENGTH + 1)
        c = substr(rest, 1, 1)
        if (c == "\"" || c == "\047") {
          e = index(substr(rest, 2), c)
          if (e > 0) { old = substr(rest, 2, e - 1); tail = substr(rest, e + 2); tok = c nv c } else { old = ""; tok = "" }
        } else {
          match(rest, /^[^ ]*/); old = substr(rest, 1, RLENGTH); tail = substr(rest, RLENGTH + 1); tok = nv
        }
        if (tok != "" && old != nv) {
          print "roles." role ".codex: " old " -> " nv > CHG
          printf "    codex:%s%s%s%s\n", sp, tok, tail, cr
          next
        }
      }
    }
    { print }
  ' "$real_path" 2>/dev/null > "$temp_file" || {
    # A read-only models.yaml makes the temp copy read-only too (cp -p), so the redirect above fails.
    if [ -w "$real_path" ]; then refresh_fail "rewrite failed"; else refresh_fail "file is read-only"; fi
    return 1
  }
  if [ -s "$changes_file" ]; then
    mv "$temp_file" "$real_path" 2>/dev/null || { refresh_fail "cannot replace the file"; return 1; }
    echo "$strong_line"; echo "$everyday_line"
    cat "$changes_file"
  else
    rm -f "$temp_file"
    echo "$strong_line"; echo "$everyday_line"
    echo "Codex models already current"
  fi
  rm -f "$changes_file"
  return 0
}

# codex_pin_state <slug>: prints legacy, present or absent per Codex's model list (any entry with the slug)
codex_pin_state() {
  jq -r --arg s "$1" '
    [ (.models? // []) | (if type == "array" then .[] else empty end) | select(type == "object" and .slug == $s) ]
    | if length == 0 then "absent"
      elif any(.[]; (.description | if type == "string" then . else "" end) | test("^(Legacy|Previous generation)")) then "legacy"
      else "present" end' "${CODEX_HOME:-$HOME/.codex}/models_cache.json" 2>/dev/null || echo present
}

# codex_list_usable: 0 when the cache lists at least one object entry with a string slug (tier
# eligibility is irrelevant here). Sets CM_CACHE (1 when the file exists) and CM_REASON.
codex_list_usable() {
  local cache="${CODEX_HOME:-$HOME/.codex}/models_cache.json" res
  CM_REASON=""; CM_CACHE=0
  if [ ! -f "$cache" ]; then CM_REASON="no Codex model cache at $cache"; return 1; fi
  CM_CACHE=1
  if ! command -v jq >/dev/null 2>&1; then CM_REASON="jq not found"; return 1; fi
  res="$(jq -r '(.models? // null) | if type == "array" then any(.[]; type == "object" and ((.slug | type) == "string")) else false end' "$cache" 2>/dev/null)" \
    || { CM_REASON="cannot read Codex model cache"; return 1; }
  if [ "$res" != true ]; then CM_REASON="no listed Codex models"; return 1; fi
  return 0
}

cmd_stale_codex() {
  local line key model role usable=0 state reason stale=0
  if [ ! -f "$MS_CONFIG" ]; then echo "no models.yaml"; return 0; fi
  if [ ! -r "$MS_CONFIG" ]; then echo "cannot read .metaswarm/models.yaml (permission denied)" >&2; return 2; fi
  parse_models
  if codex_list_usable; then usable=1
  elif [ "$CM_CACHE" -eq 1 ]; then
    echo "Codex model list unavailable ($CM_REASON); checked only for the retired default" >&2
  fi
  while IFS= read -r line; do
    case "$line" in roles.*.codex=*) ;; *) continue ;; esac
    key="${line%%=*}"; model="${line#*=}"
    role="${key#roles.}"; role="${role%.codex}"
    reason=""
    if [ "$model" = "$CODEX_RETIRED_DEFAULT" ]; then
      reason="retired metaswarm template default"
    elif [ "$usable" -eq 1 ]; then
      state="$(codex_pin_state "$model")"
      case "$state" in
        legacy) reason="marked legacy in Codex's model list" ;;
        absent) reason="not in Codex's model list" ;;
      esac
    fi
    if [ -n "$reason" ]; then echo "roles.$role.codex: $model — $reason"; stale=1; fi
  done <<< "$MS_CFG"
  [ "$stale" -eq 0 ] || return 1
  if [ "$usable" -eq 1 ]; then echo "Codex pins are current"
  else echo "Codex pins checked only for the retired default ($CM_REASON)"; fi
}

# --- Antigravity model list (agy models) ---

# agy_model_ids: prints the ids agy lists (the first tab-separated field of each `agy models`
# line; lines that are not a model id are dropped). Sets AG_REASON and returns 1 when agy is
# missing, fails, takes longer than 30 s or lists nothing.
agy_model_ids() {
  local tmp pid dog rc=0 ids
  AG_REASON=""
  if ! command -v agy >/dev/null 2>&1; then AG_REASON="agy not found"; return 1; fi
  tmp="$(mktemp 2>/dev/null)" || { AG_REASON="cannot create a temporary file"; return 1; }
  agy models </dev/null >"$tmp" 2>/dev/null &
  pid=$!
  # The watchdog must not hold the caller's stdout or stderr open after this script exits.
  ( sleep 30; kill "$pid" 2>/dev/null ) </dev/null >/dev/null 2>&1 &
  dog=$!
  wait "$pid" 2>/dev/null || rc=$?
  kill "$dog" 2>/dev/null
  wait "$dog" 2>/dev/null
  if [ "$rc" -ne 0 ]; then rm -f "$tmp"; AG_REASON="agy models failed"; return 1; fi
  ids="$(cut -f1 "$tmp" | LC_ALL=C grep -E '^[A-Za-z0-9][A-Za-z0-9._-]*$')"
  rm -f "$tmp"
  if [ -z "$ids" ]; then AG_REASON="agy models listed nothing"; return 1; fi
  printf '%s\n' "$ids"
}

# The fallback for a pinned id agy no longer lists: the best listed tier in the order
# Carbon > Neon > Hydrogen, at the pinned effort or the nearest lower one (xhigh > high > medium
# > low; an id without an effort suffix starts at high). Only gemini-4-<tier>-<effort> ids are
# ever picked. antigravity.sh carries the same rule (a test keeps the two answers equal).
AGY_FALLBACK_AWK='
  function agy_fallback(id,    n, parts, start, t, e, cand) {
    n = split(id, parts, "-")
    start = 2
    if (parts[n] == "xhigh") start = 1
    else if (parts[n] == "medium") start = 3
    else if (parts[n] == "low") start = 4
    for (t = 1; t <= 3; t++)
      for (e = start; e <= 4; e++) {
        cand = "gemini-4-" AGY_TIER[t] "-" AGY_EFFORT[e]
        if (cand in AGY_LISTED) return cand
      }
    return ""
  }
  BEGIN {
    AGY_TIER[1] = "carbon"; AGY_TIER[2] = "neon"; AGY_TIER[3] = "hydrogen"
    AGY_EFFORT[1] = "xhigh"; AGY_EFFORT[2] = "high"; AGY_EFFORT[3] = "medium"; AGY_EFFORT[4] = "low"
  }
  FILENAME == LIST { if ($0 != "") AGY_LISTED[$0] = 1; next }'

# agy_fallback_model <id> <list-file>: prints the fallback for <id>, or nothing when the list
# has no gemini-4 tier at or below the pinned effort.
agy_fallback_model() {
  awk -v LIST="$2" -v ID="$1" "$AGY_FALLBACK_AWK"'
    END { printf "%s", agy_fallback(ID) }' "$2"
}

cmd_antigravity_models() {
  local ids
  if ids="$(agy_model_ids)"; then printf '%s\n' "$ids"; return 0; fi
  # A command substitution runs in a subshell, so ask again for the reason.
  agy_model_ids >/dev/null || true
  echo "${AG_REASON:-agy models unavailable}" >&2
  return 1
}

cmd_refresh_antigravity() {
  local flag="${1:-}" ids list_file="" temp_file="" changes_file="" real_path real_dir
  case "$flag" in ""|--if-template) ;; *) echo "usage: metaswarm-agents.sh refresh-antigravity [--if-template]" >&2; return 64 ;; esac
  if [ "$flag" = "--if-template" ]; then
    echo "the metaswarm template has no antigravity: keys; nothing to refresh (the adapter's built-in tiers apply)"
    return 0
  fi
  if [ ! -f "$MS_CONFIG" ]; then
    if [ -e "$MS_CONFIG" ] || [ -L "$MS_CONFIG" ]; then
      echo ".metaswarm/models.yaml is a broken symlink or not a regular file; not refreshing" >&2
      return 1
    fi
    echo "no models.yaml — nothing to refresh"; return 0
  fi
  if [ ! -r "$MS_CONFIG" ]; then echo "cannot read .metaswarm/models.yaml (permission denied)" >&2; return 2; fi
  parse_models
  if ! ids="$(agy_model_ids)"; then
    agy_model_ids >/dev/null || true
    echo "agy model list unavailable (${AG_REASON:-unknown}); antigravity pins left as they are"
    return 0
  fi
  # A symlinked models.yaml is rewritten in place at its real location; the link stays a link.
  real_path="$(resolve_link "$MS_CONFIG")"
  real_dir="$(dirname "$real_path")"
  # Every write step is checked; on any failure models.yaml is left as it was.
  refresh_fail() {
    rm -f "$temp_file" "$changes_file" "$list_file"
    echo "could not write $real_path: $1" >&2
    return 1
  }
  list_file="$(mktemp 2>/dev/null)" || { list_file=""; refresh_fail "cannot create a temporary file"; return 1; }
  printf '%s\n' "$ids" > "$list_file"
  changes_file="$(mktemp 2>/dev/null)" || { changes_file=""; refresh_fail "cannot create a temporary file"; return 1; }
  temp_file="$(mktemp "$real_path.XXXXXX" 2>/dev/null)" || { temp_file=""; refresh_fail "cannot create a temporary file in $real_dir"; return 1; }
  # cp -p gives the temp file the original mode; the awk redirect below keeps it.
  cp -p "$real_path" "$temp_file" 2>/dev/null || { refresh_fail "cannot copy the file mode"; return 1; }
  # Rewrite only the value token of antigravity: lines under roles whose id agy does not list;
  # everything else passes through. A trailing CR (CRLF files) is set aside and put back.
  awk -v LIST="$list_file" -v CHG="$changes_file" "$AGY_FALLBACK_AWK"'
    /^[^ #\r]/ { in_roles = ($0 ~ /^roles:/); role = "" }
    in_roles && /^  [A-Za-z0-9_-]+:/ { r = $0; sub(/^  /, "", r); sub(/:.*/, "", r); role = r }
    in_roles && role != "" && /^    antigravity:/ {
      line = $0; cr = ""
      if (line ~ /\r$/) { cr = "\r"; sub(/\r$/, "", line) }
      rest = substr(line, 17)
      match(rest, /^ */); sp = substr(rest, 1, RLENGTH); rest = substr(rest, RLENGTH + 1)
      c = substr(rest, 1, 1); q = ""
      if (c == "\"" || c == "\047") {
        e = index(substr(rest, 2), c)
        if (e > 0) { old = substr(rest, 2, e - 1); tail = substr(rest, e + 2); q = c } else { old = "" }
      } else {
        match(rest, /^[^ ]*/); old = substr(rest, 1, RLENGTH); tail = substr(rest, RLENGTH + 1)
      }
      if (old != "" && !(old in AGY_LISTED)) {
        nv = agy_fallback(old)
        if (nv != "") {
          print "roles." role ".antigravity: " old " -> " nv > CHG
          printf "    antigravity:%s%s%s%s%s%s\n", sp, q, nv, q, tail, cr
          next
        }
      }
    }
    { print }
  ' "$list_file" "$real_path" 2>/dev/null > "$temp_file" || {
    # A read-only models.yaml makes the temp copy read-only too (cp -p), so the redirect above fails.
    if [ -w "$real_path" ]; then refresh_fail "rewrite failed"; else refresh_fail "file is read-only"; fi
    return 1
  }
  if [ -s "$changes_file" ]; then
    mv "$temp_file" "$real_path" 2>/dev/null || { refresh_fail "cannot replace the file"; return 1; }
    cat "$changes_file"
  else
    rm -f "$temp_file"
    echo "antigravity pins already current (or no listed fallback for a stale pin: run stale-antigravity)"
  fi
  rm -f "$changes_file" "$list_file"
  return 0
}

cmd_stale_antigravity() {
  local line key model role ids stale=0
  if [ ! -f "$MS_CONFIG" ]; then echo "no models.yaml"; return 0; fi
  if [ ! -r "$MS_CONFIG" ]; then echo "cannot read .metaswarm/models.yaml (permission denied)" >&2; return 2; fi
  parse_models
  if ! ids="$(agy_model_ids)"; then
    agy_model_ids >/dev/null || true
    echo "agy model list unavailable (${AG_REASON:-unknown}); antigravity pins not checked" >&2
    return 0
  fi
  while IFS= read -r line; do
    case "$line" in roles.*.antigravity=*) ;; *) continue ;; esac
    key="${line%%=*}"; model="${line#*=}"
    role="${key#roles.}"; role="${role%.antigravity}"
    if ! printf '%s\n' "$ids" | grep -qxF -- "$model"; then
      echo "roles.$role.antigravity: $model — not in agy's model list"; stale=1
    fi
  done <<< "$MS_CFG"
  [ "$stale" -eq 0 ] || return 1
  echo "antigravity pins are current"
}

main() {
  init_env
  case "${1:-}" in
    generate) cmd_generate "${2:-}" ;;
    check) cmd_check ;;
    clean) cmd_clean ;;
    resolve)
      is_role "${2:-}" || { echo "unknown role: ${2:-}" >&2; exit 2; }
      resolve_role_model "$2" "${3:-claude}" ;;
    codex-models) cmd_codex_models ;;
    refresh-codex) cmd_refresh_codex "${2:-}"; exit $? ;;
    stale-codex) cmd_stale_codex ;;
    antigravity-models) cmd_antigravity_models ;;
    refresh-antigravity) cmd_refresh_antigravity "${2:-}"; exit $? ;;
    stale-antigravity) cmd_stale_antigravity ;;
    *) echo "usage: metaswarm-agents.sh generate [--force] | check | clean | resolve <role> [claude|codex|gemini|antigravity] | codex-models | refresh-codex [--if-template] | stale-codex | antigravity-models | refresh-antigravity [--if-template] | stale-antigravity" >&2; exit 64 ;;
  esac
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  main "$@"
fi
