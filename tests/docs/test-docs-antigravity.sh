#!/usr/bin/env bash
# tests/docs/test-docs-antigravity.sh
# Documentation for the Antigravity host and the antigravity/claude adapters (issue #137, T14, C11).
# Every public doc covers Antigravity, none presents the Gemini CLI as the default, the upgrade
# anchor exists and is linked, the site table is accessible, and the accepted risk is stated.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
PASS=0
FAIL=0
DONE=0
trap '[ "$DONE" = 1 ] || { echo "ABORTED before summary" >&2; exit 1; }' EXIT

check() { if [ "$2" -eq 0 ]; then PASS=$((PASS + 1)); echo "  PASS: $1"; else FAIL=$((FAIL + 1)); echo "  FAIL: $1"; fi; }
has() { grep -qiE -- "$2" "$1" 2>/dev/null; }

C11_DOCS="docs/index.html README.md INSTALL.md GETTING_STARTED.md USAGE.md templates/external-tools-setup.md docs/README.antigravity.md"
AG="$ROOT/docs/README.antigravity.md"
CL="$ROOT/CHANGELOG.md"
HTML="$ROOT/docs/index.html"

echo "== every C11 doc mentions Antigravity =="
for f in $C11_DOCS; do
  has "$ROOT/$f" 'antigravity'; check "$f mentions Antigravity" $?
done

echo "== no doc presents the Gemini CLI as the default =="
for f in $C11_DOCS CHANGELOG.md; do
  ! grep -iE 'gemini (cli )?(is|as) the default|default reviewer.*gemini' "$ROOT/$f" >/dev/null 2>&1
  check "$f does not present Gemini as the default" $?
done
! grep -q 'escalation_order: \["codex", "gemini"' "$ROOT/templates/external-tools-setup.md"
check "setup guide no longer shows the old gemini escalation order" $?

echo "== upgrade anchor =="
grep -q '^## Upgrading to 0\.99\.3$' "$AG"; check "README.antigravity.md has '## Upgrading to 0.99.3'" $?
grep -q 'README\.antigravity\.md#upgrading-to-0993' "$CL"; check "CHANGELOG links README.antigravity.md#upgrading-to-0993" $?
grep -q 'README\.antigravity\.md' "$ROOT/commands/update.md" && has "$ROOT/commands/update.md" 'Upgrading to 0\.99\.3'
check "commands/update.md points at the same section" $?
grep -q '^## 0\.99\.3' "$CL"; check "CHANGELOG has a 0.99.3 entry" $?

echo "== docs/index.html table =="
python3 - "$HTML" <<'PY'
import sys, re
t = open(sys.argv[1], encoding="utf-8").read()
m = re.search(r'<table[^>]*>(?:(?!</table>).)*Who uses what(?:(?!</table>).)*</table>', t, re.S) or None
# the table may carry its title in a caption or heading just before it
if m is None:
    h = t.find("Who uses what")
    m = re.search(r'<table.*?</table>', t[h:], re.S) if h >= 0 else None
    body = m.group(0) if m else ""
else:
    body = m.group(0)
cols = len(re.findall(r'<th[^>]*scope="col"', body))
rows = re.findall(r'<th[^>]*scope="row"[^>]*>(.*?)</th>', body, re.S)
names = [re.sub(r'<[^>]+>', '', r).strip().lower() for r in rows]
ok = cols >= 3 and len(rows) == 4 and all(any(h in n for n in names) for h in ("claude", "codex", "antigravity", "gemini"))
sys.exit(0 if ok else 1)
PY
check "table has scope=col headers and exactly one scope=row per host (claude, codex, antigravity, gemini)" $?
python3 - "$HTML" <<'PY'
import sys
from html.parser import HTMLParser
VOID = {"meta","link","br","hr","img","input","source","area","base","col","embed","param","track","wbr"}
class P(HTMLParser):
    def __init__(s): super().__init__(); s.st=[]; s.bad=False
    def handle_starttag(s,t,a):
        if t not in VOID: s.st.append(t)
    def handle_endtag(s,t):
        if t in VOID: return
        if s.st and s.st[-1]==t: s.st.pop()
        else: s.bad=True
p=P(); p.feed(open(sys.argv[1],encoding="utf-8").read())
sys.exit(1 if p.bad or p.st else 0)
PY
check "docs/index.html tags are balanced" $?
sed 's/<[^>]*>//g' "$HTML" | grep -q 'agy plugin install https://github.com/dsifry/metaswarm'; check "index.html install block has the agy plugin install command" $?

echo "== accepted risk (docs/README.antigravity.md) =="
has "$AG" '^## .*accepted risk'; check "has an accepted-risk section" $?
grep -q -- '--setting-sources=' "$AG"; check "names --setting-sources=" $?
grep -qi 'any shell command' "$AG"; check "says any shell command" $?
grep -qi 'consent' "$AG"; check "names consent" $?
grep -qiE 'could write the consent file|write the consent file directly' "$AG"; check "says a coding agent could write the consent file directly" $?
has "$AG" 'git.*gh.*credentials|stored .*credentials'; check "names stored git/gh credentials" $?
has "$AG" 'outside the worktree'; check "names effects outside the worktree" $?
has "$AG" 'never a security control|not a security control'; check "says host detection is not a security control" $?
has "$AG" 'allowed_commands'; check "names allowed_commands" $?
has "$AG" 'env -i'; check "names the env -i allowlist" $?
has "$AG" 'acceptEdits'; check "says acceptEdits auto-approves some file commands" $?
has "$AG" 'scope check'; check "says the scope check is the boundary" $?

