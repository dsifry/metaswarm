#!/usr/bin/env bash
# tests/cli/test-pr-comments-check.sh
# bin/pr-comments-check.sh against a fake gh: exit 0 (all addressed), 1 (unaddressed
# comment or unresolved thread), 2 (API error). gh's stderr hints must never reach jq.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
PASS=0
FAIL=0
TMP_BASE="$(mktemp -d)"
DONE=0
trap 'rm -rf "${TMP_BASE:?}"; [ "$DONE" = 1 ] || { echo "ABORTED before summary" >&2; exit 1; }' EXIT

pass() { PASS=$((PASS + 1)); echo "  PASS: $1"; }
fail() { FAIL=$((FAIL + 1)); echo "  FAIL: $1"; }
indent() { while IFS= read -r l; do echo "      $l"; done <<<"$OUT"; }
expect_rc() { if [ "$RC" = "$2" ]; then pass "$1"; else fail "$1 (rc=$RC, want $2)"; indent; fi; }
expect_out() { case "$OUT" in *"$2"*) pass "$1" ;; *) fail "$1 (missing: $2)"; indent ;; esac; }
expect_no_out() { case "$OUT" in *"$2"*) fail "$1 (unexpected: $2)" ;; *) pass "$1" ;; esac; }

# Fake gh: answers from $D/<kind>.json; <kind>.fail makes that call exit 1.
# FAKE_GH_HINT=1 prints gh's multi-line hint on stderr for every api call, as gh 2.106 does.
mkdir -p "$TMP_BASE/bin"
cat >"$TMP_BASE/bin/gh" <<'GH'
#!/bin/bash
D="$FAKE_GH_DIR"
echo "$*" >>"$D/calls.log"
case "$1 $2" in
  "pr view") [ -n "${FAKE_GH_NO_PR:-}" ] && exit 1; echo 7; exit 0 ;;
  "repo view") case "$*" in *owner*) echo acme ;; *) echo widgets ;; esac; exit 0 ;;
esac
[ "$1" = api ] || exit 1
# Every list call must paginate, and the GraphQL query must page with $endCursor.
case " $* " in *" --paginate "*) ;; *) echo "fake gh: api call without --paginate: $*" >&2; exit 1 ;; esac
case "$*" in *graphql*) case "$*" in *'after:$endCursor'*) ;; *) echo "fake gh: GraphQL query does not page with \$endCursor" >&2; exit 1 ;; esac ;; esac
if [ "${FAKE_GH_HINT:-}" = 1 ]; then
  printf 'hint: if you need to wait for this pull request, use this instead of polling:\n    gh event listen --resource x\n  - It prints the first event\n' >&2
fi
case "$*" in
  *graphql*) k=threads ;;
  *pulls/7/comments*) k=comments ;;
  *pulls/7/reviews*) k=reviews ;;
  *issues/7/comments*) k=issues ;;
  *) exit 1 ;;
esac
if [ -f "$D/$k.fail" ]; then echo "HTTP 502: Bad Gateway" >&2; exit 1; fi
cat "$D/$k.json"
GH
chmod +x "$TMP_BASE/bin/gh"

N=0
# new_case: fresh fake-gh data dir with empty, all-clear answers.
new_case() {
  N=$((N + 1))
  D="$TMP_BASE/c$N"
  mkdir -p "$D"
  echo '[]' >"$D/comments.json"
  echo '[]' >"$D/reviews.json"
  echo '[]' >"$D/issues.json"
  thread_page '' false >"$D/threads.json"
}
# thread_page <nodes-json> <hasNextPage>
thread_page() {
  printf '{"data":{"repository":{"pullRequest":{"reviewThreads":{"pageInfo":{"hasNextPage":%s,"endCursor":null},"nodes":[%s]}}}}}\n' "$2" "$1"
}
thread() { # thread <resolved> <path> <line|null> <author> <body>
  printf '{"id":"T","isResolved":%s,"isOutdated":false,"path":"%s","line":%s,"originalLine":3,"comments":{"nodes":[{"author":{"login":"%s"},"body":"%s"}]}}' "$1" "$2" "$3" "$4" "$5"
}
comment() { # comment <id> <in_reply_to|null> <login> <body>
  printf '{"id":%s,"in_reply_to_id":%s,"user":{"login":"%s"},"body":"%s"}' "$1" "$2" "$3" "$4"
}

