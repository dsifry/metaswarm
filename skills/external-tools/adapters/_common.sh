#!/bin/bash
# _common.sh — Shared adapter helpers for external-tools adapters
#
# This file is sourced by adapter scripts (codex.sh, gemini.sh, etc.).
# It provides shared functionality for invoking external AI tools,
# managing git worktrees, capturing output, and emitting structured JSON.
#
# Usage:
#   source "$(dirname "${BASH_SOURCE[0]}")/_common.sh"

set -euo pipefail

# ---------------------------------------------------------------------------
# Constants
# ---------------------------------------------------------------------------
SCHEMA_VERSION="1"
LOG_DIR="${HOME}/.claude/sessions"
# The raw_log field of one summary-log (JSONL) entry is cut to this many bytes; the full output
# stays in the per-run raw file (save_raw_log).
RAW_LOG_CAP_BYTES=65536
# First line of every prompt the antigravity and claude adapters send (design Part 1, Isolation).
ADAPTER_PROMPT_MARKER='[metaswarm adapter run: do not orchestrate]'
# Review prompts give the spec and rubric first, then this block, then the diff, so the reviewer
# writes down what it expects before it sees the code (guides/spec-fidelity.md, rule 2).
XT_EXPECTED_BEHAVIOUR_BLOCK='## Expected behaviour (write it before you read the diff)
Before you read the diff below, list the behaviour that the specification expects: the result for each rule, what happens on each kind of bad input, and any contradictions. Then read the diff and compare the code with your list. A comment or test that explains a difference does not settle it.'
# Warnings collected for this run (add_warning / warnings_json). The new adapters put them in the
# envelope's optional "warnings" key; codex.sh and gemini.sh print them on stderr.
XT_WARNINGS=()
XT_HOST=""
XT_HOST_NAME="unknown"
XT_HOST_FAMILY="anthropic"
XT_TOOL_FAMILY=""
XT_FAMILY_CHECK="unchecked"
XT_CONFIG_PATH=""

# ---------------------------------------------------------------------------
# parse_args()
#   Parses common CLI arguments into shell variables.
#   Sets: XT_WORKTREE, XT_PROMPT_FILE, XT_RUBRIC_FILE, XT_SPEC_FILE,
#         XT_ATTEMPT, XT_TIMEOUT, XT_CONTEXT_DIR, XT_ROLE, XT_HOST
#   --host <claude|codex|antigravity|gemini> is handed to metaswarm-host.sh unchanged (ms_host);
#   the resolver validates it.
# ---------------------------------------------------------------------------
parse_args() {
  # Defaults
  XT_WORKTREE=""
  XT_PROMPT_FILE=""
  XT_RUBRIC_FILE=""
  XT_SPEC_FILE=""
  XT_ATTEMPT="1"
  XT_TIMEOUT="300"
  XT_CONTEXT_DIR=""
  XT_ROLE=""
  XT_HOST=""

  while [[ $# -gt 0 ]]; do
    case "$1" in
      --worktree)
        XT_WORKTREE="${2:-}"
        shift 2
        ;;
      --prompt-file)
        XT_PROMPT_FILE="${2:-}"
        shift 2
        ;;
      --rubric-file)
        XT_RUBRIC_FILE="${2:-}"
        shift 2
        ;;
      --spec-file)
        XT_SPEC_FILE="${2:-}"
        shift 2
        ;;
      --attempt)
        XT_ATTEMPT="${2:-1}"
        shift 2
        ;;
      --timeout)
        XT_TIMEOUT="${2:-300}"
        shift 2
        ;;
      --context-dir)
        XT_CONTEXT_DIR="${2:-}"
        shift 2
        ;;
      --role)
        XT_ROLE="${2:-}"
        shift 2
        ;;
      --host)
        XT_HOST="${2:-}"
        shift 2
        ;;
      *)
        shift
        ;;
    esac
  done
}

