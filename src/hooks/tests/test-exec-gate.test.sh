#!/usr/bin/env bash

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TEST_EXEC="$SCRIPT_DIR/../test-exec.sh"

pass_count=0
fail_count=0

log_pass() { pass_count=$((pass_count + 1)); echo "PASS: $1"; }
log_fail() { fail_count=$((fail_count + 1)); echo "FAIL: $1"; }

# A repo whose suite is a script: the gate's verdict must come from what the
# script printed and from the contract files, never from a guess.
setup_repo() {
  local dir="$1"
  mkdir -p "$dir/scratch" "$dir/test"
  printf '# Config\n\n- Artifact language: en\n- Test Framework: ./suite.sh\n' > "$dir/config.md"
  printf '{"scripts":{}}\n' > "$dir/package.json"
  touch "$dir/scratch/static-exec-done.txt"
}

# Measured live on a 27-node graph: every oracle-backed spec guarded itself with
# `existsSync(fixture) ? describe : describe.skip`, no workspace had the
# fixture, and the gate reported 24 precision tests green that never ran.
test_skip_in_contract_file_fails_the_gate() {
  local name="a skip construct in a contract test file fails the test gate even when the runner is green"
  local d; d="$(mktemp -d)"
  setup_repo "$d"
  printf '#!/usr/bin/env bash\necho "PASS test/a.spec.ts"\necho "Tests:       7 skipped, 3 passed, 10 total"\nexit 0\n' > "$d/suite.sh"
  chmod +x "$d/suite.sh"
  printf 'const ok = false;\nconst describeParity = ok ? describe : describe.skip;\ndescribeParity("x", () => {});\n' > "$d/test/a.spec.ts"
  printf -- '- test/a.spec.ts (unit)\n' > "$d/scratch/generated-tests.md"
  local rc=0
  (cd "$d" && bash "$TEST_EXEC" scratch --config config.md >/dev/null 2>&1) || rc=$?
  if [ "$rc" -eq 1 ] \
    && grep -q '## Skipped cases in contract test files' "$d/scratch/test-failures.md" \
    && grep -q 'test/a.spec.ts:2' "$d/scratch/test-failures.md" \
    && grep -q '7 case(s) reported skipped' "$d/scratch/test-failures.md" \
    && grep -q '| fail |' "$d/scratch/phase-status-test.md"; then
    log_pass "$name"
  else
    log_fail "$name (rc=$rc report=$(tr '\n' ' ' < "$d/scratch/test-failures.md" 2>/dev/null))"
  fi
  rm -rf "$d"
}

test_skip_outside_the_contract_is_only_reported() {
  local name="a pre-existing suite's skips are reported in the summary but do not fail a green contract"
  local d; d="$(mktemp -d)"
  setup_repo "$d"
  printf '#!/usr/bin/env bash\necho "Tests:       2 skipped, 8 passed, 10 total"\nexit 0\n' > "$d/suite.sh"
  chmod +x "$d/suite.sh"
  printf 'it("runs", () => {});\n' > "$d/test/a.spec.ts"
  printf -- '- test/a.spec.ts (unit)\n' > "$d/scratch/generated-tests.md"
  local rc=0
  (cd "$d" && bash "$TEST_EXEC" scratch --config config.md >/dev/null 2>&1) || rc=$?
  if [ "$rc" -eq 0 ] \
    && ! grep -q '## Skipped cases' "$d/scratch/test-failures.md" \
    && grep -q '2 case(s) reported skipped' "$d/scratch/test-failures.md" \
    && grep -q '| pass |' "$d/scratch/phase-status-test.md"; then
    log_pass "$name"
  else
    log_fail "$name (rc=$rc report=$(tr '\n' ' ' < "$d/scratch/test-failures.md" 2>/dev/null))"
  fi
  rm -rf "$d"
}

