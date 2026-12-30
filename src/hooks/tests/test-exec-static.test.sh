#!/usr/bin/env bash

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TEST_EXEC="$SCRIPT_DIR/../test-exec.sh"

pass_count=0
fail_count=0

log_pass() { pass_count=$((pass_count + 1)); echo "PASS: $1"; }
log_fail() { fail_count=$((fail_count + 1)); echo "FAIL: $1"; }

# A repo whose typecheck/lint live only in package.json — the resolution path
# develop used to miss, because it read `ship/config.md → Typecheck` and nothing
# else.
setup_pkg_repo() {
  local dir="$1" tc_exit="${2:-0}" lint_exit="${3:-0}"
  mkdir -p "$dir/scratch"
  printf '# Config\n\n- Artifact language: en\n' > "$dir/config.md"
  {
    printf '#!/usr/bin/env bash\necho "src/a.ts(1,1): error TS2304"\nexit %s\n' "$tc_exit"
  } > "$dir/tc.sh"
  {
    printf '#!/usr/bin/env bash\necho "src/a.ts:1 lint error"\nexit %s\n' "$lint_exit"
  } > "$dir/lint.sh"
  chmod +x "$dir/tc.sh" "$dir/lint.sh"
  printf '{"scripts":{"typecheck":"true","lint":"true"}}\n' > "$dir/package.json"
}




test_static_only_records_individual_exits() {
  local name="--static-only records the real per-check exit codes"
  local d; d="$(mktemp -d)"
  setup_pkg_repo "$d"
  printf -- '- Typecheck: ./tc.sh\n- Lint: ./lint.sh\n' >> "$d/config.md"
  # tc.sh exits 0, lint.sh exits 0 by default; make typecheck red only.
  printf '#!/usr/bin/env bash\necho "TS2304"\nexit 2\n' > "$d/tc.sh"
  chmod +x "$d/tc.sh"
  local rc=0
  (cd "$d" && bash "$TEST_EXEC" scratch --config config.md --static-only >/dev/null 2>&1) || rc=$?
  if [ "$rc" -eq 1 ] \
    && grep -qx 'typecheck=2' "$d/scratch/static-exits.txt" \
    && grep -qx 'lint=0' "$d/scratch/static-exits.txt"; then
    log_pass "$name"
  else
    log_fail "$name (rc=$rc exits=$(cat "$d/scratch/static-exits.txt" 2>/dev/null | tr '\n' ' '))"
  fi
  rm -rf "$d"
}

test_static_check_reports_and_writes_nothing() {
  local name="--static-check prints the failure for develop and leaves the run's static records alone"
  local d; d="$(mktemp -d)"
  setup_pkg_repo "$d"
  printf -- '- Typecheck: ./tc.sh\n- Lint: ./lint.sh\n' >> "$d/config.md"
  printf '#!/usr/bin/env bash\necho "src/a.ts(1,1): error TS2304"\nexit 2\n' > "$d/tc.sh"
  chmod +x "$d/tc.sh"
  local rc=0 out
  out="$(cd "$d" && bash "$TEST_EXEC" scratch --config config.md --static-check 2>/dev/null)" || rc=$?
  if [ "$rc" -eq 1 ] && grep -q 'TS2304' <<< "$out" && grep -qx 'typecheck=2' <<< "$out" \
     && [ ! -e "$d/scratch/static-exits.txt" ] && [ ! -e "$d/scratch/static-failures.md" ] \
     && [ ! -e "$d/scratch/phase-status-static.md" ]; then
    log_pass "$name"
  else
    log_fail "$name (rc=$rc out=$out files=$(ls "$d/scratch" | tr '\n' ' '))"
  fi
  rm -rf "$d"
}