run_check() {
  RC=0
  OUT="$(cd "$TMP_BASE" && PATH="$TMP_BASE/bin:$PATH" FAKE_GH_DIR="$D" bash "$REPO_ROOT/bin/pr-comments-check.sh" "$@" 2>&1)" || RC=$?
}

echo "=== pr-comments-check.sh ==="

# 1. All clear, with gh's stderr hint on every call (the reported crash).
new_case
printf '[%s,%s]\n' "$(comment 11 null coderabbitai 'Fix this')" "$(comment 12 11 dsifry 'Fixed in abc')" >"$D/comments.json"
thread_page "$(thread true bin/a.sh 4 coderabbitai 'Fix this')" false >"$D/threads.json"
echo '[{"user":{"login":"coderabbitai"},"body":"Summary"}]' >"$D/issues.json"
FAKE_GH_HINT=1 run_check 7
expect_rc "stderr hint: all addressed exits 0" 0
expect_no_out "stderr hint never reaches jq" "parse error"
expect_out "replied comment reported OK" "OK: Comment 11 by coderabbitai - 1 reply(s)"
expect_out "thread section reports none unresolved" "All review threads are resolved"
expect_out "discussion comments listed" "INFO: coderabbitai: Summary"

# 2. Unreplied inline comment exits 1.
new_case
printf '[%s]\n' "$(comment 21 null cursor 'Null deref')" >"$D/comments.json"
thread_page "$(thread true bin/b.sh 9 cursor 'Null deref')" false >"$D/threads.json"
run_check 7
expect_rc "unreplied comment exits 1" 1
expect_out "unreplied comment named" "UNADDRESSED: Comment 21 by cursor"

# 3. Replied but unresolved thread exits 1 and names the thread.
new_case
printf '[%s,%s]\n' "$(comment 31 null greptile 'Race here')" "$(comment 32 31 dsifry 'Fixed')" >"$D/comments.json"
thread_page "$(thread false lib/x.js 42 greptile 'Race here')" false >"$D/threads.json"
run_check 7
expect_rc "unresolved thread exits 1" 1
expect_out "unresolved thread named with path:line and author" "UNRESOLVED: lib/x.js:42 by greptile"
expect_out "summary counts the thread" "1 unresolved thread(s)"

# 4. Outdated unresolved thread (line null) falls back to originalLine.
new_case
thread_page "$(thread false lib/y.js null coderabbitai 'Old note')" false >"$D/threads.json"
run_check 7
expect_rc "outdated unresolved thread exits 1" 1
expect_out "outdated thread uses originalLine" "UNRESOLVED: lib/y.js:3 by coderabbitai"

# 5. Paginated REST and GraphQL output (concatenated pages) is merged.
new_case
printf '[%s]\n[%s]\n' "$(comment 51 null coderabbitai 'A')" "$(comment 52 51 dsifry 'Done')" >"$D/comments.json"
{ thread_page "$(thread true a.sh 1 coderabbitai 'A')" true; thread_page "$(thread false b.sh 2 cursor 'B')" false; } >"$D/threads.json"
run_check 7
expect_rc "unresolved thread on page 2 exits 1" 1
expect_out "reply on page 2 counted" "OK: Comment 51 by coderabbitai - 1 reply(s)"
expect_out "thread on page 2 found" "UNRESOLVED: b.sh:2 by cursor"

# 6. Comments API failure exits 2 and shows gh's error.
new_case
touch "$D/comments.fail"
run_check 7
expect_rc "comments API failure exits 2" 2
expect_out "API error shows gh stderr" "HTTP 502"

