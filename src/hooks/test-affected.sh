#!/usr/bin/env bash
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
# ---------------------------------------------------------------------------
# test-affected.sh — run only the tests the current change can break.
#
#   test-affected.sh [--dir <path>] [--workspaces] [--runner <name>] [-- <runner command>]
#
# What guard-full-suite.sh puts in place of a whole-suite command. The choice of
# tests is made here, never by a model, from the most to the least specific:
#
#   1. the project's own answer: a `test:changed` package script, or
#      `- Test Changed: <command>` in ship/config.md for any other stack;
#   2. the runner's own import graph (jest --changedSince, vitest --changed);
#   3. for a runner that takes paths: the changed test files, plus every test
#      that names a changed source file (go: the packages of both).
#
# The change is everything since the merge base, committed or not. The base
# commit is exported as SHIP_BASE_REF.
#
# SHIP_SCRIPT_RUN (set by the guard around a project script) names one execution
# of that script: the project's own answer runs once in it, and a repeat gets the
# result of the first.
#
# Exit: the runner's own code · 0 nothing to test · 5 no way to narrow this runner
# ---------------------------------------------------------------------------

TEST_FILE_RE='([._-](test|spec|e2e-spec|e2e|cy)\.[A-Za-z]+$|(^|/)test_[^/]+\.py$|(Test|Tests|Spec)\.(php|java|kt|scala|cs|swift|groovy)$|(^|/)__tests__/.*\.[cm]?[jt]sx?$|\.bats$)'

SELF="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/test-affected.sh"
dir="." workspaces=0 runner=""
while [ $# -gt 0 ]; do
  case "$1" in
    --dir) dir="$2"; shift 2 ;;
    --workspaces) workspaces=1; shift ;;
    --runner) runner="$2"; shift 2 ;;
    --) shift; break ;;
    *) echo "usage: test-affected.sh [--dir <path>] [--workspaces] [--runner <name>] [-- <runner command>]" >&2; exit 1 ;;
  esac
done

cd "$dir"
root="$(git rev-parse --show-toplevel 2>/dev/null || true)"
[ -n "$root" ] || { echo "test-affected.sh: not a git repository — nothing to measure the change against" >&2; exit 5; }
here="$(pwd -P)"

config_field() {
  [ -f "$root/ship/config.md" ] || return 0
  local v
  v="$(sed -n "s/^- $1:[[:space:]]*//p" "$root/ship/config.md" | sed -n 1p)"
  case "$v" in none|unknown|"") ;; *) printf '%s' "$v" ;; esac
}

base_commit() {
  local remote base ref
  remote="$(git remote | sed -n 1p)"
  if [ -n "$remote" ]; then
    base="$(cat "$root"/.context/ship-run/*/pr-mode.txt 2>/dev/null | sed -n 's/^base=//p' | sed -n 1p || true)"
    [ -n "$base" ] || base="$(git symbolic-ref --quiet --short "refs/remotes/$remote/HEAD" 2>/dev/null | sed "s|^$remote/||" || true)"
    for ref in ${base:+"$remote/$base"} "$remote/main" "$remote/master"; do
      git merge-base HEAD "$ref" 2>/dev/null && return 0
    done
  fi
  git rev-parse HEAD 2>/dev/null || true
}

package_manager() {
  local d="$here" v
  while :; do
    if [ -f "$d/pnpm-lock.yaml" ]; then printf 'pnpm'; return 0
    elif [ -f "$d/yarn.lock" ]; then printf 'yarn'; return 0
    elif [ -f "$d/bun.lockb" ] || [ -f "$d/bun.lock" ]; then printf 'bun'; return 0
    elif [ -f "$d/package-lock.json" ]; then printf 'npm'; return 0
    fi
    { [ "$d" = "$root" ] || [ "$d" = "/" ]; } && break
    d="$(dirname "$d")"
  done
  v="$(config_field 'Package Manager')"
  case "$v" in pnpm*|yarn*|bun*) printf '%s' "$v" | sed 's/[^a-z].*//' ;; *) printf 'npm' ;; esac
}

