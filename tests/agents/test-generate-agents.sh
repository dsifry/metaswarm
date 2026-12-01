#!/usr/bin/env bash
# tests/agents/test-generate-agents.sh
# Tests for bin/metaswarm-agents.sh (generate / check / clean) and models.yaml parsing.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
TOOL="$REPO_ROOT/bin/metaswarm-agents.sh"
FIXTURE="$SCRIPT_DIR/fixtures/models.yaml"
ROLES="design-reviewer plan-reviewer codebase-researcher deep-researcher deep-researcher-second citation-checker researcher planner mechanical-coder coder supercoder debugger security-coder adversarial-reviewer pr-shepherd-agent knowledge-curator-agent"
VERSION="$(sed -n 's/.*"version"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$REPO_ROOT/.claude-plugin/plugin.json" | head -1)"
PASS=0
FAIL=0
TMP_BASE="$(mktemp -d)"
# bash 3.2 exits with the EXIT trap's status (0) when `set -u` aborts the script,
# so a crash would look like a pass. DONE is set only after the summary runs.
DONE=0
trap 'rm -rf "${TMP_BASE:?}"; [ "$DONE" = 1 ] || { echo "ABORTED before summary" >&2; exit 1; }' EXIT

pass() { PASS=$((PASS + 1)); echo "  PASS: $1"; }
fail() { FAIL=$((FAIL + 1)); echo "  FAIL: $1"; }
check() { if [ "$2" = "0" ]; then pass "$1"; else fail "$1"; fi; }

N=0
new_proj() {
  N=$((N + 1))
  P="$TMP_BASE/p$N"
  mkdir -p "$P/.metaswarm"
  git -C "$P" init -q
  if [ "${1:-fixture}" = "fixture" ]; then cp "$FIXTURE" "$P/.metaswarm/models.yaml"; fi
}

# run <args...> in $P; sets OUT and RC
run() {
  RC=0
  OUT="$(cd "$P" && CLAUDE_PLUGIN_ROOT="$REPO_ROOT" bash "$TOOL" "$@" 2>&1)" || RC=$?
}

agent_file() { echo "$P/.claude/agents/metaswarm-$1.md"; }
plugin_model() { sed -n 's/^model: //p' "$REPO_ROOT/agents/$1.md" | head -1; }
count_agents() { ls "$P/.claude/agents" 2>/dev/null | wc -l | tr -d ' '; }
has() { printf '%s' "$OUT" | grep -qF -- "$1"; }

sha() { if command -v shasum >/dev/null 2>&1; then shasum -a 256; else sha256sum; fi | cut -d' ' -f1; }

echo "Running metaswarm-agents.sh tests..."

echo "Test 1: generate writes expected files"
new_proj
run generate
check "generate exits 0" "$RC"
all_present=0
for r in $ROLES; do [ -f "$(agent_file $r)" ] || all_present=1; done
check "one file per roster role" "$all_present"
f="$(agent_file coder)"
grep -q '^name: metaswarm-coder$' "$f" && pass "name is project-scoped" || fail "name is project-scoped"
grep -q '^model: haiku$' "$f" && pass "model comes from models.yaml" || fail "model comes from models.yaml"
desc="$(sed -n 's/^description: //p' "$REPO_ROOT/agents/coder.md" | head -1)"
grep -qF "description: $desc" "$f" && pass "description from plugin" || fail "description from plugin"
f="$(agent_file design-reviewer)"
grep -q '^disallowedTools: Write, Edit, NotebookEdit$' "$f" && pass "disallowedTools from plugin" || fail "disallowedTools from plugin"
body_line="$(sed -n '/^# Design Reviewer/p' "$REPO_ROOT/agents/design-reviewer.md" | head -1)"
[ "$(grep -cF "$body_line" "$f")" = "1" ] && pass "plugin body copied once" || fail "plugin body copied once"
hdr="$(grep '^<!-- generated-by: metaswarm ' "$f")"
case "$hdr" in
  "<!-- generated-by: metaswarm v$VERSION sha256:"*" — edit .metaswarm/models.yaml, not this file -->") pass "header has plugin version" ;;
  *) fail "header has plugin version: $hdr" ;;