# 7. GraphQL failure exits 2.
new_case
touch "$D/threads.fail"
run_check 7
expect_rc "threads API failure exits 2" 2
expect_out "threads API error reported" "Failed to fetch review threads"

# 8. Malformed JSON exits 2, not a jq crash code.
new_case
echo 'not json' >"$D/comments.json"
run_check 7
expect_rc "malformed comments JSON exits 2" 2

# 9. Discussion-comment failure only warns.
new_case
touch "$D/issues.fail"
run_check 7
expect_rc "discussion fetch failure still exits 0" 0
expect_out "discussion fetch failure warns" "WARNING: Could not fetch discussion comments"

# 10. Outside-diff-range review bodies are surfaced.
new_case
echo '[{"id":901,"user":{"login":"coderabbitai"},"body":"<summary>⚠️ Outside diff range comments (2)</summary>"}]' >"$D/reviews.json"
run_check 7
expect_rc "outside-diff note alone does not block" 0
expect_out "outside-diff review surfaced" "Review 901 by coderabbitai has outside-diff-range comments"

# 11. PR number defaults to the current branch's PR; GraphQL gets owner/repo/pr.
new_case
run_check
expect_rc "default PR number exits 0" 0
expect_out "default PR number used" "Checking PR #7"
# owner and repo go as strings (-f): -F would send a repo named 2048 as a number.
if grep -q -- '-f owner=acme' "$D/calls.log" && grep -q -- '-f repo=widgets' "$D/calls.log" && grep -q 'owner=acme' "$D/calls.log" && grep -q 'repo=widgets' "$D/calls.log" && grep -q 'pr=7' "$D/calls.log"; then
  pass "GraphQL query receives owner, repo and PR number"
else
  fail "GraphQL query receives owner, repo and PR number"; sed 's/^/      /' "$D/calls.log"
fi

# 12. Mirror matches.
if cmp -s "$REPO_ROOT/bin/pr-comments-check.sh" "$REPO_ROOT/skills/setup/bin/pr-comments-check.sh"; then
  pass "skills/setup/bin mirror matches bin/"
else
  fail "skills/setup/bin mirror matches bin/"
fi

# 13. Valid JSON of the wrong shape fails closed (exit 2), never a false 0.
new_case
echo '{"message":"weird"}' >"$D/comments.json"
run_check 7
expect_rc "comments object instead of array exits 2" 2
new_case
printf '[%s,"junk"]\n' "$(comment 131 null cursor 'Unreplied')" >"$D/comments.json"
run_check 7
expect_rc "comments array with a non-object entry exits 2" 2
new_case
thread_page '"junk"' false >"$D/threads.json"
run_check 7
expect_rc "thread node that is not an object exits 2" 2

# 14. A null user (deleted account) does not shift columns or hide an unreplied comment.
new_case
echo '[{"id":141,"in_reply_to_id":null,"user":null,"body":"Unreplied"}]' >"$D/comments.json"
run_check 7
expect_rc "unreplied comment with null user exits 1" 1
expect_out "null user shown as unknown" "UNADDRESSED: Comment 141 by unknown"

# 15. Usage error (no PR found) exits 2: the check did not run.
new_case
RC=0
OUT="$(cd "$TMP_BASE" && PATH="$TMP_BASE/bin:$PATH" FAKE_GH_DIR="$D" FAKE_GH_NO_PR=1 bash "$REPO_ROOT/bin/pr-comments-check.sh" 2>&1)" || RC=$?
expect_rc "no PR found exits 2" 2

