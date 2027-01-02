#!/usr/bin/env bash
# tests/antigravity/test-setup-wiring.sh
# Antigravity (agy) in the installer, platform detection, the mandatory-files script, the setup and
# status skills, the instruction templates and the Gemini TOML prompts (issue #137, T12; ms-dkl.1).
#
# The consent rows are the security boundary: consent for a coding adapter is granted only after the
# user explicitly answers yes to the risk decision request, the safe option is always Option A, and a
# standing instruction never counts. The skills are prose, so those rows pin the text; the shell
# snippets the skills carry (plugin root, platform derivation, stale links) are extracted and run.
#
# Never touches the real home: ms_neutral_env points HOME and XDG_* at temp dirs, and every CLI
# (agy, claude, codex) is a fake on a hermetic PATH.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
PASS=0
FAIL=0
TMP="$(cd "$(mktemp -d)" && pwd -P)"
DONE=0
trap 'rm -rf "${TMP:?}" "${MS_NEUTRAL_ROOT:-/nonexistent-ms-neutral}"; [ "$DONE" = 1 ] || { echo "ABORTED before summary" >&2; exit 1; }' EXIT

check() { if [ "$2" -eq 0 ]; then PASS=$((PASS + 1)); echo "  PASS: $1"; else FAIL=$((FAIL + 1)); echo "  FAIL: $1"; fi; }

# shellcheck source=tests/external-tools/helpers.sh
. "$ROOT/tests/external-tools/helpers.sh"
ms_neutral_env
unset PLUGIN_ROOT CLAUDE_PLUGIN_ROOT extensionPath CODEX_HOME METASWARM_PLATFORM

NODE="$(command -v node)"
SETUP_SKILL="$ROOT/skills/setup/SKILL.md"
STATUS_SKILL="$ROOT/skills/status/SKILL.md"
XT_SKILL="$ROOT/skills/external-tools/SKILL.md"
RULE_HEAD="$ROOT/templates/antigravity-rule-head.md"
RULE="$ROOT/antigravity/rules/metaswarm.md"
AG_APPEND="$ROOT/templates/AGENTS-antigravity-append.md"
MANDATORY="$ROOT/lib/setup-mandatory-files.sh"
HOSTSH="$ROOT/bin/metaswarm-host.sh"
# The Antigravity section's marker in a project AGENTS.md. Plain "Antigravity" is not distinct:
# templates/AGENTS.md names the Antigravity adapter in its External Tools paragraph.
AG_MARKER='metaswarm on Antigravity'

# Hermetic PATH: the tools the snippets need, plus fakes. No real agy, claude, codex or gemini.
TOOLS="$TMP/tools"
mkdir -p "$TOOLS"
for t in bash sh env jq git find dirname basename cat sed grep awk tr wc readlink mkdir rm ls head cmp cp chmod mktemp mv sleep; do
  p="$(command -v "$t")" && ln -s "$p" "$TOOLS/$t"
done
ln -s "$NODE" "$TOOLS/node"
FAKES="$TMP/fakes"
mkdir -p "$FAKES"
export FAKE_LOG="$TMP/fakelog"
mkdir -p "$FAKE_LOG"
# Fake agy: logs argv; `plugin list --json` replays $FAKE_AGY_PLUGINS (a file) or an empty list.
cat > "$FAKES/agy" <<'FAKE'
#!/bin/sh
for a in "$@"; do printf '%s\n' "$a" >> "$FAKE_LOG/agy.argv"; done
printf -- '--\n' >> "$FAKE_LOG/agy.argv"
if [ "$1" = plugin ] && [ "$2" = list ]; then
  if [ -n "${FAKE_AGY_PLUGINS:-}" ]; then cat "$FAKE_AGY_PLUGINS"; else printf '[]\n'; fi
fi
exit "${FAKE_AGY_EXIT:-0}"
FAKE
chmod +x "$FAKES/agy"

# fenced <file> <needle> <outdir>: write every fenced code block of <file> that contains the fixed
# string <needle> to <outdir>/1, /2, ... and print how many there were.
fenced() {
  mkdir -p "$3"
  python3 - "$1" "$2" "$3" <<'PY'
import sys, re, os
text = open(sys.argv[1], encoding="utf-8").read()
n = 0
for m in re.finditer(r"^[ \t]*```[a-z]*\n(.*?)^[ \t]*```[ \t]*$", text, re.S | re.M):
    if sys.argv[2] in m.group(1):
        n += 1
        open(os.path.join(sys.argv[3], str(n)), "w", encoding="utf-8").write(m.group(1))
print(n)
PY
}
# marked <file> <outdir>: the lines between the plugin-root begin and end marker comments, once per
# occurrence, to <outdir>/1, /2, ...; prints the count.
ROOT_BEGIN='# --- resolve PLUGIN_ROOT: first match wins, in this order ---'
ROOT_END='# --- end resolve PLUGIN_ROOT ---'
marked() {
  mkdir -p "$2"
  awk -v b="$ROOT_BEGIN" -v e="$ROOT_END" -v d="$2" '
    index($0, b) { on = 1; n++; next }
    index($0, e) { on = 0; next }
    on { sub(/^[ \t]+/, ""); print > (d "/" n) }
    END { print n + 0 }' "$1"
}

echo "Antigravity setup wiring"

echo "Test 1: platform detection (lib/platform-detect.js)"
det() { # det <PATH> <js expression over p = detectPlatforms().antigravity>
  PATH="$1" "$NODE" -e '
    const p = (require(process.argv[1] + "/lib/platform-detect.js").detectPlatforms().antigravity) || {};
    const os = require("os"), path = require("path");
    console.log(String(eval(process.argv[2])));' "$ROOT" "$2" 2>/dev/null
}
[ "$(det "$FAKES" 'p.installed === true')" = true ]
check "a fake agy on PATH -> detectPlatforms().antigravity.installed === true" $?
[ "$(det "$TOOLS" 'p.installed === false')" = true ]
check "no agy on PATH -> antigravity.installed === false" $?
[ "$(det "$FAKES" 'p.instructionFile')" = "AGENTS.md" ]
check "antigravity.instructionFile is AGENTS.md" $?
[ "$(det "$FAKES" 'p.command')" = "agy" ] && [ "$(det "$FAKES" 'p.installMethod')" = "plugin" ] && [ "$(det "$FAKES" 'p.setupCommand')" = "/setup" ]
check "antigravity command agy, installMethod plugin, setupCommand /setup" $?
[ "$(det "$FAKES" 'p.installCommand')" = "agy plugin install https://github.com/dsifry/metaswarm" ]
check "antigravity.installCommand is the agy plugin install command" $?
[ "$(det "$FAKES" 'p.configDir === path.join(os.homedir(), ".gemini", "antigravity-cli")')" = true ]
check "antigravity.configDir is ~/.gemini/antigravity-cli" $?
out="$(PATH="$TOOLS" "$NODE" "$ROOT/lib/platform-detect.js" 2>&1)"
grep -q 'Antigravity' <<<"$out" && grep -q 'Install one of: claude, codex, gemini, agy' <<<"$out"
check "platform-detect CLI lists Antigravity and names agy in the usage list" $?

