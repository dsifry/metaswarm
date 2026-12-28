#!/usr/bin/env bash
# tests/external-tools/test-claude-adapter.sh
# The claude adapter (skills/external-tools/adapters/claude.sh): health, the pinned pre-run
# refusal order, the fail-closed resolver lookups, the claude -p invocation (argv, stdin, env,
# cwd), the implement allow list and scope check, the review read rules (--tools, --settings,
# --json-schema), the C18 change check and the error table (#137, Task 7).
#
# Fake claude only (helpers.sh make_fake_claude): the real claude is never called. Every adapter
# call runs with PATH = the fake dir plus the system dirs, HOME and the XDG dirs are temp dirs
# (ms_neutral_env), and --host is passed unless a row is about its absence. Bash 3.2 compatible.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd -P)"
# T7_ADAPTERS points the suite at another copy of the adapters dir (a deliberately broken one,
# to see which rows catch the break). Such a run always exits 1: it is never a pass.
AD="${T7_ADAPTERS:-$REPO_ROOT/skills/external-tools/adapters}"
HOSTBIN="$REPO_ROOT/bin/metaswarm-host.sh"
SNAPBIN="$REPO_ROOT/bin/metaswarm-snapshot.sh"
SCHEMA="$(cd "$AD/.." && pwd -P)/review-verdict.schema.json"
PASS=0
FAIL=0

# shellcheck source=tests/external-tools/helpers.sh
source "$SCRIPT_DIR/helpers.sh"
ms_neutral_env
ms_mktemp_in_tmpdir
unset OPENAI_API_KEY CODEX_API_KEY GEMINI_API_KEY GOOGLE_API_KEY GOOGLE_APPLICATION_CREDENTIALS ANTHROPIC_API_KEY
unset ANTHROPIC_AUTH_TOKEN CLAUDE_PLUGIN_ROOT PLUGIN_ROOT HTTPS_PROXY HTTP_PROXY NO_PROXY SSL_CERT_FILE NODE_EXTRA_CA_CERTS
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
export LANG=C
: "${USER:=tester}"; export USER

TMP_BASE="$(cd "$(mktemp -d)" && pwd -P)"
export TMP_BASE
# bash 3.2 exits with the EXIT trap's status (0) when `set -u` aborts the script,
# so a crash would look like a pass. DONE is set only after the summary runs.
DONE=0
trap 'rm -rf "${TMP_BASE:?}" "${MS_NEUTRAL_ROOT:?}"; [ "$DONE" = 1 ] || { echo "ABORTED before summary" >&2; exit 1; }' EXIT

pass() { PASS=$((PASS + 1)); echo "  PASS: $1"; }
fail() { FAIL=$((FAIL + 1)); echo "  FAIL: $1"; }
check() { if [ "$2" = "0" ]; then pass "$1"; else fail "$1"; fi; }

# The real claude must never run: every adapter call gets the fake dir plus these system dirs only.
SAFE_PATH="/usr/bin:/bin:/usr/sbin:/sbin"
if PATH="$SAFE_PATH" command -v claude >/dev/null 2>&1; then
  echo "a claude binary is installed in a system directory; this suite cannot hide it" >&2
  exit 1
fi
if ! PATH="$SAFE_PATH" command -v jq >/dev/null 2>&1; then
  echo "jq must be installed in a system directory (/usr/bin or /bin) for this suite" >&2
  exit 1
fi

FAKE="$TMP_BASE/fake"
mkdir -p "$FAKE"
make_fake_claude "$FAKE"
FAKE_LOG="$TMP_BASE/fakelog"
SESSIONS="$HOME/.claude/sessions"
MARK_GITMETA="inspect .git/config and .git/hooks before running git in this repo"
MARKER='[metaswarm adapter run: do not orchestrate]'
# Not in a live-key shape (tests/agents/test-research-roles.sh scans the tests for those).
SECRET_A="sk-test-not-a-key-0123456789"
EMAIL="real.person@example.com"

# conf [NAME=value...]: rewrite the fake's settings (it runs under env -i) and clear its log.
conf() {
  local kv
  rm -rf "$FAKE_LOG"
  printf 'FAKE_LOG=%q\n' "$FAKE_LOG" > "$FAKE/claude.conf"
  for kv in "$@"; do printf '%s=%q\n' "${kv%%=*}" "${kv#*=}" >> "$FAKE/claude.conf"; done
}

# run_ad <cwd> <args...>: runs the adapter. Sets OUT, ERR, RC. XPATH replaces the PATH,
# XAD the adapters dir (a modified copy).
run_ad() {
  local cwd="$1"
  shift
  RC=0
  # Each run starts with an empty fake log, so "claude -p never ran" is about this run only.
  rm -rf "${FAKE_LOG:?}"
  (cd "$cwd" && PATH="${XPATH:-$FAKE:$SAFE_PATH}" bash "${XAD:-$AD}/claude.sh" "$@" >"$TMP_BASE/out" 2>"$TMP_BASE/err") || RC=$?
  OUT="$(cat "$TMP_BASE/out")"
  ERR="$(cat "$TMP_BASE/err")"
}
j() { printf '%s' "$OUT" | jq -r "$1" 2>/dev/null; }
je() { printf '%s' "$OUT" | jq -e "$@" >/dev/null 2>&1; }

# The fake's argv log: one record per call, one argument per line, "--" after each call.
# p_args prints the arguments of the LAST claude -p call; arg_after <flag> the argument after a flag.
p_args() {
  [ -f "$FAKE_LOG/claude.argv" ] || return 0
  awk '$0 == "--" { if (n > 0 && rec[1] == "-p") { last = ""; for (i = 1; i <= n; i++) last = last rec[i] "\n" } n = 0; next }
       { rec[++n] = $0 } END { printf "%s", last }' "$FAKE_LOG/claude.argv"
}
arg_after() { p_args | awk -v f="$1" 'hit { print; exit } $0 == f { hit = 1 }'; }
has_arg() { p_args | grep -qx -- "$1"; }
ran() { [ -n "$(p_args)" ]; }
calls_of() { # <first argument>: how many claude calls started with it
  [ -f "$FAKE_LOG/claude.argv" ] || { echo 0; return 0; }
  awk -v f="$1" 'BEGIN { c = 0; first = 1 } $0 == "--" { first = 1; next } first { if ($0 == f) c++; first = 0 } END { print c }' "$FAKE_LOG/claude.argv"
}
# allowed_tools: the argv elements after --allowedTools, up to the next flag or the end.
allowed_tools() { p_args | awk 'hit && /^--/ { exit } hit { print } $0 == "--allowedTools" { hit = 1 }'; }
# no_write_rule: the run started and its argv holds no allow rule for a file-writing tool, bare
# or with a path. With none, acceptEdits approves a file write inside the cwd and nowhere else.
no_write_rule() { ran && ! p_args | grep -Eq '^(Edit|Write|MultiEdit|NotebookEdit)([^A-Za-z]|$)'; }
# p_env: the environment of the last claude call (the -p run is always the adapter's last call).
p_env() {
  awk '$0 == "--" { last = cur; cur = ""; next } { cur = cur $0 "\n" } END { printf "%s", last }' "$FAKE_LOG/claude.env"
}
# stdin_prompt: what the -p run read on stdin (the fake appends a newline and "--" per call).
stdin_prompt() { [ -f "$FAKE_LOG/claude.stdin" ] && sed '$d' "$FAKE_LOG/claude.stdin"; }

# mkrepo [noconsent]: a temp git repo with the adapter enabled in its committed config.
# Sets R (physical path) and PROMPT. RPATH picks the directory.
N=0
mkrepo() {
  N=$((N + 1))
  R="${RPATH:-$TMP_BASE/repo$N}"
  mkdir -p "$R/src" "$R/other" "$R/.metaswarm"
  R="$(cd "$R" && pwd -P)"
  git -C "$R" init -q
  git -C "$R" checkout -q -b t7-main
  git -C "$R" config user.name metaswarm-test
  git -C "$R" config user.email noreply@example.invalid
  git -C "$R" config commit.gpgsign false
  printf 'seed\n' > "$R/README.md"
  printf 'a\n' > "$R/src/a.txt"
  printf 'b\n' > "$R/other/b.txt"
  printf 'adapters:\n  claude:\n    enabled: true\n    timeout_seconds: 300\n' > "$R/.metaswarm/external-tools.yaml"
  git -C "$R" add -A
  git -C "$R" -c core.hooksPath=/dev/null commit -q -m base
  PROMPT="$TMP_BASE/prompt$N.md"
  printf 'Implement the thing. UNIQUE-PROMPT-TOKEN-%s\n' "$N" > "$PROMPT"
  if [ "${1:-}" != noconsent ]; then
    (cd "$R" && bash "$HOSTBIN" --host codex consent claude --accept --risk-version 1 >/dev/null 2>&1) || echo "mkrepo: consent not recorded" >&2
  fi
}
# set_cfg <line under adapters.claude>: adds one config line and commits it.
set_cfg() {
  printf '    %s\n' "$1" >> "$R/.metaswarm/external-tools.yaml"
  git -C "$R" add -A
  git -C "$R" -c core.hooksPath=/dev/null commit -q -m config
}
RUBRIC="$TMP_BASE/rubric.md"
SPEC="$TMP_BASE/spec.md"
printf 'RUBRIC-TOKEN: check correctness.\n' > "$RUBRIC"
printf 'SPEC-TOKEN: README.md must contain the word hi.\n' > "$SPEC"
impl() { run_ad "$R" implement --host codex --worktree "$R" --prompt-file "$PROMPT" "$@"; }
rev() { run_ad "$R" review --host codex --worktree "$R" --rubric-file "$RUBRIC" --spec-file "$SPEC" "$@"; }