test_pytest_skip_marker_is_caught() {
  local name="a pytest skip marker in a contract file is caught like a jest one"
  local d; d="$(mktemp -d)"
  setup_repo "$d"
  printf '#!/usr/bin/env bash\necho "3 passed, 1 skipped"\nexit 0\n' > "$d/suite.sh"
  chmod +x "$d/suite.sh"
  printf 'import pytest\n\n@pytest.mark.skipif(True, reason="no data")\ndef test_x():\n    pass\n' > "$d/test/test_a.py"
  printf -- '- test/test_a.py (unit)\n' > "$d/scratch/generated-tests.md"
  local rc=0
  (cd "$d" && bash "$TEST_EXEC" scratch --config config.md >/dev/null 2>&1) || rc=$?
  if [ "$rc" -eq 1 ] && grep -q 'test/test_a.py:3' "$d/scratch/test-failures.md"; then
    log_pass "$name"
  else
    log_fail "$name (rc=$rc report=$(tr '\n' ' ' < "$d/scratch/test-failures.md" 2>/dev/null))"
  fi
  rm -rf "$d"
}

# The runner given no path runs the whole project. A repo with the test phase
# disabled never writes the list, and every task there paid for the full suite.
test_no_task_test_never_runs_the_whole_suite() {
  local name="with no test file of its own (list absent, empty, files gone, nothing runnable) the task runs no suite and records a skip"
  local case_name bad=""
  for case_name in absent empty gone unrunnable; do
    local d; d="$(mktemp -d)"
    setup_repo "$d"
    printf '#!/usr/bin/env bash\ntouch suite-ran.txt\necho "Tests: 900 passed"\nexit 0\n' > "$d/suite.sh"
    chmod +x "$d/suite.sh"
    : > "$d/flow.yaml"
    case "$case_name" in
      empty) printf '# Generated Tests\n\n' > "$d/scratch/generated-tests.md" ;;
      gone) printf -- '- test/gone.spec.ts (unit)\n' > "$d/scratch/generated-tests.md" ;;
      unrunnable) printf -- '- flow.yaml (e2e)\n' > "$d/scratch/generated-tests.md" ;;
    esac
    local rc=0
    (cd "$d" && bash "$TEST_EXEC" scratch --config config.md >/dev/null 2>&1) || rc=$?
    if [ "$rc" -ne 0 ] || [ -f "$d/suite-ran.txt" ] \
      || ! grep -q '| skip |.*no test file in this task' "$d/scratch/phase-status-test.md"; then
      bad="$bad $case_name(rc=$rc)"
    fi
    rm -rf "$d"
  done
  if [ -z "$bad" ]; then log_pass "$name"; else log_fail "$name —$bad"; fi
}

test_changed_reads_the_configured_command_without_a_package_script() {
  local name="--changed runs ship/config.md's Test Changed on a stack with no test:changed script"
  local d rc=0; d="$(mktemp -d)"
  setup_repo "$d"
  printf -- '- Test Changed: ./changed.sh\n' >> "$d/config.md"
  printf '#!/usr/bin/env bash\necho "$SHIP_BASE_REF" > base.txt\necho "3 passed"\n' > "$d/changed.sh"
  chmod +x "$d/changed.sh"
  (cd "$d" && bash "$TEST_EXEC" scratch --changed abc123 --config config.md >/dev/null 2>&1) || rc=$?
  if [ "$rc" -eq 0 ] && [ "$(cat "$d/base.txt" 2>/dev/null)" = abc123 ]; then log_pass "$name"; else log_fail "$name (rc=$rc)"; fi
  rm -rf "$d"
}

# Measured live: pnpm 11 refused the repo's build scripts, `pnpm typecheck`
# died inside `pnpm install`, and the node spent a remediation round on a
# typecheck that had compiled nothing.
test_static_that_never_ran_is_an_environment_stop() {
  local name="--static-only exits 4 with an environment report when the tool never started, and writes no exits file"
  local d; d="$(mktemp -d)"
  setup_repo "$d"
  printf -- '- Typecheck: ./tc.sh\n' >> "$d/config.md"
  printf '#!/usr/bin/env bash\necho "[ERR_PNPM_IGNORED_BUILDS] Ignored build scripts: sweph@2.10.3"\necho "[ERROR] Command failed with exit code 1: pnpm install"\nexit 1\n' > "$d/tc.sh"
  chmod +x "$d/tc.sh"
  rm -f "$d/scratch/static-exec-done.txt"
  local rc=0
  (cd "$d" && bash "$TEST_EXEC" scratch --config config.md --static-only >/dev/null 2>&1) || rc=$?
  if [ "$rc" -eq 4 ] \
    && [ ! -e "$d/scratch/static-exits.txt" ] \
    && grep -q '## Environment: the checks could not run' "$d/scratch/static-failures.md" \
    && grep -q 'ERR_PNPM_IGNORED_BUILDS' "$d/scratch/static-failures.md" \
    && grep -q 'environment: checks could not run' "$d/scratch/phase-status-static.md"; then
    log_pass "$name"
  else
    log_fail "$name (rc=$rc files=$(ls "$d/scratch" | tr '\n' ' ') report=$(tr '\n' ' ' < "$d/scratch/static-failures.md" 2>/dev/null))"
  fi
  rm -rf "$d"
}

