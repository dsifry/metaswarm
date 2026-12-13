#!/usr/bin/env bash
# tests/antigravity/test-plugin-agents.sh
# The agy plugin manifest, root agents.json and the generated metaswarm-<role> agents (issue #137, T9).

set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
FINDINGS="$ROOT/tests/external-tools/fixtures/agy/runtime-findings.json"
PASS=0
FAIL=0
TMP="$(mktemp -d)"
DONE=0
trap 'rm -rf "${TMP:?}"; [ "$DONE" = 1 ] || { echo "ABORTED before summary" >&2; exit 1; }' EXIT

check() { if [ "$2" -eq 0 ]; then PASS=$((PASS + 1)); echo "  PASS: $1"; else FAIL=$((FAIL + 1)); echo "  FAIL: $1"; fi; }

fm() { awk 'NR==1 { if ($0 != "---") exit; next } /^---[[:space:]]*$/ { exit } { print }' "$1"; }
fmval() { fm "$1" | sed -n "s/^$2: *//p" | head -1; }

echo "Antigravity plugin agents"

# Step 1 row (first red test): read-only originals carry no agy-loadable model; each has a read-only generated copy.
bad=""; n=0; for f in "$ROOT"/agents/*.md; do
  grep -q '^disallowedTools:' "$f" || continue
  r="$(basename "$f" .md)"; g="$ROOT/antigravity/agents/metaswarm-$r.md"; n=$((n+1))
  m="$(sed -n 's/^model: *//p' "$f" | head -1)"
  case "$m" in inherit|flash|pro|flash_lite) bad="$bad $r(original)";; esac
  [ -f "$g" ] && grep -q '^tools:' "$g" && ! grep -qE '^ *- *[a-z_]*(write|edit|replace)' "$g" \
    || bad="$bad $r(generated copy missing or writable)"
done; [ "$n" -eq 8 ] && [ -z "$bad" ]
check "no read-only original carries an agy-loadable model, and each has a read-only generated copy" $?

# 31 generated files, one per agents/*.md
n_src="$(ls "$ROOT"/agents/*.md | wc -l | tr -d ' ')"
n_gen="$(ls "$ROOT"/antigravity/agents/*.md 2>/dev/null | wc -l | tr -d ' ')"
[ "$n_src" -eq 31 ] && [ "$n_gen" -eq 31 ]
check "31 generated agents for 31 sources (src=$n_src gen=$n_gen)" $?