# ---------------------------------------------------------------------------
# find_ms_bin <script>
#   Prints the absolute path of a metaswarm bin/ script (metaswarm-agents.sh, metaswarm-host.sh,
#   metaswarm-snapshot.sh), or nothing when it is not found. Always returns 0. Lookup order:
#     1. command -v <script>
#     2. <adapters>/../../../bin/<script>, resolved physically (the npm/Codex installer
#        symlinks skills/<dir> elsewhere)
#     3. $CLAUDE_PLUGIN_ROOT/bin/<script>
#     4. $PLUGIN_ROOT/bin/<script>
#   Inside Antigravity (ANTIGRAVITY_AGENT set) step 2 comes first: agy inherits the PATH of other
#   hosts, where command -v finds an older Claude Code or Codex copy that rejects antigravity: keys.
# ---------------------------------------------------------------------------
find_ms_bin() {
  local script="${1:?find_ms_bin: script required}"
  local found="" here="" root="" own=""
  case "$script" in */*) return 0 ;; esac
  here="$(cd -P "$(dirname "${BASH_SOURCE[0]}")" 2>/dev/null && pwd -P)" || here=""
  root="$(cd -P "$here/../../.." 2>/dev/null && pwd -P)" || root=""
  if [[ -n "$here" && -n "$root" && -f "$root/bin/$script" ]]; then own="$root/bin/$script"; fi
  if [[ -n "${ANTIGRAVITY_AGENT:-}" && -n "$own" ]]; then
    found="$own"
  else
    found="$(command -v "$script" 2>/dev/null || true)"
  fi
  if [[ -z "$found" ]]; then
    if [[ -n "$own" ]]; then
      found="$own"
    elif [[ -n "${CLAUDE_PLUGIN_ROOT:-}" && -f "$CLAUDE_PLUGIN_ROOT/bin/$script" ]]; then
      found="$CLAUDE_PLUGIN_ROOT/bin/$script"
    elif [[ -n "${PLUGIN_ROOT:-}" && -f "$PLUGIN_ROOT/bin/$script" ]]; then
      found="$PLUGIN_ROOT/bin/$script"
    fi
  fi
  if [[ -n "$found" ]]; then printf '%s\n' "$found"; fi
  return 0
}

# ---------------------------------------------------------------------------
# Warnings for this run.
#   add_warning <text>      appends one warning (newlines flattened; repeats dropped)
#   warnings_json           prints them as a JSON array ("[]" when there are none)
#   print_warnings_stderr   prints each as "Warning: <text>" on stderr (codex.sh, gemini.sh)
# ---------------------------------------------------------------------------
add_warning() {
  local text="${1:-}" w
  text="${text//$'\n'/ }"
  text="${text//$'\r'/ }"
  [[ -n "$text" ]] || return 0
  for w in ${XT_WARNINGS[@]+"${XT_WARNINGS[@]}"}; do
    if [[ "$w" == "$text" ]]; then return 0; fi
  done
  XT_WARNINGS+=("$text")
}

warnings_json() {
  if [[ "${#XT_WARNINGS[@]}" -eq 0 ]] || ! command -v jq >/dev/null 2>&1; then
    printf '[]'
    return 0
  fi
  jq -cn '$ARGS.positional' --args "${XT_WARNINGS[@]}"
}

print_warnings_stderr() {
  local w
  for w in ${XT_WARNINGS[@]+"${XT_WARNINGS[@]}"}; do
    printf 'Warning: %s\n' "$w" >&2
  done
}

# ---------------------------------------------------------------------------
# ms_host <args...>
#   Runs metaswarm-host.sh (found with find_ms_bin), adding --host "$XT_HOST" when the adapter
#   was given one. Stdout is passed through. Returns the resolver's exit code, or 98 when the
#   resolver is not found. The resolver owns the family map, the version ranges, consent and
#   the config reader: callers never copy those values, and they treat any exit code or output
#   outside the documented set as "no".
# ---------------------------------------------------------------------------
ms_host() {
  local bin
  bin="$(find_ms_bin metaswarm-host.sh)"
  if [[ -z "$bin" ]]; then return 98; fi
  if [[ -n "${XT_HOST:-}" ]]; then
    bash "$bin" --host "$XT_HOST" "$@" </dev/null
  else
    bash "$bin" "$@" </dev/null
  fi
}

# ---------------------------------------------------------------------------
# resolve_host / host_family
#   resolve_host sets XT_HOST_NAME and XT_HOST_FAMILY from metaswarm-host.sh and adds the
#   resolver's warnings to XT_WARNINGS. Host detection steers routing and is not a control, so
#   it is the one lookup that degrades: when the resolver is missing, fails or prints anything
#   but the documented JSON, the host is "unknown", the family "anthropic", and a warning says so.
#   host_family does the same and prints the family. Call it outside a command substitution
#   (host_family >/dev/null, then read XT_HOST_FAMILY) when the warnings must be kept.
# ---------------------------------------------------------------------------
resolve_host() {
  local out="" rc=0 parsed="" w
  XT_HOST_NAME="unknown"
  XT_HOST_FAMILY="anthropic"
  out="$(ms_host 2>/dev/null)" || rc=$?
  if [[ "$rc" -eq 0 ]]; then
    parsed="$(printf '%s' "$out" | jq -r '
      if type == "object" and (.host | type) == "string" and (.family | type) == "string"
         and (.host | test("^[a-z]+$")) and (.family | test("^[a-z]+$"))
         and (.warnings | type) == "array"
      then "\(.host) \(.family)" else error("not the documented shape") end' 2>/dev/null)" || parsed=""
  fi
  if [[ -z "$parsed" ]]; then
    if [[ "$rc" -eq 98 ]]; then
      add_warning "metaswarm-host.sh not found (put the metaswarm plugin bin/ on PATH or set CLAUDE_PLUGIN_ROOT); host treated as unknown"
    else
      add_warning "metaswarm-host.sh did not answer (exit $rc); host treated as unknown"
    fi
    return 0
  fi
  XT_HOST_NAME="${parsed%% *}"
  XT_HOST_FAMILY="${parsed##* }"
  while IFS= read -r w; do
    add_warning "$w"
  done < <(printf '%s' "$out" | jq -r '.warnings[] | strings | gsub("[\\n\\r]"; " ")' 2>/dev/null || true)
  return 0
}

host_family() {
  resolve_host
  printf '%s' "$XT_HOST_FAMILY"
}

# ---------------------------------------------------------------------------
# family_check <tool>
#   Compares the tool's model family with the host's. Sets XT_TOOL_FAMILY and XT_FAMILY_CHECK:
#     same        the adapter belongs to the host's own family
#     different   it does not
#     unchecked   metaswarm-host.sh family <tool> could not answer (a warning is added)
#   Always returns 0. What "unchecked" means is the caller's decision: codex.sh and gemini.sh
#   carry on as before 0.99.3 (design Part 4); the new adapters fail closed on their own
#   resolver calls (consent, config, version range).
# ---------------------------------------------------------------------------
family_check() {
  local tool="${1:?family_check: tool required}"
  local out="" rc=0 fam=""
  XT_TOOL_FAMILY=""
  XT_FAMILY_CHECK="unchecked"
  resolve_host
  out="$(ms_host family "$tool" 2>/dev/null)" || rc=$?
  if [[ "$rc" -eq 0 ]]; then
    fam="$(printf '%s' "$out" | jq -r --arg t "$tool" '
      if type == "object" and .tool == $t and (.family | type) == "string" and (.family | test("^[a-z]+$"))
      then .family else error("not the documented shape") end' 2>/dev/null)" || fam=""
  fi
  if [[ -z "$fam" ]]; then
    add_warning "metaswarm-host.sh could not give the model family of $tool; the same-family check was skipped"
    return 0
  fi
  XT_TOOL_FAMILY="$fam"
  if [[ "$fam" == "$XT_HOST_FAMILY" ]]; then
    XT_FAMILY_CHECK="same"
  else
    XT_FAMILY_CHECK="different"
  fi
  return 0
}

# ---------------------------------------------------------------------------
# ms_config_path
#   Prints the caller's .metaswarm/external-tools.yaml in the MAIN checkout (a linked worktree
#   resolves to its main checkout; a submodule to itself), so a run in a worktree reads the committed
#   config. Run it before any cd into the adapter worktree, and pass the result to every
#   ms_host config|reviewers call as --config. Returns 1 and prints nothing outside a git work
#   tree, and in a linked worktree whose main checkout cannot be located (the computed one has
#   no config but this worktree has one: a separate git dir itself named .git). The file itself
#   may be missing: that means "nothing configured".
#
# ms_config_value <key>
#   Prints the JSON value of one key (null when unset) through metaswarm-host.sh config, using
#   XT_CONFIG_PATH when the adapter set it and ms_config_path otherwise. Returns 2 and prints
#   NOTHING when the value could not be read; the exit code is checked before the value, so an
#   unreadable config is never taken for an unset key.
# ---------------------------------------------------------------------------
ms_config_path() {
  local common gitdir root top
  common="$(git rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" || return 1
  if [[ -z "$common" || "$common" != /* || "$common" == *$'\n'* ]]; then return 1; fi
  gitdir="$(git rev-parse --path-format=absolute --git-dir 2>/dev/null)" || return 1
  # The same rule as metaswarm-host.sh default_config_path. A linked worktree whose common dir
  # is a .git directory: the parent of that directory (the main checkout). Anything else: this
  # checkout's top level, which is right for a main checkout, a submodule (common dir
  # <parent>/.git/modules/<sub>) and a linked worktree of a bare repository or of a repository
  # with a separate git dir (there is no main checkout to find; the worktree holds the committed
  # config). No top level fails, so a narrowed allowed_commands is never silently read as "unset".
  if [[ "$gitdir" != "$common" && "$(basename "$common")" == .git ]]; then
    root="$(dirname "$common")"
    # As metaswarm-host.sh: no config there but one in this worktree means the main checkout
    # cannot be trusted (a separate git dir itself named .git), so fail closed.
    if [[ ! -e "$root/.metaswarm/external-tools.yaml" && ! -L "$root/.metaswarm/external-tools.yaml" ]]; then
      top="$(git rev-parse --show-toplevel 2>/dev/null)" || top=""
      if [[ -n "$top" && ( -e "$top/.metaswarm/external-tools.yaml" || -L "$top/.metaswarm/external-tools.yaml" ) ]]; then
        return 1
      fi
    fi
  else
    root="$(git rev-parse --show-toplevel 2>/dev/null)" || return 1
  fi
  if [[ -z "$root" || "$root" != /* || "$root" == *$'\n'* ]]; then return 1; fi
  printf '%s\n' "$root/.metaswarm/external-tools.yaml"
}

ms_config_value() {
  local key="${1:?ms_config_value: key required}"
  local path="${XT_CONFIG_PATH:-}" out="" rc=0 value=""
  if [[ -z "$path" ]]; then
    path="$(ms_config_path)" || return 2
  fi
  out="$(ms_host config "$key" --config "$path" 2>/dev/null)" || rc=$?
  if [[ "$rc" -ne 0 ]]; then return 2; fi
  value="$(printf '%s' "$out" | jq -c --arg k "$key" '
    if type == "object" and .key == $k and has("value") then .value else error("not the documented shape") end' 2>/dev/null)" || return 2
  if [[ -z "$value" ]]; then return 2; fi
  printf '%s\n' "$value"
}

# ---------------------------------------------------------------------------
# refuse_if_nested <tool> <command> <model> <attempt>
#   Returns 0 when this is not a nested call. When METASWARM_ADAPTER_RUN is set (any non-empty
#   value, the same test metaswarm-host.sh reviewers uses), prints and logs the nested_run
#   envelope and returns 1: an adapter run never starts another adapter.
#
# refuse_if_same_family <tool> <command> <model> <attempt>
#   Returns 0 when the adapter may run on this host (also when the family could not be looked
#   up: see family_check). When the adapter belongs to the host's own family, prints and logs
#   the same_family envelope (exit_code 1, message "same family as host <h>; usable adapters:
#   <the list metaswarm-host.sh reviewers gives for this command>") and returns 1.
# ---------------------------------------------------------------------------
refuse_if_nested() {
  local tool="${1:-}" command="${2:-}" model="${3:-}" attempt="${4:-1}"
  if [[ -z "${METASWARM_ADAPTER_RUN:-}" ]]; then return 0; fi
  emit_refusal "$tool" "$command" "$model" "$attempt" "nested_run" \
    "METASWARM_ADAPTER_RUN is set: this call comes from inside an adapter run, and an adapter run never starts another adapter"
  return 1
}

refuse_if_same_family() {
  local tool="${1:-}" command="${2:-}" model="${3:-}" attempt="${4:-1}"
  local cfg="" out="" rc=0 list=""
  family_check "$tool"
  if [[ "$XT_FAMILY_CHECK" != "same" ]]; then return 0; fi
  cfg="${XT_CONFIG_PATH:-}"
  if [[ -z "$cfg" ]]; then cfg="$(ms_config_path)" || cfg=""; fi
  if [[ -n "$cfg" ]]; then
    out="$(ms_host reviewers --config "$cfg" 2>/dev/null)" || rc=$?
  else
    rc=2
  fi
  if [[ "$rc" -eq 0 ]]; then
    list="$(printf '%s' "$out" | jq -r --arg c "$command" '
      if type == "object" and (.[$c] | type) == "array"
      then (.[$c] | map(select(type == "string" and test("^[a-z]+$"))) | if length == 0 then "none" else join(", ") end)
      else error("not the documented shape") end' 2>/dev/null)" || list=""
  fi
  if [[ -z "$list" ]]; then list="unknown (metaswarm-host.sh reviewers did not answer)"; fi
  emit_refusal "$tool" "$command" "$model" "$attempt" "same_family" \
    "same family as host ${XT_HOST_NAME}; usable adapters: ${list}"
  return 1
}

# ---------------------------------------------------------------------------
# validate_model_id <id>
#   Returns 0 only for ^[A-Za-z0-9][A-Za-z0-9._-]*$ (no leading dash, no whitespace, nothing a
#   CLI could read as a flag). Anything else is never passed to --model.
#
# print_timeout_for <seconds>
#   Prints max(seconds - 15, 30) followed by "s": agy parses --print-timeout as a Go duration
#   and exits 2 on a value without a unit. Returns 2 and prints nothing for a non-number.
#
# env_allowlist
#   Prints one NAME=value line for each variable an adapter passes through env -i:
#   HOME PATH USER LANG TMPDIR and METASWARM_ADAPTER_RUN=1, plus HTTPS_PROXY HTTP_PROXY NO_PROXY
#   SSL_CERT_FILE NODE_EXTRA_CA_CERTS only when set. Nothing else is ever printed (no API key).
#   Callers read the lines into an array with a while-read loop (Bash 3.2 has no mapfile).
#   Returns 1 and prints nothing when a value holds a newline, which would otherwise smuggle a
#   second variable through the line format.
# ---------------------------------------------------------------------------
validate_model_id() {
  local id="${1:-}"
  local LC_ALL=C
  local re='^[A-Za-z0-9][A-Za-z0-9._-]*$'
  [[ "$id" =~ $re ]]
}

print_timeout_for() {
  local secs="${1:-}"
  local re='^[0-9]{1,9}$'
  if ! [[ "$secs" =~ $re ]]; then return 2; fi
  local n=$((10#$secs - 15))
  if [[ "$n" -lt 30 ]]; then n=30; fi
  printf '%ss\n' "$n"
}

env_allowlist() {
  local name value lines=""
  for name in HOME PATH USER LANG TMPDIR METASWARM_ADAPTER_RUN HTTPS_PROXY HTTP_PROXY NO_PROXY SSL_CERT_FILE NODE_EXTRA_CA_CERTS; do
    case "$name" in
      METASWARM_ADAPTER_RUN) value="1" ;;
      USER)
        value="${USER:-}"
        if [[ -z "$value" ]]; then value="$(id -un 2>/dev/null || true)"; fi
        ;;
      *) value="${!name:-}" ;;
    esac
    if [[ -z "$value" ]]; then continue; fi
    if [[ "$value" == *$'\n'* ]]; then
      printf 'env_allowlist: %s holds a newline; it is not passed on\n' "$name" >&2
      return 1
    fi
    lines+="${name}=${value}"$'\n'
  done
  printf '%s' "$lines"
}

# ---------------------------------------------------------------------------
# configured_model()
#   Prints the explicitly configured model for an adapter, or "" if none. Order:
#     1. .metaswarm/models.yaml roles.<role>.<tool> (via the metaswarm-agents.sh
#        resolve process; only when a role is given)
#   The legacy .metaswarm/external-tools.yaml adapters.<tool>.model was removed in
#   0.14.0: it's ignored, with a warning on stderr if still present.
#   resolve_model() wraps this and falls back to the adapter's default (Codex: from config.toml).
#   Usage: configured_model <tool> [role]   (prints "" when nothing is configured)
#   Prints the model. Returns 2 (message on stderr) for an unknown role.
# ---------------------------------------------------------------------------
configured_model() {
  local tool="${1:?configured_model: tool required}"
  local role="${2:-}"
  local model="" resolver="" err_file rc=0

  if [[ -n "$role" ]]; then
    resolver="$(find_ms_bin metaswarm-agents.sh)"
    if [[ -z "$resolver" ]]; then
      printf 'Warning: --role %s ignored: metaswarm-agents.sh not found (put the metaswarm plugin bin/ on PATH or set CLAUDE_PLUGIN_ROOT); using fallback model\n' "$role" >&2
    fi
    if [[ -n "$resolver" ]]; then
      err_file="$(mktemp -t "xt-resolve-XXXXXX")"
      model="$(bash "$resolver" resolve "$role" "$tool" 2>"$err_file")" || rc=$?
      if [[ "$rc" -ne 0 ]]; then
        printf 'Error: --role %s: %s\n' "$role" "$(cat "$err_file")" >&2
        rm -f "$err_file"
        return 2
      fi
      rm -f "$err_file"
    fi
  fi

  if [[ -z "$model" ]]; then
    # adapters.<tool>.model in .metaswarm/external-tools.yaml was removed in 0.14.0 (deprecated in
    # 0.13.0). It's no longer read; warn if it's still present so a model choice isn't lost silently.
    local project legacy_file
    project="$(git rev-parse --show-toplevel 2>/dev/null || pwd)"
    legacy_file="${project}/.metaswarm/external-tools.yaml"
    if [[ -f "$legacy_file" ]] && awk -v t="$tool" '
        /^adapters:/ { a = 1; next }
        /^[^ #]/ { a = 0; s = 0 }
        a && $0 ~ "^  " t ":" { s = 1; next }
        a && /^  [A-Za-z]/ { s = 0 }
        a && s && /^    model:/ { found = 1; exit }
        END { exit found ? 0 : 1 }' "$legacy_file"; then
      printf 'Warning: adapters.%s.model in .metaswarm/external-tools.yaml is no longer read (removed in 0.14.0); set roles.<role>.%s in .metaswarm/models.yaml instead\n' \
        "$tool" "$tool" >&2
    fi
  fi

  printf '%s' "$model"
}

# resolve_model <tool> [role]: configured model, else the adapter's default (Codex: from config.toml)
resolve_model() {
  local m
  m="$(configured_model "$@")" || return $?
  printf '%s' "${m:-$DEFAULT_MODEL}"
}

# ---------------------------------------------------------------------------
# create_secure_tmp()
#   Creates a temporary directory with restricted permissions.
#   Prints the path to stdout.
# ---------------------------------------------------------------------------
create_secure_tmp() {
  local tmp_dir
  tmp_dir="$(mktemp -d -t "xt-XXXXXX")"
  chmod 700 "$tmp_dir"
  printf '%s' "$tmp_dir"
}

# ---------------------------------------------------------------------------
# safe_invoke()
#   Wraps a command with timeout, captures stdout and stderr to separate files.
#   Usage: safe_invoke <timeout_secs> <stdout_file> <stderr_file> [--stdin <file>] <cmd> [args...]
#   Returns the command's exit code (124 for timeout).
#   Note: Uses coreutils `timeout` or `gtimeout` if available, otherwise falls
#   back to a background process with kill for macOS compatibility.
#   With --stdin <file> the command reads that file on stdin in all three branches (the
#   prompt of the new adapters, which must not travel in argv). In the fallback branch the
#   redirect is on the background command itself: a bare `&` job gets /dev/null as stdin.
#   A file that cannot be read returns 2 without running the command. Without --stdin the
#   behaviour is unchanged.
# ---------------------------------------------------------------------------
safe_invoke() {
  local timeout_secs="${1:?safe_invoke: timeout_secs required}"
  local stdout_file="${2:?safe_invoke: stdout_file required}"
  local stderr_file="${3:?safe_invoke: stderr_file required}"
  shift 3

  local exit_code=0
  local stdin_file=""
  if [[ "${1:-}" == "--stdin" ]]; then
    stdin_file="${2:?safe_invoke: --stdin needs a file}"
    shift 2
    if [[ ! -f "$stdin_file" || ! -r "$stdin_file" ]]; then
      printf 'safe_invoke: cannot read the --stdin file\n' >"$stderr_file"
      : >"$stdout_file"
      return 2
    fi
  fi
  if [[ $# -eq 0 ]]; then
    printf 'safe_invoke: command required\n' >&2
    return 2
  fi

  # Try coreutils timeout (Linux) or gtimeout (macOS via brew install coreutils)
  if command -v timeout >/dev/null 2>&1; then
    if [[ -n "$stdin_file" ]]; then
      timeout "${timeout_secs}" "$@" <"$stdin_file" >"$stdout_file" 2>"$stderr_file" || exit_code=$?
    else
      timeout "${timeout_secs}" "$@" >"$stdout_file" 2>"$stderr_file" || exit_code=$?
    fi
  elif command -v gtimeout >/dev/null 2>&1; then
    if [[ -n "$stdin_file" ]]; then
      gtimeout "${timeout_secs}" "$@" <"$stdin_file" >"$stdout_file" 2>"$stderr_file" || exit_code=$?
    else
      gtimeout "${timeout_secs}" "$@" >"$stdout_file" 2>"$stderr_file" || exit_code=$?
    fi
  else
    # macOS fallback: run in background, kill after timeout
    if [[ -n "$stdin_file" ]]; then
      "$@" <"$stdin_file" >"$stdout_file" 2>"$stderr_file" &
    else
      "$@" >"$stdout_file" 2>"$stderr_file" &
    fi
    local pid=$!
    local elapsed=0
    while kill -0 "$pid" 2>/dev/null; do
      if [[ "$elapsed" -ge "$timeout_secs" ]]; then
        kill -TERM "$pid" 2>/dev/null || true
        sleep 1
        kill -KILL "$pid" 2>/dev/null || true
        wait "$pid" 2>/dev/null || true
        exit_code=124  # Match coreutils timeout exit code
        return "$exit_code"
      fi
      sleep 1
      elapsed=$((elapsed + 1))
    done
    wait "$pid" 2>/dev/null || exit_code=$?
  fi

  return "$exit_code"
}

# ---------------------------------------------------------------------------
# classify_error()
#   Takes an exit code and stderr file path, returns an error classification.
#   Usage: classify_error <exit_code> <stderr_file>
#   Prints one of: timeout, tool_not_installed, rate_limited, auth_expired,
#                  network_error, context_too_large, tool_crash
# ---------------------------------------------------------------------------
classify_error() {
  local exit_code="${1:?classify_error: exit_code required}"
  local stderr_file="${2:-}"

  # Timeout exit code from coreutils timeout
  if [[ "$exit_code" -eq 124 ]]; then
    printf 'timeout'
    return 0
  fi

  # Command not found
  if [[ "$exit_code" -eq 127 ]]; then
    printf 'tool_not_installed'
    return 0
  fi

  # Inspect stderr content if the file exists and is non-empty
  if [[ -n "$stderr_file" && -s "$stderr_file" ]]; then
    local stderr_content
    stderr_content="$(cat "$stderr_file" 2>/dev/null || true)"

    if grep -qi 'rate.limit\|rate_limit\|too many requests\|429' <<< "$stderr_content" 2>/dev/null; then
      printf 'rate_limited'
      return 0
    fi

    if grep -qi 'auth\|unauthorized\|401\|403\|forbidden\|token.*expired\|invalid.*key\|api.*key' <<< "$stderr_content" 2>/dev/null; then
      printf 'auth_expired'
      return 0
    fi

    if grep -qi 'network\|connection\|dns\|resolve\|ECONNREFUSED\|ETIMEDOUT\|socket\|unreachable' <<< "$stderr_content" 2>/dev/null; then
      printf 'network_error'
      return 0
    fi

    if grep -qi 'context.*too.*large\|token.*limit\|context.*length\|max.*tokens\|too.*long\|exceeds.*limit' <<< "$stderr_content" 2>/dev/null; then
      printf 'context_too_large'
      return 0
    fi
  fi

  # Fallback
  printf 'tool_crash'
}

# ---------------------------------------------------------------------------
# create_worktree()
#   Creates a git worktree for an external tool run.
#   Usage: create_worktree <repo_root> <tool_name> <task_id> <base_dir>
#   Creates worktree at <base_dir>/ext-<tool>-<task_id> on branch
#   external/<tool>/<task_id>. Cleans up stale worktrees/branches first.
#   Prints the worktree path.
# ---------------------------------------------------------------------------
create_worktree() {
  local repo_root="${1:?create_worktree: repo_root required}"
  local tool_name="${2:?create_worktree: tool_name required}"
  local task_id="${3:?create_worktree: task_id required}"
  local base_dir="${4:?create_worktree: base_dir required}"

  local worktree_path="${base_dir}/ext-${tool_name}-${task_id}"
  local branch_name="external/${tool_name}/${task_id}"

  # Clean up stale worktree if it exists
  if [[ -d "$worktree_path" ]]; then
    git -C "$repo_root" worktree remove --force "$worktree_path" >/dev/null 2>&1 || true
  fi

  # Clean up stale branch if it exists
  if git -C "$repo_root" show-ref --verify --quiet "refs/heads/${branch_name}" 2>/dev/null; then
    git -C "$repo_root" branch -D "$branch_name" >/dev/null 2>&1 || true
  fi

  # Prune stale worktree metadata
  git -C "$repo_root" worktree prune >/dev/null 2>&1 || true

  # Create the base directory if needed
  mkdir -p "$base_dir"

  # Create new worktree with a new branch from HEAD
  git -C "$repo_root" worktree add -b "$branch_name" "$worktree_path" HEAD >/dev/null 2>&1

  printf '%s' "$worktree_path"
}

# ---------------------------------------------------------------------------
# cleanup_worktree()
#   Removes a worktree and optionally its branch.
#   Usage: cleanup_worktree <repo_root> <worktree_path> [--keep-branch]
# ---------------------------------------------------------------------------
cleanup_worktree() {
  local repo_root="${1:?cleanup_worktree: repo_root required}"
  local worktree_path="${2:?cleanup_worktree: worktree_path required}"
  local keep_branch="${3:-}"

  # Get the branch name before removing the worktree
  local branch_name=""
  if [[ -d "$worktree_path" ]]; then
    branch_name="$(git -C "$worktree_path" rev-parse --abbrev-ref HEAD 2>/dev/null || true)"
  fi

  # Remove the worktree
  git -C "$repo_root" worktree remove --force "$worktree_path" >/dev/null 2>&1 || true
  git -C "$repo_root" worktree prune >/dev/null 2>&1 || true

  # Remove the branch unless --keep-branch was specified
  if [[ "$keep_branch" != "--keep-branch" && -n "$branch_name" && "$branch_name" != "HEAD" ]]; then
    git -C "$repo_root" branch -D "$branch_name" >/dev/null 2>&1 || true
  fi
}

# ---------------------------------------------------------------------------
# verify_scope()
#   Checks all changed files are within context_dir. Reverts out-of-scope changes.
#   Usage: verify_scope <worktree_path> [context_dir]
#   Returns 0 if all changes in scope, 1 if violations found (and reverted).
# ---------------------------------------------------------------------------
verify_scope() {
  local worktree_path="${1:?verify_scope: worktree_path required}"
  local context_dir="${2:-}"

  # If no context_dir specified, everything is in scope
  if [[ -z "$context_dir" ]]; then
    return 0
  fi

  # Normalize context_dir: strip trailing slash, make relative to worktree
  context_dir="${context_dir%/}"

  local violations_found=0
  local changed_files
  changed_files="$(git -C "$worktree_path" diff --name-only HEAD 2>/dev/null || true)"

  if [[ -z "$changed_files" ]]; then
    return 0
  fi

  while IFS= read -r file; do
    [[ -z "$file" ]] && continue
    # Check if the file path starts with the context_dir prefix
    if [[ "$file" != "${context_dir}"* && "$file" != "${context_dir}/"* ]]; then
      # Out of scope — revert this file
      git -C "$worktree_path" checkout HEAD -- "$file" 2>/dev/null || true
      violations_found=1
    fi
  done <<< "$changed_files"

  return "$violations_found"
}

# ---------------------------------------------------------------------------
# get_diff_stats()
#   Returns JSON {"additions": N, "deletions": N} from git diff.
#   Usage: get_diff_stats <worktree_path>
# ---------------------------------------------------------------------------
get_diff_stats() {
  local worktree_path="${1:?get_diff_stats: worktree_path required}"

  local additions=0
  local deletions=0

  if [[ -d "$worktree_path" ]]; then
    local stat_line
    stat_line="$(git -C "$worktree_path" diff --stat HEAD 2>/dev/null | tail -1 || true)"

    if [[ -n "$stat_line" ]]; then
      # Extract insertions and deletions from summary line like:
      #  3 files changed, 10 insertions(+), 5 deletions(-)
      additions="$(printf '%s' "$stat_line" | grep -o '[0-9]* insertion' | grep -o '[0-9]*' || printf '0')"
      deletions="$(printf '%s' "$stat_line" | grep -o '[0-9]* deletion' | grep -o '[0-9]*' || printf '0')"
    fi
  fi

  printf '{"additions": %d, "deletions": %d}' "${additions:-0}" "${deletions:-0}"
}

# ---------------------------------------------------------------------------
# get_changed_files()
#   Returns a JSON array of changed file paths.
#   Usage: get_changed_files <worktree_path>
# ---------------------------------------------------------------------------
get_changed_files() {
  local worktree_path="${1:?get_changed_files: worktree_path required}"

  if [[ ! -d "$worktree_path" ]]; then
    printf '[]'
    return 0
  fi

  local files
  files="$(git -C "$worktree_path" diff --name-only HEAD 2>/dev/null || true)"

  if [[ -z "$files" ]]; then
    printf '[]'
    return 0
  fi

  # Build JSON array using jq if available, otherwise manually
  if command -v jq >/dev/null 2>&1; then
    printf '%s' "$files" | jq -R -s 'split("\n") | map(select(length > 0))'
  else
    local json="["
    local first=true
    while IFS= read -r f; do
      [[ -z "$f" ]] && continue
      if [[ "$first" == "true" ]]; then
        first=false
      else
        json+=","
      fi
      # Escape backslashes and double quotes for JSON
      f="${f//\\/\\\\}"
      f="${f//\"/\\\"}"
      json+="\"${f}\""
    done <<< "$files"
    json+="]"
    printf '%s' "$json"
  fi
}

# ---------------------------------------------------------------------------
# extract_cost_codex()
#   Parse Codex JSONL output for input_tokens/output_tokens.
#   Usage: extract_cost_codex <jsonl_file>
#   Returns JSON object: {"input_tokens": N, "output_tokens": N}
# ---------------------------------------------------------------------------
extract_cost_codex() {
  local jsonl_file="${1:-}"

  if [[ -z "$jsonl_file" || ! -f "$jsonl_file" ]]; then
    printf '{"input_tokens": 0, "output_tokens": 0}'
    return 0
  fi

  if ! command -v jq >/dev/null 2>&1; then
    printf '{"input_tokens": 0, "output_tokens": 0}'
    return 0
  fi

  # Codex JSONL may contain usage lines with input_tokens and output_tokens
  local input_tokens=0
  local output_tokens=0

  # Sum up all usage entries from the JSONL stream
  local usage
  usage="$(jq -s '
    [ .[] | select(.usage != null) | .usage ] |
    if length > 0 then
      { input_tokens: (map(.input_tokens // 0) | add),
        output_tokens: (map(.output_tokens // 0) | add) }
    else
      { input_tokens: 0, output_tokens: 0 }
    end
  ' "$jsonl_file" 2>/dev/null || printf '{"input_tokens": 0, "output_tokens": 0}')"

  printf '%s' "$usage"
}

# ---------------------------------------------------------------------------
# extract_cost_gemini()
#   Parse Gemini JSON output for token counts.
#   Usage: extract_cost_gemini <json_file>
#   Returns JSON object: {"input_tokens": N, "output_tokens": N}
# ---------------------------------------------------------------------------
extract_cost_gemini() {
  local json_file="${1:-}"

  if [[ -z "$json_file" || ! -f "$json_file" ]]; then
    printf '{"input_tokens": 0, "output_tokens": 0}'
    return 0
  fi

  if ! command -v jq >/dev/null 2>&1; then
    printf '{"input_tokens": 0, "output_tokens": 0}'
    return 0
  fi

  # Gemini responses include usageMetadata with promptTokenCount and candidatesTokenCount
  local usage
  usage="$(jq '
    if .usageMetadata then
      { input_tokens: (.usageMetadata.promptTokenCount // 0),
        output_tokens: (.usageMetadata.candidatesTokenCount // 0) }
    elif .usage then
      { input_tokens: (.usage.input_tokens // .usage.prompt_tokens // 0),
        output_tokens: (.usage.output_tokens // .usage.completion_tokens // 0) }
    else
      { input_tokens: 0, output_tokens: 0 }
    end
  ' "$json_file" 2>/dev/null || printf '{"input_tokens": 0, "output_tokens": 0}')"

  printf '%s' "$usage"
}

# ---------------------------------------------------------------------------
# emit_json()
#   Emit structured JSON output to stdout.
#   Usage: emit_json <tool> <command> <model> <attempt> <exit_code> \
#            <branch> <git_sha> <files_changed_json> <diff_stats_json> \
#            <duration_seconds> <cost_json> <raw_log_file> \
#            [error_type]
#   All fields from the output schema are included.
# ---------------------------------------------------------------------------
emit_json() {
  local tool="${1:-}"
  local command="${2:-}"
  local model="${3:-}"
  local attempt="${4:-1}"
  local exit_code="${5:-0}"
  local branch="${6:-}"
  local git_sha="${7:-}"
  local files_changed="${8:-[]}"
  local diff_stats="${9:-}"
  local duration_seconds="${10:-0}"
  local cost="${11:-}"
  local raw_log_file="${12:-}"
  local error_type="${13:-}"

  # Apply JSON defaults outside of parameter expansion to avoid brace conflicts
  local _default_diff_stats='{"additions": 0, "deletions": 0}'
  local _default_cost='{"input_tokens": 0, "output_tokens": 0}'
  diff_stats="${diff_stats:-$_default_diff_stats}"
  cost="${cost:-$_default_cost}"

  # Read raw log content if file exists
  local raw_log=""
  if [[ -n "$raw_log_file" && -f "$raw_log_file" ]]; then
    raw_log="$(cat "$raw_log_file" 2>/dev/null || true)"
  fi

  if command -v jq >/dev/null 2>&1; then
    jq -n \
      --arg tool "$tool" \
      --arg command "$command" \
      --arg model "$model" \
      --argjson attempt "$attempt" \
      --argjson exit_code "$exit_code" \
      --arg branch "$branch" \
      --arg git_sha "$git_sha" \
      --argjson files_changed "$files_changed" \
      --argjson diff_stats "$diff_stats" \
      --argjson duration_seconds "$duration_seconds" \
      --argjson cost "$cost" \
      --arg raw_log "$raw_log" \
      --arg error_type "$error_type" \
      --arg schema_version "$SCHEMA_VERSION" \
      '{
        schema_version: $schema_version,
        tool: $tool,
        command: $command,
        model: $model,
        attempt: $attempt,
        exit_code: $exit_code,
        branch: $branch,
        git_sha: $git_sha,
        files_changed: $files_changed,
        diff_stats: $diff_stats,
        duration_seconds: $duration_seconds,
        cost: $cost,
        raw_log: $raw_log,
        error_type: (if $error_type == "" then null else $error_type end)
      }'
  else
    # Fallback without jq — produce JSON manually
    # Escape raw_log for JSON (basic escaping)
    raw_log="${raw_log//\\/\\\\}"
    raw_log="${raw_log//\"/\\\"}"
    raw_log="${raw_log//$'\n'/\\n}"
    raw_log="${raw_log//$'\t'/\\t}"

    local error_type_json="null"
    if [[ -n "$error_type" ]]; then
      error_type_json="\"${error_type}\""
    fi

    cat <<ENDJSON
{
  "schema_version": "${SCHEMA_VERSION}",
  "tool": "${tool}",
  "command": "${command}",
  "model": "${model}",
  "attempt": ${attempt},
  "exit_code": ${exit_code},
  "branch": "${branch}",
  "git_sha": "${git_sha}",
  "files_changed": ${files_changed},
  "diff_stats": ${diff_stats},
  "duration_seconds": ${duration_seconds},
  "cost": ${cost},
  "raw_log": "${raw_log}",
  "error_type": ${error_type_json}
}
ENDJSON
  fi
}

# ---------------------------------------------------------------------------
# emit_error()
#   Convenience wrapper for error JSON output.
#   Usage: emit_error <tool> <command> <model> <attempt> <exit_code> \
#            <stderr_file> <duration_seconds> [raw_log_file] [error_type]
#   An explicit error_type (the new adapters classify from their own JSON) wins over
#   classify_error; without it the classification is unchanged.
# ---------------------------------------------------------------------------
emit_error() {
  local tool="${1:-}"
  local command="${2:-}"
  local model="${3:-}"
  local attempt="${4:-1}"
  local exit_code="${5:-1}"
  local stderr_file="${6:-}"
  local duration_seconds="${7:-0}"
  local raw_log_file="${8:-}"
  local error_type="${9:-}"

  if [[ -z "$error_type" ]]; then
    error_type="$(classify_error "$exit_code" "$stderr_file")"
  fi

  emit_json \
    "$tool" \
    "$command" \
    "$model" \
    "$attempt" \
    "$exit_code" \
    "" \
    "" \
    "[]" \
    '{"additions": 0, "deletions": 0}' \
    "$duration_seconds" \
    '{"input_tokens": 0, "output_tokens": 0}' \
    "$raw_log_file" \
    "$error_type"
}

# ---------------------------------------------------------------------------
# envelope_extend()
#   Adds the optional run-envelope keys to an emit_json object by a jq merge, so today's keys
#   and their order stay as they are.
#   Usage: envelope_extend <json> [--warnings <json-array>] [--message <str>] [--verdict <json>]
#   Only the given, non-empty values are added (an empty string, "[]" and "null" add nothing),
#   in the order warnings, message, verdict. With nothing to add the input is printed unchanged.
#   Returns 1 and prints nothing when <json> is not an object, --warnings is not an array of
#   strings or --verdict is not an object; returns 2 on a usage error. Requires jq.
# ---------------------------------------------------------------------------
envelope_extend() {
  local json="${1-}"
  shift || true
  local warnings="" message="" verdict="" out=""
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --warnings)
        if [[ $# -lt 2 ]]; then return 2; fi
        warnings="$2"
        shift 2
        ;;
      --message)
        if [[ $# -lt 2 ]]; then return 2; fi
        message="$2"
        shift 2
        ;;
      --verdict)
        if [[ $# -lt 2 ]]; then return 2; fi
        verdict="$2"
        shift 2
        ;;
      *)
        return 2
        ;;
    esac
  done
  if [[ "$warnings" == "[]" || "$warnings" == "null" ]]; then warnings=""; fi
  if [[ "$verdict" == "null" ]]; then verdict=""; fi
  if [[ -z "$warnings" && -z "$message" && -z "$verdict" ]]; then
    printf '%s' "$json" | jq -e 'type == "object"' >/dev/null 2>&1 || return 1
    printf '%s\n' "$json"
    return 0
  fi
  out="$(printf '%s' "$json" | jq \
    --arg warnings "${warnings:-null}" \
    --arg message "$message" \
    --arg verdict "${verdict:-null}" '
      ($warnings | fromjson) as $w
      | ($verdict | fromjson) as $v
      | if type != "object" then error("the envelope is not an object") else . end
      | if $w != null and (($w | type) != "array" or ($w | all(type == "string") | not))
        then error("warnings is not an array of strings") else . end
      | if $v != null and ($v | type) != "object" then error("verdict is not an object") else . end
      | (if $w != null and ($w | length) > 0 then . + {warnings: $w} else . end)
      | (if $message != "" then . + {message: $message} else . end)
      | (if $v != null then . + {verdict: $v} else . end)' 2>/dev/null)" || return 1
  if [[ -z "$out" ]]; then return 1; fi
  printf '%s\n' "$out"
}

# ---------------------------------------------------------------------------
# emit_refusal()
#   A run the adapter refuses before calling its CLI: the error envelope (exit_code 1) with
#   the optional "message" key and any collected warnings, logged and printed. The caller
#   returns 1.
#   Usage: emit_refusal <tool> <command> <model> <attempt> <error_type> <message>
# ---------------------------------------------------------------------------
emit_refusal() {
  local tool="${1:-}"
  local command="${2:-}"
  local model="${3:-}"
  local attempt="${4:-1}"
  local error_type="${5:?emit_refusal: error_type required}"
  local message="${6:-}"
  local json

  json="$(emit_json "$tool" "$command" "$model" "$attempt" 1 "" "" "[]" "" 0 "" "" "$error_type")"
  if command -v jq >/dev/null 2>&1; then
    json="$(envelope_extend "$json" --warnings "$(warnings_json)" --message "$message")"
  else
    printf '%s: %s\n' "$error_type" "$message" >&2
  fi
  log_session "$json"
  printf '%s\n' "$json"
}

# ---------------------------------------------------------------------------
# Session logs. Prompts and output can hold source code, so the log directory is private:
# mode 700, set on EVERY call (a directory an older metaswarm left at 755 is tightened by the
# first write), and every file in it is written under umask 077 and set to 600. The work runs
# in a subshell, so the caller's umask is left alone.
#
# log_session <json_string>
#   Appends a structured JSONL entry to ~/.claude/sessions/external-tools.jsonl. The JSON
#   string is the output from emit_json or emit_error; a timestamp is added. A raw_log longer
#   than RAW_LOG_CAP_BYTES (65,536) is cut to that many bytes in the entry and marked
#   "raw_log_truncated": true; the per-run raw file keeps the full output.
#
# save_raw_log <src> <session_id> <ext>
#   Copies a run's raw output to $LOG_DIR/<session_id>.<ext> (mode 600) and prints that path.
#   A missing <src> copies nothing and still prints the path, as the adapters did before.
# ---------------------------------------------------------------------------
private_log_dir() {
  (
    umask 077
    mkdir -p "$LOG_DIR" && chmod 700 "$LOG_DIR"
  ) 2>/dev/null
}

log_session() {
  local json_string="${1:?log_session: json_string required}"
  local log_file="${LOG_DIR}/external-tools.jsonl"
  local entry=""

  if command -v jq >/dev/null 2>&1; then
    # Add the timestamp and cap raw_log. The cap counts bytes: cut to that many characters
    # first, then drop characters from the end while multi-byte text is still over it.
    entry="$(printf '%s' "$json_string" | jq -c --argjson cap "$RAW_LOG_CAP_BYTES" '
      def cap_bytes($n):
        if utf8bytelength <= $n then .
        else .[0:$n]
          | until(utf8bytelength <= $n;
              .[0:(length - ((((utf8bytelength - $n) + 3) / 4) | floor | if . < 1 then 1 else . end))])
        end;
      (if (.raw_log | type) == "string" and (.raw_log | utf8bytelength) > $cap
       then (.raw_log |= cap_bytes($cap)) | .raw_log_truncated = true
       else . end)
      | . + {timestamp: (now | todate)}' 2>/dev/null)" || entry=""
  fi
  if [[ -z "$entry" ]]; then
    # Without jq, or for a string that is not a JSON object: one line, as before.
    entry="$(printf '%s' "$json_string" | tr '\n' ' ' | tr -s ' ')"
  fi

  # Best-effort: a sandbox or read-only HOME must not fail the run (the warning was added once,
  # when _common.sh was sourced; see probe_log_dir).
  private_log_dir || return 0
  (
    umask 077
    : >>"$log_file"
    chmod 600 "$log_file"
    printf '%s\n' "$entry" >>"$log_file"
  ) 2>/dev/null || true
  return 0
}

save_raw_log() {
  local src="${1:-}"
  local session_id="${2:?save_raw_log: session_id required}"
  local ext="${3:?save_raw_log: ext required}"
  case "${session_id}${ext}" in
    */* | *..*)
      printf 'save_raw_log: the session id and extension must not hold a path\n' >&2
      return 2
      ;;
  esac
  local dest="${LOG_DIR}/${session_id}.${ext}"
  # Print the copy when it was made; otherwise print the source so the caller's envelope
  # still carries the output (the log dir may be unwritable in a sandbox).
  if private_log_dir && [[ -n "$src" && -f "$src" ]]; then
    if (
      umask 077
      cp "$src" "$dest" && chmod 600 "$dest"
    ) 2>/dev/null; then
      printf '%s' "$dest"
      return 0
    fi
  fi
  if [[ -n "$src" && -f "$src" ]]; then
    printf '%s' "$src"
  else
    printf '%s' "$dest"
  fi
}