esac
# header sits right after the frontmatter; hash covers everything else
second_dash="$(grep -n '^---$' "$f" | sed -n '2p' | cut -d: -f1)"
sed -n "$((second_dash + 1))p" "$f" | grep -q '^<!-- generated-by: metaswarm ' && pass "header is first body line" || fail "header is first body line"
want="$(awk '!d && /^<!-- generated-by: metaswarm /{d=1;next}1' "$f" | sha)"
case "$hdr" in *"sha256:$want "*) pass "header hash covers the rest of the file" ;; *) fail "header hash covers the rest of the file" ;; esac

echo "Test 2: second run is byte-identical"
cp -R "$P/.claude/agents" "$TMP_BASE/snap$N"
run generate
check "second generate exits 0" "$RC"
diff -r "$P/.claude/agents" "$TMP_BASE/snap$N" >/dev/null && pass "output byte-identical" || fail "output byte-identical"

echo "Test 3: defaults and overrides"
[ "$(sed -n 's/^model: //p' "$(agent_file codebase-researcher)")" = "$(plugin_model codebase-researcher)" ] && pass "missing role gets plugin default" || fail "missing role gets plugin default"
grep -q '^model: opus$' "$(agent_file design-reviewer)" && pass "reviewer set to opus is opus" || fail "reviewer set to opus is opus"
grep -q '^model: claude-opus-4-5$' "$(agent_file plan-reviewer)" && pass "full model id accepted" || fail "full model id accepted"

echo "Test 4: parse errors exit 2 with line number and write nothing"
parse_case() { # desc, expected line, yaml
  new_proj none
  printf '%b' "$3" > "$P/.metaswarm/models.yaml"
  run generate
  [ "$RC" = "2" ] && has "models.yaml:$2:" && [ ! -d "$P/.claude/agents" ] && pass "$1" || fail "$1 (rc=$RC out=$OUT)"
}
parse_case "flow map" 2 'roles:\n  coder: {claude: opus}\n'
parse_case "tab" 2 'roles:\n\tcoder:\n'
parse_case "odd indentation" 2 'roles:\n coder:\n'
parse_case "too-deep indentation" 4 'roles:\n  coder:\n    claude: opus\n      x: y\n'
parse_case "unknown top-level key" 1 'bogus:\n'
parse_case "unknown role" 2 'roles:\n  validator:\n    claude: opus\n'
parse_case "unknown host key" 3 'roles:\n  coder:\n    openai: gpt\n'
parse_case "bad claude value" 3 'roles:\n  coder:\n    claude: gpt-4\n'
parse_case "non-integer after_failures" 3 'escalation:\n  coder:\n    after_failures: two\n'

echo "Test 5: empty or comment-only models.yaml means defaults"
new_proj none
printf '# only a comment\n\n' > "$P/.metaswarm/models.yaml"
run generate
check "empty-ish file exits 0" "$RC"
ok=0
for r in $ROLES; do [ "$(sed -n 's/^model: //p' "$(agent_file $r)")" = "$(plugin_model $r)" ] || ok=1; done
check "all roles use plugin defaults" "$ok"

echo "Test 6: no models.yaml"
new_proj none
run generate
[ "$RC" = "0" ] && has "no models.yaml — using plugin defaults; run /setup to customize" && [ ! -d "$P/.claude" ] && pass "message, no writes, exit 0" || fail "no models.yaml (rc=$RC out=$OUT)"