# Table-driven: name and model per map and overrides
expected_model() {
  case "$1" in
    mechanical-coder|citation-checker) echo flash; return;;
    design-reviewer|plan-reviewer|adversarial-reviewer|debugger|security-coder|supercoder) echo pro; return;;
  esac
  case "$2" in opus|fable) echo pro;; sonnet) echo inherit;; haiku) echo flash;; inherit) echo inherit;; *) echo "?$2";; esac
}
bad=""
for f in "$ROOT"/agents/*.md; do
  r="$(basename "$f" .md)"; g="$ROOT/antigravity/agents/metaswarm-$r.md"
  [ -f "$g" ] || { bad="$bad $r(missing)"; continue; }
  [ "$(fmval "$g" name)" = "metaswarm-$r" ] || bad="$bad $r(name)"
  [ "$(fmval "$g" description)" = "$(fmval "$f" description)" ] || bad="$bad $r(description)"
  want="$(expected_model "$r" "$(fmval "$f" model)")"
  [ "$(fmval "$g" model)" = "$want" ] || bad="$bad $r(model want $want got $(fmval "$g" model))"
done; [ -z "$bad" ]
check "every generated agent has name metaswarm-<role>, copied description and the mapped model:$bad" $?

# Read-only roles carry readonly_agent_tools; every other role carries writer_agent_tools (agy gives an agent
# without tools: a default set with search_web and no write tool, so every generated agent lists tools).
want_ro="$(jq -r '.readonly_agent_tools | join(",")' "$FINDINGS")"
want_wr="$(jq -r '.writer_agent_tools | join(",")' "$FINDINGS")"
# The research roles' instructions require web research: they also get agy's two web tools
# (agy's names for WebSearch and WebFetch), both in the findings' tool registry.
RESEARCH_ROLES="deep-researcher deep-researcher-second"
WEB_TOOLS="search_web read_url_content"
is_research() { case " $RESEARCH_ROLES " in *" $1 "*) return 0;; esac; return 1; }
want_rs="$want_ro,search_web,read_url_content"
bad=""
for t in $WEB_TOOLS; do jq -e --arg t "$t" '[.. | strings] | index($t) != null' "$FINDINGS" >/dev/null || bad="$bad $t"; done
[ -z "$bad" ]; check "search_web and read_url_content are in agy's tool registry (runtime findings):$bad" $?
tools_of() { fm "$1" | awk '/^tools:/{on=1; next} on && /^ *- /{sub(/^ *- */,""); printf "%s%s", (c++?",":""), $0; next} on{exit}'; }
bad=""; n_ro=0; n_wr=0; n_missing=0
for f in "$ROOT"/agents/*.md; do
  r="$(basename "$f" .md)"; g="$ROOT/antigravity/agents/metaswarm-$r.md"; [ -f "$g" ] || { bad="$bad $r(missing)"; continue; }
  fm "$g" | grep -q '^tools:' || { n_missing=$((n_missing + 1)); bad="$bad $r(no tools:)"; continue; }
  got="$(tools_of "$g")"
  if grep -q '^disallowedTools:' "$f"; then
    n_ro=$((n_ro + 1))
    if is_research "$r"; then [ "$got" = "$want_rs" ] || bad="$bad $r(tools=$got)"
    else [ "$got" = "$want_ro" ] || bad="$bad $r(tools=$got)"; fi
  else
    n_wr=$((n_wr + 1)); [ "$got" = "$want_wr" ] || bad="$bad $r(tools=$got)"
  fi
done; [ -z "$bad" ] && [ "$n_ro" -eq 8 ] && [ "$n_wr" -eq 23 ]
check "every generated agent has tools:; the 8 read-only roles carry readonly_agent_tools (the research roles plus search_web and read_url_content), the 23 others writer_agent_tools:$bad" $?

# No generated agent lists a browser tool or any name outside readonly_agent_tools plus writer_agent_tools;
# search_web and read_url_content only in the research roles.
allow="$(jq -r '[.readonly_agent_tools[], .writer_agent_tools[]] | unique | .[]' "$FINDINGS")"
bad=""; [ "$n_gen" -eq 31 ] || bad=" (no generated files)"
for g in "$ROOT"/antigravity/agents/*.md; do
  [ -f "$g" ] || continue
  for t in $(fm "$g" | awk '/^tools:/{on=1; next} on && /^ *- /{sub(/^ *- */,""); print; next} on{exit}'); do
    r="$(basename "$g" .md)"; r="${r#metaswarm-}"
    case "$t" in
      search_web|read_url_content) is_research "$r" || bad="$bad $(basename "$g"):$t(forbidden)" ;;
      browser_*) bad="$bad $(basename "$g"):$t(forbidden)" ;;
      *) printf '%s\n' "$allow" | grep -qx "$t" || bad="$bad $(basename "$g"):$t" ;;
    esac
  done
done; [ -z "$bad" ]
check "no generated agent lists a browser tool or a name outside the findings tool lists; search_web and read_url_content only in the research roles:$bad" $?