echo "Test 2: installer CLI (cli/metaswarm.js)"
cli() { (cd "$1" && shift && PATH="$CLI_PATH" "$NODE" "$ROOT/cli/metaswarm.js" "$@" 2>&1); }
CLI_PATH="$FAKES"
out="$(cli "$TMP" --help)"
[ "$(grep -c -- '--antigravity' <<<"$out")" -ge 2 ]
check "--help lists --antigravity for init and setup" $?
out="$(cli "$TMP" detect)"
grep -q 'Antigravity.*(agy): installed' <<<"$out" && grep -qF 'agy plugin install https://github.com/dsifry/metaswarm' <<<"$out"
check "detect shows Antigravity (agy) installed and its install command" $?
: > "$FAKE_LOG/agy.argv"
out="$(cli "$TMP" init --antigravity)"
[ "$(tr '\n' ' ' < "$FAKE_LOG/agy.argv")" = "plugin install https://github.com/dsifry/metaswarm -- " ]
check "init --antigravity runs: agy plugin install https://github.com/dsifry/metaswarm" $?
grep -q '/setup' <<<"$out"
check "init --antigravity names /setup as the next step" $?
: > "$FAKE_LOG/agy.argv"
out="$(cli "$TMP" init)"
grep -q '^plugin$' "$FAKE_LOG/agy.argv" && ! grep -q 'No supported CLI tools' <<<"$out"
check "init with only agy on PATH auto-detects and installs for Antigravity" $?
: > "$FAKE_LOG/agy.argv"
out="$(FAKE_AGY_EXIT=3 cli "$TMP" init --antigravity)"
grep -q 'install failed' <<<"$out" && grep -qF 'agy plugin install https://github.com/dsifry/metaswarm' <<<"$out"
check "a failing agy plugin install is reported with the manual command" $?
: > "$FAKE_LOG/agy.argv"
CLI_PATH="$TOOLS"
out="$(cli "$TMP" init --codex --claude 2>&1 | head -5)"
[ ! -s "$FAKE_LOG/agy.argv" ]
check "an explicit other flag never runs agy" $?
CLI_PATH="$FAKES"

P="$TMP/cli-new"; mkdir -p "$P"
out="$(cli "$P" setup --antigravity)"
[ -f "$P/AGENTS.md" ] && grep -qF "$AG_MARKER" "$P/AGENTS.md" && grep -q 'Workflow Enforcement' "$P/AGENTS.md" && [ ! -f "$P/CLAUDE.md" ]
check "setup --antigravity with no AGENTS.md writes the template plus the Antigravity section" $?
P="$TMP/cli-codex"; mkdir -p "$P"
{ printf '# My project\n\nkeep this line\n'; cat "$ROOT/templates/AGENTS-append.md"; } > "$P/AGENTS.md"
cp "$P/AGENTS.md" "$TMP/cli-codex.before"
out="$(cli "$P" setup --antigravity)"
[ "$(grep -cF "$AG_MARKER" "$P/AGENTS.md")" -ge 1 ] && [ "$(grep -c '^## metaswarm on Antigravity' "$P/AGENTS.md")" = 1 ]
check "setup --antigravity appends the Antigravity section to an AGENTS.md that already mentions metaswarm" $?
head -c "$(wc -c < "$TMP/cli-codex.before" | tr -d ' ')" "$P/AGENTS.md" | cmp -s - "$TMP/cli-codex.before"
check "the existing Codex text is intact (the old file is a prefix of the new one)" $?
cp "$P/AGENTS.md" "$TMP/cli-codex.once"
out="$(cli "$P" setup --antigravity)"
cmp -s "$P/AGENTS.md" "$TMP/cli-codex.once"
check "a second setup --antigravity appends nothing" $?
P="$TMP/cli-plain"; mkdir -p "$P"
printf '# Notes\n\nnothing about the tool here\n' > "$P/AGENTS.md"
out="$(cli "$P" setup --antigravity)"
[ "$(grep -c '^## metaswarm on Antigravity' "$P/AGENTS.md")" = 1 ] && grep -q 'nothing about the tool here' "$P/AGENTS.md"
check "setup --antigravity on an AGENTS.md with no metaswarm text appends the Antigravity section" $?
P="$TMP/cli-all"; mkdir -p "$P"
out="$(cli "$P" setup --all)"
[ -f "$P/CLAUDE.md" ] && [ -f "$P/GEMINI.md" ] && [ "$(grep -c '^## metaswarm on Antigravity' "$P/AGENTS.md" 2>/dev/null)" = 1 ]
check "setup --all writes CLAUDE.md, GEMINI.md and an AGENTS.md with one Antigravity section" $?
P="$TMP/cli-codex-only"; mkdir -p "$P"
out="$(cli "$P" setup --codex)"
[ -f "$P/AGENTS.md" ] && ! grep -qF "$AG_MARKER" "$P/AGENTS.md"
check "setup --codex does not add the Antigravity section" $?
P="$TMP/cli-auto"; mkdir -p "$P"
out="$(cli "$P" setup)"
grep -qF "$AG_MARKER" "$P/AGENTS.md" 2>/dev/null && [ ! -f "$P/CLAUDE.md" ]
check "setup with only agy on PATH auto-detects antigravity" $?