test_full_run_carries_forward_a_red_typecheck() {
  local name="a full run after a red static skips the suite instead of assuming green"
  local d; d="$(mktemp -d)"
  setup_pkg_repo "$d"
  printf -- '- Typecheck: ./tc.sh\n- Lint: ./lint.sh\n- Test Framework: ./suite.sh\n' >> "$d/config.md"
  printf '#!/usr/bin/env bash\necho "TS2304"\nexit 2\n' > "$d/tc.sh"
  printf '#!/usr/bin/env bash\necho "SUITE RAN"\nexit 0\n' > "$d/suite.sh"
  chmod +x "$d/tc.sh" "$d/suite.sh"
  (cd "$d" && bash "$TEST_EXEC" scratch --config config.md --static-only >/dev/null 2>&1) || true
  touch "$d/scratch/static-exec-done.txt"
  local rc=0
  (cd "$d" && bash "$TEST_EXEC" scratch --config config.md >/dev/null 2>&1) || rc=$?
  if [ "$rc" -eq 1 ] \
    && grep -q 'Test suite not run' "$d/scratch/test-failures.md" \
    && ! grep -q 'SUITE RAN' "$d/scratch/test-failures.md"; then
    log_pass "$name"
  else
    log_fail "$name (rc=$rc report=$(head -20 "$d/scratch/test-failures.md" 2>/dev/null | tr '\n' ' '))"
  fi
  rm -rf "$d"
}

test_unrecognized_test_framework_fails_with_actionable_message() {
  local name="a Test Framework value that resolves to no executable command fails clearly instead of a bare 'command not found'"
  local d; d="$(mktemp -d)"
  setup_pkg_repo "$d"
  printf -- '- Test Framework: node:assert (custom runner)\n' >> "$d/config.md"
  local out rc=0
  out="$(cd "$d" && bash "$TEST_EXEC" scratch --config config.md 2>&1)" || rc=$?
  if [ "$rc" -eq 3 ] \
    && grep -qF "Test Framework 'node:assert (custom runner)' is not a known runner" <<< "$out" \
    && grep -qF "fix Test Framework in stack.md or ship/config.md" <<< "$out"; then
    log_pass "$name"
  else
    log_fail "$name (rc=$rc out=$out)"
  fi
  rm -rf "$d"
}

# Lint scoping: develop-touched-files.txt is the verified footprint, and the
# whole-project lint used to be the slowest step of a run.
test_lint_placeholder_receives_only_existing_touched_files() {
  local name="a Lint command with {files} receives the touched files that still exist, nothing else"
  local d; d="$(mktemp -d)"
  setup_pkg_repo "$d"
  printf -- '- Lint: ./lint.sh {files}\n' >> "$d/config.md"
  printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$@" > lint-args.txt\nexit 0\n' > "$d/lint.sh"
  chmod +x "$d/lint.sh"
  mkdir -p "$d/src"
  : > "$d/src/a.ts"; : > "$d/src/b c.ts"
  printf 'src/a.ts\nsrc/gone.ts\nsrc/b c.ts\n' > "$d/scratch/develop-touched-files.txt"
  local rc=0
  (cd "$d" && bash "$TEST_EXEC" scratch --config config.md --static-only >/dev/null 2>&1) || rc=$?
  if [ "$rc" -eq 0 ] && [ "$(cat "$d/lint-args.txt" | tr '\n' '|')" = "src/a.ts|src/b c.ts|" ]; then
    log_pass "$name"
  else
    log_fail "$name (rc=$rc args=$(cat "$d/lint-args.txt" 2>/dev/null | tr '\n' '|'))"
  fi
  rm -rf "$d"
}

test_a_runner_written_for_people_is_still_the_runner() {
  local name="'Jest 29 (preset react-native)' and 'yarn 3.6.4 (Berry)' run the suite through yarn test, not a command named Jest"
  local d; d="$(mktemp -d)"
  setup_pkg_repo "$d"
  sed -i.bak -e '/^- Test Framework:/d' -e '/^- Package Manager:/d' "$d/config.md" "$d/scratch/stack.md" 2>/dev/null || true
  printf -- '- Test Framework: Jest 29 (preset react-native, react-test-renderer)\n- Package Manager: yarn 3.6.4 (Berry)\n' >> "$d/config.md"
  mkdir -p "$d/bin"
  printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" >> "%s/yarn-calls.txt"\necho "Tests:       1 passed, 1 total"\nexit 0\n' "$d" > "$d/bin/yarn"
  chmod +x "$d/bin/yarn"
  mkdir -p "$d/test"
  : > "$d/test/a.spec.ts"
  printf -- '- test/a.spec.ts (unit)\n' > "$d/scratch/generated-tests.md"
  local rc=0
  (cd "$d" && PATH="$d/bin:$PATH" bash "$TEST_EXEC" scratch --config config.md >/dev/null 2>&1) || rc=$?
  if [ "$rc" -eq 0 ] && grep -q '^test' "$d/yarn-calls.txt" 2>/dev/null; then
    log_pass "$name"
  else
    log_fail "$name (rc=$rc calls=$(cat "$d/yarn-calls.txt" 2>/dev/null | tr '\n' '|'))"
  fi
  rm -rf "$d"
}

