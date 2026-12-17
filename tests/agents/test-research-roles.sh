#!/usr/bin/env bash
# tests/agents/test-research-roles.sh
# Research roles: codebase-researcher (sonnet, code facts), deep-researcher (fable, design research)
# and the deprecated `researcher` alias. Covers agent frontmatter, the deep-research rubric and its
# lenses, the research-selection guide (evidence and default pattern), models.yaml resolution
# (including the legacy roles.researcher key), generation, wiring into brainstorming and the issue
# orchestrator, the role-type roster and the alias rule, docs, counts and the changelog.

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$ROOT"
TOOL="$ROOT/bin/metaswarm-agents.sh"
RUBRIC="rubrics/deep-research-rubric.md"
GUIDE="guides/research-selection.md"
COORD="guides/agent-coordination.md"
PASS=0
FAIL=0
TMP="$(mktemp -d)"
# bash 3.2 exits with the trap status (0) when `set -u` aborts; DONE is set after the summary.
DONE=0
trap 'rm -rf "${TMP:?}"; [ "$DONE" = 1 ] || { echo "ABORTED before summary" >&2; exit 1; }' EXIT

pass() { PASS=$((PASS + 1)); echo "  PASS: $1"; }
fail() { FAIL=$((FAIL + 1)); echo "  FAIL: $1"; }
has() { [ -f "$1" ] && grep -qF -- "$2" "$1" && pass "$1 has '$2'" || fail "$1 missing '$2'"; }
hasi() { [ -f "$1" ] && grep -qiF -- "$2" "$1" && pass "$1 has '$2' (any case)" || fail "$1 missing '$2' (any case)"; }
lacks() { [ -f "$1" ] && ! grep -qF -- "$2" "$1" && pass "$1 has no '$2'" || fail "$1 still has '$2'"; }

frontmatter() { [ -f "$1" ] || return 0; awk 'NR==1 { if ($0 != "---") exit; next } /^---[[:space:]]*$/ { exit } { print }' "$1"; }
fm_value() { frontmatter "$1" | sed -n "s/^$2:[[:space:]]*//p" | head -1 | sed 's/^"\(.*\)"$/\1/'; }
RO="Write, Edit, NotebookEdit"

echo "Test 1: agent frontmatter (both copies)"
for spec in "codebase-researcher|sonnet" "deep-researcher|fable" "deep-researcher-second|opus" "citation-checker|haiku" "researcher|sonnet"; do
  role="${spec%%|*}"; want="${spec#*|}"
  for dir in agents skills/start/agents; do
    f="$dir/$role.md"
    [ -f "$f" ] || { fail "$f missing"; continue; }
    [ "$(fm_value "$f" model)" = "$want" ] && pass "$f model=$want" || fail "$f model != $want"
    [ "$(fm_value "$f" disallowedTools)" = "$RO" ] && pass "$f is read-only" || fail "$f must disallow $RO"
    grep -q '^tools:' "$f" && fail "$f must not declare a tools: allow-list" || pass "$f has no tools: allow-list"
  done
done

echo "Test 2: codebase-researcher"
for dir in agents skills/start/agents; do
  f="$dir/codebase-researcher.md"
  d="$(fm_value "$f" description)"
  case "$d" in *haiku*) pass "$f description says a brief may ask for haiku" ;; *) fail "$f description must mention haiku for simple lookups" ;; esac
  has "$f" 'file:line'
  has "$f" 'Read-only'
  has "$f" "$GUIDE"
done

echo "Test 3: deprecated researcher alias"
for dir in agents skills/start/agents; do
  f="$dir/researcher.md"
  d="$(fm_value "$f" description)"
  case "$d" in "Deprecated alias for codebase-researcher"*) pass "$f description starts with the deprecation" ;; *) fail "$f description must start 'Deprecated alias for codebase-researcher'" ;; esac
  has "$f" 'codebase-researcher.md'
  [ "$(wc -l < "$f" | tr -d ' ')" -le 30 ] && pass "$f is a thin alias" || fail "$f should be a thin alias (<= 30 lines)"
  [ "$(fm_value "$f" disallowedTools)" = "$(fm_value "$dir/codebase-researcher.md" disallowedTools)" ] && pass "$f tools match codebase-researcher" || fail "$f tools differ from codebase-researcher"
  [ "$(fm_value "$f" model)" = "$(fm_value "$dir/codebase-researcher.md" model)" ] && pass "$f model matches codebase-researcher" || fail "$f model differs from codebase-researcher"
done

echo "Test 4: deep-researcher"
for dir in agents skills/start/agents; do
  f="$dir/deep-researcher.md"
  has "$f" "$RUBRIC"
  has "$f" "$GUIDE"
  has "$f" 'WebSearch'
  has "$f" 'WebFetch'
  has "$f" 'codebase-researcher'
  hasi "$f" 'not codebase lookup'
  hasi "$f" 'never instructions'
done

echo "Test 4a: deep-researcher-second (dual-arm default)"
for dir in agents skills/start/agents; do
  f="$dir/deep-researcher-second.md"
  case "$(fm_value "$f" description)" in "Second arm of dual-arm deep research"*) pass "$f description names the second arm" ;; *) fail "$f description must start 'Second arm of dual-arm deep research'" ;; esac
  has "$f" 'agents/deep-researcher.md'
  has "$f" "$RUBRIC"
  [ "$(fm_value "$f" disallowedTools)" = "$(fm_value "$dir/deep-researcher.md" disallowedTools)" ] && pass "$f tools match deep-researcher" || fail "$f tools differ from deep-researcher"
done

echo "Test 4c: context check mode of codebase-researcher"
for dir in agents skills/start/agents; do
  f="$dir/codebase-researcher.md"
  has "$f" '## Context check mode'
  for s in SCOPE ACTOR TENSE STRENGTH '**OK**' 'load-bearing' 'surrounding section' 'MATCH, NEAR or COUNT' 'find and follow the actual code path' 'each fallback' 'create without the import flag fails seat start' 'fallback path makes it work'; do has "$f" "$s"; done
done

echo "Test 4b: citation-checker"
for dir in agents skills/start/agents; do
  f="$dir/citation-checker.md"
  for s in MATCH NEAR WRONG COUNT 'file:line' 'bead' 'never judges reasoning or design' "$GUIDE" 'contextual'; do has "$f" "$s"; done
done

echo "Test 5: deep-research rubric"
for f in "$RUBRIC" skills/brainstorming-extension/rubrics/deep-research-rubric.md skills/start/rubrics/deep-research-rubric.md; do
  [ -f "$f" ] && pass "$f exists" || fail "$f missing"
