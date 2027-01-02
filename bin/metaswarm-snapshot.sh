#!/usr/bin/env bash
# metaswarm-snapshot.sh — the read-only change check that brackets a review (#137, C15, C18).
#
#   metaswarm-snapshot.sh [-C <dir>]
#       prints one opaque line and exits 0:
#       msnap1 <files_sha256> <gitmeta_sha256> <head_sha|unborn> <branch_b64|DETACHED>
#              <stash_count>:<stash_tip|none> <dirty_count> <epoch>
#   metaswarm-snapshot.sh [-C <dir>] --compare "<line>" [--json]
#       exit 0 unchanged, 1 changed, 2 error. Prints one summary line ("unchanged", or e.g.
#       "HEAD moved; 2 files changed"); with --json one object instead:
#       {"changed","head_moved","branch_changed","stash_changed","git_meta_changed",
#        "git_meta_benign_changed","files","summary"}
#       git_meta_benign_changed (#145) is true when the only git metadata change is a harmless
#       one (see "harmless config" below). It never makes "changed" true and never changes the
#       exit code; the plain summary then reads "unchanged; harmless git config change ignored
#       (...)", or names it beside the real changes.
#
# The one rule (C18): the "before" line is taken once and never replaced. ONLY exit 0 means the
# tree is unchanged. Exit 1 is a real change. Exit 2 is "could not check" (not a git work tree, a
# missing or garbled line, unreadable settings, a missing tool) and prints nothing on stdout; it
# never counts as unchanged. Nothing is stored: the verdict comes from the hashes in the line.
#
# What is compared (whole worktree, wherever it is run from):
#   files     git status --porcelain=v1 -z (tracked and untracked, not ignored), the content of
#             every modified and untracked file, the index entry (staged blob) of every path with
#             a staged change, and every file under each snapshot.watch_ignored
#             path. Ignored files are not checked anywhere else. A tracked file that carries an
#             index flag which hides it from git status (assume-unchanged, skip-worktree) is
#             recorded with the flag and its content. .beads/, .pi/subagents/ (run logs)
#             and snapshot.exempt paths are never checked. The two settings are read from the MAIN checkout's
#             .metaswarm/external-tools.yaml through metaswarm-host.sh config, and their values
#             are part of the hash, so a setting changed during the review is itself a change.
#   git meta  in the common git directory: config (and the values it includes), every file
#             under hooks/, info/attributes, info/exclude, config.worktree and
#             worktrees/*/config.worktree. The same set for every submodule git directory under
#             modules/ (nested ones too) and for the .git of every gitlink in the index, and of
#             every gitlink inside those (a .git file by its content, a .git directory like a git
#             directory).
#   submodules  the same scope as the top level: tracked files and untracked files that are not
#             ignored, by content, so an ignored test cache written inside one is not a change.
#             No git status, diff or filter ever runs inside one: the top-level git status gets
#             --ignore-submodules=dirty, and the files of each gitlink (nested ones too) are
#             listed with git ls-files --cached --others --exclude-standard, which only reads the
#             index and the ignore rules, and are then hashed by this script. Each gitlink is
#             recorded by its index entry and its checked-out commit, each file by its index
#             entry (with the flags above) and its content. A gitlink with no .git is hashed
#             whole. A gitlink whose files cannot be listed is an error (exit 2).
#   HEAD, the branch (or detached), the stash (count and tip).
#
# Harmless config (#145): linked worktrees share the common .git/config, and ordinary git
# commands in a sibling worktree write branch tracking into it. So the common git directory's
# config is compared by its PARSED values: the records git reports with scope "local" in ONE
# read of every scope (git config --show-scope --includes --list), which holds the values of
# every file that config includes, also when only a value in another scope (a remote url in the
# global config, for includeIf "hasconfig:remote.*.url:...") makes the include apply. A fixed
# allow-list of keys that ordinary branch commands write and that define no program, hook,
# filter or alias is left out. The allow-list, exactly:
#   branch.<name>.merge, branch.<name>.rebase, branch.<name>.description (any change);
#   branch.<name>.remote and branch.<name>.pushremote, when the value is the name of a remote
#     that has a url in the config as it is now (remote.<value>.url; a url change is never
#     harmless, so that remote was there before). Any other value (a URL, a path, ".", a name
#     with no such remote, no value) is compared like every other key;
#   ADDED values of remote.<name>.fetch whose destination (the part after the one ":", after
#     an optional leading "+") lies under refs/remotes/<name>/ of that same remote. A value
#     with no destination (no ":", or a negative "^" refspec), with a destination anywhere
#     else, or with ".." in it is compared like every other key.
# A value of those two kinds that was there before the line was taken and stays as it is
# changes nothing. Once it is unset or changed, the compare says git metadata changed: the
# line holds hashes only, so it cannot be told from a new value (stricter, never a pass).
# A removed or changed fetch value, every other key in any section (core.*, alias.*, filter.*,
# include.*, remote.*.url, anything unknown), the config becoming a symlink, a change to its
# executable bit, and every other git metadata item above is still a git metadata change. A
# config git cannot parse is one too (a snapshot cannot be taken of one: exit 2). Added fetch
# values are found by trying to leave out current ones, so they are recognised only while the
# config holds at most MAX_FETCH remote.*.fetch values; above that an added one is a git
# metadata change. The rule covers only the common git directory's own config: a submodule's
# config, config.worktree and the global and system config are compared whole.
# The <gitmeta_sha256> field is two halves of 32 hex characters (128 bits each): the first is
# the hash without the allow-list keys and without the raw bytes of the config, the second the
# hash of everything, raw bytes included. First half differs: git metadata changed. Only the
# second differs: a harmless change (git_meta_benign_changed), and the files are checked as
# usual. A line printed by an older version compares as a git metadata change.
#
# Git indirection (one class, closed here): git state outside the working files that changes
# WHAT git compares the working tree with, or WHERE git reads its repository, index or objects
# from, so that an edited tracked file would read as unchanged. Two defences, each enough alone:
#   never followed   every inherited GIT_* variable is dropped at startup (GIT_DIR, GIT_WORK_TREE,
#             GIT_INDEX_FILE, GIT_OBJECT_DIRECTORY, GIT_ALTERNATE_OBJECT_DIRECTORIES,
#             GIT_COMMON_DIR, GIT_NAMESPACE, GIT_CEILING_DIRECTORIES, GIT_CONFIG*,
#             GIT_REPLACE_REF_BASE, GIT_GRAFT_FILE, GIT_SHALLOW_FILE and any other), and every git
#             command runs with GIT_NO_REPLACE_OBJECTS=1 (replace refs are not followed, at the
#             top level and inside every gitlink) and GIT_NO_LAZY_FETCH=1 (a missing object in a
#             partial clone is an error, exit 2, never a fetch through a configured transport).
#   bound into git meta   for every git directory hashed above: the full list of refs/replace/*
#             (name and target), info/grafts, objects/info/alternates, shallow and commondir; and
#             for this worktree its .git (a file by content, a link by target) and, in a linked
#             worktree, its own commondir file. A change to any of them is a git
#             metadata change (exit 1, git_meta_changed), and the files are then not checked.
#             Outside the repository, for the same reason (they decide what git status lists
#             and which filter it starts): the values of the system and global git config, and
#             the global ignore and attributes files (core.excludesFile and core.attributesFile,
#             or git/ignore and git/attributes under XDG_CONFIG_HOME or HOME/.config).
#   not covered   the system-wide gitattributes file, an object file rewritten in place under
#             its old name, and an index whose cached stat data was forged to match an edited
#             file.
#
# Safety: the raw .git/config is hashed before anything else is read through git, every git
# command runs with -c core.fsmonitor=false -c core.hooksPath=/dev/null, and when the git
# metadata changed, compare reports that WITHOUT running git status (which could start a filter
# the changed config defines). It detects changes; it does not prevent or undo them, and it does
# not look outside the worktree and its git directory, except at the git config outside the
# repository named above. It writes nothing anywhere: no temporary file, no state, no index
# refresh.
# Bash 3.2 compatible. Requires git, jq, sha256sum or shasum, xargs, and metaswarm-host.sh (beside this
# script, or on PATH).

