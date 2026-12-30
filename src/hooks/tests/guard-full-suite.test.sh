#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GUARD="$SCRIPT_DIR/../guard-full-suite.sh"
. "$SCRIPT_DIR/../lib.sh"
trap - ERR

pass_count=0
fail_count=0
log_pass() { pass_count=$((pass_count + 1)); echo "PASS: $1"; }
log_fail() { fail_count=$((fail_count + 1)); echo "FAIL: $1"; }

REPO="$(mktemp -d)"
REPO="$(cd "$REPO" && pwd -P)"
trap 'rm -rf "$REPO"' EXIT
mkdir -p "$REPO/.context/ship-run/T1" "$REPO/test/unit" "$REPO/packages/api" "$REPO/ship"
touch "$REPO/.context/ship-run/T1/stack.md" "$REPO/test/unit/a.test.ts"
printf '# Config\n\n- Test Framework: ./suite.sh\n' > "$REPO/ship/config.md"
cat > "$REPO/package.json" <<'JSON'
{"scripts":{"test":"jest","test:unit":"NODE_OPTIONS=--x jest --config jest.unit.js","validate":"pnpm lint && pnpm test","lint":"eslint .","test:changed":"jest --changedSince=$SHIP_BASE_REF","test:db":"docker compose up -d","test:e2e":"node run-e2e.js"}}
JSON
printf '{"name":"@x/api","scripts":{"test":"vitest run"}}\n' > "$REPO/packages/api/package.json"
(cd "$REPO" && git init -q && git add -A && git -c user.name=t -c user.email=t@t commit -qm x)

json_escape() { sed -e 's/\\/\\\\/g' -e 's/"/\\"/g' <<< "$1" | awk '{ printf "%s%s", (NR > 1 ? "\\n" : ""), $0 }'; }
guard() {
  printf '{"cwd":"%s","tool_name":"Bash","tool_input":{"command":"%s","description":"say \\"hi\\"","timeout":600000}}' \
    "${2:-$REPO}" "$(json_escape "$1")" | env -u CLAUDE_PROJECT_DIR bash "$GUARD"
}

swapped() {
  local cmd="$1" want="${2:-}" keep="${3:-}" out new
  out="$(guard "$cmd")"
  new="$(json_get .hookSpecificOutput.updatedInput.command <<< "$out")"
  if grep -qF 'test-affected.sh' <<< "$new" && grep -qF -- "$want" <<< "$new" && grep -qF -- "$keep" <<< "$new" \
    && bash -n <<< "$new" 2>/dev/null; then
    log_pass "narrowed: $cmd"
  else
    log_fail "narrowed: $cmd (got: ${out:-unchanged})"
  fi
}
untouched() {
  local out
  out="$(guard "$1" "${2:-$REPO}")"
  if [ -z "$out" ]; then log_pass "untouched: ${3:-$1}"; else log_fail "untouched: ${3:-$1} (got: $out)"; fi
}

swapped "pnpm test" "--runner jest"
swapped "npm test -- --coverage" "--runner jest"
swapped "yarn test 2>&1 | tail -50" "--runner jest" "2>&1 | tail -50"
swapped "pnpm test > /tmp/o.log 2>&1" "" "> /tmp/o.log 2>&1"
swapped "cd packages/api && pnpm test" "--runner vitest" "cd packages/api && "
swapped "pnpm --filter @x/api test" "packages/api"
swapped "pnpm validate" "--runner jest" "pnpm lint && "
swapped "pnpm test:unit" "jest --config jest.unit.js" "NODE_OPTIONS=--x"
swapped "pnpm test:e2e"
swapped "pnpm -r test" "--workspaces"
swapped "turbo run test" "--workspaces"
swapped "npx jest test/unit" "--runner jest"
swapped "npx jest 'test/**/*.test.ts'" "--runner jest"
swapped "CI=1 timeout 600 npx vitest run" "--runner vitest" "CI=1 timeout 600 "
swapped "OUT=\$(pnpm test 2>&1)" "" "OUT=\$("
swapped "bash -c \"pnpm lint && pnpm test\"" "--runner jest" "pnpm lint && "
swapped "./suite.sh"
swapped "python -m pytest -q" "python -m pytest -q"
swapped "go test -race ./..." "go test -race"
swapped "cargo test --release" "--runner cargo"
swapped "./gradlew test" "--runner gradlew"
swapped "bundle exec rspec" "bundle exec rspec"
swapped "make test" "--runner make"
swapped "$(printf 'echo start\npnpm test\necho end')" "" "echo end"