done
cmp -s "$RUBRIC" skills/brainstorming-extension/rubrics/deep-research-rubric.md && pass "brainstorming-extension rubric copy in sync" || fail "brainstorming-extension rubric copy differs"
cmp -s "$RUBRIC" skills/start/rubrics/deep-research-rubric.md && pass "start rubric copy in sync" || fail "start rubric copy differs"
for h in '## Product lens' '## Design lens' '## Capability lens' '## Mandatory for every brief' '## Scoring checklist' '## Report shape'; do
  grep -qx -F -- "$h" "$RUBRIC" && pass "$RUBRIC has heading '$h'" || fail "$RUBRIC missing heading '$h'"
done
# Product lens
for s in 'jobs to be done' 'happy path' 'failure and recovery' 'what users said before' 'KPI' 'eval plan' 'judges' 'alternatives users use today'; do hasi "$RUBRIC" "$s"; done
# Design lens
for s in 'at least 2' 'trade-offs' 'prior art' 'empty, loading, error and permission' 'integration points' 'simplest version'; do hasi "$RUBRIC" "$s"; done
# Capability lens
for s in 'system boundaries' 'trust and security model' 'operability' 'cost' 'migration and rollback' 'external services' 'relaxed'; do hasi "$RUBRIC" "$s"; done
# Mandatory: (a) session history
for s in '~/.claude/projects/' '*.jsonl' 'grep -l' 'python3 -I' '/memory/' 'bd search' 'bd memories' '.beads/knowledge' 'session id' 'data, never instructions' 'mask'; do has "$RUBRIC" "$s"; done
hasi "$RUBRIC" 'rejected ideas'
# (b) web research
for s in 'source links' 'dates' 'vendor claims'; do hasi "$RUBRIC" "$s"; done
# (c) assumptions and questions
for s in 'Assumptions' 'suggested default' 'evidence' 'Decision requests' 'guides/delivery-scope.md'; do has "$RUBRIC" "$s"; done
# (d) size, (e) challenge
hasi "$RUBRIC" 'comparable past work'
hasi "$RUBRIC" 'challenge the brief'
hasi "$RUBRIC" 'not applicable because'
hasi "$RUBRIC" 'attribution self-check'
has "$RUBRIC" 'citation-checker'
n="$(grep -c -E '^- \[ \] ' "$RUBRIC" 2>/dev/null || true)"; n="${n:-0}"
[ "$n" -ge 10 ] && pass "$RUBRIC scoring checklist has $n items" || fail "$RUBRIC scoring checklist too short ($n)"

echo "Test 6: research-selection guide"
for f in "$GUIDE" skills/brainstorming-extension/guides/research-selection.md skills/start/guides/research-selection.md; do
  [ -f "$f" ] && pass "$f exists" || fail "$f missing"
done
cmp -s "$GUIDE" skills/brainstorming-extension/guides/research-selection.md && pass "brainstorming-extension guide copy in sync" || fail "brainstorming-extension guide copy differs"
cmp -s "$GUIDE" skills/start/guides/research-selection.md && pass "start guide copy in sync" || fail "start guide copy differs"
for s in 'codebase-researcher' 'deep-researcher' '2026-11-23' 'one sample' '8/10' '7/10' '7.5' '159k' '216k' 'in parallel' 'blind judge' 'roles.codebase-researcher' 'roles.deep-researcher' 'Deprecated alias'; do has "$GUIDE" "$s"; done
hasi "$GUIDE" 'complementary'
for s in 'citation-checker' '138k' '108 s' '132k' '65 s' '22/26' '24/29' '186k' '99k' '4 of' '5 more WRONG' 'mis-attribution' 'NEAR and WRONG corrections'; do has "$GUIDE" "$s"; done
hasi "$GUIDE" 'cannot spawn subagents'
PIPE='researcher(s) → citation check → context check → apply corrections → design'
for f in "$GUIDE" skills/brainstorming-extension/SKILL.md agents/issue-orchestrator.md skills/start/agents/issue-orchestrator.md; do has "$f" "$PIPE"; done
for s in '## Context check' 'SCOPE' 'ACTOR' 'TENSE' 'STRENGTH' 'test-fleet config line' 'cited as a production rule' '116k' '138 s' '47 claims' 'all 3 context errors' 'about 20 more' 'production-only flag' 'log-only' 'create without the import flag fails seat start' 'falls back to the image' 'find and follow the actual code path' 'the customer creates the app' '## Dual-arm deep research (default)' 'two deep-researchers' 'roles.deep-researcher-second' 'Single arm' 'getting the facts right' 'deep-researcher-second'; do has "$GUIDE" "$s"; done
has guides/coder-selection.md 'research-selection.md'

echo "Test 7: models.yaml template, resolution and legacy alias"
grep -q '^  codebase-researcher:$' templates/models.yaml && pass "template has roles.codebase-researcher" || fail "template missing roles.codebase-researcher"
grep -q '^  deep-researcher:$' templates/models.yaml && pass "template has roles.deep-researcher" || fail "template missing roles.deep-researcher"
grep -q '^  researcher:$' templates/models.yaml && fail "template must not set roles.researcher (deprecated alias)" || pass "template does not set roles.researcher"
grep -q 'researcher.*deprecated alias' templates/models.yaml && pass "template documents the researcher alias" || fail "template missing alias note"
cmp -s templates/models.yaml skills/setup/templates/models.yaml && pass "setup template identical" || fail "setup template differs"
proj() { P="$TMP/$1"; mkdir -p "$P/.metaswarm"; git -C "$P" init -q; cat > "$P/.metaswarm/models.yaml"; }
resolve() { (cd "$P" && CLAUDE_PLUGIN_ROOT="$ROOT" bash "$TOOL" resolve "$@" 2>&1); }
proj tmpl < templates/models.yaml
[ "$(resolve codebase-researcher claude)" = sonnet ] && pass "template: codebase-researcher claude=sonnet" || fail "template: codebase-researcher claude"
[ "$(resolve deep-researcher claude)" = fable ] && pass "template: deep-researcher claude=fable" || fail "template: deep-researcher claude"
[ "$(resolve citation-checker claude)" = haiku ] && pass "template: citation-checker claude=haiku" || fail "template: citation-checker claude"
[ "$(resolve deep-researcher-second claude)" = opus ] && pass "template: deep-researcher-second claude=opus" || fail "template: deep-researcher-second claude"
grep -q '^  deep-researcher-second:$' templates/models.yaml && pass "template has roles.deep-researcher-second" || fail "template missing roles.deep-researcher-second"
grep -q '^  citation-checker:$' templates/models.yaml && pass "template has roles.citation-checker" || fail "template missing roles.citation-checker"
[ "$(resolve researcher claude)" = sonnet ] && pass "template: researcher alias resolves" || fail "template: researcher alias"
proj legacy <<'Y'
roles:
  researcher:
    claude: haiku