# ---------------------------------------------------------------------------
# Implement scope check against the pre-run base (design Part 1). Used by the new adapters;
# codex.sh and gemini.sh keep verify_scope (their defect is ms-3jw).
#
# xt_git <worktree> <git args...>
#   git in the worktree with the two settings a planted hook or fsmonitor would need turned
#   off, and without the inherited variables that point git at another repository or index.
# ---------------------------------------------------------------------------
xt_git() {
  local wt="${1:?xt_git: worktree required}"
  shift
  env -u GIT_DIR -u GIT_WORK_TREE -u GIT_INDEX_FILE -u GIT_COMMON_DIR -u GIT_OBJECT_DIRECTORY \
    -u GIT_ALTERNATE_OBJECT_DIRECTORIES -u GIT_NAMESPACE \
    git -C "$wt" -c core.hooksPath=/dev/null -c core.fsmonitor=false "$@"
}

# _xt_scope_result <ok> <violation> <reverted, one per line> <deleted, one per line> [<harmless>]
# <harmless> "true" adds "harmless_config_change": true (see base_scope_check).
_xt_scope_result() {
  jq -cn --arg ok "$1" --arg violation "$2" --arg reverted "$3" --arg deleted "$4" --arg harmless "${5:-}" '
    def lines: split("\n") | map(select(length > 0));
    {ok: ($ok == "true"), violation: $violation, reverted: ($reverted | lines), deleted: ($deleted | lines)}
    + (if $harmless == "true" then {harmless_config_change: true} else {} end)'
}

