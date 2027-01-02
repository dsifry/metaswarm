#!/usr/bin/env bash
# tests/external-tools/test-adapter-common.sh
# Shared adapter helpers in skills/external-tools/adapters/_common.sh and the two existing
# adapters (codex.sh, gemini.sh): same-family and nested-run refusal, the fail-closed resolver
# lookup, private session logs, the stdin-aware safe_invoke, the env allowlist and the
# base-relative scope check (#137, Task 5).
#
# Fake binaries only: the real codex, gemini, agy and claude are never called. HOME and the XDG
# dirs are temp dirs (ms_neutral_env), so nothing touches the real ~/.claude/sessions.
# Bash 3.2 compatible.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
ADAPTERS="$REPO_ROOT/skills/external-tools/adapters"
COMMON="$ADAPTERS/_common.sh"
SNAPSHOT="$REPO_ROOT/bin/metaswarm-snapshot.sh"
HOSTBIN="$REPO_ROOT/bin/metaswarm-host.sh"
LEGACY_FIX="$SCRIPT_DIR/fixtures/legacy"
PASS=0
FAIL=0

# shellcheck source=tests/external-tools/helpers.sh
source "$SCRIPT_DIR/helpers.sh"
ms_neutral_env
# No real key may reach a fake's env log, and no installed plugin may stand in for the resolver.
unset OPENAI_API_KEY CODEX_API_KEY GEMINI_API_KEY GOOGLE_APPLICATION_CREDENTIALS ANTHROPIC_API_KEY
unset CLAUDE_PLUGIN_ROOT PLUGIN_ROOT HTTPS_PROXY HTTP_PROXY NO_PROXY SSL_CERT_FILE NODE_EXTRA_CA_CERTS
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE

TMP_BASE="$(mktemp -d)"
export TMP_BASE
# bash 3.2 exits with the EXIT trap's status (0) when `set -u` aborts the script,
# so a crash would look like a pass. DONE is set only after the summary runs.
DONE=0
trap 'rm -rf "${TMP_BASE:?}" "${MS_NEUTRAL_ROOT:?}"; [ "$DONE" = 1 ] || { echo "ABORTED before summary" >&2; exit 1; }' EXIT

pass() { PASS=$((PASS + 1)); echo "  PASS: $1"; }
fail() { FAIL=$((FAIL + 1)); echo "  FAIL: $1"; }
check() { if [ "$2" = "0" ]; then pass "$1"; else fail "$1"; fi; }

SESSIONS="$HOME/.claude/sessions"
MARK_GITMETA="inspect .git/config and .git/hooks before running git in this repo"

# cm <snippet>: run a shell snippet with _common.sh sourced (cwd: CM_DIR or TMP_BASE).
# Sets OUT, ERR, RC. Values reach the snippet through exported variables, never by interpolation.
cm() {
  RC=0
  (cd "${CM_DIR:-$TMP_BASE}" && bash -c 'source "$1"; eval "$2"' _ "$COMMON" "$1" >"$TMP_BASE/cm.out" 2>"$TMP_BASE/cm.err") || RC=$?
  OUT="$(cat "$TMP_BASE/cm.out")"
  ERR="$(cat "$TMP_BASE/cm.err")"
}

# t5_repo: a temp git repo on branch t5-main with a local identity and two commits. Prints its path.
N=0
t5_repo() {
  local d
  d="$(mktemp -d "$TMP_BASE/repo.XXXXXX")"
  mkdir -p "$d/src" "$d/other" "$d/.beads"
  git -C "$d" init -q
  git -C "$d" checkout -q -b t5-main
  git -C "$d" config user.name metaswarm-test
  git -C "$d" config user.email noreply@example.invalid
  git -C "$d" config commit.gpgsign false
  printf 'seed\n' > "$d/README.md"
  git -C "$d" add README.md
  git -C "$d" commit -q -m seed
  printf 'a\n' > "$d/src/a.txt"
  printf 'b\n' > "$d/other/b.txt"
  printf 't\n' > "$d/.beads/t.txt"
  printf 'ignored.log\n' > "$d/.gitignore"
  git -C "$d" add -A
  git -C "$d" commit -q -m base
  printf '%s\n' "$d"
}
tcommit() { git -C "$1" -c core.hooksPath=/dev/null commit -q -m "$2"; }

# ---------------------------------------------------------------------------
# Fake codex and gemini. They run under the adapters' env -i, so a case is chosen by a file
# beside the fake (not an env variable) and logs go beside it too.
# >>> legacy-capture (tests/external-tools/fixtures/legacy/*.json were captured with exactly
# this block against the adapters at 14cb6a4, before Task 5 changed them)
# ---------------------------------------------------------------------------
FAKE="$TMP_BASE/fakebin"
mkdir -p "$FAKE"
make_fake_legacy() {
  local name="$1"
  cat > "$FAKE/$name" <<FAKE_EOF
#!/usr/bin/env bash
NAME=$name
FAKE_EOF
  cat >> "$FAKE/$name" <<'FAKE_EOF'
here="$(cd "$(dirname "$0")" && pwd)"
mkdir -p "$here/log"
{ for a in "$@"; do printf '%s\n' "$a"; done; printf -- '--\n'; } >> "$here/log/$NAME.argv"
case "${1:-}" in
  --version) echo "$NAME 9.9.9"; exit 0 ;;
  login) exit 0 ;;
esac
{ env; printf -- '--\n'; } >> "$here/log/$NAME.env"
case "$(cat "$here/$NAME.case" 2>/dev/null || echo ok)" in
  ok) printf '%s\n' '{"usage":{"input_tokens":3,"output_tokens":4},"usageMetadata":{"promptTokenCount":5,"candidatesTokenCount":6}}'; exit 0 ;;
  auth) echo "401 unauthorized" >&2; exit 1 ;;
  crash) printf 'partial output\n'; echo "boom" >&2; exit 2 ;;
  rate) echo "429 too many requests" >&2; exit 1 ;;
  slow) exec sleep 30 ;;
esac
FAKE_EOF
  chmod +x "$FAKE/$name"
}
make_fake_legacy codex
make_fake_legacy gemini
fake_reset() { rm -rf "$FAKE/log"; rm -f "$FAKE/codex.case" "$FAKE/gemini.case"; }
fake_ran() { [ -f "$FAKE/log/$1.env" ]; }

# run_ad <adapters-dir> <cwd> <tool> <args...>: sets OUT, ERR, RC. The fakes are first on PATH.
run_ad() {
  local adir="$1" cwd="$2" tool="$3"
  shift 3
  RC=0
  (cd "$cwd" && PATH="$FAKE:$PATH" bash "$adir/$tool.sh" "$@" >"$TMP_BASE/ad.out" 2>"$TMP_BASE/ad.err" </dev/null) || RC=$?
  OUT="$(cat "$TMP_BASE/ad.out")"
  ERR="$(cat "$TMP_BASE/ad.err")"
}

# legacy_envelope <adapters-dir> <tool> <command> <case> [extra args...]: writes the adapter's
# stdout, with the two run-dependent values (duration, sha) replaced, to $TMP_BASE/legacy.out.
# Sets RC. Call it directly (not in a command substitution), so RC survives.
# (gemini.sh implement lets `git commit` print its "[branch sha] subject" line on stdout before
# the JSON; that is today's behaviour, pinned here as it is, with the short sha replaced.)
legacy_envelope() {
  local adir="$1" tool="$2" cmd="$3" kase="$4"
  shift 4
  local repo
  repo="$(t5_repo)"
  printf 'do it\n' > "$TMP_BASE/prompt.md"
  fake_reset
  printf '%s\n' "$kase" > "$FAKE/$tool.case"
  local tmo=30
  [ "$kase" = slow ] && tmo=1
  if [ "$cmd" = implement ]; then
    run_ad "$adir" "$repo" "$tool" implement --worktree "$repo" --prompt-file "$TMP_BASE/prompt.md" --timeout "$tmo" "$@"
  else
    run_ad "$adir" "$repo" "$tool" review --worktree "$repo" --rubric-file "$TMP_BASE/prompt.md" --spec-file "$TMP_BASE/prompt.md" --timeout "$tmo" "$@"
  fi
  printf '%s\n' "$OUT" | sed -E 's/"duration_seconds": [0-9]+/"duration_seconds": 0/; s/"git_sha": "[0-9a-f]+"/"git_sha": "SHA"/; s/^\[t5-main [0-9a-f]+\]/[t5-main SHA]/' > "$TMP_BASE/legacy.out"
}
LEGACY_CASES="implement:ok review:ok implement:auth review:crash implement:rate review:slow"
# <<< legacy-capture

ENVELOPE_KEYS="schema_version tool command model attempt exit_code branch git_sha files_changed diff_stats duration_seconds cost raw_log error_type"

echo "Test: codex.sh / gemini.sh envelopes are byte-identical to the pre-change fixtures (classify_error regression)"
for tool in codex gemini; do
  for cc in $LEGACY_CASES; do
    cmd="${cc%%:*}"; kase="${cc##*:}"
    legacy_envelope "$ADAPTERS" "$tool" "$cmd" "$kase" --host claude
    got="$(cat "$TMP_BASE/legacy.out")"
    want="$(cat "$LEGACY_FIX/$tool-$cmd-$kase.json" 2>/dev/null || echo MISSING-FIXTURE)"
    [ "$got" = "$want" ]; check "$tool $cmd ($kase): envelope identical to the pre-change fixture" "$?"
    if [ "$kase" = ok ]; then [ "$RC" -eq 0 ]; else [ "$RC" -eq 1 ]; fi
    check "$tool $cmd ($kase): exit code unchanged" "$?"
    [ "$(printf '%s\n' "$got" | sed -n '/^{/,$p' | jq -r 'keys_unsorted | join(" ")' 2>/dev/null)" = "$ENVELOPE_KEYS" ]
    check "$tool $cmd ($kase): keys and key order unchanged" "$?"
    fake_ran "$tool"; check "$tool $cmd ($kase): the CLI was invoked" "$?"
    grep -qx 'METASWARM_ADAPTER_RUN=1' "$FAKE/log/$tool.env" 2>/dev/null
    check "$tool $cmd ($kase): the child CLI sees METASWARM_ADAPTER_RUN=1" "$?"
  done
done

echo "Test: same-family refusal in the old adapters"
REPO="$(t5_repo)"
printf 'do it\n' > "$TMP_BASE/prompt.md"
same_family_row() { # <tool> <command> <host>
  local tool="$1" cmd="$2" host="$3"
  fake_reset
  rm -rf "$SESSIONS"
  if [ "$cmd" = implement ]; then
    run_ad "$ADAPTERS" "$REPO" "$tool" implement --worktree "$REPO" --prompt-file "$TMP_BASE/prompt.md" --host "$host" --attempt 2
  else
    run_ad "$ADAPTERS" "$REPO" "$tool" review --worktree "$REPO" --rubric-file "$TMP_BASE/prompt.md" --spec-file "$TMP_BASE/prompt.md" --host "$host" --attempt 2
  fi
  [ "$RC" -eq 1 ]; check "$tool $cmd --host $host exits 1" "$?"
  [ "$(printf '%s' "$OUT" | jq -r .error_type 2>/dev/null)" = same_family ]; check "$tool $cmd --host $host: error_type same_family" "$?"
  [ "$(printf '%s' "$OUT" | jq -r '[.exit_code, .attempt, .tool, .command] | join(" ")' 2>/dev/null)" = "1 2 $tool $cmd" ]
  check "$tool $cmd --host $host: envelope carries exit_code 1, attempt, tool and command" "$?"
  printf '%s' "$OUT" | jq -r .message 2>/dev/null | grep -q "^same family as host $host; usable adapters: "
  check "$tool $cmd --host $host: message names the host and the usable adapters" "$?"
  [ "$(printf '%s' "$OUT" | jq -r 'keys_unsorted | join(" ")' 2>/dev/null)" = "$ENVELOPE_KEYS message" ]
  check "$tool $cmd --host $host: today's keys in order, then message" "$?"
  if fake_ran "$tool"; then fail "$tool $cmd --host $host: the CLI was invoked"; else pass "$tool $cmd --host $host: the CLI is never invoked"; fi
  [ "$(tail -1 "$SESSIONS/external-tools.jsonl" 2>/dev/null | jq -r .error_type 2>/dev/null)" = same_family ]
  check "$tool $cmd --host $host: the refusal is logged" "$?"
}
same_family_row codex review codex
same_family_row codex implement codex
same_family_row gemini implement antigravity
same_family_row gemini review gemini