echo "Test 3: lib/setup-mandatory-files.sh --platform antigravity"
mand() { OUT="$(PATH="$TOOLS" bash "$MANDATORY" "$@" 2>&1)"; RC=$?; }
jget() { printf '%s' "$OUT" | jq -r "$1" 2>/dev/null; }
P="$TMP/m-codex"; mkdir -p "$P"
{ printf '# Proj\n\nmine\n'; cat "$ROOT/templates/AGENTS-append.md"; } > "$P/AGENTS.md"
cp "$P/AGENTS.md" "$TMP/m-codex.before"
mand "$P" 100 "x" --platform antigravity
[ "$RC" = 0 ] && [ "$(jget .status)" = ok ] && [ "$(grep -c '^## metaswarm on Antigravity' "$P/AGENTS.md")" = 1 ]
check "AGENTS.md with the Codex metaswarm section -> Antigravity section appended, status ok" $?
head -c "$(wc -c < "$TMP/m-codex.before" | tr -d ' ')" "$P/AGENTS.md" | cmp -s - "$TMP/m-codex.before"
check "Codex text intact (the old file is a prefix of the new one)" $?
tail -c +"$(( $(wc -c < "$TMP/m-codex.before" | tr -d ' ') + 1 ))" "$P/AGENTS.md" | cmp -s - "$ROOT/skills/setup/templates/AGENTS-antigravity-append.md"
check "what was appended is exactly the AGENTS-antigravity-append.md template" $?
jget '.created[]' | grep -q 'AGENTS.md (appended Antigravity section)'
check "the JSON result reports the appended Antigravity section" $?
jget '.skipped[]' | grep -q 'shims (not needed for antigravity)' && [ ! -d "$P/.claude" ]
check "antigravity writes no Claude command shims" $?
cp "$P/AGENTS.md" "$TMP/m-codex.once"
mand "$P" 100 "x" --platform antigravity
cmp -s "$P/AGENTS.md" "$TMP/m-codex.once" && jget '.skipped[]' | grep -q 'AGENTS.md (already has the Antigravity section)'
check "a second run appends nothing and reports the section as present" $?
P="$TMP/m-new"; mkdir -p "$P"
mand "$P" 100 "x" --platform antigravity
[ "$(jget .status)" = ok ] && grep -q 'Workflow Enforcement' "$P/AGENTS.md" && [ "$(grep -c '^## metaswarm on Antigravity' "$P/AGENTS.md")" = 1 ] && [ -f "$P/.coverage-thresholds.json" ]
check "no AGENTS.md -> template written, Antigravity section appended, coverage file written" $?
P="$TMP/m-tmpl"; mkdir -p "$P"
cp "$ROOT/templates/AGENTS.md" "$P/AGENTS.md"
mand "$P" 100 "x" --platform antigravity
[ "$(grep -c '^## metaswarm on Antigravity' "$P/AGENTS.md")" = 1 ]
check "an AGENTS.md that only names the Antigravity adapter (the full template) still gets the section" $?
P="$TMP/m-codexonly"; mkdir -p "$P"
mand "$P" 100 "x" --platform codex
[ "$(jget .status)" = ok ] && ! grep -qF "$AG_MARKER" "$P/AGENTS.md"
check "--platform codex does not add the Antigravity section" $?
P="$TMP/m-all"; mkdir -p "$P"
mand "$P" 100 "x" --platform all
[ "$(jget .status)" = ok ] && [ -f "$P/CLAUDE.md" ] && [ -f "$P/GEMINI.md" ] && [ "$(grep -c '^## metaswarm on Antigravity' "$P/AGENTS.md")" = 1 ]
check "--platform all includes the Antigravity section once" $?
P="$TMP/m-bad"; mkdir -p "$P"
mand "$P" 100 "x" --platform antigravty
[ "$(jget .status)" = errors ] && jget '.errors[]' | grep -q 'Unknown platform: antigravty' && jget '.errors[]' | grep -q 'antigravity' && [ ! -f "$P/AGENTS.md" ]
check "an unknown platform is an error that lists antigravity, and writes no instruction file" $?
# A plugin copy without the Antigravity template: an error, not a silent skip.
PR2="$TMP/plugin copy"; mkdir -p "$PR2/lib" "$PR2/skills/setup"
cp "$MANDATORY" "$PR2/lib/"; cp -R "$ROOT/skills/setup/templates" "$PR2/skills/setup/templates"
rm -f "$PR2/skills/setup/templates/AGENTS-antigravity-append.md"
P="$TMP/m-notmpl"; mkdir -p "$P"; cp "$ROOT/templates/AGENTS-append.md" "$P/AGENTS.md"
OUT="$(PATH="$TOOLS" bash "$PR2/lib/setup-mandatory-files.sh" "$P" 100 "x" --platform antigravity 2>&1)"
[ "$(jget .status)" = errors ] && jget '.errors[]' | grep -q 'AGENTS-antigravity-append.md'
check "a missing Antigravity template is reported as an error" $?
grep -q -- '--platform claude|codex|gemini|antigravity|pi|all' "$MANDATORY"
check "the script's usage names antigravity" $?

echo "Test 4: consent wiring in the setup skill (content)"
S51="$(awk '/^### 5\.1 /{on=1} on && /^### 5\.2 /{exit} on{print}' "$SETUP_SKILL")"
has51() { grep -qF -- "$1" <<<"$S51"; }
has51 'consent <tool> --accept --risk-version <N>'
check "setup 5.1 names consent <tool> --accept --risk-version <N>" $?
has51 'consent <tool> --statement --json'
check "setup 5.1 takes the statement and N from consent <tool> --statement --json" $?
has51 'only after the user explicitly answers'
check "setup 5.1 says: only after the user explicitly answers" $?
# The accept command and its condition sit on one line, so the condition cannot be dropped alone
# (the rule sentence in 5.1 also has "only after the user explicitly answers").
grep -F -- 'consent <tool> --accept --risk-version <N>' <<<"$S51" | grep -qF 'only after the user explicitly answers B'
check "setup 5.1: the --accept line itself says only after the user explicitly answers B" $?
grep -qiE 'the C above is not a yes' <<<"$S51"
check "setup 5.1: choosing Option C is not a yes to the consent request" $?
has51 'consent <tool> --check'
check "setup 5.1 verifies the grant with consent <tool> --check" $?
grep -qiE 'never offer[^.]*same[- ]family' <<<"$S51"
check "setup 5.1 says never offer a same-family adapter" $?
has51 'metaswarm-host.sh' && has51 'family <tool>'
check "setup 5.1 takes the families from metaswarm-host.sh (host) and family <tool>" $?
grep -qE '"?ready"?' <<<"$S51" && has51 'health'
check "setup 5.1 offers only adapters whose health is ready" $?
# The three-option adapter decision, in order, with the safe option first.
a="$(grep -n '^\*\*Option A: Not now\*\* (Recommended)' <<<"$S51" | head -1 | cut -d: -f1)"
b="$(grep -n '^\*\*Option B: Enable for review only\*\*' <<<"$S51" | head -1 | cut -d: -f1)"
c="$(grep -n '^\*\*Option C: Enable for review and coding\*\*' <<<"$S51" | head -1 | cut -d: -f1)"
[ -n "$a" ] && [ -n "$b" ] && [ -n "$c" ] && [ "$a" -lt "$b" ] && [ "$b" -lt "$c" ]
check "setup 5.1 has the three-option decision: A Not now (Recommended), B review only, C review and coding" $?
# Option B's block (to the next option) sets only enabled: true and carries no consent command.
BBLK="$(awk '/^\*\*Option B: Enable for review only\*\*/{on=1; print; next} on && /^\*\*Option /{exit} on{print}' <<<"$S51")"
grep -qF 'enabled: true' <<<"$BBLK" && ! grep -q 'consent' <<<"$BBLK" && ! grep -q -- '--accept' <<<"$BBLK"
check "Enable for review only sets only enabled: true (no consent command in its block)" $?
CBLK="$(awk '/^\*\*Option C: Enable for review and coding\*\*/{on=1; print; next} on && /^\*\*Option |^Reply with/{exit} on{print}' <<<"$S51")"
grep -qF 'enabled: true' <<<"$CBLK" && grep -qi 'consent decision request' <<<"$CBLK"
check "Enable for review and coding sets enabled: true, then shows the consent decision request" $?
na="$(grep -n 'Not now' <<<"$S51" | head -1 | cut -d: -f1)"; al="$(grep -n 'Allow' <<<"$S51" | head -1 | cut -d: -f1)"
[ -n "$na" ] && [ -n "$al" ] && [ "$na" -lt "$al" ]
check "in setup 5.1 'Not now' comes before any 'Allow'" $?
grep -qiE 'dismiss|no answer|unclear' <<<"$S51" && grep -qi 'nothing is granted' <<<"$S51"
check "setup 5.1: a dismissed, missing or unclear answer grants nothing" $?
grep -qiE '(exits? non-zero|fails|empty)[^.]*(do not|never) (ask|run|accept)|do not ask[^.]*(fails|non-zero|empty)' <<<"$S51"
check "setup 5.1: a failed --statement call ends without asking or accepting" $?
grep -qF 'Codex/Antigravity/Claude' "$SETUP_SKILL" && ! grep -qF 'Codex/Gemini' "$SETUP_SKILL"
check "setup question 2 is reworded Codex/Antigravity/Claude" $?
grep -qF 'refresh-antigravity --if-template' "$SETUP_SKILL" && grep -qF 'stale-antigravity' "$SETUP_SKILL"
check "setup runs refresh-antigravity --if-template / stale-antigravity beside the Codex steps" $?
grep -qE 'antigravity \| pi\) instruction_file="AGENTS.md"' "$SETUP_SKILL"
check "setup final verification maps antigravity to AGENTS.md" $?
grep -qE '`codex`, `claude`, `gemini`, `antigravity`, `pi`,? or `all`' "$SETUP_SKILL"
check "setup platform list adds antigravity" $?