# HARMLESS_CONFIG_WARNING: the one warning an implement run carries when base_scope_check
# reports "harmless_config_change" (#145).
# shellcheck disable=SC2034  # read by the adapters that source this file
HARMLESS_CONFIG_WARNING="git config changed during the run, only in harmless keys (branch tracking or description, or an added fetch refspec), most likely written by git in another worktree of this repository; the run was kept"

# _xt_in_scope <path> <context_dir> [strict]: 0 when the path may change. An empty context dir
# puts the whole tree in scope. .beads/ is never reverted or deleted (uncommitted changes);
# with "strict" (the agent's own commits) it gets no such pass.
_xt_in_scope() {
  local path="$1" ctx="$2" strict="${3:-}"
  if [[ -z "$ctx" ]]; then return 0; fi
  if [[ "$path" == "$ctx" || "$path" == "$ctx"/* ]]; then return 0; fi
  if [[ -z "$strict" && ( "$path" == ".beads" || "$path" == .beads/* ) ]]; then return 0; fi
  return 1
}

# _xt_symlink_parent <worktree> <path>: 0 when a parent directory of the path is a symlink.
_xt_symlink_parent() {
  local cur="$1" rest="$2" part
  while [[ "$rest" == */* ]]; do
    part="${rest%%/*}"
    rest="${rest#*/}"
    cur="$cur/$part"
    if [[ -n "$rest" && -L "$cur" ]]; then return 0; fi
  done
  return 1
}