untouched "pnpm test test/unit/a.test.ts"
untouched "npx jest --runInBand test/unit/a.test.ts"
untouched "npx jest user.service"
untouched "npx jest --findRelatedTests src/a.ts"
untouched "npx jest \$(git diff --name-only)"
untouched "git diff --name-only | xargs npx jest"
untouched "pnpm test:changed"
untouched "pnpm test:db"
untouched "pytest tests/test_a.py::test_x"
untouched "go test ./pkg/foo"
untouched "./gradlew test --tests Foo"
untouched "pnpm install && pnpm lint"
untouched "git commit -m \"run pnpm test; done\""
untouched "echo pnpm test"
untouched "$(printf 'cat > run.md <<EOF\npnpm test\nEOF')" "$REPO" "a heredoc body that mentions the suite"
untouched "bash $SCRIPT_DIR/../test-affected.sh --runner jest -- jest"

# A word is a piece of the path: what it reaches decides, all the words together.
mkdir -p "$REPO/test/agenda"
for n in $(seq 1 21); do touch "$REPO/test/agenda/case-$n.test.ts"; done
touch "$REPO/test/unit/comandas.test.ts"
gone() {
  local new
  new="$(guard "$1" | json_get .hookSpecificOutput.updatedInput.command)"
  if grep -qF 'test-affected.sh' <<< "$new" && ! grep -qE -- "$2" <<< "$new"; then log_pass "dropped from the replacement: $1"
  else log_fail "dropped from the replacement: $1 (got: ${new:-unchanged})"; fi
}
swapped "npx vitest run agenda" "--runner vitest"
swapped "npx vitest run agenda comandas" "--runner vitest"
swapped "npx vitest run comandas agenda" "--runner vitest"
swapped "npx vitest run test/unit/a.test.ts agenda" "--runner vitest"
swapped "npx jest --testPathPattern=agenda" "--runner jest"
swapped "npx jest --testPathPattern agenda" "--runner jest"
swapped "npx jest 'AGENDA|comandas'" "--runner jest"
swapped "pnpm test agenda" "--runner jest"
swapped "npx vitest run agenda -t agenda --silent" "-t agenda --silent"
gone "npx vitest run agenda comandas test/unit/a.test.ts" "agenda|comandas|a\.test"
gone "npx jest --testPathPattern agenda" "testPathPattern|agenda"
untouched "npx vitest run comandas"
untouched "npx jest -c jest.unit.js comandas"
swapped "npx jest test/unit comandas"
untouched "npx vitest run case-1.test comandas"
untouched "npx jest --testPathPattern=comandas"
untouched "npx vitest run agenda --changed main"
untouched "pnpm lint agenda"
untouched "cargo test agenda"
untouched "pnpm test:e2e agenda"
mkdir -p "$REPO/e2e/agenda" "$REPO/cfg"
touch "$REPO/e2e/agenda/one.spec.ts"
untouched "npx playwright test agenda" "$REPO" "playwright with no config to read"
printf "export default { testDir: './e2e' }\n" > "$REPO/playwright.config.ts"
untouched "npx playwright test agenda" "$REPO" "playwright counts its own folder, not the unit tests"
for n in $(seq 1 21); do touch "$REPO/e2e/agenda/case-$n.spec.ts"; done
swapped "npx playwright test agenda" "--runner playwright"
swapped "npx playwright test --project=web agenda" "--project=web"
printf "export default { testDir: '../e2e' }\n" > "$REPO/cfg/pw.ts"
swapped "npx playwright test -c cfg/pw.ts agenda" "-c cfg/pw.ts"
gone "npx playwright test -c cfg/pw.ts agenda" "agenda"
untouched "npx playwright test -c cfg/pw.ts one.spec"
printf "export default { testDir: join(root, 'e2e') }\n" > "$REPO/playwright.config.ts"
untouched "npx playwright test agenda" "$REPO" "playwright whose testDir is computed"
printf "export default {}\n" > "$REPO/e2e/playwright.config.ts"
gone "npx playwright test --config=e2e/playwright.config.ts agenda" "agenda"
untouched "npx playwright test --config=e2e/playwright.config.ts one.spec"
rm -r "$REPO/e2e" "$REPO/cfg" "$REPO/playwright.config.ts"
rm -r "$REPO/test/agenda" "$REPO/test/unit/comandas.test.ts"