# The one place the git environment is set. Nothing git-related is inherited from the caller:
# a GIT_* variable could point every git command below at another repository, index, object
# store or config. The three exported here reach every git process this script starts.
# shellcheck disable=SC2086  # variable names: no spaces, no globs
unset ${!GIT_*}
export LC_ALL=C
export GIT_OPTIONAL_LOCKS=0
export GIT_NO_REPLACE_OBJECTS=1
export GIT_NO_LAZY_FETCH=1
set -o pipefail

INSPECT="inspect .git/config and .git/hooks before running git in this repo"
MAX_NAMES=200
MAX_FETCH=6
MAX_LINE=2048
HEX_RE='^([0-9a-f]{40}|[0-9a-f]{64})$'
LINE_RE='^msnap1 [0-9a-f]{64} [0-9a-f]{64} ([0-9a-f]{40}|[0-9a-f]{64}|unborn) ([A-Za-z0-9+/=]+|DETACHED) [0-9]{1,9}:([0-9a-f]{40}|[0-9a-f]{64}|none) [0-9]{1,9} [0-9]{1,12}$'

# Messages are fixed strings: no argument, path or file content is ever echoed.
die() { echo "metaswarm-snapshot.sh: $1" >&2; exit 2; }
die_usage() {
  {
    echo "metaswarm-snapshot.sh: $1"
    echo "usage: metaswarm-snapshot.sh [-C <dir>]                              print the snapshot line"
    echo "       metaswarm-snapshot.sh [-C <dir>] --compare \"<line>\" [--json]   exit 0 unchanged, 1 changed, 2 error"
  } >&2
  exit 2
}

# The only way this script runs git: a planted fsmonitor or hook never starts, and the
# environment set at the top applies (no replace refs, no lazy fetch, no inherited GIT_*).
sgit() { command git -c core.fsmonitor=false -c core.hooksPath=/dev/null "$@"; }