# _xt_name_list <names> <limit>: at most <limit> names (each cut to 120 characters) for a message.
_xt_name_list() {
  local names="$1" limit="$2" n=0 out="" line total=0
  while IFS= read -r line; do
    [[ -n "$line" ]] || continue
    total=$((total + 1))
    if [[ "$n" -lt "$limit" ]]; then
      out+="${out:+, }${line:0:120}"
      n=$((n + 1))
    fi
  done <<< "$names"
  if [[ "$total" -gt "$n" ]]; then out+=" and $((total - n)) more"; fi
  printf '%s' "$out"
}

# ---------------------------------------------------------------------------
# base_scope_check <worktree> <base_sha> <base_line> <context_dir>
#   Prints one JSON line {"ok":bool,"violation":"<summary or empty>","reverted":[...],
#   "deleted":[...]} and returns 0. With "ok": true the object also holds
#   "harmless_config_change": true when the compare reported git_meta_benign_changed (#145: only
#   allow-listed keys of the shared .git/config changed, such as branch tracking written by git
#   in another worktree; metaswarm-snapshot.sh lists them). The run is kept and the adapter adds
#   one warning (HARMLESS_CONFIG_WARNING). Any other .git/config or hooks change is still
#   git_meta_changed. ONLY "ok": true means the run stayed in scope; any other
#   outcome (ok false, no output, a non-zero return) is a scope violation for the caller, which
#   then discards the worktree (scope_violation_cleanup) and commits nothing.
#
#   <base_sha> and <base_line> are the commit and the metaswarm-snapshot.sh line the adapter
#   recorded before the run. The check runs `metaswarm-snapshot.sh -C <worktree> --compare
#   <base_line> --json` and decides from its JSON fields, never from the prose summary:
#     - git_meta_changed  -> violation, and no git command is run in the repository at all
#       (a planted hook, hooksPath or fsmonitor would run in it); the violation text says
#       "inspect .git/config and .git/hooks before running git in this repo";
#     - branch_changed    -> violation;
#     - HEAD is not <base_sha> or a descendant of it -> violation;
#     - a commit in <base_sha>..HEAD touches a path outside <context_dir> -> violation.
#   The compare's exit 2 (could not check) is retried once against the same line; a second 2,
#   any other exit code, a missing snapshot tool or JSON without the three boolean fields is the
#   violation "change check failed".
#   Otherwise the uncommitted out-of-scope changes are undone: tracked files are restored from
#   <base_sha> (listed in "reverted"), untracked files that are not ignored are deleted (listed
#   in "deleted"). .beads/ is left alone. An empty <context_dir> puts the whole tree in scope.
#   An out-of-scope untracked directory that git lists whole (a nested repository) is never
#   deleted recursively: it is a violation. If anything out of scope is still there after the
#   undo, that is a violation too.
# ---------------------------------------------------------------------------
base_scope_check() {
  local wt="${1:?base_scope_check: worktree required}"
  local base="${2:?base_scope_check: base_sha required}"
  local base_line="${3:?base_scope_check: base_line required}"
  local ctx="${4:-}"
  local snap="" out="" rc=0 tries=0 flags="" reverted="" deleted="" bad="" p="" tmp="" wt_phys="" harmless=""
  local nl=$'\n'

  # Normalise the context dir to a path relative to the worktree, with no ./, no trailing /.
  if [[ "$ctx" == /* ]]; then
    wt_phys="$(cd -P "$wt" 2>/dev/null && pwd -P)" || wt_phys=""
    if [[ "$ctx" == "${wt%/}" || "$ctx" == "${wt%/}/" || ( -n "$wt_phys" && "$ctx" == "$wt_phys" ) ]]; then
      ctx=""
    elif [[ "$ctx" == "${wt%/}"/* ]]; then
      ctx="${ctx#"${wt%/}"/}"
    elif [[ -n "$wt_phys" && "$ctx" == "$wt_phys"/* ]]; then
      ctx="${ctx#"$wt_phys"/}"
    else
      _xt_scope_result false "the context dir is not inside the worktree" "" ""
      return 0
    fi
  fi
  while [[ "$ctx" == ./* ]]; do ctx="${ctx#./}"; done
  while [[ "$ctx" == */ ]]; do ctx="${ctx%/}"; done
  if [[ "$ctx" == "." ]]; then ctx=""; fi
  if [[ -n "$ctx" ]]; then
    case "/$ctx/" in
      */../* | */./* | *//* | *"$nl"*)
        _xt_scope_result false "the context dir is not a plain path inside the worktree" "" ""
        return 0
        ;;
    esac
  fi

  # The change check. Only its JSON fields decide.
  snap="$(find_ms_bin metaswarm-snapshot.sh)"
  if [[ -z "$snap" ]]; then
    _xt_scope_result false "change check failed: metaswarm-snapshot.sh not found" "" ""
    return 0
  fi
  while :; do
    rc=0
    out="$(bash "$snap" -C "$wt" --compare "$base_line" --json 2>/dev/null </dev/null)" || rc=$?
    tries=$((tries + 1))
    if [[ "$rc" -ne 2 || "$tries" -ge 2 ]]; then break; fi
  done
  # Advisory only (it never decides ok): the literal boolean true, anything else is "no".
  if [[ "$rc" -eq 0 || "$rc" -eq 1 ]]; then
    harmless="$(printf '%s' "$out" | jq -r 'if type == "object" and .git_meta_benign_changed == true then "true" else "" end' 2>/dev/null)" || harmless=""
  fi
  if [[ "$rc" -eq 0 ]]; then
    _xt_scope_result true "" "" "" "$harmless"
    return 0
  fi
  if [[ "$rc" -eq 2 ]]; then
    _xt_scope_result false "change check failed: metaswarm-snapshot.sh could not compare the worktree with the pre-run snapshot (tried twice)" "" ""
    return 0
  fi
  if [[ "$rc" -ne 1 ]]; then
    _xt_scope_result false "change check failed: metaswarm-snapshot.sh exited $rc" "" ""
    return 0
  fi
  flags="$(printf '%s' "$out" | jq -r '
    if type == "object" and ([.git_meta_changed, .branch_changed, .head_moved] | all(type == "boolean"))
    then "\(.git_meta_changed) \(.branch_changed) \(.head_moved)"
    else error("not the documented shape") end' 2>/dev/null)" || flags=""
  case "$flags" in
    "true "*)
      # Nothing below may run: git in this repository would use the changed config or hooks.
      _xt_scope_result false ".git/config or .git/hooks changed during the run; inspect .git/config and .git/hooks before running git in this repo" "" ""
      return 0
      ;;
    "false true "*)
      _xt_scope_result false "the branch changed during the run" "" ""
      return 0
      ;;
    "false false true" | "false false false") ;;
    *)
      _xt_scope_result false "change check failed: metaswarm-snapshot.sh did not print the documented JSON" "" ""
      return 0
      ;;
  esac

  # HEAD must be the base or a descendant of it (checked whatever head_moved says, so a base
  # that does not match the snapshot line is caught too).
  if ! xt_git "$wt" cat-file -e "${base}^{commit}" 2>/dev/null ||
    ! xt_git "$wt" merge-base --is-ancestor "$base" HEAD 2>/dev/null; then
    _xt_scope_result false "HEAD is not the pre-run base commit or a descendant of it" "" ""
    return 0
  fi

  tmp="$(mktemp -t "xt-scope-XXXXXX")"

  # Commits the agent made itself: every path any of them touches must be in scope.
  if [[ -n "$ctx" ]]; then
    if ! xt_git "$wt" log --format= --name-only --no-renames -m -z "${base}..HEAD" >"$tmp" 2>/dev/null; then
      rm -f "$tmp"
      _xt_scope_result false "change check failed: could not list the commits made during the run" "" ""
      return 0
    fi
    bad=""
    while IFS= read -r -d '' p; do
      while [[ "$p" == "$nl"* ]]; do p="${p#"$nl"}"; done
      [[ -n "$p" ]] || continue
      if ! _xt_in_scope "$p" "$ctx" strict; then
        case "$nl$bad" in *"$nl${p//$nl/?}$nl"*) ;; *) bad+="${p//$nl/?}$nl" ;; esac
      fi
    done <"$tmp"
    if [[ -n "$bad" ]]; then
      rm -f "$tmp"
      _xt_scope_result false "a commit made during the run touches files outside ${ctx}: $(_xt_name_list "$bad" 5)" "" ""
      return 0
    fi
  fi

  # Uncommitted tracked changes against the base: restore what is out of scope.
  if ! xt_git "$wt" diff --name-only --no-renames -z "$base" -- >"$tmp" 2>/dev/null; then
    rm -f "$tmp"
    _xt_scope_result false "change check failed: could not list the changed files" "" ""
    return 0
  fi
  while IFS= read -r -d '' p; do
    [[ -n "$p" ]] || continue
    if _xt_in_scope "$p" "$ctx"; then continue; fi
    if [[ "$p" == *"$nl"* ]]; then
      rm -f "$tmp"
      _xt_scope_result false "an out-of-scope file name holds a newline; it was not restored" "$reverted" "$deleted"
      return 0
    fi
    if xt_git "$wt" cat-file -e "${base}:${p}" 2>/dev/null; then
      if ! xt_git "$wt" --literal-pathspecs checkout -q "$base" -- "$p" >/dev/null 2>&1; then
        rm -f "$tmp"
        _xt_scope_result false "an out-of-scope file could not be restored from the base: ${p:0:120}" "$reverted" "$deleted"
        return 0
      fi
      reverted+="$p$nl"
    else
      # Not in the base: take it out of the index; the untracked pass below deletes the file.
      if ! xt_git "$wt" --literal-pathspecs rm -q -f --cached -- "$p" >/dev/null 2>&1; then
        rm -f "$tmp"
        _xt_scope_result false "an out-of-scope file could not be unstaged: ${p:0:120}" "$reverted" "$deleted"
        return 0
      fi
    fi
  done <"$tmp"

  # Untracked files that are not ignored: delete what is out of scope, one file at a time.
  if ! xt_git "$wt" ls-files --others --exclude-standard -z >"$tmp" 2>/dev/null; then
    rm -f "$tmp"
    _xt_scope_result false "change check failed: could not list the untracked files" "$reverted" "$deleted"
    return 0
  fi
  while IFS= read -r -d '' p; do
    [[ -n "$p" ]] || continue
    if _xt_in_scope "$p" "$ctx"; then continue; fi
    if [[ "$p" == *"$nl"* || "$p" == */ ]] || _xt_symlink_parent "${wt%/}" "$p"; then
      rm -f "$tmp"
      _xt_scope_result false "an out-of-scope untracked path could not be deleted safely (a nested repository, a symlinked directory or a name with a newline)" "$reverted" "$deleted"
      return 0
    fi
    rm -f -- "${wt%/}/${p}" 2>/dev/null || true
    deleted+="$p$nl"
  done <"$tmp"

  # Prove it: nothing out of scope may be left, tracked or untracked.
  bad=""
  if xt_git "$wt" diff --name-only --no-renames -z "$base" -- >"$tmp" 2>/dev/null; then
    while IFS= read -r -d '' p; do
      [[ -n "$p" ]] || continue
      if ! _xt_in_scope "$p" "$ctx"; then bad+="${p//$nl/?}$nl"; fi
    done <"$tmp"
  else
    bad="(the changed files could not be listed)$nl"
  fi
  if xt_git "$wt" ls-files --others --exclude-standard -z >"$tmp" 2>/dev/null; then
    while IFS= read -r -d '' p; do
      [[ -n "$p" ]] || continue
      if ! _xt_in_scope "$p" "$ctx"; then bad+="${p//$nl/?}$nl"; fi
    done <"$tmp"
  else
    bad+="(the untracked files could not be listed)$nl"
  fi
  rm -f "$tmp"
  if [[ -n "$bad" ]]; then
    _xt_scope_result false "out-of-scope changes could not be undone: $(_xt_name_list "$bad" 5)" "$reverted" "$deleted"
    return 0
  fi

  _xt_scope_result true "" "$reverted" "$deleted" "$harmless"
}

