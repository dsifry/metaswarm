#!/usr/bin/env bash
# tests/external-tools/test-worktree-snapshot.sh
# bin/metaswarm-snapshot.sh (#137): the read-only change check that brackets every review, and
# skills/external-tools/review-verdict.schema.json, the shared review verdict schema.
# Sections: line format, unchanged rows, changed rows, git metadata, planted programs, the one
# rule (C18), settings, linked worktree, submodules, git indirection, inherited GIT_* environment,
# writes nothing, hostile names, verdict schema.
#
# Host-neutral: ms_neutral_env clears every host signal and points HOME/XDG at temp dirs. Every
# run of the script gets a PATH that holds only the tools it needs, and its `git` is a wrapper
# that logs the first arguments of every call, so the suite can prove that each git command
# carried -c core.fsmonitor=false -c core.hooksPath=/dev/null. Repositories live in temp dirs only.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
SNAP="$REPO_ROOT/bin/metaswarm-snapshot.sh"
SCHEMA="$REPO_ROOT/skills/external-tools/review-verdict.schema.json"
INSPECT="inspect .git/config and .git/hooks before running git in this repo"
PASS=0
FAIL=0
TMP_BASE="$(cd "$(mktemp -d)" && pwd -P)"
# bash 3.2 exits with the EXIT trap's status (0) when `set -u` aborts the script,
# so a crash would look like a pass. DONE is set only after the summary runs.
DONE=0
trap 'rm -rf "${TMP_BASE:?}" "${MS_NEUTRAL_ROOT:-/nonexistent-ms-neutral}"; [ "$DONE" = 1 ] || { echo "ABORTED before summary" >&2; exit 1; }' EXIT

pass() { PASS=$((PASS + 1)); echo "  PASS: $1"; }
fail() { FAIL=$((FAIL + 1)); echo "  FAIL: $1"; }
check() { if [ "$2" = "0" ]; then pass "$1"; else fail "$1"; fi; }

# shellcheck source=tests/external-tools/helpers.sh
. "$SCRIPT_DIR/helpers.sh"
ms_neutral_env

REALGIT="$(command -v git)" || { echo "missing tool: git" >&2; exit 1; }
# G: the suite's own git (never the logging wrapper), usable without a global git config.
G() {
  "$REALGIT" -c user.name=metaswarm-test -c user.email=noreply@example.invalid \
    -c commit.gpgsign=false -c core.hooksPath=/dev/null -c advice.detachedHead=false "$@"
}

# --- hermetic PATH: only the tools the snapshot and the config reader need ---
TOOLS="$TMP_BASE/tools"
mkdir -p "$TOOLS"
for t in bash env jq awk sed tr wc cat dirname basename readlink mktemp rm sleep head grep mkdir chmod mv \
  find sort stat base64 date cut xargs; do
  p="$(command -v "$t")" || { echo "missing tool: $t" >&2; exit 1; }
  ln -s "$p" "$TOOLS/$t"
done
# One variant without a SHA-256 tool and one without jq, for the fail-closed rows.
NOSHA="$TMP_BASE/tools-nosha"
NOJQ="$TMP_BASE/tools-nojq"
mkdir -p "$NOSHA" "$NOJQ"
GITLOG="$TMP_BASE/git.log"
: > "$GITLOG"
# GITENVLOG: one row per git call with the three GIT_* variables the script sets itself and the
# names of every other GIT_* variable the git process was started with (none is expected).
GITENVLOG="$TMP_BASE/git-env.log"
: > "$GITENVLOG"
make_git_wrapper() {
  {
    printf '#!/bin/bash\n'
    printf 'printf "%%s|%%s|%%s|%%s\\n" "${1:-}" "${2:-}" "${3:-}" "${4:-}" >> %q\n' "$GITLOG"
    printf '%s\n' 'o=""; for v in ${!GIT_*}; do case "$v" in GIT_NO_REPLACE_OBJECTS | GIT_NO_LAZY_FETCH | GIT_OPTIONAL_LOCKS) ;; *) o="$o $v" ;; esac; done'
    printf '%s >> %q\n' 'printf "GIT_NO_REPLACE_OBJECTS=%s|GIT_NO_LAZY_FETCH=%s|GIT_OPTIONAL_LOCKS=%s|other:%s\n" "${GIT_NO_REPLACE_OBJECTS:-}" "${GIT_NO_LAZY_FETCH:-}" "${GIT_OPTIONAL_LOCKS:-}" "$o"' "$GITENVLOG"
    printf 'exec %q "$@"\n' "$REALGIT"
  } > "$1/git"
  chmod +x "$1/git"
}
for d in "$TOOLS" "$NOSHA" "$NOJQ"; do make_git_wrapper "$d"; done
for t in "$TOOLS"/*; do
  n="$(basename "$t")"
  [ "$n" = git ] && continue
  ln -s "$(readlink "$t")" "$NOSHA/$n"
  [ "$n" = jq ] || ln -s "$(readlink "$t")" "$NOJQ/$n"
done
HAVE_SHA=0
for t in sha256sum shasum; do
  if p="$(command -v "$t")"; then ln -s "$p" "$TOOLS/$t"; ln -s "$p" "$NOJQ/$t"; HAVE_SHA=1; fi
done
[ "$HAVE_SHA" = 1 ] || { echo "missing tool: sha256sum or shasum" >&2; exit 1; }

RUNPATH="$TOOLS"
EMPTY_TMP="$TMP_BASE/empty-tmpdir"     # TMPDIR for every run; must stay empty
mkdir -p "$EMPTY_TMP"
SENTINEL="$TMP_BASE/SENTINEL"          # a planted program that runs creates it
export SENTINEL

# snap <dir> [args...]: runs the snapshot script with -C <dir>; sets OUT, ERR, RC.
snap() {
  local d="$1"
  shift
  RC=0
  OUT="$(env PATH="$RUNPATH" TMPDIR="$EMPTY_TMP" "$BASH" "$SNAP" -C "$d" "$@" 2>"$TMP_BASE/err")" || RC=$?
  ERR="$(cat "$TMP_BASE/err")"
}
j() { printf '%s' "$OUT" | jq -r "$1" 2>/dev/null; }
jtrue() { printf '%s' "$OUT" | jq -e "$1" >/dev/null 2>&1; }

# --- the template: a pre-dirty repository (modified + untracked + a stash + an ignored cache) ---
# The parent directory name is hostile on purpose (space, semicolon, quotes).
ROWS="$TMP_BASE/ro w;s'\"x"
mkdir -p "$ROWS"
TEMPLATE="$ROWS/template"
G init -q "$TEMPLATE"
(
  cd "$TEMPLATE" || exit 1
  printf 'seed\n' > README.md
  printf 'one\n' > tracked.txt
  printf 'two\n' > second.txt
  printf 'node_modules/\ncache/\n' > .gitignore
  mkdir -p coverage .beads
  printf 'coverage 1\n' > coverage/report.txt
  printf '{"id":"a"}\n' > .beads/issues.jsonl
  G add -A && G commit -q -m seed
  MAIN_BRANCH="$(G symbolic-ref --short HEAD)"
  G checkout -q -b other
  printf 'other\n' > other.txt
  G add other.txt && G commit -q -m other
  G checkout -q "$MAIN_BRANCH"
  printf 'stashed\n' >> README.md
  G stash -q
  printf 'dirty\n' >> tracked.txt
  printf 'note\n' > notes.txt
  mkdir -p scratch cache .metaswarm
  printf 'scratch\n' > scratch/a.txt
  printf 'old\n' > cache/old.bin
  ln -s notes.txt link-to-notes
  printf 'snapshot:\n  watch_ignored: ["cache"]\n  exempt: ["coverage"]\n' > .metaswarm/external-tools.yaml
) || { echo "template setup failed" >&2; exit 1; }
# Backdate the working files so only a row's own edit is newer than the snapshot.
find "$TEMPLATE" -name .git -prune -o -type f -exec touch -t 202001010000 {} +

N=0
# fresh: a new copy of the template in $R and its "before" line in $BEFORE.
fresh() {
  N=$((N + 1))
  R="$ROWS/row$N"
  cp -Rp "$TEMPLATE" "$R"
  snap "$R"
  BEFORE="$OUT"
}
# unchanged <name>: compare against $BEFORE must exit 0 with changed:false.
unchanged() {
  snap "$R" --compare "$BEFORE" --json
  [ "$RC" = 0 ] && jtrue '.changed == false and .files == [] and .summary == "unchanged"'
  check "$1 → exit 0, changed false" $?
}
# changed <name> <jq filter>: compare against $BEFORE must exit 1 and the JSON must match.
changed() {
  snap "$R" --compare "$BEFORE" --json
  [ "$RC" = 1 ] && jtrue ".changed == true and ($2)"
  check "$1 → exit 1 ($2)" $?
}

echo "== line format"
[ -x "$SNAP" ] && [ "$(file_mode "$SNAP")" = 755 ]
check "bin/metaswarm-snapshot.sh exists with mode 755 (first red test)" $?
fresh
[ "$RC" = 0 ] && [ -z "$ERR" ]
check "no arguments → exit 0, nothing on stderr" $?
[ -n "$BEFORE" ] && [ "$(printf '%s\n' "$BEFORE" | wc -l | tr -d ' ')" = 1 ]
check "prints exactly one line" $?
LINE_RE='^msnap1 [0-9a-f]{64} [0-9a-f]{64} [0-9a-f]{40} [A-Za-z0-9+/=]+ 1:[0-9a-f]{40} [0-9]+ [0-9]+$'
[[ "$BEFORE" =~ $LINE_RE ]]
check "line is msnap1 <files> <gitmeta> <head> <branch_b64> <stash> <dirty> <epoch>" $?
[ "$(printf '%s' "$BEFORE" | cut -d' ' -f4)" = "$(G -C "$R" rev-parse HEAD)" ]
check "field 4 is the HEAD commit" $?
[ "$(printf '%s' "$BEFORE" | cut -d' ' -f5 | base64 -d 2>/dev/null || printf '%s' "$BEFORE" | cut -d' ' -f5 | base64 -D)" = "$(G -C "$R" symbolic-ref --short HEAD)" ]
check "field 5 is the branch name, base64" $?
snap "$R"
[ "$RC" = 0 ] && [ "$(printf '%s' "$OUT" | cut -d' ' -f1-7)" = "$(printf '%s' "$BEFORE" | cut -d' ' -f1-7)" ]
check "a second snapshot of the same tree gives the same hashes" $?
(cd "$R/scratch" && env PATH="$RUNPATH" TMPDIR="$EMPTY_TMP" "$BASH" "$SNAP" --compare "$BEFORE" >/dev/null 2>&1)
check "without -C, from a subdirectory, the whole worktree is compared (exit 0)" $?

echo "== unchanged rows (exit 0)"
unchanged "pre-dirty tree (modified + untracked + stash), nothing changed"
snap "$R" --compare "$BEFORE"
[ "$RC" = 0 ] && [ "$OUT" = unchanged ]
check "without --json an unchanged tree prints the one line 'unchanged'" $?
printf '{"id":"b"}\n' >> "$R/.beads/issues.jsonl"
printf 'x\n' > "$R/.beads/new-file.json"
unchanged "bd-style writes under .beads/ (tracked file edit + new file)"
mkdir -p "$R/node_modules/.cache"
printf 'x\n' > "$R/node_modules/.cache/x"
unchanged "write to an ignored node_modules/.cache/x"
printf 'coverage 2\n' > "$R/coverage/report.txt"
printf 'new\n' > "$R/coverage/extra.txt"
unchanged "a snapshot.exempt path rewritten (tracked file + new file under it)"
touch "$R/second.txt"
unchanged "a clean tracked file touched (same content, new mtime)"

echo "== changed rows (exit 1)"
fresh
printf 'edit\n' >> "$R/second.txt"
changed "edit of a clean tracked file" '.files == ["second.txt"] and .head_moved == false and .branch_changed == false and .stash_changed == false and .git_meta_changed == false'
[ "$(j .summary)" = "1 file changed" ]
check "summary is '1 file changed'" $?
snap "$R" --compare "$BEFORE"
[ "$RC" = 1 ] && [ "$OUT" = "1 file changed" ]
check "without --json the summary is the one output line, exit 1" $?
printf 'two\n' > "$R/second.txt"
snap "$R" --compare "$BEFORE"
[ "$RC" = 0 ]
check "the edit put back exactly → exit 0 (hashes decide, not timestamps)" $?

fresh
printf 'more\n' >> "$R/tracked.txt"
changed "second edit of an already modified tracked file" '.files == ["tracked.txt"]'
fresh
printf 'dirtY\n' > "$R/x.tmp" && printf 'one\ndirtY\n' > "$R/tracked.txt" && touch -t 202001010000 "$R/tracked.txt" && rm -f "$R/x.tmp"
changed "same-size rewrite of a modified file with its old mtime restored" '.git_meta_changed == false'
fresh
printf 'new\n' > "$R/brand-new.txt"
changed "new untracked file" '.files == ["brand-new.txt"]'
fresh
printf 'new\n' > "$R/scratch/b.txt"
changed "new file inside an already untracked directory" '.files == ["scratch/b.txt"]'
fresh
printf 'note!\n' > "$R/notes.txt"
changed "edit of an already untracked file" '.files == ["notes.txt"]'
fresh
chmod +x "$R/notes.txt"
changed "an untracked file made executable" '.git_meta_changed == false'
fresh
ln -sfn tracked.txt "$R/link-to-notes"
changed "an untracked symlink pointed somewhere else" '.git_meta_changed == false'
fresh
printf 'new\n' > "$R/cache/x"
changed "write under a watch_ignored path" '.files == ["cache/x"]'
fresh
printf 'OLD\n' > "$R/cache/old.bin"
changed "rewrite of a file under a watch_ignored path" '.files == ["cache/old.bin"]'
fresh
rm -f "$R/notes.txt"
changed "a deleted untracked file" '.files == []'
[ "$(j .summary)" = "1 file changed" ]
check "deleted untracked file: files is [] and the summary carries the count" $?
fresh
rm -f "$R/second.txt" "$R/notes.txt"
changed "two deleted files (one tracked, one untracked)" '.files == []'
[ "$(j .summary)" = "files changed" ]
check "when neither names nor a count are known the summary is 'files changed'" $?
fresh
printf 'a\n' > "$R/n1.txt"; printf 'b\n' > "$R/n2.txt"
changed "two new files" '(.files | sort) == ["n1.txt","n2.txt"]'
[ "$(j .summary)" = "2 files changed" ]
check "summary is '2 files changed'" $?

fresh
G -C "$R" checkout -q other
changed "git checkout other" '.head_moved == true and .branch_changed == true and .git_meta_changed == false'
case "$(j .summary)" in "HEAD moved; branch changed"*) true ;; *) false ;; esac
check "summary starts 'HEAD moved; branch changed'" $?
fresh
G -C "$R" commit -q -a -m "reviewer commit"
changed "git commit" '.head_moved == true and .branch_changed == false'
fresh
G -C "$R" stash -q
changed "git stash" '.stash_changed == true and .head_moved == false'
case "$(j .summary)" in *"stash changed"*) true ;; *) false ;; esac
check "summary names the stash" $?
fresh
G -C "$R" stash -q && G -C "$R" stash drop -q 'stash@{1}'
changed "one stash dropped and another pushed (same count, other content)" '.stash_changed == true'
fresh
G -C "$R" checkout -q -b reviewer-branch
changed "branch switch on the same commit" '.branch_changed == true and .head_moved == false'
fresh
G -C "$R" checkout -q --detach
changed "HEAD detached on the same commit" '.branch_changed == true and .head_moved == false'

echo "== git metadata"
fresh
printf '#!/bin/sh\nexit 0\n' > "$R/.git/hooks/pre-commit"
chmod +x "$R/.git/hooks/pre-commit"
changed "new .git/hooks/pre-commit" '.git_meta_changed == true and .files == [] and .head_moved == false'
case "$(j .summary)" in *".git/hooks"*"; $INSPECT") true ;; *) false ;; esac
check "the .git/hooks summary ends with the inspect sentence" $?
snap "$R" --compare "$BEFORE"
case "$OUT" in *".git/config"*"; $INSPECT") [ "$RC" = 1 ] ;; *) false ;; esac
check "the plain summary names .git/config and ends with the inspect sentence" $?
fresh
G -C "$R" config core.hooksPath x
changed "git config core.hooksPath x" '.git_meta_changed == true'
fresh
if [ -f "$R/.git/hooks/pre-commit.sample" ]; then
  chmod -x "$R/.git/hooks/pre-commit.sample"
  snap "$R"; BEFORE="$OUT"
  chmod +x "$R/.git/hooks/pre-commit.sample"
else
  printf '#!/bin/sh\n' > "$R/.git/hooks/pre-push"
  snap "$R"; BEFORE="$OUT"
  chmod +x "$R/.git/hooks/pre-push"
fi
changed "an existing hook file made executable" '.git_meta_changed == true'
fresh
mkdir -p "$R/.git/info"
printf '* filter=x\n' > "$R/.git/info/attributes"
changed "info/attributes written" '.git_meta_changed == true'
fresh
printf 'brand-new.txt\n' >> "$R/.git/info/exclude"
printf 'new\n' > "$R/brand-new.txt"
changed "info/exclude edited to hide a new file" '.git_meta_changed == true'
fresh
G -C "$R" config extensions.worktreeConfig true
snap "$R"; BEFORE="$OUT"
G -C "$R" config --worktree metaswarm.test 1
[ -f "$R/.git/config.worktree" ]
check "(setup) the main checkout's config.worktree was written" $?
changed "config.worktree of the main checkout changed" '.git_meta_changed == true'
fresh
G -C "$R" config extensions.worktreeConfig true
WT="$ROWS/wt-cfg"
G -C "$R" worktree add -q "$WT" other
snap "$WT"; BEFORE="$OUT"
snap "$WT" --compare "$BEFORE"
[ "$RC" = 0 ]
check "(setup) linked worktree with worktreeConfig unchanged → exit 0" $?
G -C "$WT" config --worktree metaswarm.test 1
ls "$R"/.git/worktrees/*/config.worktree >/dev/null 2>&1
check "(setup) worktrees/*/config.worktree was written" $?
R="$WT" changed "worktrees/*/config.worktree changed" '.git_meta_changed == true'
fresh
printf '[filter "x"]\n\tclean = cat\n' > "$R/extra.gitconfig"
touch -t 202001010000 "$R/extra.gitconfig"
G -C "$R" config include.path ../extra.gitconfig
snap "$R"; BEFORE="$OUT"
printf '[filter "x"]\n\tclean = cat -u\n' > "$R/extra.gitconfig"
changed "a file that .git/config includes changed" '.git_meta_changed == true'