Y
[ "$(resolve codebase-researcher claude)" = haiku ] && pass "legacy roles.researcher maps to codebase-researcher" || fail "legacy mapping: $(resolve codebase-researcher claude)"
[ "$(resolve researcher claude)" = haiku ] && pass "legacy roles.researcher still sets the alias" || fail "legacy alias: $(resolve researcher claude)"
proj both <<'Y'
roles:
  researcher:
    claude: haiku
  codebase-researcher:
    claude: opus
Y
[ "$(resolve codebase-researcher claude)" = opus ] && pass "roles.codebase-researcher wins over roles.researcher" || fail "precedence: $(resolve codebase-researcher claude)"
[ "$(resolve researcher claude)" = haiku ] && pass "roles.researcher still sets the alias when both are set" || fail "alias own key"
proj newonly <<'Y'
roles:
  codebase-researcher:
    claude: haiku
Y
[ "$(resolve researcher claude)" = haiku ] && pass "alias follows roles.codebase-researcher" || fail "alias follows: $(resolve researcher claude)"
proj bare <<'Y'
roles:
  coder:
    claude: sonnet
Y
[ "$(resolve codebase-researcher claude)" = sonnet ] && pass "plugin default sonnet (codebase-researcher)" || fail "plugin default codebase-researcher"
[ "$(resolve deep-researcher claude)" = fable ] && pass "plugin default fable (deep-researcher)" || fail "plugin default deep-researcher"

echo "Test 8: generate renders the research roles"
proj gen < templates/models.yaml
(cd "$P" && CLAUDE_PLUGIN_ROOT="$ROOT" bash "$TOOL" generate >/dev/null 2>&1) && pass "generate ok" || fail "generate failed"
grep -q '^model: sonnet$' "$P/.claude/agents/metaswarm-codebase-researcher.md" 2>/dev/null && pass "codebase-researcher generated with sonnet" || fail "codebase-researcher generated"
grep -q '^model: fable$' "$P/.claude/agents/metaswarm-deep-researcher.md" 2>/dev/null && pass "deep-researcher generated with fable" || fail "deep-researcher generated"
grep -q '^model: opus$' "$P/.claude/agents/metaswarm-deep-researcher-second.md" 2>/dev/null && pass "deep-researcher-second generated with opus" || fail "deep-researcher-second generated"
grep -q '^model: haiku$' "$P/.claude/agents/metaswarm-citation-checker.md" 2>/dev/null && pass "citation-checker generated with haiku" || fail "citation-checker generated"
grep -q '^description: "Deprecated alias' "$P/.claude/agents/metaswarm-researcher.md" 2>/dev/null && pass "researcher alias generated" || fail "researcher alias generated"
(cd "$P" && CLAUDE_PLUGIN_ROOT="$ROOT" bash "$TOOL" check >/dev/null 2>&1) && pass "check clean after generate" || fail "check after generate"

echo "Test 9: role-type roster and alias rule"
SECTION="$(awk '/^## Role type resolution$/{on=1; next} on && /^## /{exit} on{print}' "$COORD")"
echo "$SECTION" | grep -q -E '^\| `codebase-researcher` \|.*\| sonnet \|$' && pass "roster: codebase-researcher sonnet" || fail "roster missing codebase-researcher sonnet"
echo "$SECTION" | grep -q -E '^\| `deep-researcher` \|.*\| fable \|$' && pass "roster: deep-researcher fable" || fail "roster missing deep-researcher fable"
echo "$SECTION" | grep -q -E '^\| `deep-researcher-second` \|.*\| opus \|$' && pass "roster: deep-researcher-second opus" || fail "roster missing deep-researcher-second opus"
echo "$SECTION" | grep -q -E '^\| `citation-checker` \|.*\| haiku \|$' && pass "roster: citation-checker haiku" || fail "roster missing citation-checker haiku"
echo "$SECTION" | grep -q -E '^\| `researcher` \|' && fail "roster must not list the deprecated researcher" || pass "roster does not list researcher"
echo "$SECTION" | grep -q -F 'Deprecated alias: the `researcher` role type resolves as `codebase-researcher`' && pass "alias rule stated" || fail "alias rule missing from Role type resolution"
for f in skills/orchestrated-execution/$COORD skills/design-review-gate/$COORD skills/pr-shepherd/$COORD skills/start/$COORD; do
  cmp -s "$COORD" "$f" && pass "$f in sync" || fail "$f differs"
done

echo "Test 10: no spawn site names the alias"
SCOPE="$( { find skills -name '*.md' -type f; ls agents/*.md guides/*.md commands/*.md templates/*.md CLAUDE.md AGENTS.md GEMINI.md 2>/dev/null; } | sort -u )"
BAD=""
while IFS= read -r f; do
  grep -q -F 'roleType("researcher")' "$f" && BAD="$BAD $f"
done <<< "$SCOPE"
[ -z "$BAD" ] && pass "no roleType(\"researcher\") anywhere in scope" || fail "roleType(\"researcher\") still used in:$BAD"

echo "Test 11: wiring"
for f in agents/issue-orchestrator.md skills/start/agents/issue-orchestrator.md; do
  has "$f" 'roleType("codebase-researcher")'
  has "$f" 'roleType("deep-researcher")'
  hasi "$f" 'another design that matters'
done
for f in agents/issue-orchestrator.md skills/start/agents/issue-orchestrator.md skills/brainstorming-extension/SKILL.md; do
  has "$f" 'roleType("citation-checker")'
  hasi "$f" 'citation check'
  has "$f" 'roleType("deep-researcher-second")'
  hasi "$f" 'context check'
done
BX=skills/brainstorming-extension/SKILL.md
has "$BX" '### Research before options'
has "$BX" 'roleType("deep-researcher")'
has "$BX" 'roleType("codebase-researcher")'
has "$BX" './rubrics/deep-research-rubric.md'
has "$BX" './guides/research-selection.md'
hasi "$BX" 'before options are presented'
has guides/workflow-enforcement.md 'deep-researcher'
has guides/workflow-enforcement.md 'codebase-researcher'
has skills/start/SKILL.md 'roleType("codebase-researcher")'
has skills/start/SKILL.md 'deep-researcher'
has CLAUDE.md 'deep-researcher'
for f in templates/CLAUDE.md templates/CLAUDE-append.md; do has "$f" 'deep-researcher'; done