echo "Test 7: check"
new_proj
run generate
run check
check "clean tree exits 0" "$RC"
f="$(agent_file coder)"
echo "extra" >> "$f"
run check
[ "$RC" = "1" ] && has "hand-edited" && has "metaswarm-coder.md" && pass "hand-edited detected" || fail "hand-edited detected ($OUT)"
run generate
[ "$RC" = "1" ] && has "metaswarm-coder.md" && pass "generate refuses hand-edited file" || fail "generate refuses hand-edited file ($OUT)"
grep -q '^extra$' "$f" && pass "hand edit preserved without --force" || fail "hand edit preserved without --force"
run generate --force
[ "$RC" = "0" ] && ! grep -q '^extra$' "$f" && pass "--force overwrites hand-edited file" || fail "--force overwrites ($OUT)"
# stale: config changed
sed -i.bak 's/claude: haiku/claude: sonnet/' "$P/.metaswarm/models.yaml"; rm -f "$P/.metaswarm/models.yaml.bak"
run check
[ "$RC" = "1" ] && has "stale" && has "metaswarm-coder.md" && pass "config change is stale" || fail "config change is stale ($OUT)"
run generate
run check
check "regenerate clears stale" "$RC"
# stale: version in header differs (hash recomputed so it is not hand-edited)
rest="$(awk '!d && /^<!-- generated-by: metaswarm /{d=1;next}1' "$f")"
newhash="$(printf '%s\n' "$rest" | sha)"
sed -i.bak "s/^<!-- generated-by: metaswarm v[^ ]* sha256:[0-9a-f]*/<!-- generated-by: metaswarm v0.0.1 sha256:$newhash/" "$f"; rm -f "$f.bak"
run check
[ "$RC" = "1" ] && has "stale" && pass "old header version is stale" || fail "old header version is stale ($OUT)"
run generate
# missing
rm "$(agent_file planner)"
run check
[ "$RC" = "1" ] && has "missing" && has "metaswarm-planner.md" && pass "missing detected" || fail "missing detected ($OUT)"
run generate
# orphan
cp "$(agent_file coder)" "$P/.claude/agents/metaswarm-validator.md"
run check
[ "$RC" = "1" ] && has "orphan" && has "metaswarm-validator.md" && pass "orphan detected" || fail "orphan detected ($OUT)"

echo "Test 8: generate deletes only header-bearing orphans"
printf -- '---\nname: metaswarm-ghost\ndescription: mine\n---\nuser file\n' > "$P/.claude/agents/metaswarm-ghost.md"
run generate
[ ! -e "$P/.claude/agents/metaswarm-validator.md" ] && pass "header orphan deleted" || fail "header orphan deleted"
[ -e "$P/.claude/agents/metaswarm-ghost.md" ] && pass "headerless orphan-named file kept" || fail "headerless orphan-named file kept"

echo "Test 9: same-named user file is never overwritten"
new_proj
mkdir -p "$P/.claude/agents"
printf -- '---\nname: metaswarm-coder\ndescription: mine\n---\nuser coder\n' > "$P/.claude/agents/metaswarm-coder.md"
run generate
[ "$RC" = "1" ] && has "metaswarm-coder.md" && pass "exits 1 naming the file" || fail "exits 1 naming the file ($OUT)"
grep -q '^user coder$' "$P/.claude/agents/metaswarm-coder.md" && pass "user file untouched" || fail "user file untouched"
run generate --force
[ "$RC" = "1" ] && grep -q '^user coder$' "$P/.claude/agents/metaswarm-coder.md" && pass "untouched even with --force" || fail "untouched even with --force"

echo "Test 10: clean removes only header files"
new_proj
run generate
printf 'mine\n' > "$P/.claude/agents/my-own.md"
printf -- '---\nname: metaswarm-coder-custom\n---\nmine\n' > "$P/.claude/agents/metaswarm-custom.md"
run clean
check "clean exits 0" "$RC"
left="$(ls "$P/.claude/agents" | tr '\n' ' ')"
[ "$left" = "metaswarm-custom.md my-own.md " ] && pass "only generated files removed" || fail "only generated files removed: $left"