test_eslint_placeholder_gets_only_files_eslint_reads() {
  local name="an eslint Lint command with {files} is not handed a manifest, a font or a build file"
  local d; d="$(mktemp -d)"
  setup_pkg_repo "$d"
  printf -- '- Lint: ./eslint {files}\n' >> "$d/config.md"
  printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$@" > lint-args.txt\nexit 0\n' > "$d/eslint"
  chmod +x "$d/eslint"
  mkdir -p "$d/src" "$d/android"
  : > "$d/src/a.tsx"; : > "$d/font.ttf"; : > "$d/android/build.gradle"
  printf 'src/a.tsx\npackage.json\nfont.ttf\nandroid/build.gradle\n' > "$d/scratch/develop-touched-files.txt"
  local rc=0
  (cd "$d" && bash "$TEST_EXEC" scratch --config config.md --static-only >/dev/null 2>&1) || rc=$?
  if [ "$rc" -eq 0 ] && [ "$(cat "$d/lint-args.txt" | tr '\n' '|')" = "src/a.tsx|" ]; then
    log_pass "$name"
  else
    log_fail "$name (rc=$rc args=$(cat "$d/lint-args.txt" 2>/dev/null | tr '\n' '|'))"
  fi
  rm -rf "$d"
}

test_files_placeholder_takes_an_extension_list() {
  local name="{files:py} hands any linter only the extensions it names"
  local d; d="$(mktemp -d)"
  setup_pkg_repo "$d"
  printf -- '- Lint: ./lint.sh {files:py}\n' >> "$d/config.md"
  printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$@" > lint-args.txt\nexit 0\n' > "$d/lint.sh"
  chmod +x "$d/lint.sh"
  : > "$d/a.py"; : > "$d/b.toml"
  printf 'a.py\nb.toml\n' > "$d/scratch/develop-touched-files.txt"
  local rc=0
  (cd "$d" && bash "$TEST_EXEC" scratch --config config.md --static-only >/dev/null 2>&1) || rc=$?
  if [ "$rc" -eq 0 ] && [ "$(cat "$d/lint-args.txt" | tr '\n' '|')" = "a.py|" ]; then
    log_pass "$name"
  else
    log_fail "$name (rc=$rc args=$(cat "$d/lint-args.txt" 2>/dev/null | tr '\n' '|'))"
  fi
  rm -rf "$d"
}

test_lint_with_nothing_it_reads_is_not_run() {
  local name="when develop touched nothing the linter reads, the lint is not run and the gate is not failed by it"
  local d; d="$(mktemp -d)"
  setup_pkg_repo "$d"
  printf -- '- Lint: ./eslint {files}\n' >> "$d/config.md"
  printf '#!/usr/bin/env bash\n: > lint-ran.txt\nexit 1\n' > "$d/eslint"
  chmod +x "$d/eslint"
  : > "$d/font.ttf"
  printf 'package.json\nfont.ttf\n' > "$d/scratch/develop-touched-files.txt"
  local rc=0
  (cd "$d" && bash "$TEST_EXEC" scratch --config config.md --static-only >/dev/null 2>&1) || rc=$?
  if [ "$rc" -eq 0 ] && [ ! -e "$d/lint-ran.txt" ]; then
    log_pass "$name"
  else
    log_fail "$name (rc=$rc ran=$([ -e "$d/lint-ran.txt" ] && echo yes || echo no))"
  fi
  rm -rf "$d"
}