echo "Test 5: the consent decision request (four carriers)"
CARRIERS="$SETUP_SKILL $XT_SKILL $RULE_HEAD $AG_APPEND"
# dr <file>: the consent decision request block, from its Decision line to its Reply line.
dr() { awk '/\*\*Decision 1: Allow the `<tool>` adapter to write code on this machine\?\*\*/{on=1} on{print} on && /Reply with a letter/{exit}' "$1" 2>/dev/null; }
bad=""; ref=""
for f in $CARRIERS; do
  blk="$(dr "$f")"; n="${f#$ROOT/}"
  [ -n "$blk" ] || { bad="$bad $n(no block)"; continue; }
  [ -n "$ref" ] || ref="$blk"
  [ "$blk" = "$ref" ] || bad="$bad $n(differs)"
  [ "$(grep -c 'Allow the `<tool>` adapter to write code' "$f")" = 1 ] || bad="$bad $n(copies)"
done
[ -z "$bad" ]; check "setup SKILL, external-tools SKILL, rule head and AGENTS append carry the same consent decision request once:$bad" $?
grep -qE '^> \*\*Option A: Not now\*\* \(Recommended\)$' <<<"$ref"
check "consent request: Option A is Not now (Recommended)" $?
grep -qE '^> \*\*Option B: Allow\*\*$' <<<"$ref"
check "consent request: Option B is Allow" $?
[ "$(grep -cE '^> \*\*Option [A-Z]:' <<<"$ref")" = 2 ]
check "consent request has exactly two options" $?
[ "$(grep -c '^> - Pros:' <<<"$ref")" = 2 ] && [ "$(grep -c '^> - Cons:' <<<"$ref")" = 2 ] && [ "$(grep -c '^> - Why recommended:' <<<"$ref")" = 1 ]
check "consent request: Pros and Cons on both options, Why recommended once" $?
awk '/Option A:/{a=1} /Option B:/{a=0} a && /Why recommended/{ok=1} END{exit !ok}' <<<"$ref"
check "consent request: Why recommended sits on Option A" $?
grep -qF "Reply with a letter. If there's no answer: nothing is granted." <<<"$ref"
check "consent request: with no answer nothing is granted" $?
grep -qF '`statement`' <<<"$ref" && grep -qF 'isk statement version <N>' <<<"$ref"
check "consent request shows the statement and its version" $?
bad=""
for f in $CARRIERS "$RULE" "$ROOT/skills/setup/templates/AGENTS-antigravity-append.md" "$ROOT/skills/setup/templates/antigravity-rule-head.md"; do
  [ -f "$f" ] || { bad="$bad ${f#$ROOT/}(missing)"; continue; }
  grep -E 'Option A' "$f" | grep -v 'Not now' | grep -q . && bad="$bad ${f#$ROOT/}(an Option A that is not Not now)"
  grep -E 'Option A[^.;,)]*(Allow|Enable)' "$f" | grep -q . && bad="$bad ${f#$ROOT/}(Allow lettered A)"
done
[ -z "$bad" ]; check "no Allow (or Enable) option is lettered A in any file with the consent request:$bad" $?
bad=""
for f in $CARRIERS; do
  grep -qF 'Decision requests' "$f" 2>/dev/null && grep -qF 'delivery-scope.md' "$f" || bad="$bad ${f#$ROOT/}"
done
[ -z "$bad" ]; check "each carrier references Decision requests in delivery-scope.md:$bad" $?
bad=""
for f in $CARRIERS; do
  grep -qiE 'before the statement (was|is) shown[^.]*never counts|never counts[^.]*before the statement' "$f" 2>/dev/null || bad="$bad ${f#$ROOT/}"
  grep -qF -- '--check' "$f" 2>/dev/null || bad="$bad ${f#$ROOT/}(no --check)"
done
for f in "$XT_SKILL" "$RULE_HEAD" "$AG_APPEND"; do
  grep -F -- 'consent <tool> --accept --risk-version <N>' "$f" 2>/dev/null | grep -qF 'Only when the reply to that request is an explicit B' || bad="$bad ${f#$ROOT/}(accept without its condition)"
done
[ -z "$bad" ]; check "each carrier: the --accept line carries its condition; an answer given before the statement is shown never counts; the grant is verified with --check:$bad" $?

