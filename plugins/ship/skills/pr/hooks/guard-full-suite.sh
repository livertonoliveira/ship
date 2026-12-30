#!/usr/bin/env bash
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
# ---------------------------------------------------------------------------
# guard-full-suite.sh — PreToolUse (Bash): while a Ship run is in progress, a
# command that would run the project's whole suite, or a whole folder of it,
# runs the tests of the change instead (test-affected.sh).
#
# Measured 2026-12-30: an agent told in its prompt to test only what changed ran
# 4,169 tests anyway, and the task took 45 minutes. A phase does not choose how
# much to test and neither does the model driving it: the command is rewritten
# before it starts, in every phase, for whatever stack the project has.
#
# Only the test part of a command is replaced; what surrounds it (cd, typecheck,
# redirections, a pipe into tail) stays. A package script is read through, so
# `validate` = lint + test keeps its lint, and so is a shell script of the
# repository, whose other steps run as written. What names files, a pattern or a
# "changed" flag is left alone, unless the words given as a pattern reach more
# than WORD_LIMIT test files together. A loop whose list is written in the command
# is read with each item in place of the variable, and refused when one of them is
# the suite: run apart, the same commands are narrowed. No permission decision is made here: the
# rewritten command goes through the same approval the original would.
#
# A session with no run in progress is never touched, and neither is what the
# user types in the terminal. Unexpected input exits 0: a guard never breaks a run.
# ---------------------------------------------------------------------------

HOOK_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ACTIVE_MINUTES=180
WORD_LIMIT=20
NL=$'\036'
TAB=$'\037'

input="$(cat)"
command="$(json_get .tool_input.command <<< "$input")"
[ -n "$command" ] || exit 0
cwd="$(json_get .cwd <<< "$input")"
[ -n "$cwd" ] && [ -d "$cwd" ] || cwd="${CLAUDE_PROJECT_DIR:-$PWD}"

