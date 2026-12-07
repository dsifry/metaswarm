#!/bin/bash
# agy.sh — Google Antigravity CLI adapter for external-tools
#
# Implements: health, implement, review
# Requires:  agy (Antigravity CLI), signed in with a Google account
#
# Usage:
#   agy.sh health [--role <role>]
#   agy.sh implement --worktree <path> --prompt-file <path> [--context-dir <dir>] [--timeout <secs>] [--attempt <n>] [--role <role>]
#   agy.sh review   --worktree <path> --rubric-file <path> --spec-file <path> [--timeout <secs>] [--attempt <n>] [--role <role>]
#
# agy differs from the Gemini CLI in ways that matter here:
#   - It works on its current directory, so implement runs it inside the worktree.
#   - --sandbox only restricts the terminal: agy can still write files. review therefore runs it
#     with --mode plan (no edits) in an empty temporary directory; the diff is in the prompt.
#   - It can exit 0 with "status" other than "SUCCESS" in its JSON; that counts as a failure.
#   - Its model names come from `agy models` (e.g. gemini-4-neon-high). With no
#     roles.<role>.agy in .metaswarm/models.yaml, no --model is passed and agy's own default applies.

set -euo pipefail

# ---------------------------------------------------------------------------
# Source shared helpers
# ---------------------------------------------------------------------------
source "$(cd "$(dirname "$0")" && pwd)/_common.sh"

# ---------------------------------------------------------------------------
# Constants
# ---------------------------------------------------------------------------
TOOL_NAME="agy"
TOOL_CMD="agy"
# Reported when no model is configured: agy then uses its own default model.
DEFAULT_MODEL="default"
# Google login written by `agy` on first sign-in.
AGY_CREDS_FILE="${HOME}/.gemini/oauth_creds.json"

# ---------------------------------------------------------------------------
# check_agy_status <stdout_file> <stderr_file>
#   agy prints one JSON object with "status"; anything but SUCCESS is a failure.
#   Appends agy's "error" text to the stderr file so classify_error can read it.
#   Returns 0 for SUCCESS, 1 otherwise. Without jq, trusts the exit code.
# ---------------------------------------------------------------------------
check_agy_status() {
  local stdout_file="$1" stderr_file="$2" status="" err=""
  command -v jq >/dev/null 2>&1 || return 0
  status="$(jq -r '.status // empty' "$stdout_file" 2>/dev/null || true)"
  [[ "$status" == "SUCCESS" ]] && return 0
  err="$(jq -r '.error // empty' "$stdout_file" 2>/dev/null || true)"
  printf 'agy status %s: %s\n' "${status:-missing (output is not agy JSON)}" "$err" >> "$stderr_file"
  return 1
}

# =========================================================================
# health — Preflight check
# =========================================================================
cmd_health() {
  parse_args "$@"
  local model
  model="$(resolve_model "$TOOL_NAME" "$XT_ROLE")" || return 1
  local status="ready"
  local version="unknown"
  local auth_valid=false

  # Check if agy binary exists
  if ! command -v "$TOOL_CMD" >/dev/null 2>&1; then
    printf '{"tool":"%s","status":"unavailable","version":"not_installed","auth_valid":false,"model":"%s"}\n' \
      "$TOOL_NAME" "$model"
    return 0
  fi

  # Get version (first line only)
  version="$("$TOOL_CMD" --version 2>/dev/null || printf 'unknown')"
  version="$(printf '%s' "$version" | head -1 | tr -d '\n\r')"

  # Check authentication: agy signs in with a Google account and stores the token here.
  # This only checks that a sign-in happened; `agy usage` confirms it is still valid.
  if [[ -f "$AGY_CREDS_FILE" ]]; then
    auth_valid=true
  fi

  if [[ "$auth_valid" == "false" ]]; then
    status="unavailable"
  fi

  # Emit health JSON
  if command -v jq >/dev/null 2>&1; then
    jq -n \
      --arg tool "$TOOL_NAME" \
      --arg status "$status" \
      --arg version "$version" \
      --argjson auth_valid "$auth_valid" \
      --arg model "$model" \
      '{tool: $tool, status: $status, version: $version, auth_valid: $auth_valid, model: $model}'
  else
    printf '{"tool":"%s","status":"%s","version":"%s","auth_valid":%s,"model":"%s"}\n' \
      "$TOOL_NAME" "$status" "$version" "$auth_valid" "$model"
  fi
}