# copy_adapters <name> [nobin]: a copy of the adapters dir (to change a pinned constant, or to
# hide the resolver). Without "nobin" the copy still finds the repo's bin/ scripts.
copy_adapters() {
  local root="$TMP_BASE/$1" f
  mkdir -p "$root/skills/external-tools/adapters"
  cp "$AD"/*.sh "$root/skills/external-tools/adapters/"
  cp "$SCHEMA" "$root/skills/external-tools/"
  if [ "${2:-}" != nobin ]; then
    mkdir -p "$root/bin"
    for f in "$REPO_ROOT"/bin/metaswarm-*.sh; do ln -s "$f" "$root/bin/$(basename "$f")"; done
  fi
  printf '%s\n' "$root/skills/external-tools/adapters"
}
# fake_bin <name> <script-name> <body>: an executable fake of a metaswarm bin/ script, found
# first through PATH. Prints its directory.
fake_bin() {
  local d="$TMP_BASE/$1"
  mkdir -p "$d"
  printf '#!/usr/bin/env bash\n%s\n' "$3" > "$d/$2"
  chmod +x "$d/$2"
  printf '%s\n' "$d"
}

# T7_ONLY="<section> ..." runs only those sections (first health refusals invocation outcomes
# review static), for a quick look at one area. A partial run always exits 1: it is never a pass.
sec() {
  [ -z "${T7_ONLY:-}" ] && return 0
  case " $T7_ONLY " in *" $1 "*) return 0 ;; esac
  return 1
}

# --- shared by several sections ---
refused() { # <label> <error_type>: the envelope is that refusal and claude -p never ran
  je --arg t "$2" '.tool == "claude" and .error_type == $t and .exit_code == 1 and (.message | type) == "string" and (.message | length) > 0' && [ "$RC" = 1 ] && ! ran
  check "$1 → $2, exit 1, with a message, and claude -p never ran" $?
}
LONE="$(copy_adapters lone nobin)"
printf 'this is not json\n' > "$TMP_BASE/garbage.txt"
linked() { # sets WT (a linked worktree of R on its own branch)
  WT="$TMP_BASE/wt$N-$RANDOM"
  git -C "$R" worktree add -q -b "external/claude/t$N-$RANDOM" "$WT" HEAD
  WT="$(cd "$WT" && pwd -P)"
}
violation() { # <label>: scope_violation, nothing committed, the linked worktree removed
  je '.error_type == "scope_violation" and .exit_code == 1 and (.message | length) > 0 and .files_changed == []' && [ "$RC" = 1 ]
  check "$1 → scope_violation" $?
  [ ! -d "$WT" ]; check "$1: the adapter worktree was discarded (cleanup_worktree ran)" $?
}
printf 'git checkout -q -b sneaky\nprintf x > src/x.txt\n' > "$TMP_BASE/run-branch.sh"
HOOKSENT="$TMP_BASE/hook-ran"
printf 'd="$(git rev-parse --path-format=absolute --git-common-dir)"\nmkdir -p "$d/hooks"\nprintf "#!/bin/sh\\ntouch %s\\n" > "$d/hooks/pre-commit"\nchmod +x "$d/hooks/pre-commit"\nprintf x > src/x.txt\n' "$HOOKSENT" > "$TMP_BASE/run-hook.sh"
snap_wrapper() { # <name> <mode>: a metaswarm-snapshot.sh that logs its calls and misbehaves per mode
  fake_bin "$1" metaswarm-snapshot.sh "log=$(printf '%q' "$TMP_BASE/$1.log")
{ for a in \"\$@\"; do printf '%s\\n' \"\$a\"; done; printf -- '--\\n'; } >> \"\$log\"
compare=0; for a in \"\$@\"; do [ \"\$a\" = --compare ] && compare=1; done
n=\$(grep -c -x -- '--compare' \"\$log\")
case \"$2:\$compare:\$n\" in
  before-fail:0:*) exit 2 ;;
  before-garbage:0:*) echo 'not a snapshot line'; exit 0 ;;
  compare-2-once:1:1) exit 2 ;;
  compare-2-always:1:*) exit 2 ;;
  compare-7:1:*) exit 7 ;;
esac
exec bash $(printf '%q' "$SNAPBIN") \"\$@\""
}
# partial_host <name> <case-arm>: a resolver that answers everything but lies on one call.
partial_host() {
  fake_bin "$1" metaswarm-host.sh "args=\" \$* \"
case \"\$args\" in
  $2
esac
exec bash $(printf '%q' "$HOSTBIN") \"\$@\""
}

# ===========================================================================
echo "== the first red test (design section 10)"
# ===========================================================================
if sec first; then
mkrepo noconsent
conf
printf 'r\n' > "$R/r.md"; printf 's\n' > "$R/s.md"
( cd "$R" && USER=tester ANTHROPIC_API_KEY=sk-test PATH="$FAKE:$SAFE_PATH" bash "$AD/claude.sh" review --host codex \
    --worktree "$R" --rubric-file "$R/r.md" --spec-file "$R/s.md" >/dev/null 2>&1 ) || true
grep -qx 'USER=tester' "$FAKE_LOG/claude.env" 2>/dev/null && ! grep -q '^ANTHROPIC_API_KEY=' "$FAKE_LOG/claude.env"
check "env -i keeps USER and drops ANTHROPIC_API_KEY" $?
ran && p_env | grep -qx 'USER=tester'; check "the claude -p run itself has USER=tester" $?
fi

# Fake secrets in the caller's environment for every later section: neither may reach claude,
# a log or the output.
export ANTHROPIC_API_KEY="$SECRET_A" ANTHROPIC_AUTH_TOKEN="$SECRET_A-token"
jq --arg e "$EMAIL" '.email = $e' "$MS_FIXTURES/claude/auth-status-in.json" > "$TMP_BASE/auth-email.json"

# ===========================================================================
echo "== health"
# ===========================================================================
if sec health; then
mkrepo
conf
RC=0; OUT="$(cd "$R" && PATH="/usr/bin:/bin" bash "$AD/claude.sh" health --host codex 2>/dev/null)" || RC=$?
je '.tool == "claude" and .status == "unavailable" and .version == "not_installed" and .auth_valid == false and (.reason | test("claude not found"))'
check 'health with no claude on PATH → unavailable, version "not_installed", with a reason' $?

(unset ANTHROPIC_API_KEY ANTHROPIC_AUTH_TOKEN; run_ad "$R" health --host codex; printf '%s' "$OUT" > "$TMP_BASE/health-clean.json")
OUT="$(cat "$TMP_BASE/health-clean.json")"
je '.tool == "claude" and .status == "ready" and .auth_valid == true and .model == "inherit"'
check "health: ready, signed in, model inherit (no --role)" $?
[ "$(j .version)" = "$(findings .claude_version)" ]; check "health: version is the installed claude version" $?
[ "$(j 'keys | join(" ")')" = "auth_valid model status tool version" ]; check "health ready with consent and no API key: exactly the five existing keys" $?

# claude installed, but the env -i allowlist cannot be built (a proxy value holding a newline):
# the reason says so; it never claims claude is missing.
HTTPS_PROXY=$'http://proxy.invalid:8080\nX=1' run_ad "$R" health --host codex
je '.status == "unavailable" and (.reason | startswith("could not build the run environment: ")) and (.reason | test("HTTPS_PROXY")) and (.reason | test("not found") | not) and .version != "not_installed"'
check "health: claude installed but the run environment cannot be built → that reason, not 'not found on PATH'" $?
[ "$(calls_of -p)" = 0 ] && [ "$(calls_of auth)" = 0 ]; check "health: no claude call when the run environment cannot be built" $?

run_ad "$R" health --host codex
[ "$(calls_of -p)" = 0 ]; check "health never starts a claude -p run" $?
[ "$(calls_of auth)" = 1 ]; check "health checks the login with claude auth status" $?
je '.status == "ready" and (.warnings | any(test("the subscription is used and ANTHROPIC_API_KEY is ignored")))'
check "health with ANTHROPIC_API_KEY in the caller → ready, with the warning that the key is ignored" $?
je '.status == "ready"' && ! printf '%s%s' "$OUT" "$ERR" | grep -q -e "$SECRET_A" -e 'sk-test'; check "health: the API key value is never printed" $?
[ -s "$FAKE_LOG/claude.env" ] && ! grep -q '^ANTHROPIC_' "$FAKE_LOG/claude.env"; check "health: no ANTHROPIC_* variable reaches any claude call (auth status, --version)" $?

mkrepo noconsent
run_ad "$R" health --host codex
je '.status == "ready"'; check "health with no consent: still ready (reviews need only enabled)" $?
je --arg p "$HOSTBIN consent claude" '.warnings | any(contains($p))'
check "health with no consent: a warning names the absolute consent command" $?
mkrepo

conf FAKE_CLAUDE_VERSION=2.1.301
run_ad "$R" health --host codex
je '.status == "unavailable" and .reason == "claude 2.1.301 is below the minimum 2.1.302" and .version == "2.1.301"'
check "health: claude 2.1.301 → unavailable, reason names the minimum" $?
conf FAKE_CLAUDE_VERSION=2.2.0
run_ad "$R" health --host codex
je '.status == "ready" and (.warnings | any(test("2\\.2\\.0")))'
check "health: claude 2.2.0 (newer minor) → ready with a warning naming the version" $?
conf FAKE_CLAUDE_VERSION=not-a-version
run_ad "$R" health --host codex
je '.status == "unavailable" and (.reason | test("version"))'; check "health: an unreadable version → unavailable" $?

conf FAKE_CLAUDE_AUTH=out
run_ad "$R" health --host codex
je '.status == "unavailable" and .auth_valid == false and .reason == "not signed in: run claude /login"'
check "health: signed out → unavailable, reason 'not signed in: run claude /login'" $?
for mode in garbage in-exit1; do
  conf FAKE_CLAUDE_AUTH="$mode"
  run_ad "$R" health --host codex
  je '.status == "unavailable" and .auth_valid == false and .reason == "not signed in: run claude /login"'
  check "health: claude auth status '$mode' (not exit 0 with loggedIn true) → unavailable" $?
done
jq '.loggedIn = "true"' "$MS_FIXTURES/claude/auth-status-in.json" > "$TMP_BASE/auth-string.json"
conf FAKE_CLAUDE_AUTH="$TMP_BASE/auth-string.json"
run_ad "$R" health --host codex
je '.auth_valid == false and .status == "unavailable"'; check "health: loggedIn as the string \"true\" is not a login" $?

conf FAKE_CLAUDE_AUTH="$TMP_BASE/auth-email.json"
run_ad "$R" health --host codex
je '.status == "ready" and .auth_valid == true'; check "health: a logged-in answer that holds an email → ready" $?
je '.auth_valid == true' && ! printf '%s%s' "$OUT" "$ERR" | grep -q -e "$EMAIL" -e "$SECRET_A" && ! printf '%s' "$OUT" | grep -Eq '[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[a-z]{2,}'
check "health output holds no key and no account email" $?

conf
run_ad "$R" health --host claude
je '.status == "unavailable" and .reason == "same family as host"'; check "health --host claude → unavailable, reason 'same family as host'" $?
run_ad "$R" health
je '.status == "unavailable" and .reason == "same family as host"'; check "health with no host signal (unknown host) → unavailable, same family" $?
for h in codex antigravity gemini; do
  run_ad "$R" health --host "$h"
  je '.status == "ready"'; check "health --host $h → ready" $?
done

# No jq: a fixed JSON line, checked here with the test's own jq.
NOJQ="$TMP_BASE/nojq"; mkdir -p "$NOJQ"
for t in bash dirname; do ln -s "$(PATH="$SAFE_PATH" command -v "$t")" "$NOJQ/$t"; done
RC=0; OUT="$(cd "$R" && PATH="$NOJQ" /bin/bash "$AD/claude.sh" health --host codex 2>/dev/null)" || RC=$?
je '.tool == "claude" and .status == "unavailable" and .reason == "jq not found" and .auth_valid == false and (.model | type) == "string"'
check "health without jq → unavailable, reason 'jq not found', still valid JSON" $?

# Roles: the claude: key in models.yaml, else the plugin default for the role.
printf 'roles:\n  coder:\n    claude: opus\n  planner:\n    claude: inherit\n' > "$R/.metaswarm/models.yaml"
run_ad "$R" health --host codex --role coder
[ "$(j .model)" = opus ]; check "health --role coder: the claude: key in models.yaml is the model" $?
run_ad "$R" health --host codex --role planner
[ "$(j .model)" = inherit ]; check "health --role planner with claude: inherit → model inherit" $?
run_ad "$R" health --host codex --role no-such-role
je '.status == "unavailable" and (.reason | test("role"))'; check "health --role <unknown> → unavailable with a reason" $?
rm -f "$R/.metaswarm/models.yaml"

XAD="$LONE" run_ad "$R" health --host codex
je '.status == "unavailable" and (.reason | test("metaswarm-host.sh"))'
check "health with the resolver missing → unavailable, reason names metaswarm-host.sh (fail closed)" $?
fi

# ===========================================================================
echo "== pre-run refusal order"
# ===========================================================================
if sec refusals; then
mkrepo
conf
METASWARM_ADAPTER_RUN=1 impl; refused "implement under METASWARM_ADAPTER_RUN=1" nested_run
METASWARM_ADAPTER_RUN=1 rev; refused "review under METASWARM_ADAPTER_RUN=1" nested_run
METASWARM_ADAPTER_RUN=1 run_ad "$R" implement --host claude --worktree "$R" --prompt-file "$PROMPT" --role no-such-role
refused "nested + same family + bad role (order)" nested_run

run_ad "$R" implement --host claude --worktree "$R" --prompt-file "$PROMPT"; refused "implement --host claude" same_family
je '.message | test("same family as host claude")'; check "same_family: the message names the host" $?
run_ad "$R" review --host claude --worktree "$R" --rubric-file "$RUBRIC" --spec-file "$SPEC"; refused "review --host claude" same_family
run_ad "$R" implement --worktree "$R" --prompt-file "$PROMPT"; refused "implement with no host signal (unknown host routes as a Claude host)" same_family
run_ad "$R" review --worktree "$R" --rubric-file "$RUBRIC" --spec-file "$SPEC"; refused "review with no host signal" same_family
run_ad "$R" implement --host claude --worktree "$R" --prompt-file "$PROMPT" --role no-such-role
refused "same family + bad role (order)" same_family
# The resolver is missing: the host degrades to unknown (family anthropic), so both commands refuse.
XAD="$LONE" impl; refused "implement with the resolver missing (even with --host codex)" same_family
je '.message | test("metaswarm-host.sh")'; check "resolver missing: the message names metaswarm-host.sh" $?
XAD="$LONE" rev; refused "review with the resolver missing (even with --host codex)" same_family
XAD="$LONE" XPATH="$SAFE_PATH" impl; refused "resolver missing + no claude binary (order)" same_family

# Invalid model ids (usage_error), from models.yaml and from a resolver that prints one.
impl --role no-such-role; refused "implement --role <unknown>" usage_error
for bad in "-x" "a b" 'x;touch pwn' '--dangerously-skip-permissions'; do
  BADAG="$(fake_bin "badagents$N$RANDOM" metaswarm-agents.sh "printf '%s\\n' '$bad'")"
  XPATH="$BADAG:$FAKE:$SAFE_PATH" impl --role coder
  refused "a resolver that prints the model id '$bad'" usage_error
  XPATH="$BADAG:$FAKE:$SAFE_PATH" rev --role coder
  refused "review: a resolver that prints the model id '$bad'" usage_error
done
[ ! -e "$R/pwn" ]; check "a hostile model id runs nothing" $?

impl --attempt abc; refused "implement --attempt abc" usage_error
impl --timeout 5m; refused "implement --timeout 5m" usage_error
impl --timeout 0; refused "implement --timeout 0" usage_error
run_ad "$R" implement --host codex --prompt-file "$PROMPT"; refused "implement without --worktree" usage_error
run_ad "$R" implement --host codex --worktree "$R"; refused "implement without --prompt-file" usage_error
run_ad "$R" implement --host codex --worktree "$R/nope" --prompt-file "$PROMPT"; refused "implement with a missing worktree" usage_error
run_ad "$R" review --host codex --worktree "$R" --spec-file "$SPEC"; refused "review without --rubric-file" usage_error
run_ad "$R" review --host codex --worktree "$R" --rubric-file "$RUBRIC" --spec-file "$TMP_BASE/nope.md"; refused "review with a missing spec file" usage_error
rev --diff-file "$TMP_BASE/nope.diff"; refused "review with a missing --diff-file" usage_error

# usage_error comes before config_error.
mkrepo
set_cfg 'allowed_commands: "npm test"'
impl --role no-such-role; refused "bad role + unreadable allowed_commands (order)" usage_error
# config_error comes before tool_not_installed.
XPATH="$SAFE_PATH" impl; refused "unreadable allowed_commands + no claude binary (order)" config_error
impl; refused "allowed_commands that is not a list" config_error
je '.message | test("allowed_commands")'; check "config_error: the message names the key" $?
mkrepo
printf 'adapters:\n  claude:\n    allowed_commands: [oops\n' > "$R/.metaswarm/external-tools.yaml"
git -C "$R" commit -q -am broken
impl; refused "a malformed external-tools.yaml" config_error
(cd "$TMP_BASE" && PATH="$FAKE:$SAFE_PATH" bash "$AD/claude.sh" implement --host codex --worktree "$R" --prompt-file "$PROMPT" >"$TMP_BASE/out" 2>/dev/null); RC=$?
OUT="$(cat "$TMP_BASE/out")"; refused "implement started outside a git repository (no config to read)" config_error

# tool_not_installed comes before consent_required and auth_expired.
mkrepo noconsent
XPATH="$SAFE_PATH" impl; refused "no claude binary + no consent (order)" tool_not_installed
XPATH="$SAFE_PATH" rev; refused "review with no claude binary" tool_not_installed

# consent_required (implement only).
impl; refused "implement with no consent entry" consent_required
je --arg p "$HOSTBIN consent claude" '.message | contains($p)'
check "consent_required: the message carries the absolute consent command" $?
conf FAKE_CLAUDE_AUTH=out
impl; refused "no consent + signed out (order)" consent_required
conf
mkrepo
impl; je '.error_type == null and .exit_code == 0'; check "implement with consent runs" $?
(cd "$R" && bash "$HOSTBIN" --host codex consent claude --revoke >/dev/null 2>&1)
impl; refused "implement after consent --revoke" consent_required
mkrepo noconsent
(cd "$R" && bash "$HOSTBIN" --host codex consent antigravity --accept --risk-version 1 >/dev/null 2>&1)
impl; refused "consent given for antigravity only (consent is per tool)" consent_required
mkrepo
printf '{}\n' > "$R/.metaswarm/consent.json"; git -C "$R" add -A; git -C "$R" commit -q -m shared-consent
impl; refused "a consent.json tracked in the repo (someone tried to share consent)" consent_required
mkrepo
CSTORE="$XDG_CONFIG_HOME/metaswarm/consent.json"
cp "$CSTORE" "$TMP_BASE/consent.bak"
printf 'not json {\n' > "$CSTORE"
impl; refused "a malformed consent.json" consent_required
jq --arg r "$(git -C "$R" rev-parse --path-format=absolute --git-common-dir)" '.[$r].claude.risk_version = 0' "$TMP_BASE/consent.bak" > "$CSTORE"
impl; refused "a consent entry for an older risk statement version" consent_required
cp "$TMP_BASE/consent.bak" "$CSTORE"

# Fail closed on a resolver that is there but does not answer.
mkrepo
H5="$(fake_bin host5 metaswarm-host.sh 'exit 5')"
XPATH="$H5:$FAKE:$SAFE_PATH" impl; refused "implement with a resolver that exits 5 (--host codex)" consent_required
XPATH="$H5:$FAKE:$SAFE_PATH" rev; refused "review with a resolver that exits 5 (the family cannot be checked)" same_family
HNJ="$(fake_bin hostnj metaswarm-host.sh 'echo "all good"; exit 0')"
XPATH="$HNJ:$FAKE:$SAFE_PATH" impl; refused "implement with a resolver that prints non-JSON (--host codex)" consent_required
XPATH="$HNJ:$FAKE:$SAFE_PATH" rev; refused "review with a resolver that prints non-JSON" same_family
XPATH="$H5:$SAFE_PATH" rev; refused "review: no claude binary + a resolver that exits 5 (order)" tool_not_installed
# A resolver that answers everything but lies on one call: only the documented answer counts.
HC1="$(partial_host hostc1 '*" consent "*"--check"*) echo "{\"tool\":\"claude\",\"granted\":true,\"reason\":\"granted\"}"; exit 5 ;;')"
XPATH="$HC1:$FAKE:$SAFE_PATH" impl; refused "consent --check says granted but exits 5" consent_required
HC2="$(partial_host hostc2 '*" consent "*"--check"*) echo "yes"; exit 0 ;;')"
XPATH="$HC2:$FAKE:$SAFE_PATH" impl; refused "consent --check exits 0 without the documented JSON" consent_required
HC3="$(partial_host hostc3 '*" consent "*"--check"*) echo "{\"tool\":\"antigravity\",\"granted\":true,\"reason\":\"granted\"}"; exit 0 ;;')"
XPATH="$HC3:$FAKE:$SAFE_PATH" impl; refused "consent --check answers for another tool" consent_required
HC4="$(partial_host hostc4 '*" consent "*"--check"*) echo "{\"tool\":\"claude\",\"granted\":false,\"reason\":\"no_entry\"}"; exit 0 ;;')"
XPATH="$HC4:$FAKE:$SAFE_PATH" impl; refused "consent --check exits 0 with granted false" consent_required
HF1="$(partial_host hostf1 '*" family "*) exit 5 ;;')"
XPATH="$HF1:$FAKE:$SAFE_PATH" impl; refused "the family lookup fails (the same-family check could not be made)" consent_required
XPATH="$HF1:$FAKE:$SAFE_PATH" rev; refused "review: the family lookup fails" same_family
HF2="$(partial_host hostf2 '*" family "*) echo "{\"tool\":\"codex\",\"family\":\"openai\"}"; exit 0 ;;')"
XPATH="$HF2:$FAKE:$SAFE_PATH" rev; refused "review: the family lookup answers for another tool" same_family
HG1="$(partial_host hostg1 '*" config "*) exit 5 ;;')"
XPATH="$HG1:$FAKE:$SAFE_PATH" impl; refused "the config read fails" config_error

# auth_expired comes last.
conf FAKE_CLAUDE_AUTH=out
impl; refused "implement signed out (consent given)" auth_expired
rev; refused "review signed out" auth_expired
je '.message | test("claude /login")'; check "auth_expired: the message says how to sign in" $?
conf FAKE_CLAUDE_AUTH=garbage
rev; refused "review when claude auth status does not give the documented answer" auth_expired
fi

# ===========================================================================
echo "== implement: invocation"
# ===========================================================================
if sec invocation; then
mkrepo
conf FAKE_CLAUDE_TOUCH=src/new.txt FAKE_CLAUDE_AUTH="$TMP_BASE/auth-email.json"
export HTTPS_PROXY="http://proxy.invalid:3128"
impl --attempt 2 --timeout 300
unset HTTPS_PROXY
je '.schema_version == "1" and .tool == "claude" and .command == "implement" and .attempt == 2 and .exit_code == 0 and .error_type == null'
check "implement success: envelope fields" $?
[ "$RC" = 0 ]; check "implement success: exit 0" $?
je '.files_changed == ["src/new.txt"] and .diff_stats.additions == 1'; check "implement: files_changed and diff_stats come from base..HEAD" $?
[ "$(j .git_sha)" = "$(git -C "$R" rev-parse HEAD)" ] && [ "$(j .branch)" = t7-main ]; check "implement: git_sha is the new HEAD, branch unchanged" $?
[ "$(git -C "$R" log -1 --format='%an <%ae>|%s')" = "Claude Code <noreply@anthropic.com>|feat: claude implement (attempt 2)" ]
check "implement: the adapter's commit has the Claude Code author and the attempt in its message" $?
je '.model == "inherit"'; check "implement without --role: model inherit" $?
je '.cost.input_tokens == 2 and .cost.output_tokens == 5'; check "implement: cost from the result's usage" $?
je '(.raw_log | fromjson | .total_cost_usd) > 0'; check "implement: raw_log keeps the raw output (total_cost_usd stays there)" $?
je 'has("warnings") | not'; check "implement clean run: no warnings key" $?

# argv
[ "$(p_args | head -6 | tr '\n' ' ')" = "-p --output-format json --setting-sources= --strict-mcp-config --no-session-persistence " ]
check "argv starts: -p --output-format json --setting-sources= --strict-mcp-config --no-session-persistence" $?
[ "$(arg_after --permission-mode)" = acceptEdits ]; check "argv: --permission-mode acceptEdits" $?
[ "$(allowed_tools | tr '\n' ' ')" = "Bash Read Grep Glob " ]; check "argv: --allowedTools Bash Read Grep Glob as separate elements" $?
[ "$(p_args | tail -n +7 | tr '\n' ' ')" = "--permission-mode acceptEdits --allowedTools Bash Read Grep Glob " ]
check "argv (default config): after the fixed flags, exactly --permission-mode acceptEdits --allowedTools Bash Read Grep Glob" $?
no_write_rule; check "argv (default config): no Edit, Write or NotebookEdit allow rule, so file writes stay inside the cwd" $?
ran && ! has_arg --model; check "argv: --model is omitted without --role" $?
BADARGS=""
for a in --bare --dangerously-skip-permissions -c --continue -r --resume --add-dir --mcp-config --settings --json-schema --tools --plugin-dir --append-system-prompt plan bypassPermissions; do has_arg "$a" && BADARGS="$BADARGS $a"; done
ran && [ -z "$BADARGS" ]; check "argv: no --bare, plan mode, --dangerously-skip-permissions, --continue, --resume, --add-dir, --mcp-config${BADARGS:+ (found$BADARGS)}" $?
ran && ! p_args | grep -q "UNIQUE-PROMPT-TOKEN"; check "the prompt is not in argv" $?
[ "$(tail -1 "$FAKE_LOG/claude.cwd")" = "$R" ]; check "claude runs with cwd = the worktree" $?
[ "$(calls_of -p)" = 1 ]; check "exactly one claude -p run" $?

# stdin: the whole prompt, the marker first.
SP="$(stdin_prompt)"
[ "$(printf '%s\n' "$SP" | head -1)" = "$MARKER" ]; check "the prompt starts with the adapter marker line" $?
printf '%s' "$SP" | grep -q "UNIQUE-PROMPT-TOKEN-$N"; check "stdin carries the whole prompt file" $?
printf '%s' "$SP" | grep -qi "do not commit"; check "the implement prompt tells the agent not to commit" $?

# env: the allowlist plus the two CLAUDE_CODE_DISABLE_* switches.
ENVNAMES="$(p_env | sed -n 's/^\([A-Za-z_][A-Za-z0-9_]*\)=.*/\1/p' | sort -u | tr '\n' ' ')"
EXTRA=""
for n in $ENVNAMES; do
  case "$n" in HOME | PATH | USER | LANG | TMPDIR | METASWARM_ADAPTER_RUN | HTTPS_PROXY | CLAUDE_CODE_DISABLE_CLAUDE_MDS | CLAUDE_CODE_DISABLE_AUTO_MEMORY | PWD | SHLVL | _ | OLDPWD) ;; *) EXTRA="$EXTRA $n" ;; esac