# A run directory with no PR yet and a file written in the last hours.
run_in_progress() {
  local top="$1" d
  [ -n "$top" ] || return 1
  for d in "$top"/.context/ship-run/*/; do
    [ -d "$d" ] || continue
    [ -f "$d/pr-created.txt" ] && continue
    grep -qs '^result=landed' "$d/pr-land.txt" && continue
    [ -n "$(find "$d" -maxdepth 1 -type f -mmin "-$ACTIVE_MINUTES" 2>/dev/null | sed -n 1p)" ] && return 0
  done
  return 1
}
in_active_run() { [ "$ACTIVE" -eq 1 ] || run_in_progress "$(toplevel "$1")"; }
toplevel() { git -C "$1" rev-parse --show-toplevel 2>/dev/null || true; }

ACTIVE=0
if run_in_progress "$(toplevel "$cwd")" || run_in_progress "${CLAUDE_PROJECT_DIR:-}"; then ACTIVE=1; fi
if [ "$ACTIVE" -eq 0 ]; then
  case "$command" in *"cd "*|*" -C "*|*--prefix*|*--dir*|*--cwd*) ;; *) exit 0 ;; esac
fi

# Cuts a command line into pieces: X (separators, heredoc bodies, comments —
# copied through) and S (one simple command), each S followed by its words as
# T <start> <end> <text without quotes>. The S flag says a $(...) follows it.
# shellcheck disable=SC2016
LEX='
function enc(s) { gsub(/\n/, "\036", s); gsub(/\t/, "\037", s); return s }
function flush_x() { if (x != "") { print "X\t0\t" enc(x); x = "" } }
function flush_s(dyn,   i) {
  if (s == "") return
  endword()
  if (s ~ /^[ \t]*$/) { x = x s; s = ""; nt = 0; return }
  flush_x()
  print "S\t" dyn "\t" enc(s)
  for (i = 1; i <= nt; i++) print "T\t" ts[i] "\t" te[i] "\t" enc(tw[i])
  s = ""; nt = 0
}
function endword() { if (inw) { nt++; ts[nt] = wstart; te[nt] = length(s); tw[nt] = w; inw = 0; w = "" } }
function add(raw, val) { if (!inw) { inw = 1; wstart = length(s); w = "" } s = s raw; w = w val }
function sep(str) { flush_s(0); x = x str }
{ line = line (NR > 1 ? "\n" : "") $0 }
END {
  n = length(line); i = 1; s = x = w = ""; nt = 0; inw = 0; hd = 0
  while (i <= n) {
    c = substr(line, i, 1); c2 = substr(line, i, 2)
    if (c == "\\") {
      if (substr(line, i + 1, 1) == "\n") { endword(); s = s c2 } else add(c2, substr(line, i + 1, 1))
      i += 2; continue
    }
    if (c == "\047") {
      j = index(substr(line, i + 1), "\047"); if (j == 0) j = n - i
      add(substr(line, i, j + 1), substr(line, i + 1, j - 1)); i += j + 1; continue
    }
    if (c == "\"") {
      j = i + 1; v = ""
      while (j <= n && substr(line, j, 1) != "\"") {
        if (substr(line, j, 1) == "\\") { v = v substr(line, j + 1, 1); j += 2 } else { v = v substr(line, j, 1); j++ }
      }
      add(substr(line, i, j - i + 1), v); i = j + 1; continue
    }
    if (c2 == "<<" && substr(line, i, 3) != "<<<") {
      rest = substr(line, i + 2); strip = 0
      if (substr(rest, 1, 1) == "-") strip = 1
      if (match(rest, /^-?[ \t]*[\047"\\]?[A-Za-z_][A-Za-z0-9_]*[\047"]?/)) {
        d = substr(rest, 1, RLENGTH); raw = "<<" d; gsub(/[^A-Za-z0-9_]/, "", d)
        hdoc[++hd] = d; hstrip[hd] = strip
        endword(); add(raw, raw); endword(); i += length(raw); continue
      }
    }
    if (c == "\n") {
      sep("\n"); i++
      for (h = 1; h <= hd; h++) {
        while (i <= n) {
          j = index(substr(line, i), "\n"); l = j ? substr(line, i, j - 1) : substr(line, i)
          x = x l (j ? "\n" : ""); i = j ? i + j : n + 1
          if (hstrip[h]) sub(/^\t+/, "", l)
          if (l == hdoc[h]) break
        }
      }
      hd = 0; continue
    }
    if (c == "#" && !inw) {
      j = index(substr(line, i), "\n"); l = j ? substr(line, i, j - 1) : substr(line, i)
      flush_s(0); x = x l; i += length(l); continue
    }
    if (c2 == "$(" || c == "`") { l = (c == "`") ? c : c2; endword(); flush_s(1); x = x l; i += length(l); continue }
    if (c2 == "&&" || c2 == "||" || c2 == ";;" || c2 == "|&") { sep(c2); i += 2; continue }
    if (c == "&" && (substr(s, length(s), 1) == ">" || substr(line, i + 1, 1) == ">")) { add(c, c); i++; continue }
    if (c == ";" || c == "|" || c == "&" || c == "(" || c == ")") { sep(c); i++; continue }
    if (c == " " || c == "\t") { endword(); s = s c; i++; continue }
    add(c, c); i++
  }
  flush_s(0); flush_x()
}'

# The replacement sits in a variable: bash 3.2 keeps its backslashes otherwise.
quote() { local q="'\\''"; printf "'%s'" "${1//\'/$q}"; }

abs_dir() {
  case "$2" in
    /*) printf '%s' "$2" ;;
    "~"*) printf '%s' "$HOME${2#\~}" ;;
    *) printf '%s/%s' "$1" "$2" ;;
  esac
}

package_script() {
  [ -f "$1/package.json" ] || return 0
  json_get ".scripts.$2" "$1/package.json"
}

# The folder of the workspace package a --filter/-w/workspace flag names.
workspace_dir() {
  local top name="$2" f
  top="$(toplevel "$1")"
  [ -n "$top" ] || return 0
  name="${name%...}"
  if [ -f "$1/$name/package.json" ]; then printf '%s/%s' "$1" "$name"; return 0; fi
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    if [ "$(json_get .name "$top/$f")" = "$name" ]; then dirname "$top/$f"; return 0; fi
  done <<< "$(git -C "$top" ls-files 'package.json' '*/package.json')"
}

# The folders playwright takes its tests from, one per line: every testDir of its
# config, or the config's own folder. Nothing when a testDir is not a literal.
playwright_dirs() {
  local dir="$1" config="" prev="" a base dirs
  shift
  for a in "$@"; do
    case "$prev" in -c|--config) config="$a" ;; esac
    case "$a" in --config=*) config="${a#*=}" ;; esac
    prev="$a"
  done
  config="$(abs_dir "$dir" "${config:-.}")"
  if [ -d "$config" ]; then
    for a in ts js mts mjs cts cjs; do
      if [ -f "$config/playwright.config.$a" ]; then config="$config/playwright.config.$a"; break; fi
    done
  fi
  [ -f "$config" ] || return 0
  base="$(cd "$(dirname "$config")" && pwd -P)"
  dirs="$(sed -nE "s/.*testDir[[:space:]]*:[[:space:]]*['\"]([^'\"]+)['\"].*/\1/p" "$config")"
  if [ -z "$dirs" ]; then
    grep -q testDir "$config" || printf '%s\n' "$base"
    return 0
  fi
  [ "$(grep -c testDir "$config")" -eq "$(grep -c . <<< "$dirs")" ] || return 0
  while IFS= read -r a; do abs_dir "$base" "${a#./}"; printf '\n'; done <<< "$dirs"
}