echo "Test 6: the consent rule sentence (templates, rule, skill)"
bad=""
for f in "$RULE_HEAD" "$RULE" "$ROOT/templates/CLAUDE.md" "$ROOT/templates/AGENTS.md" "$ROOT/templates/GEMINI.md" "$ROOT/GEMINI.md" \
  "$XT_SKILL" "$AG_APPEND" "$SETUP_SKILL" \
  "$ROOT/skills/setup/templates/CLAUDE.md" "$ROOT/skills/setup/templates/AGENTS.md" "$ROOT/skills/setup/templates/GEMINI.md"; do
  # One sentence (one line) carries the whole rule, so no part of it can be dropped alone.
  grep -F 'only after the user explicitly answers yes to the risk decision request' "$f" 2>/dev/null \
    | grep -F '"keep going"' | grep -F '"use your judgment"' | grep -F 'never count' \
    | grep -F 'consent_required' | grep -F 'skip the adapter' | grep -F 'fall back to the next implementer' | grep -qF 'ask once' \
    || bad="$bad ${f#$ROOT/}"
done
[ -z "$bad" ]; check "every template, the rule and the skills carry the consent rule with \"keep going\" in the never-counts sentence:$bad" $?
! grep -qF 'T12-CONSENT-PLACEHOLDER' "$RULE_HEAD" && ! grep -qF 'T12-CONSENT-PLACEHOLDER' "$RULE"
check "the rule head's consent placeholder is filled (gone from the head and the rule)" $?
grep -q '^## Consent for coding adapters' "$RULE"
check "the generated rule has the consent section" $?
sz="$(wc -c < "$RULE" | tr -d ' ')"; [ "$sz" -lt 24000 ]
check "the rule stays under 24,000 bytes (size=$sz)" $?
grep -qF 'never on "keep going"' "$XT_SKILL" && grep -qF 'consent --statement --json' "$XT_SKILL"
check "external-tools SKILL keeps its pinned consent strings" $?
grep -qiE 'once per session' "$XT_SKILL" && grep -qiE '`excluded`' "$XT_SKILL"
check "external-tools SKILL: ask once per session when reviewers excludes the adapter for consent" $?
# Every consent flag the docs name is one the real CLI has.
bad=""
for f in $CARRIERS "$STATUS_SKILL"; do
  for flag in $(grep -oE 'consent (<tool>|antigravity|claude) (--[a-z-]+ ?(--[a-z-]+)?)' "$f" 2>/dev/null | grep -oE -- '--[a-z-]+' | sort -u); do
    case "$flag" in --statement|--json|--accept|--risk-version|--check|--revoke) ;; *) bad="$bad ${f#$ROOT/}:$flag";; esac
  done