# ---------------------------------------------------------------------------
# commit_adapter_changes <worktree> <author> <message>
#   Stages everything except .beads/ and commits it, only when something is staged. Runs git
#   with core.hooksPath=/dev/null and core.fsmonitor=false, so no hook (planted or not) runs in
#   the adapter's own commit. Call it only after base_scope_check said ok. <author> is
#   "Name <email>"; when git has no committer identity it is also the committer of this commit.
#   Returns 0 when there was nothing to commit or the commit was made, 1 on a git failure.
# ---------------------------------------------------------------------------
commit_adapter_changes() {
  local wt="${1:?commit_adapter_changes: worktree required}"
  local author="${2:?commit_adapter_changes: author required}"
  local message="${3:?commit_adapter_changes: message required}"
  local rc=0

  xt_git "$wt" add -A -- ':(top)' ':(top,exclude).beads' >/dev/null || return 1
  # Anything the agent staged under .beads/ itself is unstaged again (nothing to unstage is fine).
  xt_git "$wt" --literal-pathspecs reset -q -- .beads >/dev/null 2>&1 || true
  xt_git "$wt" diff --cached --quiet || rc=$?
  if [[ "$rc" -eq 0 ]]; then return 0; fi
  if [[ "$rc" -ne 1 ]]; then return 1; fi
  # --author sets only the author; git still needs a committer. With no identity anywhere (CI,
  # containers, a sandboxed HOME) that commit fails, so the tool's own identity is passed for
  # this one commit (never written to any config). A configured identity stays the committer.
  local ident=()
  if ! xt_git "$wt" var GIT_COMMITTER_IDENT >/dev/null 2>&1; then
    local a_name="${author%% <*}" a_email="${author##*<}"
    a_email="${a_email%>}"
    ident=(-c "user.name=$a_name" -c "user.email=$a_email")
  fi
  xt_git "$wt" ${ident[@]+"${ident[@]}"} commit -q --author="$author" -m "$message" >/dev/null || return 1
}