changed_files() {
  { git diff --name-only --diff-filter=d --relative "$SHIP_BASE_REF" -- . 2>/dev/null || true
    git ls-files --others --exclude-standard 2>/dev/null || true
  } | { grep -vE '^(\.context|ship)/' || true; } | LC_ALL=C sort -u
}

SHIP_BASE_REF="$(base_commit)"
export SHIP_BASE_REF
[ -n "$SHIP_BASE_REF" ] || { echo "test-affected.sh: the repository has no commit to measure the change against" >&2; exit 5; }

d="$here"
while :; do
  [ -d "$d/node_modules/.bin" ] && PATH="$PATH:$d/node_modules/.bin"
  { [ "$d" = "$root" ] || [ "$d" = "/" ]; } && break
  d="$(dirname "$d")"
done
export PATH

# answer <command...> — the project's own answer, once per script execution.
answer() {
  local seen rc=0
  [ -n "${SHIP_SCRIPT_RUN:-}" ] || exec "$@"
  seen="${TMPDIR:-/tmp}/ship-answer-$SHIP_SCRIPT_RUN-$(cksum <<< "$here" | sed 's/ .*//')"
  if [ -s "$seen" ]; then
    rc="$(cat "$seen")"
    say "not run again — this script already ran the tests of the change in $here (exit $rc)."
    exit "$rc"
  fi
  "$@" || rc=$?
  printf '%s\n' "$rc" > "$seen"
  exit "$rc"
}

say() { printf 'Ship: %s\n' "$1"; }

if [ -f package.json ] && [ -n "$(json_get '.scripts.test:changed' package.json)" ]; then
  say "whole-suite command replaced — running this project's test:changed (base ${SHIP_BASE_REF:0:10}). The full suite is the user's own run."
  answer "$(package_manager)" run test:changed
fi
declared="$(config_field 'Test Changed')"
if [ -n "$declared" ] && { [ "$here" = "$(cd "$root" && pwd -P)" ] || [ "$workspaces" -eq 1 ]; }; then
  say "whole-suite command replaced — running the configured Test Changed command (base ${SHIP_BASE_REF:0:10}). The full suite is the user's own run."
  answer bash -c "$declared"
fi

changed="$(changed_files)"
if [ -z "$changed" ]; then
  say "nothing changed since ${SHIP_BASE_REF:0:10} — no test to run."
  exit 0
fi

# Every package the change touches, each with its own answer. A package whose
# test script is not one this file can narrow is named, not silently skipped.
if [ "$workspaces" -eq 1 ]; then
  packages="$(while IFS= read -r f; do
      p="$(dirname "$f")"
      while [ "$p" != "." ] && [ ! -f "$p/package.json" ]; do p="$(dirname "$p")"; done
      [ "$p" = "." ] || printf '%s\n' "$p"
    done <<< "$changed" | LC_ALL=C sort -u)"
  [ -n "$packages" ] || { say "no workspace package was changed — no test to run."; exit 0; }
  rc=0
  while IFS= read -r p; do
    say "package $p"
    script="$(json_get '.scripts.test' "$p/package.json")"
    pr=""
    for known in jest vitest mocha ava; do
      case " $script " in *[\ /]"$known "*) pr="$known"; break ;; esac
    done
    if [ -n "$pr" ]; then
      bash "$SELF" --dir "$p" --runner "$pr" -- "$pr" < /dev/null || rc=$?
    else
      bash "$SELF" --dir "$p" < /dev/null || rc=$?
    fi
  done <<< "$packages"
  exit "$rc"
fi

