#!/bin/bash
# PR Comments Check - Verifies all review comments have been addressed
# Usage: bin/pr-comments-check.sh <PR_NUMBER>
# Returns: 0 if all addressed, 1 if an inline comment has no reply or a review
# thread is unresolved, 2 if the check could not run (no PR found, missing jq,
# or the inline-comments or review-threads fetch failed or returned empty,
# malformed or wrong-shape output). A failed reviews or discussion fetch only warns.

set -uo pipefail

if ! command -v jq >/dev/null 2>&1; then
  echo "ERROR: jq is required" >&2
  exit 2
fi

PR_NUMBER=${1:-$(gh pr view --json number -q .number 2>/dev/null || true)}

if [ -z "$PR_NUMBER" ]; then
  echo "Usage: bin/pr-comments-check.sh <PR_NUMBER>"
  echo "Or run from a branch with an open PR"
  exit 2
fi

OWNER=$(gh repo view --json owner -q .owner.login) || exit 2
REPO_NAME=$(gh repo view --json name -q .name) || exit 2

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

# gh_json <name> <jq-filter> <gh api args...>
# Runs gh api with stderr kept apart (gh prints hints there that are not JSON),
# then applies <jq-filter> to all pages at once (--paginate concatenates them).
# Writes $TMP_DIR/<name>.json; on failure $TMP_DIR/<name>.err holds the reason.
# Empty output from a successful call is a failure, never "nothing to check".
gh_json() {
  local name="$1" filter="$2"
  shift 2
  gh api "$@" >"$TMP_DIR/$name.raw" 2>"$TMP_DIR/$name.err" || return 1
  if [ ! -s "$TMP_DIR/$name.raw" ]; then
    echo "empty response from gh api" >>"$TMP_DIR/$name.err"
    return 1
  fi
  jq -s "if length == 0 then error(\"empty response from gh api\") else . end | $filter" "$TMP_DIR/$name.raw" >"$TMP_DIR/$name.json" 2>>"$TMP_DIR/$name.err" || return 1
}

# Every REST page must be an array of objects; anything else is an error, not "no comments".
REST_PAGES='if all(.[]; type == "array") and all(.[][]; type == "object") then add else error("unexpected response shape") end'
# Fields are joined with the ASCII unit separator: unlike a tab it is not IFS whitespace,
# so an empty field cannot merge with the next one and shift the columns.
SEP=$'\x1f'

show_err() { sed 's/^/   /' "$TMP_DIR/$1.err"; }

echo "Checking PR #$PR_NUMBER for unaddressed comments..."
echo ""

UNADDRESSED=0
UNRESOLVED=0

echo "=== Inline Code Review Comments ==="
if ! gh_json comments "$REST_PAGES" --paginate "repos/$OWNER/$REPO_NAME/pulls/$PR_NUMBER/comments"; then
  echo "API ERROR: Failed to fetch PR comments"
  show_err comments
  exit 2
fi