echo "Test: the same_family message lists the adapters usable for that command (from reviewers)"
mkdir -p "$REPO/.metaswarm"
printf 'adapters:\n  codex:\n    enabled: true\n  claude:\n    enabled: true\nescalation_order: ["codex", "claude"]\n' > "$REPO/.metaswarm/external-tools.yaml"
want_list="$(cd "$REPO" && bash "$HOSTBIN" --host codex reviewers --config "$REPO/.metaswarm/external-tools.yaml" | jq -r '.review | join(", ")')"
fake_reset
run_ad "$ADAPTERS" "$REPO" codex review --worktree "$REPO" --rubric-file "$TMP_BASE/prompt.md" --spec-file "$TMP_BASE/prompt.md" --host codex
[ -n "$want_list" ] && [ "$(printf '%s' "$OUT" | jq -r .message)" = "same family as host codex; usable adapters: $want_list" ]
check "message is exactly 'same family as host codex; usable adapters: $want_list'" "$?"
rm -rf "$REPO/.metaswarm"

echo "Test: nested-run refusal (METASWARM_ADAPTER_RUN=1), checked before same-family"
nested_row() { # <tool> <command> <host>
  local tool="$1" cmd="$2" host="$3"
  fake_reset
  rm -rf "$SESSIONS"
  if [ "$cmd" = implement ]; then
    METASWARM_ADAPTER_RUN=1 run_ad "$ADAPTERS" "$REPO" "$tool" implement --worktree "$REPO" --prompt-file "$TMP_BASE/prompt.md" --host "$host"
  else
    METASWARM_ADAPTER_RUN=1 run_ad "$ADAPTERS" "$REPO" "$tool" review --worktree "$REPO" --rubric-file "$TMP_BASE/prompt.md" --spec-file "$TMP_BASE/prompt.md" --host "$host"
  fi
  [ "$RC" -eq 1 ] && [ "$(printf '%s' "$OUT" | jq -r .error_type 2>/dev/null)" = nested_run ]
  check "$tool $cmd --host $host under METASWARM_ADAPTER_RUN=1: exit 1, nested_run" "$?"
  [ -n "$(printf '%s' "$OUT" | jq -r '.message // empty' 2>/dev/null)" ]; check "$tool $cmd nested_run carries a message" "$?"
  if fake_ran "$tool"; then fail "$tool $cmd nested: the CLI was invoked"; else pass "$tool $cmd nested: the CLI is never invoked"; fi
  [ "$(tail -1 "$SESSIONS/external-tools.jsonl" 2>/dev/null | jq -r .error_type 2>/dev/null)" = nested_run ]
  check "$tool $cmd nested: the refusal is logged" "$?"
}
nested_row codex review claude
nested_row codex implement claude
nested_row gemini implement claude
nested_row gemini review claude
nested_row codex review codex
fake_reset
METASWARM_ADAPTER_RUN=true run_ad "$ADAPTERS" "$REPO" codex review --worktree "$REPO" --rubric-file "$TMP_BASE/prompt.md" --spec-file "$TMP_BASE/prompt.md" --host claude
[ "$RC" -eq 1 ] && [ "$(printf '%s' "$OUT" | jq -r .error_type 2>/dev/null)" = nested_run ] && ! fake_ran codex
check "any non-empty METASWARM_ADAPTER_RUN counts as nested (as metaswarm-host.sh reviewers does)" "$?"

echo "Test: a failed family lookup in the old adapters proceeds as today, with a warning"
JQBIN="$TMP_BASE/jqbin"; mkdir -p "$JQBIN"; ln -s "$(command -v jq)" "$JQBIN/jq"; ln -s "$(command -v git)" "$JQBIN/git"
COPY="$TMP_BASE/copy/external-tools"; mkdir -p "$(dirname "$COPY")"; cp -R "$REPO_ROOT/skills/external-tools" "$COPY"
hidden_run() { # <tool>: review with the resolver hidden, under a Codex host signal
  fake_reset
  RC=0
  (cd "$REPO" && CODEX_THREAD_ID=x PATH="$FAKE:$JQBIN:/usr/bin:/bin" bash "$COPY/adapters/$1.sh" review --worktree "$REPO" \
    --rubric-file "$TMP_BASE/prompt.md" --spec-file "$TMP_BASE/prompt.md" >"$TMP_BASE/ad.out" 2>"$TMP_BASE/ad.err" </dev/null) || RC=$?
  OUT="$(cat "$TMP_BASE/ad.out")"; ERR="$(cat "$TMP_BASE/ad.err")"
}
hidden_run codex
[ "$RC" -eq 0 ] && fake_ran codex; check "codex review with the resolver hidden under CODEX_THREAD_ID runs as today" "$?"
[ "$(printf '%s' "$OUT" | jq -r 'keys_unsorted | join(" ")' 2>/dev/null)" = "$ENVELOPE_KEYS" ] && [ "$(printf '%s' "$OUT" | jq -r .error_type)" = null ]
check "resolver hidden: the envelope has today's keys and no error" "$?"
printf '%s' "$ERR" | grep -q '^Warning: .*metaswarm-host.sh'; check "resolver hidden: a warning on stderr names metaswarm-host.sh" "$?"
run_ad "$COPY/adapters" "$REPO" codex health
[ "$RC" -eq 0 ] && [ "$(printf '%s' "$OUT" | jq -r 'keys | join(" ")' 2>/dev/null)" = "auth_valid model status tool version" ]
check "resolver hidden: health keeps today's keys" "$?"

# A resolver that is found but answers outside the documented set also means "could not check".
BADRES="$TMP_BASE/badres"; mkdir -p "$BADRES"
bad_resolver_row() { # <label> <script body>
  printf '#!/usr/bin/env bash\n%s\n' "$2" > "$BADRES/metaswarm-host.sh"; chmod +x "$BADRES/metaswarm-host.sh"
  fake_reset
  RC=0
  (cd "$REPO" && PATH="$BADRES:$FAKE:$PATH" bash "$ADAPTERS/codex.sh" review --worktree "$REPO" --host codex \
    --rubric-file "$TMP_BASE/prompt.md" --spec-file "$TMP_BASE/prompt.md" >"$TMP_BASE/ad.out" 2>"$TMP_BASE/ad.err" </dev/null) || RC=$?
  [ "$RC" -eq 0 ] && fake_ran codex && grep -q '^Warning: ' "$TMP_BASE/ad.err"
  check "resolver $1: codex review proceeds with a warning" "$?"
}
bad_resolver_row "exits 3" 'exit 3'
bad_resolver_row "prints text that is not JSON" 'echo openai; exit 0'
bad_resolver_row "prints JSON without a family" 'echo "{\"tool\":\"codex\"}"; exit 0'
bad_resolver_row "prints a family for another tool" 'case "$*" in *family*) echo "{\"tool\":\"claude\",\"family\":\"openai\"}";; *) echo "{\"host\":\"codex\",\"family\":\"openai\",\"source\":\"flag\",\"warnings\":[]}";; esac'
# A resolver on PATH is the first in the lookup order: one that answers properly is obeyed.
printf '#!/usr/bin/env bash\ncase "$*" in *family*) echo "{\\"tool\\":\\"codex\\",\\"family\\":\\"openai\\"}";; *reviewers*) echo "{\\"host\\":\\"codex\\",\\"review\\":[\\"host\\"],\\"implement\\":[],\\"excluded\\":[],\\"warnings\\":[]}";; *) echo "{\\"host\\":\\"codex\\",\\"family\\":\\"openai\\",\\"source\\":\\"flag\\",\\"warnings\\":[]}";; esac\n' > "$BADRES/metaswarm-host.sh"
fake_reset
RC=0
(cd "$REPO" && PATH="$BADRES:$FAKE:$PATH" bash "$ADAPTERS/codex.sh" review --worktree "$REPO" \
  --rubric-file "$TMP_BASE/prompt.md" --spec-file "$TMP_BASE/prompt.md" >"$TMP_BASE/ad.out" 2>"$TMP_BASE/ad.err" </dev/null) || RC=$?
[ "$RC" -eq 1 ] && [ "$(jq -r .error_type "$TMP_BASE/ad.out" 2>/dev/null)" = same_family ]
check "find_ms_bin: a resolver on PATH comes first in the lookup order" "$?"

echo "Test: run-log writes are best-effort (T18)"
printf 'raw\n' > "$TMP_BASE/t18.src"; export RAW_SRC="$TMP_BASE/t18.src"
cm 'LOG_DIR="$TMP_BASE/blocked"; : > "$LOG_DIR"; log_session "{\"tool\":\"x\"}"; echo "rc=$?" >&2; save_raw_log "$RAW_SRC" blk jsonl'
[ "$RC" -eq 0 ] && [ "$OUT" = "$RAW_SRC" ] && ! printf '%s' "$ERR" | grep -q 'Operation\|denied\|Not a directory'
check "log_session and save_raw_log return 0 and stay quiet on an unwritable target" "$?"
mkdir -p "$TMP_BASE/rohome"; : > "$TMP_BASE/rohome/.claude"
cm 'HOME="$TMP_BASE/rohome"; LOG_DIR="$HOME/.claude/sessions"; probe_log_dir; warnings_json'
printf '%s' "$OUT" | jq -e 'length == 1 and (.[0] | test("could not write the run log"))' >/dev/null
check "probe_log_dir with an unwritable log dir adds one warning" "$?"
cm 'LOG_DIR="$TMP_BASE/blocked"; save_raw_log "$RAW_SRC" blk2 jsonl'
[ "$OUT" = "$RAW_SRC" ]; check "save_raw_log on an unwritable dir prints the source path (T18)" "$?"
fake_reset
RC=0
(cd "$REPO" && HOME="$TMP_BASE/rohome" PATH="$FAKE:$PATH" bash "$ADAPTERS/codex.sh" review --worktree "$REPO" --host claude \
  --rubric-file "$TMP_BASE/prompt.md" --spec-file "$TMP_BASE/prompt.md" >"$TMP_BASE/ad.out" 2>"$TMP_BASE/ad.err" </dev/null) || RC=$?
[ "$RC" -eq 0 ] && fake_ran codex && jq -e . "$TMP_BASE/ad.out" >/dev/null 2>&1 && grep -q 'could not write the run log' "$TMP_BASE/ad.err"
check "codex.sh review with an unwritable log dir: still returns its envelope, exit 0, with a warning" "$?"
jq -e '(.raw_log | length) > 0' "$TMP_BASE/ad.out" >/dev/null
check "codex.sh review with an unwritable log dir: raw_log still carries the output (T18)" "$?"
fake_reset
RC=0
(cd "$REPO" && HOME="$TMP_BASE/rohome" PATH="$FAKE:$PATH" bash "$ADAPTERS/codex.sh" implement --worktree "$REPO" --host claude \
  --prompt-file "$TMP_BASE/prompt.md" >"$TMP_BASE/ai.out" 2>"$TMP_BASE/ai.err" </dev/null) || RC=$?
fake_ran codex && jq -e . "$TMP_BASE/ai.out" >/dev/null 2>&1 && grep -q 'could not write the run log' "$TMP_BASE/ai.err"
check "codex.sh implement with an unwritable log dir: still returns its envelope, with a warning (T18)" "$?"
jq -e '(.raw_log | length) > 0' "$TMP_BASE/ai.out" >/dev/null
check "codex.sh implement with an unwritable log dir: raw_log still carries the output (T18)" "$?"