# 16. Empty or null output from a successful gh call fails closed (exit 2).
new_case; : >"$D/comments.json"; FAKE_GH_HINT=1 run_check 7
expect_rc "empty comments output exits 2" 2
expect_no_out "error after a successful gh call omits gh's hint" "hint: if you need to wait"
new_case; echo null >"$D/comments.json"; run_check 7
expect_rc "null comments output exits 2" 2
new_case; : >"$D/threads.json"; run_check 7
expect_rc "empty threads output exits 2" 2
new_case; echo '{"data":{"repository":{"pullRequest":{"reviewThreads":{"nodes":{}}}}}}' >"$D/threads.json"; run_check 7
expect_rc "threads nodes as an object exits 2" 2
new_case; thread_page '{"isResolved":"false","path":"a.sh","line":1,"comments":{"nodes":[]}}' false >"$D/threads.json"; run_check 7
expect_rc "string isResolved exits 2" 2

# 17. An empty login cannot shift columns: an unreplied comment with body "3" still blocks.
new_case
echo '[{"id":171,"in_reply_to_id":null,"user":{"login":""},"body":"3"}]' >"$D/comments.json"
run_check 7
expect_rc "empty login with digit body exits 1" 1
expect_out "empty login shown as unknown" "UNADDRESSED: Comment 171 by unknown"

# 18. A failed reviews fetch only warns.
new_case; touch "$D/reviews.fail"; run_check 7
expect_rc "reviews fetch failure still exits 0" 0
expect_out "reviews fetch failure warns" "WARNING: Could not fetch reviews"

# 19. Missing jq exits 2.
new_case
mkdir -p "$TMP_BASE/nojq"
RC=0
OUT="$(cd "$TMP_BASE" && PATH="$TMP_BASE/nojq" FAKE_GH_DIR="$D" /bin/bash "$REPO_ROOT/bin/pr-comments-check.sh" 7 2>&1)" || RC=$?
expect_rc "missing jq exits 2" 2
expect_out "missing jq explained" "jq is required"

# 20. Tabs and newlines in a body stay inside the body column.
new_case
echo '[{"id":201,"in_reply_to_id":null,"user":{"login":"cursor"},"body":"a\tb\nc"}]' >"$D/comments.json"
run_check 7
expect_rc "body with tab and newline still blocks" 1
expect_out "body with tab and newline printed on one line" "   a b c..."

# 21. Whitespace-only output fails closed; a comment without a numeric id is an error.
new_case; printf '\n' >"$D/threads.json"; run_check 7
expect_rc "whitespace-only threads output exits 2" 2
new_case; echo '[{"foo":1}]' >"$D/comments.json"; run_check 7
expect_rc "comment without an id exits 2" 2

# 22. A listing that fails to render warns instead of looking empty.
new_case
echo '[{"id":221,"user":{"login":"coderabbitai"},"body":5}]' >"$D/reviews.json"
echo '[{"user":{"login":"coderabbitai"},"body":5}]' >"$D/issues.json"
FAKE_GH_HINT=1 run_check 7
expect_rc "unrenderable reviews and discussion do not block" 0
expect_out "unrenderable reviews warn" "WARNING: Could not list reviews"
expect_no_out "unrenderable reviews are not shown as none" "=== Outside Diff Range Comments (review bodies) ===
None"
expect_out "unrenderable discussion warns" "WARNING: Could not list discussion comments"
expect_no_out "unrenderable discussion is not shown as empty" "No discussion comments"
expect_no_out "listing warnings do not repeat gh's success hint" "hint: if you need to wait"

# 23. CHANGELOG: the fix is in the top release section.
# Select the section by its exact heading, so later releases above it do not matter.
SECTION="$(awk '/^## 0\.99\.3$/{on=1; print; next} /^## /{on=0} on' "$REPO_ROOT/CHANGELOG.md")"
case "$SECTION" in
  *'## 0.99.3'*'pr-comments-check.sh'*'unresolved review thread'*'delete it and re-run `/setup`'*) pass "CHANGELOG 0.99.3 entry covers the crash and the thread check" ;;
  *) fail "CHANGELOG 0.99.3 entry covers the crash and the thread check" ;;
esac

echo ""
echo "Results: $PASS passed, $FAIL failed"
DONE=1
[ "$FAIL" -eq 0 ]