test_a_real_typecheck_error_is_still_a_failure() {
  local name="a genuine compiler error keeps exit 1 and the exits file — only a tool that never ran is an environment stop"
  local d; d="$(mktemp -d)"
  setup_repo "$d"
  printf -- '- Typecheck: ./tc.sh\n' >> "$d/config.md"
  printf '#!/usr/bin/env bash\necho "src/a.ts(1,1): error TS2304: Cannot find name foo"\nexit 2\n' > "$d/tc.sh"
  chmod +x "$d/tc.sh"
  rm -f "$d/scratch/static-exec-done.txt"
  local rc=0
  (cd "$d" && bash "$TEST_EXEC" scratch --config config.md --static-only >/dev/null 2>&1) || rc=$?
  if [ "$rc" -eq 1 ] && grep -qx 'typecheck=2' "$d/scratch/static-exits.txt"; then
    log_pass "$name"
  else
    log_fail "$name (rc=$rc exits=$(cat "$d/scratch/static-exits.txt" 2>/dev/null | tr '\n' ' '))"
  fi
  rm -rf "$d"
}

# Measured 2026-10-16: a container runtime that went away took three api nodes
# through two remediation rounds and a retry each, over tests that never ran.
test_suite_whose_global_setup_failed_is_an_environment_stop() {
  local name="a suite whose global setup could not start (jest globalSetup, no container runtime) exits 4 with the environment report, not a red gate"
  local d; d="$(mktemp -d)"
  setup_repo "$d"
  printf '#!/usr/bin/env bash\necho "Error: Jest: Got error running globalSetup - /w/test/setup/jest-global-setup.ts, reason: Could not find a working container runtime strategy"\nexit 1\n' > "$d/suite.sh"
  printf 'it("x", () => {});\n' > "$d/test/a.spec.ts"
  printf -- '- test/a.spec.ts (unit)\n' > "$d/scratch/generated-tests.md"
  chmod +x "$d/suite.sh"
  local rc=0
  (cd "$d" && bash "$TEST_EXEC" scratch --config config.md >/dev/null 2>&1) || rc=$?
  if [ "$rc" -eq 4 ] \
    && grep -q '### Test runner did not run' "$d/scratch/test-failures.md" \
    && grep -q 'environment: checks could not run' "$d/scratch/phase-status-test.md"; then
    log_pass "$name"
  else
    log_fail "$name (rc=$rc report=$(tr '\n' ' ' < "$d/scratch/test-failures.md" 2>/dev/null | cut -c1-200))"
  fi
  rm -rf "$d"
}