test_eslint_package_script_is_scoped_to_touched_files() {
  local name="a package.json eslint script keeps its flags, drops its globs and lints only touched files of a matching extension"
  local d; d="$(mktemp -d)"
  setup_pkg_repo "$d"
  printf '{"scripts":{"lint":"eslint \\"{src,test}/**/*.ts\\" --fix --max-warnings 0"}}\n' > "$d/package.json"
  mkdir -p "$d/node_modules/.bin" "$d/src"
  printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$@" > lint-args.txt\nexit 0\n' > "$d/node_modules/.bin/eslint"
  chmod +x "$d/node_modules/.bin/eslint"
  : > "$d/src/a.ts"; : > "$d/src/b.js"; : > "$d/README.md"
  printf 'src/a.ts\nsrc/b.js\nREADME.md\n' > "$d/scratch/develop-touched-files.txt"
  local rc=0
  (cd "$d" && bash "$TEST_EXEC" scratch --config config.md --static-only >/dev/null 2>&1) || rc=$?
  if [ "$rc" -eq 0 ] && [ "$(cat "$d/lint-args.txt" | tr '\n' '|')" = "--fix|--max-warnings|0|src/a.ts|" ]; then
    log_pass "$name"
  else
    log_fail "$name (rc=$rc args=$(cat "$d/lint-args.txt" 2>/dev/null | tr '\n' '|'))"
  fi
  rm -rf "$d"
}

test_scoped_eslint_under_flat_config_does_not_warn_on_ignored_files() {
  local name="a scoped eslint under flat config carries --no-warn-ignored, so a touched file the config ignores is not a warning"
  local d; d="$(mktemp -d)"
  setup_pkg_repo "$d"
  printf '{"scripts":{"lint":"eslint . --max-warnings 0"}}\n' > "$d/package.json"
  printf 'export default [{ ignores: ["eslint-rules/**"] }];\n' > "$d/eslint.config.mjs"
  mkdir -p "$d/node_modules/.bin" "$d/src" "$d/eslint-rules"
  printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$@" > lint-args.txt\nexit 0\n' > "$d/node_modules/.bin/eslint"
  chmod +x "$d/node_modules/.bin/eslint"
  : > "$d/src/a.ts"; : > "$d/eslint-rules/rule.mjs"
  printf 'src/a.ts\neslint-rules/rule.mjs\n' > "$d/scratch/develop-touched-files.txt"
  local rc=0
  (cd "$d" && bash "$TEST_EXEC" scratch --config config.md --static-only >/dev/null 2>&1) || rc=$?
  if [ "$rc" -eq 0 ] && [ "$(cat "$d/lint-args.txt" | tr '\n' '|')" = "--max-warnings|0|--no-warn-ignored|src/a.ts|eslint-rules/rule.mjs|" ]; then
    log_pass "$name"
  else
    log_fail "$name (rc=$rc args=$(cat "$d/lint-args.txt" 2>/dev/null | tr '\n' '|'))"
  fi
  rm -rf "$d"
}

test_lint_fix_runs_only_on_touched_files() {
  local name="--lint-fix runs the configured Lint fix on the touched files only"
  local d; d="$(mktemp -d)"
  setup_pkg_repo "$d"
  printf -- '- Lint fix: ./fix.sh {files}\n' >> "$d/config.md"
  printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$@" > fix-args.txt\nexit 1\n' > "$d/fix.sh"
  chmod +x "$d/fix.sh"
  mkdir -p "$d/src"; : > "$d/src/a.ts"
  printf 'src/a.ts\nsrc/gone.ts\n' > "$d/scratch/develop-touched-files.txt"
  local rc=0
  (cd "$d" && bash "$TEST_EXEC" scratch --config config.md --lint-fix >/dev/null 2>&1) || rc=$?
  if [ "$rc" -eq 0 ] && [ "$(tr '\n' '|' < "$d/fix-args.txt")" = "src/a.ts|" ] && [ -s "$d/scratch/lint-fix.txt" ]; then
    log_pass "$name"
  else
    log_fail "$name (rc=$rc args=$(tr '\n' '|' < "$d/fix-args.txt" 2>/dev/null))"
  fi
  rm -rf "$d"
}