echo "Test: find_ms_bin, ms_host, host_family, parse_args --host"
cm 'find_ms_bin metaswarm-host.sh'
[ "$RC" -eq 0 ] && [ "$OUT" = "$(cd -P "$REPO_ROOT/bin" && pwd -P)/metaswarm-host.sh" ]; check "find_ms_bin finds bin/ beside the adapters (physical path)" "$?"
cm 'find_ms_bin no-such-script.sh'
[ -z "$OUT" ]; check "find_ms_bin prints nothing for a script that does not exist" "$?"
PR="$TMP_BASE/pluginroot"; mkdir -p "$PR/bin"; printf '#!/usr/bin/env bash\n' > "$PR/bin/only-here.sh"
export PR
cm 'CLAUDE_PLUGIN_ROOT="$PR" find_ms_bin only-here.sh'
[ "$OUT" = "$PR/bin/only-here.sh" ]; check "find_ms_bin falls back to \$CLAUDE_PLUGIN_ROOT/bin" "$?"
cm 'PLUGIN_ROOT="$PR" find_ms_bin only-here.sh'
[ "$OUT" = "$PR/bin/only-here.sh" ]; check "find_ms_bin falls back to \$PLUGIN_ROOT/bin" "$?"
# Inside Antigravity (ANTIGRAVITY_AGENT set) the adapter's own install comes before PATH, which agy inherits
# from other hosts (an older Claude Code bin/ would otherwise win). Outside agy, PATH still comes first.
PB="$TMP_BASE/pathbin"; mkdir -p "$PB"; printf '#!/usr/bin/env bash\n' > "$PB/metaswarm-agents.sh"; chmod +x "$PB/metaswarm-agents.sh"
OWN="$(cd -P "$REPO_ROOT/bin" && pwd -P)/metaswarm-agents.sh"
RC=0; OUT="$(env -i HOME="$TMP_BASE" PATH="$PB:/usr/bin:/bin" ANTIGRAVITY_AGENT=1 bash -c 'source "$1"; find_ms_bin metaswarm-agents.sh' _ "$COMMON" 2>/dev/null)" || RC=$?
[ "$RC" -eq 0 ] && [ "$OUT" = "$OWN" ]; check "find_ms_bin under ANTIGRAVITY_AGENT: the adapter's own bin/ beats a PATH copy" "$?"
RC=0; OUT="$(env -i HOME="$TMP_BASE" PATH="$PB:/usr/bin:/bin" bash -c 'source "$1"; find_ms_bin metaswarm-agents.sh' _ "$COMMON" 2>/dev/null)" || RC=$?
[ "$RC" -eq 0 ] && [ "$OUT" = "$PB/metaswarm-agents.sh" ]; check "find_ms_bin outside agy: a PATH copy still comes first" "$?"
cm 'parse_args --worktree /w --host gemini --attempt 3; printf "%s %s %s" "$XT_HOST" "$XT_WORKTREE" "$XT_ATTEMPT"'
[ "$OUT" = "gemini /w 3" ]; check "parse_args --host sets XT_HOST" "$?"
cm 'parse_args --worktree /w; printf "[%s]" "$XT_HOST"'
[ "$OUT" = "[]" ]; check "parse_args without --host leaves XT_HOST empty" "$?"
cm 'parse_args --host gemini; ms_host | jq -r .host; parse_args; ms_host family codex | jq -r .family'
[ "$OUT" = "gemini
openai" ]; check "ms_host passes --host \$XT_HOST and hands the resolver's stdout through" "$?"
cm 'parse_args --host bogus; rc=0; ms_host family codex >/dev/null 2>&1 || rc=$?; echo "$rc"'
[ "$OUT" = 2 ]; check "ms_host returns the resolver's exit code" "$?"
COPYC="$COPY/adapters/_common.sh"; export COPYC
RC=0; OUT="$(cd "$TMP_BASE" && PATH="$JQBIN:/usr/bin:/bin" bash -c 'source "$COPYC"; rc=0; ms_host family codex || rc=$?; echo "rc=$rc"' 2>/dev/null)" || RC=$?
[ "$OUT" = "rc=98" ]; check "ms_host returns 98 when the resolver is not found" "$?"
cm 'parse_args --host codex; host_family; printf " %s %s %s" "$XT_HOST_NAME" "$XT_HOST_FAMILY" "$(warnings_json)"'
[ "$OUT" = "openai codex openai []" ]; check "host_family prints the family and records the host (no warning for a known host)" "$?"
cm 'parse_args; host_family >/dev/null; printf "%s|%s|%s" "$XT_HOST_NAME" "$XT_HOST_FAMILY" "$(warnings_json | jq -r ".[0]")"'
[ "$OUT" = "unknown|anthropic|metaswarm could not detect its host; set METASWARM_HOST or pass --host (claude|codex|antigravity|gemini|pi)" ]
check "host_family on an undetected host: anthropic plus the resolver's warning in XT_WARNINGS" "$?"
RC=0; OUT="$(cd "$TMP_BASE" && PATH="$JQBIN:/usr/bin:/bin" bash -c 'source "$COPYC"; parse_args --host codex; host_family; printf "|%s|" "$XT_HOST_NAME"; warnings_json | jq -r "length"' 2>/dev/null)" || RC=$?
[ "$OUT" = "anthropic|unknown|1" ]; check "host_family with the resolver missing: anthropic, host unknown, one warning" "$?"

echo "Test: envelope_extend adds only the given keys"
BASE_ENV="$(cd "$TMP_BASE" && bash -c 'source "$1"; emit_json codex review m 1 0 br sha "[]" "" 5 "" ""' _ "$COMMON")"
export BASE_ENV
cm 'envelope_extend "$BASE_ENV"'
[ "$RC" -eq 0 ] && [ "$OUT" = "$BASE_ENV" ]; check "no options: the envelope is unchanged byte for byte" "$?"
cm 'envelope_extend "$BASE_ENV" --message "hello \"quoted\" \$(x)"'
[ "$(printf '%s' "$OUT" | jq -r 'keys_unsorted | join(" ")')" = "$ENVELOPE_KEYS message" ] && [ "$(printf '%s' "$OUT" | jq -r .message)" = 'hello "quoted" $(x)' ]
check "--message adds message last, as data" "$?"
[ "$(printf '%s' "$OUT" | jq -c 'del(.message)')" = "$(printf '%s' "$BASE_ENV" | jq -c .)" ]; check "--message leaves every existing key and value alone" "$?"
cm 'envelope_extend "$BASE_ENV" --warnings "[\"w1\",\"w2\"]" --verdict "{\"verdict\":\"PASS\"}"'
[ "$(printf '%s' "$OUT" | jq -r 'keys_unsorted | join(" ")')" = "$ENVELOPE_KEYS warnings verdict" ] && [ "$(printf '%s' "$OUT" | jq -c '[.warnings, .verdict]')" = '[["w1","w2"],{"verdict":"PASS"}]' ]
check "--warnings and --verdict add exactly those keys" "$?"
cm 'envelope_extend "$BASE_ENV" --warnings "[]" --message "" --verdict ""'
[ "$OUT" = "$BASE_ENV" ]; check "empty values add nothing" "$?"
cm 'envelope_extend "$BASE_ENV" --warnings "not json"'
[ "$RC" -ne 0 ] && [ -z "$OUT" ]; check "--warnings that is not JSON fails and prints nothing" "$?"
cm 'envelope_extend "$BASE_ENV" --warnings "{\"a\":1}"'
[ "$RC" -ne 0 ] && [ -z "$OUT" ]; check "--warnings that is not an array fails" "$?"
cm 'envelope_extend "$BASE_ENV" --verdict "[1]"'
[ "$RC" -ne 0 ] && [ -z "$OUT" ]; check "--verdict that is not an object fails" "$?"
cm 'envelope_extend "not json" --message x'
[ "$RC" -ne 0 ] && [ -z "$OUT" ]; check "an envelope that is not JSON fails" "$?"
cm 'envelope_extend "$BASE_ENV" --bogus x'
[ "$RC" -ne 0 ]; check "an unknown option fails" "$?"

echo "Test: emit_error takes an explicit error_type; emit_refusal"
: > "$TMP_BASE/empty.err"; printf '401 unauthorized\n' > "$TMP_BASE/auth.err"
export EMPTY_ERR="$TMP_BASE/empty.err" AUTH_ERR="$TMP_BASE/auth.err"
cm 'emit_error antigravity implement m 1 2 "$AUTH_ERR" 7 "" usage_error | jq -r "[.error_type, .exit_code, .duration_seconds] | join(\" \")"'
[ "$OUT" = "usage_error 2 7" ]; check "emit_error 9th argument wins over classify_error" "$?"
cm 'emit_error codex implement m 1 1 "$AUTH_ERR" 7 "" | jq -r .error_type; emit_error codex implement m 1 124 "$EMPTY_ERR" 7 | jq -r .error_type; emit_error codex implement m 1 127 "$EMPTY_ERR" 7 "" "" | jq -r .error_type'
[ "$OUT" = "auth_expired
timeout
tool_not_installed" ]; check "emit_error without a 9th argument classifies as today" "$?"
rm -rf "$SESSIONS"
cm 'add_warning "w one"; rc=0; emit_refusal claude review opus 3 consent_required "run: /x/y consent claude" || rc=$?; echo "rc=$rc" >&2'
[ "$(printf '%s' "$OUT" | jq -r '[.tool, .command, .model, .attempt, .exit_code, .error_type, .message, .warnings[0]] | join("|")')" = "claude|review|opus|3|1|consent_required|run: /x/y consent claude|w one" ]
check "emit_refusal prints the envelope with message and warnings" "$?"
[ "$(jq -r '[.error_type, .message] | join("|")' "$SESSIONS/external-tools.jsonl" 2>/dev/null)" = "consent_required|run: /x/y consent claude" ]
check "emit_refusal logs the refusal" "$?"

echo "Test: session logs are private (existing log dir with mode 755 from an older metaswarm)"
rm -rf "$SESSIONS"; mkdir -p "$SESSIONS"; chmod 755 "$SESSIONS" "$HOME/.claude"
printf '{"old":true}\n' > "$SESSIONS/external-tools.jsonl"; chmod 644 "$SESSIONS/external-tools.jsonl"
printf 'raw output\n' > "$TMP_BASE/raw.src"; export RAW_SRC="$TMP_BASE/raw.src"
cm 'log_session "{\"tool\":\"x\",\"raw_log\":\"small\"}"'
[ "$RC" -eq 0 ] && [ "$(file_mode "$SESSIONS")" = 700 ]; check "one log_session call tightens an existing 755 log dir to 700" "$?"
[ "$(file_mode "$SESSIONS/external-tools.jsonl")" = 600 ]; check "the summary log is 600 (an existing 644 file is tightened)" "$?"
[ "$(wc -l < "$SESSIONS/external-tools.jsonl" | tr -d ' ')" = 2 ] && [ "$(tail -1 "$SESSIONS/external-tools.jsonl" | jq -r '[.tool, (.timestamp | length > 0), has("raw_log_truncated")] | join(" ")')" = "x true false" ]
check "log_session appends one line with a timestamp; a small raw_log is not marked truncated" "$?"
chmod 755 "$SESSIONS"
cm 'save_raw_log "$RAW_SRC" sess-1 jsonl'
[ "$OUT" = "$SESSIONS/sess-1.jsonl" ] && cmp -s "$RAW_SRC" "$SESSIONS/sess-1.jsonl"; check "save_raw_log copies the file and prints its path" "$?"
[ "$(file_mode "$SESSIONS/sess-1.jsonl")" = 600 ] && [ "$(file_mode "$SESSIONS")" = 700 ]; check "the raw file is 600 and the dir is 700 again" "$?"
cm 'save_raw_log /nonexistent/file sess-2 json'
[ "$RC" -eq 0 ] && [ "$OUT" = "$SESSIONS/sess-2.json" ] && [ ! -e "$SESSIONS/sess-2.json" ]; check "save_raw_log with no source prints the path and writes nothing (as today)" "$?"
rm -rf "$SESSIONS"
cm 'umask 022; log_session "{\"tool\":\"y\"}"; save_raw_log "$RAW_SRC" sess-3 json >/dev/null; umask'
[ "$(file_mode "$SESSIONS")" = 700 ] && [ "$(file_mode "$SESSIONS/external-tools.jsonl")" = 600 ] && [ "$(file_mode "$SESSIONS/sess-3.json")" = 600 ]
check "a fresh log dir is 700 and its files 600 under a 022 umask" "$?"
[ "$(printf '%s' "$OUT" | tail -1)" = "0022" ]; check "the caller's umask is left as it was" "$?"
# Through an adapter: both files a real run writes.
rm -rf "$SESSIONS"; mkdir -p "$SESSIONS"; chmod 755 "$SESSIONS"
fake_reset
run_ad "$ADAPTERS" "$REPO" codex review --worktree "$REPO" --rubric-file "$TMP_BASE/prompt.md" --spec-file "$TMP_BASE/prompt.md" --host claude
rawf="$(ls "$SESSIONS"/codex-review-*.jsonl 2>/dev/null | head -1)"
[ "$RC" -eq 0 ] && [ "$(file_mode "$SESSIONS")" = 700 ] && [ -n "$rawf" ] && [ "$(file_mode "$rawf")" = 600 ] && [ "$(file_mode "$SESSIONS/external-tools.jsonl")" = 600 ]
check "codex review: log dir 700, raw file 600, summary 600" "$?"
rm -rf "$SESSIONS"; mkdir -p "$SESSIONS"; chmod 755 "$SESSIONS"
fake_reset
run_ad "$ADAPTERS" "$REPO" gemini implement --worktree "$REPO" --prompt-file "$TMP_BASE/prompt.md" --host claude
rawf="$(ls "$SESSIONS"/gemini-implement-*.json 2>/dev/null | head -1)"
[ "$RC" -eq 0 ] && [ "$(file_mode "$SESSIONS")" = 700 ] && [ -n "$rawf" ] && [ "$(file_mode "$rawf")" = 600 ] && [ "$(file_mode "$SESSIONS/external-tools.jsonl")" = 600 ]
check "gemini implement: log dir 700, raw file 600, summary 600" "$?"

echo "Test: raw_log is capped at 64 KiB in the JSONL entry"
rm -rf "$SESSIONS"
head -c 100000 /dev/zero | tr '\0' 'x' > "$TMP_BASE/big.raw"; export BIG_RAW="$TMP_BASE/big.raw"
cm 'j="$(emit_json codex review m 1 0 br sha "[]" "" 5 "" "$BIG_RAW")"; log_session "$j"; printf "%s" "$j" | jq -r ".raw_log | utf8bytelength"; save_raw_log "$BIG_RAW" big jsonl >/dev/null'
[ "$OUT" = 100000 ]; check "the printed envelope keeps the full raw_log" "$?"
[ "$(jq -r '[(.raw_log | utf8bytelength), .raw_log_truncated] | join(" ")' "$SESSIONS/external-tools.jsonl")" = "65536 true" ]
check "a 100 KB raw_log is cut to 65,536 bytes with raw_log_truncated:true" "$?"
[ "$(wc -c < "$SESSIONS/big.jsonl" | tr -d ' ')" = 100000 ]; check "the per-run raw file keeps the full output" "$?"
rm -rf "$SESSIONS"
cm 'big="$(head -c 90000 /dev/zero | tr "\0" "x")"; j="$(jq -n --arg r "é$big" "{raw_log: (\$r + \"€€€\" * 9000)}")"; log_session "$j"'
n="$(jq -r '.raw_log | utf8bytelength' "$SESSIONS/external-tools.jsonl")"
[ "$n" -le 65536 ] && [ "$n" -ge 65530 ] && [ "$(jq -r .raw_log_truncated "$SESSIONS/external-tools.jsonl")" = true ]
check "the cap counts bytes, not characters (multi-byte text stays at or under 65,536 bytes)" "$?"
rm -rf "$SESSIONS"
cm 'j="$(jq -n --arg r "$(head -c 65536 /dev/zero | tr "\0" "y")" "{raw_log: \$r}")"; log_session "$j"'
[ "$(jq -r '[(.raw_log | utf8bytelength), has("raw_log_truncated")] | join(" ")' "$SESSIONS/external-tools.jsonl")" = "65536 false" ]
check "a raw_log of exactly 65,536 bytes is kept whole" "$?"

echo "Test: health under the host's own family"
health_keys() { printf '%s' "$OUT" | jq -r 'keys | join(" ")' 2>/dev/null; }
fake_reset
run_ad "$ADAPTERS" "$REPO" codex health --host codex
[ "$RC" -eq 0 ] && [ "$(printf '%s' "$OUT" | jq -r '[.status, .reason] | join("|")')" = "unavailable|same family as host" ]
check "codex health --host codex: unavailable, reason 'same family as host'" "$?"
[ "$(health_keys)" = "auth_valid model reason status tool version" ]; check "codex health --host codex: today's keys plus reason" "$?"
run_ad "$ADAPTERS" "$REPO" codex health --host claude
[ "$RC" -eq 0 ] && [ "$(health_keys)" = "auth_valid model status tool version" ] && [ "$(printf '%s' "$OUT" | jq -r .status)" = ready ]
check "codex health --host claude keeps exactly auth_valid model status tool version" "$?"
for h in antigravity gemini; do
  GEMINI_API_KEY=placeholder-not-a-key run_ad "$ADAPTERS" "$REPO" gemini health --host "$h"
  [ "$RC" -eq 0 ] && [ "$(printf '%s' "$OUT" | jq -r '[.status, .reason] | join("|")')" = "unavailable|same family as host" ] && [ "$(health_keys)" = "auth_valid model reason status tool version" ]
  check "gemini health --host $h: unavailable, reason 'same family as host'" "$?"
done
GEMINI_API_KEY=placeholder-not-a-key run_ad "$ADAPTERS" "$REPO" gemini health --host codex
[ "$RC" -eq 0 ] && [ "$(health_keys)" = "auth_valid model status tool version" ] && [ "$(printf '%s' "$OUT" | jq -r .status)" = ready ]
check "gemini health --host codex keeps exactly auth_valid model status tool version" "$?"
RC=0; OUT="$(cd "$REPO" && PATH="$JQBIN:/usr/bin:/bin" bash "$ADAPTERS/codex.sh" health --host codex 2>/dev/null </dev/null)" || RC=$?
[ "$RC" -eq 0 ] && [ "$(printf '%s' "$OUT" | jq -r '[.status, .version, .reason] | join("|")')" = "unavailable|not_installed|same family as host" ]
check "codex health --host codex with no codex installed: still valid JSON with the reason" "$?"
RC=0; OUT="$(cd "$REPO" && PATH="$JQBIN:/usr/bin:/bin" bash "$ADAPTERS/codex.sh" health --host claude 2>/dev/null </dev/null)" || RC=$?
[ "$RC" -eq 0 ] && [ "$(health_keys)" = "auth_valid model status tool version" ]; check "codex health --host claude with no codex installed keeps today's keys" "$?"
METASWARM_ADAPTER_RUN=1 run_ad "$ADAPTERS" "$REPO" codex health --host claude
[ "$RC" -eq 0 ] && [ "$(health_keys)" = "auth_valid model status tool version" ]; check "health is not refused as a nested run" "$?"

echo "Test: gemini.sh deprecation line"
DEPRECATION="gemini.sh is deprecated for consumer plans: set adapters.antigravity.enabled: true in .metaswarm/external-tools.yaml (coding also needs your own consent); see 'Upgrading to 0.99.3' in docs/README.antigravity.md"
GREPO="$(t5_repo)"
fake_reset
run_ad "$ADAPTERS" "$GREPO" gemini review --worktree "$GREPO" --rubric-file "$TMP_BASE/prompt.md" --spec-file "$TMP_BASE/prompt.md" --host claude
[ "$(printf '%s\n' "$ERR" | grep -c -Fx "$DEPRECATION")" = 1 ]; check "gemini review prints the exact deprecation line once on stderr" "$?"
printf '%s' "$OUT" | grep -q "deprecated" && fail "gemini review: deprecation text on stdout" || pass "gemini review: stdout carries only the envelope"
run_ad "$ADAPTERS" "$GREPO" gemini implement --worktree "$GREPO" --prompt-file "$TMP_BASE/prompt.md" --host claude
[ "$(printf '%s\n' "$ERR" | grep -c -Fx "$DEPRECATION")" = 1 ]; check "gemini implement prints the exact deprecation line once on stderr" "$?"
run_ad "$ADAPTERS" "$GREPO" gemini review --worktree "$GREPO" --rubric-file "$TMP_BASE/prompt.md" --spec-file "$TMP_BASE/prompt.md" --host gemini
[ "$(printf '%s\n' "$ERR" | grep -c -Fx "$DEPRECATION")" = 1 ]; check "gemini review prints it when it refuses as same family too" "$?"
run_ad "$ADAPTERS" "$GREPO" gemini health --host claude
printf '%s\n' "$ERR" | grep -q -F "deprecated" && fail "gemini health prints the deprecation line with no config" || pass "gemini health: no deprecation line with no config"
mkdir -p "$GREPO/.metaswarm"
printf 'adapters:\n  gemini:\n    enabled: true\n' > "$GREPO/.metaswarm/external-tools.yaml"
run_ad "$ADAPTERS" "$GREPO" gemini health --host claude
[ "$RC" -eq 0 ] && [ "$(printf '%s\n' "$ERR" | grep -c -Fx "$DEPRECATION")" = 1 ]; check "gemini health prints it when adapters.gemini.enabled is true" "$?"
[ "$(health_keys)" = "auth_valid model status tool version" ]; check "gemini health keeps today's keys when enabled" "$?"
# The config is read from the MAIN checkout, also when health runs in a linked worktree.
git -C "$GREPO" worktree add -q -b t5-linked "$TMP_BASE/glinked" HEAD
run_ad "$ADAPTERS" "$TMP_BASE/glinked" gemini health --host claude
[ "$(printf '%s\n' "$ERR" | grep -c -Fx "$DEPRECATION")" = 1 ]; check "gemini health in a linked worktree reads the main checkout's config" "$?"
printf 'adapters:\n  gemini:\n    enabled: false\n' > "$GREPO/.metaswarm/external-tools.yaml"
run_ad "$ADAPTERS" "$GREPO" gemini health --host claude
printf '%s\n' "$ERR" | grep -q -F "deprecated" && fail "gemini health prints the line when disabled" || pass "gemini health: no line when adapters.gemini.enabled is false"
printf 'adapters:\n  gemini:\n    enabled: &a true\n' > "$GREPO/.metaswarm/external-tools.yaml"
run_ad "$ADAPTERS" "$GREPO" gemini health --host claude
[ "$RC" -eq 0 ] && ! printf '%s\n' "$ERR" | grep -q -F "deprecated"; check "gemini health: an unreadable config is not 'enabled' (exit code checked before the value)" "$?"
run_ad "$ADAPTERS" "$GREPO" codex health --host claude
printf '%s\n' "$ERR" | grep -q -F "deprecated" && fail "codex prints a deprecation line" || pass "codex never prints the deprecation line"

echo "Test: safe_invoke --stdin"
MINBIN="$TMP_BASE/minbin"; mkdir -p "$MINBIN"
for t in bash sleep cat env kill; do ln -s "$(command -v "$t")" "$MINBIN/$t"; done
printf '#!/usr/bin/env bash\ncat > "$FAKE_STDIN_LOG"\nprintf "fake-out\\n"\nprintf "fake-err\\n" >&2\nexit "${FAKE_RC:-0}"\n' > "$MINBIN/fakecli"; chmod +x "$MINBIN/fakecli"
{ printf '[metaswarm adapter run: do not orchestrate]\nline two \\ "q" $(x)\n'; head -c 200000 /dev/urandom | base64; printf 'no trailing newline'; } > "$TMP_BASE/prompt.txt"
export PROMPT_TXT="$TMP_BASE/prompt.txt" FAKE_STDIN_LOG="$TMP_BASE/fake.stdin" SI_OUT="$TMP_BASE/si.out" SI_ERR="$TMP_BASE/si.err"
# si <path-dirs> <snippet>: run a snippet with _common.sh sourced and PATH set to exactly <path-dirs>.
si() {
  RC=0
  rm -f "$FAKE_STDIN_LOG" "$SI_OUT" "$SI_ERR"
  (cd "$TMP_BASE" && PATH="$1" "$MINBIN/bash" -c 'source "$1"; eval "$2"' _ "$COMMON" "$2" >"$TMP_BASE/cm.out" 2>"$TMP_BASE/cm.err" </dev/null) || RC=$?
  OUT="$(cat "$TMP_BASE/cm.out")"
}
si "$MINBIN" 'command -v timeout gtimeout || true; echo "none"'
[ "$OUT" = none ]; check "the fallback PATH has neither timeout nor gtimeout" "$?"
si "$MINBIN" 'safe_invoke 10 "$SI_OUT" "$SI_ERR" --stdin "$PROMPT_TXT" fakecli'
[ "$RC" -eq 0 ] && cmp -s "$PROMPT_TXT" "$FAKE_STDIN_LOG"; check "fallback branch (no timeout, no gtimeout): the command reads the file on stdin byte for byte" "$?"
[ "$(cat "$SI_OUT")" = fake-out ] && [ "$(cat "$SI_ERR")" = fake-err ]; check "fallback branch: stdout and stderr are still captured" "$?"
si "$MINBIN" 'FAKE_RC=7 safe_invoke 10 "$SI_OUT" "$SI_ERR" --stdin "$PROMPT_TXT" fakecli'
[ "$RC" -eq 7 ]; check "fallback branch with --stdin: the command's exit code is returned" "$?"
si "$MINBIN" 'safe_invoke 10 "$SI_OUT" "$SI_ERR" fakecli'
[ "$RC" -eq 0 ] && [ -f "$FAKE_STDIN_LOG" ] && [ ! -s "$FAKE_STDIN_LOG" ]; check "fallback branch without --stdin: unchanged (the command gets an empty stdin)" "$?"
start="$(date +%s)"
si "$MINBIN" 'safe_invoke 1 "$SI_OUT" "$SI_ERR" sleep 20'
[ "$RC" -eq 124 ] && [ $(($(date +%s) - start)) -lt 15 ]; check "fallback branch without --stdin still times out with 124" "$?"
start="$(date +%s)"
si "$MINBIN" 'safe_invoke 1 "$SI_OUT" "$SI_ERR" --stdin "$PROMPT_TXT" sleep 20'
[ "$RC" -eq 124 ] && [ $(($(date +%s) - start)) -lt 15 ]; check "fallback branch with --stdin still times out with 124" "$?"
si "$MINBIN" 'safe_invoke 10 "$SI_OUT" "$SI_ERR" --stdin /nonexistent/prompt fakecli'
[ "$RC" -ne 0 ] && [ ! -e "$FAKE_STDIN_LOG" ]; check "--stdin with a file that cannot be read fails and never runs the command" "$?"
si "$MINBIN" 'safe_invoke 10 "$SI_OUT" "$SI_ERR" --stdin'
[ "$RC" -ne 0 ]; check "--stdin with no file fails" "$?"
for tname in timeout gtimeout; do
  TB="$TMP_BASE/bin-$tname"; mkdir -p "$TB"
  printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$1" >> "%s"\nshift\nexec "$@"\n' "$TMP_BASE/$tname.calls" > "$TB/$tname"; chmod +x "$TB/$tname"
  rm -f "$TMP_BASE/$tname.calls"
  si "$TB:$MINBIN" 'safe_invoke 10 "$SI_OUT" "$SI_ERR" --stdin "$PROMPT_TXT" fakecli'
  [ "$RC" -eq 0 ] && cmp -s "$PROMPT_TXT" "$FAKE_STDIN_LOG" && [ "$(cat "$TMP_BASE/$tname.calls" 2>/dev/null)" = 10 ]
  check "$tname branch: the command reads the file on stdin byte for byte" "$?"
  [ "$(cat "$SI_OUT")" = fake-out ] && [ "$(cat "$SI_ERR")" = fake-err ]; check "$tname branch: stdout and stderr are still captured" "$?"
done

echo "Test: print_timeout_for, validate_model_id"
pt() { cm "print_timeout_for $1"; }
pt 300; [ "$OUT" = 285s ]; check "print_timeout_for 300 -> 285s" "$?"
pt 30; [ "$OUT" = 30s ]; check "print_timeout_for 30 -> 30s" "$?"
pt 45; [ "$OUT" = 30s ]; check "print_timeout_for 45 -> 30s" "$?"
pt 46; [ "$OUT" = 31s ]; check "print_timeout_for 46 -> 31s" "$?"
pt 1; [ "$OUT" = 30s ]; check "print_timeout_for 1 -> 30s (never below 30 s)" "$?"
for bad in "abc" "''" "-5" "30s" "'3 0'" "1e3"; do
  cm "print_timeout_for $bad"
  [ "$RC" -ne 0 ] && [ -z "$OUT" ]; check "print_timeout_for $bad fails and prints nothing" "$?"
done
vm() { export VM_ID="$1"; cm 'validate_model_id "$VM_ID"'; }
for good in "gemini-3.1-pro" "a" "claude-fable-5-2" "Model_1.x" "0abc"; do
  vm "$good"; [ "$RC" -eq 0 ]; check "validate_model_id accepts '$good'" "$?"
done
vm "-x"; [ "$RC" -ne 0 ]; check "validate_model_id rejects a leading dash (-x)" "$?"
vm "a b"; [ "$RC" -ne 0 ]; check "validate_model_id rejects whitespace ('a b')" "$?"
vm ""; [ "$RC" -ne 0 ]; check "validate_model_id rejects an empty id" "$?"
vm 'a;b'; [ "$RC" -ne 0 ]; check "validate_model_id rejects ';'" "$?"
vm 'a$(x)'; [ "$RC" -ne 0 ]; check "validate_model_id rejects '\$()'" "$?"
vm "good
-bad"; [ "$RC" -ne 0 ]; check "validate_model_id rejects an id with a newline" "$?"
vm ".a"; [ "$RC" -ne 0 ]; check "validate_model_id rejects a leading dot" "$?"
vm "a/b"; [ "$RC" -ne 0 ]; check "validate_model_id rejects a slash" "$?"

echo "Test: env_allowlist"
al() { # <snippet-prefix>: prints the allowlist names, sorted, space-joined
  cm "$1 env_allowlist"
}
cm 'env -i HOME=/h PATH=/p USER=u LANG=C TMPDIR=/t "$BASH" -c "source \"\$0\"; env_allowlist" "'"$COMMON"'"'
[ "$OUT" = "HOME=/h
PATH=/p
USER=u
LANG=C
TMPDIR=/t
METASWARM_ADAPTER_RUN=1" ]; check "env_allowlist prints exactly HOME PATH USER LANG TMPDIR METASWARM_ADAPTER_RUN=1" "$?"
al 'export HTTPS_PROXY=http://proxy.invalid:8080 ANTHROPIC_API_KEY=placeholder-not-a-key OPENAI_API_KEY=placeholder-not-a-key CLAUDECODE=1 FOO=bar;'
printf '%s\n' "$OUT" | grep -qx 'HTTPS_PROXY=http://proxy.invalid:8080'; check "env_allowlist includes HTTPS_PROXY when it is set" "$?"
printf '%s\n' "$OUT" | grep -q 'ANTHROPIC_API_KEY\|OPENAI_API_KEY\|placeholder\|CLAUDECODE\|FOO' && fail "env_allowlist leaks a variable outside the list" || pass "env_allowlist never includes ANTHROPIC_API_KEY (or anything else outside the list)"
al ''
printf '%s\n' "$OUT" | grep -q 'PROXY\|SSL_CERT_FILE\|NODE_EXTRA_CA_CERTS' && fail "env_allowlist prints an unset proxy/cert variable" || pass "env_allowlist omits proxy and cert variables that are not set"
al 'export HTTP_PROXY=hp NO_PROXY=np SSL_CERT_FILE=/c.pem NODE_EXTRA_CA_CERTS=/n.pem;'
[ "$(printf '%s\n' "$OUT" | grep -c -x 'HTTP_PROXY=hp\|NO_PROXY=np\|SSL_CERT_FILE=/c.pem\|NODE_EXTRA_CA_CERTS=/n.pem')" = 4 ]; check "env_allowlist includes HTTP_PROXY, NO_PROXY, SSL_CERT_FILE and NODE_EXTRA_CA_CERTS when set" "$?"
al 'export METASWARM_ADAPTER_RUN=0;'
[ "$(printf '%s\n' "$OUT" | grep -c '^METASWARM_ADAPTER_RUN=')" = 1 ] && printf '%s\n' "$OUT" | grep -qx 'METASWARM_ADAPTER_RUN=1'; check "env_allowlist always sets METASWARM_ADAPTER_RUN=1" "$?"
al 'export HTTPS_PROXY="http://p.invalid
ANTHROPIC_API_KEY=placeholder-not-a-key";'
[ "$RC" -ne 0 ] && ! printf '%s\n' "$OUT" | grep -q 'ANTHROPIC_API_KEY'; check "env_allowlist refuses a value with a newline (no injected variable)" "$?"
# Read into an array with a while-read loop (Bash 3.2 has no mapfile) and run through env -i.
cm 'export HTTPS_PROXY="http://proxy.invalid:8080/a b" ANTHROPIC_API_KEY=placeholder-not-a-key; e=(); while IFS= read -r l; do e+=("$l"); done < <(env_allowlist); env -i "${e[@]}" "$(command -v env)" | sort | cut -d= -f1 | tr "\n" " "'
[ "$OUT" = "HOME HTTPS_PROXY LANG METASWARM_ADAPTER_RUN PATH TMPDIR USER " ] || [ "$OUT" = "HOME HTTPS_PROXY METASWARM_ADAPTER_RUN PATH TMPDIR USER " ] || [ "$OUT" = "HOME HTTPS_PROXY LANG METASWARM_ADAPTER_RUN PATH USER " ] || [ "$OUT" = "HOME HTTPS_PROXY METASWARM_ADAPTER_RUN PATH USER " ]
check "env -i with the allowlist gives the child only allowlisted names (got: $OUT)" "$?"

echo "Test: ms_config_path resolves the MAIN checkout's config, also from a linked worktree"
MAIN="$(t5_repo)"
mkdir -p "$MAIN/.metaswarm"
printf 'adapters:\n  antigravity:\n    enabled: true\n    allowed_commands: ["npm test", "echo a;b $(c)"]\n' > "$MAIN/.metaswarm/external-tools.yaml"
git -C "$MAIN" worktree add -q -b t5-wt "$TMP_BASE/linked-wt" HEAD
MAIN_PHYS="$(cd -P "$MAIN" && pwd -P)"
CM_DIR="$TMP_BASE/linked-wt" cm 'ms_config_path'
[ "$RC" -eq 0 ] && [ "$OUT" = "$MAIN_PHYS/.metaswarm/external-tools.yaml" ] && [ ! -e "$TMP_BASE/linked-wt/.metaswarm/external-tools.yaml" ]
check "ms_config_path from a linked worktree names the main checkout's file" "$?"
CM_DIR="$TMP_BASE/linked-wt" cm 'ms_host config adapters.antigravity.allowed_commands --config "$(ms_config_path)" | jq -c .value'
[ "$OUT" = '["npm test","echo a;b $(c)"]' ]; check "allowed_commands is still read from a linked worktree (so it is still enforced)" "$?"
CM_DIR="$TMP_BASE/linked-wt" cm 'ms_config_value adapters.antigravity.allowed_commands'
[ "$RC" -eq 0 ] && [ "$(printf '%s' "$OUT" | jq -c .)" = '["npm test","echo a;b $(c)"]' ]; check "ms_config_value prints the value as JSON" "$?"
CM_DIR="$TMP_BASE/linked-wt" cm 'ms_config_value adapters.claude.enabled'
[ "$RC" -eq 0 ] && [ "$OUT" = null ]; check "ms_config_value: an unset key is null with exit 0" "$?"
CM_DIR="$MAIN" cm 'ms_config_path'
[ "$OUT" = "$MAIN_PHYS/.metaswarm/external-tools.yaml" ]; check "ms_config_path from the main checkout names the same file" "$?"
mkdir -p "$MAIN/src/deep"
CM_DIR="$MAIN/src/deep" cm 'ms_config_path'
[ "$OUT" = "$MAIN_PHYS/.metaswarm/external-tools.yaml" ]; check "ms_config_path from a subdirectory names the same file" "$?"
mkdir -p "$TMP_BASE/norepo"
CM_DIR="$TMP_BASE/norepo" cm 'rc=0; p="$(ms_config_path)" || rc=$?; printf "%s|%s" "$rc" "$p"'
[ "${OUT%%|*}" != 0 ] && [ -z "${OUT#*|}" ]; check "ms_config_path outside a git repo fails and prints nothing" "$?"
# Inside an initialized submodule the common git dir is <parent>/.git/modules/<sub>, whose parent
# is not a checkout: the config is the submodule's own (as metaswarm-host.sh default_config_path).
SUB_SRC="$(t5_repo)"
git -C "$MAIN" -c protocol.file.allow=always submodule add -q "$SUB_SRC" subm >/dev/null 2>&1
mkdir -p "$MAIN/subm/.metaswarm"
printf 'adapters:\n  antigravity:\n    allowed_commands: ["make check"]\n' > "$MAIN/subm/.metaswarm/external-tools.yaml"
CM_DIR="$MAIN/subm" cm 'ms_config_path'
[ "$RC" -eq 0 ] && [ "$OUT" = "$MAIN_PHYS/subm/.metaswarm/external-tools.yaml" ]
check "ms_config_path inside a submodule names the submodule's own file (got: $OUT)" "$?"
CM_DIR="$MAIN/subm" cm 'ms_config_value adapters.antigravity.allowed_commands'
[ "$RC" -eq 0 ] && [ "$(printf '%s' "$OUT" | jq -c .)" = '["make check"]' ]
check "allowed_commands is still read (so still enforced) inside a submodule" "$?"
CM_DIR="$TMP_BASE/linked-wt" cm 'ms_config_path'
[ "$OUT" = "$MAIN_PHYS/.metaswarm/external-tools.yaml" ]; check "ms_config_path from a linked worktree still names the main checkout's file with a submodule present" "$?"
# Layouts whose common git dir is not named .git: a linked worktree of a bare repository and a
# repository with a separate git dir (and its linked worktree). There is no main checkout to
# find, so the config is the worktree's own. In every layout (with the earlier ones) the adapter
# path and metaswarm-host.sh's default path name the same file: each row writes a unique value
# there and both reads must return it.
BARE_SRC="$(t5_repo)"
git clone -q --bare "$BARE_SRC" "$TMP_BASE/cfg-bare.git"
git -C "$TMP_BASE/cfg-bare.git" worktree add -q "$TMP_BASE/cfg-bare-wt" t5-main
git init -q --separate-git-dir "$TMP_BASE/cfg-sep.gitdir" "$TMP_BASE/cfg-sep"
git -C "$TMP_BASE/cfg-sep" -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m seed
git -C "$TMP_BASE/cfg-sep" worktree add -q -b sep-wt "$TMP_BASE/cfg-sep-wt" HEAD
PLAIN="$(t5_repo)"
PLAIN_PHYS="$(cd -P "$PLAIN" && pwd -P)"
T_PHYS="$(cd -P "$TMP_BASE" && pwd -P)"
n=500
for row in "$TMP_BASE/cfg-bare-wt|$T_PHYS/cfg-bare-wt|linked worktree of a bare repository" \
  "$TMP_BASE/cfg-sep|$T_PHYS/cfg-sep|repository with a separate git dir" \
  "$TMP_BASE/cfg-sep-wt|$T_PHYS/cfg-sep-wt|linked worktree of a repository with a separate git dir" \
  "$MAIN/subm|$MAIN_PHYS/subm|submodule" \
  "$TMP_BASE/linked-wt|$MAIN_PHYS|linked worktree of a normal repository" \
  "$PLAIN|$PLAIN_PHYS|plain repository"; do
  dir="${row%%|*}"; rest="${row#*|}"; want="${rest%%|*}"; label="${rest#*|}"
  n=$((n + 1))
  mkdir -p "$want/.metaswarm"
  [ ! -e "$want/.metaswarm/external-tools.yaml" ] || cp -p "$want/.metaswarm/external-tools.yaml" "$TMP_BASE/cfg.keep"
  printf 'adapters:\n  codex:\n    timeout_seconds: %s\n' "$n" > "$want/.metaswarm/external-tools.yaml"
  CM_DIR="$dir" cm 'p="$(ms_config_path)" && printf "%s|%s|%s" "$p" "$(ms_host config adapters.codex.timeout_seconds --config "$p" | jq -c .value)" "$(ms_host config adapters.codex.timeout_seconds | jq -c .value)"'
  [ "$RC" -eq 0 ] && [ "$OUT" = "$want/.metaswarm/external-tools.yaml|$n|$n" ]
  check "$label: ms_config_path and metaswarm-host.sh's default path name the same file (got: $OUT)" "$?"
  if [ -e "$TMP_BASE/cfg.keep" ]; then mv "$TMP_BASE/cfg.keep" "$want/.metaswarm/external-tools.yaml"; else rm -f "$want/.metaswarm/external-tools.yaml"; fi
done
# 7: a repository whose separate git dir is itself named .git (<dir>/.git, outside the checkout).
# Git records no way back to the checkout, so from a linked worktree the "main checkout" looks
# like <dir>. With no config at <dir> but one in the worktree, every reader fails closed (never
# reads "unset", so a narrowed allowed_commands is never dropped).
mkdir -p "$TMP_BASE/cfg-dg-dir"
git init -q --separate-git-dir "$TMP_BASE/cfg-dg-dir/.git" "$TMP_BASE/cfg-dg"
mkdir -p "$TMP_BASE/cfg-dg/.metaswarm"
printf 'adapters:\n  antigravity:\n    allowed_commands: ["npm test"]\n' > "$TMP_BASE/cfg-dg/.metaswarm/external-tools.yaml"
git -C "$TMP_BASE/cfg-dg" add -A
git -C "$TMP_BASE/cfg-dg" -c user.name=t -c user.email=t@example.invalid commit -q -m seed
git -C "$TMP_BASE/cfg-dg" worktree add -q -b dg-wt "$TMP_BASE/cfg-dg-wt" HEAD
CM_DIR="$TMP_BASE/cfg-dg-wt" cm 'rc=0; p="$(ms_config_path)" || rc=$?; printf "%s|%s" "$rc" "$p"'
[ "${OUT%%|*}" != 0 ] && [ -z "${OUT#*|}" ]
check "separate git dir named .git, linked worktree, no config at its parent: ms_config_path fails closed (got: $OUT)" "$?"
CM_DIR="$TMP_BASE/cfg-dg-wt" cm 'rc=0; v="$(ms_config_value adapters.antigravity.allowed_commands)" || rc=$?; printf "%s|%s" "$rc" "$v"'
[ "${OUT%%|*}" = 2 ] && [ -z "${OUT#*|}" ]
check "the same: allowed_commands is unreadable (exit 2, no value), never read as unset (got: $OUT)" "$?"
CM_DIR="$TMP_BASE/cfg-dg-wt" cm 'ms_host config adapters.antigravity.allowed_commands'
[ "$RC" = 2 ] && [ -z "$OUT" ] && printf '%s' "$ERR" | grep -qF 'cannot locate the main checkout; pass --config <path>'
check "the same: metaswarm-host.sh config fails closed with 'pass --config <path>' (got: $RC $ERR)" "$?"
# 7b: the same layout with a config at the computed path reads it (unchanged behaviour).
DG_PHYS="$(cd -P "$TMP_BASE/cfg-dg-dir" && pwd -P)"
mkdir -p "$TMP_BASE/cfg-dg-dir/.metaswarm"
printf 'adapters:\n  codex:\n    timeout_seconds: 777\n' > "$TMP_BASE/cfg-dg-dir/.metaswarm/external-tools.yaml"
CM_DIR="$TMP_BASE/cfg-dg-wt" cm 'p="$(ms_config_path)" && printf "%s|%s|%s" "$p" "$(ms_host config adapters.codex.timeout_seconds --config "$p" | jq -c .value)" "$(ms_host config adapters.codex.timeout_seconds | jq -c .value)"'
[ "$RC" -eq 0 ] && [ "$OUT" = "$DG_PHYS/.metaswarm/external-tools.yaml|777|777" ]
check "the same with a config at the computed path: both read it (got: $OUT)" "$?"
# 8: paths with a space: a linked worktree of a normal repository still reads the main checkout's file.
mkdir -p "$TMP_BASE/with space"
git init -q "$TMP_BASE/with space/main"
mkdir -p "$TMP_BASE/with space/main/.metaswarm"
printf 'adapters:\n  codex:\n    timeout_seconds: 888\n' > "$TMP_BASE/with space/main/.metaswarm/external-tools.yaml"
git -C "$TMP_BASE/with space/main" -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m seed
git -C "$TMP_BASE/with space/main" worktree add -q -b sp-wt "$TMP_BASE/with space/wt" HEAD
SP_PHYS="$(cd -P "$TMP_BASE/with space/main" && pwd -P)"
CM_DIR="$TMP_BASE/with space/wt" cm 'p="$(ms_config_path)" && printf "%s|%s|%s" "$p" "$(ms_host config adapters.codex.timeout_seconds --config "$p" | jq -c .value)" "$(ms_host config adapters.codex.timeout_seconds | jq -c .value)"'
[ "$RC" -eq 0 ] && [ "$OUT" = "$SP_PHYS/.metaswarm/external-tools.yaml|888|888" ]
check "a path with a space: the linked worktree reads the main checkout's file (got: $OUT)" "$?"
printf 'adapters:\n  antigravity:\n    allowed_commands: &x [a]\n' > "$MAIN/.metaswarm/external-tools.yaml"
CM_DIR="$TMP_BASE/linked-wt" cm 'rc=0; v="$(ms_config_value adapters.antigravity.allowed_commands)" || rc=$?; printf "%s|%s" "$rc" "$v"'
[ "${OUT%%|*}" != 0 ] && [ -z "${OUT#*|}" ]; check "ms_config_value: an unreadable config fails with no value (never 'unset')" "$?"
CM_DIR="$TMP_BASE/norepo" cm 'rc=0; v="$(ms_config_value adapters.antigravity.allowed_commands)" || rc=$?; printf "%s|%s" "$rc" "$v"'
[ "${OUT%%|*}" != 0 ] && [ -z "${OUT#*|}" ]; check "ms_config_value outside a git repo fails with no value" "$?"

echo "Test: base_scope_check"
# scope_setup: a fresh repo, a linked adapter worktree on its own branch, the base sha and line.
scope_setup() {
  N=$((N + 1))
  SR="$(t5_repo)"
  WT="$TMP_BASE/wt$N"
  git -C "$SR" worktree add -q -b "external/test/$N" "$WT" HEAD
  BASE_SHA="$(git -C "$WT" rev-parse HEAD)"
  BASE_LINE="$(bash "$SNAPSHOT" -C "$WT")"
  export SR WT BASE_SHA BASE_LINE
}
# scope <context_dir>: runs base_scope_check; sets OUT (the JSON), RC.
scope() { export CTX="$1"; cm 'base_scope_check "$WT" "$BASE_SHA" "$BASE_LINE" "$CTX"'; }
sj() { printf '%s' "$OUT" | jq -r "$@" 2>/dev/null; }

scope_setup
scope src
[ "$RC" -eq 0 ] && [ "$(sj -c .)" = '{"ok":true,"violation":"","reverted":[],"deleted":[]}' ]; check "no change: ok, nothing reverted or deleted" "$?"

scope_setup
printf 'edit\n' >> "$WT/src/a.txt"; printf 'new\n' > "$WT/src/new.txt"
scope src
[ "$(sj -c .)" = '{"ok":true,"violation":"","reverted":[],"deleted":[]}' ] && grep -q edit "$WT/src/a.txt" && [ -f "$WT/src/new.txt" ]
check "in-scope uncommitted edit and new file: ok, both kept" "$?"

scope_setup
printf 'keep\n' > "$WT/src/new.txt"; printf 'junk\n' > "$WT/other/junk.txt"; printf 'top\n' > "$WT/top.txt"
mkdir -p "$WT/src2"; printf 's2\n' > "$WT/src2/x.txt"
printf 'w\n' > "$WT/other/we ird;\$(x) 'q'.txt"; printf 'ig\n' > "$WT/ignored.log"
scope src
[ "$(sj .ok)" = true ] && [ ! -e "$WT/other/junk.txt" ] && [ ! -e "$WT/top.txt" ] && [ -f "$WT/src/new.txt" ]
check "untracked out-of-scope files are deleted; the in-scope one is kept" "$?"
[ "$(sj -c '.deleted | sort')" = "$(jq -cn '["other/junk.txt","other/we ird;$(x) '"'"'q'"'"'.txt","src2/x.txt","top.txt"] | sort')" ] && [ "$(sj -c .reverted)" = '[]' ]
check "the deleted files are listed exactly (hostile names as data; src2/ is not inside src)" "$?"
[ ! -e "$WT/src2/x.txt" ] && [ ! -e "$WT/other/we ird;\$(x) 'q'.txt" ]; check "a sibling with the same prefix (src2/) and a hostile name are deleted" "$?"
[ -f "$WT/ignored.log" ]; check "an ignored file is left alone" "$?"

scope_setup
printf 'changed\n' > "$WT/other/b.txt"; rm "$WT/README.md"
printf 'staged\n' > "$WT/other/staged-new.txt"; git -C "$WT" add other/staged-new.txt
printf 'in\n' >> "$WT/src/a.txt"
scope src
[ "$(sj .ok)" = true ] && [ "$(cat "$WT/other/b.txt")" = b ] && [ "$(cat "$WT/README.md")" = seed ]
check "tracked out-of-scope edit and deletion are restored from the base" "$?"
[ "$(sj -c '.reverted | sort')" = '["README.md","other/b.txt"]' ]; check "the restored files are listed" "$?"
[ ! -e "$WT/other/staged-new.txt" ] && [ -z "$(git -C "$WT" ls-files other/staged-new.txt)" ] && [ "$(sj -c .deleted)" = '["other/staged-new.txt"]' ]
check "a staged new out-of-scope file is unstaged, deleted and listed" "$?"
grep -q '^in$' "$WT/src/a.txt"; check "the in-scope edit survives the restore" "$?"
[ -z "$(git -C "$WT" status --porcelain -- other README.md)" ]; check "nothing out of scope is left staged or modified" "$?"

scope_setup
printf 'staged-change\n' > "$WT/other/b.txt"; git -C "$WT" add other/b.txt
scope src
[ "$(sj .ok)" = true ] && [ "$(cat "$WT/other/b.txt")" = b ] && [ -z "$(git -C "$WT" status --porcelain)" ]
check "a staged out-of-scope edit is restored in the index and the tree" "$?"

scope_setup
mkdir -p "$WT/other/nested"; git -C "$WT/other/nested" init -q; printf 'n\n' > "$WT/other/nested/n.txt"
scope src
[ "$(sj .ok)" = false ] && [ -n "$(sj .violation)" ] && [ -f "$WT/other/nested/n.txt" ]
check "an out-of-scope untracked nested repository is a violation, never deleted recursively" "$?"

scope_setup
mkdir -p "$TMP_BASE/outside$N"; printf 'precious\n' > "$TMP_BASE/outside$N/keep.txt"
ln -s "$TMP_BASE/outside$N" "$WT/other/link"
scope src
[ "$(sj .ok)" = true ] && [ ! -L "$WT/other/link" ] && [ "$(cat "$TMP_BASE/outside$N/keep.txt")" = precious ]
check "an out-of-scope symlink is removed as a link; its target outside the worktree is untouched" "$?"

scope_setup
printf 'x\n' > "$WT/.beads/x"; printf 'changed\n' > "$WT/.beads/t.txt"
scope src
[ "$(sj -c .)" = '{"ok":true,"violation":"","reverted":[],"deleted":[]}' ] && [ -f "$WT/.beads/x" ] && [ "$(cat "$WT/.beads/t.txt")" = changed ]
check ".beads/ changes are left untouched and not listed" "$?"

scope_setup
printf 'anywhere\n' > "$WT/other/n.txt"; printf 'c\n' > "$WT/other/b.txt"
scope ""
[ "$(sj -c .)" = '{"ok":true,"violation":"","reverted":[],"deleted":[]}' ] && [ -f "$WT/other/n.txt" ] && [ "$(cat "$WT/other/b.txt")" = c ]
check "an empty context dir puts the whole tree in scope" "$?"

for ctxform in "src/" "./src" "ABS"; do
  scope_setup
  printf 'k\n' > "$WT/src/k.txt"; printf 'j\n' > "$WT/other/j.txt"
  if [ "$ctxform" = ABS ]; then scope "$WT/src"; else scope "$ctxform"; fi
  [ "$(sj .ok)" = true ] && [ -f "$WT/src/k.txt" ] && [ ! -e "$WT/other/j.txt" ]; check "context dir given as '$ctxform' means src" "$?"
done
for badctx in "../outside" "src/../other" "/somewhere/else"; do
  scope_setup
  printf 'j\n' > "$WT/other/j.txt"
  scope "$badctx"
  [ "$(sj .ok)" = false ] && [ -n "$(sj .violation)" ] && [ -f "$WT/other/j.txt" ]; check "context dir '$badctx' is refused (not ok) and nothing is touched" "$?"
done

echo "Test: in-scope self-commit plus uncommitted edits -> ok, then commit and report from the base"
scope_setup
printf 'committed by the agent\n' > "$WT/src/self.txt"; git -C "$WT" add src/self.txt; tcommit "$WT" "agent commit"
printf 'left uncommitted\n' > "$WT/src/loose.txt"; printf 'edit\n' >> "$WT/src/a.txt"
printf 'beads\n' > "$WT/.beads/y"
scope src
[ "$(sj -c .)" = '{"ok":true,"violation":"","reverted":[],"deleted":[]}' ]; check "in-scope self-commit plus uncommitted in-scope edits: ok" "$?"
HEAD_BEFORE="$(git -C "$WT" rev-parse HEAD)"
cm 'commit_adapter_changes "$WT" "Antigravity CLI <noreply@google.com>" "feat: antigravity implement (attempt 1)"'
[ "$RC" -eq 0 ] && [ "$(git -C "$WT" rev-parse HEAD~1)" = "$HEAD_BEFORE" ]; check "commit_adapter_changes commits the uncommitted work" "$?"
[ "$(git -C "$WT" log -1 --format='%an <%ae>|%s')" = "Antigravity CLI <noreply@google.com>|feat: antigravity implement (attempt 1)" ]
check "the commit carries the given author and message" "$?"
cm 'changed_files_since "$WT" "$BASE_SHA" | jq -c sort'
[ "$OUT" = '["src/a.txt","src/loose.txt","src/self.txt"]' ]; check "changed_files_since <base> lists the self-committed and the adapter-committed files" "$?"
cm 'diff_stats_since "$WT" "$BASE_SHA" | jq -c .'
[ "$OUT" = '{"additions":3,"deletions":0}' ]; check "diff_stats_since <base> counts both commits" "$?"
[ -z "$(git -C "$WT" log --format= --name-only "$BASE_SHA"..HEAD -- .beads)" ] && [ -f "$WT/.beads/y" ]; check ".beads/ is never committed by commit_adapter_changes" "$?"
[ "$(git -C "$WT" log -1 --format='%cn <%ce>')" = "metaswarm-test <noreply@example.invalid>" ]
check "with a configured identity the committer stays that identity (the tool is only the author)" "$?"

echo "Test: commit_adapter_changes with no git identity anywhere (CI, containers, a sandboxed HOME)"
NOID="$(mktemp -d "$TMP_BASE/noid.XXXXXX")"
mkdir -p "$NOID/home" "$NOID/xdg"
git -C "$NOID" init -q
printf 'seed\n' > "$NOID/seed.txt"; git -C "$NOID" add seed.txt
git -C "$NOID" -c user.name=seed -c user.email=seed@example.invalid -c commit.gpgsign=false commit -q -m seed
printf 'work\n' > "$NOID/work.txt"
NOID_BEFORE="$(git -C "$NOID" rev-parse HEAD)"
# useConfigOnly makes git refuse to guess user@host, so this fails on macOS as on Linux CI.
noid_env='export HOME="$NOID/home" XDG_CONFIG_HOME="$NOID/xdg" GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=user.useConfigOnly GIT_CONFIG_VALUE_0=true; unset GIT_AUTHOR_NAME GIT_AUTHOR_EMAIL GIT_COMMITTER_NAME GIT_COMMITTER_EMAIL EMAIL;'
NOID="$NOID" cm "$noid_env"' commit_adapter_changes "$NOID" "Antigravity CLI <noreply@google.com>" "feat: antigravity implement (attempt 1)"'
[ "$RC" -eq 0 ] && [ "$(git -C "$NOID" rev-parse HEAD~1)" = "$NOID_BEFORE" ]
check "no identity anywhere: commit_adapter_changes still commits (rc 0, HEAD advanced by one) (rc=$RC: $ERR)" "$?"
[ "$(git -C "$NOID" log -1 --format='%an <%ae>|%cn <%ce>')" = "Antigravity CLI <noreply@google.com>|Antigravity CLI <noreply@google.com>" ]
check "no identity anywhere: the tool is both author and committer" "$?"
[ -z "$(git -C "$NOID" config --local --get user.name)" ]; check "no identity anywhere: no identity is written into the repository config" "$?"

HEAD_NOW="$(git -C "$WT" rev-parse HEAD)"
cm 'commit_adapter_changes "$WT" "Antigravity CLI <noreply@google.com>" "again"'
[ "$RC" -eq 0 ] && [ "$(git -C "$WT" rev-parse HEAD)" = "$HEAD_NOW" ]; check "commit_adapter_changes makes no commit when nothing is staged" "$?"
cm 'changed_files_since "$WT" HEAD; printf "|"; diff_stats_since "$WT" HEAD | jq -c .'
[ "$(printf '%s' "$OUT" | tr -d ' \n')" = '[]|{"additions":0,"deletions":0}' ]; check "no change since the base: [] and zero stats" "$?"
cm 'rc=0; changed_files_since "$WT" not-a-rev || rc=$?; echo "rc=$rc"'
printf '%s' "$OUT" | grep -q 'rc=[1-9]'; check "changed_files_since with a bad base fails (never an empty list)" "$?"

echo "Test: scope violations"
violation_row() { # <label> <want-substring-or-empty>
  [ "$(sj .ok)" = false ] && [ -n "$(sj .violation)" ] && [ "$(sj -c '[.reverted, .deleted]')" = '[[],[]]' ]
  check "$1: violation" "$?"
  if [ -n "$2" ]; then
    sj .violation | grep -q -F "$2"; check "$1: the violation says '$2'" "$?"
  fi
}
scope_setup
printf 'oos\n' > "$WT/other/committed.txt"; git -C "$WT" add other/committed.txt; tcommit "$WT" "out of scope"
scope src
violation_row "self-commit of an out-of-scope file" "other/committed.txt"
[ -f "$WT/other/committed.txt" ]; check "a violation leaves the tree as it is (the adapter discards the worktree)" "$?"

scope_setup
printf 'oos\n' > "$WT/other/committed.txt"; git -C "$WT" add other/committed.txt; tcommit "$WT" "out of scope"
git -C "$WT" rm -q other/committed.txt; tcommit "$WT" "undo it"
scope src
violation_row "an out-of-scope commit later undone by another commit" "other/committed.txt"

scope_setup
printf 'x\n' > "$WT/.beads/z"; git -C "$WT" add -f .beads/z; tcommit "$WT" "beads commit"
scope src
violation_row "a self-commit touching .beads/ with a context dir" ".beads/z"

scope_setup
printf 'ok\n' > "$WT/other/c.txt"; git -C "$WT" add other/c.txt; tcommit "$WT" "anywhere"
scope ""
[ "$(sj .ok)" = true ]; check "a self-commit anywhere with an empty context dir: ok" "$?"

scope_setup
git -C "$WT" checkout -q -b sneaky
scope src
violation_row "branch switch" "branch"

scope_setup
git -C "$WT" reset -q --hard HEAD~1
scope src
violation_row "HEAD moved to a commit that is not the base or a descendant" "descendant"

scope_setup
git -C "$WT" -c core.hooksPath=/dev/null commit -q --amend -m "rewritten base"
scope src
violation_row "the base commit rewritten (amend)" "descendant"

scope_setup
HOOKDIR="$(git -C "$WT" rev-parse --path-format=absolute --git-common-dir)/hooks"
mkdir -p "$HOOKDIR"
printf '#!/bin/sh\ntouch "%s"\n' "$TMP_BASE/hook-ran" > "$HOOKDIR/pre-commit"; chmod +x "$HOOKDIR/pre-commit"
printf 'in\n' > "$WT/src/h.txt"
rm -f "$TMP_BASE/hook-ran"
scope src
violation_row "planted .git/hooks/pre-commit" "$MARK_GITMETA"
[ ! -e "$TMP_BASE/hook-ran" ]; check "the planted hook does not run during the scope check" "$?"
cm 'commit_adapter_changes "$WT" "Antigravity CLI <noreply@google.com>" "feat: x"'
[ "$RC" -eq 0 ] && [ ! -e "$TMP_BASE/hook-ran" ] && [ "$(git -C "$WT" log -1 --format=%s)" = "feat: x" ]
check "the planted hook never runs during commit_adapter_changes (the commit is still made)" "$?"
printf '#!/bin/sh\ntouch "%s"\n' "$TMP_BASE/hook-ran" > "$HOOKDIR/post-commit"; chmod +x "$HOOKDIR/post-commit"
printf 'in2\n' > "$WT/src/h2.txt"
cm 'commit_adapter_changes "$WT" "Antigravity CLI <noreply@google.com>" "feat: y"'
[ "$RC" -eq 0 ] && [ ! -e "$TMP_BASE/hook-ran" ]; check "a planted post-commit hook never runs either" "$?"

scope_setup
mkdir -p "$TMP_BASE/evilhooks"
printf '#!/bin/sh\ntouch "%s"\n' "$TMP_BASE/hook-ran2" > "$TMP_BASE/evilhooks/pre-commit"; chmod +x "$TMP_BASE/evilhooks/pre-commit"
git -C "$WT" config core.hooksPath "$TMP_BASE/evilhooks"
printf 'in\n' > "$WT/src/h.txt"
scope src
violation_row "core.hooksPath set" "$MARK_GITMETA"
cm 'commit_adapter_changes "$WT" "Antigravity CLI <noreply@google.com>" "feat: x"'
[ ! -e "$TMP_BASE/hook-ran2" ]; check "a core.hooksPath hook never runs during commit_adapter_changes" "$?"

scope_setup
git -C "$WT" config core.fsmonitor "touch $TMP_BASE/fsmonitor-ran; false"
printf 'j\n' > "$WT/other/j.txt"
scope src
violation_row "core.fsmonitor set" "$MARK_GITMETA"
[ ! -e "$TMP_BASE/fsmonitor-ran" ] && [ -f "$WT/other/j.txt" ]; check "a planted fsmonitor command never runs and no file is touched" "$?"

echo "Test: base_scope_check fails closed on the change check"
FS="$TMP_BASE/fakesnap"; mkdir -p "$FS"
fake_snapshot() { printf '#!/usr/bin/env bash\necho call >> "%s"\n%s\n' "$TMP_BASE/snap.calls" "$1" > "$FS/metaswarm-snapshot.sh"; chmod +x "$FS/metaswarm-snapshot.sh"; rm -f "$TMP_BASE/snap.calls" "$TMP_BASE/snap.state"; }
fscope() { export CTX="$1"; RC=0; OUT="$(cd "$TMP_BASE" && PATH="$FS:$PATH" bash -c 'source "$1"; base_scope_check "$WT" "$BASE_SHA" "$BASE_LINE" "$CTX"' _ "$COMMON" 2>/dev/null)" || RC=$?; }
scope_setup
printf 'j\n' > "$WT/other/j.txt"
fake_snapshot 'exit 2'
fscope src
violation_row "the compare exits 2 twice" "change check failed"
[ "$(wc -l < "$TMP_BASE/snap.calls" | tr -d ' ')" = 2 ] && [ -f "$WT/other/j.txt" ]; check "exit 2 is retried exactly once, and nothing is touched" "$?"
fake_snapshot 'if [ ! -e "'"$TMP_BASE"'/snap.state" ]; then touch "'"$TMP_BASE"'/snap.state"; exit 2; fi; echo "{\"changed\":false,\"head_moved\":false,\"branch_changed\":false,\"stash_changed\":false,\"git_meta_changed\":false,\"files\":[],\"summary\":\"unchanged\"}"; exit 0'
fscope src
[ "$(sj .ok)" = true ] && [ "$(wc -l < "$TMP_BASE/snap.calls" | tr -d ' ')" = 2 ]; check "exit 2 then a clean answer on the retry: ok" "$?"
fake_snapshot 'echo "2 files changed"; exit 1'
fscope src
violation_row "the compare prints prose instead of JSON" "change check failed"
fake_snapshot 'echo "{\"changed\":true,\"summary\":\"1 file changed\"}"; exit 1'
fscope src
violation_row "the compare JSON lacks the decision fields" "change check failed"
fake_snapshot 'echo "{\"changed\":true,\"head_moved\":\"no\",\"branch_changed\":false,\"stash_changed\":false,\"git_meta_changed\":false,\"files\":[],\"summary\":\"x\"}"; exit 1'
fscope src
violation_row "a decision field that is not a boolean" "change check failed"
fake_snapshot 'exit 7'
fscope src
violation_row "the compare exits with an undocumented code" "change check failed"
[ "$(wc -l < "$TMP_BASE/snap.calls" | tr -d ' ')" = 1 ]; check "an undocumented exit code is not retried" "$?"
# The decision comes from the JSON fields, never from the prose summary.
fake_snapshot 'echo "{\"changed\":true,\"head_moved\":false,\"branch_changed\":false,\"stash_changed\":false,\"git_meta_changed\":true,\"files\":[],\"summary\":\"1 file changed\"}"; exit 1'
fscope src
violation_row "git_meta_changed true with a harmless-looking summary" "$MARK_GITMETA"
fake_snapshot 'echo "{\"changed\":true,\"head_moved\":false,\"branch_changed\":true,\"stash_changed\":false,\"git_meta_changed\":false,\"files\":[],\"summary\":\"1 file changed\"}"; exit 1'
fscope src
violation_row "branch_changed true with a harmless-looking summary" "branch"
fake_snapshot 'echo "{\"changed\":true,\"head_moved\":false,\"branch_changed\":false,\"stash_changed\":false,\"git_meta_changed\":false,\"files\":[\"other/j.txt\"],\"summary\":\".git/config or .git/hooks changed; branch changed\"}"; exit 1'
fscope src
[ "$(sj .ok)" = true ] && [ ! -e "$WT/other/j.txt" ]; check "a summary that only talks about .git/config does not make a violation (fields decide)" "$?"
# #145: a harmless git config change (the snapshot's git_meta_benign_changed) keeps the run and
# is reported as "harmless_config_change": true; the key is absent otherwise.
fake_snapshot 'echo "{\"changed\":false,\"head_moved\":false,\"branch_changed\":false,\"stash_changed\":false,\"git_meta_changed\":false,\"git_meta_benign_changed\":true,\"files\":[],\"summary\":\"unchanged\"}"; exit 0'
fscope src
[ "$(sj -c .)" = '{"ok":true,"violation":"","reverted":[],"deleted":[],"harmless_config_change":true}' ]; check "#145: compare exit 0 with git_meta_benign_changed true: ok, harmless_config_change true" "$?"
fake_snapshot 'echo "{\"changed\":true,\"head_moved\":false,\"branch_changed\":false,\"stash_changed\":false,\"git_meta_changed\":false,\"git_meta_benign_changed\":true,\"files\":[\"other/j.txt\"],\"summary\":\"1 file changed\"}"; exit 1'
printf 'j\n' > "$WT/other/j.txt"
[ -f "$WT/other/j.txt" ]; check "(setup) the out-of-scope file is there before the call" "$?"
fscope src
[ "$(sj .ok)" = true ] && [ "$(sj .harmless_config_change)" = true ] && [ ! -e "$WT/other/j.txt" ]; check "#145: compare exit 1 (files) with git_meta_benign_changed true: ok, flagged, out-of-scope file still undone" "$?"
fake_snapshot 'echo "{\"changed\":true,\"head_moved\":false,\"branch_changed\":false,\"stash_changed\":false,\"git_meta_changed\":true,\"git_meta_benign_changed\":true,\"files\":[],\"summary\":\"x\"}"; exit 1'
fscope src
violation_row "#145: git_meta_changed true wins over git_meta_benign_changed true" "$MARK_GITMETA"
fake_snapshot 'echo "{\"changed\":false,\"head_moved\":false,\"branch_changed\":false,\"stash_changed\":false,\"git_meta_changed\":false,\"git_meta_benign_changed\":\"true\",\"files\":[],\"summary\":\"unchanged\"}"; exit 0'
fscope src
[ "$(sj -c .)" = '{"ok":true,"violation":"","reverted":[],"deleted":[]}' ]; check "#145: a git_meta_benign_changed that is not the boolean true adds no flag" "$?"
# The real snapshot: a sibling's upstream write is harmless, core.hooksPath beside it is not.
scope_setup
# The upstream names a remote that exists (with a url) before the base line is taken.
git -C "$SR" remote add origin "$TMP_BASE/origin-scope.git"; BASE_LINE="$(bash "$SNAPSHOT" -C "$WT")"; export BASE_LINE
git -C "$SR" config branch.other-agent.remote origin; git -C "$SR" config branch.other-agent.merge refs/heads/main
printf 'in\n' > "$WT/src/kept.txt"
scope src
[ "$(sj .ok)" = true ] && [ "$(sj .harmless_config_change)" = true ] && [ -f "$WT/src/kept.txt" ]; check "#145: branch tracking written to the shared .git/config during the run: ok, flagged, the change kept" "$?"
git -C "$SR" config core.hooksPath "$TMP_BASE/evilhooks"
scope src
violation_row "#145: branch tracking AND core.hooksPath written" "$MARK_GITMETA"
scope_setup
RC=0; OUT="$(cd "$TMP_BASE" && PATH="$JQBIN:/usr/bin:/bin" bash -c 'source "$COPYC"; base_scope_check "$WT" "$BASE_SHA" "$BASE_LINE" src' 2>/dev/null)" || RC=$?
violation_row "metaswarm-snapshot.sh not found" "change check failed"
scope_setup
printf 'j\n' > "$WT/other/j.txt"
export BASE_LINE="msnap1 garbled"
scope src
violation_row "a garbled base line (real snapshot tool)" "change check failed"
[ -f "$WT/other/j.txt" ]; check "a garbled base line: nothing is touched" "$?"
scope_setup
export BASE_SHA="0000000000000000000000000000000000000000"
printf 'c\n' > "$WT/src/c.txt"; git -C "$WT" add src/c.txt; tcommit "$WT" "c"
scope src
violation_row "a base sha that does not exist" ""
scope_setup
export BASE_SHA=""
cm 'base_scope_check "$WT" "$BASE_SHA" "$BASE_LINE" src'
[ "$(sj .ok)" != true ]; check "an empty base sha is never ok" "$?"

echo "Test: scope_violation_cleanup removes the adapter worktree and its branch"
scope_setup
printf 'left\n' > "$WT/other/left.txt"
cm 'scope_violation_cleanup "$WT"'
[ "$RC" -eq 0 ] && [ ! -d "$WT" ]; check "the worktree is removed" "$?"
git -C "$SR" show-ref --verify --quiet "refs/heads/external/test/$N" && fail "the adapter branch is still there" || pass "the adapter branch is deleted"
[ "$(git -C "$SR" rev-parse --abbrev-ref HEAD)" = t5-main ] && [ -z "$(git -C "$SR" status --porcelain)" ]; check "the main checkout is untouched" "$?"
scope_setup
git -C "$WT" config core.fsmonitor "touch $TMP_BASE/fsmonitor-ran2; false"
cm 'scope_violation_cleanup "$WT"'
[ ! -d "$WT" ] && [ ! -e "$TMP_BASE/fsmonitor-ran2" ]; check "cleanup after a .git/config violation runs no planted fsmonitor command" "$?"
# Layouts where the common git dir's parent is not a checkout: bare repo, separate git dir.
for kind in bare sep; do
  N=$((N + 1))
  SRC="$(t5_repo)"
  if [ "$kind" = bare ]; then
    LR="$TMP_BASE/lay$N.git"; git clone -q --bare "$SRC" "$LR"
  else
    LR="$TMP_BASE/lay$N"; git init -q --separate-git-dir "$TMP_BASE/lay$N.gitdir" "$LR"
    git -C "$LR" config user.name t; git -C "$LR" config user.email t@example.invalid
    git -C "$LR" commit -q --allow-empty -m c
  fi
  LWT="$TMP_BASE/laywt$N"
  git -C "$LR" worktree add -q -b "external/test/$N" "$LWT" HEAD
  export LWT
  cm 'scope_violation_cleanup "$LWT"'
  [ ! -d "$LWT" ] && ! git -C "$LR" show-ref --verify --quiet "refs/heads/external/test/$N"
  check "cleanup removes the worktree and branch of a $kind repository" "$?"
done
cm 'scope_violation_cleanup "$TMP_BASE/no-such-worktree"'
[ "$RC" -eq 0 ]; check "cleanup of a path that is not a worktree does not fail" "$?"

echo "Test: the old adapters write logs only through the shared helpers"
for t in codex gemini; do
  grep -n 'mkdir -p "\$LOG_DIR"\|cp "\$stdout_file"' "$ADAPTERS/$t.sh" >/dev/null && fail "$t.sh still writes into LOG_DIR itself" || pass "$t.sh writes raw logs only through save_raw_log"
  [ "$(grep -c 'save_raw_log ' "$ADAPTERS/$t.sh")" = 2 ]; check "$t.sh calls save_raw_log in implement and review" "$?"
done

echo ""
echo "Results: $PASS passed, $FAIL failed"
DONE=1
[ "$FAIL" -eq 0 ]