# The task deleted a source file and its test together; the manifest row stayed
# and jest's "No tests found" read as a red suite (MOB-8240, 2026-10-16).
test_a_manifest_row_whose_file_is_gone_is_dropped_not_red() {
  local name="a generated-tests row whose file no longer exists is dropped and recorded in tests-missing.txt; the remaining files run and the gate is green"
  local d; d="$(mktemp -d)"
  setup_repo "$d"
  printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$@" > suite-args.txt\necho "Tests: 1 passed"\nexit 0\n' > "$d/suite.sh"
  chmod +x "$d/suite.sh"
  mkdir -p "$d/test"
  printf 'it("x", () => {});\n' > "$d/test/a.spec.ts"
  printf -- '- test/a.spec.ts (unit)\n- test/gone.spec.ts (unit)\n' > "$d/scratch/generated-tests.md"
  local rc=0
  (cd "$d" && bash "$TEST_EXEC" scratch --config config.md >/dev/null 2>&1) || rc=$?
  if [ "$rc" -eq 0 ] && grep -qx 'test/a.spec.ts' "$d/suite-args.txt" && ! grep -q 'gone' "$d/suite-args.txt" \
    && grep -qx 'test/gone.spec.ts' "$d/scratch/tests-missing.txt"; then
    log_pass "$name"
  else
    log_fail "$name (rc=$rc args=$(tr '\n' '|' < "$d/suite-args.txt" 2>/dev/null) missing=$(cat "$d/scratch/tests-missing.txt" 2>/dev/null))"
  fi
  rm -rf "$d"
}

test_runner_that_never_ran_is_an_environment_stop() {
  local name="a suite whose runner never started exits 4 with the environment report instead of a contentless failure"
  local d; d="$(mktemp -d)"
  setup_repo "$d"
  printf '#!/usr/bin/env bash\necho "sh: jest: command not found"\nexit 127\n' > "$d/suite.sh"
  printf 'it("x", () => {});\n' > "$d/test/a.spec.ts"
  printf -- '- test/a.spec.ts (unit)\n' > "$d/scratch/generated-tests.md"
  chmod +x "$d/suite.sh"
  local rc=0
  (cd "$d" && bash "$TEST_EXEC" scratch --config config.md >/dev/null 2>&1) || rc=$?
  if [ "$rc" -eq 4 ] \
    && grep -q '### Test runner did not run' "$d/scratch/test-failures.md" \
    && grep -q 'environment: checks could not run' "$d/scratch/phase-status-test.md"; then
    log_pass "$name"
  else
    log_fail "$name (rc=$rc report=$(tr '\n' ' ' < "$d/scratch/test-failures.md" 2>/dev/null))"
  fi
  rm -rf "$d"
}

# Measured live (2026-10-13, 2 of 2 nodes): develop changed a constructor, the
# committed specs kept the old signature, the author left them "for the test
# phase", and every node paid a remediation round for one missing edit.
test_static_check_names_existing_tests_the_change_broke() {
  local name="--static-check lists committed test files the typecheck now rejects, and only those"
  local d; d="$(mktemp -d)"
  setup_repo "$d"
  (cd "$d" && git init -q && git config user.email t@t && git config user.name T \
    && mkdir -p test/unit src && : > test/unit/old.spec.ts && : > src/a.ts \
    && git add -A && git commit -qm base) >/dev/null 2>&1
  : > "$d/test/unit/new.spec.ts"
  printf -- '- Typecheck: ./tc.sh\n' >> "$d/config.md"
  printf '#!/usr/bin/env bash\necho "test/unit/old.spec.ts(66,13): error TS2554: Expected 10 arguments, but got 9."\necho "test/unit/new.spec.ts(3,1): error TS2304: Cannot find name x"\necho "src/a.ts(1,1): error TS2304: Cannot find name y"\nexit 2\n' > "$d/tc.sh"
  chmod +x "$d/tc.sh"
  rm -f "$d/scratch/static-exec-done.txt"
  local out rc=0
  out="$(cd "$d" && bash "$TEST_EXEC" scratch --config config.md --static-check 2>/dev/null)" || rc=$?
  if [ "$rc" -eq 1 ] \
    && grep -q '## Existing test files broken by this change' <<< "$out" \
    && grep -qx -- '- test/unit/old.spec.ts' <<< "$out" \
    && ! grep -qx -- '- test/unit/new.spec.ts' <<< "$out" \
    && ! grep -qx -- '- src/a.ts' <<< "$out" \
    && grep -qx 'broken-existing-tests=1' <<< "$out"; then
    log_pass "$name"
  else
    log_fail "$name (rc=$rc out=$(printf '%s' "$out" | tr '\n' ' '))"
  fi
  rm -rf "$d"
}