done
[ -z "$bad" ]; check "every consent flag in the docs is a real one:$bad" $?
# The documented flow, against the real resolver, in a temp repo with a temp consent store.
REPO="$(new_repo)"
hrun() { (cd "$REPO" && PATH="$TOOLS" bash "$HOSTSH" "$@" 2>/dev/null); }
N="$(hrun consent antigravity --statement --json | jq -r .risk_version)"
hrun consent antigravity --check >/dev/null; r0=$?
hrun consent antigravity --accept --risk-version "$((N + 1))" >/dev/null; hrun consent antigravity --check >/dev/null; r1=$?
hrun consent antigravity --accept --risk-version "$N" >/dev/null; hrun consent antigravity --check >/dev/null; r2=$?
hrun consent claude --check >/dev/null; r3=$?
hrun consent antigravity --revoke >/dev/null; hrun consent antigravity --check >/dev/null; r4=$?
[ -n "$N" ] && [ "$r0" = 1 ] && [ "$r1" = 1 ] && [ "$r2" = 0 ] && [ "$r3" = 1 ] && [ "$r4" = 1 ]
check "documented flow on the real resolver: not granted; a wrong version grants nothing; accept N grants that tool only; revoke removes it ($r0 $r1 $r2 $r3 $r4)" $?
case "$XDG_CONFIG_HOME" in "$MS_NEUTRAL_ROOT"/*) [ -f "$XDG_CONFIG_HOME/metaswarm/consent.json" ];; *) false;; esac
check "the consent store used by this suite is under the temp XDG_CONFIG_HOME" $?
rm -rf "$REPO"

echo "Test 7: plugin-root resolution (setup and status snippets, run)"
ns="$(marked "$SETUP_SKILL" "$TMP/root-setup")"; nt="$(marked "$STATUS_SKILL" "$TMP/root-status")"
[ "$ns" -ge 2 ] && [ "$nt" -ge 1 ]
check "setup carries the marked resolution block twice and status once (setup=$ns status=$nt)" $?
bad=""
for f in "$TMP"/root-setup/* "$TMP"/root-status/*; do [ -f "$f" ] && cmp -s "$f" "$TMP/root-setup/1" || bad="$bad $f"; done
[ -z "$bad" ] && [ -s "$TMP/root-setup/1" ]
check "every copy of the resolution block is identical" $?
BLK="$TMP/root-setup/1"
# The six steps appear in order.
pos() { grep -nF -- "$1" "$BLK" 2>/dev/null | head -1 | cut -d: -f1; }
# agy's own install (the fixed dir, then agy plugin list) is one function: called first inside agy and
# last everywhere else.
p5="$(pos '.gemini/config/plugins/metaswarm')"; p6="$(pos 'agy plugin list --json')"
p0="$(pos 'ANTIGRAVITY_AGENT')"; p1="$(pos '${PLUGIN_ROOT:-')"; p2="$(pos 'CLAUDE_PLUGIN_ROOT')"; p3="$(pos 'plugins/cache')"
p4="$(pos 'command -v metaswarm-agents.sh')"; p7="$(grep -nF 'PLUGIN_ROOT="$(agy_plugin_root)"' "$BLK" 2>/dev/null | tail -1 | cut -d: -f1)"
[ -n "$p0" ] && [ -n "$p1" ] && [ -n "$p2" ] && [ -n "$p3" ] && [ -n "$p4" ] && [ -n "$p5" ] && [ -n "$p6" ] && [ -n "$p7" ] \
  && [ "$p5" -lt "$p6" ] && [ "$p6" -lt "$p0" ] && [ "$p0" -lt "$p1" ] \
  && [ "$p1" -le "$p2" ] && [ "$p2" -lt "$p3" ] && [ "$p3" -lt "$p4" ] && [ "$p4" -lt "$p7" ]
check "the block's order: agy's own install when ANTIGRAVITY_AGENT is set, then PLUGIN_ROOT, CLAUDE_PLUGIN_ROOT, Codex/Gemini paths, command -v, then agy's own install (~/.gemini/config/plugins, agy plugin list)" $?
grep -qF 'dirname "$(dirname "$(command -v metaswarm-agents.sh)")"' "$BLK" 2>/dev/null
check "step 4 is dirname(dirname(command -v metaswarm-agents.sh))" $?
# resolve <extra PATH dir or ""> [VAR=value ...]: run the block in a clean env, print PLUGIN_ROOT.
H="$TMP/rhome"; mkdir -p "$H"
resolve() {
  local extra="$1"; shift
  ( cd "$TMP" && env -i HOME="$H" PATH="${extra:+$extra:}$TOOLS" FAKE_LOG="$FAKE_LOG" "$@" \
      bash -c '. "$0"; printf "%s" "${PLUGIN_ROOT:-}"' "$BLK" 2>/dev/null )
}
ONPATH="$TMP/on path/plugin"; mkdir -p "$ONPATH/bin" "$ONPATH/lib"
printf '#!/bin/sh\n' > "$ONPATH/bin/metaswarm-agents.sh"; chmod +x "$ONPATH/bin/metaswarm-agents.sh"
CH="$TMP/codexhome"; CACHE="$CH/plugins/cache/mk/metaswarm/1.0.0"; mkdir -p "$CACHE/lib"; : > "$CACHE/lib/setup-mandatory-files.sh"
LISTED="$TMP/listed plugin \$(touch $TMP/pwned)"; mkdir -p "$LISTED"
jq -n --arg p "$LISTED" '[{name:"other",path:"/nowhere"},{name:"metaswarm",version:"0.99.3",path:$p}]' > "$TMP/plugins.json"
[ "$(resolve "" PLUGIN_ROOT=/a/b CLAUDE_PLUGIN_ROOT=/c/d)" = "/a/b" ]
check "1: PLUGIN_ROOT wins" $?
[ "$(resolve "$ONPATH/bin" CLAUDE_PLUGIN_ROOT=/c/d)" = "/c/d" ]
check "2: CLAUDE_PLUGIN_ROOT beats the later steps" $?
[ "$(resolve "$ONPATH/bin" extensionPath=/e/f CODEX_HOME="$CH")" = "/e/f" ]
check "3a: the Gemini extensionPath beats the later steps" $?
[ "$(resolve "$ONPATH/bin" CODEX_HOME="$CH")" = "$CACHE" ]
check "3b: the Codex plugin cache beats command -v" $?
mkdir -p "$H/.gemini/config/plugins/metaswarm"
[ "$(resolve "$ONPATH/bin:$FAKES" FAKE_AGY_PLUGINS="$TMP/plugins.json")" = "$ONPATH" ]
check "4: command -v metaswarm-agents.sh beats the fixed agy path (path with a space)" $?
[ "$(resolve "$FAKES" FAKE_AGY_PLUGINS="$TMP/plugins.json")" = "$H/.gemini/config/plugins/metaswarm" ]
check "5: ~/.gemini/config/plugins/metaswarm beats agy plugin list" $?
rm -rf "$H/.gemini"
[ "$(resolve "$FAKES" FAKE_AGY_PLUGINS="$TMP/plugins.json")" = "$LISTED" ] && [ ! -e "$TMP/pwned" ]
check "6: the path of the plugin named metaswarm from agy plugin list --json (hostile characters stay literal)" $?
jq -n --arg p "$LISTED" '{plugins:[{name:"metaswarm",path:$p}]}' > "$TMP/plugins2.json"
[ "$(resolve "$FAKES" FAKE_AGY_PLUGINS="$TMP/plugins2.json")" = "$LISTED" ]
check "6: also when agy wraps the list in an object" $?
printf 'not json\n' > "$TMP/plugins3.json"
[ -z "$(resolve "$FAKES" FAKE_AGY_PLUGINS="$TMP/plugins3.json")" ] && [ -z "$(resolve "$FAKES")" ] && [ -z "$(resolve "")" ]
check "nothing found (bad JSON, no metaswarm entry, no agy) leaves PLUGIN_ROOT empty" $?
jq -n '[{name:"metaswarm",path:"/does/not/exist"}]' > "$TMP/plugins4.json"
[ -z "$(resolve "$FAKES" FAKE_AGY_PLUGINS="$TMP/plugins4.json")" ]
check "a listed path that is not a directory is not used" $?
# Inside agy (ANTIGRAVITY_AGENT set), agy's own install wins over everything another host can leak into the
# environment agy inherits: PLUGIN_ROOT, CLAUDE_PLUGIN_ROOT, the Codex cache and a Claude plugin bin/ on PATH
# (the live proof on agy 1.5.30 resolved ~/.claude/plugins/cache/.../0.99.1 and the Codex cache).
CLBIN="$H/.claude/plugins/cache/mk/metaswarm/0.99.1"; mkdir -p "$CLBIN/bin"
printf '#!/bin/sh\n' > "$CLBIN/bin/metaswarm-agents.sh"; chmod +x "$CLBIN/bin/metaswarm-agents.sh"
LEAK=(PLUGIN_ROOT=/a/b CLAUDE_PLUGIN_ROOT=/c/d CODEX_HOME="$CH")
mkdir -p "$H/.gemini/config/plugins/metaswarm"
[ "$(resolve "$CLBIN/bin:$FAKES" ANTIGRAVITY_AGENT=1 "${LEAK[@]}" FAKE_AGY_PLUGINS="$TMP/plugins.json")" = "$H/.gemini/config/plugins/metaswarm" ]
check "0: inside agy, ~/.gemini/config/plugins/metaswarm beats leaked PLUGIN_ROOT, CLAUDE_PLUGIN_ROOT, the Codex cache and a Claude bin/ on PATH" $?
[ "$(resolve "$CLBIN/bin:$FAKES" ANTIGRAVITY_AGENT=1 CODEX_HOME="$CH" FAKE_AGY_PLUGINS="$TMP/plugins.json")" = "$H/.gemini/config/plugins/metaswarm" ]
check "0: inside agy, the fixed dir beats the Codex cache and the Claude bin/ on PATH (no env leak)" $?
rm -rf "${H:?}/.gemini"
[ "$(resolve "$CLBIN/bin:$FAKES" ANTIGRAVITY_AGENT=1 "${LEAK[@]}" FAKE_AGY_PLUGINS="$TMP/plugins.json")" = "$LISTED" ] && [ ! -e "$TMP/pwned" ]
check "0: inside agy with no fixed dir, the path agy plugin list reports beats every leaked copy" $?
[ "$(resolve "$CLBIN/bin:$FAKES" ANTIGRAVITY_AGENT=1 CODEX_HOME="$CH")" = "$CACHE" ]
check "0: inside agy with no agy install found, the old order still resolves (Codex cache)" $?
[ "$(resolve "$CLBIN/bin:$FAKES" ANTIGRAVITY_AGENT=1 PLUGIN_ROOT=/a/b FAKE_AGY_PLUGINS="$TMP/plugins4.json")" = "/a/b" ]
check "0: inside agy, a failed agy lookup leaves an existing PLUGIN_ROOT as it was" $?
mkdir -p "$H/.gemini/config/plugins/metaswarm"
[ "$(resolve "$CLBIN/bin:$FAKES" CODEX_HOME="$CH" FAKE_AGY_PLUGINS="$TMP/plugins.json")" = "$CACHE" ] \
  && [ "$(resolve "$CLBIN/bin:$FAKES" FAKE_AGY_PLUGINS="$TMP/plugins.json")" = "$CLBIN" ] \
  && [ "$(resolve "$CLBIN/bin:$FAKES" CLAUDE_PLUGIN_ROOT=/c/d)" = "/c/d" ]
check "outside agy (no ANTIGRAVITY_AGENT) the old order holds: Codex cache, then command -v, both before the fixed agy dir" $?
rm -rf "${H:?}/.gemini" "${H:?}/.claude"
grep -qiE 'PLUGIN_ROOT[^.]*empty[^.]*(stop|do not|tell)' "$SETUP_SKILL"
check "setup says what to do when PLUGIN_ROOT stays empty" $?

echo "Test 8: platform derivation (setup final verification, run)"
nv="$(fenced "$SETUP_SKILL" 'case "$platform" in' "$TMP/verify")"
[ "$nv" = 1 ]; check "setup has one final-verification block (found $nv)" $?
VB="$TMP/verify/1"
a="$(grep -n 'ANTIGRAVITY_AGENT' "$VB" 2>/dev/null | head -1 | cut -d: -f1)"; b="$(grep -n 'PLUGIN_ROOT' "$VB" 2>/dev/null | head -1 | cut -d: -f1)"
[ -n "$a" ] && [ -n "$b" ] && [ "$a" -lt "$b" ]
check "derivation checks ANTIGRAVITY_AGENT before PLUGIN_ROOT (and CLAUDE_PLUGIN_ROOT)" $?
PV="$TMP/verify-proj"; mkdir -p "$PV"; printf 'metaswarm\n' > "$PV/AGENTS.md"; printf 'metaswarm\n' > "$PV/CLAUDE.md"; : > "$PV/.coverage-thresholds.json"
derive() { ( cd "$PV" && env -i HOME="$H" PATH="$TOOLS" "$@" bash "$VB" 2>&1 | head -1 ); }
[ "$(derive ANTIGRAVITY_AGENT=1 PLUGIN_ROOT=/x CLAUDE_PLUGIN_ROOT=/y CODEX_HOME=/z)" = "AGENTS.md:" ]
check "ANTIGRAVITY_AGENT with PLUGIN_ROOT, CLAUDE_PLUGIN_ROOT and CODEX_HOME set -> AGENTS.md (antigravity)" $?
( cd "$PV" && env -i HOME="$H" PATH="$TOOLS" ANTIGRAVITY_AGENT=1 CLAUDE_PLUGIN_ROOT=/y bash "$VB" 2>&1 ) | grep -q 'shims:'
[ $? -ne 0 ]; check "under ANTIGRAVITY_AGENT the Claude shim check does not run" $?
[ "$(derive CLAUDE_PLUGIN_ROOT=/y)" = "CLAUDE.md:" ] && [ "$(derive PLUGIN_ROOT=/x)" = "AGENTS.md:" ] && [ "$(derive)" = "CLAUDE.md:" ]
check "without ANTIGRAVITY_AGENT the derivation is unchanged (claude, codex, default claude)" $?
grep -qF 'ANTIGRAVITY_AGENT' "$STATUS_SKILL" && grep -qiE 'Antigravity:.*`ANTIGRAVITY_AGENT`.*(first|before)' "$STATUS_SKILL"
check "status detects Antigravity via ANTIGRAVITY_AGENT, checked first" $?
grep -qiE '`antigravity`[^|]*`ANTIGRAVITY_AGENT`[^|]*(first|before)' "$SETUP_SKILL"
check "setup's platform list says antigravity when ANTIGRAVITY_AGENT is set, checked first" $?

echo "Test 9: stale Codex skill links (setup and status snippets, run)"
n1="$(fenced "$SETUP_SKILL" '.agents/skills/metaswarm-' "$TMP/stale-setup")"; n2="$(fenced "$STATUS_SKILL" '.agents/skills/metaswarm-' "$TMP/stale-status")"
[ "$n1" = 1 ] && [ "$n2" = 1 ] && cmp -s "$TMP/stale-setup/1" "$TMP/stale-status/1"
check "setup and status carry the same stale-link snippet (setup=$n1 status=$n2)" $?
SB="$TMP/stale-setup/1"
SH="$TMP/stale home"; mkdir -p "$SH/.agents/skills" "$SH/.codex/metaswarm/skills/start" "$TMP/elsewhere/skill"
ln -s "$SH/.codex/metaswarm/skills/start" "$SH/.agents/skills/metaswarm-start"
ln -s "$SH/.codex/metaswarm/skills/gone" "$SH/.agents/skills/metaswarm-gone"
ln -s "$TMP/elsewhere/skill" "$SH/.agents/skills/metaswarm-other"
mkdir -p "$SH/.agents/skills/metaswarm-realdir"
out="$( cd "$TMP" && env -i HOME="$SH" PATH="$TOOLS" bash "$SB" 2>&1 )"
grep -q 'metaswarm-start' <<<"$out" && grep -q 'metaswarm-gone' <<<"$out" && grep -qE '(^|[[:space:]])rm ' <<<"$out"
check "links into the old Codex install are reported with an rm command" $?
! grep -q 'metaswarm-other' <<<"$out" && ! grep -q 'metaswarm-realdir' <<<"$out"
check "a link that points elsewhere and a real directory are not reported" $?
[ -L "$SH/.agents/skills/metaswarm-start" ] && [ -L "$SH/.agents/skills/metaswarm-gone" ] && [ -L "$SH/.agents/skills/metaswarm-other" ] && [ -d "$SH/.agents/skills/metaswarm-realdir" ] && [ -d "$SH/.codex/metaswarm/skills/start" ]
check "running the snippet deletes nothing" $?
# The printed command, run by the user, removes exactly that link (a path with a space).
cmd="$(grep -E 'rm ' <<<"$out" | grep 'metaswarm-start' | head -1 | sed 's/^.*run: //')"
( PATH="$TOOLS"; eval "$cmd" ) 2>/dev/null
[ ! -e "$SH/.agents/skills/metaswarm-start" ] && [ ! -L "$SH/.agents/skills/metaswarm-start" ] && [ -d "$SH/.codex/metaswarm/skills/start" ] && [ -L "$SH/.agents/skills/metaswarm-other" ]
check "the printed rm command removes only that link" $?
out="$( cd "$TMP" && env -i HOME="$TMP/rhome" PATH="$TOOLS" bash "$SB" 2>&1 )"; [ $? -eq 0 ] && [ -z "$out" ]
check "no ~/.agents/skills -> no output, exit 0" $?
bad=""
for f in "$SETUP_SKILL" "$STATUS_SKILL"; do
  fenced "$f" 'rm' "$TMP/rm-$(basename "$(dirname "$f")")" >/dev/null
  for b in "$TMP/rm-$(basename "$(dirname "$f")")"/*; do
    [ -f "$b" ] || continue
    grep -nE '(^|[;&|(]|then|do|else)[[:space:]]*(sudo[[:space:]]+)?rm[[:space:]]' "$b" | grep -q . && bad="$bad ${f#$ROOT/}"
  done
  grep -qiE '(delete|remove)s? nothing|never (delete|remove)' "$f" || bad="$bad ${f#$ROOT/}(no delete-nothing text)"
done
[ -z "$bad" ]; check "no code block in setup or status runs rm; the text says nothing is deleted:$bad" $?

echo "Test 10: status skill"
grep -qF '.antigravity-plugin/plugin.json' "$STATUS_SKILL"
check "status reads the plugin version from .antigravity-plugin/plugin.json on Antigravity" $?
grep -qF 'agy plugin list --json' "$STATUS_SKILL" && grep -qiE 'agy plugin list --json[^.]*version|version[^.]*agy plugin list --json' "$STATUS_SKILL"
check "status reports the agy install state: the agy plugin list --json entry and its version" $?
S9="$(awk '/^### 9\. /{on=1} on && /^### 10\. /{exit} on{print}' "$STATUS_SKILL")"
grep -qF 'metaswarm-host.sh' <<<"$S9" && grep -qF 'reviewers' <<<"$S9" && grep -qF '`excluded`' <<<"$S9" && grep -qF '`message`' <<<"$S9"
check "status external tools uses metaswarm-host.sh reviewers and prints every excluded entry with its message" $?
! grep -q 'command -v gemini' <<<"$S9"
check "status external tools no longer checks only codex and gemini by hand" $?
grep -qiE 'never (grants|runs)[^.]*consent|consent[^.]*never' <<<"$S9"
check "status never grants consent itself" $?

echo "Test 11: Gemini TOML prompts (ms-dkl.1)"
LINE='Set PLUGIN_ROOT to that directory first, so its snippets find bin/ and lib/ in the extension.'
bad=""
for c in setup update status; do
  f="$ROOT/commands/metaswarm/$c.toml"
  grep -qF -- "$LINE" "$f" 2>/dev/null || { bad="$bad $c(line)"; continue; }
  # "that directory" needs its referent before the line.
  python3 - "$f" "$LINE" <<'PY' || bad="$bad $c(no directory named before the line)"
import sys
t = open(sys.argv[1], encoding="utf-8").read()
i = t.find(sys.argv[2]); j = t.find("~/.gemini/extensions/metaswarm/")
sys.exit(0 if 0 <= j < i else 1)
PY
done
[ -z "$bad" ]; check "the setup, update and status TOML prompts carry the PLUGIN_ROOT line after naming the directory:$bad" $?
n="$(grep -lF -- "$LINE" "$ROOT"/commands/metaswarm/*.toml | wc -l | tr -d ' ')"
[ "$n" -ge 7 ]; check "the prompts that already had the line still have it ($n files)" $?

echo "Test 12: platform-adaptation.md"
PA="$ROOT/skills/start/references/platform-adaptation.md"
res="$(awk '
  /^\|/ { if (!intab) { intab = 1; tables++; has = 0 } if ($0 ~ /Antigravity/) has = 1; next }
  { if (intab) { if (!has) missing++; intab = 0 } }
  END { if (intab && !has) missing++; print tables + 0, missing + 0 }' "$PA")"
[ "${res%% *}" -ge 4 ] && [ "${res##* }" = 0 ]
check "every table in platform-adaptation.md has Antigravity (tables, missing: $res)" $?
grep -q '^### Antigravity' "$PA" && grep -qF 'invoke_subagent' "$PA" && grep -qF 'antigravity-tools.md' "$PA"
check "platform-adaptation.md has an Antigravity dispatch section pointing at antigravity-tools.md" $?

echo "Test 13: the Antigravity AGENTS.md section"
[ -f "$AG_APPEND" ] && cmp -s "$AG_APPEND" "$ROOT/skills/setup/templates/AGENTS-antigravity-append.md"
check "templates/AGENTS-antigravity-append.md exists with its skills/setup/templates mirror" $?
grep -q '^## metaswarm on Antigravity$' "$AG_APPEND" 2>/dev/null && [ -z "$(head -1 "$AG_APPEND")" ]
check "it starts with a blank line and the marker heading" $?
grep -qF 'metaswarm-host.sh' "$AG_APPEND" 2>/dev/null && grep -qF 'metaswarm-snapshot.sh' "$AG_APPEND" && grep -qF 'antigravity-tools.md' "$AG_APPEND"
check "it says to run metaswarm-host.sh for the host and points at the snapshot bracket" $?
bad=""
for w in start-task prime brainstorm review-design handle-pr-comments external-tools-health update; do
  [ -d "$ROOT/antigravity/skills/$w" ] && grep -qF "\`$w\`" "$AG_APPEND" 2>/dev/null || bad="$bad $w"
done
[ -z "$bad" ]; check "it names the wrapper skills:$bad" $?
! grep -qE '\$(start|setup|status)\b' "$AG_APPEND" 2>/dev/null
check "it does not use Codex \$name invocations" $?

echo "Test 14: external-tools SKILL size guard and generated copies"
body() { awk 'c>=2{print} /^---[[:space:]]*$/{c++}' "$1"; }
b="$(body "$XT_SKILL" | wc -c | tr -d ' ')"
want='On Antigravity this skill is longer than the loader shows: read the full file at `~/.gemini/config/plugins/metaswarm/skills/external-tools/SKILL.md` before acting (if that path is missing, take the `path` of the plugin named `metaswarm` from `agy plugin list --json`).'
{ [ "$b" -le 24000 ] || [ "$(body "$XT_SKILL" | head -1)" = "$want" ]; }
check "external-tools SKILL body is $b bytes: over 24,000 it starts with the guard line" $?
( cd "$ROOT" && PATH="$TOOLS" node lib/sync-resources.js --check >/dev/null 2>&1 )
check "sync-resources --check passes (mirrors, rule and TOML prompts are generated)" $?

echo ""
echo "Results: $PASS passed, $FAIL failed"
DONE=1
[ "$FAIL" -eq 0 ]