test_lint_fix_without_placeholder_never_runs_repo_wide() {
  local name="a Lint fix without {files} is not run — it could rewrite code outside the task"
  local d; d="$(mktemp -d)"
  setup_pkg_repo "$d"
  printf '{}\n' > "$d/package.json"
  printf -- '- Lint fix: ./fix.sh --all\n' >> "$d/config.md"
  printf '#!/usr/bin/env bash\ntouch ran.txt\n' > "$d/fix.sh"
  chmod +x "$d/fix.sh"
  mkdir -p "$d/src"; : > "$d/src/a.ts"
  printf 'src/a.ts\n' > "$d/scratch/develop-touched-files.txt"
  local rc=0
  (cd "$d" && bash "$TEST_EXEC" scratch --config config.md --lint-fix >/dev/null 2>&1) || rc=$?
  if [ "$rc" -eq 2 ] && [ ! -f "$d/ran.txt" ]; then log_pass "$name"; else log_fail "$name (rc=$rc)"; fi
  rm -rf "$d"
}

test_lint_fix_derives_from_a_scoped_eslint() {
  local name="an eslint lint script scoped to touched files gets --fix appended"
  local d; d="$(mktemp -d)"
  setup_pkg_repo "$d"
  printf '{"scripts":{"lint":"eslint src --max-warnings 0"}}\n' > "$d/package.json"
  mkdir -p "$d/node_modules/.bin" "$d/src"
  printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$@" > lint-args.txt\nexit 0\n' > "$d/node_modules/.bin/eslint"
  chmod +x "$d/node_modules/.bin/eslint"
  : > "$d/src/a.ts"
  printf 'src/a.ts\n' > "$d/scratch/develop-touched-files.txt"
  local rc=0
  (cd "$d" && bash "$TEST_EXEC" scratch --config config.md --lint-fix >/dev/null 2>&1) || rc=$?
  if [ "$rc" -eq 0 ] && [ "$(tr '\n' '|' < "$d/lint-args.txt")" = "--max-warnings|0|src/a.ts|--fix|" ]; then
    log_pass "$name"
  else
    log_fail "$name (rc=$rc args=$(tr '\n' '|' < "$d/lint-args.txt" 2>/dev/null))"
  fi
  rm -rf "$d"
}

test_lint_fix_without_footprint_does_nothing() {
  local name="--lint-fix with no develop footprint resolves nothing"
  local d; d="$(mktemp -d)"
  setup_pkg_repo "$d"
  printf -- '- Lint fix: ./fix.sh {files}\n' >> "$d/config.md"
  local rc=0
  (cd "$d" && bash "$TEST_EXEC" scratch --config config.md --lint-fix >/dev/null 2>&1) || rc=$?
  if [ "$rc" -eq 2 ]; then log_pass "$name"; else log_fail "$name (rc=$rc)"; fi
  rm -rf "$d"
}

test_lint_runs_unscoped_without_a_footprint() {
  local name="no develop footprint: the configured Lint command runs exactly as written"
  local d; d="$(mktemp -d)"
  setup_pkg_repo "$d"
  printf -- '- Lint: ./lint.sh --all\n' >> "$d/config.md"
  printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$@" > lint-args.txt\nexit 0\n' > "$d/lint.sh"
  chmod +x "$d/lint.sh"
  local rc=0
  (cd "$d" && bash "$TEST_EXEC" scratch --config config.md --static-only >/dev/null 2>&1) || rc=$?
  if [ "$rc" -eq 0 ] && [ "$(cat "$d/lint-args.txt" | tr '\n' '|')" = "--all|" ]; then
    log_pass "$name"
  else
    log_fail "$name (rc=$rc args=$(cat "$d/lint-args.txt" 2>/dev/null | tr '\n' '|'))"
  fi
  rm -rf "$d"
}