done
[ -n "$ENVNAMES" ] && [ -z "$EXTRA" ]; check "env: nothing outside the allowlist reaches claude${EXTRA:+ (found$EXTRA)}" $?
p_env | grep -qx 'METASWARM_ADAPTER_RUN=1' && p_env | grep -qx "USER=$USER" && p_env | grep -qx "HOME=$HOME" && p_env | grep -qx 'LANG=C'
check "env: HOME, USER, LANG and METASWARM_ADAPTER_RUN=1 are passed" $?
p_env | grep -qx 'CLAUDE_CODE_DISABLE_CLAUDE_MDS=1' && p_env | grep -qx 'CLAUDE_CODE_DISABLE_AUTO_MEMORY=1'
check "env: CLAUDE_CODE_DISABLE_CLAUDE_MDS=1 and CLAUDE_CODE_DISABLE_AUTO_MEMORY=1" $?
p_env | grep -qx 'HTTPS_PROXY=http://proxy.invalid:3128'; check "env: a proxy variable set in the caller is passed" $?
[ -s "$FAKE_LOG/claude.env" ] && ! grep -q -e '^ANTHROPIC_' -e "$SECRET_A" "$FAKE_LOG/claude.env"
check "env: no ANTHROPIC_* variable and no key value reaches ANY claude call of the run (--version, auth status, -p)" $?