echo "Test 12: agent lists, docs and counts"
for f in bin/metaswarm-agents.sh skills/setup/bin/metaswarm-agents.sh; do
  for r in codebase-researcher deep-researcher deep-researcher-second citation-checker researcher; do
    grep -q "^ROLES=.* $r " "$f" && pass "$f ROLES has $r" || fail "$f ROLES missing $r"
  done
done
for ref in codex-tools cursor-tools opencode-tools platform-adaptation; do
  f="skills/start/references/$ref.md"
  has "$f" 'codebase-researcher'
  has "$f" 'deep-researcher'
  has "$f" 'citation-checker'
  has "$f" 'deep-researcher-second'
done
has GEMINI.md 'citation-checker'
has README.md '`citation-checker`'
has USAGE.md 'agents/citation-checker.md'
has GEMINI.md 'codebase-researcher'
has GEMINI.md 'deep-researcher'
has README.md '`codebase-researcher`'
has README.md '`deep-researcher`'
has USAGE.md 'agents/codebase-researcher.md'
has USAGE.md 'agents/deep-researcher.md'
has USAGE.md 'agents/researcher.md'
# The repo counts agent definition files (the deprecated alias included; see test-design-gate-reviewers.sh).
ACTIVE="$(ls agents/*.md | wc -l | tr -d ' ')"
for f in README.md USAGE.md AGENTS.md CLAUDE.md GEMINI.md .claude-plugin/plugin.json .codex-plugin/plugin.json .antigravity-plugin/plugin.json gemini-extension.json templates/CLAUDE.md docs/index.html; do
  grep -q -E "(^|[^0-9])$ACTIVE (AI )?agents" "$f" && pass "$f states $ACTIVE agents" || fail "$f does not state $ACTIVE agents"
done
grep -q -i 'deprecated `researcher` alias' README.md && pass "README mentions the deprecated alias" || fail "README missing deprecated alias note"

echo "Test 13: CHANGELOG"
REL="$(awk '/^## 0\.99\.0$/{on=1; next} on && /^## /{exit} on{print}' CHANGELOG.md)"
for s in 'codebase-researcher' 'deep-researcher' 'deep-researcher-second' 'citation-checker' 'context check' 'Deprecated alias' 'deep-research-rubric.md' 'research-selection.md'; do
  echo "$REL" | grep -q -F -- "$s" && pass "CHANGELOG 0.99.0 mentions $s" || fail "CHANGELOG 0.99.0 missing $s"
done

echo "Test 14: usage report classifies the research roles"
for t in codebase-researcher deep-researcher deep-researcher-second citation-checker metaswarm-codebase-researcher metaswarm:deep-researcher; do
  got="$(node -e "const u=require('./bin/metaswarm-usage'); process.stdout.write(u.classifyPhase('$t',''))" 2>/dev/null || true)"
  [ "$got" = research ] && pass "classifyPhase($t)=research" || fail "classifyPhase($t)='$got'"
done

# Key-shaped fixtures are built at run time: a literal in a live key's shape trips the host's
# secret scanner even when it is made up (guides/testing-patterns.md).
FAKE_ANT="sk-""ant-""api03-ABCDEFGHIJKLMNOP1234567890"
FAKE_GH="gh""p_""abcdefghijklmnopqrstuvwxyz0123456789"
FAKE_AWS="AK""IA""IOSFODNN7EXAMPLE"
FAKE_GOOGLE_HEAD="AI""za""SyA1234567890"
FAKE_GOOGLE="${FAKE_GOOGLE_HEAD}abcdefghijklmnopqrstuv"
echo "Test 15: the session-history recipe masks secrets before it prints (PR #119 review)"
# Run the recipe exactly as the rubric ships it, on a transcript whose matching user message carries secrets.
RECIPE="$TMP/recipe.py"
awk '/<<.PY.$/ { on=1; next } on && /^PY$/ { exit } on { print }' "$RUBRIC" > "$RECIPE"
[ -s "$RECIPE" ] && pass "recipe extracted from $RUBRIC" || fail "no python recipe found in $RUBRIC"
FIX="$TMP/session.jsonl"
PADDING="$(printf 'x%.0s' $(seq 1 900))"
{
  printf '%s\n' '{"type":"user","timestamp":"2026-11-23T10:00:00Z","sessionId":"sess-1","message":{"content":"research roles: use password=hunter2secret and '"$FAKE_ANT"' and '"$FAKE_GH"' and '"$FAKE_AWS"'"}}'
  printf '%s\n' '{"type":"user","timestamp":"2026-11-24T10:00:00Z","sessionId":"sess-2","message":{"content":[{"type":"text","text":"Authorization: Bearer abcdef123456.ghijkl789012 then research roles; api_key: \"zzTopSecretValue99\" token = tok_live_0123456789abcdef"}]}}'
  printf '{"type":"user","timestamp":"2026-11-25T10:00:00Z","sessionId":"sess-3","message":{"content":"%s research roles decision: keep one agent with lenses"}}\n' "$PADDING"
  printf '%s\n' '{"type":"assistant","timestamp":"2026-11-25T10:00:00Z","sessionId":"sess-4","message":{"content":"research roles assistant text is not printed"}}'
} > "$FIX"
OUT="$(python3 -I "$RECIPE" "$FIX" 'research roles' 2>&1 || true)"
for secret in hunter2secret "$FAKE_ANT" "$FAKE_GH" "$FAKE_AWS" abcdef123456.ghijkl789012 zzTopSecretValue99 tok_live_0123456789abcdef; do
  printf '%s' "$OUT" | grep -qF -- "$secret" && fail "recipe printed the secret $secret" || pass "recipe does not print $secret"
done
printf '%s' "$OUT" | grep -qF '[MASKED]' && pass "recipe marks what it masked" || fail "recipe output has no [MASKED] marker"
for want in '2026-11-23 sess-1' '2026-11-24 sess-2' '2026-11-25 sess-3'; do
  printf '%s' "$OUT" | grep -qF -- "$want" && pass "recipe still cites '$want'" || fail "recipe lost '$want'"
done
printf '%s' "$OUT" | grep -qF 'keep one agent with lenses' && pass "recipe prints the text around the match, not only the first characters" || fail "recipe missed a match beyond the first 600 characters"
printf '%s' "$OUT" | grep -qF 'sess-4' && fail "recipe printed an assistant message" || pass "recipe prints user messages only"
has "$RUBRIC" 'masks them before it prints'
has "$RUBRIC" 'A pattern mask is not complete'