# =========================================================================
# implement — Write code on a worktree branch
# =========================================================================
cmd_implement() {
  parse_args "$@"
  local cfg_model model
  cfg_model="$(configured_model "$TOOL_NAME" "$XT_ROLE")" || return 1
  model="${cfg_model:-$DEFAULT_MODEL}"
  # Only pass --model when one is configured; otherwise agy's own default applies
  local model_args=()
  [[ -n "$cfg_model" ]] && model_args=(--model "$cfg_model")

  # Validate required arguments
  if [[ -z "$XT_WORKTREE" ]]; then
    printf 'Error: --worktree is required for implement\n' >&2
    return 1
  fi
  if [[ -z "$XT_PROMPT_FILE" ]]; then
    printf 'Error: --prompt-file is required for implement\n' >&2
    return 1
  fi
  if [[ ! -f "$XT_PROMPT_FILE" ]]; then
    printf 'Error: prompt file not found: %s\n' "$XT_PROMPT_FILE" >&2
    return 1
  fi
  if [[ ! -d "$XT_WORKTREE" ]]; then
    printf 'Error: worktree directory not found: %s\n' "$XT_WORKTREE" >&2
    return 1
  fi

  # Create secure temp directory for output capture
  local tmp_dir
  tmp_dir="$(create_secure_tmp)"
  local stdout_file="${tmp_dir}/stdout.json"
  local stderr_file="${tmp_dir}/stderr.log"

  local prompt_content
  prompt_content="$(cat "$XT_PROMPT_FILE")"

  # The commit this run starts from, to report what agy changed after it is committed
  local base_sha
  base_sha="$(git -C "$XT_WORKTREE" rev-parse HEAD 2>/dev/null || printf 'HEAD')"

  local start_time
  start_time="$(date +%s)"

  # Invoke agy inside the worktree with a minimal environment. Edits and commands are
  # auto-approved (the equivalent of gemini --yolo); slash-command expansion is off so a
  # prompt starting with "/" is read as text.
  local exit_code=0
  (cd "$XT_WORKTREE" && safe_invoke "$XT_TIMEOUT" "$stdout_file" "$stderr_file" \
    env -i \
      HOME="$HOME" \
      PATH="$PATH" \
    "$TOOL_CMD" \
      -p "$prompt_content" \
      --output-format json \
      --dangerously-skip-permissions \
      --disable-slash-commands \
      ${model_args[@]+"${model_args[@]}"}) \
    || exit_code=$?
  if [[ "$exit_code" -eq 0 ]] && ! check_agy_status "$stdout_file" "$stderr_file"; then
    exit_code=1
  fi

  local end_time
  end_time="$(date +%s)"
  local duration=$(( end_time - start_time ))

  # Save raw output to log directory
  mkdir -p "$LOG_DIR"
  local log_timestamp
  log_timestamp="$(date +%Y%m%dT%H%M%S)"
  local raw_log_file="${LOG_DIR}/${TOOL_NAME}-implement-${log_timestamp}.json"
  if [[ -f "$stdout_file" ]]; then
    cp "$stdout_file" "$raw_log_file"
  fi

  # Handle errors
  if [[ "$exit_code" -ne 0 ]]; then
    local result
    result="$(emit_error \
      "$TOOL_NAME" \
      "implement" \
      "$model" \
      "$XT_ATTEMPT" \
      "$exit_code" \
      "$stderr_file" \
      "$duration" \
      "$raw_log_file")"

    log_session "$result"
    printf '%s\n' "$result"

    rm -rf "$tmp_dir"
    return 1
  fi

  # Success — commit changes in worktree
  local branch=""
  local git_sha=""

  branch="$(git -C "$XT_WORKTREE" rev-parse --abbrev-ref HEAD 2>/dev/null || printf '')"

  git -C "$XT_WORKTREE" add -A 2>/dev/null || true
  git -C "$XT_WORKTREE" commit -m "${TOOL_NAME}: implement (attempt ${XT_ATTEMPT})" --allow-empty >/dev/null 2>&1 || true

  git_sha="$(git -C "$XT_WORKTREE" rev-parse HEAD 2>/dev/null || printf '')"

  # Verify scope — revert out-of-scope changes if context_dir is set
  local scope_clean=0
  verify_scope "$XT_WORKTREE" "$XT_CONTEXT_DIR" || scope_clean=$?
  if [[ "$scope_clean" -ne 0 ]]; then
    git -C "$XT_WORKTREE" add -A 2>/dev/null || true
    git -C "$XT_WORKTREE" commit -m "${TOOL_NAME}: implement (attempt ${XT_ATTEMPT}) — scope-trimmed" --allow-empty >/dev/null 2>&1 || true
    git_sha="$(git -C "$XT_WORKTREE" rev-parse HEAD 2>/dev/null || printf '')"
  fi

  # agy's JSON carries usage.input_tokens / usage.output_tokens, which extract_cost_gemini reads
  local cost
  cost="$(extract_cost_gemini "$stdout_file")"

  local diff_stats
  diff_stats="$(get_diff_stats "$XT_WORKTREE" "$base_sha")"

  local files_changed
  files_changed="$(get_changed_files "$XT_WORKTREE" "$base_sha")"

  local result
  result="$(emit_json \
    "$TOOL_NAME" \
    "implement" \
    "$model" \
    "$XT_ATTEMPT" \
    "$exit_code" \
    "$branch" \
    "$git_sha" \
    "$files_changed" \
    "$diff_stats" \
    "$duration" \
    "$cost" \
    "$raw_log_file")"

  log_session "$result"
  printf '%s\n' "$result"

  rm -rf "$tmp_dir"
}