echo "Test 11: resolve_role_model is sourceable"
new_proj
got="$(cd "$P" && CLAUDE_PLUGIN_ROOT="$REPO_ROOT" bash -c ". '$TOOL'; resolve_role_model design-reviewer codex; resolve_role_model coder claude; resolve_role_model codebase-researcher claude; resolve_role_model codebase-researcher codex")"
[ "$got" = "$(printf 'gpt-5.3-codex\nhaiku\n%s\n' "$(plugin_model codebase-researcher)")" ] && pass "resolves config, then plugin default, empty for unset codex" || fail "resolve_role_model: $got"

echo "Test 12: check flags a same-named user-authored file (same verdict as generate)"
new_proj
run generate
printf -- '---\nname: metaswarm-coder\ndescription: mine\n---\nuser coder\n' > "$P/.claude/agents/metaswarm-coder.md"
run check
[ "$RC" = "1" ] && has "metaswarm-coder.md" && pass "check exits 1 naming the conflicting user file" || fail "check on user-authored conflict: rc=$RC $OUT"

echo "Test 13: resolve subcommand (process call, safe for adapters)"
new_proj
run resolve coder claude
[ "$RC" = "0" ] && [ "$OUT" = "haiku" ] && pass "resolve coder claude -> haiku" || fail "resolve coder claude: rc=$RC '$OUT'"
run resolve design-reviewer codex
[ "$OUT" = "gpt-5.3-codex" ] && pass "resolve design-reviewer codex" || fail "resolve design-reviewer codex: '$OUT'"
run resolve nosuchrole claude
[ "$RC" != "0" ] && pass "resolve unknown role fails" || fail "resolve unknown role should fail"

echo "Test 14: skills/commands resolve the script path (PLUGIN_ROOT is not set in other skills)"
BAD=""
for f in skills/status/SKILL.md skills/migrate/SKILL.md skills/setup/SKILL.md commands/update.md commands/metaswarm-update-version.md commands/metaswarm-setup.md; do
  grep -n 'metaswarm-agents.sh' "$REPO_ROOT/$f" | grep -v 'Do NOT copy' | grep -v -F 'command -v metaswarm-agents.sh' | grep -q . && BAD="$BAD $f"
done
[ -z "$BAD" ] && pass "every call site resolves metaswarm-agents.sh via PATH with plugin-root fallback" || fail "unresolved \${PLUGIN_ROOT} call sites:$BAD"

echo "Test 15: quoted YAML scalars are decoded (migration from quoted external-tools.yaml values)"
new_proj none
printf 'roles:\n  coder:\n    claude: "haiku"\n    codex: "gpt-5.3-codex"\n    gemini: \x27flash\x27\n' > "$P/.metaswarm/models.yaml"
run generate
check "generate accepts quoted claude model" "$RC"
grep -q '^model: haiku$' "$P/.claude/agents/metaswarm-coder.md" && pass "quoted claude value written unquoted" || fail "quoted claude value: $(grep '^model:' "$P/.claude/agents/metaswarm-coder.md")"
run resolve coder codex
[ "$OUT" = "gpt-5.3-codex" ] && pass "double-quoted codex value decoded" || fail "double-quoted codex: '$OUT'"
run resolve coder gemini
[ "$OUT" = "flash" ] && pass "single-quoted gemini value decoded" || fail "single-quoted gemini: '$OUT'"

echo "Test 16: check without models.yaml but with leftover generated agents reports them"
new_proj
run generate
rm "$P/.metaswarm/models.yaml"
run check
[ "$RC" = "1" ] && has "metaswarm-agents.sh clean" && pass "check flags leftover generated agents (exit 1, suggests clean)" || fail "leftover generated agents not flagged: rc=$RC $OUT"
new_proj none
run check
[ "$RC" = "0" ] && pass "check with no models.yaml and no generated agents exits 0" || fail "clean project check rc=$RC"

