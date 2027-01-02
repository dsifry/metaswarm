#!/usr/bin/env bash
# tests/pi/test-pi-host.sh
# pi as a metaswarm host: package manifest, generated agents, extension, host detection, setup.
# Offline: uses node only, never starts pi or a model.

set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
PASS=0
FAIL=0
TMP="$(mktemp -d)"
DONE=0
trap 'rm -rf "${TMP:?}"; [ "$DONE" = 1 ] || { echo "ABORTED before summary" >&2; exit 1; }' EXIT

check() { if [ "$2" -eq 0 ]; then PASS=$((PASS + 1)); echo "  PASS: $1"; else FAIL=$((FAIL + 1)); echo "  FAIL: $1"; fi; }
fm() { awk 'NR==1 { if ($0 != "---") exit; next } /^---[[:space:]]*$/ { exit } { print }' "$1"; }
fmval() { fm "$1" | sed -n "s/^$2: *//p" | head -1; }

echo "pi host"

# --- package manifest ---
bad=""
for p in $(jq -r '.pi | (.extensions[], .skills[], .subagents.agents[])' "$ROOT/package.json" 2>/dev/null || echo MISSING); do
  [ -e "$ROOT/$p" ] || bad="$bad $p"
done
[ -z "$bad" ]; check "package.json names pi's extension, skills and agents, and all exist:$bad" $?
jq -e '.files | index("pi/") and index("hooks/")' "$ROOT/package.json" >/dev/null 2>&1
check "the npm package ships pi/ and the hooks the extension runs" $?