cannot_narrow() {
  {
    printf 'Ship: the whole suite was not run, and this project gives no way to test only the change%s.\n' "${runner:+ with $runner}"
    printf 'Run the test files of what you changed by name. To make this automatic, the project declares a test:changed script in package.json, or "- Test Changed: <command>" in ship/config.md (SHIP_BASE_REF holds the base commit).\n'
  } >&2
  exit 5
}
[ $# -gt 0 ] || cannot_narrow

# Test files changed, plus the ones that name a changed source file. A file
# whose own name says nothing (index, main, __init__) goes by its folder's.
affected_tests() {
  local tests stems re
  tests="$(git ls-files --cached --others --exclude-standard | { grep -E "$TEST_FILE_RE" || true; } | LC_ALL=C sort -u)"
  [ -n "$tests" ] || return 0
  stems="$(while IFS= read -r f; do
      grep -qE "$TEST_FILE_RE" <<< "$f" && continue
      case "$f" in (*.md|*.txt|*.lock|*lock.json|*lock.yaml|*.png|*.jpg|*.svg) continue ;; esac
      b="${f##*/}"; s="${b%%.*}"
      case "$s" in (index|main|mod|lib|__init__|"") s="$(basename "$(dirname "$f")")" ;; esac
      [ "${#s}" -ge 3 ] || continue
      printf '%s\n' "$s"
      awk -v s="$s" 'BEGIN { n = split(s, w, /[_-]/); if (n > 1 || s ~ /^[a-z]/) { for (i = 1; i <= n; i++) o = o toupper(substr(w[i], 1, 1)) substr(w[i], 2); print o } }'
    done <<< "$changed" | LC_ALL=C sort -u | sed 's/[^A-Za-z0-9_-]/./g')"
  {
    LC_ALL=C comm -12 <(printf '%s\n' "$tests") <(printf '%s\n' "$changed")
    if [ -n "$stems" ]; then
      re="(^|[^A-Za-z0-9_])($(paste -sd'|' - <<< "$stems"))([^A-Za-z0-9_]|\$)"
      printf '%s\n' "$tests" | tr '\n' '\0' | xargs -0 grep -lE -- "$re" 2>/dev/null || true
      printf '%s\n' "$tests" | { grep -E "(^|/)(test_)?($(paste -sd'|' - <<< "$stems"))[._-]?([Tt]ests?|[Ss]pec|e2e|cy)?\." || true; }
    fi
  } | while IFS= read -r t; do [ -f "$t" ] && printf '%s\n' "$t"; done | LC_ALL=C sort -u
}

announce() { say "whole-suite command replaced — $1 (base ${SHIP_BASE_REF:0:10}). The full suite is the user's own run."; }

case "$runner" in
  jest)
    announce "jest runs what the change reaches"
    exec "$@" "--changedSince=$SHIP_BASE_REF" --passWithNoTests ;;
  vitest)
    announce "vitest runs what the change reaches"
    exec "$@" --changed "$SHIP_BASE_REF" --passWithNoTests ;;
esac

case "$runner" in
  go|pytest|mocha|ava|node|rspec|bats|playwright|cypress|deno|bun|mix|flutter|dart|phpunit|pest|rails) ;;
  *) cannot_narrow ;;
esac

selected="$(affected_tests)"
if [ "$runner" = go ]; then
  selected="$({ printf '%s\n' "$selected"; { grep -E '\.go$' <<< "$changed" || true; }; } | sed '/^$/d' \
    | while IFS= read -r f; do printf './%s\n' "$(dirname "$f")"; done | LC_ALL=C sort -u)"
fi
if [ -z "$selected" ]; then
  say "no test covers what changed since ${SHIP_BASE_REF:0:10} — nothing to run."
  exit 0
fi

files=()
while IFS= read -r f; do files+=("$f"); done <<< "$selected"
announce "$runner runs ${#files[@]} affected target(s): $(printf '%s\n' "$selected" | sed -n 1,20p | tr '\n' ' ')"
case "$runner" in
  cypress) exec "$@" --spec "$(paste -sd, - <<< "$selected")" ;;
  phpunit)
    rc=0
    for f in "${files[@]}"; do "$@" "$f" < /dev/null || rc=$?; done
    exit "$rc" ;;
  *) exec "$@" "${files[@]}" ;;
esac