# =========================================================================
# review — Review code changes (read-only)
# =========================================================================
cmd_review() {
  parse_args "$@"
  local cfg_model model
  cfg_model="$(configured_model "$TOOL_NAME" "$XT_ROLE")" || return 1
  model="${cfg_model:-$DEFAULT_MODEL}"
  local model_args=()
  [[ -n "$cfg_model" ]] && model_args=(--model "$cfg_model")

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
  if [[ ! -f "$XT_RUBRIC_FILE" ]]; then
    printf 'Error: rubric file not found: %s\n' "$XT_RUBRIC_FILE" >&2
    return 1
  fi
  if [[ ! -f "$XT_SPEC_FILE" ]]; then
    printf 'Error: spec file not found: %s\n' "$XT_SPEC_FILE" >&2
    return 1
  fi
  if [[ ! -d "$XT_WORKTREE" ]]; then
    printf 'Error: worktree directory not found: %s\n' "$XT_WORKTREE" >&2
    return 1
  fi

  local tmp_dir
  tmp_dir="$(create_secure_tmp)"
  local stdout_file="${tmp_dir}/stdout.json"
  local stderr_file="${tmp_dir}/stderr.log"
  # agy runs in this empty directory, never in the worktree: the diff is in the prompt
  local review_cwd="${tmp_dir}/cwd"
  mkdir -p "$review_cwd"

  # Gather git diff from worktree
  local diff_content
  diff_content="$(git -C "$XT_WORKTREE" diff HEAD 2>/dev/null || printf '')"
  if [[ -z "$diff_content" ]]; then
    diff_content="$(git -C "$XT_WORKTREE" diff HEAD~1 HEAD 2>/dev/null || printf '')"
  fi

  local rubric_content
  rubric_content="$(cat "$XT_RUBRIC_FILE")"
  local spec_content
  spec_content="$(cat "$XT_SPEC_FILE")"

  # Same review prompt as the codex and gemini adapters
  local review_prompt
  review_prompt="$(cat <<PROMPT_EOF
You are a code reviewer. Review the following code changes against the specification and rubric.

## Specification
${spec_content}

## Review Rubric
${rubric_content}

## Code Diff
\`\`\`diff
${diff_content}
\`\`\`

## Instructions
1. Evaluate the diff against the specification and rubric.
2. For each issue found, provide these fields:
   - title: <short label, ≤ ~80 chars>
   - description: <1-3 sentences: what is wrong and why it matters>
   - severity: critical | major | minor | nit
   - protects: the credible user scenario, explicit requirement or DoD item the issue protects (required for critical/major)
   - evidence: file:line citation, or expected-vs-found
   - blocker: yes | no (yes only if severity is critical or major AND protects is non-empty)
   - theme: <short label> (every finding)
   - needs_user: yes | no (blockers only: yes only if just the user can answer it, or the fix is a requirement choice (see the guide))
   - origin: implementation | requirement | assumption (blockers only)
   - assumption: <ledger id such as A3, or a quoted decision> (when origin is assumption)
   A critical or major issue without protects is advisory: report it with blocker: no.
3. Provide a final verdict: PASS or FAIL
   - FAIL only if at least one finding has blocker: yes
   - Otherwise PASS, including when there are minor, nit or advisory issues

Respond in JSON format:
{
  "verdict": "PASS|FAIL",
  "issues": [
    {
      "file": "path/to/file",
      "line": 42,
      "title": "<short label, ≤ ~80 chars>",
      "description": "<1-3 sentences: what is wrong and why it matters>",
      "severity": "critical|major|minor|nit",
      "protects": "credible user scenario, explicit requirement or DoD item (required for critical/major)",
      "evidence": "file:line or expected-vs-found",
      "blocker": "yes|no",
      "theme": "<short label>",
      "needs_user": "yes|no",
      "origin": "implementation|requirement|assumption",
      "assumption": "<ledger id such as A3, when origin is assumption>"
    }
  ],
  "summary": "Brief overall assessment"
}
PROMPT_EOF
)"

  local start_time
  start_time="$(date +%s)"

  # Invoke agy read-only: plan mode (no edits), terminal sandbox, empty cwd, no auto-approval
  local exit_code=0
  (cd "$review_cwd" && safe_invoke "$XT_TIMEOUT" "$stdout_file" "$stderr_file" \
    env -i \
      HOME="$HOME" \
      PATH="$PATH" \
    "$TOOL_CMD" \
      -p "$review_prompt" \
      --output-format json \
      --mode plan \
      --sandbox \
      --disable-slash-commands \
      ${model_args[@]+"${model_args[@]}"}) \
    || exit_code=$?
  if [[ "$exit_code" -eq 0 ]] && ! check_agy_status "$stdout_file" "$stderr_file"; then
    exit_code=1
  fi

  local end_time
  end_time="$(date +%s)"
  local duration=$(( end_time - start_time ))

  mkdir -p "$LOG_DIR"
  local log_timestamp
  log_timestamp="$(date +%Y%m%dT%H%M%S)"
  local raw_log_file="${LOG_DIR}/${TOOL_NAME}-review-${log_timestamp}.json"
  if [[ -f "$stdout_file" ]]; then
    cp "$stdout_file" "$raw_log_file"
  fi

  if [[ "$exit_code" -ne 0 ]]; then
    local result
    result="$(emit_error \
      "$TOOL_NAME" \
      "review" \
      "$model" \
      "$XT_ATTEMPT" \
      "$exit_code" \
      "$stderr_file" \
      "$duration" \
      "$raw_log_file")"

    log_session "$result"
    printf '%s\n' "$result"

    rm -rf "$tmp_dir"
    return 1
  fi

  local cost
  cost="$(extract_cost_gemini "$stdout_file")"

  local branch=""
  local git_sha=""
  branch="$(git -C "$XT_WORKTREE" rev-parse --abbrev-ref HEAD 2>/dev/null || printf '')"
  git_sha="$(git -C "$XT_WORKTREE" rev-parse HEAD 2>/dev/null || printf '')"

  local result
  result="$(emit_json \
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
    "$cost" \
    "$raw_log_file")"

  log_session "$result"
  printf '%s\n' "$result"

  rm -rf "$tmp_dir"
}

# =========================================================================
# Command dispatch
# =========================================================================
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
    cat <<USAGE
Usage: $(basename "$0") <command> [options]

Commands:
  health      Check if the Antigravity CLI (agy) is installed and signed in
  implement   Run agy to implement code in a worktree
  review      Run agy to review code changes (read-only)

Options (implement):
  --worktree <path>       Path to the git worktree (required)
  --prompt-file <path>    Path to the prompt file (required)
  --context-dir <dir>     Restrict changes to this directory
  --role <role>           metaswarm role; model from .metaswarm/models.yaml
  --timeout <seconds>     Command timeout (default: 300)
  --attempt <n>           Attempt number (default: 1)

Options (health):
  --role <role>           metaswarm role; model from .metaswarm/models.yaml

Options (review):
  --worktree <path>       Path to the git worktree (required)
  --rubric-file <path>    Path to the review rubric (required)
  --spec-file <path>      Path to the task specification (required)
  --timeout <seconds>     Command timeout (default: 300)
  --attempt <n>           Attempt number (default: 1)
  --role <role>           metaswarm role; model from .metaswarm/models.yaml
USAGE
    exit 1
    ;;
esac