# ---------------------------------------------------------------------------
# changed_files_since <worktree> <base> / diff_stats_since <worktree> <base>
#   The same JSON shapes as get_changed_files / get_diff_stats, over <base>..HEAD (what the run
#   committed, by the agent or by the adapter). Return 1 and print nothing when git fails, so a
#   bad base is never reported as "no files changed".
# ---------------------------------------------------------------------------
changed_files_since() {
  local wt="${1:?changed_files_since: worktree required}"
  local base="${2:?changed_files_since: base required}"
  local tmp names="" p nl=$'\n'
  tmp="$(mktemp -t "xt-files-XXXXXX")"
  if ! xt_git "$wt" diff --name-only --no-renames -z "$base" HEAD -- >"$tmp" 2>/dev/null; then
    rm -f "$tmp"
    return 1
  fi
  while IFS= read -r -d '' p; do
    [[ -n "$p" ]] || continue
    names+="${p//$nl/?}$nl"
  done <"$tmp"
  rm -f "$tmp"
  printf '%s' "$names" | jq -R -s 'split("\n") | map(select(length > 0))'
}

diff_stats_since() {
  local wt="${1:?diff_stats_since: worktree required}"
  local base="${2:?diff_stats_since: base required}"
  local out
  out="$(xt_git "$wt" diff --numstat --no-renames "$base" HEAD -- 2>/dev/null)" || return 1
  printf '%s\n' "$out" | awk '
    $1 ~ /^[0-9]+$/ { a += $1 }
    $2 ~ /^[0-9]+$/ { d += $2 }
    END { printf "{\"additions\": %d, \"deletions\": %d}", a, d }'
}