# No generated file carries disallowedTools or effort, and each has the generated-by header and the original body
bad=""
for f in "$ROOT"/agents/*.md; do
  r="$(basename "$f" .md)"; g="$ROOT/antigravity/agents/metaswarm-$r.md"; [ -f "$g" ] || { bad="$bad $r(missing)"; continue; }
  fm "$g" | grep -qE '^(disallowedTools|effort):' && bad="$bad $r(dropped field present)"
  grep -qF 'Generated by lib/sync-resources.js' "$g" || bad="$bad $r(header)"
done; [ -z "$bad" ]
check "no generated agent has disallowedTools or effort; each has the header and the body:$bad" $?

# Body unchanged: the original body is a suffix of the generated body, except the one plugin-directory
# sentence (the source says command -v / CLAUDE_PLUGIN_ROOT; the agy copy points at agy's own install)
bad=""
for f in "$ROOT"/agents/*.md; do
  r="$(basename "$f" .md)"; g="$ROOT/antigravity/agents/metaswarm-$r.md"; [ -f "$g" ] || { bad="$bad $r(missing)"; continue; }
  awk 'c>=2{print} /^---[[:space:]]*$/{c++}' "$f" | grep -vF 'command -v metaswarm-agents.sh' > "$TMP/src.body"
  awk 'c>=2{print} /^---[[:space:]]*$/{c++}' "$g" | grep -vF 'Finding the plugin directory' > "$TMP/gen.body"
  tail -n "$(wc -l < "$TMP/src.body")" "$TMP/gen.body" | cmp -s - "$TMP/src.body" || bad="$bad $r"
done; [ -z "$bad" ]
check "the original body is copied unchanged at the end of each generated agent:$bad" $?

# Manifest
V="$(jq -r .version "$ROOT/package.json")"
M="$ROOT/.antigravity-plugin/plugin.json"
[ -f "$M" ] && [ "$(jq -r .version "$M")" = "$V" ] && [ "$(jq -r .name "$M")" = "metaswarm" ]
check ".antigravity-plugin/plugin.json is named metaswarm at the package version ($V)" $?
[ -f "$M" ] && jq -e '(.description|test("31 agents")) and (.author|type=="object") and .homepage and .repository and .license and (.keywords|length>0)' "$M" >/dev/null
check "plugin.json carries description (31 agents), author, homepage, repository, license, keywords" $?
want_skills="$(jq -r .plugin_json_skills_array "$FINDINGS")"
[ "$want_skills" = "true" ] && [ -f "$M" ] && jq -e '.skills | type == "array" and (index("./skills/") != null)' "$M" >/dev/null
check "plugin.json skills is an array containing ./skills/ (T1 plugin_json_skills_array)" $?
want_dir="$(jq -r .agents_json_registers_dir "$FINDINGS")"
[ "$want_dir" = "true" ] && [ -f "$ROOT/agents.json" ] && jq -e '.entries == [{"path":"antigravity/agents"}]' "$ROOT/agents.json" >/dev/null
check "root agents.json registers antigravity/agents (T1 agents_json_registers_dir)" $?
grep -qF ".antigravity-plugin/plugin.json" "$ROOT/lib/sync-resources.js"
check "sync-resources version manifests list .antigravity-plugin/plugin.json" $?

# package.json files
bad=""; for p in ".antigravity-plugin/" hooks.json rules.json agents.json antigravity/; do
  jq -e --arg p "$p" '.files | index($p) != null' "$ROOT/package.json" >/dev/null || bad="$bad $p"
done; [ -z "$bad" ]
check "package.json files lists the five new paths:$bad" $?

# Drift / missing / orphan on a temp copy
copy_repo() { mkdir -p "$1"; (cd "$ROOT" && tar --exclude=.git --exclude=node_modules --exclude=.playwright-mcp -cf - .) | (cd "$1" && tar xf -); }
C="$TMP/copy"; copy_repo "$C"
(cd "$C" && node lib/sync-resources.js --check >/dev/null 2>&1)
check "--check passes on a clean copy" $?
echo "hand edit" >> "$C/antigravity/agents/metaswarm-coder.md"
out="$(cd "$C" && node lib/sync-resources.js --check 2>&1 || true)"
printf '%s' "$out" | grep -q 'DRIFT: antigravity/agents/metaswarm-coder.md'
check "--check reports DRIFT after hand-editing a generated agent" $?
rm "$C/antigravity/agents/metaswarm-coder.md"
out="$(cd "$C" && node lib/sync-resources.js --check 2>&1 || true)"
printf '%s' "$out" | grep -q 'MISSING: antigravity/agents/metaswarm-coder.md'
check "--check reports MISSING for a deleted generated agent" $?
echo x > "$C/antigravity/agents/metaswarm-ghost.md"
out="$(cd "$C" && node lib/sync-resources.js --check 2>&1 || true)"
printf '%s' "$out" | grep -q 'ORPHAN: antigravity/agents/metaswarm-ghost.md'
check "--check reports ORPHAN for a generated agent with no source" $?
(cd "$C" && node lib/sync-resources.js --sync >/dev/null 2>&1 && node lib/sync-resources.js --check >/dev/null 2>&1) && [ ! -e "$C/antigravity/agents/metaswarm-ghost.md" ]
check "--sync restores the copy and removes the orphan" $?
node -e "
const s=require('$ROOT/lib/sync-resources.js');
const a=s.buildAntigravityAgents();
if(a.length!==31||!a.every(x=>x.path.startsWith('antigravity/agents/metaswarm-')&&typeof x.content==='string'))process.exit(1)"
check "buildAntigravityAgents() is exported and returns 31 {path, content} entries" $?

# Error paths of the generator report the message (not a TypeError), exit 1 and write nothing
E="$TMP/errcopy"; copy_repo "$E"
printf -- '---\nname: x\ndescription: d\nmodel: gpt-9\n---\nbody\n' > "$E/agents/zz-bad-model.md"
rm -rf "${E:?}/antigravity/agents"
out="$(cd "$E" && node lib/sync-resources.js --sync 2>&1)"; rc=$?
[ "$rc" -ne 0 ] && printf '%s' "$out" | grep -q 'no agy model for' && ! printf '%s' "$out" | grep -q 'TypeError' && [ ! -e "$E/antigravity/agents" ]
check "--sync with an unmapped model exits non-zero with 'no agy model for', no TypeError and nothing written" $?
printf 'no frontmatter here\n' > "$E/agents/zz-bad-model.md"
out="$(cd "$E" && node lib/sync-resources.js --sync 2>&1)"; rc=$?
[ "$rc" -ne 0 ] && printf '%s' "$out" | grep -q 'missing frontmatter' && ! printf '%s' "$out" | grep -q 'TypeError' && [ ! -e "$E/antigravity/agents" ]
check "--sync with a source lacking frontmatter exits non-zero with 'missing frontmatter', no TypeError and nothing written" $?

# agy plugin validate
if command -v agy >/dev/null 2>&1; then
  # validate exits non-zero when it reports errors (the originals in agents/), so ignore the exit code.
  out="$(agy plugin validate --json "$ROOT" 2>/dev/null || true)"
  printf '%s' "$out" | jq -e .findings >/dev/null 2>&1
  check "agy plugin validate --json prints a findings report" $?
  # Allowlist by file and message: root AGENTS.md/GEMINI.md, commands, hooks/hooks.json; the originals in agents/
  # only for the invalid-model-tier error (agy skips the Claude model names); skills/*/SKILL.md only for the
  # body-over-24000-bytes warning (T10 adds the guard lines for those; it owns that check).
  bad="$(printf '%s' "$out" | jq -r '.findings[] | select(.severity == "error" or .severity == "warning")
    | select(
        (.file | test("^(AGENTS\\.md|GEMINI\\.md|commands|hooks/hooks\\.json)$"))
        or ((.file | test("^agents/[a-z-]+\\.md$")) and (.message | test("Invalid model tier [a-z_]+\\. The loader skips this agent$")))
        or ((.file | test("^skills/[a-z-]+/SKILL\\.md$")) and (.message | test("^the body is [0-9]+ bytes; only the first 24000 are loaded$")))
      | not)
    | "\(.file): \(.message)"' 2>/dev/null || echo "unparseable")"
  [ -z "$bad" ]
  check "agy plugin validate reports only allowlisted warnings/errors:${bad:+ $bad}" $?
  n_gen_err="$(printf '%s' "$out" | jq '[.findings[] | select(.file | startswith("antigravity/"))] | length')"
  [ "$n_gen_err" -eq 0 ]
  check "agy plugin validate reports nothing against the generated antigravity/agents files" $?
else
  echo "  SKIPPED: agy not installed"
fi

echo ""
echo "Results: $PASS passed, $FAIL failed"
DONE=1
[ "$FAIL" -eq 0 ]
