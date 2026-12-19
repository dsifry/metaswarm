#!/usr/bin/env bash
# Read-only agent types must carry the "Strictly read-only" rule: their
# disallowedTools blocks Write and Edit but not Bash, so a failed cd once let
# a reviewer commit in the project repo.
set -u
REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
PASS=0; FAIL=0
check() { if [ "$2" = 0 ]; then PASS=$((PASS+1)); echo "  PASS: $1"; else FAIL=$((FAIL+1)); echo "  FAIL: $1"; fi; }
for f in "$REPO_ROOT"/agents/{adversarial-reviewer,plan-reviewer,design-reviewer,codebase-researcher,citation-checker}.md \
         "$REPO_ROOT"/skills/start/agents/{adversarial-reviewer,plan-reviewer,design-reviewer,codebase-researcher,citation-checker}.md; do
  a="${f#"$REPO_ROOT"/}"
  grep -q '^## Strictly read-only$' "$f"; check "$a: has a Strictly read-only section" "$?"
  grep -qF 'git add, git commit, git reset, git checkout, git stash' "$f"; check "$a: names the git commands it must not run" "$?"
  grep -qF 'cd <dir> && <command>' "$f"; check "$a: chains cd so a failed cd stops the command" "$?"
  grep -qF 'git -C <dir>' "$f"; check "$a: offers git -C" "$?"
done
echo ""; echo "Results: $PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
