#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
AFFECTED="$SCRIPT_DIR/../test-affected.sh"

pass_count=0
fail_count=0
log_pass() { pass_count=$((pass_count + 1)); echo "PASS: $1"; }
log_fail() { fail_count=$((fail_count + 1)); echo "FAIL: $1"; }

commit() { (cd "$1" && git add -A && git -c user.name=t -c user.email=t@t commit -qm x); }
# A repo with a fake runner that prints its arguments, one commit, then a change.
setup() {
  D="$(mktemp -d)"
  mkdir -p "$D/src" "$D/tests" "$D/bin" "$D/ship"
  printf '#!/usr/bin/env bash\necho "ARGS: $* BASE: ${SHIP_BASE_REF:-}"\n' > "$D/bin/run"
  chmod +x "$D/bin/run"
  : > "$D/src/billing.py"; : > "$D/src/users.py"
  printf 'from src import billing\n' > "$D/tests/test_charges.py"
  printf 'from src import users\n' > "$D/tests/test_users.py"
  printf '# Config\n' > "$D/ship/config.md"
  (cd "$D" && git init -q)
  commit "$D"
}
check() {
  local name="$1" want_rc="$2" want="$3" not="$4"
  shift 4
  local out rc=0
  out="$(cd "$D" && bash "$AFFECTED" "$@" 2>&1)" || rc=$?
  if [ "$rc" -eq "$want_rc" ] && grep -qF -- "$want" <<< "$out" && { [ -z "$not" ] || ! grep -qF -- "$not" <<< "$out"; }; then
    log_pass "$name"
  else
    log_fail "$name (rc=$rc out=$out)"
  fi
}

setup
check "nothing changed runs nothing" 0 "nothing changed" "ARGS:" --runner pytest -- ./bin/run
echo 'x = 1' > "$D/src/billing.py"
check "a changed source runs the tests that name it, and only those" 0 "ARGS: -q tests/test_charges.py" "ARGS: -q tests/test_charges.py tests/test_users.py" --runner pytest -- ./bin/run -q
check "jest gets its own import-graph flag" 0 "ARGS: --config j.js --changedSince=" "" --runner jest -- ./bin/run --config j.js
check "vitest gets its own import-graph flag" 0 "ARGS: run --changed " "" --runner vitest -- ./bin/run run
check "a runner that cannot be narrowed exits 5 and says how to declare it" 5 "Test Changed" "ARGS:" --runner gradlew -- ./bin/run test
printf -- '- Test Changed: ./bin/run declared\n' >> "$D/ship/config.md"
check "Test Changed in ship/config.md answers for any stack" 0 "ARGS: declared BASE: $(git -C "$D" rev-parse HEAD)" "" --runner gradlew -- ./bin/run test
rm -rf "$D"

setup
echo 'def test_new(): pass' > "$D/tests/test_new.py"
check "an untracked test file is part of the change" 0 "ARGS: tests/test_new.py" "test_users" --runner pytest -- ./bin/run
rm -rf "$D"

setup
mkdir -p "$D/pkg/a" "$D/pkg/b"; : > "$D/pkg/a/a.go"; : > "$D/pkg/b/b.go"; commit "$D"
echo 'package a' > "$D/pkg/a/a.go"
check "go runs the changed packages" 0 "ARGS: test -race ./pkg/a BASE" "./pkg/b" --runner go -- ./bin/run test -race
rm -rf "$D"

setup
echo hello > "$D/notes.md"
check "a change no test covers runs nothing" 0 "no test covers" "ARGS:" --runner pytest -- ./bin/run
rm -rf "$D"

setup
printf '{"scripts":{"test":"run","test:changed":"./bin/run mine"}}\n' > "$D/package.json"
echo x > "$D/src/billing.py"
check "the project's test:changed wins over the runner's own flag" 0 "ARGS: mine" "changedSince" --runner jest -- ./bin/run
rm -rf "$D"

setup
mkdir -p "$D/packages/api/src" "$D/packages/web/src" "$D/node_modules/.bin"
cp "$D/bin/run" "$D/node_modules/.bin/vitest"
for p in api web; do printf '{"name":"%s","scripts":{"test":"vitest run"}}\n' "$p" > "$D/packages/$p/package.json"; : > "$D/packages/$p/src/a.ts"; done
printf 'node_modules\n' > "$D/.gitignore"
commit "$D"
echo x > "$D/packages/api/src/a.ts"
check "a monorepo runs only the packages the change touches" 0 "package packages/api" "packages/web" --workspaces
rm -rf "$D"

echo ""
echo "$pass_count passed, $fail_count failed"
[ "$fail_count" -eq 0 ]