changed_repo() {
  local d="$1" script="$2"
  setup_repo "$d"
  mkdir -p "$d/bin"
  printf '#!/usr/bin/env bash\necho "$* base=$SHIP_BASE_REF" >> "%s/npm.log"\ncase "$*" in "run test:changed") %s ;; esac\nexit 0\n' "$d" "$script" > "$d/bin/npm"
  chmod +x "$d/bin/npm"
  printf '# Config\n\n- Artifact language: en\n- Test Framework: jest\n- Package Manager: npm\n' > "$d/config.md"
  printf '{\n  "scripts": {\n    "lint": "eslint \\"{src,test}/**/*.ts\\"",\n    "test": "jest",\n    "test:changed": "jest --changedSince=$SHIP_BASE_REF"\n  }\n}\n' > "$d/package.json"
}

test_changed_runs_the_projects_own_script() {
  local name="--changed runs the project's test:changed against the base, past a brace glob in an earlier script, and nothing else"
  local d; d="$(mktemp -d)"
  changed_repo "$d" 'echo "FAIL test/a.spec.ts"; echo "Tests:       1 failed, 1 total"; exit 1'
  local rc=0
  (cd "$d" && PATH="$d/bin:$PATH" bash "$TEST_EXEC" scratch --changed abc123 --config config.md >/dev/null 2>&1) || rc=$?
  if [ "$rc" -eq 1 ] && [ "$(cat "$d/npm.log")" = "run test:changed base=abc123" ] \
    && grep -q 'test/a.spec.ts' "$d/scratch/test-failures.md"; then
    log_pass "$name"
  else
    log_fail "$name (rc=$rc runs=$(tr '\n' '|' < "$d/npm.log" 2>/dev/null))"
  fi
  rm -rf "$d"
}

test_changed_green_passes() {
  local name="--changed is green when the project's test:changed is"
  local d; d="$(mktemp -d)"
  changed_repo "$d" 'echo "Tests:       3 passed, 3 total"; exit 0'
  local rc=0
  (cd "$d" && PATH="$d/bin:$PATH" bash "$TEST_EXEC" scratch --changed abc123 --config config.md >/dev/null 2>&1) || rc=$?
  if [ "$rc" -eq 0 ] && grep -q '| pass |' "$d/scratch/phase-status-test.md"; then
    log_pass "$name"
  else
    log_fail "$name (rc=$rc)"
  fi
  rm -rf "$d"
}

test_a_project_without_test_changed_does_not_pass() {
  local name="a project with no test:changed script is refused with exit 5 and says what to add"
  local d; d="$(mktemp -d)"
  changed_repo "$d" 'exit 0'
  printf '{"scripts":{"test":"jest"}}\n' > "$d/package.json"
  local rc=0
  (cd "$d" && PATH="$d/bin:$PATH" bash "$TEST_EXEC" scratch --changed abc123 --config config.md >/dev/null 2>&1) || rc=$?
  if [ "$rc" -eq 5 ] && grep -q 'no `test:changed` script' "$d/scratch/test-failures.md" && [ ! -f "$d/npm.log" ]; then
    log_pass "$name"
  else
    log_fail "$name (rc=$rc)"
  fi
  rm -rf "$d"
}

test_a_silent_green_suite_is_not_a_pass() {
  local name="a test:changed that exits 0 printing nothing ran nothing: environment failure, never a pass"
  local d; d="$(mktemp -d)"
  changed_repo "$d" 'exit 0'
  local rc=0
  (cd "$d" && PATH="$d/bin:$PATH" bash "$TEST_EXEC" scratch --changed abc123 --config config.md >/dev/null 2>&1) || rc=$?
  if [ "$rc" -eq 4 ] && grep -q 'without reporting a single test' "$d/scratch/test-failures.md"; then
    log_pass "$name"
  else
    log_fail "$name (rc=$rc)"
  fi
  rm -rf "$d"
}