# ---------------------------------------------------------------------------
# scope_violation_cleanup <worktree>
#   What an adapter runs after a scope_violation: cleanup_worktree on the adapter worktree, so
#   nothing the run left behind is committed later by accident. The violation may be a changed
#   .git/config or a planted hook, so every git command here runs with core.hooksPath and
#   core.fsmonitor overridden from the environment. Never fails. A <worktree> that is the main
#   checkout cannot be removed and is left as it is.
# ---------------------------------------------------------------------------
scope_violation_cleanup() {
  local wt="${1:?scope_violation_cleanup: worktree required}"
  if [[ ! -d "$wt" ]]; then return 0; fi
  (
    unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY \
      GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_NAMESPACE GIT_CONFIG_PARAMETERS
    export GIT_CONFIG_COUNT=2
    export GIT_CONFIG_KEY_0=core.hooksPath GIT_CONFIG_VALUE_0=/dev/null
    export GIT_CONFIG_KEY_1=core.fsmonitor GIT_CONFIG_VALUE_1=false
    common="$(git -C "$wt" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" || exit 0
    if [[ -z "$common" || "$common" != /* ]]; then exit 0; fi
    # Run from the common git dir itself: it works for every layout (normal, bare, submodule,
    # separate git dir), where its parent is only the main checkout in the normal one.
    cleanup_worktree "$common" "$wt"
  ) || true
  return 0
}

# ---------------------------------------------------------------------------
# probe_log_dir: run logs are best-effort. Under a sandbox that blocks writes to ~/.claude
# (Codex workspace-write) the log writes above are skipped, and this probe, run once in the
# main shell when this file is sourced, adds the one warning the result envelope carries.
# ---------------------------------------------------------------------------
probe_log_dir() {
  if private_log_dir && (umask 077; : >>"${LOG_DIR}/external-tools.jsonl") 2>/dev/null; then
    return 0
  fi
  add_warning "could not write the run log under ~/.claude/sessions (the directory is not writable here); the run continues without a log"
  return 0
}
probe_log_dir
