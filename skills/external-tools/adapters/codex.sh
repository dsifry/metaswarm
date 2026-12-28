#!/bin/bash
# codex.sh — OpenAI Codex CLI adapter for external-tools
#
# Commands:
#   health     Preflight check: binary exists, version, auth status
#   implement  Write code on a worktree branch; Codex runs in its workspace-write sandbox
#              (codex exec -s workspace-write) unless adapters.codex.sandbox_mode in
#              .metaswarm/external-tools.yaml is danger-full-access. Under workspace-write each
#              adapters.codex.writable_dirs entry is passed as --add-dir <dir>.
#   review     Review code changes (read-only sandbox) against a rubric/spec
#
# Both commands send the prompt to `codex exec ... -` on stdin, from a mode-600 file in the
# adapter's private tmp dir: never in argv (a prompt may be large or start with "-"), and so
# that Codex gets EOF even when the caller's own stdin stays open (#148).
#
# Usage:
#   codex.sh health [--role <role>] [--host <host>]
#   codex.sh implement --worktree <path> --prompt-file <path> [--attempt N] [--timeout S] [--context-dir <dir>] [--role <role>] [--host <host>]
#   codex.sh review   --worktree <path> --rubric-file <path> --spec-file <path> [--attempt N] [--timeout S] [--role <role>] [--host <host>]
#
# --host <claude|codex|antigravity|gemini> names the orchestrating CLI (see bin/metaswarm-host.sh).
# Under a host of the same model family (a Codex host) health reports "unavailable" with
# reason "same family as host", and implement/review refuse with error_type "same_family".
# implement/review also refuse with "nested_run" when called from inside an adapter run.

set -euo pipefail

# ---------------------------------------------------------------------------
# Source shared helpers
# ---------------------------------------------------------------------------
source "$(cd "$(dirname "$0")" && pwd)/_common.sh"

# ---------------------------------------------------------------------------
# Constants
# ---------------------------------------------------------------------------
TOOL_NAME="codex"
TOOL_CMD="codex"