# A shell script of the repository is read through, functions included.
mkdir -p "$REPO/scripts" "$REPO/bin"
cat > "$REPO/scripts/validate.sh" <<'SH'
#!/usr/bin/env bash
set -u
cd "$(dirname "${BASH_SOURCE[0]}")/.."
names=()
run_step() {
  local name="$1"; shift
  if "$@"; then names+=("$name=ok"); else names+=("$name=red"); fi
}
run_step "lint" echo linted
run_step "vitest" pnpm test
if [ "${1:-}" = quick ]; then echo "it's quick"; else
  run_step "e2e" pnpm exec playwright test \
    -c e2e.config.ts --project="${P:-x}"
fi
echo "SUMMARY ${names[*]} from $0"
SH
printf '#!/bin/sh\necho lint only, no tests here\n' > "$REPO/scripts/lint.sh"
printf '#!/bin/sh\nnpx jest "$@"\n' > "$REPO/scripts/jest.sh"
chmod +x "$REPO"/scripts/*.sh
printf '#!/usr/bin/env bash\necho "PNPM $*"\necho x >> "$COUNT"\nexit "${PNPM_RC:-0}"\n' > "$REPO/bin/pnpm"
cp "$REPO/bin/pnpm" "$REPO/bin/npm"; chmod +x "$REPO"/bin/*
sed 's|"lint":|"validate:all":"bash scripts/validate.sh","lint":|' "$REPO/package.json" > "$REPO/p.json" && mv "$REPO/p.json" "$REPO/package.json"

swapped "pnpm validate:all" "test-affected.sh"
swapped "bash scripts/validate.sh" "scripts/validate.sh"
swapped "./scripts/validate.sh quick 2>&1 | tail -5" "" "scripts/validate.sh quick 2>&1 | tail -5"
swapped "bash scripts/jest.sh" "--runner jest"
untouched "bash scripts/jest.sh test/unit/a.test.ts"
untouched "bash scripts/lint.sh"
OUTSIDE="$(mktemp -d)"; cp "$REPO/scripts/validate.sh" "$OUTSIDE/v.sh"
untouched "bash $OUTSIDE/v.sh" "$REPO" "a script outside the repository"
rm -rf "$OUTSIDE"

run_swapped() {
  local new
  new="$(guard "$1" | json_get .hookSpecificOutput.updatedInput.command)"
  : > "$REPO/count"
  (cd "$REPO" && COUNT="$REPO/count" PATH="$REPO/bin:$PATH" PNPM_RC="${2:-0}" bash -c "$new" 2>&1) || true
}
for cmd in "pnpm validate:all" "bash scripts/validate.sh" "./scripts/validate.sh"; do
  out="$(run_swapped "$cmd")"
  if grep -qF 'linted' <<< "$out" && grep -qF 'SUMMARY lint=ok vitest=ok e2e=ok from' <<< "$out" \
    && grep -qF 'run test:changed' <<< "$out" && [ "$(wc -l < "$REPO/count" | tr -d ' ')" = 1 ]; then
    log_pass "the other steps run and the change is tested once: $cmd"
  else
    log_fail "the other steps run and the change is tested once: $cmd (got: $out)"
  fi
done
out="$(run_swapped "bash scripts/validate.sh" 1)"
if grep -qF 'vitest=red e2e=red' <<< "$out"; then
  log_pass "a repeated layer carries the first result, never a false green"
else
  log_fail "a repeated layer carries the first result, never a false green (got: $out)"
fi

out="$(guard "pnpm test:unit && pnpm test")"
new="$(json_get .hookSpecificOutput.updatedInput.command <<< "$out")"
if [ "$(grep -o 'test-affected.sh' <<< "$new" | wc -l | tr -d ' ')" = 1 ]; then
  log_pass "with a test:changed script, two layers in one command are answered once"
else
  log_fail "with a test:changed script, two layers in one command are answered once (got: $new)"
fi

out="$(guard "pnpm test")"
if [ "$(json_get .hookSpecificOutput.updatedInput.timeout <<< "$out")" = 600000 ] \
  && [ "$(json_get .hookSpecificOutput.updatedInput.description <<< "$out")" = 'say "hi"' ] \
  && [ -z "$(json_get .hookSpecificOutput.permissionDecision <<< "$out")" ]; then
  log_pass "the other inputs of the call survive and no permission is granted"
else
  log_fail "the other inputs of the call survive and no permission is granted (got: $out)"
fi

out="$(guard "turbo run lint test")"
if [ "$(json_get .hookSpecificOutput.permissionDecision <<< "$out")" = deny ]; then
  log_pass "a suite that cannot be separated from other tasks is refused"
else
  log_fail "a suite that cannot be separated from other tasks is refused (got: $out)"
fi

# A loop is read with each item of its list in place of the variable.
refused() {
  local out reason
  out="$(guard "$1")"
  reason="$(json_get .hookSpecificOutput.permissionDecisionReason <<< "$out")"
  if [ "$(json_get .hookSpecificOutput.permissionDecision <<< "$out")" = deny ] && grep -qF 'without the loop' <<< "$reason"; then
    log_pass "refused: $1"
  else
    log_fail "refused: $1 (got: ${out:-unchanged})"
  fi
}
refused 'for c in lint test; do pnpm $c; done'
refused 'for c in lint test:unit; do pnpm run "${c}" 2>&1 | tail -5 || break; done'
refused "$(printf 'for c in lint \\\n  test\ndo\n  echo "== $c"\n  pnpm $c\ndone')"
refused 'for c in lint "exec jest --coverage"; do pnpm $c; done'
refused 'for c in "pnpm lint" "npx vitest run"; do $c; done'
refused 'for c in "pnpm lint" "pnpm test"; do echo "$c"; eval "$c"; done'
refused 'for c in "pnpm lint" "pnpm test"; do bash -c "$c"; done'
refused 'for c in lint test; do if ! pnpm $c; then exit 1; fi; done'
refused 'for c in lint test; do out=$(pnpm $c 2>&1); echo "$out"; done'
refused 'for t in unit e2e; do pnpm test:$t; done'
refused 'for p in packages/api; do for c in lint test; do pnpm --dir $p $c; done; done'
refused 'for d in test/unit test/agenda; do npx jest $d; done'
refused 'for c in lint; do pnpm $c; done; for c in test; do pnpm $c; done'
untouched 'for c in lint typecheck build; do pnpm $c; done'
untouched 'for c in lint test; do echo "pnpm $c"; done'
untouched 'for c in lint test; do pnpm $cmd; done'
untouched 'for c in lint test:changed; do pnpm $c; done'
untouched 'for f in test/unit/a.test.ts test/unit/comandas.test.ts; do npx jest $f; done'
untouched 'for f in test/unit/*.test.ts; do npx jest $f; done'
untouched 'for f in $(git diff --name-only); do npx jest $f; done'
untouched 'for c in test; do echo $c; done; for c in lint; do pnpm $c; done'
swapped 'for i in 1 2 3; do pnpm test; done' "--runner jest" "for i in 1 2 3; do "
printf '#!/bin/bash\nif [ "$1" = full ]; then\n  for c in lint test; do pnpm $c; done\nfi\n' > "$REPO/scripts/loop.sh"
untouched 'bash scripts/loop.sh quick' "$REPO" "a loop inside a project script, which may not be reached"

touch "$REPO/.context/ship-run/T1/pr-created.txt"
untouched "pnpm test" "$REPO" "the run already opened its PR"
rm "$REPO/.context/ship-run/T1/pr-created.txt"
find "$REPO/.context/ship-run/T1" -type f -exec touch -t 202001010000 {} +
untouched "pnpm test" "$REPO" "the run was abandoned long ago"
rm -rf "$REPO/.context"
untouched "pnpm test" "$REPO" "no run in this repository"
untouched 'for c in lint test; do pnpm $c; done' "$REPO" "a loop with no run in this repository"

wired="$SCRIPT_DIR/../hooks.json"
if [ -f "$wired" ] && [ "$(json_find_all command "$wired" | grep -cF '/hooks/guard-full-suite.sh')" = 1 ]; then
  log_pass "the guard is wired in the source hooks.json the build copies"
else
  log_fail "the guard is wired in the source hooks.json the build copies"
fi

echo ""
echo "$pass_count passed, $fail_count failed"
[ "$fail_count" -eq 0 ]