echo "== README.antigravity.md contents =="
has "$AG" 'agy plugin install https://github.com/dsifry/metaswarm'; check "install / upgrade command" $?
has "$AG" 'ANTIGRAVITY_AGENT'; check "host detection signal" $?
has "$AG" 'METASWARM_HOST'; check "METASWARM_HOST override" $?
has "$AG" 'brain/'; check "brain/ conversation history" $?
has "$AG" 'rm -rf|clear'; check "how to clear brain/" $?
has "$AG" 'does not run|not be skipped|still run|cannot be turned off|no per-run switch'; check "third-party agy hooks and MCP in adapter calls (isolation)" $?
has "$AG" 'only bound|--timeout'; check "adapter --timeout is the only bound on an agy run" $?
has "$AG" 'no per-command limit'; check "agy has no per-command limit" $?
has "$AG" 'brain/.*(\.gemini/antigravity-cli/brain|~)|\.gemini/antigravity-cli/brain'; check "brain/ path" $?
has "$AG" 'network'; check "Codex sandbox network note" $?
has "$AG" 'worktree.*(read|review)|(read|review).*worktree'; check "review reads limited to the worktree" $?
has "$AG" 'does not catch|do not catch|cannot see|does not see'; check "what the change check does not catch" $?
has "$AG" '\.git/hooks'; check "change check covers .git/hooks" $?
has "$AG" '^## Who uses what'; check "Who uses what section" $?
has "$AG" 'models\.yaml.*0\.99\.2|0\.99\.2.*models\.yaml'; check "mixed-version models.yaml note" $?
has "$AG" 'consent <tool> --accept|consent .*--accept|consent antigravity'; check "consent command shown" $?
has "$AG" 'escalation_order'; check "escalation_order covered" $?
has "$AG" 'enabled: true'; check "how to enable an adapter" $?
has "$AG" 'metaswarm-host\.sh'; check "names metaswarm-host.sh" $?

echo "== Install section: init only installs, project files come from setup =="
INST="$(awk '/^## Install$/{f=1;next} /^## /{f=0} f' "$AG")"
printf '%s' "$INST" | grep -q 'setup --antigravity'; check "Install section names setup --antigravity" $?
! printf '%s' "$INST" | grep -qiE 'init --antigravity[^.]*project files'; check "Install section does not say init --antigravity writes the project files" $?

echo "== CHANGELOG 0.99.3 lists the visible changes =="
sec="$(awk '/^## 0\.99\.3/{f=1;next} /^## 0\.99\.2/{f=0} f' "$CL")"
cl() { printf '%s' "$sec" | grep -qiE -- "$2"; check "$1" $?; }
cl "Antigravity host and adapter" 'antigravity.*adapter|adapter.*antigravity'
cl "escalation_order default" 'escalation_order.*codex.*antigravity.*host'
cl "claude/host alias" '`claude`.*`host`|`host`.*`claude`'
cl "gemini adapter deprecated and disabled by default" 'gemini.*(deprecat|disabled)'
cl "/setup no longer auto-enables gemini" 'setup.*gemini|gemini.*setup'
cl "codex refuses as same family on a Codex host" 'codex.*same[ _-]family|same[ _-]family.*codex'
cl "adapters ship disabled" 'disabled by default'
cl "consent for coding" 'consent'
cl "consent file location" 'consent\.json'
cl "oversized skills line" '24,000'
cl "implement success keyed on the deliverable" 'deliverable'
cl "acceptEdits note" 'acceptEdits'
cl "/update never edits external-tools.yaml" '/update.*(never|not).*external-tools\.yaml|external-tools\.yaml.*(never|not).*/update'
cl "models.yaml mixed-version note" 'models\.yaml'
cl "new error_type values" 'error_type'
cl "session-start --antigravity detection" 'session-start'
cl "native agy plugin" 'agy plugin install'
cl "harnesses.md guide" 'docs/harnesses\.md'
cl "#142 external claims" '#142'
cl "codex sign-in in setup" 'codex login'

echo "== other docs =="
grep -q 'metaswarm-host\.sh' "$ROOT/USAGE.md" && grep -q 'metaswarm-snapshot\.sh' "$ROOT/USAGE.md"; check "USAGE.md bin table has metaswarm-host.sh and metaswarm-snapshot.sh" $?
grep -qE '^\| `bin/metaswarm-host\.sh` \|' "$ROOT/USAGE.md" && grep -qE '^\| `bin/metaswarm-snapshot\.sh` \|' "$ROOT/USAGE.md"; check "USAGE.md has them as table rows" $?
has "$ROOT/templates/external-tools-setup.md" 'antigravity.*(enabled|escalation_order)|enabled.*antigravity'; check "setup guide shows the antigravity adapter config" $?
has "$ROOT/templates/external-tools-setup.md" 'consent'; check "setup guide covers consent" $?
has "$ROOT/README.md" 'agy plugin install'; check "README has the agy install" $?
has "$ROOT/INSTALL.md" 'agy plugin install'; check "INSTALL has the agy install" $?
has "$ROOT/GETTING_STARTED.md" 'agy plugin install'; check "GETTING_STARTED has the agy install" $?
node "$ROOT/lib/sync-resources.js" --check >/dev/null 2>&1; check "sync-resources --check (setup guide mirror)" $?

echo ""
echo "Results: $PASS passed, $FAIL failed"
DONE=1
[ "$FAIL" -eq 0 ]