# --- generated agents ---
bad=""; n=0
for f in "$ROOT"/agents/*.md; do
  r="$(basename "$f" .md)"; g="$ROOT/pi/agents/metaswarm-$r.md"; n=$((n + 1))
  [ -f "$g" ] || { bad="$bad $r(missing)"; continue; }
  [ "$(fmval "$g" name)" = "metaswarm-$r" ] || bad="$bad $r(name)"
  [ -n "$(fmval "$g" description)" ] || bad="$bad $r(description)"
  fm "$g" | grep -q '^model:' && bad="$bad $r(pins a model)"
  tools=", $(fmval "$g" tools),"
  if grep -q '^disallowedTools:' "$f"; then
    case "$tools" in *", write,"* | *", edit,"* | *", subagent,"*) bad="$bad $r(writable)" ;; esac
    [ "$(fmval "$g" completionGuard)" = false ] || bad="$bad $r(expected to change files)"
  else
    case "$tools" in *", write,"*) ;; *) bad="$bad $r(cannot write)" ;; esac
  fi
  fm "$g" | grep -q '^acceptance: { level: "none"' || bad="$bad $r(second report format)"
  case "$tools" in *", read,"*) ;; *) bad="$bad $r(no read)" ;; esac
done
[ "$n" -gt 0 ] && [ -z "$bad" ]; check "each role has a pi agent with the right tools and no pinned model:$bad" $?
node "$ROOT/lib/sync-resources.js" --check >/dev/null 2>&1; check "sync-resources --check finds no drift" $?

# --- host detection ---
MSH="$ROOT/bin/metaswarm-host.sh"
host() { env -i PATH="$PATH" HOME="$TMP" "$@" bash "$MSH" | jq -r '.host + "|" + .family + "|" + .source'; }
[ "$(host PI_CODING_AGENT=true PI_PROVIDER=openrouter PI_MODEL=deepseek-4.1-flash)" = "pi|other|env:PI_CODING_AGENT" ]
check "pi is detected and DeepSeek belongs to no adapter's family" $?
[ "$(host PI_CODING_AGENT=true CLAUDECODE=1 PI_PROVIDER=openrouter PI_MODEL=anthropic/claude-opus-5.6)" = "pi|anthropic|env:PI_CODING_AGENT" ]
check "pi started from Claude Code is pi; a Claude model keeps the anthropic family" $?
[ "$(host PI_CODING_AGENT=true PI_PROVIDER=openai-codex PI_MODEL=gpt-6.3-astra)" = "pi|openai|env:PI_CODING_AGENT" ]
check "an OpenAI model keeps the openai family" $?
[ "$(host PI_CODING_AGENT=true PI_PROVIDER=google PI_MODEL=gemini-4-neon)" = "pi|google|env:PI_CODING_AGENT" ]
check "a Gemini model keeps the google family" $?
[ "$(host PI_CODING_AGENT=true METASWARM_HOST=codex)" = "codex|openai|env:METASWARM_HOST" ]
check "an explicit METASWARM_HOST still wins" $?
[ "$(host CLAUDECODE=1)" = "claude|anthropic|env:CLAUDECODE" ]; check "Claude Code detection is unchanged" $?

# --- project setup ---
mkdir "$TMP/proj"
setup() { bash "$ROOT/lib/setup-mandatory-files.sh" "$TMP/proj" 100 "pytest --cov --cov-fail-under=100" --platform pi; }
setup | jq -e '.status == "ok"' >/dev/null; check "setup --platform pi succeeds" $?
grep -qF 'metaswarm on pi' "$TMP/proj/AGENTS.md" 2>/dev/null && grep -q 'Workflow Enforcement' "$TMP/proj/AGENTS.md" && [ ! -e "$TMP/proj/.claude" ]
check "setup writes AGENTS.md with the workflow rules and the pi section, and no Claude files" $?
setup >/dev/null; [ "$(grep -cF 'metaswarm on pi' "$TMP/proj/AGENTS.md")" = 1 ]; check "a second setup adds nothing" $?

# The verification block at the end of the setup skill, run as pi would run it.
awk '/^## Final Verification/{f=1} f && /^```$/{exit} f && c; f && /^```bash$/{c=1}' "$ROOT/skills/setup/SKILL.md" > "$TMP/verify.sh"
out="$(cd "$TMP/proj" && env -i PATH="$PATH" HOME="$TMP" PI_CODING_AGENT=true CLAUDE_PLUGIN_ROOT=/x bash "$TMP/verify.sh")"
[ -s "$TMP/verify.sh" ] && printf '%s' "$out" | grep -q 'pi section:' && ! printf '%s' "$out" | grep -q MISSING
check "the setup skill's own final check passes on pi" $?

# --- extension ---
cat > "$TMP/drive.mjs" <<'JS'
import { pathToFileURL } from 'node:url';
const [ext, cwd, tools] = process.argv.slice(2);
const handlers = {}, commands = {}, sent = [];
const pi = {
  on: (n, f) => { (handlers[n] ||= []).push(f); },
  registerCommand: (n, d) => { commands[n] = d; },
  sendUserMessage: (m) => sent.push(m),
  getAllTools: () => tools.split(',').filter(Boolean).map((name) => ({ name })),
};
(await import(pathToFileURL(ext))).default(pi);
const ctx = { cwd, ui: { notify() {} }, isIdle: () => true };
const run = async (n, e) => { let r; for (const f of handlers[n] || []) r = (await f(e, ctx)) ?? r; return r; };
await run('session_start', {});
const out = await run('before_agent_start', { systemPrompt: 'BASE', messageType: 'user' });
const again = await run('before_agent_start', { systemPrompt: 'BASE', messageType: 'user' });
if (commands['start-task']) await commands['start-task'].handler('add $1 login', ctx);
console.log(JSON.stringify({ prompt: out?.systemPrompt ?? null, again: again?.systemPrompt ?? null,
  commands: Object.keys(commands), sent, root: process.env.METASWARM_PLUGIN_ROOT ?? null, path: process.env.PATH }));
JS
EXT="$ROOT/pi/extension.mjs"
drive() { local tools="$1"; shift; env -u METASWARM_PLUGIN_ROOT -u PI_SUBAGENT_CHILD -u METASWARM_ADAPTER_RUN HOME="$TMP" "$@" node "$TMP/drive.mjs" "$EXT" "$TMP/proj" "$tools"; }
mkdir -p "$TMP/proj/.metaswarm" "$TMP/proj/.beads/knowledge"; echo '{}' > "$TMP/proj/.metaswarm/project-profile.json"
echo '{"type":"gotcha","fact":"ALWAYS quote the needle"}' > "$TMP/proj/.beads/knowledge/g.jsonl"

out="$(drive read,bash,subagent)"
j() { printf '%s' "$out" | jq -e "$@" >/dev/null 2>&1; }
j '.prompt | startswith("BASE")'; check "the extension keeps pi's own prompt" $?
j --arg r "$ROOT" '.prompt | contains($r) and contains("pi-tools.md")'; check "it names the plugin directory and the tool guide" $?
j '.prompt | contains("ALWAYS quote the needle")'; check "it adds the session-start context (knowledge rules)" $?
j '.prompt == .again'; check "every turn gets the same prompt, so prompt caching works" $?
j --arg r "$ROOT" '.root == $r and (.path | startswith($r + "/bin:"))'; check "metaswarm's scripts are on the PATH" $?
j '.commands | index("start-task") and index("setup") and index("review-design")'; check "the metaswarm commands are registered" $?
j --arg r "$ROOT" '.sent[0] | contains($r + "/commands/start-task.md") and contains("add $1 login")'
check "a command points at its file and passes the arguments unchanged" $?
j '.prompt | contains("no `subagent` tool") | not'; check "with pi-subagents there is no missing-tool note" $?
out="$(drive read,bash)"; j '.prompt | contains("no `subagent` tool")'; check "without pi-subagents it says so" $?
out="$(drive read,bash PI_SUBAGENT_CHILD=1)"; j '.prompt == null and .root != null'
check "a helper agent gets the scripts but not the orchestrator's context" $?
out="$(drive read,bash METASWARM_ADAPTER_RUN=1)"; j '.prompt == null'; check "an adapter run gets no context" $?

# --- read-only change check ---
# pi-subagents writes each dispatch's logs to .pi/subagents/ in the project while the reviewer runs.
SNAP="$ROOT/bin/metaswarm-snapshot.sh"; W="$TMP/snap"; mkdir -p "$W/.pi/agents"; git -C "$W" init -q
git -C "$W" -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m x
line="$(bash "$SNAP" -C "$W")"
mkdir -p "$W/.pi/subagents/artifacts"; echo log > "$W/.pi/subagents/artifacts/run.md"
bash "$SNAP" -C "$W" --compare "$line" >/dev/null 2>&1; check "pi-subagents' own logs are not a reviewer's change" $?
echo agent > "$W/.pi/agents/a.md"
bash "$SNAP" -C "$W" --compare "$line" >/dev/null 2>&1; [ $? -eq 1 ]; check "any other file under .pi/ still is" $?

# --- guide ---
G="$ROOT/skills/start/references/pi-tools.md"
bad=""; for w in subagent metaswarm-snapshot.sh 'context: "fresh"' METASWARM_PLUGIN_ROOT; do grep -qF -- "$w" "$G" 2>/dev/null || bad="$bad [$w]"; done
[ -z "$bad" ]; check "the tool guide covers dispatch, isolation and the read-only check:$bad" $?
grep -q 'pi-tools.md' "$ROOT/skills/start/references/platform-adaptation.md"; check "the platform guide lists pi" $?

DONE=1
echo ""; echo "Results: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