# How many test files the given words reach, for a runner that takes a word as a
# piece of the path. jest and playwright match it, as a regex, against the
# absolute path. PW_DIRS holds the folders of playwright.
PW_DIRS=""
word_reach() {
  local dir="$1" runner="$2" prefix="" mode=-F files words d
  local -a only=()
  shift 2
  if [ "$runner" = playwright ]; then
    while IFS= read -r d; do only+=("$d"); done <<< "$PW_DIRS"
  fi
  case "$runner" in jest|playwright) prefix="$(cd "$dir" && pwd -P)/"; mode=-E ;; esac
  files="$(git -C "$dir" ls-files --cached --others --exclude-standard -- ${only[@]+"${only[@]}"} 2>/dev/null | { grep -E "$TEST_FILE_RE" || true; } | LC_ALL=C sort -u)"
  [ -n "$files" ] || { printf 0; return 0; }
  words="$(printf '%s\n' "$@")"
  [ -z "$prefix" ] || files="$(P="$prefix" awk '{ print ENVIRON["P"] $0 }' <<< "$files")"
  grep -ci "$mode" -e "$words" <<< "$files" 2>/dev/null || true
}

# names_its_tests <dir> <runner> <args...>
# Does this argument list name what to run? Files, a pattern, a "changed" flag,
# or a request that runs no test. A folder and a glob do not: they are the suite,
# and so are words that reach too many files: NAMED_AT then holds the positions
# of what was named, for the caller to drop.
NAMED_AT=" "
names_its_tests() {
  local dir="$1" runner="$2" a prev="" v at=-1 named=" "
  local -a pats=()
  shift 2
  NAMED_AT=" "
  for a in "$@"; do
    at=$((at + 1))
    case "$a" in
      --changedSince*|--changed|--changed=*|--onlyChanged|-o|--findRelatedTests|--onlyFailures|--lf|--last-failed|--only-failures|--next-failure|--only-changed*|--affected|related|\
      --tests|--tests=*|-Dtest=*|-Dit.test=*|--filter|--filter=*|-only-testing*|--spec=*|--package|-p=*|\
      --help|-h|--version|--listTests|--list|--list-tests|--collect-only|--co|--showConfig|--show-config|--clearCache|--init|list) return 0 ;;
      --testPathPattern=*|--testPathPatterns=*)
        v="${a#*=}"
        if [ -n "$v" ] && [ ! -d "$dir/$v" ]; then pats+=("$v"); named="$named$at "; fi ;;
      --|-*) prev="$a"; continue ;;
      '$@'|'$*') [ "$SCRIPT_BARE" -eq 1 ] && continue; return 0 ;;
      *'*'*|*...) ;;
      *)
        v="${a%%::*}"; v="$(sed -E 's/(:[0-9]+)+$//' <<< "$v")"
        if [ -d "$dir/$v" ]; then prev="$a"; continue
        elif [ -f "$dir/$v" ] || [ -f "$v" ]; then
          case "$prev" in -c|--config|--rootDir|-r|--require|--import|--setupFiles*|--env|--project|--outputFile*|--output|--reporter*|-R|--tsconfig|--loader|-C) ;; *) named="$named$at " ;; esac
        else
          case "$prev" in
            ""|--|-i|--runInBand|--ci|--coverage|--no-coverage|--verbose|--silent|--bail|-b|--run|--no-cache|--passWithNoTests|-u|-q|-v|-vv|-x|-s|--forceExit|--detectOpenHandles|--testPathPattern|--testPathPatterns|--spec|-race|--release|--*=*) pats+=("$v"); named="$named$at " ;;
          esac
        fi
        # A value ends here: the next word stands on its own.
        prev=""; continue ;;
    esac
    prev="$a"
  done
  [ "$named" != " " ] || return 1
  case "$runner" in
    jest|vitest|bun|playwright)
      if [ "${#pats[@]}" -gt 0 ] && [ "$(word_reach "$dir" "$runner" "${pats[@]}")" -gt "$WORD_LIMIT" ]; then
        NAMED_AT="$named"
        return 1
      fi ;;
  esac
  return 0
}

REPLACED_DIRS=""
IN_SCRIPT=0
SCRIPT_BARE=0
SCRIPT_FUNCS=" "
RESULT=""
REASON=""