# One line per top-level comment: id, author, reply count, first 80 chars (SEP-separated).
if ! jq -r --arg sep "$SEP" 'if any(.[]; (.id | type) != "number") then error("comment without a numeric id") else . end
  | . as $all
  | .[] | select(.in_reply_to_id == null) | . as $c
  | [ ($c.id | tostring), (($c.user.login // "") | if . == "" then "unknown" else . end),
      ([ $all[] | select(.in_reply_to_id == $c.id) ] | length | tostring),
      (($c.body // "")[:80] | gsub("[\u0000-\u001f]"; " ")) ] | join($sep)' \
  "$TMP_DIR/comments.json" >"$TMP_DIR/comments.tsv" 2>"$TMP_DIR/comments.err"; then
  echo "API ERROR: Unexpected PR comments response"
  show_err comments
  exit 2
fi

if [ ! -s "$TMP_DIR/comments.tsv" ]; then
  echo "No inline code review comments found"
else
  while IFS="$SEP" read -r comment_id author reply_count body; do
    case "$reply_count" in
      '' | *[!0-9]*)
        echo "API ERROR: Could not read the reply count for comment $comment_id"
        exit 2
        ;;
    esac
    if [ "$reply_count" -eq 0 ]; then
      echo "UNADDRESSED: Comment $comment_id by $author"
      echo "   $body..."
      UNADDRESSED=$((UNADDRESSED + 1))
    else
      echo "OK: Comment $comment_id by $author - $reply_count reply(s)"
    fi
  done <"$TMP_DIR/comments.tsv"
fi

echo ""
echo "=== Review Threads ==="
# shellcheck disable=SC2016  # $owner etc. are GraphQL variables, not shell
THREADS_QUERY='query($owner:String!, $repo:String!, $pr:Int!, $endCursor:String) {
  repository(owner:$owner, name:$repo) { pullRequest(number:$pr) {
    reviewThreads(first:100, after:$endCursor) {
      pageInfo { hasNextPage endCursor }
      nodes { isResolved path line originalLine
        comments(first:1) { nodes { author { login } body } } } } } } }'
# Every page must carry a nodes array of objects with a boolean isResolved.
if ! gh_json threads '[ .[] | .data.repository.pullRequest.reviewThreads.nodes
    | if type == "array" then .[] else error("unexpected review threads shape") end ]
  | if all(.[]; type == "object" and (.isResolved | type) == "boolean") then .
    else error("unexpected review thread entry") end' \
  graphql --paginate -f owner="$OWNER" -f repo="$REPO_NAME" -F pr="$PR_NUMBER" -f query="$THREADS_QUERY"; then
  echo "API ERROR: Failed to fetch review threads"
  show_err threads
  exit 2
fi

if ! jq -r --arg sep "$SEP" '.[] | select(.isResolved | not)
  | (.comments.nodes[0] // {}) as $c
  | [ "\(.path):\(.line // .originalLine // "?")",
      (($c.author.login // "") | if . == "" then "unknown" else . end),
      (($c.body // "")[:80] | gsub("[\u0000-\u001f]"; " ")) ] | join($sep)' \
  "$TMP_DIR/threads.json" >"$TMP_DIR/threads.tsv" 2>"$TMP_DIR/threads.err"; then
  echo "API ERROR: Unexpected review threads response"
  show_err threads
  exit 2
fi

if [ ! -s "$TMP_DIR/threads.tsv" ]; then
  echo "All review threads are resolved"
else
  while IFS="$SEP" read -r location author body; do
    echo "UNRESOLVED: $location by $author"
    echo "   $body..."
    UNRESOLVED=$((UNRESOLVED + 1))
  done <"$TMP_DIR/threads.tsv"
fi

echo ""
echo "=== Outside Diff Range Comments (review bodies) ==="
# These cannot be replied to inline; address them and acknowledge in a PR comment.
if gh_json reviews "$REST_PAGES" --paginate "repos/$OWNER/$REPO_NAME/pulls/$PR_NUMBER/reviews"; then
  if ! jq -r '.[] | select((.body // "") | test("Outside diff range"; "i"))
    | "INFO: Review \(.id) by \(.user.login // "unknown") has outside-diff-range comments; address them and acknowledge in a PR comment"' \
    "$TMP_DIR/reviews.json" >"$TMP_DIR/reviews.txt" 2>>"$TMP_DIR/reviews.err"; then
    # A listing that fails part-way must not look like "None".
    echo "WARNING: Could not list reviews"
    show_err reviews
  elif [ -s "$TMP_DIR/reviews.txt" ]; then cat "$TMP_DIR/reviews.txt"; else echo "None"; fi
else
  echo "WARNING: Could not fetch reviews"
  show_err reviews
fi

echo ""
echo "=== General PR Discussion Comments ==="
# Listed for information (bot comments typically don't need replies).
if gh_json issues "$REST_PAGES" --paginate "repos/$OWNER/$REPO_NAME/issues/$PR_NUMBER/comments"; then
  if ! jq -r '.[] | "INFO: \(.user.login // "unknown"): \((.body // "")[:60] | gsub("[\r\n]"; " "))..."' \
    "$TMP_DIR/issues.json" >"$TMP_DIR/issues.txt" 2>>"$TMP_DIR/issues.err"; then
    echo "WARNING: Could not list discussion comments"
    show_err issues
  elif [ -s "$TMP_DIR/issues.txt" ]; then cat "$TMP_DIR/issues.txt"; else echo "No discussion comments"; fi
else
  echo "WARNING: Could not fetch discussion comments"
  show_err issues
fi

echo ""
if [ "$UNADDRESSED" -gt 0 ] || [ "$UNRESOLVED" -gt 0 ]; then
  echo "BLOCKED: $UNADDRESSED unaddressed comment(s), $UNRESOLVED unresolved thread(s)"
  echo "   Reply to each comment and resolve each thread before declaring the PR ready"
  exit 1
else
  echo "All inline review comments have replies and all review threads are resolved"
  exit 0
fi