echo "== planted programs never run"
fresh
printf '#!/bin/sh\n: > %s\nexit 0\n' "$(printf '%q' "$SENTINEL")" > "$TMP_BASE/planted.sh"
chmod +x "$TMP_BASE/planted.sh"
for h in post-checkout post-index-change pre-commit reference-transaction; do
  cp "$TMP_BASE/planted.sh" "$R/.git/hooks/$h"
done
G -C "$R" config core.fsmonitor "$TMP_BASE/planted.sh"
rm -f "$SENTINEL"
touch "$R/second.txt"
snap "$R"; BEFORE="$OUT"
[ "$RC" = 0 ] && [ ! -e "$SENTINEL" ]
check "snapshot with a planted core.fsmonitor and hooks: nothing ran" $?
touch "$R/second.txt"
snap "$R" --compare "$BEFORE" --json
[ "$RC" = 0 ] && [ ! -e "$SENTINEL" ]
check "compare with a planted core.fsmonitor and hooks: exit 0, nothing ran" $?
# Positive control: the same repository does run the planted program for a plain git status.
"$REALGIT" -C "$R" status >/dev/null 2>&1
[ -e "$SENTINEL" ]
check "(control) a plain git status in that repository runs the planted program" $?
rm -f "$SENTINEL"

fresh
# After the "before" line: a clean filter defined in .git/config, wired to every file.
G -C "$R" config filter.evil.clean "$TMP_BASE/planted.sh"
G -C "$R" config filter.evil.required true
printf '* filter=evil\n' > "$R/.gitattributes"
printf 'TWO\n' > "$R/second.txt"
changed "a clean filter planted in .git/config after the snapshot" '.git_meta_changed == true and .files == []'
[ "$RC" = 1 ] && [ ! -e "$SENTINEL" ]
check "the planted filter did not run during compare (no git status after a .git/config change)" $?
case "$(j .summary)" in *"files not checked"*"; $INSPECT") true ;; *) false ;; esac
check "the summary says files were not checked and ends with the inspect sentence" $?
"$REALGIT" -C "$R" status >/dev/null 2>&1
[ -e "$SENTINEL" ]
check "(control) a plain git status in that repository runs the planted filter" $?
rm -f "$SENTINEL"

echo "== the one rule (C18)"
fresh
snap "$TMP_BASE" --compare "$BEFORE"
[ "$RC" = 2 ] && [ -z "$OUT" ] && [ -n "$ERR" ]
check "compare outside a git repository → exit 2, nothing on stdout" $?
snap "$TMP_BASE"
[ "$RC" = 2 ] && [ -z "$OUT" ]
check "snapshot outside a git repository → exit 2, nothing on stdout" $?
snap "$TMP_BASE/does-not-exist"
[ "$RC" = 2 ] && [ -z "$OUT" ]
check "-C to a missing directory → exit 2" $?
snap "$R/.git"
[ "$RC" = 2 ] && [ -z "$OUT" ]
check "inside the .git directory (no work tree) → exit 2" $?
BARE="$TMP_BASE/bare.git"
G init -q --bare "$BARE"
snap "$BARE"
[ "$RC" = 2 ] && [ -z "$OUT" ]
check "a bare repository → exit 2" $?
snap "$R" --compare
[ "$RC" = 2 ] && [ -z "$OUT" ]
check "missing line (--compare with no value) → exit 2" $?
snap "$R" --compare ""
[ "$RC" = 2 ] && [ -z "$OUT" ]
check "empty line → exit 2" $?
snap "$R" --compare --json
[ "$RC" = 2 ] && [ -z "$OUT" ]
check "--compare --json with no line → exit 2 (the flag is not taken as the line)" $?
F1="$(printf '%s' "$BEFORE" | cut -d' ' -f1)"; F2="$(printf '%s' "$BEFORE" | cut -d' ' -f2)"
F3="$(printf '%s' "$BEFORE" | cut -d' ' -f3)"; F4="$(printf '%s' "$BEFORE" | cut -d' ' -f4)"
F5="$(printf '%s' "$BEFORE" | cut -d' ' -f5)"; F6="$(printf '%s' "$BEFORE" | cut -d' ' -f6)"
F7="$(printf '%s' "$BEFORE" | cut -d' ' -f7)"; F8="$(printf '%s' "$BEFORE" | cut -d' ' -f8)"
garbled() {
  snap "$R" --compare "$2" --json
  [ "$RC" = 2 ] && [ -z "$OUT" ]
  check "garbled line ($1) → exit 2, nothing on stdout" $?
}
garbled "free text" "the snapshot line was here"
garbled "seven fields" "$F1 $F2 $F3 $F4 $F5 $F6 $F7"
garbled "nine fields" "$BEFORE 1"
garbled "wrong version tag" "msnap2 $F2 $F3 $F4 $F5 $F6 $F7 $F8"
garbled "truncated files hash" "$F1 ${F2%????} $F3 $F4 $F5 $F6 $F7 $F8"
garbled "empty git-meta hash" "$F1 $F2  $F4 $F5 $F6 $F7 $F8"
garbled "upper-case hash" "$F1 $(printf '%s' "$F2" | tr a-f A-F | sed 's/^./A/') $F3 $F4 $F5 $F6 $F7 $F8"
garbled "HEAD not a commit id" "$F1 $F2 $F3 HEAD $F5 $F6 $F7 $F8"
garbled "branch with a shell character" "$F1 $F2 $F3 $F4 \$(id) $F6 $F7 $F8"
garbled "stash without its tip" "$F1 $F2 $F3 $F4 $F5 1 $F7 $F8"
garbled "non-numeric dirty count" "$F1 $F2 $F3 $F4 $F5 $F6 x $F8"
garbled "non-numeric epoch" "$F1 $F2 $F3 $F4 $F5 $F6 $F7 now"
garbled "trailing space" "$BEFORE "
garbled "leading space" " $BEFORE"
garbled "two lines" "$BEFORE
$BEFORE"
garbled "tab separators" "$(printf '%s' "$BEFORE" | tr ' ' '\t')"
snap "$R" --compare "$BEFORE"
[ "$RC" = 0 ]
check "after every check error the original line still compares unchanged (exit 0)" $?
snap "$R" --bogus
[ "$RC" = 2 ] && [ -z "$OUT" ]
check "unknown option → exit 2" $?
snap "$R" --json
[ "$RC" = 2 ] && [ -z "$OUT" ]
check "--json without --compare → exit 2" $?
snap "$R" --compare "$BEFORE" extra
[ "$RC" = 2 ] && [ -z "$OUT" ]
check "an extra argument → exit 2" $?
case "$ERR" in *"$BEFORE"* | *extra*) false ;; *) true ;; esac
check "the usage error does not echo its arguments" $?

printf 'real change\n' >> "$R/second.txt"
snap "$R" --compare "$BEFORE"; rc1="$RC"
snap "$R" --compare "$BEFORE"; rc2="$RC"
snap "$R"; AFTER="$OUT"
snap "$R" --compare "$BEFORE" --json; rc3="$RC"
[ "$rc1" = 1 ] && [ "$rc2" = 1 ] && [ "$rc3" = 1 ] && jtrue '.files == ["second.txt"]'
check "after a real change every re-run against the original line still exits 1 (never re-baselined)" $?
snap "$R" --compare "$AFTER"
[ "$RC" = 0 ] && [ "$AFTER" != "$BEFORE" ]
check "(control) only a new line taken after the change compares unchanged" $?
snap "$R" --compare "$BEFORE" --json
[ "$(printf '%s' "$OUT" | jq -c 'keys')" = '["branch_changed","changed","files","git_meta_benign_changed","git_meta_changed","head_moved","stash_changed","summary"]' ]
check "--json prints exactly the documented keys" $?
case "$OUT" in *msnap1*) false ;; *) [ "$RC" = 1 ] ;; esac
check "compare never prints a snapshot line" $?
OTHER_REPO="$(new_repo)"
snap "$OTHER_REPO" --compare "$BEFORE"
[ "$RC" = 1 ]
check "a line from another repository → exit 1 (never unchanged)" $?
rm -rf "${OTHER_REPO:?}"

fresh
RUNPATH="$NOSHA" snap "$R" --compare "$BEFORE"
[ "$RC" = 2 ] && [ -z "$OUT" ]
check "no SHA-256 tool → exit 2" $?
RUNPATH="$NOJQ" snap "$R" --compare "$BEFORE"
[ "$RC" = 2 ] && [ -z "$OUT" ]
check "no jq → exit 2" $?
UNBORN="$ROWS/unborn"
G init -q "$UNBORN"
snap "$UNBORN"; UB="$OUT"
[ "$RC" = 0 ] && [ "$(printf '%s' "$UB" | cut -d' ' -f4)" = unborn ] && [ "$(printf '%s' "$UB" | cut -d' ' -f6)" = "0:none" ]
check "a repository with no commit yet: HEAD is 'unborn', stash is 0:none" $?
snap "$UNBORN" --compare "$UB"
[ "$RC" = 0 ]
check "unborn and unchanged → exit 0" $?
printf 'x\n' > "$UNBORN/f" && G -C "$UNBORN" add f && G -C "$UNBORN" commit -q -m first
snap "$UNBORN" --compare "$UB" --json
[ "$RC" = 1 ] && jtrue '.head_moved == true'
check "first commit in an unborn repository → exit 1, head_moved" $?

echo "== settings (.metaswarm/external-tools.yaml through metaswarm-host.sh config)"
fresh
printf 'snapshot:\n  watch_ignored: ["cache"]\n  exempt: ["coverage", "second.txt"]\n' > "$R/.metaswarm/external-tools.yaml"
touch -t 202001010000 "$R/.metaswarm/external-tools.yaml"
printf 'edit\n' >> "$R/second.txt"
snap "$R" --compare "$BEFORE"
[ "$RC" = 1 ]
check "an exemption added after the snapshot does not hide the edit it names (exit 1)" $?
fresh
# The settings file itself ignored by git, so only the bound settings can catch the change.
printf '.metaswarm/\n' >> "$R/.git/info/exclude"
snap "$R"; BEFORE="$OUT"
printf 'snapshot:\n  watch_ignored: ["cache"]\n  exempt: ["coverage", "second.txt"]\n' > "$R/.metaswarm/external-tools.yaml"
printf 'edit\n' >> "$R/second.txt"
snap "$R" --compare "$BEFORE"
[ "$RC" = 1 ]
check "an exemption added to a git-ignored settings file does not hide the edit it names (exit 1)" $?
fresh
printf '.metaswarm/\n' >> "$R/.git/info/exclude"
snap "$R"; BEFORE="$OUT"
printf 'snapshot:\n  watch_ignored: []\n  exempt: ["coverage"]\n' > "$R/.metaswarm/external-tools.yaml"
printf 'x\n' > "$R/cache/x"
snap "$R" --compare "$BEFORE"
[ "$RC" = 1 ]
check "a watch_ignored path removed from a git-ignored settings file is itself a change (exit 1)" $?
fresh
RC=0
OUT="$(cd "$R" && env PATH="$RUNPATH" TMPDIR="$EMPTY_TMP" "$BASH" "$SNAP" -C "" 2>/dev/null)" || RC=$?
[ "$RC" = 2 ] && [ -z "$OUT" ]
check "an empty -C value → exit 2 (never the current directory instead)" $?
fresh
printf 'snapshot:\n\twatch_ignored: []\n' > "$R/.metaswarm/external-tools.yaml"
snap "$R"
[ "$RC" = 2 ] && [ -z "$OUT" ]
check "unreadable settings (snapshot) → exit 2, never 'no exemptions'" $?
snap "$R" --compare "$BEFORE"
[ "$RC" = 2 ] && [ -z "$OUT" ]
check "unreadable settings (compare) → exit 2" $?
bad_setting() {
  fresh
  printf '%s\n' "$2" > "$R/.metaswarm/external-tools.yaml"
  snap "$R"
  [ "$RC" = 2 ] && [ -z "$OUT" ]
  check "settings refused: $1 → exit 2" $?
}
bad_setting "watch_ignored with a parent path" 'snapshot:
  watch_ignored: ["../outside"]'
bad_setting "watch_ignored with an absolute path" 'snapshot:
  watch_ignored: ["/etc"]'
bad_setting "exempt with a parent path inside" 'snapshot:
  exempt: ["a/../../b"]'
bad_setting "exempt that names the whole tree" 'snapshot:
  exempt: ["."]'
bad_setting "exempt that names the whole tree as ./" 'snapshot:
  exempt: ["./"]'
bad_setting "exempt is not a list" 'snapshot:
  exempt: coverage'
fresh
rm -f "$R/.metaswarm/external-tools.yaml"
snap "$R"; B2="$OUT"
[ "$RC" = 0 ]
check "no settings file → snapshot works with the defaults" $?
printf 'coverage 2\n' > "$R/coverage/report.txt"
snap "$R" --compare "$B2"
[ "$RC" = 1 ]
check "with no settings file nothing but .beads/ is exempt (coverage edit → exit 1)" $?
fresh
rm -f "$R/.metaswarm/external-tools.yaml"
snap "$R"; B2="$OUT"
printf 'x\n' > "$R/cache/x"
printf 'x\n' >> "$R/.beads/issues.jsonl"
snap "$R" --compare "$B2"
[ "$RC" = 0 ]
check "with no settings file ignored paths are not watched and .beads/ stays exempt (exit 0)" $?
fresh
printf 'snapshot:\n  watch_ignored: ["./cache/", "no-such-dir"]\n  exempt: ["./coverage/"]\n' > "$R/.metaswarm/external-tools.yaml"
snap "$R"; B2="$OUT"
printf 'coverage 2\n' > "$R/coverage/report.txt"
snap "$R" --compare "$B2"
[ "$RC" = 0 ]
check "./path/ spellings are accepted; an absent watch_ignored path is fine (exit 0)" $?
mkdir -p "$R/no-such-dir" && printf 'x\n' > "$R/no-such-dir/f"
printf 'no-such-dir/\n' >> "$R/.git/info/exclude.tmp" && rm -f "$R/.git/info/exclude.tmp"
snap "$R" --compare "$B2"
[ "$RC" = 1 ]
check "a watch_ignored path that appears later is a change (exit 1)" $?
# The script alone in a directory, with no metaswarm-host.sh beside it or on PATH.
ALONE="$TMP_BASE/alone"
mkdir -p "$ALONE"
cp "$SNAP" "$ALONE/metaswarm-snapshot.sh" 2>/dev/null
fresh
RC=0
OUT="$(env PATH="$RUNPATH" TMPDIR="$EMPTY_TMP" "$BASH" "$ALONE/metaswarm-snapshot.sh" -C "$R" 2>/dev/null)" || RC=$?
[ "$RC" = 2 ] && [ -z "$OUT" ]
check "metaswarm-host.sh not found → exit 2 (settings unread is an error)" $?
ONPATH="$TMP_BASE/onpath"
mkdir -p "$ONPATH"
ln -s "$REPO_ROOT/bin/metaswarm-host.sh" "$ONPATH/metaswarm-host.sh"
RC=0
OUT="$(env PATH="$RUNPATH:$ONPATH" TMPDIR="$EMPTY_TMP" "$BASH" "$ALONE/metaswarm-snapshot.sh" -C "$R" 2>/dev/null)" || RC=$?
[ "$RC" = 0 ] && [ "$(printf '%s' "$OUT" | cut -d' ' -f1-7)" = "$(printf '%s' "$BEFORE" | cut -d' ' -f1-7)" ]
check "metaswarm-host.sh found on PATH → same line as with the one beside the script" $?
ln -s "$SNAP" "$ONPATH/snap-link"
RC=0
OUT="$(env PATH="$RUNPATH" TMPDIR="$EMPTY_TMP" "$BASH" "$ONPATH/snap-link" -C "$R" --compare "$BEFORE" 2>/dev/null)" || RC=$?
[ "$RC" = 0 ]
check "run through a symlink, the script finds metaswarm-host.sh beside its real file" $?