test_a_colored_playwright_run_is_a_report() {
  local name="a green Playwright run forced into color (FORCE_COLOR) reported its tests: a pass, not a silent run"
  local d; d="$(mktemp -d)"
  changed_repo "$d" 'printf "\033[32m  18 passed\033[39m\033[2m (40s)\033[22m\n"; exit 0'
  printf '# Config\n\n- Artifact language: en\n- Test Framework: vitest\n- Package Manager: npm\n' > "$d/config.md"
  local rc=0
  (cd "$d" && PATH="$d/bin:$PATH" bash "$TEST_EXEC" scratch --changed abc123 --config config.md >/dev/null 2>&1) || rc=$?
  if [ "$rc" -eq 0 ] && grep -q '| pass |' "$d/scratch/phase-status-test.md"; then
    log_pass "$name"
  else
    log_fail "$name (rc=$rc)"
  fi
  rm -rf "$d"
}

test_a_playwright_run_in_a_vitest_project_is_a_report() {
  local name="a green Playwright run in a vitest project reported its tests: a pass, not a silent run"
  local d; d="$(mktemp -d)"
  changed_repo "$d" 'echo "  ✓  1 [chromium] › tests/e2e/a.e2e.spec.ts:3:1 › opens (5.1s)"; echo ""; echo "  1 passed (12.4s)"; exit 0'
  printf '# Config\n\n- Artifact language: en\n- Test Framework: vitest\n- Package Manager: npm\n' > "$d/config.md"
  local rc=0
  (cd "$d" && PATH="$d/bin:$PATH" bash "$TEST_EXEC" scratch --changed abc123 --config config.md >/dev/null 2>&1) || rc=$?
  if [ "$rc" -eq 0 ] && grep -q '| pass |' "$d/scratch/phase-status-test.md"; then
    log_pass "$name"
  else
    log_fail "$name (rc=$rc)"
  fi
  rm -rf "$d"
}

test_a_row_the_runner_cannot_load_is_recorded_not_run() {
  local name="a manifest row the runner cannot load (a Maestro .yaml) never reaches the runner: recorded, and the real suites decide"
  local d; d="$(mktemp -d)"
  setup_repo "$d"
  printf '#!/usr/bin/env bash\nfor a in "$@"; do case "$a" in *.yaml) echo "No tests found, exiting with code 1"; exit 1 ;; esac; done\necho "PASS $*"\nexit 0\n' > "$d/suite.sh"
  chmod +x "$d/suite.sh"
  mkdir -p "$d/e2e/maestro"
  printf 'x\n' > "$d/test/a.spec.ts"
  printf -- '- launchApp\n' > "$d/e2e/maestro/flow.yaml"
  printf -- '- test/a.spec.ts (unit)\n- e2e/maestro/flow.yaml (e2e)\n' > "$d/scratch/generated-tests.md"
  local rc=0
  (cd "$d" && bash "$TEST_EXEC" scratch --config config.md >/dev/null 2>&1) || rc=$?
  if [ "$rc" -eq 0 ] && grep -qx 'e2e/maestro/flow.yaml' "$d/scratch/tests-unrunnable.txt" 2>/dev/null \
    && grep -q '| pass |' "$d/scratch/phase-status-test.md"; then
    log_pass "$name"
  else
    log_fail "$name (rc=$rc unrunnable=$(cat "$d/scratch/tests-unrunnable.txt" 2>/dev/null))"
  fi
  rm -rf "$d"
}

test_skip_in_contract_file_fails_the_gate
test_no_task_test_never_runs_the_whole_suite
test_changed_reads_the_configured_command_without_a_package_script
test_skip_outside_the_contract_is_only_reported
test_pytest_skip_marker_is_caught
test_static_that_never_ran_is_an_environment_stop
test_a_real_typecheck_error_is_still_a_failure
test_suite_whose_global_setup_failed_is_an_environment_stop
test_a_manifest_row_whose_file_is_gone_is_dropped_not_red
test_runner_that_never_ran_is_an_environment_stop
test_static_check_names_existing_tests_the_change_broke
test_changed_runs_the_projects_own_script
test_changed_green_passes
test_a_project_without_test_changed_does_not_pass
test_a_silent_green_suite_is_not_a_pass
test_a_playwright_run_in_a_vitest_project_is_a_report
test_a_colored_playwright_run_is_a_report
test_a_row_the_runner_cannot_load_is_recorded_not_run

echo ""
echo "${pass_count} passed, ${fail_count} failed"
[ "$fail_count" -eq 0 ]