# script_file <dir> <file> <argument count> <depth> → RESULT, the text to run in
# place of the file; same codes as rewrite. Only a script of the repository is
# read: Ship's own scripts and what lives outside it are not the project's suite.
script_file() {
  local dir="$1" file="$2" nargs="$3" depth="$4" top path body rc=0
  path="$(abs_dir "$dir" "$file")"
  [ "$depth" -lt 6 ] && [ -f "$path" ] || return 0
  path="$(cd "$(dirname "$path")" && pwd -P)/${path##*/}"
  top="$(toplevel "$dir")"
  [ -n "$top" ] || return 0
  case "$path" in "$HOOK_DIR"/*) return 0 ;; "$(cd "$top" && pwd -P)"/*) ;; *) return 0 ;; esac
  [ "$(wc -c < "$path")" -le 60000 ] || return 0
  grep -qiE 'test|spec|jest|mocha|ava|tox|nox|bats|pest|cypress|check|verify' "$path" || return 0
  bash -n "$path" 2>/dev/null || return 0
  body="$(cat "$path")"

  local IN_SCRIPT=1 SCRIPT_BARE=0 SCRIPT_FUNCS
  SCRIPT_FUNCS=" $(sed -nE 's/^[[:space:]]*(function[[:space:]]+)?([A-Za-z_][A-Za-z0-9_-]*)[[:space:]]*\(\).*/\2/p; s/^[[:space:]]*function[[:space:]]+([A-Za-z_][A-Za-z0-9_-]*)[[:space:]]*\{.*/\1/p' <<< "$body" | tr '\n' ' ')"
  [ "$nargs" -eq 0 ] && [ "$SCRIPT_FUNCS" = " " ] && SCRIPT_BARE=1
  rewrite "$dir" "$body" $((depth + 1)) || rc=$?
  [ "$rc" -eq 1 ] || return "$rc"
  body="${RESULT//$NL/$'\n'}"; body="${body//$TAB/$'\t'}"
  # Under -c the script's own path is $0 and BASH_SOURCE is empty.
  body="$(sed -E 's/\$\{BASH_SOURCE(\[0\])?([^A-Za-z0-9_[])/${0\2/g; s/\$BASH_SOURCE/$0/g' <<< "$body")"
  body=": \"\${SHIP_SCRIPT_RUN:=\$\$-\$(date +%s)}\"; export SHIP_SCRIPT_RUN; $body"
  bash -n <<< "$body" 2>/dev/null || return 0
  RESULT="$body"
  return 1
}

# loop_list <words...> → "<variable> TAB <item>" lines for a "for x in a b c".
# An item the shell still has to expand is left out: its value is not known here.
loop_list() {
  local v
  while [ $# -gt 0 ]; do
    case "$1" in do|then|else|'{'|time) shift ;; *) break ;; esac
  done
  [ "${1:-}" = for ] && [ "${3:-}" = in ] || return 0
  v="$2"; shift 3
  printf '%s\t\n' "$v"
  while [ $# -gt 0 ]; do
    case "$1" in *[\*\?\[\$\`]*) ;; *) printf '%s\t%s\n' "$v" "$1" ;; esac
    shift
  done
}

# unrolled <text> <loops> → the text once per item of the loop variables it uses,
# one per line; nothing when it uses none.
unrolled() {
  T="$1" L="$2" LC_ALL=C awk '
    function put(t, v, item,   out, p) {
      out = ""
      while ((p = index(t, "$")) > 0) {
        out = out substr(t, 1, p - 1); t = substr(t, p)
        if (index(t, "${" v "}") == 1) { out = out item; t = substr(t, length(v) + 4) }
        else if (index(t, "$" v) == 1 && substr(t, length(v) + 2, 1) !~ /[A-Za-z0-9_]/) { out = out item; t = substr(t, length(v) + 2) }
        else { out = out "$"; t = substr(t, 2) }
      }
      return out t
    }
    BEGIN {
      n = split(ENVIRON["L"], line, "\n"); have = 1; text[1] = ENVIRON["T"]
      for (i = 1; i <= n; i++) {
        p = index(line[i], "\t"); if (p == 0) continue
        v = substr(line[i], 1, p - 1); item = substr(line[i], p + 1)
        if (!(v in count)) { order[++vars] = v; count[v] = 0 }
        if (item != "") items[v, ++count[v]] = item
      }
      for (k = 1; k <= vars; k++) {
        v = order[k]
        if (count[v] == 0 || put(text[1], v, "") == text[1]) continue
        used = 1; made = 0
        for (i = 1; i <= have; i++) {
          t = text[i]; p = index(t, "eval \"$" v "\"")
          if (p > 0) t = substr(t, 1, p - 1) substr(t, p + 6, length(v) + 1) substr(t, p + length(v) + 8)
          for (j = 1; j <= count[v] && made < 200; j++) next_text[++made] = put(t, v, items[v, j])
        }
        have = made
        for (i = 1; i <= have; i++) text[i] = next_text[i]
      }
      if (used) for (i = 1; i <= have; i++) print text[i]
    }'
}

# rewrite <dir> <command> <depth> → RESULT; 0 unchanged · 1 rewritten · 2 cannot be rewritten
rewrite() {
  local dir="$1" cmd="$2" depth="$3" out="" changed=0 line kind a b c
  local -a kinds=() flags=() texts=() first=() count=() words=() starts=() ends=()
  local n=0 t=0 k rc loops="" found
  while IFS= read -r line; do
    kind="${line%%$'\t'*}"; line="${line#*$'\t'}"
    a="${line%%$'\t'*}"; line="${line#*$'\t'}"
    if [ "$kind" = T ]; then
      b="${line%%$'\t'*}"; c="${line#*$'\t'}"
      starts[t]="$a"; ends[t]="$b"; words[t]="$c"; t=$((t + 1)); count[n-1]=$((count[n-1] + 1))
    else
      kinds[n]="$kind"; flags[n]="$a"; texts[n]="$line"; first[n]="$t"; count[n]=0; n=$((n + 1))
    fi
  done <<< "$(LC_ALL=C awk "$LEX" <<< "$cmd")"

  for ((k = 0; k < n; k++)); do
    if [ "${kinds[k]}" = S ] && [ "${count[k]}" -gt 0 ]; then
      SEG_TEXT="${texts[k]}"; SEG_DYN="${flags[k]}"; SEG_DIR="$dir"
      SEG_W=("${words[@]:first[k]:count[k]}")
      SEG_S=("${starts[@]:first[k]:count[k]}")
      SEG_E=("${ends[@]:first[k]:count[k]}")
      rc=0
      segment "$depth" || rc=$?
      dir="$SEG_DIR"
      case "$rc" in
        1) out="$out$RESULT"; changed=1; continue ;;
        2) return 2 ;;
      esac
      found="$(loop_list "${SEG_W[@]}")"
      if [ -n "$found" ]; then
        loops="$(V="${found%%$'\t'*}" awk -F'\t' '$1 != ENVIRON["V"]' <<< "$loops")"$'\n'"$found"
      elif [ -n "$loops" ] && [ "$IN_SCRIPT" -eq 0 ] && [ "$depth" -lt 6 ] && [[ "${texts[k]}" == *'$'* ]]; then
        # In a script only the run knows whether the loop is reached.
        found="$(unrolled "${texts[k]}" "$loops")"
        found="${found//$NL/$'\n'}"
        if [ -n "$found" ] && ! (rewrite "$dir" "${found//$TAB/$'\t'}" $((depth + 1))); then
          REASON="a loop runs it through a variable; run each command of the loop by itself, without the loop"
          return 2
        fi
      fi
    fi
    out="$out${texts[k]}"
  done
  RESULT="$out"
  return "$changed"
}

# One simple command: SEG_* in, RESULT out, same codes as rewrite.
segment() {
  local depth="$1" i=0 n="${#SEG_W[@]}" w h dir="$SEG_DIR" from runner="" pm="" script="" wsdir="" all=0 j
  local text="$SEG_TEXT" dyn="$SEG_DYN"
  local -a W=("${SEG_W[@]}") S=("${SEG_S[@]}") E=("${SEG_E[@]}")

  while [ "$i" -lt "$n" ]; do
    w="${W[i]}"
    case "$w" in
      if|then|else|elif|do|while|until|'!'|'{'|time|nohup|exec|command|env|caffeinate|xvfb-run|sudo) i=$((i + 1)) ;;
      timeout|gtimeout|nice)
        i=$((i + 1))
        while [ "$i" -lt "$n" ]; do
          case "${W[i]}" in -k|-s|-n) i=$((i + 2)) ;; -*|[0-9]*) i=$((i + 1)) ;; *) break ;; esac
        done ;;
      [A-Za-z_]*=*) case "${w%%=*}" in *[!A-Za-z0-9_]*) break ;; *) i=$((i + 1)) ;; esac ;;
      *) break ;;
    esac
  done
  [ "$i" -lt "$n" ] || return 0
  from="$i"

  case "${W[i]}" in
    cd|pushd)
      if [ $((i + 1)) -lt "$n" ]; then
        w="$(abs_dir "$dir" "${W[i+1]}")"
        if [ -d "$w" ]; then SEG_DIR="$w"; fi
      fi
      return 0 ;;
    bash|sh|zsh)
      for ((j = i + 1; j < n; j++)); do
        case "${W[j]}" in
          -*c)
            [ $((j + 1)) -lt "$n" ] || return 0
            w="${W[j+1]//$NL/$'\n'}"
            local rc=0
            [ "$depth" -lt 6 ] || return 0
            rewrite "$dir" "$w" $((depth + 1)) || rc=$?
            [ "$rc" -eq 1 ] || return "$rc"
            RESULT="${text:0:S[j+1]}$(quote "${RESULT//$NL/$'\n'}")${text:E[j+1]}"
            return 1 ;;
          -*) ;;
          *)
            local rc=0
            script_file "$dir" "${W[j]}" $((n - j - 1 + dyn)) "$depth" || rc=$?
            [ "$rc" -eq 1 ] || return "$rc"
            RESULT="${text:0:S[j]}-c $(quote "$RESULT") ${text:S[j]}"
            in_active_run "$dir" || return 0
            return 1 ;;
        esac
      done ;;
    */*)
      w="$(abs_dir "$dir" "${W[i]}")"
      if [ -f "$w" ]; then
        h="$(LC_ALL=C sed -nE '1s/^#![^ ]*[\/ ](bash|sh|zsh)( .*)?$/\1/p' "$w" 2>/dev/null || true)"
        if [ -n "$h" ]; then
          local rc=0
          script_file "$dir" "${W[i]}" $((n - i - 1 + dyn)) "$depth" || rc=$?
          [ "$rc" -ne 2 ] || return 2
          if [ "$rc" -eq 1 ]; then
            RESULT="${text:0:S[i]}$h -c $(quote "$RESULT") ${text:S[i]}"
            in_active_run "$dir" || return 0
            return 1
          fi
        fi
      fi ;;
  esac

  # A function of the script that is handed a command: step "unit" pnpm test.
  if [ "$IN_SCRIPT" -eq 1 ] && [[ "$SCRIPT_FUNCS" == *" ${W[i]} "* ]]; then
    [ "$dyn" = 0 ] && [ "$depth" -lt 6 ] || return 0
    for ((j = i + 1; j < n; j++)); do
      [ "${text:S[j]:E[j]-S[j]}" = "${W[j]}" ] || continue
      local rc=0
      w="${text:S[j]}"; w="${w//$NL/$'\n'}"
      rewrite "$SEG_DIR" "${w//$TAB/$'\t'}" $((depth + 1)) || rc=$?
      SEG_DIR="$dir"
      [ "$rc" -eq 0 ] && continue
      [ "$rc" -eq 1 ] && RESULT="${text:0:S[j]}$RESULT"
      return "$rc"
    done
    return 0
  fi

  # Launchers and package managers, down to a runner or a package script.
  while [ "$i" -lt "$n" ]; do
    h="${W[i]##*/}"
    case "$h" in
      npx|bunx|pnpx)
        i=$((i + 1)); while [ "$i" -lt "$n" ]; do case "${W[i]}" in -*) i=$((i + 1)) ;; *) break ;; esac; done; continue ;;
      uv|poetry|pipenv|hatch|pdm|rye) [ "${W[i+1]:-}" = run ] || return 0; i=$((i + 2)); continue ;;
      bundle) [ "${W[i+1]:-}" = exec ] || return 0; i=$((i + 2)); continue ;;
      python|python3|python3.*|py)
        case "${W[i+1]:-}" in
          -m) i=$((i + 2)); continue ;;
          *manage.py) [ "${W[i+2]:-}" = test ] || return 0; runner=django; i=$((i + 3)); break ;;
          *) return 0 ;;
        esac ;;
      npm|pnpm|yarn|bun)
        pm="$h"; i=$((i + 1))
        [ "$pm" = bun ] && [ "${W[i]:-}" = test ] && { runner=bun; i=$((i + 1)); break; }
        while [ "$i" -lt "$n" ]; do
          case "${W[i]}" in
            -C|--dir|--prefix|--cwd) dir="$(abs_dir "$dir" "${W[i+1]:-.}")"; i=$((i + 2)) ;;
            --dir=*|--prefix=*|--cwd=*) dir="$(abs_dir "$dir" "${W[i]#*=}")"; i=$((i + 1)) ;;
            -F|--filter|-w|--workspace)
              if [ "$pm" = pnpm ] && [ "${W[i]}" = -w ]; then dir="$(toplevel "$dir")"; i=$((i + 1))
              else wsdir="${W[i+1]:-}"; i=$((i + 2)); fi ;;
            --filter=*|--workspace=*) wsdir="${W[i]#*=}"; i=$((i + 1)) ;;
            -r|--recursive|--workspaces|-ws) all=1; i=$((i + 1)) ;;
            workspace) wsdir="${W[i+1]:-}"; i=$((i + 2)) ;;
            workspaces) all=1; i=$((i + 1)); while [ "$i" -lt "$n" ] && [ "${W[i]}" != run ]; do i=$((i + 1)); done ;;
            -*) i=$((i + 1)) ;;
            *) break ;;
          esac
        done
        if [ -n "$wsdir" ]; then
          w="$(workspace_dir "$dir" "$wsdir")"
          if [ -n "$w" ]; then dir="$w"; else all=1; fi
        fi
        case "${W[i]:-}" in
          "") return 0 ;;
          exec|dlx|x) i=$((i + 1)); [ "${W[i]:-}" = -- ] && i=$((i + 1)); continue ;;
          run|run-script)
            i=$((i + 1)); while [ "$i" -lt "$n" ]; do case "${W[i]}" in -*) i=$((i + 1)) ;; *) break ;; esac; done
            script="${W[i]:-}" ;;
          t|tst) script="test" ;;
          *) script="${W[i]}" ;;
        esac
        [ -n "$script" ] || return 0
        if [ "$all" -eq 0 ] && [ -z "$(package_script "$dir" "$script")" ]; then
          [ "$script" = test ] && return 0
          script=""; continue
        fi
        i=$((i + 1)); break ;;
      node)
        for ((j = i + 1; j < n; j++)); do
          case "${W[j]}" in
            --test) runner=node; i=$((i + 1)); break ;;
            */jest/bin/jest.js|*/.bin/jest) runner=jest; i=$((j + 1)); break ;;
            */vitest/vitest.mjs|*/.bin/vitest) runner=vitest; i=$((j + 1)); break ;;
            -*) ;;
            *) return 0 ;;
          esac
        done
        [ -n "$runner" ] || return 0
        break ;;
      *) break ;;
    esac
  done

  if [ -z "$runner" ] && [ -z "$script" ]; then
    [ "$i" -lt "$n" ] || return 0
    h="${W[i]##*/}"; w="${W[i+1]:-}"
    case "$h" in
      jest|vitest|mocha|ava|rspec|bats|phpunit|pest|paratest|tox|nox|ctest) runner="$h"; i=$((i + 1)) ;;
      pytest|py.test) runner=pytest; i=$((i + 1)) ;;
      unittest) runner=unittest; i=$((i + 1)) ;;
      go|cargo|dotnet|mix|flutter|dart|swift|deno|playwright|detox|sbt|rails|composer|artisan)
        [ "$w" = test ] || return 0; runner="$h"; i=$((i + 2)) ;;
      php) [ "${w##*/}" = artisan ] && [ "${W[i+2]:-}" = test ] || return 0; runner=artisan; i=$((i + 3)) ;;
      cypress) [ "$w" = run ] || return 0; runner=cypress; i=$((i + 2)) ;;
      gradle|gradlew|mvn|mvnw|make|just|task|rake|xcodebuild|turbo|nx|lerna)
        for ((j = i + 1; j < n; j++)); do
          case "${W[j]}" in
            test|tests|check|spec|verify|*:test|connectedAndroidTest|test-all|test_all|--target=test|--targets=test) runner="$h" ;;
          esac
        done
        [ -n "$runner" ] || return 0
        i=$((i + 1)) ;;
      *)
        w="$(sed -n 's/^- Test Framework:[[:space:]]*//p' "$(toplevel "$dir")/ship/config.md" 2>/dev/null | sed -n 1p || true)"
        [ -n "$w" ] && [ "${w%% *}" = "${W[i]}" ] || return 0
        case "$w" in */*) runner=custom; i=$((i + 1)) ;; *) return 0 ;; esac ;;
    esac
  fi

  # The arguments, with redirections set apart: they survive the replacement.
  local -a args=() kept=() kept_at=()
  local redirs="" raw
  for ((j = i; j < n; j++)); do
    raw="${text:S[j]:E[j]-S[j]}"
    if [[ "$raw" =~ ^[0-9]*(\&?\>\>?|\<) ]]; then
      redirs="$redirs $raw"
      if [[ "$raw" =~ ^[0-9]*(\&?\>\>?|\<)$ ]] && [ $((j + 1)) -lt "$n" ]; then
        j=$((j + 1)); redirs="$redirs ${text:S[j]:E[j]-S[j]}"
      fi
      continue
    fi
    args+=("${W[j]}")
    case "$raw" in
      run|watch|dev) [ "$runner" = vitest ] && { [ "$raw" = run ] && { kept+=("$raw"); kept_at+=(-1); }; continue; } ;;
      --coverage*|--cov|--cov=*|--watch|--watchAll*|--testPathPattern*) continue ;;
      --) continue ;;
    esac
    if [ "${raw:0:1}" != - ] && { [ -d "$dir/${W[j]}" ] || [[ "${W[j]}" == *'*'* ]] || [[ "${W[j]}" == *... ]]; }; then
      case "${W[j-1]}" in --rootDir|-C|--config|-c|--project) kept+=("$raw"); kept_at+=(-1) ;; esac
      continue
    fi
    kept+=("$raw"); kept_at+=($((${#args[@]} - 1)))
  done
  [ "$dyn" = 1 ] && return 0

  local -a probe=()
  for w in ${args[@]+"${args[@]}"}; do
    case "$runner:$w" in vitest:run|vitest:watch|vitest:dev) w=--run ;; esac
    probe+=("$w")
  done
  # A package script takes its words the way the runner in its body does.
  local reads="$runner"
  local -a from_body=()
  if [ -n "$script" ] && [ "$all" -eq 0 ]; then
    case " $(package_script "$dir" "$script") " in
      *[\ /]vitest\ *) reads=vitest ;;
      *[\ /]jest\ *) reads=jest ;;
      *[\ /]playwright\ test\ *) reads=playwright; read -r -a from_body <<< "$(package_script "$dir" "$script")" ;;
    esac
  fi
  if [ "$reads" = playwright ]; then
    PW_DIRS="$(playwright_dirs "$dir" ${from_body[@]+"${from_body[@]}"} ${args[@]+"${args[@]}"})"
    [ -n "$PW_DIRS" ] || reads=unknown
  fi
  case "$runner" in
    go)
      local broad=0
      for w in ${probe[@]+"${probe[@]}"}; do case "$w" in *...) broad=1 ;; esac; done
      [ "$broad" -eq 1 ] || return 0 ;;
    make|just|task|rake|gradle|gradlew|mvn|mvnw|xcodebuild|turbo|nx|lerna)
      for w in ${probe[@]+"${probe[@]}"}; do
        case "$w" in --tests|--tests=*|-Dtest=*|-Dit.test=*|-only-testing*|--affected|affected|TEST=*|SPEC=*|FILE=*|-n|--dry-run|--help) return 0 ;; esac
      done ;;
    cargo)
      for w in ${probe[@]+"${probe[@]}"}; do case "$w" in -p|--package|--package=*|--test|--test=*|--no-run|--help) return 0 ;; esac; done
      names_its_tests "$dir" "$runner" ${probe[@]+"${probe[@]}"} && return 0 ;;
    *) names_its_tests "$dir" "$reads" ${probe[@]+"${probe[@]}"} && return 0 ;;
  esac

  local call body="" rc=0
  call="bash $(quote "$HOOK_DIR/test-affected.sh")"
  [ "$dir" = "$SEG_DIR" ] || call="$call --dir $(quote "$dir")"

  if [ -n "$script" ]; then
    case "$script" in *changed*|*affected*|*related*) return 0 ;; esac
    if [ "$all" -eq 0 ]; then
      body="$(package_script "$dir" "$script")"
      if [ "$depth" -lt 6 ]; then
        local caller="$SEG_DIR"
        rewrite "$dir" "$body" $((depth + 1)) || rc=$?
        SEG_DIR="$caller"
        [ "$rc" -eq 2 ] && return 2
      fi
      if [ "$rc" -eq 1 ]; then
        body="${RESULT//$NL/$'\n'}"
        if [ "$dir" != "$SEG_DIR" ] || [[ "$body" == *[\;\&\|]* ]] || [[ "$body" =~ ^[[:space:]]*[A-Za-z_]+= ]]; then
          call="bash -c $(quote "cd $(quote "$dir") && export PATH=\"\$PWD/node_modules/.bin:$(toplevel "$dir")/node_modules/.bin:\$PATH\" && { $body; }")"
        else
          call="$body"
        fi
        RESULT="${text:0:S[from]}$call$redirs "
        return 1
      fi
    fi
    # A script whose body says nothing this file can read is judged by its name.
    case "$script" in
      test|tests|e2e|test:unit|test:int|test:integration|test:e2e|test:all|test:ci|test:full|test:cov|test:coverage) ;;
      *) return 0 ;;
    esac
    [ "$all" -eq 1 ] && call="$call --workspaces"
  else
    case "$runner" in
      turbo|nx|lerna)
        for w in "${probe[@]}"; do
          case "$w" in lint|build|typecheck|check-types) REASON="it mixes the whole test suite with other tasks; run those tasks without test"; return 2 ;; esac
        done
        call="$call --workspaces" ;;
      custom) ;;
      *)
        call="$call --runner $runner --"
        for ((j = from; j < i; j++)); do call="$call ${text:S[j]:E[j]-S[j]}"; done
        for ((j = 0; j < ${#kept[@]}; j++)); do
          case "$NAMED_AT" in *" ${kept_at[j]} "*) ;; *) call="$call ${kept[j]}" ;; esac
        done ;;
    esac
  fi

  # A project with its own test:changed answers once, however many layers were asked.
  # Inside a script only the run knows which branch is taken: test-affected.sh
  # answers the repeats there.
  if [ "$IN_SCRIPT" -eq 0 ] && [ -n "$(package_script "$dir" test:changed)" ]; then
    case "$REPLACED_DIRS" in *"|$dir|"*) call=":" ;; *) REPLACED_DIRS="$REPLACED_DIRS|$dir|" ;; esac
  fi
  in_active_run "$dir" || return 0
  RESULT="${text:0:S[from]}$call$redirs "
  return 1
}

json_string() {
  LC_ALL=C awk '
    { line = line (NR > 1 ? "\n" : "") $0 }
    END {
      gsub(/\\/, "\\\\", line); gsub(/"/, "\\\"", line)
      gsub(/\n/, "\\n", line); gsub(/\t/, "\\t", line); gsub(/\r/, "\\r", line)
      printf "\"%s\"", line
    }' <<< "$1"
}

rc=0
rewrite "$cwd" "$command" 0 || rc=$?
case "$rc" in
  1)
    RESULT="${RESULT//$NL/$'\n'}"; RESULT="${RESULT//$TAB/$'\t'}"
    fields="\"command\":$(json_string "$RESULT")"
    v="$(json_get .tool_input.description <<< "$input")"
    [ -n "$v" ] && fields="$fields,\"description\":$(json_string "$v")"
    for f in timeout run_in_background dangerouslyDisableSandbox; do
      v="$(json_get ".tool_input.$f" <<< "$input")"
      [ -n "$v" ] && fields="$fields,\"$f\":$v"
    done
    printf '{"hookSpecificOutput":{"hookEventName":"PreToolUse","updatedInput":{%s}}}\n' "$fields" ;;
  2)
    printf '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":%s}}\n' \
      "$(json_string "Ship: this command runs the whole test suite and could not be narrowed: ${REASON:-its shape is not readable}. For the tests of this change: bash $HOOK_DIR/test-affected.sh --workspaces. The full suite is the user's own run.")" ;;
esac
exit 0