# codex_config_model: the top-level `model` from ${CODEX_HOME:-$HOME/.codex}/config.toml
# (only keys before the first [table]; double- or single-quoted), else "codex-default".
# Always returns 0 (safe under set -euo pipefail). Ignores a top-level `profile =` selection.
codex_config_model() {
  local cfg="${CODEX_HOME:-$HOME/.codex}/config.toml" m=""
  if [[ -r "$cfg" ]]; then
    m="$(awk '
      /^[[:space:]]*\[/ { exit }
      /^[[:space:]]*model[[:space:]]*=/ {
        v=$0; sub(/^[[:space:]]*model[[:space:]]*=[[:space:]]*/, "", v)
        if (substr(v,1,1)=="\"") { v=substr(v,2); i=index(v,"\""); if (i) v=substr(v,1,i-1) }
        else if (substr(v,1,1)=="\047") { v=substr(v,2); i=index(v,"\047"); if (i) v=substr(v,1,i-1) }
        else { sub(/[[:space:]]*#.*$/, "", v); sub(/[[:space:]]+$/, "", v) }
        print v; exit
      }' "$cfg" 2>/dev/null)" || m=""
  fi
  printf '%s\n' "${m:-codex-default}"
  return 0
}
DEFAULT_MODEL="$(codex_config_model)"
# env -i drops CODEX_HOME, which also selects the config the model came from; forward it only when set.
codex_home_env=()
if [[ -n "${CODEX_HOME:-}" ]]; then codex_home_env=("CODEX_HOME=$CODEX_HOME"); fi

# ===========================================================================
# health — Preflight check
# ===========================================================================
cmd_health() {
  parse_args "$@"
  local model
  model="$(resolve_model "$TOOL_NAME" "$XT_ROLE")" || return 1
  local status="ready"
  local version="unknown"
  local auth_valid=false
  local reason=""

  # Same model family as the host: this adapter is not a cross-model reviewer here. A lookup
  # that fails leaves health as it was before 0.99.3, with a warning on stderr.
  family_check "$TOOL_NAME"
  print_warnings_stderr
  if [[ "$XT_FAMILY_CHECK" == "same" ]]; then reason="same family as host"; fi

  # Check if codex binary exists
  if ! command -v "$TOOL_CMD" >/dev/null 2>&1; then
    if [[ -n "$reason" ]]; then
      printf '{"tool":"%s","status":"unavailable","version":"not_installed","auth_valid":false,"model":"%s","reason":"%s"}\n' \
        "$TOOL_NAME" "$model" "$reason"
      return 0
    fi
    printf '{"tool":"%s","status":"unavailable","version":"not_installed","auth_valid":false,"model":"%s"}\n' \
      "$TOOL_NAME" "$model"
    return 0
  fi

  # Get version
  version="$("$TOOL_CMD" --version 2>/dev/null || printf 'unknown')"
  # Trim whitespace
  version="$(printf '%s' "$version" | tr -d '\n' | xargs)"

  # Check auth: try `codex login status` first, then fall back to env vars
  if "$TOOL_CMD" login status >/dev/null 2>&1; then
    auth_valid=true
  elif [[ -n "${OPENAI_API_KEY:-}" || -n "${CODEX_API_KEY:-}" ]]; then
    auth_valid=true
  fi

  if [[ "$auth_valid" == "false" ]]; then
    status="unavailable"
  fi
  if [[ -n "$reason" ]]; then
    status="unavailable"
  fi

  # Emit JSON — use jq if available for proper escaping, else manual
  if command -v jq >/dev/null 2>&1; then
    jq -n \
      --arg tool "$TOOL_NAME" \
      --arg status "$status" \
      --arg version "$version" \
      --argjson auth_valid "$auth_valid" \
      --arg model "$model" \
      --arg reason "$reason" \
      '{tool: $tool, status: $status, version: $version, auth_valid: $auth_valid, model: $model}
       + (if $reason == "" then {} else {reason: $reason} end)'
  elif [[ -n "$reason" ]]; then
    printf '{"tool":"%s","status":"%s","version":"%s","auth_valid":%s,"model":"%s","reason":"%s"}\n' \
      "$TOOL_NAME" "$status" "$version" "$auth_valid" "$model" "$reason"
  else
    printf '{"tool":"%s","status":"%s","version":"%s","auth_valid":%s,"model":"%s"}\n' \
      "$TOOL_NAME" "$status" "$version" "$auth_valid" "$model"
  fi
}

# ===========================================================================
# Sandbox configuration (#46): adapters.codex.sandbox_mode and adapters.codex.writable_dirs,
# read through ms_config_value (metaswarm-host.sh config) from the caller's main checkout.
#
#   XT_CODEX_MODE       workspace-write (the default) | danger-full-access
#   XT_CODEX_ADD_DIRS   the extra writable directories, one --add-dir each (workspace-write only)
#
# These warnings go straight to stderr, not through add_warning: print_warnings_stderr has
# already run by then, and the JSON envelope on stdout does not change.
# ===========================================================================
XT_CODEX_MODE="workspace-write"
XT_CODEX_ADD_DIRS=()

# codex_warn_legacy_sandbox: the legacy adapters.codex.sandbox key is not used; when it is set,
# say so. Best-effort: a value that cannot be read is ignored silently. Always returns 0.
codex_warn_legacy_sandbox() {
  local legacy=""
  legacy="$(ms_config_value "adapters.${TOOL_NAME}.sandbox")" || return 0
  if [[ "$legacy" != "null" ]]; then
    printf '%s\n' "warning: adapters.codex.sandbox is not read; set adapters.codex.sandbox_mode (workspace-write | danger-full-access) instead" >&2
  fi
  return 0
}

# codex_implement_sandbox_block: the sandbox limits appended to the implement prompt (#150), after a
# blank line, with the worktree filled in; under workspace-write the extra writable dirs follow
# the dirs line, one per line (a dir cannot hold a newline: codex_sandbox_config refuses it).
codex_implement_sandbox_block() {
  local d=""
  printf '\n'
  if [[ "$XT_CODEX_MODE" == "danger-full-access" ]]; then
    printf '%s\n' "## Sandbox (set by the metaswarm adapter)"
    printf '%s\n' "You run without Codex's sandbox (danger-full-access). Writes outside the worktree and network access are not blocked: change only files inside $XT_WORKTREE."
    return 0
  fi
  printf '%s\n' "## Sandbox limits (set by the metaswarm adapter)"
  printf '%s\n' "You run in Codex's workspace-write sandbox. You can write files only inside $XT_WORKTREE and the system temp directories."
  if [[ ${#XT_CODEX_ADD_DIRS[@]} -gt 0 ]]; then
    printf '%s\n' "You can also write inside these directories:"
    for d in "${XT_CODEX_ADD_DIRS[@]}"; do printf '%s\n' "$d"; done
  fi
  printf '%s\n' "Shell commands have no network access, and binding a socket or calling setgid fails with a permission error. If a test or build fails only for one of these reasons, name it in your final message as a sandbox limit. Do not change code to work around it and do not count it as a code failure: the orchestrator runs the full gates outside the sandbox."
}

# codex_refuse_config <model> <message>: the config_error refusal of implement. Returns 1.
codex_refuse_config() {
  emit_refusal "$TOOL_NAME" "implement" "$1" "$XT_ATTEMPT" "config_error" "$2"
  return 1
}

# codex_sandbox_config <model>: sets XT_CODEX_MODE and XT_CODEX_ADD_DIRS for implement.
# Returns 1 after a refusal (the envelope is printed and logged). The sandbox is never widened
# on a doubt:
#   - no resolver (a copied install): workspace-write, no extra dirs, a warning;
#   - a resolver that does not know the key (an older metaswarm first on PATH): the same;
#   - a resolver that knows the key and a value that cannot be read, or is not one of the two
#     modes, or a writable_dirs that is not a list of existing absolute directories: refusal.
codex_sandbox_config() {
  local model="$1" key="adapters.${TOOL_NAME}.sandbox_mode"
  local bin="" probe="" out="" rc=0 known="" value="" dirs="" lines="" d="" seen="" have=0 n=0
  XT_CODEX_MODE="workspace-write"
  XT_CODEX_ADD_DIRS=()

  bin="$(find_ms_bin metaswarm-host.sh)"
  if [[ -z "$bin" ]]; then
    printf '%s\n' "warning: metaswarm-host.sh not found; adapters.codex.sandbox_mode and writable_dirs are not read (using workspace-write)" >&2
    return 0
  fi

  # Does this resolver know the key? Asked against an empty config file (a regular file:
  # config_load refuses /dev/null), where the only right answer is exit 0 with value null.
  # The file is removed before anything else happens.
  probe="$(mktemp -t "xt-probe-XXXXXX" 2>/dev/null)" || probe=""
  if [[ -z "$probe" || ! -f "$probe" ]]; then
    printf 'Error: cannot create a temporary file to check metaswarm-host.sh\n' >&2
    return 1
  fi
  out="$(ms_host config "$key" --config "$probe" 2>/dev/null)" || rc=$?
  rm -f "$probe"
  if [[ "$rc" -eq 0 ]]; then
    known="$(printf '%s' "$out" | jq -r --arg k "$key" '
      if type == "object" and .key == $k and has("value") and .value == null
      then "known" else error("not the documented answer") end' 2>/dev/null)" || known=""
  fi
  if [[ "$known" != "known" ]]; then
    printf '%s\n' "warning: metaswarm-host.sh at $bin does not know adapters.codex.sandbox_mode (older metaswarm on PATH); using workspace-write" >&2
    return 0
  fi

  # From here on a failed read is an unreadable config, never "unset".
  if ! ms_config_path >/dev/null 2>&1; then
    codex_refuse_config "$model" ".metaswarm/external-tools.yaml could not be located, so adapters.codex.sandbox_mode cannot be read: run the adapter from inside the project's git repository" || return 1
  fi
  value="$(ms_config_value "$key")" ||
    { codex_refuse_config "$model" "adapters.codex.sandbox_mode in .metaswarm/external-tools.yaml could not be read: run the adapter from inside the project's git repository; the file must parse, and the value must be workspace-write or danger-full-access" || return 1; }
  case "$value" in
    null|'"workspace-write"') XT_CODEX_MODE="workspace-write" ;;
    '"danger-full-access"') XT_CODEX_MODE="danger-full-access" ;;
    *)
      codex_refuse_config "$model" "adapters.codex.sandbox_mode must be workspace-write or danger-full-access" || return 1
      ;;
  esac

  dirs="$(ms_config_value "adapters.${TOOL_NAME}.writable_dirs")" ||
    { codex_refuse_config "$model" "adapters.codex.writable_dirs in .metaswarm/external-tools.yaml could not be read: it must be a list of absolute paths to existing directories" || return 1; }
  if [[ "$XT_CODEX_MODE" == "danger-full-access" ]]; then
    if [[ "$dirs" != "null" && "$dirs" != "[]" ]]; then
      printf '%s\n' "warning: adapters.codex.writable_dirs is ignored under sandbox_mode danger-full-access" >&2
    fi
  elif [[ "$dirs" != "null" ]]; then
    # One entry a line, after an "ok" line: an entry with a control character (a newline
    # included) or a relative path is refused before anything is read back.
    lines="$(printf '%s' "$dirs" | jq -r '
      if type == "array" and all(.[]; type == "string" and startswith("/") and (test("[[:cntrl:]]") | not))
      then "ok", .[] else error("not a list of absolute paths") end' 2>/dev/null)" || lines=""
    if [[ -z "$lines" ]]; then
      codex_refuse_config "$model" "adapters.codex.writable_dirs must be a list of absolute one-line paths to existing directories" || return 1
    fi
    while IFS= read -r d; do
      if [[ "$have" -eq 0 ]]; then have=1; continue; fi
      n=$((n + 1))
      if [[ ! -d "$d" ]]; then
        codex_refuse_config "$model" "adapters.codex.writable_dirs entry $n is not an existing directory: ${d:0:200}" || return 1
      fi
      for seen in ${XT_CODEX_ADD_DIRS[@]+"${XT_CODEX_ADD_DIRS[@]}"}; do
        if [[ "$seen" == "$d" ]]; then continue 2; fi
      done
      XT_CODEX_ADD_DIRS[${#XT_CODEX_ADD_DIRS[@]}]="$d"
    done <<< "$lines"
  fi

  codex_warn_legacy_sandbox
  return 0
}

# ===========================================================================
# implement — Write code on a worktree branch
# ===========================================================================
cmd_implement() {
  parse_args "$@"
  # Refusals come first, before anything is resolved or run: a nested call from inside an
  # adapter run, then an adapter of the host's own model family.
  refuse_if_nested "$TOOL_NAME" "implement" "$DEFAULT_MODEL" "$XT_ATTEMPT" || return 1
  refuse_if_same_family "$TOOL_NAME" "implement" "$DEFAULT_MODEL" "$XT_ATTEMPT" || return 1
  print_warnings_stderr
  local model cfg_model
  cfg_model="$(configured_model "$TOOL_NAME" "$XT_ROLE")" || return 1
  model="${cfg_model:-$DEFAULT_MODEL}"
  # Only pass -m when a model is configured; otherwise the user's ~/.codex config applies
  local model_args=()
  [[ -n "$cfg_model" ]] && model_args=(-m "$cfg_model")

  # Validate required arguments
  if [[ -z "$XT_WORKTREE" ]]; then
    printf 'Error: --worktree is required for implement\n' >&2
    return 1
  fi
  if [[ -z "$XT_PROMPT_FILE" ]]; then
    printf 'Error: --prompt-file is required for implement\n' >&2
    return 1
  fi
  if [[ ! -d "$XT_WORKTREE" ]]; then
    printf 'Error: worktree directory does not exist: %s\n' "$XT_WORKTREE" >&2
    return 1
  fi
  if [[ ! -f "$XT_PROMPT_FILE" ]]; then
    printf 'Error: prompt file does not exist: %s\n' "$XT_PROMPT_FILE" >&2
    return 1
  fi

  # Sandbox mode and extra writable dirs from the config: after the nested, same-family and
  # usage checks, before any tmp dir or invocation.
  codex_sandbox_config "$model" || return 1
  local add_dir_args=() add_dir=""
  for add_dir in ${XT_CODEX_ADD_DIRS[@]+"${XT_CODEX_ADD_DIRS[@]}"}; do
    add_dir_args[${#add_dir_args[@]}]="--add-dir"
    add_dir_args[${#add_dir_args[@]}]="$add_dir"
  done

  # Create secure tmp dir for capturing output
  local tmp_dir
  tmp_dir="$(create_secure_tmp)"
  local stdout_file="${tmp_dir}/stdout.jsonl"
  local stderr_file="${tmp_dir}/stderr.log"

  # The prompt goes to codex on stdin, from a private copy (mode 600, in the mode-700 tmp dir).
  local prompt_file="${tmp_dir}/prompt.md"
  if ! (umask 077 && { cat "$XT_PROMPT_FILE" && codex_implement_sandbox_block; } > "$prompt_file") 2>/dev/null; then
    printf 'Error: cannot read the prompt file: %s\n' "$XT_PROMPT_FILE" >&2
    rm -rf "$tmp_dir"
    return 1
  fi

  # Record start time
  local start_time
  start_time="$(date +%s)"

  # Invoke codex with minimal environment; "-" makes it read the prompt from stdin
  local exit_code=0
  safe_invoke "$XT_TIMEOUT" "$stdout_file" "$stderr_file" --stdin "$prompt_file" \
    env -i \
      HOME="$HOME" \
      PATH="$PATH" \
      OPENAI_API_KEY="${OPENAI_API_KEY:-}" \
      CODEX_API_KEY="${CODEX_API_KEY:-}" \
      METASWARM_ADAPTER_RUN=1 \
      ${codex_home_env[@]+"${codex_home_env[@]}"} \
    "$TOOL_CMD" exec -s "$XT_CODEX_MODE" --json ${model_args[@]+"${model_args[@]}"} -C "$XT_WORKTREE" \
      ${add_dir_args[@]+"${add_dir_args[@]}"} - \
    || exit_code=$?

  # Calculate duration
  local end_time
  end_time="$(date +%s)"
  local duration=$(( end_time - start_time ))

  # Save raw output to LOG_DIR (private: directory 700, file 600)
  local session_id
  session_id="${TOOL_NAME}-implement-$(date +%Y%m%dT%H%M%S)-$$"
  local raw_log_file
  raw_log_file="$(save_raw_log "$stdout_file" "$session_id" "jsonl")"

  # Handle error
  if [[ "$exit_code" -ne 0 ]]; then
    local error_type
    error_type="$(classify_error "$exit_code" "$stderr_file")"

    # Log and emit error
    local error_json
    error_json="$(emit_error \
      "$TOOL_NAME" \
      "implement" \
      "$model" \
      "$XT_ATTEMPT" \
      "$exit_code" \
      "$stderr_file" \
      "$duration" \
      "$raw_log_file")"
    log_session "$error_json"
    printf '%s\n' "$error_json"

    # Cleanup tmp
    rm -rf "$tmp_dir"
    return 1
  fi

  # Success path: stage and commit all changes in worktree
  local branch=""
  local git_sha=""

  if [[ -d "$XT_WORKTREE" ]]; then
    # Stage all changes
    git -C "$XT_WORKTREE" add -A 2>/dev/null || true

    # Check if there are changes to commit
    if ! git -C "$XT_WORKTREE" diff --cached --quiet 2>/dev/null; then
      git -C "$XT_WORKTREE" commit -m "feat: codex implement (attempt ${XT_ATTEMPT})" \
        --author="Codex CLI <codex@openai.com>" \
        >/dev/null 2>&1 || true
    fi

    # Verify scope (revert out-of-scope changes if context_dir is set)
    if [[ -n "$XT_CONTEXT_DIR" ]]; then
      if ! verify_scope "$XT_WORKTREE" "$XT_CONTEXT_DIR"; then
        # Re-commit after reverting out-of-scope files
        git -C "$XT_WORKTREE" add -A 2>/dev/null || true
        if ! git -C "$XT_WORKTREE" diff --cached --quiet 2>/dev/null; then
          git -C "$XT_WORKTREE" commit -m "fix: revert out-of-scope changes" \
            --author="Codex CLI <codex@openai.com>" \
            >/dev/null 2>&1 || true
        fi
      fi
    fi

    # Capture branch and SHA
    branch="$(git -C "$XT_WORKTREE" rev-parse --abbrev-ref HEAD 2>/dev/null || true)"
    git_sha="$(git -C "$XT_WORKTREE" rev-parse HEAD 2>/dev/null || true)"
  fi

  # Extract cost/stats
  local cost_json
  cost_json="$(extract_cost_codex "$stdout_file")"

  local files_changed_json
  files_changed_json="$(get_changed_files "$XT_WORKTREE")"

  local diff_stats_json
  diff_stats_json="$(get_diff_stats "$XT_WORKTREE")"

  # Emit structured output
  local result_json
  result_json="$(emit_json \
    "$TOOL_NAME" \
    "implement" \
    "$model" \
    "$XT_ATTEMPT" \
    "$exit_code" \
    "$branch" \
    "$git_sha" \
    "$files_changed_json" \
    "$diff_stats_json" \
    "$duration" \
    "$cost_json" \
    "$raw_log_file")"

  log_session "$result_json"
  printf '%s\n' "$result_json"

  # Cleanup tmp
  rm -rf "$tmp_dir"
}

# ===========================================================================
# review — Review code changes (read-only)
# ===========================================================================
cmd_review() {
  parse_args "$@"
  # Refusals come first, before anything is resolved or run: a nested call from inside an
  # adapter run, then an adapter of the host's own model family.
  refuse_if_nested "$TOOL_NAME" "review" "$DEFAULT_MODEL" "$XT_ATTEMPT" || return 1
  refuse_if_same_family "$TOOL_NAME" "review" "$DEFAULT_MODEL" "$XT_ATTEMPT" || return 1
  print_warnings_stderr
  local model cfg_model
  cfg_model="$(configured_model "$TOOL_NAME" "$XT_ROLE")" || return 1
  model="${cfg_model:-$DEFAULT_MODEL}"
  # Only pass -m when a model is configured; otherwise the user's ~/.codex config applies
  local model_args=()
  [[ -n "$cfg_model" ]] && model_args=(-m "$cfg_model")

  # Validate required arguments
  if [[ -z "$XT_WORKTREE" ]]; then
    printf 'Error: --worktree is required for review\n' >&2
    return 1
  fi
  if [[ -z "$XT_RUBRIC_FILE" ]]; then
    printf 'Error: --rubric-file is required for review\n' >&2
    return 1
  fi
  if [[ -z "$XT_SPEC_FILE" ]]; then
    printf 'Error: --spec-file is required for review\n' >&2
    return 1
  fi
  if [[ ! -d "$XT_WORKTREE" ]]; then
    printf 'Error: worktree directory does not exist: %s\n' "$XT_WORKTREE" >&2
    return 1
  fi
  if [[ ! -f "$XT_RUBRIC_FILE" ]]; then
    printf 'Error: rubric file does not exist: %s\n' "$XT_RUBRIC_FILE" >&2
    return 1
  fi
  if [[ ! -f "$XT_SPEC_FILE" ]]; then
    printf 'Error: spec file does not exist: %s\n' "$XT_SPEC_FILE" >&2
    return 1
  fi

  # Review always runs read-only with no --add-dir: sandbox_mode and writable_dirs are not
  # read here. Only the unused legacy key is looked at, to warn; a failed read is ignored.
  codex_warn_legacy_sandbox

  # Create secure tmp dir
  local tmp_dir
  tmp_dir="$(create_secure_tmp)"
  local stdout_file="${tmp_dir}/stdout.jsonl"
  local stderr_file="${tmp_dir}/stderr.log"

  # Build review prompt from git diff + rubric + spec
  local diff_content
  diff_content="$(git -C "$XT_WORKTREE" diff HEAD 2>/dev/null || true)"
  if [[ -z "$diff_content" ]]; then
    # If no unstaged diff, try staged diff or diff against parent
    diff_content="$(git -C "$XT_WORKTREE" diff HEAD~1 HEAD 2>/dev/null || true)"
  fi

  local rubric_content
  rubric_content="$(cat "$XT_RUBRIC_FILE")"

  local spec_content
  spec_content="$(cat "$XT_SPEC_FILE")"

  local review_prompt
  # Blind first (guides/spec-fidelity.md, rule 2): the spec and rubric come before the diff.
  review_prompt="$(cat <<'PROMPT_TEMPLATE'
You are a code reviewer. Review the following code changes against the provided rubric and specification.
PROMPT_TEMPLATE
)"
  review_prompt+=$'\n\n## Specification\n'"${spec_content}"$'\n'
  review_prompt+=$'\n## Review Rubric\n'"${rubric_content}"$'\n'
  review_prompt+=$'\n'"${XT_EXPECTED_BEHAVIOUR_BLOCK}"$'\n'
  review_prompt+=$'\n## Git Diff\n```diff\n'"${diff_content}"$'\n```\n'
  review_prompt+=$'\n## Sandbox limits\nYou run in Codex\'s read-only sandbox: you cannot write files, so tests, builds and linters fail to start. Do not run them and do not report them as unverified; the orchestrator runs the gates itself. Judge the diff and the source.\n'
  review_prompt+="$(cat <<'PROMPT_FOOTER'

## Instructions
1. Evaluate each criterion in the rubric against the diff and spec.
2. For each finding, provide these fields:
   - title: <short label, ≤ ~80 chars>
   - description: <1-3 sentences: what is wrong and why it matters>
   - severity: critical | major | minor | nit
   - protects: the credible user scenario, explicit requirement or DoD item the finding protects (required for critical/major)
   - evidence: file:line reference(s), or expected-vs-found
   - blocker: yes | no (yes only if severity is critical or major AND protects is non-empty)
   - theme: <short label> (every finding)
   - needs_user: yes | no (blockers only: yes only if just the user can answer it, or the fix is a requirement choice (see the guide))
   - origin: implementation | requirement | assumption (blockers only)
   - assumption: <ledger id such as A3, or a quoted decision> (when origin is assumption)
   A critical or major finding without protects is advisory: report it with blocker: no.
3. At the end, provide an overall verdict: PASS or FAIL.
   - FAIL only if at least one finding has blocker: yes.
   - Otherwise PASS, including when there are minor, nit or advisory findings.
4. Output your review as structured JSON with keys: "verdict", "findings" (array of objects with keys "title", "description", "severity", "protects", "evidence", "blocker", "theme", plus "needs_user", "origin" and "assumption" on blockers), "summary".
PROMPT_FOOTER
)"

  # Record start time
  local start_time
  start_time="$(date +%s)"

  # The review prompt goes to codex on stdin, from a mode-600 file in the mode-700 tmp dir.
  local prompt_file="${tmp_dir}/prompt.md"
  if ! (umask 077 && printf '%s' "$review_prompt" > "$prompt_file") 2>/dev/null; then
    printf 'Error: cannot write the review prompt file\n' >&2
    rm -rf "$tmp_dir"
    return 1
  fi

  # Invoke codex in read-only sandbox mode; "-" makes it read the prompt from stdin
  local exit_code=0
  safe_invoke "$XT_TIMEOUT" "$stdout_file" "$stderr_file" --stdin "$prompt_file" \
    env -i \
      HOME="$HOME" \
      PATH="$PATH" \
      OPENAI_API_KEY="${OPENAI_API_KEY:-}" \
      CODEX_API_KEY="${CODEX_API_KEY:-}" \
      METASWARM_ADAPTER_RUN=1 \
      ${codex_home_env[@]+"${codex_home_env[@]}"} \
    "$TOOL_CMD" exec --sandbox read-only --json ${model_args[@]+"${model_args[@]}"} -C "$XT_WORKTREE" - \
    || exit_code=$?

  # Calculate duration
  local end_time
  end_time="$(date +%s)"
  local duration=$(( end_time - start_time ))

  # Save raw output to LOG_DIR (private: directory 700, file 600)
  local session_id
  session_id="${TOOL_NAME}-review-$(date +%Y%m%dT%H%M%S)-$$"
  local raw_log_file
  raw_log_file="$(save_raw_log "$stdout_file" "$session_id" "jsonl")"

  # Handle error
  if [[ "$exit_code" -ne 0 ]]; then
    local error_json
    error_json="$(emit_error \
      "$TOOL_NAME" \
      "review" \
      "$model" \
      "$XT_ATTEMPT" \
      "$exit_code" \
      "$stderr_file" \
      "$duration" \
      "$raw_log_file")"
    log_session "$error_json"
    printf '%s\n' "$error_json"

    # Cleanup tmp
    rm -rf "$tmp_dir"
    return 1
  fi

  # Extract cost
  local cost_json
  cost_json="$(extract_cost_codex "$stdout_file")"

  # For review, capture branch/sha for context but no file changes expected
  local branch=""
  local git_sha=""
  if [[ -d "$XT_WORKTREE" ]]; then
    branch="$(git -C "$XT_WORKTREE" rev-parse --abbrev-ref HEAD 2>/dev/null || true)"
    git_sha="$(git -C "$XT_WORKTREE" rev-parse HEAD 2>/dev/null || true)"
  fi

  # Emit structured output
  local result_json
  result_json="$(emit_json \
    "$TOOL_NAME" \
    "review" \
    "$model" \
    "$XT_ATTEMPT" \
    "$exit_code" \
    "$branch" \
    "$git_sha" \
    "[]" \
    '{"additions": 0, "deletions": 0}' \
    "$duration" \
    "$cost_json" \
    "$raw_log_file")"

  log_session "$result_json"
  printf '%s\n' "$result_json"

  # Cleanup tmp
  rm -rf "$tmp_dir"
}

# ===========================================================================
# Command dispatch
# ===========================================================================
command="${1:-}"
shift || true

case "$command" in
  health)
    cmd_health "$@"
    ;;
  implement)
    cmd_implement "$@"
    ;;
  review)
    cmd_review "$@"
    ;;
  *)
    cat >&2 <<USAGE
Usage: $(basename "$0") <command> [options]

Commands:
  health      Check if Codex CLI is installed, authenticated, and ready
  implement   Run Codex in its workspace-write sandbox (see adapters.codex.sandbox_mode) on a worktree
  review      Run Codex in read-only sandbox to review code changes

Options (implement):
  --worktree <path>       Path to the git worktree (required)
  --prompt-file <path>    Path to the prompt file (required)
  --attempt <N>           Attempt number (default: 1)
  --timeout <seconds>     Timeout in seconds (default: 300)
  --context-dir <dir>     Restrict changes to this directory
  --role <role>           metaswarm role; model from .metaswarm/models.yaml
  --host <host>           the orchestrating CLI (claude|codex|antigravity|gemini)

Options (health):
  --role <role>           metaswarm role; model from .metaswarm/models.yaml
  --host <host>           the orchestrating CLI (claude|codex|antigravity|gemini)

Options (review):
  --worktree <path>       Path to the git worktree (required)
  --rubric-file <path>    Path to the review rubric file (required)
  --spec-file <path>      Path to the specification file (required)
  --attempt <N>           Attempt number (default: 1)
  --timeout <seconds>     Timeout in seconds (default: 300)
  --role <role>           metaswarm role; model from .metaswarm/models.yaml
  --host <host>           the orchestrating CLI (claude|codex|antigravity|gemini)

Environment variables:
  OPENAI_API_KEY          OpenAI API key for authentication
  CODEX_API_KEY           Codex-specific API key (alternative)
USAGE
    exit 1
    ;;
esac