# resolve_link <path>: follow a symlink chain to the real file (portable: no readlink -f).
resolve_link() {
  local p="$1" t n=0
  while [ -L "$p" ] && [ "$n" -lt 40 ]; do
    t="$(readlink "$p")"
    case "$t" in /*) p="$t" ;; *) p="$(dirname "$p")/$t" ;; esac
    n=$((n + 1))
  done
  printf '%s\n' "$p"
}
SELF_DIR="$(cd -P "$(dirname "$(resolve_link "${BASH_SOURCE[0]}")")" 2>/dev/null && pwd -P)"

# --- hashing ---

SHA_TOOL=""
# sha_stdin: SHA-256 of stdin as 64 hex characters; fails when the tool fails.
sha_stdin() {
  local out
  if [ "$SHA_TOOL" = sha256sum ]; then out="$(sha256sum)" || return 1; else out="$(shasum -a 256)" || return 1; fi
  out="${out%% *}"
  [ "${#out}" = 64 ] || return 1
  printf '%s\n' "$out"
}
sha_file() { { sha_stdin < "$1"; } 2>/dev/null; }
# hash_files: NUL-separated paths on stdin, "<sha256>  <path>" lines out (one process per batch,
# so a tree with many dirty files stays fast). Fails when a file cannot be read.
hash_files() {
  if [ "$SHA_TOOL" = sha256sum ]; then xargs -0 sha256sum 2>/dev/null; else xargs -0 shasum -a 256 2>/dev/null; fi
}

EXEMPT=()
WATCH=()
# is_exempt <worktree-relative path>: under .beads/, .pi/subagents/ (pi-subagents writes its run logs
# there while a reviewer runs) or a snapshot.exempt path (literal match).
is_exempt() {
  local p="$1" e
  case "$p" in .beads | .beads/* | .pi/subagents | .pi/subagents/*) return 0 ;; esac
  for e in ${EXEMPT[@]+"${EXEMPT[@]}"}; do
    case "$p" in "$e" | "$e"/*) return 0 ;; esac
  done
  return 1
}

# leaf <path> <tree|meta>: one record for what is at <path>. A file is its content hash and
# executable bit; a symlink is its target (meta: and the content it points at); a directory
# (a nested repository or a submodule in git status) is the hash of everything under it.
leaf() {
  local p="$1" h x
  if [ -L "$p" ]; then
    h="$(readlink "$p")" || return 1
    if [ "$2" = meta ] && [ -f "$p" ]; then
      x="$(sha_file "$p")" || return 1
      printf 'l %q %s\n' "$h" "$x"
    else
      printf 'l %q\n' "$h"
    fi
  elif [ -f "$p" ]; then
    h="$(sha_file "$p")" || return 1
    x=-
    if [ -x "$p" ]; then x=x; fi
    printf 'f %s %s\n' "$x" "$h"
  elif [ -d "$p" ]; then
    h="$(walk "$p" "$2" | sha_stdin)" || return 1
    printf 'd %s\n' "$h"
  elif [ -e "$p" ]; then
    printf 'o\n'
  else
    printf 'gone\n'
  fi
}

# walk_list <path> <tree|meta> <f|x|l>: NUL-separated names under <path>, in byte order, of the
# regular files (f), the executable regular files (x) or the symlinks (l).
# tree: paths are worktree-relative (./...); nested .git directories and exempt paths are
# skipped (a nested .git FILE, which names the git directory to use, is hashed like any file).
walk_list() {
  local f mode="$2" pre=() sel=(-type f)
  if [ "$mode" = tree ]; then pre=(-name .git -type d -prune -o); fi
  case "$3" in
    x) sel=(-type f -perm -100) ;;
    l) sel=(-type l) ;;
  esac
  find "$1" ${pre[@]+"${pre[@]}"} "${sel[@]}" -print0 2>/dev/null | sort -z | while IFS= read -r -d '' f; do
    if [ "$mode" = tree ] && is_exempt "${f#./}"; then continue; fi
    printf '%s\0' "$f"
  done
}

# walk <path> <tree|meta>: the content hash of every regular file under <path>, then which of
# them are executable, then every symlink (meta: with the content it points at).
walk() {
  local f mode="$2"
  walk_list "$1" "$mode" f | hash_files || return 1
  walk_list "$1" "$mode" x | while IFS= read -r -d '' f; do printf 'x %q\n' "$f"; done || return 1
  walk_list "$1" "$mode" l | while IFS= read -r -d '' f; do
    printf 'T %q ' "$f"
    leaf "$f" "$mode" || exit 3
  done
}

# meta_file <label> <path>: a record for one git metadata file (link target and content).
meta_file() {
  printf 'M %s ' "$1"
  if [ -e "$2" ] || [ -L "$2" ]; then leaf "$2" meta; else printf 'missing\n'; fi
}

# --- the common git directory's config (#145: parsed, with an allow-list of harmless keys) ---

TOP_RAW=""
TOP_KIND=""
CFG_RECS=()
CFG_REMOTES=()
CFG_NFETCH=0
OUTSIDE_H=""
# top_config <common git dir>: reads the config of the common git directory, the raw bytes FIRST,
# then every config value in effect in ONE git config read of every scope. Run from the worktree
# root. Sets TOP_RAW (the record of the raw file: link target, executable bit, content hash),
# TOP_KIND (what it is: a file with its executable bit, or a symlink with its target; never its
# content), CFG_RECS (every "key<newline>value" record git reports with scope "local": the
# config's own values and those of every file it includes, in file order), CFG_REMOTES (the
# name of every remote that has a url among them), CFG_NFETCH (how many of them are
# remote.<name>.fetch) and OUTSIDE_H (the hash of every record of any other scope: system,
# global, this worktree's config.worktree, the command line, and what they include, as
# "<scope> NUL <key><newline><value> NUL" pairs). Each record goes to exactly one of the two,
# by the scope git reports, so an include that only another scope's value turns on (includeIf
# "hasconfig:remote.*.url:...") is under the same rules as the rest of the local config, and
# all the values come from the same observation.
# Returns 1 when the raw file or a hash cannot be read, and 2 when git cannot list the config
# or the list is not whole pairs. git config --list only reads.
top_config() {
  local c="$1/config" scope r k x ok=0 out=()
  TOP_RAW="$(meta_file config "$c")" || return 1
  if [ -L "$c" ]; then
    r="$(readlink "$c")" || return 1
    TOP_KIND="$(printf 'l %q' "$r")"
  elif [ -f "$c" ]; then
    x=-
    if [ -x "$c" ]; then x=x; fi
    TOP_KIND="f $x"
  elif [ -e "$c" ]; then TOP_KIND=o
  else TOP_KIND=missing; fi
  CFG_RECS=()
  CFG_REMOTES=()
  CFG_NFETCH=0
  OUTSIDE_H=""
  while IFS= read -r -d '' scope; do
    if [ "$scope" = '!ok' ]; then ok=1; break; fi
    IFS= read -r -d '' r || return 2
    if [ "$scope" != local ]; then
      out[${#out[@]}]="$scope"
      out[${#out[@]}]="$r"
      continue
    fi
    CFG_RECS[${#CFG_RECS[@]}]="$r"
    k="${r%%$'\n'*}"
    case "$k" in
      remote.?*.fetch) CFG_NFETCH=$((CFG_NFETCH + 1)) ;;
      remote.?*.url) k="${k#remote.}"; CFG_REMOTES[${#CFG_REMOTES[@]}]="${k%.url}" ;;
    esac
  done < <(sgit config --show-scope --includes -z --list 2>/dev/null && printf '!ok\0')
  [ "$ok" = 1 ] || return 2
  OUTSIDE_H="$(if [ "${#out[@]}" -gt 0 ]; then printf '%s\0' "${out[@]}"; fi | sha_stdin)" || return 1
}

# names_remote <record>: the record has a value, and it is the name of a remote that has a url
# (CFG_REMOTES). Compared as whole strings: a URL, a path, "." or a part of a name is no match.
names_remote() {
  local v n
  case "$1" in *$'\n'*) v="${1#*$'\n'}" ;; *) return 1 ;; esac
  for n in ${CFG_REMOTES[@]+"${CFG_REMOTES[@]}"}; do
    if [ "$v" = "$n" ]; then return 0; fi
  done
  return 1
}

# fetch_own <remote.<name>.fetch record>: the refspec writes only under refs/remotes/<name>/
# of that same remote: one ":" (after an optional leading "+"; a negative "^" refspec has no
# destination), then refs/remotes/<name>/ and something more, with no ".." anywhere.
fetch_own() {
  local k="${1%%$'\n'*}" v dst pre
  case "$1" in *$'\n'*) v="${1#*$'\n'}" ;; *) return 1 ;; esac
  k="${k#remote.}"
  pre="refs/remotes/${k%.fetch}/"
  v="${v#+}"
  case "$v" in ^* | *..* | *:*:*) return 1 ;; *:*) ;; *) return 1 ;; esac
  dst="${v#*:}"
  [ "${#dst}" -gt "${#pre}" ] && [ "${dst:0:${#pre}}" = "$pre" ]
}

# cfg_hash <all | fetch mask>: the hash of the CFG_RECS records. "all": every record. A number:
# the records without the allow-list ones (the header lists them; git prints key names in
# lower case, and a variable name holds no dot, so "branch.<anything>.remote" is that variable
# of a [branch "<anything>"] section), and without the n-th remote.<name>.fetch record for
# every bit n set in the mask when that record passes fetch_own (0: every fetch record is kept).
cfg_hash() {
  local mask="$1" r n=0
  for r in ${CFG_RECS[@]+"${CFG_RECS[@]}"}; do
    if [ "$mask" != all ]; then
      case "${r%%$'\n'*}" in
        branch.?*.merge | branch.?*.rebase | branch.?*.description) continue ;;
        branch.?*.remote | branch.?*.pushremote)
          if names_remote "$r"; then continue; fi
          ;;
        remote.?*.fetch)
          n=$((n + 1))
          if [ $(((mask >> (n - 1)) & 1)) = 1 ] && fetch_own "$r"; then continue; fi
          ;;
      esac
    fi
    printf '%s\0' "$r"
  done | sha_stdin
}

REST_H=""
# strict_half <fetch mask>: the first half of the git metadata field: what the config is, its
# parsed values without the allow-list keys, and every other git metadata item (REST_H).
strict_half() {
  local h
  h="$(cfg_hash "$1")" || return 1
  h="$(printf 'M config-kind %s\neffective-strict %s\nrest %s\n' "$TOP_KIND" "$h" "$REST_H" | sha_stdin)" || return 1
  printf '%s\n' "${h:0:32}"
}
# full_half: the second half: the raw config record, every parsed value and REST_H.
full_half() {
  local h
  h="$(cfg_hash all)" || return 1
  h="$(printf '%s\neffective %s\nrest %s\n' "$TOP_RAW" "$h" "$REST_H" | sha_stdin)" || return 1
  printf '%s\n' "${h:0:32}"
}

# gitdir_meta <git dir> <top|sub>: the replace refs, hooks, attributes, excludes, the
# per-worktree configs and the indirection files (grafts, alternates, shallow, commondir) of one
# git directory. sub (any git directory but the common one of this worktree) starts with its
# raw config and then every config value in effect for it (compared whole); top is the common
# git directory of this worktree, whose config top_config has already read (unreadable refs
# are an error). git config --list and git for-each-ref only read.
gitdir_meta() {
  local c="$1" h
  if [ "$2" != top ]; then
    meta_file config "$c/config" || return 1
    if [ -f "$c/config" ]; then
      # Not every directory under modules/ that holds a HEAD is a git directory (a remote with
      # a branch named "config" gives refs/remotes/<remote>/{HEAD,config}). One that git cannot
      # read gets a fixed mark: its raw config is hashed above, and it becoming readable later
      # changes this record. Every scope is listed, as in top_config: an include that only a
      # value of another scope turns on is in effect for this git directory too.
      h="$(sgit --git-dir="$c" config --show-scope --includes -z --list 2>/dev/null | sha_stdin)" || h=unreadable
      printf 'effective %s\n' "$h"
    fi
  fi
  # Every replace ref, by name and target. They are never followed (GIT_NO_REPLACE_OBJECTS); a
  # new, deleted or re-pointed one is still a change to what plain git would show.
  if [ "$2" = top ]; then
    h="$(sgit for-each-ref --format='%(refname) %(objectname)' refs/replace/ 2>/dev/null | sha_stdin)" || return 1
  elif [ -f "$c/config" ]; then
    h="$(sgit --git-dir="$c" for-each-ref --format='%(refname) %(objectname)' refs/replace/ 2>/dev/null | sha_stdin)" || h=unreadable
  else
    h=none
  fi
  printf 'replace %s\n' "$h"
  (
    cd "$c" 2>/dev/null || exit 1
    if [ -L hooks ]; then
      h="$(readlink hooks)" || exit 1
      printf 'hooks-link %q\n' "$h"
    fi
    if [ -d hooks ]; then
      (cd hooks 2>/dev/null && walk . meta) || exit 1
    else
      printf 'hooks none\n'
    fi
    meta_file info/attributes info/attributes || exit 1
    meta_file info/exclude info/exclude || exit 1
    meta_file config.worktree config.worktree || exit 1
    meta_file info/grafts info/grafts || exit 1
    meta_file objects/info/alternates objects/info/alternates || exit 1
    meta_file shallow shallow || exit 1
    meta_file commondir commondir || exit 1
    if [ -d worktrees ]; then
      find worktrees -mindepth 2 -maxdepth 2 -name config.worktree -print0 2>/dev/null | sort -z |
        while IFS= read -r -d '' f; do
          printf 'T %q ' "$f"
          leaf "$f" meta || exit 3
        done || exit 1
    fi
  ) || return 1
}

# outside_file <label> <config key> <default name>: a record for the global ignore or attributes
# file: the one the config key names (in any scope), or git/<default name> under XDG_CONFIG_HOME
# or HOME/.config. git config --get exits 1 when the key is not set; any other failure is an error.
outside_file() {
  local p rc=0
  p="$(sgit config --type=path --get "$2" 2>/dev/null)" || rc=$?
  [ "$rc" = 0 ] || [ "$rc" = 1 ] || return 1
  if [ "$rc" = 1 ] || [ -z "$p" ]; then
    if [ -n "${XDG_CONFIG_HOME:-}" ]; then
      p="$XDG_CONFIG_HOME/git/$3"
    elif [ -n "${HOME:-}" ]; then
      p="$HOME/.config/git/$3"
    else
      printf 'M %s none\n' "$1"
      return 0
    fi
  fi
  meta_file "$1" "$p"
}

# outside_meta: the git config outside the repository that decides what git status lists and
# which filter it starts: every config value in effect there (OUTSIDE_H, which top_config set
# from the same read as the local values), then the global ignore and attributes files. Run
# from the worktree root, after top_config.
outside_meta() {
  [ "${#OUTSIDE_H}" = 64 ] || return 1
  printf 'config-all %s\n' "$OUTSIDE_H"
  outside_file global-ignore core.excludesFile ignore || return 1
  outside_file global-attributes core.attributesFile attributes || return 1
}

# in_repo <rel> <git arguments>: read-only git plumbing on the repository at ./<rel>, or on this
# worktree when <rel> is empty. A gitlink's repository is named by its own .git and its own
# directory, so a core.worktree in its config cannot point the command somewhere else.
in_repo() {
  local rel="$1"
  shift
  if [ -z "$rel" ]; then
    sgit "$@"
  else
    (cd "./$rel" 2>/dev/null && sgit --git-dir=.git --work-tree=. "$@")
  fi
}

# gitlinks [<rel>]: the index entries of the submodules ("160000 <sha> <stage><TAB><path>") of the
# repository at ./<rel> (default: this worktree), NUL-separated, followed by an end mark that
# only a successful run prints. ls-files only reads the index. The tr pair swaps NUL and newline
# so grep sees one entry per line.
gitlinks() {
  in_repo "${1:-}" ls-files -s -z 2>/dev/null | tr '\n\0' '\0\n' | { grep -a '^160000 ' || true; } | tr '\n\0' '\0\n' &&
    printf '!ok\0'
}

# has_repo <worktree-relative path>: a real directory (not a symlink to one) that holds a .git.
has_repo() {
  [ ! -L "./$1" ] && [ -d "./$1" ] && { [ -e "./$1/.git" ] || [ -L "./$1/.git" ]; }
}

# gitlink_meta <rel>: the .git of every gitlink in the index of the repository at ./<rel> (empty:
# this worktree), then the same for the gitlinks inside each one. A gitlink whose index cannot
# be read is an error.
gitlink_meta() {
  local rel="$1" base="" e fp g ok=0
  if [ -n "$rel" ]; then base="$rel/"; fi
  while IFS= read -r -d '' e; do
    if [ "$e" = '!ok' ]; then ok=1; continue; fi
    ok=0
    fp="$base${e#*$'\t'}"
    g="./$fp/.git"
    printf 'gitlink %q ' "$fp"
    if [ -d "$g" ] && [ ! -L "$g" ]; then
      printf 'dir\n'
      gitdir_meta "$g" sub || return 1
    elif [ -e "$g" ] || [ -L "$g" ]; then
      leaf "$g" meta || return 1
    else
      printf 'missing\n'
    fi
    if has_repo "$fp"; then
      gitlink_meta "$fp" || return 1
    fi
  done < <(gitlinks "$rel")
  [ "$ok" = 1 ] || return 1
}

# gitmeta_manifest <absolute common git dir> <absolute git dir>: where this worktree's repository
# is read from (its .git, and a linked worktree's own pointers), the common git directory
# (without its config: top_config), the git config outside the repository, then every git directory under modules/ (a directory that
# holds a HEAD; submodules of submodules live deeper in the same tree), then the .git of every
# gitlink in the index, nested ones too. Run from the worktree root.
gitmeta_manifest() {
  local c="$1" g="$2" e p h
  if [ -d ./.git ] && [ ! -L ./.git ]; then
    printf 'M dotgit dir\n'
  else
    meta_file dotgit ./.git || return 1
  fi
  if [ "$g" != "$c" ]; then
    meta_file worktree-commondir "$g/commondir" || return 1
  fi
  gitdir_meta "$c" top || return 1
  outside_meta || return 1
  if [ -L "$c/modules" ]; then
    h="$(readlink "$c/modules")" || return 1
    printf 'modules-link %q\n' "$h"
  fi
  if [ -d "$c/modules" ]; then
    while IFS= read -r -d '' e; do
      p="${e%/HEAD}"
      printf 'module %q\n' "$p"
      gitdir_meta "$c/modules/$p" sub || return 1
    done < <(cd "$c/modules" 2>/dev/null && find . -name HEAD -print0 2>/dev/null | sort -z)
  fi
  gitlink_meta "" || return 1
}

# git_status: the one status command (root-relative paths, NUL-separated, every untracked file),
# followed by an end mark that only a successful run prints. --ignore-submodules=dirty: git
# compares a submodule's checked-out commit with the index itself and never starts a git process
# inside the submodule, so a filter the submodule's config defines cannot run.
git_status() {
  sgit status --porcelain=v1 -z --untracked-files=all --no-renames --ignore-submodules=dirty 2>/dev/null &&
    printf '!ok\0'
}

# repo_entries <rel>: index entries, NUL-separated, followed by an end mark that only a
# successful run prints. ls-files only reads the index, the ignore rules and the directory
# names: it never hashes a file, so it never starts a filter.
#   <rel> empty (this worktree, whose files git status already covers): only the gitlinks and
#     the tracked files that carry an index flag, "<tag> <mode> <sha> <stage><TAB><path>". The
#     tag is H for a plain entry; assume-unchanged makes it lowercase and skip-worktree makes it
#     S, and git status does not report an edit of either.
#   <rel> a gitlink: every tracked file in that form, and every untracked file that is not
#     ignored as "? <path>" (an untracked repository as "? <path>/").
repo_entries() {
  if [ -z "$1" ]; then
    sgit ls-files -s -v -z 2>/dev/null | tr '\n\0' '\0\n' | { grep -a -v -E '^H 1[02][0-9]{4} ' || true; } | tr '\n\0' '\0\n' &&
      printf '!ok\0'
  else
    in_repo "$1" ls-files -s -v -z --cached --others --exclude-standard 2>/dev/null && printf '!ok\0'
  fi
}

# scan_repo <rel> <visit>: calls <visit> <kind> <index entry> <worktree-relative path> for every
# entry of repo_entries, then does the same inside every gitlink (nested ones too). Kinds: link
# (a gitlink that holds a repository; the entry carries its checked-out commit, read through
# its .git with plumbing only), bare (a gitlink with no repository in it) and file. .beads/ and
# snapshot.exempt paths are skipped. Fails when a listing or a visit fails.
scan_repo() {
  local rel="$1" fn="$2" base="" e tag info path fp h ok=0
  if [ -n "$rel" ]; then base="$rel/"; fi
  while IFS= read -r -d '' e; do
    if [ "$e" = '!ok' ]; then ok=1; continue; fi
    ok=0
    tag="${e:0:1}"
    if [ "$tag" = '?' ]; then
      info=-
      path="${e:2}"
    else
      e="${e:2}"
      info="${e%%$'\t'*}"
      path="${e#*$'\t'}"
    fi
    fp="$base${path%/}"
    if is_exempt "$fp"; then continue; fi
    case "$info" in
      160000\ *)
        if has_repo "$fp"; then
          h="$(in_repo "$fp" rev-parse -q --verify 'HEAD^{commit}' 2>/dev/null)" || h=none
          [[ "$h" =~ $HEX_RE ]] || h=none
          "$fn" link "$tag $info $h" "$fp" || return 1
          scan_repo "$fp" "$fn" || return 1
        else
          "$fn" bare "$tag $info" "$fp" || return 1
        fi
        ;;
      *) "$fn" file "$tag $info" "$fp" || return 1 ;;
    esac
  done < <(repo_entries "$rel")
  [ "$ok" = 1 ] || return 1
}

REG=()
# entry_record <path>: finishes one record. A regular file is its executable bit here and its
# content hash later (REG is hashed in one batch); anything else is what leaf prints.
entry_record() {
  local x=-
  if [ ! -L "$1" ] && [ -f "$1" ]; then
    if [ -x "$1" ]; then x=x; fi
    printf 'f %s\n' "$x"
    REG[${#REG[@]}]="$1"
  else
    leaf "$1" tree
  fi
}

# files_visit: the scan_repo visitor that writes the records.
# shellcheck disable=SC2329  # called through scan_repo
files_visit() {
  case "$1" in
    link) printf 'G %q %q\n' "$2" "$3" ;;
    bare)
      printf 'N %q %q ' "$2" "$3"
      entry_record "./$3"
      ;;
    *)
      printf 'F %q %q ' "$2" "$3"
      entry_record "./$3"
      ;;
  esac
}

# files_manifest: the settings, then one record per git status entry, one per flagged tracked
# file and per file inside a gitlink, the content hashes of the regular files among them, then
# the watched ignored paths. Run from the worktree root.
files_manifest() {
  local e p ok=0 staged=()
  REG=()
  for e in ${EXEMPT[@]+"${EXEMPT[@]}"}; do printf 'X %q\n' "$e"; done
  for e in ${WATCH[@]+"${WATCH[@]}"}; do printf 'I %q\n' "$e"; done
  while IFS= read -r -d '' e; do
    if [ "$e" = '!ok' ]; then ok=1; continue; fi
    ok=0
    p="${e:3}"
    if is_exempt "$p"; then continue; fi
    printf 'S %q ' "$e"
    entry_record "./${p%/}" || return 1
    case "${e:0:1}" in ' ' | '?') ;; *) staged+=("${p%/}") ;; esac
  done < <(git_status)
  [ "$ok" = 1 ] || return 1
  # The index entry (mode, staged blob, stage) of every path with a staged change: a partially
  # staged file (MM) can get new staged content while its working-tree bytes and its status
  # stay the same. ls-files only reads the index. The whole index is read (no pathspec on the
  # command line, so a huge staged set cannot overflow the argument limit); .beads and exempt
  # paths are skipped.
  if [ "${#staged[@]}" -gt 0 ]; then
    ok=0
    while IFS= read -r -d '' e; do
      if [ "$e" = '!ok' ]; then ok=1; continue; fi
      is_exempt "${e#*$'\t'}" && continue
      printf 'T %q\n' "$e"
    done < <(sgit ls-files -s -z 2>/dev/null && printf '!ok\0')
    [ "$ok" = 1 ] || return 1
  fi
  scan_repo "" files_visit || return 1
  if [ "${#REG[@]}" -gt 0 ]; then
    printf '%s\0' "${REG[@]}" | hash_files || return 1
  fi
  for e in ${WATCH[@]+"${WATCH[@]}"}; do
    if [ -e "./$e" ] || [ -L "./$e" ]; then
      walk "./$e" tree || return 1
    else
      printf 'I-absent %q\n' "$e"
    fi
  done
}

# --- settings ---

HOSTSH=""
CFG=""
# read_setting <key>: the list's entries, one per line, each a clean worktree-relative path.
# Fails (never "empty") when the reader fails or an entry is absolute, climbs out with "..",
# holds a control character or names the whole tree.
read_setting() {
  local out
  out="$("${BASH:-bash}" "$HOSTSH" config "$1" --config "$CFG")" || return 1
  case "$out" in '{"key":'*) ;; *) return 1 ;; esac
  printf '%s' "$out" | jq -r --arg key "$1" '
    if .key != $key then error("key") else . end
    | (if .value == null then [] else .value end)
    | if type != "array" then error("list") else .[] end
    | if type != "string" then error("entry") else . end
    | if startswith("/") or any(explode[]; . < 32 or . == 127) then error("entry") else . end
    | split("/")
    | if any(.[]; . == "..") then error("entry") else . end
    | map(select(. != "" and . != "."))
    | if length == 0 then error("entry") else join("/") end' 2>/dev/null
}

# load_settings <top> <gitdir> <common>: fills EXEMPT and WATCH or exits 2.
load_settings() {
  local main out line oldifs="$IFS"
  if [ -n "$SELF_DIR" ] && [ -f "$SELF_DIR/metaswarm-host.sh" ]; then
    HOSTSH="$SELF_DIR/metaswarm-host.sh"
  else
    HOSTSH="$(command -v metaswarm-host.sh 2>/dev/null)" || HOSTSH=""
  fi
  [ -n "$HOSTSH" ] || die "metaswarm-host.sh not found beside this script or on PATH, so the snapshot settings cannot be read"
  # The same rule as metaswarm-host.sh default_config_path: a linked worktree of a normal
  # repository reads the main checkout's file; anything else (main checkout, submodule, linked
  # worktree of a bare or separate-git-dir repository) reads this checkout's own.
  if [ "$2" != "$3" ] && [ "$(basename "$3")" = .git ]; then
    main="$(dirname "$3")"
    # As metaswarm-host.sh: no config there but one in this worktree means the main checkout
    # cannot be trusted (a separate git dir itself named .git), so fail closed.
    if [ ! -e "$main/.metaswarm/external-tools.yaml" ] && [ ! -L "$main/.metaswarm/external-tools.yaml" ] &&
      { [ -e "$1/.metaswarm/external-tools.yaml" ] || [ -L "$1/.metaswarm/external-tools.yaml" ]; }; then
      die "cannot locate the main checkout: the directory git reports for it has no .metaswarm/external-tools.yaml while this worktree has one; use a layout where the main checkout can be located (a repository whose .git directory is inside its main checkout)"
    fi
  else
    main="$1"
  fi
  CFG="$main/.metaswarm/external-tools.yaml"
  EXEMPT=()
  WATCH=()
  out="$(read_setting snapshot.exempt)" || die "could not read snapshot.exempt from the main checkout's .metaswarm/external-tools.yaml (entries must be paths inside the worktree, without ..)"
  IFS='
'
  set -f
  for line in $out; do EXEMPT[${#EXEMPT[@]}]="$line"; done
  set +f
  IFS="$oldifs"
  out="$(read_setting snapshot.watch_ignored)" || die "could not read snapshot.watch_ignored from the main checkout's .metaswarm/external-tools.yaml (entries must be paths inside the worktree, without ..)"
  IFS='
'
  set -f
  for line in $out; do WATCH[${#WATCH[@]}]="$line"; done
  set +f
  IFS="$oldifs"
}

# --- HEAD, branch, stash (plumbing only: none of these starts a filter, hook or pager) ---

capture_refs() {
  local b rc=0 n
  HEAD_NOW="$(sgit rev-parse -q --verify 'HEAD^{commit}' 2>/dev/null)" || HEAD_NOW=unborn
  [[ "$HEAD_NOW" =~ $HEX_RE ]] || HEAD_NOW=unborn
  b="$(sgit symbolic-ref -q --short HEAD 2>/dev/null)" || rc=$?
  if [ "$rc" = 0 ] && [ -n "$b" ]; then
    BRANCH_NOW="$(printf '%s' "$b" | base64 | tr -d '\n')" || die "could not encode the branch name"
    [ -n "$BRANCH_NOW" ] || die "could not encode the branch name"
  elif [ "$rc" = 1 ]; then
    BRANCH_NOW=DETACHED
  else
    die "could not read the current branch"
  fi
  b="$(sgit rev-parse -q --verify refs/stash 2>/dev/null)" || b=none
  if [[ "$b" =~ $HEX_RE ]]; then
    n="$(sgit rev-list -g --count refs/stash 2>/dev/null)" || die "could not count the stash"
    case "$n" in '' | *[!0-9]*) die "could not count the stash" ;; esac
    STASH_NOW="$n:$b"
  else
    STASH_NOW="0:none"
  fi
}

# --- naming what changed (never decides the verdict) ---

mtime() { stat -c %Y "$1" 2>/dev/null || stat -f %m "$1" 2>/dev/null; }

NAMES=()
NAMES_TOTAL=0
# note_if_newer <path>: counts the path, and keeps up to MAX_NAMES of them, when it still
# exists and was modified at or after the snapshot's epoch.
note_if_newer() {
  local m k
  [ -e "./$1" ] || [ -L "./$1" ] || return 0
  m="$(mtime "./$1")" || return 0
  case "$m" in '' | *[!0-9]*) return 0 ;; esac
  [ "$m" -ge "$L_EPOCH" ] || return 0
  for k in ${NAMES[@]+"${NAMES[@]}"}; do
    if [ "$k" = "./$1" ]; then return 0; fi
  done
  NAMES_TOTAL=$((NAMES_TOTAL + 1))
  # Kept with a leading "./" so a name that starts with "-" is never read as a jq option.
  if [ "${#NAMES[@]}" -lt "$MAX_NAMES" ]; then NAMES[${#NAMES[@]}]="./$1"; fi
  return 0
}
# note_tree <path>: note_if_newer for every file under a directory (exempt paths and nested .git
# directories left out).
note_tree() {
  local e
  while IFS= read -r -d '' e; do
    e="${e#./}"
    if is_exempt "$e"; then continue; fi
    note_if_newer "$e"
  done < <(find "./$1" -name .git -type d -prune -o -type f -print0 2>/dev/null | sort -z)
}
# names_visit: the scan_repo visitor that names the files the files check covers.
# shellcheck disable=SC2329  # called through scan_repo
names_visit() {
  if [ "$1" = link ]; then return 0; fi
  if [ ! -L "./$3" ] && [ -d "./$3" ]; then note_tree "$3"; else note_if_newer "$3"; fi
}
changed_names() {
  local e w
  while IFS= read -r -d '' e; do
    if [ "$e" = '!ok' ]; then continue; fi
    e="${e:3}"
    if is_exempt "$e"; then continue; fi
    note_if_newer "${e%/}"
  done < <(git_status)
  for w in ${WATCH[@]+"${WATCH[@]}"}; do
    if [ -e "./$w" ]; then note_tree "$w"; fi
  done
  scan_repo "" names_visit || true
}

# --- main ---

DIR=""
DIR_SET=0
MODE=snapshot
LINE=""
JSON=0
while [ "$#" -gt 0 ]; do
  case "$1" in
    -C)
      [ "$#" -ge 2 ] || die_usage "-C needs a directory"
      [ "$DIR_SET" = 0 ] || die_usage "-C given twice"
      [ -n "$2" ] || die_usage "-C needs a directory"
      DIR="$2"; DIR_SET=1; shift 2 ;;
    --compare)
      [ "$#" -ge 2 ] || die_usage "--compare needs the line a snapshot printed"
      [ "$MODE" = snapshot ] || die_usage "--compare given twice"
      MODE=compare; LINE="$2"; shift 2 ;;
    --json) JSON=1; shift ;;
    *) die_usage "unknown argument" ;;
  esac
done
if [ "$JSON" = 1 ] && [ "$MODE" != compare ]; then die_usage "--json belongs to --compare"; fi

if [ "$MODE" = compare ]; then
  # The line is checked as a whole before any part is used; it is data and is never evaluated.
  [ "${#LINE}" -le "$MAX_LINE" ] && [[ "$LINE" =~ $LINE_RE ]] || die "the snapshot line is missing or garbled (expected the exact line a snapshot printed); this is a check error, not an unchanged tree"
  # shellcheck disable=SC2086  # validated above: eight space-separated fields, no glob characters
  set -- $LINE
  L_FILES="$2"; L_META="$3"; L_HEAD="$4"; L_BRANCH="$5"; L_STASH="$6"; L_DIRTY="$7"; L_EPOCH="$8"
  L_DIRTY=$((10#$L_DIRTY)); L_EPOCH=$((10#$L_EPOCH))
fi

command -v git >/dev/null 2>&1 || die "git not found"
command -v jq >/dev/null 2>&1 || die "jq not found"
if command -v sha256sum >/dev/null 2>&1; then
  SHA_TOOL=sha256sum
elif command -v shasum >/dev/null 2>&1; then
  SHA_TOOL=shasum
else
  die "no SHA-256 tool found (sha256sum or shasum)"
fi

head_moved=false
branch_changed=false
stash_changed=false
meta_changed=false
meta_benign=false
files_changed=false
summary=""
BENIGN_NOTE="harmless git config change ignored (branch tracking or description, or an added fetch refspec)"
add_part() { summary="$summary${summary:+; }$1"; }
# meta_changed_parts: the verdict "git metadata changed". No git status after it: the changed
# config could define a filter that it would start.
meta_changed_parts() {
  meta_changed=true
  add_part ".git/config or .git/hooks changed"
  add_part "files not checked"
  add_part "$INSPECT"
}
# finish: prints the compare result and exits 0 (unchanged) or 1 (changed).
finish() {
  local changed=false
  if [ "$head_moved" = true ] || [ "$branch_changed" = true ] || [ "$stash_changed" = true ] ||
    [ "$meta_changed" = true ] || [ "$files_changed" = true ]; then
    changed=true
    if [ "$meta_benign" = true ]; then add_part "$BENIGN_NOTE"; fi
  elif [ "$meta_benign" = true ]; then
    summary="unchanged; $BENIGN_NOTE"
  else
    summary=unchanged
  fi
  if [ "$JSON" = 1 ]; then
    jq -cn --argjson changed "$changed" --argjson head_moved "$head_moved" \
      --argjson branch_changed "$branch_changed" --argjson stash_changed "$stash_changed" \
      --argjson git_meta_changed "$meta_changed" --argjson git_meta_benign_changed "$meta_benign" \
      --arg summary "$summary" \
      '{changed: $changed, head_moved: $head_moved, branch_changed: $branch_changed,
        stash_changed: $stash_changed, git_meta_changed: $git_meta_changed,
        git_meta_benign_changed: $git_meta_benign_changed,
        files: [$ARGS.positional[] | .[2:]], summary: $summary}' \
      --args ${NAMES[@]+"${NAMES[@]}"} || die "could not print the result"
  else
    printf '%s\n' "$summary" || die "could not print the result"
  fi
  if [ "$changed" = true ]; then exit 1; fi
  exit 0
}

if [ "$DIR_SET" = 1 ]; then
  cd "$DIR" 2>/dev/null || die "cannot enter the directory given with -C"
fi
TOP="$(sgit rev-parse --show-toplevel 2>/dev/null)" || TOP=""
if [ -z "$TOP" ]; then
  # Fail closed (#145): a config git can no longer parse is a git metadata change for a compare,
  # not an unchanged tree. Git's own message (LC_ALL=C) says so; only the fixed words are
  # matched and nothing of it is printed. Anything else stays "could not check" (exit 2).
  if [ "$MODE" = compare ]; then
    case "$(sgit rev-parse --show-toplevel 2>&1 >/dev/null)" in
      *"bad config"*)
        meta_changed_parts
        finish
        ;;
    esac
  fi
  die "not inside a git work tree"
fi
cd "$TOP" 2>/dev/null || die "cannot enter the worktree root"
TOP="$(pwd -P)"
COMMON="$(sgit rev-parse --git-common-dir 2>/dev/null)" || COMMON=""
GITDIR="$(sgit rev-parse --git-dir 2>/dev/null)" || GITDIR=""
[ -n "$COMMON" ] && [ -n "$GITDIR" ] || die "cannot locate the git directory"
COMMON="$(cd "$COMMON" 2>/dev/null && pwd -P)" || die "cannot locate the git directory"
GITDIR="$(cd "$GITDIR" 2>/dev/null && pwd -P)" || die "cannot locate the git directory"

EPOCH="$(date +%s)"
case "$EPOCH" in '' | *[!0-9]*) die "could not read the clock" ;; esac

# Git metadata first: the raw config is read before any git command that acts on the tree.
META_ERR="could not read the git metadata (.git/config, .git/hooks)"
rc=0
top_config "$COMMON" || rc=$?
if [ "$rc" = 2 ] && [ "$MODE" = compare ]; then
  # Fail closed: the config (or a file it includes) can no longer be listed.
  meta_changed_parts
  finish
fi
[ "$rc" = 0 ] || die "$META_ERR"
REST_H="$(gitmeta_manifest "$COMMON" "$GITDIR" | sha_stdin)" || die "$META_ERR"
STRICT_NOW="$(strict_half 0)" || die "$META_ERR"
FULL_NOW="$(full_half)" || die "$META_ERR"
[ "${#STRICT_NOW}" = 32 ] && [ "${#FULL_NOW}" = 32 ] || die "$META_ERR"
META_NOW="$STRICT_NOW$FULL_NOW"
capture_refs

# files_state: sets FILES_NOW and DIRTY_NOW from the settings and the tree, or exits 2.
files_state() {
  local manifest
  load_settings "$TOP" "$GITDIR" "$COMMON"
  manifest="$(files_manifest)" || die "could not read the worktree state (git status or a file could not be read)"
  FILES_NOW="$(printf '%s\n' "$manifest" | sha_stdin)" || die "could not hash the worktree state"
  DIRTY_NOW="$(printf '%s\n' "$manifest" | grep -c '^S ')" || true
  case "$DIRTY_NOW" in '' | *[!0-9]*) die "could not count the changed files" ;; esac
}

if [ "$MODE" = snapshot ]; then
  files_state
  printf 'msnap1 %s %s %s %s %s %s %s\n' "$FILES_NOW" "$META_NOW" "$HEAD_NOW" "$BRANCH_NOW" "$STASH_NOW" "$DIRTY_NOW" "$EPOCH"
  exit 0
fi

# meta_verdict: sets meta_changed or meta_benign from the two halves of the line's field. Only
# a first half that matches clears the git metadata: as it is, or with some of the current
# remote.<name>.fetch values left out (they were added since the line was taken).
meta_verdict() {
  local l_strict="${L_META:0:32}" mask=1 h
  if [ "$META_NOW" = "$L_META" ]; then return 0; fi
  if [ "$STRICT_NOW" = "$l_strict" ]; then meta_benign=true; return 0; fi
  if [ "$CFG_NFETCH" -ge 1 ] && [ "$CFG_NFETCH" -le "$MAX_FETCH" ]; then
    while [ "$mask" -lt $((2 ** CFG_NFETCH)) ]; do
      h="$(strict_half "$mask")" || die "$META_ERR"
      if [ "$h" = "$l_strict" ]; then meta_benign=true; return 0; fi
      mask=$((mask + 1))
    done
  fi
  meta_changed=true
}

if [ "$HEAD_NOW" != "$L_HEAD" ]; then head_moved=true; add_part "HEAD moved"; fi
if [ "$BRANCH_NOW" != "$L_BRANCH" ]; then branch_changed=true; add_part "branch changed"; fi
if [ "$STASH_NOW" != "$L_STASH" ]; then stash_changed=true; add_part "stash changed"; fi
meta_verdict
if [ "$meta_changed" = true ]; then
  meta_changed=false
  meta_changed_parts
else
  files_state
  if [ "$FILES_NOW" != "$L_FILES" ]; then
    files_changed=true
    changed_names
    n="$NAMES_TOTAL"
    if [ "$n" = 0 ]; then
      if [ "$DIRTY_NOW" -ge "$L_DIRTY" ]; then n=$((DIRTY_NOW - L_DIRTY)); else n=$((L_DIRTY - DIRTY_NOW)); fi
    fi
    if [ "$n" = 0 ]; then add_part "files changed"
    elif [ "$n" = 1 ]; then add_part "1 file changed"
    else add_part "$n files changed"; fi
  fi
fi

finish
