#!/usr/bin/env bash
# tests/agents/test-adapter-models.sh
# Adapters take their model from .metaswarm/models.yaml via --role (health works without codex/gemini installed).

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
ADAPTERS="$REPO_ROOT/skills/external-tools/adapters"
FIX="$SCRIPT_DIR/fixtures"
PASS=0
FAIL=0
# Host-neutral: results must not depend on the CLI that launched the suite (Claude Code, Codex
# or agy leak CLAUDECODE, CODEX_*, ANTIGRAVITY_*). ms_neutral_env unsets those and points HOME
# and the XDG dirs at temp dirs, so session logs never touch the real home.
# shellcheck source=tests/external-tools/helpers.sh
source "$REPO_ROOT/tests/external-tools/helpers.sh"
ms_neutral_env
TMP_BASE="$(mktemp -d)"
# bash 3.2 exits with the EXIT trap's status (0) when `set -u` aborts the script,
# so a crash would look like a pass. DONE is set only after the summary runs.
DONE=0
trap 'rm -rf "${TMP_BASE:?}" "${MS_NEUTRAL_ROOT:?}"; [ "$DONE" = 1 ] || { echo "ABORTED before summary" >&2; exit 1; }' EXIT

pass() { PASS=$((PASS + 1)); echo "  PASS: $1"; }
fail() { FAIL=$((FAIL + 1)); echo "  FAIL: $1"; }
check() { if [ "$2" = "0" ]; then pass "$1"; else fail "$1"; fi; }

N=0
# new_proj <models-fixture|none> <legacy-fixture|none>
new_proj() {
  N=$((N + 1))
  P="$TMP_BASE/p$N"
  mkdir -p "$P/.metaswarm"
  git -C "$P" init -q
  if [ "$1" != none ]; then cp "$FIX/$1" "$P/.metaswarm/models.yaml"; fi
  if [ "$2" != none ]; then cp "$FIX/$2" "$P/.metaswarm/external-tools.yaml"; fi
}

# run_adapter <tool> <args...>: sets OUT (stdout), ERR (stderr), RC. The host is always named
# (--host claude), so neither adapter is of the host's family and no host warning is printed.
run_adapter() {
  local tool="$1"; shift
  RC=0
  (cd "$P" && bash "$ADAPTERS/$tool.sh" "$@" --host claude >"$TMP_BASE/out" 2>"$TMP_BASE/err") || RC=$?
  OUT="$(cat "$TMP_BASE/out")"
  ERR="$(cat "$TMP_BASE/err")"
}

model_of() { printf '%s' "$OUT" | grep -o '"model": *"[^"]*"' | head -1 | sed 's/.*: *"\(.*\)"/\1/'; }
keys_of() { printf '%s' "$OUT" | grep -o '"[a-z_]*" *:' | tr -d ' ":' | sort | tr '\n' ' '; }

# CODEX_HOME points at a temp dir so the real ~/.codex is never read.
CXH="$TMP_BASE/codexhome"; mkdir -p "$CXH"
export CODEX_HOME="$CXH"
cat > "$CXH/config.toml" <<'T'
model_provider = "x"
model = "codex-config-test"

[profiles.fast]
model = "profile-model"
T