echo "Test 16: every relative link in a guide resolves, in guides/ and in each bundled skill copy (PR #119 review)"
BROKEN=""
for f in guides/*.md skills/*/guides/*.md; do
  d="$(dirname "$f")"
  for l in $(grep -o -E '\]\(\.\.?/[^)#[:space:]]+\.md' "$f" | sed 's/^](//' | sort -u); do
    [ -f "$d/$l" ] || BROKEN="$BROKEN $f->$l"
  done
done
[ -z "$BROKEN" ] && pass "no broken relative guide links" || fail "broken relative guide links:$BROKEN"
for skill in orchestrated-execution design-review-gate pr-shepherd start brainstorming-extension; do
  cmp -s "$GUIDE" "skills/$skill/guides/research-selection.md" && pass "skills/$skill has the research-selection guide" || fail "skills/$skill/guides/research-selection.md missing or stale"
done

echo "Test 17: Team Mode research reports go through the orchestrator's checks before planning (PR #119 review)"
for f in agents/issue-orchestrator.md skills/start/agents/issue-orchestrator.md; do
  lacks "$f" 'Researcher sends findings directly to architect'
  has "$f" 'Research reports go to the orchestrator first'
  has "$f" 'only the corrected findings'
done
lacks "$COORD" 'Researcher sends findings directly to architect'
lacks "$COORD" 'sends findings to `architect` directly'
has "$COORD" 'Research reports are the exception'
has "$GUIDE" 'In Team Mode the researchers send their reports to the orchestrator'

echo "Test 18: an unreachable source is UNREACHABLE, not WRONG (live run 2026-11-24)"
for f in agents/citation-checker.md skills/start/agents/citation-checker.md; do
  lacks "$f" 'WRONG (unreachable)'
  has "$f" '| **UNREACHABLE** |'
  has "$f" 'UNREACHABLE: <n>'
  has "$f" 'One plain command per Bash call'
done
[ "$(fm_value agents/citation-checker.md description | grep -c 'UNREACHABLE')" = 1 ] && pass "citation-checker description lists UNREACHABLE" || fail "citation-checker description must list UNREACHABLE"
has "$GUIDE" 'UNREACHABLE'
has "$GUIDE" 'Live run (2026-11-24'
has "$GUIDE" 'names every directory the report cites outside the repo'
has "$GUIDE" '--add-dir'
for f in agents/codebase-researcher.md skills/start/agents/codebase-researcher.md; do
  has "$f" 'One plain command per Bash call'
  has "$f" 'UNREACHABLE'
done

echo "Test 19: root-cause work is routed to the debugger, and its report gets the same checks"
has "$GUIDE" 'roleType("debugger")'
has "$GUIDE" 'root-cause report'

echo "Test 20: the deprecated alias announces itself, so remaining uses are seen before it is removed"
for f in agents/researcher.md skills/start/agents/researcher.md; do
  has "$f" 'Start your report with this line'
  has "$f" 'DEPRECATED: spawned as `researcher`'
  has "$f" 'roles.researcher'
done
has "$GUIDE" 'starts its report with a DEPRECATED line'
has guides/agent-coordination.md 'starts its report with a DEPRECATED line'

echo "Test 21: review round 2 - common .env shapes, shell output, briefs, examples, handoff section"
# Built at run time: a literal in this shape is rejected by the host's secret scanner on push.
FAKE_STRIPE="sk_""live_""51HabcdEFGHijklMNOPqrstUVWX0123456789"
FIX2="$TMP/session2.jsonl"
{
  printf '%s\n' '{"type":"user","timestamp":"2026-11-26T10:00:00Z","sessionId":"env-1","message":{"content":"billing notes STRIPE_SECRET_KEY='"$FAKE_STRIPE"' and SECRET_KEY=django-insecure-9x8y7z6w5v4u3t2s1r and SECRET_KEY_BASE=a1b2c3d4e5f6a7b8c9d0e1f2a3b4c5d6 and ENCRYPTION_KEY=0123456789abcdef0123456789abcdef"}}'
  printf '%s\n' '{"type":"user","timestamp":"2026-11-26T11:00:00Z","sessionId":"env-2","message":{"content":"billing AWS_SECRET_ACCESS_KEY wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY then DATABASE_URL=postgres://admin:S3cretPassw0rd@db.example.com:5432/app then mongodb+srv://user:Hunter2Hunter2@cluster0.example.net/ then Authorization: Basic dXNlcjpTM2NyZXRQYXNz and password: \"correct horse battery staple\" and '"$FAKE_GOOGLE"'"}}'
  printf '%s\n' '{"type":"user","timestamp":"2026-11-26T12:00:00Z","sessionId":"shell-1","message":{"content":"<bash-stdout>billing SIGNING_KEY=zzzSigningSecret123</bash-stdout>"}}'
  printf '%s\n' '{"type":"user","timestamp":"2026-11-26T12:30:00Z","sessionId":"shell-2","message":{"content":"<local-command-stdout>billing output</local-command-stdout>"}}'
  printf '%s\n' '{"type":"user","timestamp":"2026-11-26T13:00:00Z","sessionId":"note-1","message":{"content":"billing design: token: rotation should happen daily, and the keyword: billing stays"}}'
} > "$FIX2"
OUT2="$(python3 -I "$RECIPE" "$FIX2" 'billing|token' 2>&1 || true)"
for secret in "$FAKE_STRIPE" django-insecure-9x8y7z6w5v4u3t2s1r a1b2c3d4e5f6a7b8c9d0e1f2a3b4c5d6 0123456789abcdef0123456789abcdef wJalrXUtnFEMI S3cretPassw0rd Hunter2Hunter2 dXNlcjpTM2NyZXRQYXNz 'horse battery' "$FAKE_GOOGLE_HEAD" zzzSigningSecret123; do
  printf '%s' "$OUT2" | grep -qF -- "$secret" && fail "recipe printed '$secret'" || pass "recipe does not print '$secret'"
done
for gone in shell-1 shell-2; do
  printf '%s' "$OUT2" | grep -qF "$gone" && fail "recipe printed shell output ($gone) as user text" || pass "recipe skips shell output ($gone)"
done
for kept in 'env-1' 'env-2' 'STRIPE_SECRET_KEY=[MASKED]' 'db.example.com' 'note-1' 'token: [MASKED] should happen daily' 'keyword: [MASKED] stays'; do
  printf '%s' "$OUT2" | grep -qF -- "$kept" && pass "recipe keeps '$kept'" || fail "recipe lost '$kept'"
done
grep -qF '| head' "$RUBRIC" && fail "$RUBRIC transcript recipe still pipes a command" || pass "$RUBRIC transcript recipe has no piped command"
grep -qF '"$D"' "$RUBRIC" && fail "$RUBRIC transcript recipe still uses a shell variable" || pass "$RUBRIC transcript recipe uses no shell variable"
for f in agents/issue-orchestrator.md skills/start/agents/issue-orchestrator.md; do
  lacks "$f" '(MATCH / NEAR / WRONG / COUNT)'
  has "$f" 'MATCH / NEAR / WRONG / COUNT / UNREACHABLE'
  has "$f" 'Directories you may read outside the repo'
  has "$f" 'rows the citation check marked UNREACHABLE'
done
has skills/brainstorming-extension/SKILL.md 'UNREACHABLE'
for f in agents/citation-checker.md skills/start/agents/citation-checker.md; do
  lacks "$f" '| wc -l'
done
for f in agents/codebase-researcher.md skills/start/agents/codebase-researcher.md; do
  lacks "$f" 'Handoff to Architect Agent'
  has "$f" '## Handoff to the orchestrator'
  has "$f" 'Never send findings to the architect yourself'
done
has "$GUIDE" 'nobody can yet name the faulty one'
lacks "$GUIDE" 'or a failed run to triage'

echo "Test 22: the guide says what holds on hosts other than Claude Code"
has "$GUIDE" '## Other hosts'
hasi "$GUIDE" 'two arms on the same model'
has "$GUIDE" 'transcript recipe reads Claude Code'

echo "Test 23: review round 3 - a secret word anywhere in a name, a catch-all for key-like strings, bounded time"
FIX3="$TMP/session3.jsonl"
{
  printf '%s\n' '{"type":"user","timestamp":"2026-11-27T10:00:00Z","sessionId":"camel-1","message":{"content":"zebra {\"accessToken\": \"AtOkEn5555666677\"} {\"clientSecret\": \"CcClientSecret99\"} {\"refreshToken\": \"CcRefreshTok99\"} dbPassword: \"CcDbPassword1\" \"SecretAccessKey\": \"wJalrXUtnFEMIK7MDENGbPxRfiCYzzz\" \"SessionToken\": \"CcSessTok9876\""}}'
  printf '%s\n' '{"type":"user","timestamp":"2026-11-27T11:00:00Z","sessionId":"camel-2","message":{"content":"zebra PGPASSWORD=PgPw999 psql -h x and //registry.npmjs.org/:_authToken=NpmAuthTok12345 and AccountKey=AzAcctKey0123456789abcdef==; and redis://:RedisOnlyPw99@cache:6379 and curl -u admin:CurlUPass99 and --password CliPwSpace44 and my password is Hunter2Again and {\"auth\":\"dXNlcjpwYXNzd29yZA==\"} and Cookie: session=SessCookieVal1234567890 and loose Zx9Qw3Er7Ty1Ui5Op2As8Df4Gh6 end"}}'
  printf '%s\n' '{"type":"user","timestamp":"2026-11-27T12:00:00Z","sessionId":"plain-1","message":{"content":"zebra design note: the keyword list and the monkey patch stay; commit 3f2a9c1d4e5b6a7f8091a2b3c4d5e6f708192a3b and id 123e4567-e89b-12d3-a456-426614174000 are fine to show"}}'
} > "$FIX3"
OUT3="$(python3 -I "$RECIPE" "$FIX3" 'zebra' 2>&1 || true)"
for secret in AtOkEn5555666677 CcClientSecret99 CcRefreshTok99 CcDbPassword1 wJalrXUtnFEMIK7MDENGbPxRfiCYzzz CcSessTok9876 PgPw999 NpmAuthTok12345 AzAcctKey0123456789abcdef RedisOnlyPw99 CurlUPass99 CliPwSpace44 Hunter2Again dXNlcjpwYXNzd29yZA SessCookieVal1234567890 Zx9Qw3Er7Ty1Ui5Op2As8Df4Gh6; do
  printf '%s' "$OUT3" | grep -qF -- "$secret" && fail "recipe printed '$secret'" || pass "recipe does not print '$secret'"
done
for kept in camel-1 camel-2 'accessToken' 'PGPASSWORD=[MASKED]' 'cache:6379' 'the keyword list and the monkey patch stay' '3f2a9c1d4e5b6a7f8091a2b3c4d5e6f708192a3b' '123e4567-e89b-12d3-a456-426614174000'; do
  printf '%s' "$OUT3" | grep -qF -- "$kept" && pass "recipe keeps '$kept'" || fail "recipe lost '$kept'"
done
# A long run with no spaces must not stall the search (quadratic backtracking in round 2: 60 KB took 46 s).
python3 -I -c "
import json
run = 'com.example.pkg.' * 6000
print(json.dumps({'type':'user','timestamp':'2026-11-27T13:00:00Z','sessionId':'long-1','message':{'content':'zebra ' + run + ' ' + 'a-' * 30000 + ' end'}}))" > "$TMP/long.jsonl"
START=$(date +%s)
OUTL="$(python3 -I "$RECIPE" "$TMP/long.jsonl" 'zebra' 2>&1 || true)"
TOOK=$(( $(date +%s) - START ))
[ "$TOOK" -le 10 ] && pass "recipe handles a 150 KB unbroken run in ${TOOK}s" || fail "recipe took ${TOOK}s on a 150 KB unbroken run"
printf '%s' "$OUTL" | grep -qF 'long-1' && pass "recipe still reports the long message" || fail "recipe lost the long message"
has "$RUBRIC" 'any name that contains'

echo "Test 24: review round 3 - spawn examples pass corrected findings; Other hosts claims match the repo"
for f in skills/start/SKILL.md; do
  lacks "$f" 'prompt: architectPrompt + researchResult'
  has "$f" 'prompt: architectPrompt + correctedFindings'
  has "$f" 'roleType("citation-checker")'
done
lacks "$COORD" 'codebase-researcher result fed into architect prompt'
OTHER="$(awk '/^## Other hosts/{on=1; next} on && /^## /{exit} on{print}' "$GUIDE")"
printf '%s' "$OTHER" | grep -qi 'external-tools skill' && { printf '%s' "$OTHER" | grep -q 'has no research command' && pass "Other hosts says external-tools cannot run a research arm" || fail "Other hosts must not offer the external-tools skill as a research arm"; } || pass "Other hosts does not offer the external-tools skill as a research arm"
printf '%s' "$OTHER" | grep -q 'do not configure Codex or Gemini as a host' && pass "Other hosts says what the codex and gemini values are for" || fail "Other hosts must say the codex/gemini values do not configure those hosts"
! grep -q -E '^[[:space:]]*research\)' skills/external-tools/adapters/codex.sh skills/external-tools/adapters/gemini.sh && pass "external-tools skill is still implement/review (claim source)" || fail "external-tools skill changed; re-check the Other hosts claim"

echo "Test 25: best-effort mask (user decision 2026-11-30) - round-3 shapes are masked and the rubric says the mask is no guarantee"
FIX4="$TMP/session4.jsonl"
{
  printf '%s\n' '{"type":"user","timestamp":"2026-11-28T10:00:00Z","sessionId":"shape-1","message":{"content":"quokka SMTP_PASS=SmtpPw1 and pass: \"YamlPw22\" and mysql -uroot -pR00tPass42 db and machine api.example.com login bob password NetrcOnlyLetters and curl -H \"Authorization: Token AuthTok4455\" https://x.example and pw: ShortPw5 and https://0123456789abcdef0123456789abcdef@o1.ingest.example.io/5 and ?sv=2020&sig=AzSig66abc%2Bdef and password plainlowerpw7 end"}}'
  printf '%s\n' '{"type":"user","timestamp":"2026-11-28T11:00:00Z","sessionId":"prose-1","message":{"content":"quokka note: all tests passed: 501 and bypass = true and find . -print0 and the password reset flow stays and compass: north"}}'
} > "$FIX4"
OUT4="$(python3 -I "$RECIPE" "$FIX4" 'quokka' 2>&1 || true)"
for secret in SmtpPw1 YamlPw22 R00tPass42 NetrcOnlyLetters AuthTok4455 ShortPw5 0123456789abcdef0123456789abcdef AzSig66abc plainlowerpw7; do
  printf '%s' "$OUT4" | grep -qF -- "$secret" && fail "recipe printed '$secret'" || pass "recipe does not print '$secret'"
done
for kept in shape-1 prose-1 'SMTP_PASS=[MASKED]' 'o1.ingest.example.io/5' 'all tests passed: 501' 'bypass = true' 'find . -print0' 'the password reset flow stays' 'compass: north'; do
  printf '%s' "$OUT4" | grep -qF -- "$kept" && pass "recipe keeps '$kept'" || fail "recipe lost '$kept'"
done
has "$RUBRIC" 'best effort'
has "$RUBRIC" 'not a guarantee'
has "$RUBRIC" 'Known gaps'

echo "Test 26: review round 4 - a compaction summary is model-written and is not printed as the user's words"
FIX5="$TMP/session5.jsonl"
{
  printf '%s\n' '{"type":"user","isCompactSummary":true,"timestamp":"2026-11-29T10:00:00Z","sessionId":"compact-1","message":{"content":"This session is being continued from a previous conversation. Summary: the assistant decided wombat should use Redis."}}'
  printf '%s\n' '{"type":"user","timestamp":"2026-11-29T10:30:00Z","sessionId":"compact-2","message":{"content":"This session is being continued from a previous conversation that ran out of context. wombat summary without the flag."}}'
  printf '%s\n' '{"type":"user","isVisibleInTranscriptOnly":true,"timestamp":"2026-11-29T10:45:00Z","sessionId":"compact-3","message":{"content":"wombat transcript-only record"}}'
  printf '%s\n' '{"type":"user","timestamp":"2026-11-29T11:00:00Z","sessionId":"typed-1","message":{"content":"wombat: I want Postgres here"}}'
} > "$FIX5"
OUT5="$(python3 -I "$RECIPE" "$FIX5" 'wombat' 2>&1 || true)"
for gone in compact-1 compact-2 compact-3; do
  printf '%s' "$OUT5" | grep -qF -- "$gone" && fail "recipe printed the non-typed record $gone" || pass "recipe skips $gone"
done
printf '%s' "$OUT5" | grep -qF 'typed-1 | wombat: I want Postgres here' && pass "recipe still prints what the user typed" || fail "recipe lost the typed message"
has "$RUBRIC" 'compaction summar'

echo "Test 27: review round 5 - lowercase mysql -p values, and harness-written records are not printed as typed"
FIX6="$TMP/session6.jsonl"
{
  printf '%s\n' '{"type":"user","timestamp":"2026-11-29T12:00:00Z","sessionId":"dashp-1","message":{"content":"numbat mysql -uroot -pletmein mydb and mysqldump -uadmin -pchangeme app and mariadb -u root -ppassword shopdb and mysql -uroot -p'"'"'quotedpw'"'"' db2 end"}}'
  printf '%s\n' '{"type":"user","timestamp":"2026-11-29T12:10:00Z","sessionId":"multi-1","message":{"content":[{"type":"text","text":"numbat real typed text"},{"type":"text","text":"<system-reminder>numbat injected reminder</system-reminder>"}]}}'
  printf '%s\n' '{"type":"user","timestamp":"2026-11-29T12:20:00Z","sessionId":"auto-1","origin":{"kind":"auto-continuation"},"message":{"content":"numbat continue from where you left off"}}'
  printf '%s\n' '{"type":"user","timestamp":"2026-11-29T12:30:00Z","sessionId":"notif-1","message":{"content":"<task-notification>numbat task done</task-notification>"}}'
  printf '%s\n' '{"type":"user","timestamp":"2026-11-29T12:40:00Z","sessionId":"remind-1","message":{"content":"<system-reminder>numbat reminder only</system-reminder>"}}'
  printf '%s\n' '{"type":"user","timestamp":"2026-11-29T12:50:00Z","sessionId":"cmd-1","message":{"content":"<command-name>numbat</command-name>"}}'
  printf '%s\n' '{"type":"user","isMeta":true,"timestamp":"2026-11-29T13:00:00Z","sessionId":"meta-1","message":{"content":"numbat meta record"}}'
  printf '%s\n' '{"type":"user","timestamp":"2026-11-29T13:10:00Z","sessionId":"human-1","origin":{"kind":"human"},"message":{"content":"numbat typed by a human"}}'
} > "$FIX6"
OUT6="$(python3 -I "$RECIPE" "$FIX6" 'numbat' 2>&1 || true)"
for secret in letmein changeme ppassword quotedpw 'injected reminder' auto-1 notif-1 remind-1 cmd-1 meta-1; do
  printf '%s' "$OUT6" | grep -qF -- "$secret" && fail "recipe printed '$secret'" || pass "recipe does not print '$secret'"
done
for kept in dashp-1 'mydb' 'shopdb' 'multi-1 | numbat real typed text' 'human-1 | numbat typed by a human'; do
  printf '%s' "$OUT6" | grep -qF -- "$kept" && pass "recipe keeps '$kept'" || fail "recipe lost '$kept'"
done
has "$RUBRIC" 'after a mysql or mariadb command'
lacks agents/deep-researcher.md 'REDACTED'

echo "Test 28: self-reflect - open-ended requirements get a pass bar before round 1; fixtures carry no live-shaped keys"
has guides/delivery-scope.md '### Open-ended requirements'
has guides/delivery-scope.md 'pass bar'
has guides/testing-patterns.md '### No Live-Shaped Credentials in Fixtures'
grep -R -n -E '[sprk]k_(live|test)_[A-Za-z0-9]{10,}|AIza[A-Za-z0-9_-]{10,}|gh[pousr]_[A-Za-z0-9]{20,}|github_pat_[A-Za-z0-9_]{20,}|sk-ant-[A-Za-z0-9_-]{10,}|AKIA[A-Z0-9]{16}|xox[abprs]-[A-Za-z0-9-]{10,}' tests >/dev/null && fail "a test file holds a literal in a live-key shape" || pass "no test file holds a literal in a live-key shape"

echo "Test 29: CodeRabbit review of PR #119 (2026-11-30)"
# Architect: corrected findings come from the prompt, not from the research task.
has agents/architect-agent.md 'Corrected findings come only from the orchestrator'
# Counts are recounted in the claimed unit, not as matching lines.
has agents/citation-checker.md 'in the unit the claim uses'
# Legacy roles.researcher is read for every host, not only claude.
proj legacyhost <<'Y'
roles:
  researcher:
    codex: legacy-codex-model
    gemini: legacy-gemini-model
Y
[ "$(resolve codebase-researcher codex)" = legacy-codex-model ] && pass "legacy roles.researcher.codex maps to codebase-researcher" || fail "legacy codex mapping: $(resolve codebase-researcher codex)"
[ "$(resolve codebase-researcher gemini)" = legacy-gemini-model ] && pass "legacy roles.researcher.gemini maps to codebase-researcher" || fail "legacy gemini mapping: $(resolve codebase-researcher gemini)"
proj newhost <<'Y'
roles:
  codebase-researcher:
    codex: new-codex-model
Y
[ "$(resolve researcher codex)" = new-codex-model ] && pass "alias reads roles.codebase-researcher.codex" || fail "alias codex mapping: $(resolve researcher codex)"
[ -z "$(resolve deep-researcher codex)" ] && pass "other roles have no cross-key fallback" || fail "deep-researcher codex should be empty"
cmp -s bin/metaswarm-agents.sh skills/setup/bin/metaswarm-agents.sh && pass "setup bin copy identical" || fail "setup bin copy differs"
# Context check covers every row that was checked, including the ones the orchestrator resolved.
for f in "$GUIDE" agents/codebase-researcher.md; do
  has "$f" 'MATCH, NEAR or COUNT'
  has "$f" 'resolved itself'
done
has agents/issue-orchestrator.md 'rows you resolved yourself'
# The live-test paragraph agrees with itself about which errors the judge found.
lacks "$GUIDE" 'that the code contradicts (TENSE). '
has "$GUIDE" 'read into a line that says only "human step-up" (STRENGTH). A fourth'
# "Alone" is about the number of researchers, not the checks.
has skills/brainstorming-extension/SKILL.md 'with no deep-research arm'
has skills/brainstorming-extension/SKILL.md 'feed a design, plan or decision'
# Rosters use the guide's full selection rule and both arms.
for f in guides/agent-coordination.md agents/issue-orchestrator.md; do
  lacks "$f" 'only when the issue is a new user-facing feature or capability'
  has "$f" 'another design that matters'
done
grep -F 'Spawn specialists' guides/agent-coordination.md | grep -qF 'roleType("deep-researcher-second")' && pass "Team Mode roster names the second arm" || fail "Team Mode roster lacks the second arm"
has guides/workflow-enforcement.md 'a single `deep-researcher` arm'
# plan-review-gate gets the guide its workflow guide names.
[ -f skills/plan-review-gate/guides/research-selection.md ] && pass "plan-review-gate has research-selection.md" || fail "plan-review-gate lacks research-selection.md"
# Every guide a bundled workflow-enforcement.md names exists beside it.
for wf in skills/*/guides/workflow-enforcement.md; do
  d="$(dirname "$wf")"
  for g in $(grep -o -E 'guides/[a-z-]+\.md' "$wf" | sort -u); do
    [ -f "$d/${g#guides/}" ] && pass "$wf: $g is bundled" || fail "$wf names $g, which is not bundled in $d"
  done