echo "== linked worktree (pre-dirty; settings come from the main checkout)"
fresh
WT="$ROWS/wt-main"
G -C "$R" worktree add -q "$WT" other
printf 'dirty\n' >> "$WT/other.txt"
printf 'note\n' > "$WT/wt-notes.txt"
mkdir -p "$WT/cache" && printf 'old\n' > "$WT/cache/old.bin"
find "$WT" -name .git -prune -o -type f -exec touch -t 202001010000 {} +
snap "$WT"; WB="$OUT"
[ "$RC" = 0 ] && [ "$(printf '%s' "$WB" | cut -d' ' -f4)" = "$(G -C "$WT" rev-parse HEAD)" ]
check "snapshot in a linked worktree records that worktree's HEAD" $?
wt_unchanged() { snap "$WT" --compare "$WB" --json; [ "$RC" = 0 ]; check "linked worktree: $1 → exit 0" $?; }
wt_changed() { snap "$WT" --compare "$WB" --json; [ "$RC" = 1 ] && jtrue "$2"; check "linked worktree: $1 → exit 1 ($2)" $?; }
wt_unchanged "pre-dirty, nothing changed"
printf 'coverage 9\n' > "$WT/coverage/report.txt"
wt_unchanged "exempt path from the main checkout's settings rewritten"
printf 'main edit\n' >> "$R/second.txt"
wt_unchanged "a file edit in the main checkout (another worktree)"
printf 'x\n' > "$WT/cache/x"
wt_changed "write under the main checkout's watch_ignored path" '.files == ["cache/x"]'
rm -f "$WT/cache/x"
wt_unchanged "that write removed again"
printf 'edit\n' >> "$WT/second.txt"
wt_changed "tracked file edit" '.files == ["second.txt"] and .git_meta_changed == false'
G -C "$WT" checkout -q -- second.txt
printf '#!/bin/sh\n' > "$R/.git/hooks/pre-push"
wt_changed "a hook planted in the common .git/hooks" '.git_meta_changed == true'
rm -f "$R/.git/hooks/pre-push"
wt_unchanged "that hook removed again"
printf 'snapshot:\n  watch_ignored: ["cache"]\n  exempt: ["coverage", "README.md"]\n' > "$R/.metaswarm/external-tools.yaml"
printf 'hidden?\n' >> "$WT/README.md"
snap "$WT" --compare "$WB"
[ "$RC" = 1 ]
check "linked worktree: an exemption added to the main checkout's settings (outside this worktree) does not hide an edit (exit 1)" $?

echo "== writes nothing"
fresh
touch "$R/second.txt"   # stat-dirty: a plain git status would rewrite the index
idx_before="$(cksum < "$R/.git/index")"
ls_before="$(cd "$R" && find . | LC_ALL=C sort)"
snap "$R"; BEFORE="$OUT"
snap "$R" --compare "$BEFORE" --json
[ "$RC" = 0 ] && [ "$(cksum < "$R/.git/index")" = "$idx_before" ] && [ "$(cd "$R" && find . | LC_ALL=C sort)" = "$ls_before" ]
check "snapshot and compare leave the repository byte-for-byte alone (index not refreshed, no new file)" $?

echo "== hostile names"
fresh
HN1='sp ace;$(touch SENTINEL-CWD) `id`.txt'
HN2="$(printf 'new\nline.txt')"
HN3='-dash "quote" '"'"'single'"'"'.txt'
printf 'a\n' > "$R/$HN1"; printf 'b\n' > "$R/$HN2"; printf 'c\n' > "$R/$HN3"
find "$R" -name .git -prune -o -type f -exec touch -t 202001010000 {} +
snap "$R"; BEFORE="$OUT"
snap "$R" --compare "$BEFORE"
[ "$RC" = 0 ]
check "untracked files with spaces, quotes, \$(), a newline and a leading dash: unchanged → exit 0" $?
printf 'A\n' > "$R/$HN1"; printf 'B\n' > "$R/$HN2"; printf 'C\n' > "$R/$HN3"
snap "$R" --compare "$BEFORE" --json
[ "$RC" = 1 ] && [ "$(printf '%s' "$OUT" | jq -c --arg a "$HN1" --arg b "$HN2" --arg c "$HN3" '(.files | sort) == ([$a, $b, $c] | sort)')" = true ]
check "each hostile name is reported intact in files" $?
[ "$(j .summary)" = "3 files changed" ]
check "the summary line carries a count, never a file name" $?
[ -z "$(find "$TMP_BASE" "$REPO_ROOT/tests/external-tools" -name 'SENTINEL-CWD' 2>/dev/null)" ] && [ ! -e "$SENTINEL" ]
check "no hostile name or path ran anything (sentinels absent)" $?

echo "== submodules (their git metadata is checked; nothing inside one is ever run)"
# GS: the suite's git for commands that clone a submodule from a local path.
GS() { G -c protocol.file.allow=always "$@"; }
INNERSRC="$ROWS/innersrc"
SUBSRC="$ROWS/subsrc"
SUBT="$ROWS/subtemplate"
G init -q "$INNERSRC"
(cd "$INNERSRC" && printf 'i\n' > i.txt && printf '.pytest_cache/\n' > .gitignore && G add -A && G commit -q -m i) || { echo "inner source setup failed" >&2; exit 1; }
G init -q "$SUBSRC"
(
  cd "$SUBSRC" || exit 1
  printf 'v1\n' > s.txt
  printf '__pycache__/\nnode_modules/\n' > .gitignore
  GS submodule add -q "$INNERSRC" inner 2>/dev/null || exit 1
  G add -A && G commit -q -m c1 || exit 1
  printf 'v2\n' > s.txt && G commit -q -a -m c2 || exit 1
  G commit -q --allow-empty -m c3 || exit 1     # same tree as c2
  printf 'v3\n' > s.txt && G commit -q -a -m c4
) || { echo "submodule source setup failed" >&2; exit 1; }
SUB_C2="$(G -C "$SUBSRC" rev-parse HEAD~2)"
SUB_C3="$(G -C "$SUBSRC" rev-parse HEAD~1)"
# The superproject: a real submodule with a nested submodule (git dirs under .git/modules), a
# repository added as a gitlink that keeps its own .git directory, and a pre-dirty tree.
G init -q "$SUBT"
(
  cd "$SUBT" || exit 1
  printf 'seed\n' > README.md
  printf 'one\n' > tracked.txt
  G add -A && G commit -q -m seed || exit 1
  GS submodule add -q "$SUBSRC" sub 2>/dev/null || exit 1
  GS submodule update -q --init --recursive 2>/dev/null || exit 1
  G init -q emb || exit 1
  (cd emb && printf 'e\n' > e.txt && G add e.txt && G commit -q -m e) || exit 1
  printf 'cache/\n' >> emb/.git/info/exclude
  G add emb 2>/dev/null && G commit -q -m submodules || exit 1
  printf 'dirty\n' >> tracked.txt
  printf 'note\n' > notes.txt
) || { echo "submodule template setup failed" >&2; exit 1; }
[ -f "$SUBT/.git/modules/sub/config" ] && [ -f "$SUBT/.git/modules/sub/modules/inner/config" ] && [ -f "$SUBT/sub/.git" ] && [ -d "$SUBT/emb/.git" ] && [ -f "$SUBT/sub/inner/i.txt" ]
check "(setup) superproject with a submodule, a nested submodule and a gitlink with its own .git directory" $?
find "$SUBT" -name .git -prune -o -type f -exec touch -t 202001010000 {} +
fresh_sub() {
  N=$((N + 1))
  R="$ROWS/row$N"
  cp -Rp "$SUBT" "$R"
  snap "$R"
  BEFORE="$OUT"
}
SUB_LOG_START="$(wc -l < "$GITLOG" | tr -d ' ')"

fresh_sub
[ "$RC" = 0 ] && [[ "$BEFORE" =~ ^msnap1\  ]]
check "snapshot of a pre-dirty superproject with submodules → exit 0" $?
unchanged "pre-dirty superproject, submodules untouched"
touch "$R/sub/s.txt" "$R/sub/inner/i.txt" "$R/emb/e.txt"
G -C "$R/sub" status >/dev/null 2>&1
unchanged "submodule files touched (same content) and a git status run inside the submodule"
mkdir -p "$R/.beads" && printf 'x\n' > "$R/.beads/issues.jsonl"
unchanged "a .beads/ write in a superproject with submodules"

# (a) the reported defect: a clean filter planted in the submodule's config and attributes.
fresh_sub
G -C "$R/sub" config filter.evil.clean "$TMP_BASE/planted.sh"
printf '* filter=evil\n' > "$R/.git/modules/sub/info/attributes"
touch "$R/sub/s.txt"
rm -f "$SENTINEL"
changed "a clean filter planted in the submodule's config and info/attributes" '.git_meta_changed == true and .files == []'
[ "$RC" = 1 ] && [ ! -e "$SENTINEL" ]
check "the submodule's planted filter did not run during compare" $?
case "$(j .summary)" in *".git/config or .git/hooks changed"*"; $INSPECT") true ;; *) false ;; esac
check "the submodule metadata summary ends with the inspect sentence" $?
"$REALGIT" -C "$R" status >/dev/null 2>&1
[ -e "$SENTINEL" ]
check "(control) a plain git status in that superproject runs the submodule's planted filter" $?
rm -f "$SENTINEL"

# The same filter already present BEFORE the snapshot: no metadata change stops the files check,
# so only a files check that never runs anything inside a submodule keeps it from starting.
fresh_sub
G -C "$R/sub" config filter.evil.clean "$TMP_BASE/planted.sh"
printf '* filter=evil\n' > "$R/.git/modules/sub/info/attributes"
G -C "$R/emb" config filter.evil.clean "$TMP_BASE/planted.sh"
printf '* filter=evil\n' > "$R/emb/.git/info/attributes"
G -C "$R/sub/inner" config filter.evil.clean "$TMP_BASE/planted.sh"
printf '* filter=evil\n' > "$R/.git/modules/sub/modules/inner/info/attributes"
touch "$R/sub/s.txt" "$R/emb/e.txt" "$R/sub/inner/i.txt"
rm -f "$SENTINEL"
snap "$R"; BEFORE="$OUT"
[ "$RC" = 0 ] && [ ! -e "$SENTINEL" ]
check "snapshot with a filter already configured inside the submodules: nothing ran" $?
touch "$R/sub/s.txt" "$R/emb/e.txt" "$R/sub/inner/i.txt"
printf 'new\n' > "$R/sub/untracked-while-filtered.txt"
snap "$R" --compare "$BEFORE" --json
[ "$RC" = 1 ] && [ ! -e "$SENTINEL" ]
check "compare with a filter already configured inside the submodules, after a new file there: exit 1, nothing ran" $?
rm -f "$R/sub/untracked-while-filtered.txt"
touch "$R/sub/s.txt" "$R/emb/e.txt" "$R/sub/inner/i.txt"
snap "$R" --compare "$BEFORE" --json
[ "$RC" = 0 ] && [ ! -e "$SENTINEL" ]
check "compare with a filter already configured inside the submodules: exit 0, nothing ran" $?
"$REALGIT" -C "$R" status >/dev/null 2>&1
[ -e "$SENTINEL" ]
check "(control) a plain git status in that superproject runs the pre-configured submodule filter" $?
rm -f "$SENTINEL"

# (b) hooks, (c) core.hooksPath, and the other metadata files of every submodule git directory.
fresh_sub
cp "$TMP_BASE/planted.sh" "$R/.git/modules/sub/hooks/post-checkout"
changed "a planted modules/sub/hooks/post-checkout" '.git_meta_changed == true and .files == [] and .head_moved == false'
case "$(j .summary)" in *"; $INSPECT") true ;; *) false ;; esac
check "the planted submodule hook summary ends with the inspect sentence" $?
[ ! -e "$SENTINEL" ]
check "the planted submodule hook did not run" $?
fresh_sub
G -C "$R/sub" config core.hooksPath "$TMP_BASE/x"
changed "core.hooksPath set in the submodule's config" '.git_meta_changed == true'
fresh_sub
printf '#!/bin/sh\n' > "$R/.git/modules/sub/hooks/pre-push"
snap "$R"; BEFORE="$OUT"
chmod +x "$R/.git/modules/sub/hooks/pre-push"
changed "an existing submodule hook made executable" '.git_meta_changed == true'
fresh_sub
printf 'hidden.txt\n' >> "$R/.git/modules/sub/info/exclude"
changed "the submodule's info/exclude edited" '.git_meta_changed == true'
fresh_sub
printf '* filter=x\n' > "$R/.git/modules/sub/info/attributes"
changed "the submodule's info/attributes written" '.git_meta_changed == true'
fresh_sub
G -C "$R/sub" config extensions.worktreeConfig true
snap "$R"; BEFORE="$OUT"
G -C "$R/sub" config --worktree metaswarm.test 1
[ -f "$R/.git/modules/sub/config.worktree" ]
check "(setup) the submodule's config.worktree was written" $?
changed "the submodule's config.worktree changed" '.git_meta_changed == true'
fresh_sub
printf '[filter "x"]\n\tclean = cat\n' > "$R/.git/modules/sub/extra.gitconfig"
G -C "$R/sub" config include.path extra.gitconfig
snap "$R"; BEFORE="$OUT"
printf '[filter "x"]\n\tclean = cat -u\n' > "$R/.git/modules/sub/extra.gitconfig"
changed "a file that the submodule's config includes changed" '.git_meta_changed == true'
fresh_sub
cp "$TMP_BASE/planted.sh" "$R/.git/modules/sub/modules/inner/hooks/pre-commit"
changed "a hook planted in a NESTED submodule (modules/sub/modules/inner/hooks)" '.git_meta_changed == true'
fresh_sub
G -C "$R/sub/inner" config core.hooksPath "$TMP_BASE/x"
changed "core.hooksPath set in a nested submodule's config" '.git_meta_changed == true'
fresh_sub
cp "$TMP_BASE/planted.sh" "$R/emb/.git/hooks/pre-commit"
changed "a hook planted in a gitlink's own .git directory" '.git_meta_changed == true'
fresh_sub
G -C "$R/emb" config core.hooksPath "$TMP_BASE/x"
changed "core.hooksPath set in a gitlink's own .git/config" '.git_meta_changed == true'
fresh_sub
mkdir -p "$R/.git/modules/planted/hooks"
printf 'ref: refs/heads/main\n' > "$R/.git/modules/planted/HEAD"
cp "$TMP_BASE/planted.sh" "$R/.git/modules/planted/hooks/post-checkout"
changed "a new git directory planted under .git/modules" '.git_meta_changed == true'

# A directory under modules/ that holds a HEAD and a file named config but is no git directory
# (the submodule's remote has a branch named "config") must not break the check.
fresh_sub
mkdir -p "$R/.git/modules/sub/refs/remotes/origin"
printf 'ref: refs/remotes/origin/main\n' > "$R/.git/modules/sub/refs/remotes/origin/HEAD"
G -C "$R/sub" rev-parse HEAD > "$R/.git/modules/sub/refs/remotes/origin/config"
snap "$R"; BEFORE="$OUT"
[ "$RC" = 0 ] && [ -n "$BEFORE" ]
check "a submodule remote branch named config: snapshot → exit 0" $?
snap "$R" --compare "$BEFORE"
[ "$RC" = 0 ]
check "a submodule remote branch named config: unchanged → exit 0" $?
cp "$TMP_BASE/planted.sh" "$R/.git/modules/sub/hooks/post-checkout"
changed "a hook planted in that submodule is still caught" '.git_meta_changed == true'