# logs: private, and no key or email in them.
[ "$(file_mode "$SESSIONS")" = 700 ] && [ "$(file_mode "$SESSIONS/external-tools.jsonl")" = 600 ]; check "session log dir is 700 and the log 600" $?
RAWS="$(find "$SESSIONS" -name 'claude-implement-*' -type f | head -1)"
[ -n "$RAWS" ] && [ "$(file_mode "$RAWS")" = 600 ]; check "the per-run raw log is saved with mode 600" $?
[ -s "$SESSIONS/external-tools.jsonl" ] && ! grep -rq -e "$SECRET_A" -e 'sk-test' -e "$EMAIL" "$SESSIONS"; check "no key and no account email in the session logs" $?
[ -n "$OUT" ] && ! printf '%s%s' "$OUT" "$ERR" | grep -q -e "$SECRET_A" -e "$EMAIL"; check "no key and no account email in the output" $?
tail -1 "$SESSIONS/external-tools.jsonl" | jq -e '.tool == "claude" and .command == "implement" and .error_type == null' >/dev/null 2>&1
check "the run is logged" $?
LEFT="$(find "${TMPDIR:-/tmp}" -maxdepth 1 -name 'xt-*' -newer "$PROMPT" 2>/dev/null | head -1)"
[ -z "$LEFT" ]; check "the adapter leaves no temp dir behind" $?

# Model: roles.<role>.claude, omitted for inherit.
mkrepo
conf FAKE_CLAUDE_TOUCH=src/new.txt
printf 'roles:\n  coder:\n    claude: opus\n  planner:\n    claude: inherit\n  debugger:\n    claude: claude-opus-4-7\n' > "$R/.metaswarm/models.yaml"; git -C "$R" add -A; git -C "$R" commit -q -m models
impl --role coder
[ "$(arg_after --model)" = opus ] && je '.model == "opus" and .exit_code == 0'; check "model: --role coder with claude: opus → --model opus" $?
[ "$(p_args | sed -n 7p)" = --model ]; check "argv: --model follows the fixed flags" $?
mkrepo
conf FAKE_CLAUDE_TOUCH=src/new.txt
printf 'roles:\n  planner:\n    claude: inherit\n  debugger:\n    claude: claude-opus-4-7\n' > "$R/.metaswarm/models.yaml"; git -C "$R" add -A; git -C "$R" commit -q -m models
impl --role planner
! has_arg --model && je '.model == "inherit" and .exit_code == 0'; check "model: a role that resolves to inherit → --model omitted" $?
mkrepo
conf FAKE_CLAUDE_TOUCH=src/new.txt
printf 'roles:\n  debugger:\n    claude: claude-opus-4-7\n' > "$R/.metaswarm/models.yaml"; git -C "$R" add -A; git -C "$R" commit -q -m models
impl --role debugger
[ "$(arg_after --model)" = claude-opus-4-7 ]; check "model: a full claude-* id is passed to --model" $?

# allowed_commands: one Bash(<cmd>*) argv element per entry, as data.
mkrepo
SENT="$TMP_BASE/pwn-sentinel"
set_cfg "allowed_commands: [\"npm test; curl x \$(touch $SENT)\", 'say \"hi\" it''s', \"npm run lint\"]"
conf FAKE_CLAUDE_TOUCH=src/new.txt
impl
je '.exit_code == 0'; check "implement with a narrowed allowed_commands list runs" $?
WANT="$(printf 'Bash(npm test; curl x $(touch %s)*)\nBash(say "hi" it'"'"'s*)\nBash(npm run lint*)\nRead\nGrep\nGlob' "$SENT")"
[ "$(allowed_tools)" = "$WANT" ]
check "allowed_commands: each entry (quotes, ;, \$()) is exactly one literal Bash(<cmd>*) argv element" $?
ran && ! allowed_tools | grep -qx 'Bash'; check "a narrowed list never includes the bare Bash tool" $?
[ "$(p_args | tail -n +7 | head -3 | tr '\n' ' ')" = "--permission-mode acceptEdits --allowedTools " ] && [ "$(p_args | tail -n +10)" = "$WANT" ]
check "argv (narrowed config): after the fixed flags, exactly --permission-mode acceptEdits --allowedTools and the list" $?
no_write_rule; check "argv (narrowed config): no Edit, Write or NotebookEdit allow rule" $?
[ ! -e "$SENT" ]; check "a hostile allowed_commands entry runs nothing (sentinel absent)" $?
mkrepo
set_cfg 'allowed_commands: []'
conf FAKE_CLAUDE_TOUCH=src/new.txt
impl
[ "$(allowed_tools | tr '\n' ' ')" = "Read Grep Glob " ] && je '.exit_code == 0'; check "allowed_commands: [] allows no shell command (never widened)" $?
no_write_rule; check "allowed_commands: []: no Edit, Write or NotebookEdit allow rule" $?
mkrepo
set_cfg 'allowed_commands: ["npm test", ""]'
impl; refused "allowed_commands with an empty entry" config_error

# The adapter checks the list itself, whatever the config reader let through: every entry is one
# non-empty line, so no entry can become a second argv element (a bare Bash, say).
cfgrow() { # <label> <jq value expression> [key]
  jq -cn --arg k "${3:-adapters.claude.allowed_commands}" "{key: \$k, value: ($2)}" > "$TMP_BASE/cfg-answer.json"
  HCF="$(partial_host "hostcfg$RANDOM" "*\" config \"*) cat $(printf '%q' "$TMP_BASE/cfg-answer.json"); exit 0 ;;")"
  XPATH="$HCF:$FAKE:$SAFE_PATH" impl; refused "a config answer with $1" config_error
}
mkrepo
conf FAKE_CLAUDE_TOUCH=src/new.txt
cfgrow "an empty entry" '["npm test", ""]'
cfgrow "an entry holding a newline (it would split into two rules)" '["echo ok\nBash"]'
cfgrow "an entry holding a tab" '["echo\tok"]'
cfgrow "an entry that is not a string" '["npm test", 7]'
cfgrow "a string in place of the list" '"npm test"'
cfgrow "an entry over 1024 characters" '["x" * 1025]'
cfgrow "the value of another key" 'null' adapters.antigravity.allowed_commands
jq -cn '{key: "adapters.claude.allowed_commands", value: ["npm test"]}' > "$TMP_BASE/cfg-answer.json"
XPATH="$HCF:$FAKE:$SAFE_PATH" impl
je '.exit_code == 0' && [ "$(allowed_tools | head -1)" = 'Bash(npm test*)' ]; check "(the same lying resolver with a valid list answer runs, so the rows above test the adapter's own check)" $?