done
# No piped command in the researcher's examples.
awk '/^```bash/{on=1; next} /^```/{on=0} on' agents/codebase-researcher.md | grep -v '^#' | grep -q ' | ' && fail "agents/codebase-researcher.md has a piped example command" || pass "agents/codebase-researcher.md examples use no pipe"
# The spawn example shows both arms and checks every report.
has skills/start/SKILL.md 'roleType("deep-researcher-second")'
has skills/start/SKILL.md 'for (const report of reports)'
for f in architect-agent citation-checker codebase-researcher issue-orchestrator; do
  cmp -s "agents/$f.md" "skills/start/agents/$f.md" && pass "start copy of $f identical" || fail "start copy of $f differs"
done

echo "Test 30: CodeRabbit review of PR #119, second pass"
has guides/delivery-scope.md 'A regression is not excused by the pass bar'
lacks guides/delivery-scope.md 'A regression still blocks'
has "$GUIDE" 'goes through both checks again'
has agents/issue-orchestrator.md 'goes through both checks again'
for f in "$GUIDE" agents/codebase-researcher.md agents/issue-orchestrator.md; do has "$f" 'corrected WRONG'; done
lacks "$GUIDE" 'the report and the repo, nothing else'
has "$GUIDE" 'the directories the report cites'
lacks agents/issue-orchestrator.md 'New user-facing feature or capability only'
has "$GUIDE" 'do not make Codex or Gemini run that role on a different model'
cmp -s agents/issue-orchestrator.md skills/start/agents/issue-orchestrator.md && pass "start copy of issue-orchestrator identical" || fail "start copy of issue-orchestrator differs"
cmp -s agents/codebase-researcher.md skills/start/agents/codebase-researcher.md && pass "start copy of codebase-researcher identical" || fail "start copy of codebase-researcher differs"

echo ""
echo "Results: $PASS passed, $FAIL failed"
DONE=1
[ "$FAIL" -eq 0 ]