GEMINI_DEPRECATION="gemini.sh is deprecated for consumer plans: set adapters.antigravity.enabled: true in .metaswarm/external-tools.yaml (coding also needs your own consent); see 'Upgrading to 0.99.3' in docs/README.antigravity.md"
for tool in codex gemini; do
  case "$tool" in codex) DEF="codex-config-test"; ROLEM="codex-coder-test"; LEG="codex-legacy-test" ;;
                  gemini) DEF="pro"; ROLEM="gemini-coder-test"; LEG="gemini-legacy-test" ;; esac
  echo "== $tool"

  new_proj adapter-models.yaml none
  run_adapter "$tool" health --role coder
  check "$tool: health --role coder exits 0" "$RC"
  [ "$(model_of)" = "$ROLEM" ]; check "$tool: health --role coder reports models.yaml model" "$?"

  run_adapter "$tool" health --role planner
  [ "$(model_of)" = "$DEF" ]; check "$tool: role without $tool key reports the adapter default" "$?"

  run_adapter "$tool" health
  [ "$(model_of)" = "$DEF" ]; check "$tool: health without --role reports built-in default" "$?"
  [ "$(keys_of)" = "auth_valid model status tool version " ]; check "$tool: health without --role keeps the same JSON keys" "$?"
  run_adapter "$tool" health --role coder
  [ "$(keys_of)" = "auth_valid model status tool version " ]; check "$tool: health --role keeps the same JSON keys" "$?"

  new_proj none legacy-external-tools.yaml
  run_adapter "$tool" health --role coder
  [ "$(model_of)" = "$DEF" ]; check "$tool: legacy adapters.$tool.model is no longer read (0.14.0), built-in default used" "$?"
  printf '%s' "$ERR" | grep -q "no longer read" && printf '%s' "$ERR" | grep -q ".metaswarm/models.yaml"
  check "$tool: legacy model key warns it is no longer read, naming .metaswarm/models.yaml" "$?"

  new_proj adapter-models.yaml legacy-external-tools.yaml
  run_adapter "$tool" health --role coder
  [ "$(model_of)" = "$ROLEM" ]; check "$tool: models.yaml wins over legacy" "$?"
  # The fixture has adapters.gemini.enabled: true, so from 0.99.3 gemini health prints its one
  # adapter-deprecation line (design Part 1); nothing else may be on stderr, for either tool.
  if [ "$tool" = gemini ]; then WANT_ERR="$GEMINI_DEPRECATION"; else WANT_ERR=""; fi
  [ "$ERR" = "$WANT_ERR" ]; check "$tool: no deprecation warning when models.yaml wins" "$?"

  new_proj adapter-models.yaml none
  run_adapter "$tool" health --role bogus
  [ "$RC" -ne 0 ]; check "$tool: unknown --role exits non-zero" "$?"
  printf '%s' "$ERR" | grep -q "unknown role" && printf '%s' "$ERR" | grep -q "bogus"
  check "$tool: unknown --role names the role in the message" "$?"
done

echo "Test: the resolved model is passed to the real CLI invocation (fake codex/gemini log argv)"
FAKE="$TMP_BASE/fakebin"; mkdir -p "$FAKE"
for t in codex gemini; do
  printf '#!/usr/bin/env bash\necho "$*" >> "%s/%s.argv"\necho "CODEX_HOME=${CODEX_HOME-unset}" >> "%s/%s.env"\nif [ "${1:-}" = "--version" ]; then echo "%s 9.9.9"; exit 0; fi\necho "{}"\n' "$TMP_BASE" "$t" "$TMP_BASE" "$t" "$t" > "$FAKE/$t"; chmod +x "$FAKE/$t"
done
new_proj adapter-models.yaml none
printf 'do it\n' > "$P/prompt.md"
for t in codex gemini; do
  rm -f "$TMP_BASE/$t.argv"
  (cd "$P" && PATH="$FAKE:$PATH" OPENAI_API_KEY=x GEMINI_API_KEY=x bash "$ADAPTERS/$t.sh" implement --role coder --worktree "$P" --prompt-file "$P/prompt.md" >/dev/null 2>&1) || true
  (cd "$P" && PATH="$FAKE:$PATH" OPENAI_API_KEY=x GEMINI_API_KEY=x bash "$ADAPTERS/$t.sh" review --role adversarial-reviewer --worktree "$P" --rubric-file "$P/prompt.md" --spec-file "$P/prompt.md" >/dev/null 2>&1) || true
  want_impl="$(cd "$P" && bash "$REPO_ROOT/bin/metaswarm-agents.sh" resolve coder $t)"
  want_rev="$(cd "$P" && bash "$REPO_ROOT/bin/metaswarm-agents.sh" resolve adversarial-reviewer $t)"
  argv="$(cat "$TMP_BASE/$t.argv" 2>/dev/null || true)"
  echo "$argv" | grep -E "exec|-p|--prompt|--model|-m " | grep -q -E -- "(-m|--model) $want_impl( |\$)" && pass "$t implement invocation passes model $want_impl" || fail "$t implement invocation lacks model $want_impl: $argv"
  echo "$argv" | grep -q -E -- "(-m|--model) $want_rev( |\$)" && pass "$t review invocation passes model $want_rev" || fail "$t review invocation lacks model $want_rev: $argv"
done

echo "Test: codex with nothing configured passes no -m (user's ~/.codex/config.toml model applies)"
new_proj none none
printf 'do it\n' > "$P/prompt.md"
rm -f "$TMP_BASE/codex.argv"
(cd "$P" && PATH="$FAKE:$PATH" OPENAI_API_KEY=x bash "$ADAPTERS/codex.sh" implement --worktree "$P" --prompt-file "$P/prompt.md" >/dev/null 2>&1) || true
grep -E '^exec ' "$TMP_BASE/codex.argv" | grep -q -E -- '(^| )-m ' && fail "codex passed -m with nothing configured: $(grep -E '^exec ' "$TMP_BASE/codex.argv")" || pass "codex omits -m when no model is configured"