test_static_only_records_individual_exits
test_static_check_reports_and_writes_nothing
test_lint_placeholder_receives_only_existing_touched_files
test_a_runner_written_for_people_is_still_the_runner
test_eslint_placeholder_gets_only_files_eslint_reads
test_files_placeholder_takes_an_extension_list
test_lint_with_nothing_it_reads_is_not_run
# Measured live on four repos (2026-10-14): "Lint: pnpm lint" in the config and
# "eslint . --max-warnings 0" in package.json — the gate linted the whole tree
# on every static run, two cores for a minute, two or three times per node.
test_a_configured_package_lint_is_scoped_like_a_derived_one() {
  local name="'Lint: pnpm lint' in the config is the package script — its globs drop and only touched files are linted"
  local d; d="$(mktemp -d)"
  setup_pkg_repo "$d"
  printf -- '- Lint: pnpm lint\n- Package Manager: pnpm\n' >> "$d/config.md"
  printf '{"scripts":{"lint":"eslint . --max-warnings 0"}}\n' > "$d/package.json"
  mkdir -p "$d/node_modules/.bin" "$d/src"
  printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$@" > lint-args.txt\nexit 0\n' > "$d/node_modules/.bin/eslint"
  chmod +x "$d/node_modules/.bin/eslint"
  : > "$d/src/a.ts"
  printf 'src/a.ts\n' > "$d/scratch/develop-touched-files.txt"
  local rc=0
  (cd "$d" && bash "$TEST_EXEC" scratch --config config.md --static-only >/dev/null 2>&1) || rc=$?
  if [ "$rc" -eq 0 ] && [ "$(cat "$d/lint-args.txt" 2>/dev/null | tr '\n' '|')" = "--max-warnings|0|src/a.ts|" ]; then
    log_pass "$name"
  else
    log_fail "$name (rc=$rc args=$(cat "$d/lint-args.txt" 2>/dev/null | tr '\n' '|'))"
  fi
  rm -rf "$d"
}

test_eslint_package_script_is_scoped_to_touched_files
test_a_configured_package_lint_is_scoped_like_a_derived_one
test_lint_runs_unscoped_without_a_footprint
test_scoped_eslint_under_flat_config_does_not_warn_on_ignored_files
test_lint_fix_runs_only_on_touched_files
test_lint_fix_without_placeholder_never_runs_repo_wide
test_lint_fix_derives_from_a_scoped_eslint
test_lint_fix_without_footprint_does_nothing
test_full_run_carries_forward_a_red_typecheck
test_unrecognized_test_framework_fails_with_actionable_message

static_only_stderr() {
  local d="$1" tc_line="$2"
  setup_pkg_repo "$d"
  printf -- '- Typecheck: ./tc.sh\n- Lint: ./lint.sh\n' >> "$d/config.md"
  printf '#!/usr/bin/env bash\necho "%s"\nexit 2\n' "$tc_line" > "$d/tc.sh"
  chmod +x "$d/tc.sh"
  (cd "$d" && git init -q . && git -c user.email=t@t -c user.name=t commit -q --allow-empty -m init)
  (cd "$d" && { bash "$TEST_EXEC" scratch --config config.md --static-only >/dev/null; } 2>&1) || true
}

test_static_only_survives_a_typecheck_that_names_no_file() {
  local name="--static-only finishes when the typecheck output names no file"
  local d err; d="$(mktemp -d)"
  err="$(static_only_stderr "$d" "TS2304: cannot find name")"
  if ! grep -q 'stopped by a failing command' <<< "$err" && grep -qx 'typecheck=2' "$d/scratch/static-exits.txt"; then
    log_pass "$name"
  else
    log_fail "$name ($err)"
  fi
  rm -rf "$d"
}

test_static_only_survives_an_error_in_an_uncommitted_test_file() {
  local name="--static-only finishes when the only typecheck error sits in a test file HEAD does not have"
  local d err; d="$(mktemp -d)"
  err="$(static_only_stderr "$d" "src/new.test.ts(1,1): error TS2304")"
  if ! grep -q 'stopped by a failing command' <<< "$err" && [ ! -e "$d/scratch/static-broken-tests.txt" ]; then
    log_pass "$name"
  else
    log_fail "$name ($err)"
  fi
  rm -rf "$d"
}

test_static_only_survives_a_typecheck_that_names_no_file
test_static_only_survives_an_error_in_an_uncommitted_test_file

echo ""
echo "$pass_count passed, $fail_count failed"

if [ "$fail_count" -ne 0 ]; then
  exit 1
fi