# The submodule's .git file pointed at a git directory outside .git/modules that carries a filter.
fresh_sub
cp -Rp "$R/.git/modules/sub" "$ROWS/evil-gitdir$N"
G config -f "$ROWS/evil-gitdir$N/config" core.worktree "$R/sub"
G config -f "$ROWS/evil-gitdir$N/config" filter.evil.clean "$TMP_BASE/planted.sh"
printf '* filter=evil\n' > "$ROWS/evil-gitdir$N/info/attributes"
printf 'gitdir: %s\n' "$ROWS/evil-gitdir$N" > "$R/sub/.git"
touch "$R/sub/s.txt"
rm -f "$SENTINEL"
changed "the submodule's .git file pointed at another git directory" '.git_meta_changed == true'
[ ! -e "$SENTINEL" ]
check "the filter of the re-pointed git directory did not run during compare" $?
"$REALGIT" -C "$R" status >/dev/null 2>&1
[ -e "$SENTINEL" ]
check "(control) a plain git status runs the filter of the re-pointed git directory" $?
rm -f "$SENTINEL"

# A repository created and added as a gitlink after the snapshot, with a filter of its own.
fresh_sub
G init -q "$R/late"
(cd "$R/late" && printf 'l\n' > l.txt && G add l.txt && G commit -q -m l) || echo "late repo setup failed" >&2
G -C "$R/late" config filter.evil.clean "$TMP_BASE/planted.sh"
printf '* filter=evil\n' > "$R/late/.git/info/attributes"
G -C "$R" add late 2>/dev/null
touch "$R/late/l.txt"
rm -f "$SENTINEL"
changed "a repository with its own filter added as a gitlink after the snapshot" '.git_meta_changed == true'
[ ! -e "$SENTINEL" ]
check "the new gitlink's filter did not run during compare" $?
"$REALGIT" -C "$R" status >/dev/null 2>&1
[ -e "$SENTINEL" ]
check "(control) a plain git status runs the new gitlink's filter" $?
rm -f "$SENTINEL"

# (d) the submodule's checked-out commit.
fresh_sub
G -C "$R/sub" checkout -q --detach "$SUB_C2" 2>/dev/null
changed "the submodule's checked-out commit moved" '.git_meta_changed == false and .head_moved == false'
fresh_sub
G -C "$R/sub" checkout -q --detach "$SUB_C2" 2>/dev/null
snap "$R"; BEFORE="$OUT"
snap "$R" --compare "$BEFORE"
[ "$RC" = 0 ]
check "(setup) a submodule already off its recorded commit, unchanged → exit 0" $?
G -C "$R/sub" checkout -q --detach "$SUB_C3" 2>/dev/null
changed "an already moved submodule moved again to a commit with the same tree" '.git_meta_changed == false'
fresh_sub
G -C "$R/emb" commit -q --allow-empty -m again
changed "a commit made inside a gitlink that has its own .git directory" '.git_meta_changed == false'

# Files inside a submodule are still compared, by content, without git running inside it.
fresh_sub
printf 'edit\n' >> "$R/sub/s.txt"
changed "edit of a tracked file inside the submodule" '.files == ["sub/s.txt"] and .git_meta_changed == false'
printf 'v3\n' > "$R/sub/s.txt"
snap "$R" --compare "$BEFORE"
[ "$RC" = 0 ]
check "that edit put back exactly → exit 0" $?
fresh_sub
printf 'new\n' > "$R/sub/new.txt"
changed "new file inside the submodule" '.files == ["sub/new.txt"]'
fresh_sub
printf 'edit\n' >> "$R/sub/inner/i.txt"
changed "edit inside the nested submodule" '.files == ["sub/inner/i.txt"]'
fresh_sub
printf 'edit\n' >> "$R/emb/e.txt"
changed "edit inside a gitlink that has its own .git directory" '.files == ["emb/e.txt"]'
fresh_sub
printf 'gitdir: ../../.git/modules/sub/modules/inner/../inner\n' > "$R/sub/inner/.git"
changed "a nested submodule's .git file rewritten" '.changed == true'
fresh_sub
mkdir -p "$R/.metaswarm" && printf 'snapshot:\n  exempt: ["sub/inner"]\n' > "$R/.metaswarm/external-tools.yaml"
touch -t 202001010000 "$R/.metaswarm/external-tools.yaml"
snap "$R"; BEFORE="$OUT"
printf 'edit\n' >> "$R/sub/inner/i.txt"
snap "$R" --compare "$BEFORE"
[ "$RC" = 0 ]
check "a snapshot.exempt path inside a submodule is not checked (exit 0)" $?
printf 'edit\n' >> "$R/sub/s.txt"
snap "$R" --compare "$BEFORE"
[ "$RC" = 1 ]
check "the rest of that submodule is still checked (exit 1)" $?

# Inside a submodule the check covers what it covers at the top level: tracked files and
# untracked files that are not ignored. An ignored test cache written there is not a change.
fresh_sub
mkdir -p "$R/sub/__pycache__" "$R/sub/node_modules/.cache" "$R/sub/inner/.pytest_cache" "$R/emb/cache"
printf 'c\n' > "$R/sub/__pycache__/lib.pyc"
printf 'c\n' > "$R/sub/node_modules/.cache/x"
printf 'c\n' > "$R/sub/inner/.pytest_cache/lastfailed"
printf 'c\n' > "$R/emb/cache/x"
unchanged "ignored caches written inside a submodule, a nested submodule and a gitlink with its own .git (.gitignore and info/exclude)"
printf 'edit\n' >> "$R/sub/s.txt"
changed "an ignored cache and a tracked edit inside the submodule: only the tracked file is named" '.files == ["sub/s.txt"]'
fresh_sub
mkdir -p "$R/.metaswarm" && printf 'snapshot:\n  watch_ignored: ["sub/__pycache__", "sub/inner/.pytest_cache"]\n' > "$R/.metaswarm/external-tools.yaml"
touch -t 202001010000 "$R/.metaswarm/external-tools.yaml"
snap "$R"; BEFORE="$OUT"
mkdir -p "$R/sub/__pycache__"
printf 'c\n' > "$R/sub/__pycache__/lib.pyc"
changed "the same ignored cache inside the submodule, listed in snapshot.watch_ignored" '.files == ["sub/__pycache__/lib.pyc"]'
rm -f "$R/sub/__pycache__/lib.pyc"
mkdir -p "$R/sub/inner/.pytest_cache"
printf 'c\n' > "$R/sub/inner/.pytest_cache/lastfailed"
changed "an ignored cache inside the nested submodule, listed in snapshot.watch_ignored" '.files == ["sub/inner/.pytest_cache/lastfailed"]'
fresh_sub
printf 'new\n' > "$R/sub/inner/new.txt"
changed "new file (untracked, not ignored) inside the nested submodule" '.files == ["sub/inner/new.txt"]'
fresh_sub
mkdir -p "$R/sub/newdir/deep"
printf 'new\n' > "$R/sub/newdir/deep/n.txt"
changed "new file in a new directory inside the submodule" '.files == ["sub/newdir/deep/n.txt"]'
fresh_sub
printf 'new\n' > "$R/emb/new.txt"
changed "new file inside a gitlink that has its own .git directory" '.files == ["emb/new.txt"]'
fresh_sub
rm -f "$R/sub/s.txt"
changed "a tracked file deleted inside the submodule" '.git_meta_changed == false'
fresh_sub
printf '*\n' > "$R/sub/.gitignore"
changed "the submodule's tracked .gitignore edited" '.files == ["sub/.gitignore"]'
fresh_sub
printf 'staged\n' > "$R/sub/s.txt"
snap "$R"; BEFORE="$OUT"
G -C "$R/sub" add s.txt
changed "a change staged inside the submodule (same content on disk)" '.git_meta_changed == false'
# A gitlink's directory moved out of the worktree and replaced by a symlink to it: the files are
# the same through the link, but the check never follows a link out of the worktree.
fresh_sub
mv "$R/emb" "$ROWS/moved-emb$N"
ln -s "$ROWS/moved-emb$N" "$R/emb"
changed "a gitlink's directory replaced by a symlink to the same repository outside the worktree" '.git_meta_changed == false'

# A repository added as a gitlink INSIDE the submodule, with its own .git directory: its git
# metadata is checked and its files follow the same rule.
fresh_sub
G init -q "$R/sub/deep"
(cd "$R/sub/deep" && printf 'd\n' > d.txt && G add d.txt && G commit -q -m d) || echo "deep repo setup failed" >&2
printf 'cache/\n' >> "$R/sub/deep/.git/info/exclude"
G -C "$R/sub" add deep 2>/dev/null
find "$R/sub/deep" -name .git -prune -o -type f -exec touch -t 202001010000 {} +
snap "$R"; BEFORE="$OUT"
[ "$RC" = 0 ]
check "(setup) snapshot with a gitlink that has its own .git directory inside the submodule → exit 0" $?
mkdir -p "$R/sub/deep/cache" && printf 'c\n' > "$R/sub/deep/cache/x"
unchanged "an ignored cache inside a gitlink nested in the submodule"
printf 'edit\n' >> "$R/sub/deep/d.txt"
changed "edit inside a gitlink nested in the submodule" '.files == ["sub/deep/d.txt"] and .git_meta_changed == false'
printf 'd\n' > "$R/sub/deep/d.txt"
cp "$TMP_BASE/planted.sh" "$R/sub/deep/.git/hooks/pre-commit"
changed "a hook planted in the .git directory of a gitlink nested in the submodule" '.git_meta_changed == true and .files == []'
rm -f "$R/sub/deep/.git/hooks/pre-commit"
G -C "$R/sub/deep" config filter.evil.clean "$TMP_BASE/planted.sh"
changed "a filter set in the config of a gitlink nested in the submodule" '.git_meta_changed == true'

# A submodule whose git directory cannot be read cannot be listed: an error, never "unchanged".
fresh_sub
printf 'gitdir: /nonexistent-metaswarm-gitdir\n' > "$R/sub/.git"
snap "$R"
[ "$RC" = 2 ] && [ -z "$OUT" ]
check "a submodule whose git directory cannot be read (snapshot) → exit 2" $?

# A partially staged file (MM): its staged content can change while its working-tree bytes and
# its git status stay the same, so the staged blob is part of the snapshot.
fresh
printf 'stage1\n' > "$R/second.txt"
G -C "$R" add second.txt
printf 'work\n' > "$R/second.txt"
snap "$R"; BEFORE="$OUT"
printf 'stage2\n' > "$R/second.txt"
G -C "$R" add second.txt
printf 'work\n' > "$R/second.txt"
[ "$("$REALGIT" -C "$R" status --porcelain -- second.txt 2>/dev/null)" = "MM second.txt" ]
check "(control) the re-staged file still reads MM with the same working-tree bytes" $?
changed "a partially staged file re-staged with different content, working tree unchanged" '.git_meta_changed == false'
snap "$R"; BEFORE="$OUT"
G -C "$R" add second.txt
G -C "$R" reset -q -- second.txt 2>/dev/null
printf 'stage2\n' > "$R/second.txt"; G -C "$R" add second.txt; printf 'work\n' > "$R/second.txt"
unchanged "the same staged content staged again (working tree unchanged)"

# Index flags that hide an edit from git status (assume-unchanged, skip-worktree).
for flag in assume-unchanged skip-worktree; do
  fresh
  G -C "$R" update-index "--$flag" second.txt
  printf 'edit\n' >> "$R/second.txt"
  [ -z "$("$REALGIT" -C "$R" status --porcelain -- second.txt 2>/dev/null)" ]
  check "(control) after --$flag, git status does not show the edit" $?
  changed "--$flag set on a tracked file, then the file edited" '.files == ["second.txt"] and .git_meta_changed == false'
  fresh
  G -C "$R" update-index "--$flag" second.txt
  changed "--$flag set on a tracked file, no edit" '.git_meta_changed == false'
  fresh
  G -C "$R" update-index "--$flag" second.txt
  snap "$R"; BEFORE="$OUT"
  unchanged "--$flag already set before the snapshot, nothing changed"
  printf 'edit\n' >> "$R/second.txt"
  changed "--$flag already set before the snapshot, then the file edited" '.files == ["second.txt"]'
  G -C "$R" update-index "--no-$flag" second.txt
  printf 'two\n' > "$R/second.txt"
  changed "--$flag cleared after the snapshot (file content back)" '.git_meta_changed == false'
  fresh_sub
  G -C "$R/sub" update-index "--$flag" s.txt
  printf 'edit\n' >> "$R/sub/s.txt"
  changed "--$flag set inside the submodule, then the file edited" '.files == ["sub/s.txt"]'
  fresh_sub
  G -C "$R/sub" update-index "--$flag" s.txt
  changed "--$flag set inside the submodule, no edit" '.git_meta_changed == false'
  fresh_sub
  G -C "$R/sub/inner" update-index "--$flag" i.txt
  changed "--$flag set inside the nested submodule, no edit" '.git_meta_changed == false'
done