echo "Test: codex default comes from config.toml's top-level model (CODEX_HOME)"
cfg_case() { # name, expected, body
  local d="$TMP_BASE/cfg-$1"; mkdir -p "$d"
  if [ -n "${3-}" ]; then printf '%s\n' "$3" > "$d/config.toml"; fi
  new_proj none none
  CODEX_HOME="$d" run_adapter codex health
  [ "$RC" -eq 0 ] && [ "$(model_of)" = "$2" ]; check "config.toml $1 -> $2" "$?"
}
cfg_case none codex-default ""
rm -f "$TMP_BASE/cfg-none/config.toml"; cfg_case none codex-default
cfg_case single "sq-model" "model = 'sq-model'"
cfg_case comment "tc-model" 'model   =   "tc-model"   # note'
cfg_case nospace "ns" 'model="ns"'
cfg_case indented "ind" '  model = "ind"'
cfg_case effort "x" 'model_reasoning_effort = "high"
model_provider = "p"
model = "x"'
cfg_case tableonly codex-default '[profiles.fast]
model = "profile-model"'
if [ "$(id -u)" != 0 ]; then
  d="$TMP_BASE/cfg-unreadable"; mkdir -p "$d"; printf 'model = "hidden"\n' > "$d/config.toml"; chmod 000 "$d/config.toml"
  new_proj none none
  CODEX_HOME="$d" run_adapter codex health
  [ "$RC" -eq 0 ] && [ "$(model_of)" = "codex-default" ]; check "unreadable config.toml -> codex-default, exit 0" "$?"
  chmod 600 "$d/config.toml"
fi

echo "Test: implement and review with no role pass no -m and report the config model"
new_proj none none
printf 'do it\n' > "$P/prompt.md"
for c in implement review; do
  rm -f "$TMP_BASE/codex.argv"
  RC=0
  if [ "$c" = implement ]; then
    OUT="$(cd "$P" && PATH="$FAKE:$PATH" OPENAI_API_KEY=x bash "$ADAPTERS/codex.sh" implement --worktree "$P" --prompt-file "$P/prompt.md" 2>/dev/null)" || RC=$?
  else
    OUT="$(cd "$P" && PATH="$FAKE:$PATH" OPENAI_API_KEY=x bash "$ADAPTERS/codex.sh" review --worktree "$P" --rubric-file "$P/prompt.md" --spec-file "$P/prompt.md" 2>/dev/null)" || RC=$?
  fi
  [ "$RC" -eq 0 ] && grep -q -E '^exec ' "$TMP_BASE/codex.argv" 2>/dev/null; check "codex $c exits 0 and invoked exec" "$?"
  grep -E '^exec ' "$TMP_BASE/codex.argv" | grep -q -E -- '(^| )-m ' && fail "codex $c passed -m" || pass "codex $c omits -m"
  [ "$(model_of)" = "codex-config-test" ]; check "codex $c JSON reports the config model" "$?"
done

echo "Test: CODEX_HOME is forwarded to the codex CLI under env -i"
new_proj none none
printf 'do it\n' > "$P/prompt.md"
for c in implement review; do
  rm -f "$TMP_BASE/codex.env"
  if [ "$c" = implement ]; then
    (cd "$P" && PATH="$FAKE:$PATH" OPENAI_API_KEY=x bash "$ADAPTERS/codex.sh" implement --worktree "$P" --prompt-file "$P/prompt.md" >/dev/null 2>&1) || true
  else
    (cd "$P" && PATH="$FAKE:$PATH" OPENAI_API_KEY=x bash "$ADAPTERS/codex.sh" review --worktree "$P" --rubric-file "$P/prompt.md" --spec-file "$P/prompt.md" >/dev/null 2>&1) || true
  fi
  grep -q "^CODEX_HOME=$CXH\$" "$TMP_BASE/codex.env" 2>/dev/null; check "codex $c forwards CODEX_HOME" "$?"
  rm -f "$TMP_BASE/codex.env"
  if [ "$c" = implement ]; then
    (cd "$P" && env -u CODEX_HOME PATH="$FAKE:$PATH" OPENAI_API_KEY=x bash "$ADAPTERS/codex.sh" implement --worktree "$P" --prompt-file "$P/prompt.md" >/dev/null 2>&1) || true
  else
    (cd "$P" && env -u CODEX_HOME PATH="$FAKE:$PATH" OPENAI_API_KEY=x bash "$ADAPTERS/codex.sh" review --worktree "$P" --rubric-file "$P/prompt.md" --spec-file "$P/prompt.md" >/dev/null 2>&1) || true
  fi
  grep -q '^CODEX_HOME=unset$' "$TMP_BASE/codex.env" 2>/dev/null; check "codex $c leaves CODEX_HOME unset when it was unset" "$?"