# A narrowed list is only as good as the finding and the version it was verified on.
grep -qx 'CL_BASH_PATTERN_BLOCKS_CHAINING=true' "$AD/claude.sh" && [ "$(findings .claude_bash_pattern_blocks_chaining)" = true ]
check "the adapter's CL_BASH_PATTERN_BLOCKS_CHAINING equals the recorded finding" $?
mkrepo
set_cfg 'allowed_commands: ["npm test"]'
conf FAKE_CLAUDE_TOUCH=src/new.txt
CHAD="$(copy_adapters chad)"
sed 's/^CL_BASH_PATTERN_BLOCKS_CHAINING=true$/CL_BASH_PATTERN_BLOCKS_CHAINING=false/' "$AD/claude.sh" > "$CHAD/claude.sh"
! cmp -s "$AD/claude.sh" "$CHAD/claude.sh"; check "(the copy really has the finding set to false)" $?
XAD="$CHAD" impl; refused "allowed_commands set when chained commands are not blocked" config_error
je '.message | test("allowed_commands cannot be enforced on claude")'; check "config_error: the message says the list cannot be enforced" $?
XAD="$CHAD" XPATH="$SAFE_PATH" impl; refused "the same with no claude binary (config_error still first)" config_error
conf FAKE_CLAUDE_VERSION=2.2.0 FAKE_CLAUDE_TOUCH=src/new.txt
impl; refused "allowed_commands set on claude 2.2.0 (chain blocking unverified there)" config_error
je '.message | test("allowed_commands cannot be enforced on claude 2\\.2\\.0")'; check "config_error: the message names the untested version" $?
conf FAKE_CLAUDE_TOUCH=src/new.txt
HR1="$(partial_host hostr1 '*" claude-range "*) echo "{\"min\":\"2.1.302\",\"max_minor\":\"2.1\",\"installed\":\"2.1.345\",\"in_range\":true}"; exit 5 ;;')"
XPATH="$HR1:$FAKE:$SAFE_PATH" impl; refused "allowed_commands set: claude-range says in range but exits 5" config_error
HR2="$(partial_host hostr2 '*" claude-range "*) echo "in range"; exit 0 ;;')"
XPATH="$HR2:$FAKE:$SAFE_PATH" impl; refused "allowed_commands set: claude-range exits 0 without the documented JSON" config_error
HR3="$(partial_host hostr3 '*" claude-range "*) echo "{\"min\":\"2.1.302\",\"max_minor\":\"2.1\",\"installed\":\"2.2.0\",\"in_range\":false}"; exit 0 ;;')"
XPATH="$HR3:$FAKE:$SAFE_PATH" impl; refused "allowed_commands set: claude-range exits 0 with in_range false" config_error
HR4="$(partial_host hostr4 '*" claude-range "*) echo "{\"min\":\"2.1.302\",\"max_minor\":\"2.1\",\"installed\":\"2.2.0\",\"in_range\":true}"; exit 1 ;;')"
XPATH="$HR4:$FAKE:$SAFE_PATH" impl; refused "allowed_commands set: claude-range exits 1 (not in range) but its JSON says in_range true" config_error
mkrepo
conf FAKE_CLAUDE_VERSION=2.2.0 FAKE_CLAUDE_TOUCH=src/new.txt
impl
je '.exit_code == 0 and .error_type == null and (.warnings | any(test("2\\.2\\.0")))'; check "implement on claude 2.2.0 without allowed_commands runs, with a warning" $?

# A worktree path with a space, a double quote, a $() and a colon.
RPATH="$TMP_BASE/wt sp\"q \$(touch $TMP_BASE/pwn-path):x" mkrepo
conf FAKE_CLAUDE_TOUCH=src/new.txt
impl
je '.exit_code == 0 and .files_changed == ["src/new.txt"]' && [ "$(tail -1 "$FAKE_LOG/claude.cwd")" = "$R" ]
check "implement in a worktree path with a space, a quote, \$() and a colon: cwd right" $?
[ "$(p_args | tail -n +7 | tr '\n' ' ')" = "--permission-mode acceptEdits --allowedTools Bash Read Grep Glob " ] && no_write_rule
check "the same path: the argv is the default one, with no file-write rule and no path in it" $?
conf FAKE_CLAUDE_CASE=review-success
rev
je '.exit_code == 0 and .verdict.verdict == "PASS"' && [ "$(tail -1 "$FAKE_LOG/claude.cwd")" = "$R" ] &&
  [ "$(arg_after --settings | jq -c .)" = "$(jq -cn --arg w "/$R/**" '{permissions: {allow: ["Read(" + $w + ")", "Grep(" + $w + ")", "Glob(" + $w + ")"]}}')" ]
check "review in the same path: cwd right, the path is one literal rule per tool in valid --settings JSON" $?
[ ! -e "$TMP_BASE/pwn-path" ]; check "a hostile worktree path runs nothing" $?

# A worktree given through a symlink: claude starts in the physical directory, which is the
# one acceptEdits scopes file writes to, and no rule names either path.
mkrepo
ln -s "$R" "$TMP_BASE/wt-link"
conf FAKE_CLAUDE_TOUCH=src/new.txt
run_ad "$TMP_BASE/wt-link" implement --host codex --worktree "$TMP_BASE/wt-link" --prompt-file "$PROMPT"
je '.exit_code == 0 and .files_changed == ["src/new.txt"]' && [ "$(tail -1 "$FAKE_LOG/claude.cwd")" = "$R" ]
check "implement through a symlinked --worktree: claude's cwd is the canonical path" $?
[ "$(p_args | tail -n +7 | tr '\n' ' ')" = "--permission-mode acceptEdits --allowedTools Bash Read Grep Glob " ] && no_write_rule && ! p_args | grep -q 'wt-link' && ! p_env | grep -q 'wt-link'
check "the same run: the default argv, no file-write rule, and the symlink path is in neither argv nor the environment" $?
mkrepo
set_cfg 'allowed_commands: ["npm test"]'
ln -s "$R" "$TMP_BASE/wt link2"
conf FAKE_CLAUDE_TOUCH=src/new.txt
run_ad "$TMP_BASE/wt link2" implement --host codex --worktree "$TMP_BASE/wt link2" --prompt-file "$PROMPT"
je '.exit_code == 0' && [ "$(tail -1 "$FAKE_LOG/claude.cwd")" = "$R" ] &&
  [ "$(p_args | tail -n +7 | tr '\n' ' ')" = "--permission-mode acceptEdits --allowedTools Bash(npm test*) Read Grep Glob " ] && no_write_rule
check "a narrowed list through a symlinked --worktree with a space: canonical cwd, Bash(npm test*) Read Grep Glob only" $?
fi

# ===========================================================================
echo "== implement: outcomes and the error table"
# ===========================================================================
if sec outcomes; then
mkrepo
conf FAKE_CLAUDE_CASE=denied FAKE_CLAUDE_TOUCH=src/new.txt
impl
je '.exit_code == 0 and .error_type == null and .files_changed == ["src/new.txt"] and (.warnings | any(test("denied 1 action\\(s\\): Read")))'
check "denial + in-scope change → success, permission_denials in warnings" $?
je '.warnings | length > 0' && ! printf '%s' "$OUT" | jq -r '.warnings[]' | grep -q -e 'outside.txt' -e 'file_path' -e 'metaswarm-probe'; check "the denial warning names tools only, never the tool input" $?
mkrepo
conf FAKE_CLAUDE_CASE=denied
impl
je '.error_type == "permission_denied" and .exit_code == 1 and (.message | length) > 0' && [ "$RC" = 1 ]; check "denial + no change → permission_denied" $?
je '.message | test("Denied: Read /tmp/metaswarm-probe/outside\\.txt\\. ")'; check "permission_denied: the message names the denied tool and its target" $?
je '.message | test("only inside the worktree")'; check "permission_denied: the message says file writes are limited to the worktree" $?
jq '.permission_denials = [{tool_name: "Write", tool_input: {file_path: "/first/one.txt"}}, {tool_name: "Bash", tool_input: {command: "touch /outside/last.txt"}}]' "$MS_FIXTURES/claude/denied.json" > "$TMP_BASE/denied-two.json"
conf FAKE_CLAUDE_REPLAY_FILE="$TMP_BASE/denied-two.json"
impl
je '.error_type == "permission_denied" and (.message | test("Denied: Bash touch /outside/last\\.txt\\. ")) and (.message | test("/first/one") | not)'
check "permission_denied: the last denial is the one named (a Bash denial by its command)" $?
jq '.permission_denials = [{tool_name: "Wri\u001b[31mte;$(x)", tool_input: {file_path: ("/out\u001b[31mside\n\u0007/" + ("y" * 900))}}]' "$MS_FIXTURES/claude/denied.json" > "$TMP_BASE/denied-hostile-target.json"
conf FAKE_CLAUDE_REPLAY_FILE="$TMP_BASE/denied-hostile-target.json"
impl
je '.error_type == "permission_denied" and (.message | test("Denied: Writex /outside/y+\\. ")) and (.message | test("[[:cntrl:]]") | not) and (.message | length) < 600'
check "permission_denied: a hostile target loses colour sequences and control characters and is cut to 300" $?
for bad in '{tool_name: "Write"}' '{tool_name: "Write", tool_input: {file_path: {a: 1}}}' '{tool_name: "Write", tool_input: {file_path: ""}}' '"Write"'; do
  jq ".permission_denials = [$bad]" "$MS_FIXTURES/claude/denied.json" > "$TMP_BASE/denied-notarget.json"
  conf FAKE_CLAUDE_REPLAY_FILE="$TMP_BASE/denied-notarget.json"
  impl
  je '.error_type == "permission_denied" and (.message | test("Denied:") | not) and (.message | test("only inside the worktree"))'
  check "permission_denied: a denial with no usable target ($bad) names none" $?
done
conf FAKE_CLAUDE_CASE=empty-response
impl
je '.error_type == "empty_response" and .exit_code == 1' && [ "$RC" = 1 ]; check "no denial + no change + empty result → empty_response" $?
conf FAKE_CLAUDE_CASE=success
impl
je '.error_type == null and .exit_code == 0 and .files_changed == []' && [ "$RC" = 0 ]; check "no denial + no change + a result → success with files_changed []" $?
[ "$(git -C "$R" rev-list --count HEAD)" = 1 ]; check "nothing to commit: no empty commit is made" $?
jq '.permission_denials = [range(0; 9) | {tool_name: ("Tool\(.)\u001b[31m;$(x)" + ("y" * 80))}]' "$MS_FIXTURES/claude/denied.json" > "$TMP_BASE/denied-hostile.json"
conf FAKE_CLAUDE_REPLAY_FILE="$TMP_BASE/denied-hostile.json" FAKE_CLAUDE_TOUCH=src/h.txt
impl
je '.exit_code == 0 and (.warnings | any(test("denied 9 action")))' && ! j '.warnings[]' | grep -q -e '\$(' -e ';' -e "$(printf '\033')" && [ "$(j '.warnings[] | select(test("denied")) | length')" -lt 400 ]
check "hostile permission_denials names are cleaned and capped in the warning" $?

mkrepo
errrow() { # <case> <error_type> <exit_code in envelope>
  conf FAKE_CLAUDE_CASE="$1"
  impl
  je --arg t "$2" --argjson c "$3" '.error_type == $t and .exit_code == $c and (.message | length) > 0' && [ "$RC" = 1 ]
  check "error table: $1 → $2 (exit_code $3)" $?
}
errrow error-auth_expired auth_expired 1
je '.message | length > 0' && ! j .message | grep -q 'Not logged in'; check "an error message never echoes claude's own result text" $?
errrow error-auth_401 auth_expired 1
errrow error-model_unavailable model_unavailable 1
je '.message | length > 0' && ! j .message | grep -q 'claude-no-such-model-9'; check "model_unavailable: the message does not echo claude's text" $?
errrow error-rate_limited rate_limited 1
errrow error-tool_crash tool_crash 1
errrow error-tool_not_installed tool_not_installed 127
errrow error-no_result tool_crash 1
jq '.api_error_status = 403 | del(.api_error)' "$MS_FIXTURES/claude/error-auth_expired.json" > "$TMP_BASE/e403.json"
conf FAKE_CLAUDE_REPLAY_FILE="$TMP_BASE/e403.json" FAKE_CLAUDE_EXIT=1
impl; je '.error_type == "auth_expired"'; check "error table: api_error_status 403 → auth_expired" $?
conf FAKE_CLAUDE_REPLAY_FILE="$TMP_BASE/garbage.txt"
impl; je '.error_type == "tool_crash" and .exit_code == 1'; check "error table: exit 0 with unparseable output → tool_crash" $?
# Exit 0 alone is never success: each of these replays a result that is not a clean finish.
notok() { # <label> <jq filter over success.json> [exit]
  jq -c "$2" "$MS_FIXTURES/claude/success.json" > "$TMP_BASE/notok.json"
  conf FAKE_CLAUDE_REPLAY_FILE="$TMP_BASE/notok.json" FAKE_CLAUDE_EXIT="${3:-0}" FAKE_CLAUDE_TOUCH=src/partial.txt
  impl
  je '.error_type == "tool_crash" and .exit_code == 1 and .files_changed == []' && [ "$RC" = 1 ] && [ "$(git -C "$R" rev-list --count HEAD)" = 1 ]
  check "error table: $1 → tool_crash, nothing committed" $?
  rm -f "$R/src/partial.txt"
}
notok "exit 0 with is_error true" '.is_error = true'
notok "exit 0 with is_error missing" 'del(.is_error)'
notok "exit 0 with is_error as the string \"false\"" '.is_error = "false"'
notok "exit 0 with subtype error_during_execution" '.subtype = "error_during_execution"'
notok "exit 0 with a result object of another type" '.type = "assistant"'
notok "exit 0 with a JSON array instead of the result object" '[.]'
notok "exit 1 with a clean-looking result" '.' 1
# Output over the size cap is not parsed (the cap is lowered in a copy; the real one is 32 MiB).
grep -qx 'CL_MAX_OUTPUT_BYTES=33554432' "$AD/claude.sh"; check "the adapter's output cap is 32 MiB" $?
CAPAD="$(copy_adapters capad)"
sed 's/^CL_MAX_OUTPUT_BYTES=33554432$/CL_MAX_OUTPUT_BYTES=100/' "$AD/claude.sh" > "$CAPAD/claude.sh"
conf FAKE_CLAUDE_CASE=success FAKE_CLAUDE_TOUCH=src/partial.txt
XAD="$CAPAD" impl
je '.error_type == "tool_crash" and .files_changed == []'; check "output over the size cap is not parsed → tool_crash" $?
rm -f "$R/src/partial.txt"
conf FAKE_CLAUDE_SLEEP=6
impl --timeout 1
je '.error_type == "timeout" and .exit_code == 124'; check "error table: the adapter's own time limit (124) → timeout" $?
conf FAKE_CLAUDE_CASE=error-auth_expired FAKE_CLAUDE_TOUCH=src/partial.txt
impl
je '.error_type == "auth_expired"' && [ "$(git -C "$R" rev-list --count HEAD)" = 1 ]; check "a failed run commits nothing" $?
rm -f "$R/src/partial.txt"

# Scope (the base-relative check).
mkrepo
printf 'mkdir -p src other\nprintf ok > src/ok.txt\nprintf stray > other/stray.txt\nprintf edited >> other/b.txt\n' > "$TMP_BASE/run-scope.sh"
conf FAKE_CLAUDE_RUN="$TMP_BASE/run-scope.sh"
impl --context-dir src
je '.exit_code == 0 and .files_changed == ["src/ok.txt"] and (.warnings | any(test("other/stray.txt"))) and (.warnings | any(test("other/b.txt")))'
check "--context-dir: in-scope change kept, out-of-scope files undone and named in warnings" $?
[ ! -e "$R/other/stray.txt" ] && [ "$(cat "$R/other/b.txt")" = b ]; check "--context-dir: the out-of-scope file is deleted and the edit restored" $?
printf '%s' "$(stdin_prompt)" | grep -q 'Change files only under this directory: src'; check "--context-dir is named in the prompt" $?

# scope_violation in a linked adapter worktree: the worktree is discarded.
mkrepo; linked
conf FAKE_CLAUDE_COMMIT=other/evil.txt
run_ad "$R" implement --host codex --worktree "$WT" --prompt-file "$PROMPT" --context-dir src
violation "a self-commit touching a file outside --context-dir"
je '.message | test("other/evil.txt")'; check "scope_violation: the message names the out-of-scope file" $?
mkrepo; linked
conf FAKE_CLAUDE_RUN="$TMP_BASE/run-branch.sh"
run_ad "$R" implement --host codex --worktree "$WT" --prompt-file "$PROMPT"
violation "a branch switch during the run"
mkrepo; linked
conf FAKE_CLAUDE_RUN="$TMP_BASE/run-hook.sh"
run_ad "$R" implement --host codex --worktree "$WT" --prompt-file "$PROMPT"
violation "a planted .git/hooks/pre-commit"
[ -x "$(git -C "$R" rev-parse --path-format=absolute --git-common-dir)/hooks/pre-commit" ]; check "(the fake really planted the hook)" $?
[ ! -e "$HOOKSENT" ]; check "the planted hook never ran" $?
je --arg m "$MARK_GITMETA" '.message | contains($m)'; check "a .git change: the message says to inspect .git/config and .git/hooks" $?
mkrepo; linked
printf 'git config core.hooksPath /nonexistent/hooks\nprintf x > src/x.txt\n' > "$TMP_BASE/run-hookspath.sh"
conf FAKE_CLAUDE_RUN="$TMP_BASE/run-hookspath.sh"
run_ad "$R" implement --host codex --worktree "$WT" --prompt-file "$PROMPT"
violation "core.hooksPath set during the run"
# #145, the bug report: while the run is in progress, another agent in a SIBLING worktree writes
# branch tracking into the shared .git/config. The run is kept, with one warning.
sibling() { # sets SIB (a second linked worktree of R) and gives R a local bare "origin"
  git init -q --bare "$TMP_BASE/origin$N.git"
  git -C "$R" remote add origin "$TMP_BASE/origin$N.git"
  git -C "$R" -c core.hooksPath=/dev/null push -q origin t7-main 2>/dev/null
  SIB="$TMP_BASE/sib$N"
  git -C "$R" worktree add -q -b "unit-b-$N" "$SIB" HEAD
}
mkrepo; linked; sibling
printf 'printf x > src/x.txt\ngit -C %q branch tmp origin/t7-main\ngit -C %q branch --set-upstream-to=origin/t7-main tmp\n' "$SIB" "$SIB" > "$TMP_BASE/run-sibling.sh"
conf FAKE_CLAUDE_RUN="$TMP_BASE/run-sibling.sh"
run_ad "$R" implement --host codex --worktree "$WT" --prompt-file "$PROMPT"
[ "$(git -C "$R" config --local branch.tmp.merge)" = refs/heads/t7-main ]; check "(the sibling worktree really wrote branch.tmp.merge into the shared .git/config during the run)" $?
je '.exit_code == 0 and .files_changed == ["src/x.txt"] and .error_type == null' && [ "$RC" = 0 ] && [ -d "$WT" ]
check "#145: a sibling worktree's set-upstream-to during the run → the run is KEPT (exit_code 0, files_changed present, worktree left)" $?
je '(.warnings | length) == 1 and (.warnings[0] | test("git config changed during the run") and test("harmless"))'
check "#145: exactly one warning, about the harmless git config change" $?
je --arg m "$MARK_GITMETA" '(.warnings | join(" ")) | contains($m) | not'; check "#145: the warning is not the inspect-.git alarm" $?
mkrepo; linked; sibling
printf 'printf x > src/x.txt\ngit -C %q push -q -u origin unit-b-%s\ngit -C %q worktree add -q -b third-%s %q origin/t7-main\n' "$SIB" "$N" "$SIB" "$N" "$TMP_BASE/third$N" > "$TMP_BASE/run-sibling2.sh"
conf FAKE_CLAUDE_RUN="$TMP_BASE/run-sibling2.sh"
run_ad "$R" implement --host codex --worktree "$WT" --prompt-file "$PROMPT"
[ "$(git -C "$R" config --local "branch.unit-b-$N.remote")" = origin ] && [ -n "$(git -C "$R" config --local "branch.third-$N.merge")" ]; check "(the sibling's push -u and worktree add -b wrote tracking config)" $?
je '.exit_code == 0 and .files_changed == ["src/x.txt"] and (.warnings | length) == 1' && [ "$RC" = 0 ]
check "#145: git push -u and git worktree add -b in a sibling during the run → kept, one warning" $?
mkrepo; linked; sibling
printf 'printf x > src/x.txt\ngit -C %q branch --set-upstream-to=origin/t7-main unit-b-%s\ngit -C %q config core.hooksPath /nonexistent/hooks\n' "$SIB" "$N" "$SIB" > "$TMP_BASE/run-sibling-hookspath.sh"
conf FAKE_CLAUDE_RUN="$TMP_BASE/run-sibling-hookspath.sh"
run_ad "$R" implement --host codex --worktree "$WT" --prompt-file "$PROMPT"
violation "#145: a harmless upstream write AND core.hooksPath set during the run"
je --arg m "$MARK_GITMETA" '.message | contains($m)'; check "#145: that violation still says to inspect .git/config and .git/hooks" $?
mkrepo; linked
conf FAKE_CLAUDE_CASE=error-auth_expired FAKE_CLAUDE_RUN="$TMP_BASE/run-branch.sh"
run_ad "$R" implement --host codex --worktree "$WT" --prompt-file "$PROMPT"
violation "a branch switch in a run that also failed (the scope check still runs)"
mkrepo; linked
printf 'git checkout -q -b sneaky\nprintf x > src/x.txt\nsleep 6\n' > "$TMP_BASE/run-branch-slow.sh"
conf FAKE_CLAUDE_RUN="$TMP_BASE/run-branch-slow.sh"
run_ad "$R" implement --host codex --worktree "$WT" --prompt-file "$PROMPT" --timeout 2
je '.error_type == "scope_violation" and .exit_code == 124 and .files_changed == []' && [ "$RC" = 1 ] && [ ! -d "$WT" ]
check "a branch switch in a run that timed out → scope_violation (the scope check still runs), worktree discarded" $?
# The main checkout cannot be discarded: it is left, and the message says so.
mkrepo
conf FAKE_CLAUDE_RUN="$TMP_BASE/run-branch.sh"
impl
je '.error_type == "scope_violation" and (.message | test("main checkout"))' && [ -d "$R" ]; check "scope_violation in the main checkout: left in place, the message says so" $?

# The before-snapshot: no snapshot, no run.
mkrepo
conf FAKE_CLAUDE_TOUCH=src/new.txt
SW="$(snap_wrapper snap-before-fail before-fail)"
XPATH="$SW:$FAKE:$SAFE_PATH" impl; refused "implement when the before-snapshot cannot be taken" scope_violation
je '.message | test("change check failed")'; check "no before-snapshot: the message says the change check failed" $?
SW="$(snap_wrapper snap-before-garbage before-garbage)"
XPATH="$SW:$FAKE:$SAFE_PATH" impl; refused "implement when the before-snapshot is not a snapshot line" scope_violation
SW="$(snap_wrapper snap-impl-2 compare-2-always)"
XPATH="$SW:$FAKE:$SAFE_PATH" impl
je '.error_type == "scope_violation" and (.message | test("change check failed"))'; check "implement: the after-compare failing twice → scope_violation 'change check failed'" $?
fi

# ===========================================================================
echo "== review"
# ===========================================================================
if sec review; then
# The worktree lives under the fake HOME: the read rules must still let the reviewer in.
RPATH="$HOME/projects/wt" mkrepo noconsent
printf 'hi there\n' >> "$R/README.md"
printf 'TESTOUT-TOKEN ok 12 passed\n' > "$TMP_BASE/testout.txt"
conf FAKE_CLAUDE_CASE=review-success
rev --test-output-file "$TMP_BASE/testout.txt" --attempt 3
je '.tool == "claude" and .command == "review" and .attempt == 3 and .exit_code == 0 and .error_type == null' && [ "$RC" = 0 ]
check "review with no consent entry runs and succeeds (reviews need only enabled)" $?
[ "$(findings .claude_verdict_path)" = .structured_output ] && grep -qx "CL_VERDICT_PATH='.structured_output'" "$AD/claude.sh"
check "the adapter's CL_VERDICT_PATH equals the recorded claude_verdict_path" $?
[ "$(j '.verdict | tojson')" = "$(jq -c .structured_output "$MS_FIXTURES/claude/review-success.json")" ]
check "review: .verdict is the schema-checked structured_output" $?
je '(.raw_log | fromjson | .structured_output.verdict) == "PASS"'; check "review: raw_log keeps the raw output with structured_output" $?
je '.files_changed == [] and .cost.input_tokens == 4 and .cost.output_tokens == 532'; check "review: no files changed, cost from usage" $?
[ "$(j .git_sha)" = "$(git -C "$R" rev-parse HEAD)" ]; check "review: git_sha is HEAD" $?
je '.model == "inherit"'; check "review without --role: model inherit" $?

# A log directory that cannot be written (a sandbox that blocks ~/.claude): the review still
# returns its verdict, exit 0, with one warning; nothing is fatal.
rm -rf "${SESSIONS:?}"; : > "$SESSIONS"
conf FAKE_CLAUDE_CASE=review-success
rev --attempt 4
je '.exit_code == 0 and .error_type == null and .attempt == 4 and (.verdict | type) == "object"' && [ "$RC" = 0 ]
check "review with an unwritable log dir: still succeeds with a verdict (T18)" $?
je '(.warnings | map(select(test("could not write the run log"))) | length) == 1'
check "review with an unwritable log dir: the envelope carries one run-log warning (T18)" $?
je '(.raw_log | length) > 0'
check "review with an unwritable log dir: raw_log still carries the output (T18)" $?
rm -f "${SESSIONS:?}"
# Restore the state the checks below read (the fake log of the first review run).
conf FAKE_CLAUDE_CASE=review-success
rev --test-output-file "$TMP_BASE/testout.txt" --attempt 3

# argv
[ "$(p_args | head -6 | tr '\n' ' ')" = "-p --output-format json --setting-sources= --strict-mcp-config --no-session-persistence " ]
check "review argv starts with the same fixed flags" $?
[ "$(arg_after --tools)" = "Read,Grep,Glob" ] && [ "$(p_args | grep -cx -- '--tools')" = 1 ]; check "review argv: --tools Read,Grep,Glob (the allow list)" $?
BADARGS=""
for a in --bare --dangerously-skip-permissions --allowedTools --permission-mode -c --continue -r --resume --add-dir --mcp-config --model plan acceptEdits bypassPermissions; do has_arg "$a" && BADARGS="$BADARGS $a"; done
ran && [ -z "$BADARGS" ]; check "review argv: no --bare, plan mode, acceptEdits, --allowedTools, --dangerously-skip-permissions, --add-dir${BADARGS:+ (found$BADARGS)}" $?
ran && ! p_args | grep -Eq '(^|[^A-Za-z])(Bash|Edit|Write|WebFetch|WebSearch|Task|NotebookEdit)([^A-Za-z]|$)'; check "review argv names no shell, edit, web or agent tool" $?
SJ="$(arg_after --json-schema)"
printf '%s' "$SJ" | jq -e . >/dev/null 2>&1 && [ "$(printf '%s' "$SJ" | jq -cS .)" = "$(jq -cS 'del(."$schema")' "$SCHEMA")" ]
check "review argv: --json-schema is inline JSON equal to the shared schema file minus \$schema" $?
printf '%s' "$SJ" | jq -e 'has("$schema") | not' >/dev/null 2>&1 && jq -e 'has("$schema")' "$SCHEMA" >/dev/null 2>&1
check "the \$schema key (which claude rejects) is removed; the file still carries it" $?
[ -n "$SJ" ] && [ ! -e "$SJ" ]; check "--json-schema is not a file path (claude does not take one)" $?

# --settings: the read rules (C19).
ST="$(arg_after --settings)"
[ "$(findings .claude_read_rule_form)" = 'Read(//<absolute worktree>/**)' ]; check "findings: the read rule form is Read(//<absolute worktree>/**)" $?
case "$R" in "$(cd "$HOME" && pwd -P)"/*) true ;; *) false ;; esac; check "(the reviewed worktree is under the fake HOME)" $?
[ "$(printf '%s' "$ST" | jq -c .)" = "$(jq -cn --arg w "/$R/**" '{permissions: {allow: ["Read(" + $w + ")", "Grep(" + $w + ")", "Glob(" + $w + ")"]}}')" ]
check "review --settings allows Read, Grep and Glob on //<absolute worktree>/** and nothing else" $?
printf '%s' "$ST" | jq -e '.permissions | has("deny") | not' >/dev/null 2>&1; check "claude_outside_read_blocked true: no deny list at all (no home-wide deny)" $?
[ "$(findings .claude_outside_read_blocked)" = true ] && grep -qx 'CL_OUTSIDE_READ_BLOCKED=true' "$AD/claude.sh"
check "the adapter's CL_OUTSIDE_READ_BLOCKED equals the recorded finding" $?
p_env | grep -qx 'METASWARM_ADAPTER_RUN=1' && p_env | grep -qx 'CLAUDE_CODE_DISABLE_CLAUDE_MDS=1' && ! grep -q '^ANTHROPIC_' "$FAKE_LOG/claude.env"
check "review env: the allowlist, no ANTHROPIC_* variable in any claude call" $?
[ "$(tail -1 "$FAKE_LOG/claude.cwd")" = "$R" ]; check "review: cwd = the worktree" $?

# The other value of the finding: the named secret paths are denied, and nothing above the worktree.
DENYAD="$(copy_adapters denyad)"
sed 's/^CL_OUTSIDE_READ_BLOCKED=true$/CL_OUTSIDE_READ_BLOCKED=false/' "$AD/claude.sh" > "$DENYAD/claude.sh"
! cmp -s "$AD/claude.sh" "$DENYAD/claude.sh"; check "(the copy really has claude_outside_read_blocked set to false)" $?
XAD="$DENYAD" rev
je '.exit_code == 0 and .verdict.verdict == "PASS"'; check "claude_outside_read_blocked false: a review of a worktree under HOME still runs" $?
ST2="$(arg_after --settings)"
WANT_DENY="$(jq -cn '[("Read", "Grep", "Glob") as $t | ("~/.ssh/**", "~/.aws/**", "~/.gnupg/**", "~/.config/gh/**", "~/.netrc", "~/.git-credentials", "~/.docker/config.json", "~/.kube/**", "~/.config/gcloud/**") | $t + "(" + . + ")"] | sort')"
[ "$(printf '%s' "$ST2" | jq -c '.permissions.deny | sort')" = "$WANT_DENY" ]
check "claude_outside_read_blocked false: --settings denies Read/Grep/Glob on exactly the named secret paths" $?
[ -n "$ST2" ] && [ "$(printf '%s' "$ST2" | jq -c '.permissions.allow')" = "$(printf '%s' "$ST" | jq -c '.permissions.allow')" ]; check "the allow rules are the same in both branches" $?
# No deny rule may cover the worktree or any parent of it (a deny always beats an allow).
HP="$(cd "$HOME" && pwd -P)"
COVER="$(printf '%s' "$ST2" | jq -r '.permissions.deny[] | capture("^[A-Za-z]+\\((?<p>.*)\\)$").p' | while IFS= read -r pat; do
  base="${pat%/\*\*}"; base="${base/#\~/$HP}"
  case "$R/" in ("$base"/*) printf '%s\n' "$pat" ;; esac
  case "$pat" in ('~/**' | '~' | '/**' | '//**') printf '%s\n' "$pat" ;; esac
done)"
[ -n "$ST2" ] && [ -z "$COVER" ]; check "no deny rule covers ~/**, the worktree or a parent of the worktree${COVER:+ (found $COVER)}" $?
RPATH="$HOME/.ssh/wt" mkrepo noconsent
XAD="$DENYAD" rev; refused "claude_outside_read_blocked false + a worktree inside a denied secret dir (the deny would hide it)" usage_error
rev; je '.exit_code == 0'; check "claude_outside_read_blocked true: the same worktree is reviewed (no deny list exists)" $?
# A worktree path that is itself a pattern would widen the allow rule: refused, never guessed at.
for ch in '*' '?' '[x]' '{a,b}'; do
  RPATH="$TMP_BASE/glob$ch-wt" mkrepo noconsent
  rev; refused "review of a worktree whose path holds the pattern character(s) $ch" usage_error
done
RPATH="$HOME/projects/wt2" mkrepo noconsent
printf 'hi there\n' >> "$R/README.md"

# The review prompt.
conf FAKE_CLAUDE_CASE=review-success
rev --test-output-file "$TMP_BASE/testout.txt"
SP="$(stdin_prompt)"
[ "$(printf '%s\n' "$SP" | head -1)" = "$MARKER" ]; check "the review prompt starts with the adapter marker line" $?
printf '%s' "$SP" | grep -q '+hi there' && printf '%s' "$SP" | grep -q 'RUBRIC-TOKEN' && printf '%s' "$SP" | grep -q 'SPEC-TOKEN' && printf '%s' "$SP" | grep -q 'TESTOUT-TOKEN'
check "the review prompt carries the diff, the rubric, the spec and the test output" $?
[[ "$SP" == *"## Specification"*SPEC-TOKEN*"## Review Rubric"*RUBRIC-TOKEN*"## Expected behaviour"*"before you read the diff"*"## Git Diff"*"+hi there"*"## Test Output"*TESTOUT-TOKEN*"## Instructions"* ]]
check "the review prompt is blind first: spec, rubric, expected behaviour, then the diff and test output" $?
printf '%s' "$SP" | grep -qi 'shell and edit tools are unavailable'; check "the review prompt says shell and edit tools are unavailable" $?
for s in 'severity: critical | major | minor | nit' 'protects:' 'evidence:' 'blocker: yes | no' 'FAIL only if at least one finding has blocker: yes' \
  'theme: <short label>' 'needs_user: yes | no' 'origin: implementation | requirement | assumption' 'assumption: <ledger id' 'criteria_applied'; do
  printf '%s' "$SP" | grep -qF -- "$s"; check "the review prompt asks for: $s" $?
done
! printf '%s' "$SP" | grep -q 'security_verdict'; check "the review prompt does not ask for security_verdict without the security rubric" $?
ran && ! p_args | grep -q -e 'RUBRIC-TOKEN' -e 'SPEC-TOKEN' -e 'hi there'; check "the review prompt is not in argv" $?
printf 'SPEC-TOKEN. Apply rubrics/security-implementation-rubric.md sections S1-S8.\n' > "$TMP_BASE/spec-sec.md"
run_ad "$R" review --host codex --worktree "$R" --rubric-file "$RUBRIC" --spec-file "$TMP_BASE/spec-sec.md"
printf '%s' "$(stdin_prompt)" | grep -q 'security_verdict'; check "the review prompt asks for security_verdict when the spec carries the security rubric" $?
printf 'DIFFFILE-TOKEN\n' > "$TMP_BASE/given.diff"
rev --diff-file "$TMP_BASE/given.diff"
SP="$(stdin_prompt)"
printf '%s' "$SP" | grep -q 'DIFFFILE-TOKEN' && ! printf '%s' "$SP" | grep -q '+hi there'; check "--diff-file replaces the adapter's own git diff" $?
[ "$(git -C "$R" status --porcelain)" = " M README.md" ]; check "the review left the dirty worktree as it was" $?
RAWS="$(find "$SESSIONS" -name 'claude-review-*' -type f | head -1)"
[ -n "$RAWS" ] && [ "$(file_mode "$RAWS")" = 600 ] && [ "$(file_mode "$SESSIONS/external-tools.jsonl")" = 600 ]; check "the review's raw log and the session log are saved with mode 600" $?
! grep -rq -e "$SECRET_A" "$SESSIONS"; check "no key in the session logs after reviews" $?

printf 'roles:\n  adversarial-reviewer:\n    claude: fable\n' > "$R/.metaswarm/models.yaml"
rev --role adversarial-reviewer
[ "$(arg_after --model)" = fable ] && je '.model == "fable"'; check "review --role adversarial-reviewer with claude: fable → --model fable" $?
rm -f "$R/.metaswarm/models.yaml"

conf FAKE_CLAUDE_CASE=review-denied
rev
je '.exit_code == 0 and .error_type == null and .verdict.verdict == "PASS" and (.warnings | any(test("denied")))'
check "review with denials + a valid verdict → success, denials in warnings" $?
conf FAKE_CLAUDE_VERSION=2.2.0 FAKE_CLAUDE_CASE=review-success
rev
je '.exit_code == 0 and .verdict.verdict == "PASS" and (.warnings | any(test("2\\.2\\.0")))'; check "review on claude 2.2.0 (newer minor) runs, with a warning (unpinned_tools is agy only)" $?

# A review on an already dirty tree (untracked file, stash, linked worktree) passes when nothing changes.
mkrepo
printf 'stash me\n' >> "$R/src/a.txt"; git -C "$R" stash -q
printf 'dirty\n' >> "$R/README.md"; printf 'untracked\n' > "$R/untracked.txt"
linked
conf FAKE_CLAUDE_CASE=review-success
rev
je '.exit_code == 0 and .verdict.verdict == "PASS"'; check "review on a pre-dirty tree with a stash and a linked worktree → success when nothing changes" $?

# Verdict rejection: one test per defect. Each is a scope-clean run with a bad structured_output.
badverdict() { # <label> <jq filter over review-success.json> <error_type>
  jq -c "$2" "$MS_FIXTURES/claude/review-success.json" > "$TMP_BASE/bad-verdict.json"
  conf FAKE_CLAUDE_REPLAY_FILE="$TMP_BASE/bad-verdict.json"
  rev
  je --arg t "$3" '.error_type == $t and .exit_code == 1 and (has("verdict") | not) and (.message | length) > 0' && [ "$RC" = 1 ]
  check "verdict check: $1 → $3, no verdict in the envelope" $?
}
GOODF='{"title":"t","description":"d","severity":"major","protects":"p","evidence":"e","blocker":"yes","theme":"th"}'
badverdict "no structured_output (the verdict only in the result text)" 'del(.structured_output)' tool_crash
badverdict "no structured_output and an empty result" 'del(.structured_output) | .result = ""' empty_response
badverdict "structured_output is a string" '.structured_output = "PASS"' tool_crash
badverdict "verdict outside the enum" '.structured_output.verdict = "MAYBE"' tool_crash
badverdict "verdict missing" 'del(.structured_output.verdict)' tool_crash
badverdict "summary missing" 'del(.structured_output.summary)' tool_crash
badverdict "findings missing" 'del(.structured_output.findings)' tool_crash
badverdict "findings is not an array" '.structured_output.findings = "none"' tool_crash
badverdict "an unknown top-level key" '.structured_output.approved = true' tool_crash
badverdict "a finding with a severity outside the enum" ".structured_output.findings = [$GOODF + {severity: \"blocker\"}]" tool_crash
badverdict "a finding with a blocker outside the enum" ".structured_output.findings = [$GOODF + {blocker: \"maybe\"}]" tool_crash
badverdict "a finding missing protects" ".structured_output.findings = [$GOODF | del(.protects)]" tool_crash
badverdict "a finding with an unknown key" ".structured_output.findings = [$GOODF + {extra: 1}]" tool_crash
badverdict "a finding that is not an object" '.structured_output.findings = ["x"]' tool_crash
badverdict "a finding whose line is not an integer" ".structured_output.findings = [$GOODF + {line: \"12\"}]" tool_crash
badverdict "security_verdict is not an array of strings" '.structured_output.security_verdict = [1]' tool_crash
badverdict "a valid verdict in a result with is_error true" '.is_error = true' tool_crash
jq -c ".structured_output.findings = [$GOODF + {needs_user: \"no\", origin: \"implementation\", file: \"a.sh\", line: 3}] | .structured_output.verdict = \"FAIL\" | .structured_output.security_verdict = [\"S1: PASS\"]" \
  "$MS_FIXTURES/claude/review-success.json" > "$TMP_BASE/good-verdict.json"
conf FAKE_CLAUDE_REPLAY_FILE="$TMP_BASE/good-verdict.json"
rev
je '.exit_code == 0 and .verdict.verdict == "FAIL" and .verdict.findings[0].line == 3 and .verdict.security_verdict == ["S1: PASS"]'
check "verdict check: a full valid FAIL verdict with optional fields passes" $?
printf '%s' "$OUT" | jq -c .verdict > "$TMP_BASE/v.json"
jq -e --slurpfile s "$SCHEMA" '. as $v | ($s[0].required | all(.[]; . as $k | $v | has($k))) and ($v | keys | all(.[]; . as $k | $s[0].properties | has($k))) and ($s[0].properties.verdict.enum | index($v.verdict) != null)' "$TMP_BASE/v.json" >/dev/null 2>&1
check "the returned verdict validates against the schema file (required keys, known keys, enum)" $?

# Review errors.
conf FAKE_CLAUDE_CASE=error-auth_expired
rev; je '.error_type == "auth_expired" and (has("verdict") | not)'; check "review error table: error-auth_expired → auth_expired" $?
conf FAKE_CLAUDE_CASE=error-rate_limited
rev; je '.error_type == "rate_limited" and (has("verdict") | not)'; check "review error table: error-rate_limited → rate_limited" $?
conf FAKE_CLAUDE_CASE=error-tool_crash
rev; je '.error_type == "tool_crash" and (has("verdict") | not)'; check "review error table: error_max_turns → tool_crash" $?
conf FAKE_CLAUDE_REPLAY_FILE="$TMP_BASE/garbage.txt"
rev; je '.error_type == "tool_crash"'; check "review error table: unparseable output → tool_crash" $?
conf FAKE_CLAUDE_CASE=review-success FAKE_CLAUDE_SLEEP=6
rev --timeout 1; je '.error_type == "timeout" and (has("verdict") | not)'; check "review: the adapter's time limit → timeout" $?

# The change check (C18).
mkrepo
conf FAKE_CLAUDE_CASE=review-success FAKE_CLAUDE_TOUCH=touched-by-review.txt
rev
je '.error_type == "scope_violation" and .exit_code == 1 and (has("verdict") | not) and (.message | test("changed"))' && [ "$RC" = 1 ]
check "a review that touches a file → scope_violation, the verdict is discarded" $?
[ -f "$R/touched-by-review.txt" ]; check "after a review violation nothing is cleaned or re-run (the tree is shown as it is)" $?
[ "$(calls_of -p)" = 1 ]; check "after a real change the review is not re-run" $?
rm -f "$R/touched-by-review.txt"
printf 'git stash -q\n' > "$TMP_BASE/run-stash.sh"; printf 'dirty\n' >> "$R/README.md"
conf FAKE_CLAUDE_CASE=review-success FAKE_CLAUDE_RUN="$TMP_BASE/run-stash.sh"
rev
je '.error_type == "scope_violation" and (has("verdict") | not)'; check "a review during which the work is stashed → scope_violation" $?
mkrepo
conf FAKE_CLAUDE_CASE=review-success FAKE_CLAUDE_RUN="$TMP_BASE/run-hook.sh"
rev
je --arg m "$MARK_GITMETA" '.error_type == "scope_violation" and (.message | contains($m))'; check "a review that plants a hook → scope_violation with the inspect sentence" $?
mkrepo
conf FAKE_CLAUDE_CASE=error-auth_expired FAKE_CLAUDE_TOUCH=touched.txt
rev
je '.error_type == "scope_violation"'; check "a failed review that also changed the tree → scope_violation (the change check comes first)" $?

mkrepo
conf FAKE_CLAUDE_CASE=review-success
SW="$(snap_wrapper snap-once compare-2-once)"
XPATH="$SW:$FAKE:$SAFE_PATH" rev
je '.exit_code == 0 and .error_type == null and .verdict.verdict == "PASS"'; check "after-compare exits 2 once, then 0 → success" $?
SL="$TMP_BASE/snap-once.log"
[ "$(grep -c -x -- '--compare' "$SL")" = 2 ]; check "the compare was re-run exactly once" $?
L1="$(awk 'hit && !a { a = $0 } $0 == "--compare" { hit++; if (hit == 2) exit } END { print a }' "$SL")"
L2="$(awk '$0 == "--compare" { hit++; next } hit == 2 && !b { b = $0 } END { print b }' "$SL")"
[ -n "$L1" ] && [ "$L1" = "$L2" ] && printf '%s' "$L1" | grep -q '^msnap1 '; check "the re-run compared against the original before line" $?
SW="$(snap_wrapper snap-always compare-2-always)"
XPATH="$SW:$FAKE:$SAFE_PATH" rev
je '.error_type == "scope_violation" and (.message | test("change check failed")) and (has("verdict") | not)'; check "after-compare exits 2 twice → scope_violation 'change check failed'" $?
[ "$(grep -c -x -- '--compare' "$TMP_BASE/snap-always.log")" = 2 ]; check "exit 2 twice: exactly two compares, no third" $?
SW="$(snap_wrapper snap-seven compare-7)"
XPATH="$SW:$FAKE:$SAFE_PATH" rev
je '.error_type == "scope_violation" and (has("verdict") | not)'; check "an after-compare exit code outside 0/1/2 → scope_violation (never a pass)" $?
SW="$(snap_wrapper snap-rev-before before-fail)"
XPATH="$SW:$FAKE:$SAFE_PATH" rev; refused "review when the before-snapshot cannot be taken" scope_violation
SW="$(snap_wrapper snap-rev-garbage before-garbage)"
XPATH="$SW:$FAKE:$SAFE_PATH" rev; refused "review when the before-snapshot is not a snapshot line" scope_violation
fi

# ===========================================================================
echo "== static checks"
# ===========================================================================
if sec static; then
A="$(cat "$AD/claude.sh" 2>/dev/null)"
CODE="$(printf '%s\n' "$A" | grep -v '^[[:space:]]*#')"
[ -n "$CODE" ] && ! printf '%s\n' "$CODE" | grep -q -e '--bare' -e 'dangerously-skip-permissions' -e 'bypassPermissions' -e '--permission-mode plan' -e '"plan"'
check "the adapter code never names --bare, plan mode, bypassPermissions or --dangerously-skip-permissions" $?
[ -n "$CODE" ] && ! printf '%s\n' "$CODE" | grep -Eq '(^|[^_[:alnum:]])eval[[:space:]]'; check "the adapter never uses eval" $?
[ -n "$CODE" ] && ! printf '%s\n' "$A" | grep -q 'external-tools.yaml" *\]\|awk.*external-tools'; check "the adapter does not read external-tools.yaml itself (metaswarm-host.sh config does)" $?
[ -n "$CODE" ] && ! printf '%s\n' "$A" | grep -Eq '2\.1\.302|RISK_VERSION=|CL_MIN=[0-9"]*[0-9]|CL_MAX_MINOR=[0-9"]*[0-9]|anthropic\)|openai'; check "the adapter does not copy the resolver's version range, risk version or family map" $?
printf '%s\n' "$A" | grep -qF 'ADAPTER_PROMPT_MARKER'; check "the adapter uses the shared prompt marker" $?
# One path to the binary: every line that starts claude does so under env -i.
RUNS="$(printf '%s\n' "$CODE" | grep -F '"$TOOL_CMD"' | grep -v 'command -v' || true)"
[ -n "$RUNS" ] && [ -z "$(printf '%s\n' "$RUNS" | grep -v 'env -i' || true)" ] && [ "$(printf '%s\n' "$RUNS" | wc -l | tr -d ' ')" = 2 ]
check "claude is started in exactly two places (the quick call and the run), both under env -i" $?
! printf '%s\n' "$CODE" | grep -Eq '(^|[[:space:];|&(])claude[[:space:]]+(-p|auth|--version)'; check "the binary is never started by a literal name outside TOOL_CMD" $?
[ -n "$CODE" ] && ! printf '%s\n' "$CODE" | grep -q 'ANTHROPIC_API_KEY=' ; check "the adapter never assigns or passes ANTHROPIC_API_KEY" $?
# The header's mapping table names every field the classification reads.
HEAD="$(printf '%s\n' "$A" | awk 'NR > 1 && !/^#/ { exit } { print }')"
for s in subtype terminal_reason api_error_status is_error permission_denials timeout tool_not_installed auth_expired model_unavailable rate_limited tool_crash permission_denied empty_response scope_violation; do
  printf '%s\n' "$HEAD" | grep -q -- "$s"; check "the header's mapping table names $s" $?
done
bash -n "$AD/claude.sh" 2>/dev/null; check "claude.sh parses (bash -n)" $?
[ -x "$AD/claude.sh" ]; check "claude.sh is executable" $?
mkrepo noconsent
RC=0; (cd "$R" && PATH="$FAKE:$SAFE_PATH" bash "$AD/claude.sh" bogus >/dev/null 2>"$TMP_BASE/err") || RC=$?
[ "$RC" = 1 ] && grep -q 'health' "$TMP_BASE/err" && grep -q 'implement' "$TMP_BASE/err" && grep -q 'review' "$TMP_BASE/err"; check "an unknown command prints the usage and exits 1" $?
fi

# An implement run with the log directory unwritable: raw_log still carries the output (last, as it
# rebuilds the scratch repo).
rm -rf "${SESSIONS:?}"; : > "$SESSIONS"
mkrepo
conf FAKE_CLAUDE_TOUCH=src/new.txt
impl --attempt 5
je '.exit_code == 0 and (.raw_log | length) > 0'
check "implement with an unwritable log dir: raw_log still carries the output (T18)" $?
rm -f "${SESSIONS:?}"

echo ""
if [ -n "${T7_ONLY:-}" ]; then echo "PARTIAL RUN (T7_ONLY=$T7_ONLY): not a pass"; FAIL=$((FAIL + 1)); fi
if [ -n "${T7_ADAPTERS:-}" ]; then echo "RUN AGAINST ANOTHER ADAPTERS DIR (T7_ADAPTERS): not a pass"; FAIL=$((FAIL + 1)); fi
echo "Results: $PASS passed, $FAIL failed"
DONE=1
[ "$FAIL" -eq 0 ]