echo "Test 17: aligned values (multiple spaces after the colon) are trimmed"
new_proj none
printf 'roles:\n  coder:\n    claude:  haiku\n    codex:   gpt-5.3-codex\n    gemini:  "flash"\n' > "$P/.metaswarm/models.yaml"
run generate
check "generate accepts aligned claude value" "$RC"
grep -q '^model: haiku$' "$P/.claude/agents/metaswarm-coder.md" && pass "aligned claude value trimmed" || fail "aligned claude value"
run resolve coder codex
[ "$OUT" = "gpt-5.3-codex" ] && pass "aligned codex value trimmed" || fail "aligned codex: '$OUT'"
run resolve coder gemini
[ "$OUT" = "flash" ] && pass "aligned + quoted gemini value" || fail "aligned quoted gemini: '$OUT'"

echo "Test 18: npm package layout (no .claude-plugin/) takes the version from package.json"
# The npm package ships bin/ and agents/ but not .claude-plugin/ (see "files" in package.json).
PKG="$TMP_BASE/pkg"
mkdir -p "$PKG/bin"
cp "$TOOL" "$PKG/bin/"
cp -R "$REPO_ROOT/agents" "$PKG/agents"
printf '{\n  "name": "metaswarm",\n  "version": "7.8.9",\n  "dependencies": { "x": "1.0.0" }\n}\n' > "$PKG/package.json"
# run_pkg <args...> in $P against the package layout; sets OUT and RC
run_pkg() {
  RC=0
  OUT="$(cd "$P" && CLAUDE_PLUGIN_ROOT="$PKG" bash "$PKG/bin/metaswarm-agents.sh" "$@" 2>&1)" || RC=$?
}
new_proj
run_pkg generate
check "generate from a package layout exits 0" "$RC"
case "$OUT" in *"No such file"*) fail "generate printed a missing-file error: $OUT" ;; *) pass "no missing-file error" ;; esac
grep -q 'generated-by: metaswarm v7\.8\.9 ' "$(agent_file coder)" && pass "header carries the package.json version" || fail "header does not carry the package.json version"
run_pkg check
check "check from a package layout reports no drift" "$RC"
# plugin.json wins when both exist
mkdir -p "$PKG/.claude-plugin"
printf '{ "name": "metaswarm", "version": "4.5.6" }\n' > "$PKG/.claude-plugin/plugin.json"
new_proj
run_pkg generate
grep -q 'generated-by: metaswarm v4\.5\.6 ' "$(agent_file coder)" && pass "plugin.json version wins over package.json" || fail "plugin.json should win"
# neither file: fail clearly instead of writing an empty version
rm -f "$PKG/.claude-plugin/plugin.json" "$PKG/package.json"
new_proj
run_pkg generate
[ "$RC" = "3" ] && pass "no version file exits 3" || fail "no version file rc=$RC"
case "$OUT" in *"cannot read the metaswarm version"*) pass "no version file names the problem" ;; *) fail "no version message: $OUT" ;; esac
[ ! -e "$(agent_file coder)" ] && pass "no version file writes nothing" || fail "wrote an agent with no version"
# a package.json with no version must not make init_env fail for a caller that sources the script under set -e
printf '{ "name": "metaswarm" }\n' > "$PKG/package.json"
RC=0
OUT="$(cd "$P" && CLAUDE_PLUGIN_ROOT="$PKG" bash -c "set -euo pipefail; . '$PKG/bin/metaswarm-agents.sh'; resolve_role_model coder claude; echo sourced-ok" 2>&1)" || RC=$?
case "$RC:$OUT" in "0:"*sourced-ok) pass "sourced resolve works when no version can be read" ;; *) fail "sourced resolve rc=$RC out=$OUT" ;; esac
run_pkg resolve coder claude
check "resolve subcommand works when no version can be read" "$RC"

echo ""
echo "Results: $PASS passed, $FAIL failed"
DONE=1
[ "$FAIL" -eq 0 ] || exit 1