done

echo "Test: symlinked install layout (npm/Codex installer symlinks skills/<dir>) still finds the resolver"
LINKROOT="$TMP_BASE/agents-home/skills"; mkdir -p "$LINKROOT"
ln -s "$REPO_ROOT/skills/external-tools" "$LINKROOT/metaswarm-external-tools"
new_proj adapter-models.yaml none
want="$(cd "$P" && bash "$REPO_ROOT/bin/metaswarm-agents.sh" resolve coder codex)"
RC=0; OUT="$(cd "$P" && PATH="/usr/bin:/bin" bash "$LINKROOT/metaswarm-external-tools/adapters/codex.sh" health --role coder 2>"$TMP_BASE/err")" || RC=$?
[ "$(model_of)" = "$want" ] && pass "symlinked layout resolves role model ($want)" || fail "symlinked layout: got '$(model_of)', want '$want'"
RC=0; OUT="$(cd "$P" && PATH="/usr/bin:/bin" bash "$LINKROOT/metaswarm-external-tools/adapters/codex.sh" health --role bogus 2>"$TMP_BASE/err")" || RC=$?
[ "$RC" != 0 ] && pass "symlinked layout: unknown role fails" || fail "symlinked layout: unknown role should fail"

echo "Test: --role given but resolver not found warns instead of silently ignoring"
COPY="$TMP_BASE/copy/external-tools"; mkdir -p "$(dirname "$COPY")"; cp -R "$REPO_ROOT/skills/external-tools" "$COPY"
new_proj adapter-models.yaml none
RC=0; OUT="$(cd "$P" && PATH="/usr/bin:/bin" bash "$COPY/adapters/codex.sh" health --role coder 2>"$TMP_BASE/err")" || RC=$?
grep -q -i "metaswarm-agents.sh" "$TMP_BASE/err" && pass "warns when resolver missing" || fail "no warning when resolver missing"

echo "Test: docs match the 0.14.0 removal of adapters.<tool>.model"
DOCS="skills/external-tools/SKILL.md templates/external-tools-setup.md skills/setup/templates/external-tools-setup.md commands/external-tools-health.md .claude/commands/external-tools-health.md"
for d in $DOCS; do
  if grep -qiE 'still works|deprecated, warns|with a deprecation warning|model` if one is still set|as deprecated' "$REPO_ROOT/$d"; then
    fail "$d still describes the legacy adapters.<tool>.model as read"
  else
    pass "$d does not describe the legacy model key as read"
  fi
  grep -qF -e 'no longer read' "$REPO_ROOT/$d" && pass "$d says the legacy key is no longer read" || fail "$d says the legacy key is no longer read"
done

echo "Test: a model: outside adapters: does not trigger the legacy warning"
new_proj none none
printf 'adapters:\n  codex:\n    enabled: true\nother:\n  codex:\n    model: z\n' > "$P/.metaswarm/external-tools.yaml"
run_adapter codex health
[ "$RC" -eq 0 ]; check "outside adapters: health exits 0" "$?"
[ "$(model_of)" = "codex-config-test" ]; check "outside adapters: adapter default reported (model: z not used)" "$?"
printf '%s' "$ERR" | grep -q "no longer read" && fail "warns about a model: outside adapters:" || pass "no warning for a model: outside adapters:"

echo "Test: no legacy warning without a legacy file, or without a model key for the tool"
new_proj none none
run_adapter codex health
[ "$RC" -eq 0 ] && [ -n "$(model_of)" ]; check "no legacy file: health exits 0 with a model" "$?"
printf '%s' "$ERR" | grep -q "no longer read" && fail "no legacy file: warns anyway" || pass "no legacy file: no warning"
new_proj none none
printf 'adapters:\n  codex:\n    enabled: true\n  gemini:\n    model: g\n' > "$P/.metaswarm/external-tools.yaml"
run_adapter codex health
[ "$RC" -eq 0 ] && [ "$(model_of)" = "codex-config-test" ]; check "model key only for another tool: codex health exits 0 with default" "$?"
printf '%s' "$ERR" | grep -q "no longer read" && fail "model key only for another tool: codex warns anyway" || pass "model key only for another tool: no codex warning"

echo ""
echo "Results: $PASS passed, $FAIL failed"
DONE=1
[ "$FAIL" -eq 0 ]