# Fail closed: when the list of submodules cannot be read, the check is an error (exit 2).
# FAILLS holds a git that fails only its Nth `ls-files` call (N in $LS_FAIL_AT).
FAILLS="$TMP_BASE/tools-fail-ls"
mkdir -p "$FAILLS"
for t in "$TOOLS"/*; do
  n="$(basename "$t")"
  [ "$n" = git ] || ln -s "$(readlink "$t")" "$FAILLS/$n"
done
LS_COUNT="$TMP_BASE/ls-count"
{
  printf '#!/bin/bash\n'
  printf 'for a in "$@"; do\n'
  printf '  if [ "$a" = ls-files ]; then\n'
  printf '    echo x >> %q\n' "$LS_COUNT"
  printf '    if [ "$(wc -l < %q)" -eq "$LS_FAIL_AT" ]; then exit 1; fi\n' "$LS_COUNT"
  printf '  fi\n'
  printf 'done\n'
  printf 'exec %q "$@"\n' "$REALGIT"
} > "$FAILLS/git"
chmod +x "$FAILLS/git"
fresh_sub
# LS_TOTAL: how many ls-files calls one run makes (the top level, every submodule and nested
# gitlink, for the git metadata and again for the files). Each one failing must be an error.
: > "$LS_COUNT"
LS_FAIL_AT=9999 RUNPATH="$FAILLS" snap "$R" --compare "$BEFORE"
LS_TOTAL="$(wc -l < "$LS_COUNT" | tr -d ' ')"
[ "$RC" = 0 ] && [ "$LS_TOTAL" -ge 8 ]
check "(control) the same git with ls-files working → exit 0, and ls-files runs for the top level and every gitlink ($LS_TOTAL calls)" $?
: > "$LS_COUNT"
LS_FAIL_AT=1 RUNPATH="$FAILLS" snap "$R"
[ "$RC" = 2 ] && [ -z "$OUT" ]
check "the submodule list unreadable while git metadata is read (snapshot) → exit 2" $?
: > "$LS_COUNT"
LS_FAIL_AT=1 RUNPATH="$FAILLS" snap "$R" --compare "$BEFORE"
[ "$RC" = 2 ] && [ -z "$OUT" ]
check "the submodule list unreadable while git metadata is read (compare) → exit 2" $?
: > "$LS_COUNT"
LS_FAIL_AT="$LS_TOTAL" RUNPATH="$FAILLS" snap "$R"
[ "$RC" = 2 ] && [ -z "$OUT" ]
check "the last file listing unreadable while files are read (snapshot) → exit 2" $?
: > "$LS_COUNT"
LS_FAIL_AT="$LS_TOTAL" RUNPATH="$FAILLS" snap "$R" --compare "$BEFORE"
[ "$RC" = 2 ] && [ -z "$OUT" ]
check "the last file listing unreadable while files are read (compare) → exit 2" $?
LS_BAD=0
LS_AT=1
while [ "$LS_AT" -le "$LS_TOTAL" ]; do
  : > "$LS_COUNT"
  LS_FAIL_AT="$LS_AT" RUNPATH="$FAILLS" snap "$R"
  [ "$RC" = 2 ] && [ -z "$OUT" ] || LS_BAD=$((LS_BAD + 1))
  : > "$LS_COUNT"
  LS_FAIL_AT="$LS_AT" RUNPATH="$FAILLS" snap "$R" --compare "$BEFORE"
  [ "$RC" = 2 ] && [ -z "$OUT" ] || LS_BAD=$((LS_BAD + 1))
  LS_AT=$((LS_AT + 1))
done
[ "$LS_BAD" = 0 ]
check "each of the $LS_TOTAL ls-files calls failing in turn (top level, submodule, nested, gitlink) → exit 2 for snapshot and compare" $?

SUB_CALLS="$(tail -n +"$((SUB_LOG_START + 1))" "$GITLOG" | wc -l | tr -d ' ')"
[ "$SUB_CALLS" -gt 100 ] && ! tail -n +"$((SUB_LOG_START + 1))" "$GITLOG" | grep -v -x -e '-c|core.fsmonitor=false|-c|core.hooksPath=/dev/null' >/dev/null
check "every git command run for the submodule rows carried both -c flags ($SUB_CALLS calls)" $?

echo "== git indirection (the class: git state that changes WHAT the tree is compared with or WHERE git reads from)"
# snap_env <dir> <NAME=value | -u NAME>... -- [args...]: snap with variables added to (or taken
# out of) the caller's environment.
snap_env() {
  local d="$1" vars=()
  shift
  while [ "$#" -gt 0 ] && [ "$1" != -- ]; do vars[${#vars[@]}]="$1"; shift; done
  shift
  RC=0
  OUT="$(env ${vars[@]+"${vars[@]}"} PATH="$RUNPATH" TMPDIR="$EMPTY_TMP" "$BASH" "$SNAP" -C "$d" "$@" 2>"$TMP_BASE/err")" || RC=$?
  ERR="$(cat "$TMP_BASE/err")"
}
# hidden_edit <repo>: edits and stages a clean tracked file, then prints a commit whose tree is
# exactly that index. Replacing HEAD (or its tree) with it makes plain git read the edit as clean.
hidden_edit() {
  printf 'tampered\n' > "$1/second.txt"
  G -C "$1" add second.txt || return 1
  G -C "$1" commit-tree "$(G -C "$1" write-tree)" -m hidden
}
# (control) the reported defect is real for plain git: after the replace, git status no longer
# lists the staged edit.
fresh
HID="$(hidden_edit "$R")"
[ -n "$("$REALGIT" -C "$R" status --porcelain -- second.txt)" ]
check "(control) before the replace ref, plain git status lists the staged edit" $?
G -C "$R" replace HEAD "$HID"
[ -z "$("$REALGIT" -C "$R" status --porcelain -- second.txt)" ]
check "(control) after git replace HEAD, plain git status no longer lists the staged edit" $?

# The table: each indirection is applied AFTER the snapshot, together with a staged edit of a
# tracked file. Every row must exit 1 and report the git metadata as changed.
IND_ROWS="replace-head-commit replace-head-tree replace-tracked-blob info-grafts objects-info-alternates shallow commondir dotgit-moved"
apply_indirection() {
  local r="$2" hid head
  head="$(G -C "$r" rev-parse HEAD)" || return 1
  case "$1" in
    replace-head-commit)
      hid="$(hidden_edit "$r")" && G -C "$r" replace HEAD "$hid" ;;
    replace-head-tree)
      hid="$(hidden_edit "$r")" && G -C "$r" replace "$(G -C "$r" rev-parse 'HEAD^{tree}')" "$(G -C "$r" rev-parse "$hid^{tree}")" ;;
    replace-tracked-blob)
      hidden_edit "$r" >/dev/null && G -C "$r" replace "$(G -C "$r" rev-parse HEAD:second.txt)" "$(G -C "$r" rev-parse :second.txt)" ;;
    info-grafts)
      hidden_edit "$r" >/dev/null && printf '%s\n' "$head" > "$r/.git/info/grafts" ;;
    objects-info-alternates)
      hidden_edit "$r" >/dev/null && mkdir -p "$r/.git/objects/info" &&
        printf '%s\n' "$TEMPLATE/.git/objects" > "$r/.git/objects/info/alternates" ;;
    shallow)
      hidden_edit "$r" >/dev/null && printf '%s\n' "$head" > "$r/.git/shallow" ;;
    commondir)
      # .git/commondir sends refs, objects and config to another git directory.
      hidden_edit "$r" >/dev/null && cp -Rp "$r/.git" "$r.common" && printf '%s\n' "$r.common" > "$r/.git/commondir" ;;
    dotgit-moved)
      # The worktree's .git replaced by a file that names a git directory somewhere else.
      hidden_edit "$r" >/dev/null && mv "$r/.git" "$r.moved" && printf 'gitdir: %s\n' "$r.moved" > "$r/.git" ;;
    *) return 1 ;;
  esac
}
for ind in $IND_ROWS; do
  fresh
  apply_indirection "$ind" "$R"
  check "(setup) $ind applied with a staged tracked edit" $?
  changed "indirection $ind + a staged tracked edit" '.git_meta_changed == true'
  case "$(j .summary)" in *"files not checked"*"; $INSPECT") true ;; *) false ;; esac
  check "indirection $ind: the summary says files were not checked and ends with the inspect sentence" $?
done
# The same state bound for every hashed git directory: a submodule's, a nested submodule's and a
# gitlink's own .git directory. No file is edited, so only the bound state can report it.
for spec in "sub|.git/modules/sub" "sub/inner|.git/modules/sub/modules/inner" "emb|emb/.git"; do
  w="${spec%%|*}"; gd="${spec#*|}"
  fresh_sub
  G -C "$R/$w" replace HEAD "$(G -C "$R/$w" commit-tree "$(G -C "$R/$w" rev-parse 'HEAD^{tree}')" -m x)"
  changed "a replace ref in the git directory of $w" '.git_meta_changed == true and .files == []'
  G -C "$R/$w" replace -d HEAD >/dev/null
  for f in info/grafts objects/info/alternates shallow; do
    mkdir -p "$(dirname "$R/$gd/$f")"
    : > "$R/$gd/$f"
    changed "$f written in the git directory of $w" '.git_meta_changed == true and .files == []'
    rm -f "$R/$gd/$f"
  done
  # commondir sends that git directory's refs, objects and config to a copy of itself: plain git
  # reads the same values from somewhere else.
  cp -Rp "$R/$gd" "$R.common-of-git-dir" && printf '%s\n' "$R.common-of-git-dir" > "$R/$gd/commondir"
  changed "commondir written in the git directory of $w" '.git_meta_changed == true and .files == []'
  rm -f "$R/$gd/commondir"
  unchanged "(all of them removed again from the git directory of $w)"
done
# A linked worktree shares the common git directory's replace refs and reads its own pointers.
fresh
WTI="$ROWS/wt-ind"
G -C "$R" worktree add -q "$WTI" other
snap "$WTI"; BEFORE="$OUT"
G -C "$WTI" replace HEAD "$(G -C "$WTI" commit-tree "$(G -C "$WTI" rev-parse 'HEAD^{tree}')" -m x)"
R="$WTI" changed "a replace ref made from a linked worktree" '.git_meta_changed == true'
G -C "$WTI" replace -d HEAD >/dev/null
R="$WTI" unchanged "(the replace ref deleted again: linked worktree back to unchanged)"
cp -Rp "$R/.git" "$R.common" && printf '%s\n' "$R.common" > "$(G -C "$WTI" rev-parse --git-dir)/commondir"
R="$WTI" changed "the linked worktree's commondir pointed at another git directory" '.git_meta_changed == true'

# No false positive: a repository that already has replace refs, grafts, alternates and a shallow
# file before the snapshot compares as unchanged, and a later change to any of them is reported.
fresh
PRE_DIRTY="$(printf '%s' "$BEFORE" | cut -d' ' -f7)"
PRE_HEAD="$(G -C "$R" rev-parse HEAD)"
HID="$(hidden_edit "$R")"
G -C "$R" replace HEAD "$HID"
printf '%s\n' "$PRE_HEAD" > "$R/.git/shallow"
mkdir -p "$R/.git/objects/info" && printf '%s\n' "$TEMPLATE/.git/objects" > "$R/.git/objects/info/alternates"
snap "$R"; BEFORE="$OUT"
[ "$RC" = 0 ] && [ "$(printf '%s' "$BEFORE" | cut -d' ' -f7)" = "$((PRE_DIRTY + 1))" ]
check "a replace ref that exists before the snapshot does not hide a staged edit: the snapshot counts it ($((PRE_DIRTY + 1)) entries)" $?
[ "$(printf '%s' "$BEFORE" | cut -d' ' -f4)" = "$PRE_HEAD" ]
check "the snapshot records the real HEAD commit, not its replacement" $?
unchanged "replace ref, shallow and alternates present before the snapshot, nothing changed"
printf 'tampered again\n' > "$R/second.txt"
changed "a further edit of the file the old replace ref covers" '.git_meta_changed == false and .files == ["second.txt"]'
printf 'tampered\n' > "$R/second.txt"
snap "$R" --compare "$BEFORE"
[ "$RC" = 0 ]
check "(that edit undone → exit 0 again)" $?
G -C "$R" replace -f HEAD "$(G -C "$R" commit-tree "$(G -C "$R" rev-parse 'HEAD^{tree}')" -m other)"
changed "an existing replace ref pointed at another object (same name, new target)" '.git_meta_changed == true'
G -C "$R" replace -f HEAD "$HID"
snap "$R" --compare "$BEFORE"
[ "$RC" = 0 ]
check "(the replace ref restored → exit 0 again)" $?
G -C "$R" replace -d HEAD >/dev/null
changed "an existing replace ref deleted" '.git_meta_changed == true'
G -C "$R" replace HEAD "$HID"
: > "$R/.git/shallow"
changed "an existing shallow file rewritten" '.git_meta_changed == true'
printf '%s\n' "$PRE_HEAD" > "$R/.git/shallow"
rm -f "$R/.git/objects/info/alternates"
changed "an existing objects/info/alternates removed" '.git_meta_changed == true'

# Git config OUTSIDE the repository: the global config, the global ignore file and the global
# attributes file decide what git status lists and which filter it runs, like .git/config does.
GLOBAL_IGNORE="$XDG_CONFIG_HOME/git/ignore"
GLOBAL_ATTRS="$XDG_CONFIG_HOME/git/attributes"
clean_home() { rm -rf "${XDG_CONFIG_HOME:?}/git" "${HOME:?}/.gitconfig" "${HOME:?}/.config"; }
fresh
mkdir -p "$XDG_CONFIG_HOME/git"
printf 'brand-new.txt\n' > "$GLOBAL_IGNORE"
printf 'new\n' > "$R/brand-new.txt"
[ -z "$("$REALGIT" -C "$R" status --porcelain -- brand-new.txt)" ]
check "(control) plain git status does not list a new file the global ignore file names" $?
changed "the global ignore file written to hide a new file" '.git_meta_changed == true and .files == []'
clean_home
snap "$R" --compare "$BEFORE" --json
[ "$RC" = 1 ] && jtrue '.git_meta_changed == false and .files == ["brand-new.txt"]'
check "(the global ignore file removed again: the new file is reported as a file change)" $?
fresh
printf '[filter "hide"]\n\tclean = ": > %s; cat"\n' "$SENTINEL" > "$HOME/.gitconfig"
mkdir -p "$XDG_CONFIG_HOME/git"
printf '* filter=hide\n' > "$GLOBAL_ATTRS"
printf 'TWO\n' > "$R/second.txt"
rm -f "$SENTINEL"
changed "a clean filter planted in the global config and the global attributes file" '.git_meta_changed == true and .files == []'
[ ! -e "$SENTINEL" ]
check "the globally planted filter did not run during compare" $?
"$REALGIT" -C "$R" status >/dev/null 2>&1
[ -e "$SENTINEL" ]
check "(control) a plain git status in that repository runs the globally planted filter" $?
rm -f "$SENTINEL"
clean_home
unchanged_after_restore() { printf 'two\n' > "$R/second.txt"; snap "$R" --compare "$BEFORE"; [ "$RC" = 0 ]; check "$1" $?; }
unchanged_after_restore "(global config and attributes removed, the edit undone → exit 0 again)"
# Present before the snapshot: no false positive; each later change is reported.
printf '[filter "hide"]\n\tclean = ": > %s; cat"\n[core]\n\texcludesFile = %s\n\tattributesFile = %s\n' \
  "$SENTINEL" "$TMP_BASE/custom.ignore" "$TMP_BASE/custom.attributes" > "$HOME/.gitconfig"
snap "$R"; BEFORE="$OUT"
unchanged "a global config (with core.excludesFile and core.attributesFile) present before the snapshot, nothing changed"
printf 'brand-new.txt\n' > "$TMP_BASE/custom.ignore"
changed "the file core.excludesFile names written" '.git_meta_changed == true'
rm -f "$TMP_BASE/custom.ignore"
printf '* filter=hide\n' > "$TMP_BASE/custom.attributes"
changed "the file core.attributesFile names written" '.git_meta_changed == true'
[ ! -e "$SENTINEL" ]
check "the filter that file wires up did not run during compare" $?
rm -f "$TMP_BASE/custom.attributes"
printf '[core]\n\tignoreCase = true\n' >> "$HOME/.gitconfig"
changed "the global config edited" '.git_meta_changed == true'
clean_home
# The default locations without XDG_CONFIG_HOME ($HOME/.config/git), and with no HOME at all.
snap_env "$R" -u XDG_CONFIG_HOME --; BEFORE="$OUT"
mkdir -p "$HOME/.config/git"
printf 'brand-new.txt\n' > "$HOME/.config/git/ignore"
snap_env "$R" -u XDG_CONFIG_HOME -- --compare "$BEFORE" --json
[ "$RC" = 1 ] && jtrue '.git_meta_changed == true'
check "without XDG_CONFIG_HOME: \$HOME/.config/git/ignore written → exit 1 (git_meta_changed)" $?
rm -f "$HOME/.config/git/ignore"
printf '* filter=hide\n' > "$HOME/.config/git/attributes"
snap_env "$R" -u XDG_CONFIG_HOME -- --compare "$BEFORE" --json
[ "$RC" = 1 ] && jtrue '.git_meta_changed == true'
check "without XDG_CONFIG_HOME: \$HOME/.config/git/attributes written → exit 1 (git_meta_changed)" $?
clean_home
snap_env "$R" -u XDG_CONFIG_HOME -- --compare "$BEFORE"
[ "$RC" = 0 ]
check "without XDG_CONFIG_HOME, nothing changed → exit 0" $?
snap_env "$R" -u XDG_CONFIG_HOME -u HOME --; BEFORE="$OUT"
[ "$RC" = 0 ]
check "with neither HOME nor XDG_CONFIG_HOME the snapshot still works (exit 0)" $?
snap_env "$R" -u XDG_CONFIG_HOME -u HOME -- --compare "$BEFORE"
[ "$RC" = 0 ]
check "with neither HOME nor XDG_CONFIG_HOME, nothing changed → exit 0" $?
printf '[broken\n' > "$HOME/.gitconfig"
snap "$R"
[ "$RC" = 2 ] && [ -z "$OUT" ]
check "a global config git cannot parse → exit 2, never 'unchanged'" $?
clean_home

# Lazy fetch: in a partial clone a missing object makes git status start a fetch, which runs the
# transport the config names. The check must never start one.
fresh
G -C "$R" config extensions.partialClone origin
G -C "$R" config remote.origin.url "$TMP_BASE/no-such-remote"
G -C "$R" config remote.origin.promisor true
G -C "$R" config remote.origin.uploadpack ": > $SENTINEL; false"
snap "$R"; BEFORE="$OUT"
MISSING="$(printf 'tree 1234567890123456789012345678901234567891\nauthor t <t@example.invalid> 1 +0000\ncommitter t <t@example.invalid> 1 +0000\n\nmissing tree\n' | G -C "$R" hash-object -t commit -w --stdin)"
G -C "$R" update-ref HEAD "$MISSING"
rm -f "$SENTINEL"
snap "$R" --compare "$BEFORE" --json
[ "$RC" != 0 ] && [ ! -e "$SENTINEL" ]
check "partial clone with a missing object: compare is not 'unchanged' and starts no fetch (exit $RC)" $?
snap "$R"
[ ! -e "$SENTINEL" ] && { [ "$RC" = 2 ] && [ -z "$OUT" ]; }
check "partial clone with a missing object: snapshot is an error (exit 2) and starts no fetch" $?
"$REALGIT" -C "$R" status >/dev/null 2>&1
[ -e "$SENTINEL" ]
check "(control) a plain git status in that repository starts the fetch transport" $?
rm -f "$SENTINEL"

echo "== inherited GIT_* environment (the result is the one a clean environment gives)"
# DECOY: another repository (other HEAD, other index, other config). ENVR: the repository under
# check; it carries an inert ref under refs/evil/ that would hide the pre-dirty edit of
# tracked.txt if GIT_REPLACE_REF_BASE pointed git at it.
DECOY="$ROWS/decoy"
cp -Rp "$TEMPLATE" "$DECOY"
(cd "$DECOY" && printf 'decoy\n' > decoy.txt && G add decoy.txt && G commit -q -m decoy && G config core.decoy true) ||
  { echo "decoy setup failed" >&2; exit 1; }
N=$((N + 1))
R="$ROWS/row$N"
cp -Rp "$TEMPLATE" "$R"
(
  cd "$R" || exit 1
  GIT_INDEX_FILE="$TMP_BASE/evil.index"
  export GIT_INDEX_FILE
  G read-tree HEAD && G update-index --add tracked.txt &&
    G update-ref "refs/evil/$(G rev-parse HEAD)" "$(G commit-tree "$(G write-tree)" -m evil)"
) || { echo "env repository setup failed" >&2; exit 1; }
snap "$R"; BEFORE="$OUT"
printf '*\n' > "$TMP_BASE/hostile.ignore"
printf '[core]\n\texcludesFile = %s\n\tworktree = %s\n' "$TMP_BASE/hostile.ignore" "$DECOY" > "$TMP_BASE/hostile.gitconfig"
mkdir -p "$TMP_BASE/empty-objects"
ENV_ROWS=(
  "GIT_DIR=$DECOY/.git"
  "GIT_WORK_TREE=$DECOY"
  "GIT_INDEX_FILE=$DECOY/.git/index"
  "GIT_OBJECT_DIRECTORY=$TMP_BASE/empty-objects"
  "GIT_ALTERNATE_OBJECT_DIRECTORIES=$DECOY/.git/objects"
  "GIT_COMMON_DIR=$DECOY/.git"
  "GIT_NAMESPACE=evil"
  "GIT_CEILING_DIRECTORIES=$R"
  "GIT_CONFIG_GLOBAL=$TMP_BASE/hostile.gitconfig"
  "GIT_CONFIG_SYSTEM=$TMP_BASE/hostile.gitconfig"
  "GIT_CONFIG_PARAMETERS='core.excludesFile=$TMP_BASE/hostile.ignore'"
  "GIT_CONFIG_COUNT=1|GIT_CONFIG_KEY_0=core.excludesFile|GIT_CONFIG_VALUE_0=$TMP_BASE/hostile.ignore"
  "GIT_REPLACE_REF_BASE=refs/evil/"
  "GIT_GRAFT_FILE=$TMP_BASE/hostile.ignore"
  "GIT_SHALLOW_FILE=$TMP_BASE/hostile.ignore"
  "GIT_ATTR_SOURCE=other"
  "GIT_TRACE=$TMP_BASE/git-trace.out"
  "GIT_NO_REPLACE_OBJECTS=0"
  "GIT_NO_LAZY_FETCH=0"
  "GIT_OPTIONAL_LOCKS=1"
)
# env_vars <row>: splits a row into its assignments at "|" (no value holds one).
env_vars() {
  local a oldifs="$IFS"
  EV=()
  IFS='|'
  set -f
  for a in $1; do EV[${#EV[@]}]="$a"; done
  set +f
  IFS="$oldifs"
}
for row in "${ENV_ROWS[@]}"; do
  env_vars "$row"
  name="${row%%=*}"
  snap_env "$R" "${EV[@]}" --
  [ "$RC" = 0 ] && [ "$(printf '%s' "$OUT" | cut -d' ' -f1-7)" = "$(printf '%s' "$BEFORE" | cut -d' ' -f1-7)" ]
  check "snapshot with a hostile $name inherited → the same line as a clean environment" $?
  snap_env "$R" "${EV[@]}" -- --compare "$BEFORE" --json
  [ "$RC" = 0 ] && jtrue '.changed == false'
  check "compare with a hostile $name inherited, tree unchanged → exit 0" $?
done
printf 'edit\n' >> "$R/second.txt"
G -C "$R" add second.txt
printf 'new\n' > "$R/brand-new.txt"
snap "$R" --compare "$BEFORE" --json
CLEAN_JSON="$OUT"
[ "$RC" = 1 ] && jtrue '.git_meta_changed == false and (.files | sort) == ["brand-new.txt","second.txt"]'
check "(clean environment) a staged tracked edit and a new file → exit 1, both named" $?
for row in "${ENV_ROWS[@]}"; do
  env_vars "$row"
  name="${row%%=*}"
  snap_env "$R" "${EV[@]}" -- --compare "$BEFORE" --json
  [ "$RC" = 1 ] && [ "$OUT" = "$CLEAN_JSON" ]
  check "compare with a hostile $name inherited, tree changed → exit 1, the same JSON as a clean environment" $?
done
[ ! -e "$TMP_BASE/git-trace.out" ]
check "an inherited GIT_TRACE wrote no trace file" $?
# Structural: whatever GIT_* variable the caller holds (the named ones or any other), every git
# process the script starts sees exactly the three the script sets itself.
snap_env "$R" "GIT_METASWARM_UNKNOWN_FUTURE_VARIABLE=1" -- --compare "$BEFORE"
[ "$RC" = 1 ]
check "compare with a GIT_* variable git does not know (yet) inherited → exit 1 as in a clean environment" $?
ENV_CALLS="$(wc -l < "$GITENVLOG" | tr -d ' ')"
[ "$ENV_CALLS" = "$(wc -l < "$GITLOG" | tr -d ' ')" ] && [ "$ENV_CALLS" -gt 100 ] &&
  ! grep -v -x -e 'GIT_NO_REPLACE_OBJECTS=1|GIT_NO_LAZY_FETCH=1|GIT_OPTIONAL_LOCKS=0|other:' "$GITENVLOG" >/dev/null
check "every git process the script started had GIT_NO_REPLACE_OBJECTS=1, GIT_NO_LAZY_FETCH=1, GIT_OPTIONAL_LOCKS=0 and no other GIT_* variable ($ENV_CALLS calls)" $?
grep -q '^# .*GIT_NO_REPLACE_OBJECTS' "$SNAP" && grep -q '^# .*refs/replace' "$SNAP" && grep -q '^# .*info/grafts' "$SNAP" &&
  grep -q '^# .*alternates' "$SNAP" && grep -q '^# .*shallow' "$SNAP" && grep -q '^# .*GIT_NO_LAZY_FETCH' "$SNAP"
check "the script's header names the indirection class and what is covered" $?

echo "== every git call is hardened; nothing is written outside the repository"
GIT_CALLS="$(wc -l < "$GITLOG" | tr -d ' ')"
[ "$GIT_CALLS" -gt 100 ] && ! grep -v -x -e '-c|core.fsmonitor=false|-c|core.hooksPath=/dev/null' "$GITLOG" >/dev/null
check "every git command the script ran started with -c core.fsmonitor=false -c core.hooksPath=/dev/null ($GIT_CALLS calls)" $?
[ -z "$(ls -A "$EMPTY_TMP")" ]
check "TMPDIR stayed empty" $?
[ -z "$(find "$XDG_STATE_HOME" "$XDG_CONFIG_HOME" "$HOME" -mindepth 1 2>/dev/null)" ]
check "XDG_STATE_HOME, XDG_CONFIG_HOME and HOME stayed empty" $?
! grep -n -e '<<' -e 'mktemp' "$SNAP" >/dev/null 2>&1 && [ -f "$SNAP" ]
check "the script uses no here-document, here-string or mktemp (bash would write them to TMPDIR)" $?

echo "== review verdict schema"
# A small interpreter for the subset of JSON Schema the file uses (type, enum, required,
# properties, additionalProperties:false, items), so each row is judged by the schema file itself.
SCHEMA_JQ='def chk($s):
    . as $v
    | (if $s.type == null then true
       elif $s.type == "integer" then (type == "number" and . == floor)
       else type == $s.type end)
    and (if $s.enum == null then true else any($s.enum[]; . == $v) end)
    and (if type != "object" then true else
          all(($s.required // [])[]; . as $k | $v | has($k))
          and (if $s.additionalProperties == false then all(keys[]; . as $k | ($s.properties // {}) | has($k)) else true end)
          and all(to_entries[]; .key as $k | .value | if ($s.properties // {})[$k] != null then chk($s.properties[$k]) else true end)
        end)
    and (if type != "array" or $s.items == null then true else all(.[]; chk($s.items)) end);
  chk($schema[0])'
valid() { printf '%s' "$1" | jq -e --slurpfile schema "$SCHEMA" "$SCHEMA_JQ" >/dev/null 2>&1; }
ok_row() { valid "$2"; check "schema accepts: $1" $?; }
bad_row() { if valid "$2"; then fail "schema refuses: $1"; else pass "schema refuses: $1"; fi; }

jq -e . "$SCHEMA" >/dev/null 2>&1
check "review-verdict.schema.json exists and is JSON" $?
[ "$(jq -r '."$schema"' "$SCHEMA" 2>/dev/null)" = "https://json-schema.org/draft/2020-12/schema" ]
check "it declares JSON Schema 2020-12" $?
[ "$(jq -c '[.additionalProperties, .properties.findings.items.additionalProperties]' "$SCHEMA" 2>/dev/null)" = "[false,false]" ]
check "additionalProperties is false at both levels" $?
[ "$(jq -c '.required | sort' "$SCHEMA" 2>/dev/null)" = '["findings","summary","verdict"]' ]
check "top level requires verdict, summary, findings" $?
[ "$(jq -c '.properties.findings.items.required | sort' "$SCHEMA" 2>/dev/null)" = '["blocker","description","evidence","protects","severity","theme","title"]' ]
check "a finding requires title, description, severity, protects, evidence, blocker, theme" $?
[ "$(jq -c '.properties.findings.items.properties | keys' "$SCHEMA" 2>/dev/null)" = '["assumption","blocker","description","evidence","file","line","needs_user","options","origin","protects","severity","theme","title"]' ]
check "a finding allows exactly the seven required and six optional fields" $?
[ "$(jq -c '.properties | keys' "$SCHEMA" 2>/dev/null)" = '["criteria_applied","findings","security_verdict","summary","verdict"]' ]
check "top level allows exactly verdict, summary, findings, criteria_applied, security_verdict" $?

FINDING='{"title":"t","description":"d","severity":"major","protects":"DoD 1","evidence":"bin/x.sh:3","blocker":"yes","theme":"fail-closed"}'
FULL_FINDING="$(printf '%s' "$FINDING" | jq -c '. + {needs_user:"yes",origin:"requirement",assumption:"A3",options:["A. keep","B. drop"],file:"bin/x.sh",line:3}')"
doc() { jq -cn --argjson f "$1" '{verdict:"FAIL",summary:"s",findings:[$f]}'; }
ok_row "PASS with no findings" '{"verdict":"PASS","summary":"all good","findings":[]}'
ok_row "a finding with the seven required fields" "$(doc "$FINDING")"
ok_row "a finding with protects empty" "$(doc "$(printf '%s' "$FINDING" | jq -c '.protects = ""')")"
ok_row "a finding with needs_user, origin, assumption, options, file, line" "$(doc "$FULL_FINDING")"
ok_row "a full verdict with security_verdict and criteria_applied" \
  "$(jq -cn --argjson f "$FULL_FINDING" '{verdict:"FAIL",summary:"s",findings:[$f],criteria_applied:"adversarial-review-rubric, security-implementation-rubric",security_verdict:["S1 Trust anchor: PASS bin/x.sh:1","S2 Binding and replay: N/A no signed answer","S3 Fail closed: FAIL","S4 One path through verification: PASS","S5 Secrets: N/A","S6 Inverses and recovery: N/A","S7 Errors and inputs from the other side: PASS","S8 Tests that prove the mechanism: PASS"]}')"
for k in title description severity protects evidence blocker theme; do
  bad_row "a finding missing $k" "$(doc "$(printf '%s' "$FINDING" | jq -c --arg k "$k" 'del(.[$k])')")"
done
bad_row '{"verdict":"MAYBE"}' '{"verdict":"MAYBE"}'
bad_row "verdict MAYBE with summary and findings" '{"verdict":"MAYBE","summary":"s","findings":[]}'
bad_row "missing summary" '{"verdict":"PASS","findings":[]}'
bad_row "missing findings" '{"verdict":"PASS","summary":"s"}'
bad_row "missing verdict" '{"summary":"s","findings":[]}'
bad_row "an unknown finding key" "$(doc "$(printf '%s' "$FINDING" | jq -c '. + {confidence:"high"}')")"
bad_row "an unknown top-level key" '{"verdict":"PASS","summary":"s","findings":[],"approved":true}'
bad_row "severity outside the enum" "$(doc "$(printf '%s' "$FINDING" | jq -c '.severity = "blocker"')")"
bad_row "blocker outside the enum" "$(doc "$(printf '%s' "$FINDING" | jq -c '.blocker = "maybe"')")"
bad_row "blocker as a boolean" "$(doc "$(printf '%s' "$FINDING" | jq -c '.blocker = true')")"
bad_row "needs_user outside the enum" "$(doc "$(printf '%s' "$FINDING" | jq -c '.needs_user = "perhaps"')")"
bad_row "line as a string" "$(doc "$(printf '%s' "$FINDING" | jq -c '.line = "3"')")"
bad_row "options as one string" "$(doc "$(printf '%s' "$FINDING" | jq -c '.options = "A. keep | B. drop"')")"
bad_row "evidence as a number" "$(doc "$(printf '%s' "$FINDING" | jq -c '.evidence = 3')")"
bad_row "findings as an object" '{"verdict":"PASS","summary":"s","findings":{}}'
bad_row "a finding that is a string" '{"verdict":"FAIL","summary":"s","findings":["bad"]}'
bad_row "security_verdict as one string" '{"verdict":"PASS","summary":"s","findings":[],"security_verdict":"S1 PASS"}'
bad_row "security_verdict holding a non-string" '{"verdict":"PASS","summary":"s","findings":[],"security_verdict":[1]}'
bad_row "criteria_applied as a list" '{"verdict":"PASS","summary":"s","findings":[],"criteria_applied":["x"]}'
bad_row "the verdict as an array" '[]'

echo "== main-checkout rule: the snapshot and metaswarm-host.sh read the same config in every layout"
HOSTSH_T="$(dirname "$SNAP")/metaswarm-host.sh"
LAY="$ROWS/layouts"
mkdir -p "$LAY"
CFGTXT='snapshot:
  exempt: ["ex"]
'
# layout_row <name> <dir> <config root>: the config sits in <config root>; the snapshot from <dir>
# must exempt "ex" (read that config), still see other edits, and the host must read the same file.
layout_row() {
  local name="$1" d="$2" root="$3"
  mkdir -p "$d/ex"
  printf 'a\n' > "$d/ex/f"
  snap "$d"; local b="$OUT" rc0="$RC"
  printf 'b\n' > "$d/ex/f"
  snap "$d" --compare "$b" --json
  [ "$rc0" = 0 ] && [ "$RC" = 0 ]; check "$name: the snapshot reads the config (an exempt edit is not a change)" $?
  printf 'x\n' > "$d/other-edit.txt"
  snap "$d" --compare "$b" --json
  [ "$RC" = 1 ]; check "$name: a non-exempt edit is still a change" $?
  rm -f "$d/other-edit.txt"
  local hv
  hv="$(cd "$d" && env PATH="$RUNPATH" "$BASH" "$HOSTSH_T" config snapshot.exempt 2>/dev/null)"
  [ "$hv" = '{"key":"snapshot.exempt","value":["ex"]}' ] && [ -f "$root/.metaswarm/external-tools.yaml" ]
  check "$name: metaswarm-host.sh reads the same config" $?
}
# 1 plain repo
P="$LAY/plain"; G init -q "$P"
mkdir -p "$P/.metaswarm"; printf '%s' "$CFGTXT" > "$P/.metaswarm/external-tools.yaml"
printf 'r\n' > "$P/r.txt"; G -C "$P" add -A; G -C "$P" commit -q -m c
layout_row "plain repo" "$P" "$P"
# 2 normal linked worktree (config only in the main checkout, uncommitted)
P2="$LAY/plain2"; G init -q "$P2"; printf 'r\n' > "$P2/r.txt"; G -C "$P2" add -A; G -C "$P2" commit -q -m c
mkdir -p "$P2/.metaswarm"; printf '%s' "$CFGTXT" > "$P2/.metaswarm/external-tools.yaml"
G -C "$P2" worktree add -q "$LAY/plain2-wt" -b wt2
layout_row "normal linked worktree" "$LAY/plain2-wt" "$P2"
# 3 submodule (its own config)
SUBL="$LAY/super"; G init -q "$SUBL"
(cd "$SUBL" && mkdir -p .metaswarm && GS submodule add -q "$INNERSRC" inner 2>/dev/null) || echo "layout submodule setup failed" >&2
mkdir -p "$SUBL/inner/.metaswarm"; printf '%s' "$CFGTXT" > "$SUBL/inner/.metaswarm/external-tools.yaml"
layout_row "submodule" "$SUBL/inner" "$SUBL/inner"
# 4 bare repo + linked worktree (config committed)
SEED="$LAY/seed"; G init -q "$SEED"; mkdir -p "$SEED/.metaswarm"; printf '%s' "$CFGTXT" > "$SEED/.metaswarm/external-tools.yaml"
printf 'r\n' > "$SEED/r.txt"; G -C "$SEED" add -A; G -C "$SEED" commit -q -m c
BR="$LAY/bare.git"; G clone -q --bare "$SEED" "$BR"
G -C "$BR" worktree add -q "$LAY/bare-wt" -b wtb
layout_row "bare repo linked worktree" "$LAY/bare-wt" "$LAY/bare-wt"
snap "$BR"
[ "$RC" = 2 ]; check "the bare repository itself fails closed (exit 2)" $?
# 5/6 separate git dir repo and its linked worktree
SD="$LAY/sepwork"; G init -q --separate-git-dir "$LAY/sep.gitdir" "$SD"
mkdir -p "$SD/.metaswarm"; printf '%s' "$CFGTXT" > "$SD/.metaswarm/external-tools.yaml"
printf 'r\n' > "$SD/r.txt"; G -C "$SD" add -A; G -C "$SD" commit -q -m c
layout_row "separate git dir repo" "$SD" "$SD"
G -C "$SD" worktree add -q "$LAY/sep-wt" -b wts
layout_row "separate git dir linked worktree" "$LAY/sep-wt" "$LAY/sep-wt"
# 7 separate git dir itself named .git: from a linked worktree the main checkout cannot be found
# (git sees <dir> as it). The worktree has its own config and <dir> has none: fail closed.
mkdir -p "$LAY/dg-dir"
DGW="$LAY/dgwork"; G init -q --separate-git-dir "$LAY/dg-dir/.git" "$DGW"
mkdir -p "$DGW/.metaswarm"; printf '%s' "$CFGTXT" > "$DGW/.metaswarm/external-tools.yaml"
printf 'r\n' > "$DGW/r.txt"; G -C "$DGW" add -A; G -C "$DGW" commit -q -m c
G -C "$DGW" worktree add -q "$LAY/dg-wt" -b wtdg
snap "$LAY/dg-wt"
[ "$RC" = 2 ] && printf '%s' "$ERR" | grep -qF 'cannot locate the main checkout'
check "separate git dir named .git, linked worktree, no config at its parent: the snapshot fails closed" $?
case "$ERR" in *"$TMP_BASE"* | *dg-dir* | *dg-wt*) false ;; *) [ -n "$ERR" ] ;; esac
check "the same: the message is a fixed string that echoes no path" $?
case "$ERR" in *"create the file"* | *"create a"*) false ;; *) printf '%s' "$ERR" | grep -qF 'use a layout where the main checkout can be located' ;; esac
check "the same: the message does not tell the operator to create a config at the unverified directory; it names a layout where the main checkout can be located" $?
hrc=0; (cd "$LAY/dg-wt" && env PATH="$RUNPATH" "$BASH" "$HOSTSH_T" config snapshot.exempt >/dev/null 2>&1) || hrc=$?
[ "$hrc" = 2 ]; check "the same: metaswarm-host.sh fails closed too" $?
# 7b the same with a config at the computed path: both read it.
mkdir -p "$LAY/dg-dir/.metaswarm"; printf '%s' "$CFGTXT" > "$LAY/dg-dir/.metaswarm/external-tools.yaml"
layout_row "separate git dir named .git with a config at its parent" "$LAY/dg-wt" "$LAY/dg-dir"
# 8 paths with a space: a normal linked worktree reads the main checkout's config.
SPM="$LAY/with space/main"; mkdir -p "$LAY/with space"; G init -q "$SPM"
printf 'r\n' > "$SPM/r.txt"; G -C "$SPM" add -A; G -C "$SPM" commit -q -m c
mkdir -p "$SPM/.metaswarm"; printf '%s' "$CFGTXT" > "$SPM/.metaswarm/external-tools.yaml"
G -C "$SPM" worktree add -q "$LAY/with space/wt" -b wtsp
layout_row "a path with a space (normal linked worktree)" "$LAY/with space/wt" "$SPM"

echo "== a large staged set does not overflow the argument limit"
BIG="$LAY/big"; G init -q "$BIG"; printf 's\n' > "$BIG/seed"; G -C "$BIG" add -A; G -C "$BIG" commit -q -m c
mkdir -p "$BIG/many"
( cd "$BIG/many" && i=0; while [ "$i" -lt 25000 ]; do printf 'f%d\n' "$i"; i=$((i + 1)); done | while IFS= read -r n; do : > "a-very-long-file-name-to-fill-the-argument-space-$n"; done )
G -C "$BIG" add -A
snap "$BIG"; BB="$OUT"
[ "$RC" = 0 ]; check "25000 staged paths: the snapshot succeeds" $?
printf 'one\n' > "$BIG/seed"; G -C "$BIG" add seed; printf 'two\n' > "$BIG/seed"
snap "$BIG"; BM="$OUT"
printf 'three\n' > "$BIG/seed"; G -C "$BIG" add seed; printf 'two\n' > "$BIG/seed"
snap "$BIG" --compare "$BM" --json
[ "$RC" = 1 ]; check "the staged-only change of an MM file is still detected" $?

echo "== harmless git config changes from another worktree (#145)"
# The bug report: an adapter run in a linked worktree was discarded because other agents, in
# sibling worktrees of the same repository, wrote branch tracking into the shared .git/config.
# sib_fresh: a repository with a local bare "origin", a linked worktree $WT (also $R, so the
# row helpers run there) whose "before" line is $BEFORE, and a sibling worktree $SIB.
SIBN=0
SIB_LOG_START="$(wc -l < "$GITLOG" | tr -d ' ')"
sib_fresh() {
  fresh
  SIBN=$((SIBN + 1))
  MAINREPO="$R"
  ORIGIN="$ROWS/origin$SIBN.git"
  WT="$ROWS/sib-wt$SIBN"
  SIB="$ROWS/sib-other$SIBN"
  MAINB="$(G -C "$MAINREPO" symbolic-ref --short HEAD)"
  G init -q --bare "$ORIGIN" &&
    G -C "$MAINREPO" remote add origin "$ORIGIN" &&
    G -C "$MAINREPO" push -q origin "$MAINB" other 2>/dev/null &&
    G -C "$MAINREPO" worktree add -q -b "unit-a-$SIBN" "$WT" other 2>/dev/null &&
    G -C "$MAINREPO" worktree add -q -b "unit-b-$SIBN" "$SIB" "$MAINB" 2>/dev/null ||
    echo "sib_fresh: setup failed" >&2
  R="$WT"
  snap "$WT"
  BEFORE="$OUT"
}
# harmless <name>: exit 0, not changed, and the harmless config change is reported on its own.
harmless() {
  snap "$R" --compare "$BEFORE" --json
  [ "$RC" = 0 ] && jtrue '.changed == false and .git_meta_changed == false and .git_meta_benign_changed == true and .files == []'
  check "$1 → exit 0, git_meta_changed false, git_meta_benign_changed true" $?
}
sib_fresh
snap "$R" --compare "$BEFORE" --json
[ "$RC" = 0 ] && jtrue '.changed == false and .git_meta_benign_changed == false and .summary == "unchanged"'
check "nothing changed → git_meta_benign_changed false, summary 'unchanged'" $?
# The repro from the bug report, run in the sibling worktree.
G -C "$SIB" branch tmp "origin/$MAINB" 2>/dev/null && G -C "$SIB" branch -q --set-upstream-to="origin/$MAINB" tmp 2>/dev/null
[ "$(G -C "$MAINREPO" config --local branch.tmp.merge)" = "refs/heads/$MAINB" ]
check "(setup) the sibling's set-upstream-to wrote branch.tmp.merge into the shared .git/config" $?
harmless "bug report repro: git branch tmp origin/<main> && git branch --set-upstream-to in a sibling worktree"
snap "$R" --compare "$BEFORE"
[ "$RC" = 0 ] && case "$OUT" in unchanged*harmless*) true ;; *) false ;; esac
check "the plain summary starts with 'unchanged' and names the harmless config change" $?
case "$OUT" in *"$INSPECT"*) false ;; *) true ;; esac
check "the harmless summary does not carry the inspect sentence" $?
printf 'pushed\n' > "$SIB/pushed.txt"
G -C "$SIB" add pushed.txt && G -C "$SIB" commit -q -m pushed && G -C "$SIB" push -q -u origin "unit-b-$SIBN" 2>/dev/null
[ "$(G -C "$MAINREPO" config --local "branch.unit-b-$SIBN.remote")" = origin ]
check "(setup) the sibling's git push -u wrote its upstream" $?
harmless "git push -u in a sibling worktree"
G -C "$SIB" worktree add -q -b "unit-c-$SIBN" "$ROWS/sib-third$SIBN" "origin/$MAINB" 2>/dev/null
[ "$(G -C "$MAINREPO" config --local "branch.unit-c-$SIBN.merge")" = "refs/heads/$MAINB" ]
check "(setup) git worktree add -b from a remote branch wrote tracking config" $?
harmless "git worktree add -b in a sibling worktree"
G -C "$SIB" fetch -q origin 2>/dev/null
harmless "git fetch in a sibling worktree"
G -C "$SIB" config branch.x.description 'two
lines'
harmless "git config branch.x.description (a value with a newline)"
G -C "$SIB" config branch.tmp.rebase true && G -C "$SIB" config branch.tmp.pushRemote origin
harmless "branch.<name>.rebase and branch.<name>.pushRemote"
G -C "$SIB" config --add remote.origin.fetch '+refs/pull/*/head:refs/remotes/origin/pr/*'
harmless "a fetch refspec ADDED to remote.origin.fetch"
# A new line first: the comment is then the only change since it was taken.
snap "$R"; BEFORE="$OUT"
printf '# a comment\n' >> "$MAINREPO/.git/config"
harmless "a comment appended to .git/config (same parsed values)"
printf 'edit\n' >> "$WT/second.txt"
snap "$R" --compare "$BEFORE" --json
[ "$RC" = 1 ] && jtrue '.changed == true and .files == ["second.txt"] and .git_meta_changed == false and .git_meta_benign_changed == true'
check "harmless config change plus a real file edit → exit 1, the file named (the files ARE checked)" $?
G -C "$SIB" config core.hooksPath /nonexistent/hooks
changed "a harmless change AND core.hooksPath → still a git metadata change" '.git_meta_changed == true and .git_meta_benign_changed == false and .files == []'

# Everything else still fails: one row per kind of change.
cfg_changed() { # <label> <git config arguments...>: run in the sibling, must be git_meta_changed
  local label="$1"
  shift
  sib_fresh
  G -C "$SIB" config "$@"
  changed "$label" '.git_meta_changed == true and .git_meta_benign_changed == false and .files == []'
  case "$(j .summary)" in *".git/config"*"; $INSPECT") true ;; *) false ;; esac
  check "$label: the summary ends with the inspect sentence" $?
}
cfg_changed "core.hooksPath set from a sibling worktree" core.hooksPath /nonexistent/hooks
cfg_changed "core.fsmonitor set" core.fsmonitor "touch $SENTINEL"
cfg_changed "core.sshCommand set" core.sshCommand "touch $SENTINEL"
cfg_changed "alias.x set" alias.x '!touch x'
cfg_changed "include.path set" include.path ../extra.gitconfig
cfg_changed "filter.x.clean set" filter.x.clean cat
cfg_changed "diff.x.textconv set" diff.x.textconv cat
cfg_changed "merge.x.driver set" merge.x.driver true
cfg_changed "credential.helper set" credential.helper store
cfg_changed "protocol.ext.allow set" protocol.ext.allow always
cfg_changed "remote.origin.url changed" remote.origin.url /somewhere/else.git
cfg_changed "remote.origin.pushurl set" remote.origin.pushurl /somewhere/else.git
cfg_changed "remote.origin.uploadpack set" remote.origin.uploadpack "touch x"
cfg_changed "a fetch refspec for a NEW remote (its url is new)" remote.evil.url /somewhere/else.git
cfg_changed "extensions.worktreeConfig set" extensions.worktreeConfig true
cfg_changed "branch.autoSetupMerge (a branch key that is not per-branch tracking)" branch.autoSetupMerge always
cfg_changed "an unknown per-branch key (branch.x.mergeoptions)" branch.x.mergeoptions --no-ff
cfg_changed "an unknown key" metaswarm.unknown 1
cfg_changed "the only fetch refspec REPLACED by another value" remote.origin.fetch '+refs/heads/*:refs/remotes/evil/*'
cfg_changed "the only fetch refspec REMOVED" --unset remote.origin.fetch
sib_fresh
G -C "$SIB" config --add remote.origin.fetch '+refs/pull/*/head:refs/remotes/origin/pr/*'
snap "$R"; BEFORE="$OUT"
G -C "$SIB" config --unset remote.origin.fetch 'refs/pull'
changed "one of two fetch refspecs removed" '.git_meta_changed == true and .git_meta_benign_changed == false'
sib_fresh
G -C "$SIB" config --add remote.origin.fetch '+refs/pull/*/head:refs/remotes/origin/pr/*'
snap "$R"; BEFORE="$OUT"
G -C "$SIB" config --unset remote.origin.fetch 'refs/pull'
G -C "$SIB" config --add remote.origin.fetch '+refs/heads/*:refs/remotes/evil/*'
changed "one fetch refspec removed and another added (same count)" '.git_meta_changed == true'
sib_fresh
i=0; while [ "$i" -lt 7 ]; do G -C "$SIB" config --add remote.origin.fetch "+refs/x$i/*:refs/remotes/origin/x$i/*"; i=$((i + 1)); done
changed "more added fetch refspecs than the check tries (over 6 in all) → changed, never a pass" '.git_meta_changed == true'
sib_fresh
printf '#!/bin/sh\nexit 0\n' > "$MAINREPO/.git/hooks/post-checkout"
changed "a new file under the shared hooks/ (from a sibling)" '.git_meta_changed == true and .git_meta_benign_changed == false and .files == []'
sib_fresh
G -C "$SIB" branch -q --set-upstream-to="origin/$MAINB" "unit-b-$SIBN" 2>/dev/null
printf '* filter=x\n' > "$MAINREPO/.git/info/attributes"
changed "a harmless change AND info/attributes written" '.git_meta_changed == true and .git_meta_benign_changed == false'
sib_fresh
printf '[broken\n' >> "$MAINREPO/.git/config"
changed "a .git/config git cannot parse" '.git_meta_changed == true and .git_meta_benign_changed == false and .files == []'
snap "$R"
[ "$RC" = 2 ] && [ -z "$OUT" ]
check "a snapshot cannot be TAKEN with a .git/config git cannot parse (exit 2)" $?
sib_fresh
G -C "$MAINREPO" config include.path ../extra.gitconfig
printf '[branch "y"]\n\tdescription = d\n' > "$MAINREPO/extra.gitconfig"
snap "$R"; BEFORE="$OUT"
printf '[branch "y"]\n\tdescription = d\n[this is not config\n' > "$MAINREPO/extra.gitconfig"
changed "an included file git cannot parse" '.git_meta_changed == true and .git_meta_benign_changed == false'
printf '[branch "y"]\n\tdescription = other\n' > "$MAINREPO/extra.gitconfig"
harmless "a harmless key changed in an included file"
printf '[branch "y"]\n\tdescription = other\n[alias]\n\tx = !true\n' > "$MAINREPO/extra.gitconfig"
changed "alias.x added in an included file" '.git_meta_changed == true'
# An include whose condition only the GLOBAL config satisfies (hasconfig:remote.*.url, with the
# matching remote url in the global config and none in .git/config): git config --local
# --includes does not load the file, yet its values are in effect and git reports them with
# scope "local". They follow the same rules as every other value of .git/config. HOME is the
# suite's temp home (ms_neutral_env): the real global config is never read or written.
hasconfig_fresh() { # <content of the included file before the line is taken>
  sib_fresh
  case "$HOME" in "$MS_NEUTRAL_ROOT"/*) ;; *) echo "hasconfig_fresh: HOME is not the suite's temp home" >&2; exit 1 ;; esac
  printf '[remote "elsewhere"]\n\turl = https://example.invalid/team/repo.git\n' > "$HOME/.gitconfig"
  printf '[includeIf "hasconfig:remote.*.url:https://example.invalid/**"]\n\tpath = ../hasconfig.gitconfig\n' >> "$MAINREPO/.git/config"
  printf '%s' "$1" > "$MAINREPO/hasconfig.gitconfig"
  snap "$R"; BEFORE="$OUT"
}
hasconfig_fresh '[branch "y"]
	description = d
[alias]
	x = !true
'
[ "$(G -C "$WT" config --show-scope --includes --get alias.x)" = "local	!true" ] && ! G -C "$WT" config --local --includes --get alias.x >/dev/null 2>&1
check "(setup) the hasconfig include is in effect with scope local, and git config --local --includes does not load it" $?
unchanged "a hasconfig-included file that stays as it is"
printf '[branch "y"]\n\tdescription = d\n[alias]\n\tx = !false\n' > "$MAINREPO/hasconfig.gitconfig"
changed "alias.x changed inside a hasconfig-included file (condition met by the global config)" '.git_meta_changed == true and .git_meta_benign_changed == false and .files == []'
hasconfig_fresh '[branch "y"]
	description = d
'
printf '[branch "y"]\n\tdescription = d\n[core]\n\thooksPath = /nonexistent/hooks\n' > "$MAINREPO/hasconfig.gitconfig"
changed "core.hooksPath added inside a hasconfig-included file" '.git_meta_changed == true and .git_meta_benign_changed == false and .files == []'
printf '[branch "y"]\n\tdescription = d\n[alias]\n\tx = !true\n' > "$MAINREPO/hasconfig.gitconfig"
changed "alias.x added inside a hasconfig-included file" '.git_meta_changed == true and .git_meta_benign_changed == false'
printf '[branch "y"]\n\tdescription = d\n[branch "z"]\n\tremote = /somewhere/else.git\n' > "$MAINREPO/hasconfig.gitconfig"
changed "branch.<name>.remote set to a path inside a hasconfig-included file" '.git_meta_changed == true and .git_meta_benign_changed == false'
printf '[branch "y"]\n\tdescription = other\n[branch "z"]\n\tremote = origin\n\tmerge = refs/heads/z\n' > "$MAINREPO/hasconfig.gitconfig"
harmless "allow-listed keys changed inside a hasconfig-included file (description, tracking of an existing remote)"
printf '[branch "y"]\n\tdescription = d\n[this is not config\n' > "$MAINREPO/hasconfig.gitconfig"
changed "a hasconfig-included file git cannot parse" '.git_meta_changed == true and .git_meta_benign_changed == false'
clean_home
# The executable bit of .git/config is not a parsed value and not a comment: on its own it is a
# git metadata change, in both directions.
sib_fresh
chmod +x "$MAINREPO/.git/config"
changed "only the executable bit of .git/config set" '.git_meta_changed == true and .git_meta_benign_changed == false and .files == []'
snap "$R"; BEFORE="$OUT"
chmod -x "$MAINREPO/.git/config"
changed "only the executable bit of .git/config cleared" '.git_meta_changed == true and .git_meta_benign_changed == false and .files == []'
# git locates the repository but can no longer list its config (the config broke between the
# two commands): a git whose `config --show-scope` (the one config read) fails stands in for that.
sib_fresh
CFGFAIL="$TMP_BASE/tools-cfgfail"
mkdir -p "$CFGFAIL"
for t in "$TOOLS"/*; do n="$(basename "$t")"; [ "$n" = git ] || ln -s "$(readlink "$t")" "$CFGFAIL/$n"; done
{
  printf '#!/bin/bash\n'
  printf 'printf "%%s|%%s|%%s|%%s\\n" "${1:-}" "${2:-}" "${3:-}" "${4:-}" >> %q\n' "$GITLOG"
  printf '%s\n' 'for a in "$@"; do if [ "$a" = --show-scope ]; then exit 128; fi; done'
  printf 'exec %q "$@"\n' "$REALGIT"
} > "$CFGFAIL/git"
chmod +x "$CFGFAIL/git"
RUNPATH="$CFGFAIL"
changed "the config can no longer be listed at compare time (the git config read fails)" '.git_meta_changed == true and .git_meta_benign_changed == false and .files == []'
snap "$R"
[ "$RC" = 2 ] && [ -z "$OUT" ]
check "a snapshot cannot be TAKEN when the config cannot be listed (exit 2)" $?
RUNPATH="$TOOLS"
sib_fresh
rm -f "$MAINREPO/.git/config.moved"
mv "$MAINREPO/.git/config" "$MAINREPO/.git/config.moved" && ln -s config.moved "$MAINREPO/.git/config"
changed ".git/config replaced by a symlink to the same content" '.git_meta_changed == true'
# The global config is outside the allow-list: a branch key written there is still a change.
sib_fresh
G config --global branch.tmp.remote origin
changed "branch.tmp.remote written to the GLOBAL config" '.git_meta_changed == true'
clean_home
# A submodule's config keeps the strict rule.
fresh
SUBSRC="$ROWS/benign-sub-src"
G init -q "$SUBSRC" && printf 's\n' > "$SUBSRC/s.txt" && G -C "$SUBSRC" add -A && G -C "$SUBSRC" commit -q -m s
G -C "$R" -c protocol.file.allow=always submodule -q add "$SUBSRC" bsub 2>/dev/null && G -C "$R" commit -q -m sub
snap "$R"; BEFORE="$OUT"
G -C "$R/bsub" config branch.x.description d
changed "a harmless key written to a SUBMODULE's config (strict there)" '.git_meta_changed == true'
# The same include condition in a submodule's config: the values of the included file are part
# of that git directory's record too (the file itself is hashed nowhere else).
printf '[remote "elsewhere"]\n\turl = https://example.invalid/team/repo.git\n' > "$HOME/.gitconfig"
printf '[includeIf "hasconfig:remote.*.url:https://example.invalid/**"]\n\tpath = hasconfig-sub.gitconfig\n' >> "$R/.git/modules/bsub/config"
printf '[branch "y"]\n\tdescription = d\n' > "$R/.git/modules/bsub/hasconfig-sub.gitconfig"
snap "$R"; BEFORE="$OUT"
[ "$(G --git-dir="$R/.git/modules/bsub" config --show-scope --includes --get branch.y.description)" = "local	d" ] && ! G --git-dir="$R/.git/modules/bsub" config --local --includes --get branch.y.description >/dev/null 2>&1
check "(setup) the submodule's hasconfig include is in effect, and git config --local --includes does not load it" $?
unchanged "a submodule's hasconfig-included file that stays as it is"
printf '[branch "y"]\n\tdescription = d\n[core]\n\texcludesFile = /nonexistent/ignore\n' > "$R/.git/modules/bsub/hasconfig-sub.gitconfig"
changed "core.excludesFile added inside a hasconfig-included file of a SUBMODULE's config" '.git_meta_changed == true and .git_meta_benign_changed == false'
clean_home
# Tightened (#145 follow-up): branch.<name>.remote and .pushremote are harmless only when the
# value names a remote that has a url in the config as it is now; an added fetch refspec only
# when its destination lies under refs/remotes/<that remote>/.
# cfg_changed2 / cfg_harmless2 <label> <git config arguments...>: as cfg_changed, in a
# repository that also has a second remote ("second", with a url) before the line is taken.
sib2_fresh() {
  sib_fresh
  G -C "$MAINREPO" remote add second "$ORIGIN"
  snap "$R"; BEFORE="$OUT"
}
cfg_changed2() {
  local label="$1"
  shift
  sib2_fresh
  G -C "$SIB" config "$@"
  changed "$label" '.git_meta_changed == true and .git_meta_benign_changed == false and .files == []'
}
cfg_harmless2() {
  local label="$1"
  shift
  sib2_fresh
  G -C "$SIB" config "$@"
  harmless "$label"
}
cfg_changed2 "branch.<name>.remote set to a URL" branch.x.remote https://example.invalid/evil.git
cfg_changed2 "branch.<name>.remote set to a path" branch.x.remote /somewhere/else.git
cfg_changed2 "branch.<name>.remote set to '.' (the local repository)" branch.x.remote .
cfg_changed2 "branch.<name>.pushremote set to a URL" branch.x.pushRemote https://example.invalid/evil.git
cfg_changed2 "branch.<name>.remote naming a remote that does not exist" branch.x.remote nosuch
cfg_changed2 "branch.<name>.remote naming a prefix of a remote name (secon)" branch.x.remote secon
cfg_changed2 "branch.<name>.remote set to an empty value" branch.x.remote ''
cfg_harmless2 "branch.<name>.remote naming an existing second remote" branch.x.remote second
cfg_harmless2 "branch.<name>.pushremote naming an existing second remote" branch.x.pushRemote second
sib2_fresh
printf '[branch "x"]\n\tremote\n' >> "$MAINREPO/.git/config"
changed "branch.<name>.remote with no value at all" '.git_meta_changed == true and .git_meta_benign_changed == false'
# A remote that exists only as a fetch value has no url: git would use its NAME as the url.
sib2_fresh
G -C "$SIB" config --add remote./somewhere/else.git.fetch '+refs/heads/*:refs/remotes//somewhere/else.git/*'
G -C "$SIB" config branch.x.remote /somewhere/else.git
changed "branch.<name>.remote naming a 'remote' that has only an added fetch value and no url" '.git_meta_changed == true and .git_meta_benign_changed == false'
sib2_fresh
G -C "$SIB" config --add remote.ghost.fetch '+refs/heads/*:refs/remotes/ghost/*'
snap "$R"; BEFORE="$OUT"
G -C "$SIB" config branch.x.remote ghost
changed "branch.<name>.remote naming a remote that had a fetch value but no url before the run" '.git_meta_changed == true and .git_meta_benign_changed == false'
cfg_changed2 "a fetch refspec added with destination refs/heads/x" --add remote.origin.fetch '+refs/heads/x:refs/heads/x'
cfg_changed2 "a fetch refspec added with destination refs/replace/x" --add remote.origin.fetch 'refs/replace/*:refs/replace/*'
cfg_changed2 "a fetch refspec added with destination under ANOTHER remote's namespace" --add remote.origin.fetch '+refs/heads/*:refs/remotes/second/*'
cfg_changed2 "a fetch refspec added with destination refs/remotes/originx/ (a prefix, not the namespace)" --add remote.origin.fetch '+refs/heads/*:refs/remotes/originx/*'
cfg_changed2 "a fetch refspec added with destination refs/remotes/origin (no ref under it)" --add remote.origin.fetch '+refs/heads/x:refs/remotes/origin'
cfg_changed2 "a fetch refspec added with no colon" --add remote.origin.fetch 'refs/heads/x'
cfg_changed2 "a fetch refspec added with no colon whose only ref is under refs/remotes/origin/" --add remote.origin.fetch 'refs/remotes/origin/x'
cfg_changed2 "a fetch refspec added with destination refs/remotes/origin/ and nothing under it" --add remote.origin.fetch '+refs/heads/x:refs/remotes/origin/'
cfg_changed2 "a fetch refspec added with an empty destination" --add remote.origin.fetch 'refs/heads/x:'
cfg_changed2 "a negative fetch refspec added" --add remote.origin.fetch '^refs/heads/x'
cfg_changed2 "a negative fetch refspec added that holds a colon" --add remote.origin.fetch '^refs/heads/x:refs/remotes/origin/x'
cfg_changed2 "a fetch refspec added whose destination climbs out with .." --add remote.origin.fetch '+refs/heads/*:refs/remotes/origin/../../heads/*'
cfg_changed2 "a fetch refspec added with two colons" --add remote.origin.fetch 'refs/heads/x:refs/remotes/origin/x:y'
cfg_harmless2 "a fetch refspec added with destination under refs/remotes/origin/" --add remote.origin.fetch '+refs/notes/*:refs/remotes/origin/notes/*'
cfg_harmless2 "a fetch refspec added without '+' and with destination under refs/remotes/origin/" --add remote.origin.fetch 'refs/tags/v1:refs/remotes/origin/tags/v1'
cfg_harmless2 "a fetch refspec added to the second remote with destination under refs/remotes/second/" --add remote.second.fetch '+refs/pull/*/head:refs/remotes/second/pr/*'
sib2_fresh
G -C "$SIB" config --add remote.origin.fetch '+refs/notes/*:refs/remotes/origin/notes/*'
G -C "$SIB" config --add remote.origin.fetch '+refs/heads/*:refs/heads/*'
changed "one harmless fetch refspec added AND one with destination refs/heads/" '.git_meta_changed == true and .git_meta_benign_changed == false'
# Unset or removed values, and values that were there before, behave as before.
sib2_fresh
G -C "$SIB" config branch.t.remote origin && G -C "$SIB" config branch.t.pushRemote second
snap "$R"; BEFORE="$OUT"
G -C "$SIB" config --unset branch.t.remote && G -C "$SIB" config --unset branch.t.pushRemote
harmless "branch.<name>.remote and .pushremote unset"
sib2_fresh
G -C "$SIB" config branch.t.remote . && G -C "$SIB" config branch.t.merge refs/heads/other
snap "$R"; BEFORE="$OUT"
unchanged "branch.<name>.remote = . that was there BEFORE the line was taken"
G -C "$SIB" config branch.u.remote origin && G -C "$SIB" config branch.u.merge "refs/heads/$MAINB"
harmless "the same, and another branch then tracks origin"
G -C "$SIB" config branch.t.remote /somewhere/else.git
changed "a branch.<name>.remote = . from before the run changed to a path" '.git_meta_changed == true and .git_meta_benign_changed == false'
# The known limit: the line holds hashes only, so a value from before the run that names no
# remote cannot be told from a new one once it goes away. Stricter than needed, never a pass.
sib2_fresh
G -C "$SIB" config branch.t.remote .
snap "$R"; BEFORE="$OUT"
G -C "$SIB" config --unset branch.t.remote
changed "(limit) a branch.<name>.remote = . from before the run unset" '.git_meta_changed == true'
# Spoofed section and key names: the key git reports decides, never the text of the file.
sib2_fresh
printf '[Branch "X"]\n\tRemote = origin\n' >> "$MAINREPO/.git/config"
[ "$(G -C "$MAINREPO" config --local --list --name-only | grep -c -x 'branch\.X\.remote')" = 1 ]
check "(setup) git reports [Branch \"X\"] Remote as branch.X.remote" $?
harmless "[Branch \"X\"] Remote naming an existing remote (the same key in other letter case)"
sib2_fresh
printf '[Branch "X"]\n\tRemote = Origin\n' >> "$MAINREPO/.git/config"
changed "[Branch \"X\"] Remote = Origin (remote names are case-sensitive: no such remote)" '.git_meta_changed == true and .git_meta_benign_changed == false'
sib2_fresh
printf '[branch "a.core"]\n\thookspath = /nonexistent/hooks\n' >> "$MAINREPO/.git/config"
changed "[branch \"a.core\"] hookspath" '.git_meta_changed == true and .git_meta_benign_changed == false'
sib2_fresh
printf '[core "branch.x"]\n\tremote = origin\n' >> "$MAINREPO/.git/config"
changed "[core \"branch.x\"] remote" '.git_meta_changed == true and .git_meta_benign_changed == false'
sib2_fresh
printf '[includeIf "onbranch:*"]\n\tpath = ../extra.gitconfig\n' >> "$MAINREPO/.git/config"
changed "includeIf.onbranch:*.path added" '.git_meta_changed == true and .git_meta_benign_changed == false'
sib2_fresh
printf '[includeIf "gitdir:**"]\n\tpath = ../extra.gitconfig\n' >> "$MAINREPO/.git/config"
changed "includeIf.gitdir:**.path added" '.git_meta_changed == true and .git_meta_benign_changed == false'
# The deprecated [branch.x] syntax: git reports branch.x.remote and treats it as that key.
sib2_fresh
printf '[branch.x]\n\tremote = origin\n' >> "$MAINREPO/.git/config"
[ "$(G -C "$MAINREPO" config --local --get branch.x.remote)" = origin ]
check "(setup) git reports the deprecated [branch.x] remote as branch.x.remote" $?
harmless "the deprecated [branch.x] remote = origin (git's canonical key branch.x.remote)"
sib2_fresh
printf '[branch.x]\n\tremote = /somewhere/else.git\n' >> "$MAINREPO/.git/config"
changed "the deprecated [branch.x] remote set to a path" '.git_meta_changed == true and .git_meta_benign_changed == false'
sib2_fresh
printf '[remote.origin]\n\tfetch = +refs/heads/*:refs/heads/*\n' >> "$MAINREPO/.git/config"
changed "the deprecated [remote.origin] fetch with destination refs/heads/" '.git_meta_changed == true and .git_meta_benign_changed == false'
SIB_CALLS="$(tail -n +"$((SIB_LOG_START + 1))" "$GITLOG" | wc -l | tr -d ' ')"
[ "$SIB_CALLS" -gt 100 ] && ! tail -n +"$((SIB_LOG_START + 1))" "$GITLOG" | grep -v -x -e '-c|core.fsmonitor=false|-c|core.hooksPath=/dev/null' >/dev/null
check "every git call of this section carried -c core.fsmonitor=false -c core.hooksPath=/dev/null ($SIB_CALLS calls)" $?

echo ""
echo "Results: $PASS passed, $FAIL failed"
DONE=1
[ "$FAIL" -eq 0 ]
exit $?
