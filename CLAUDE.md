# Ship — Development Pipeline Framework

Ship is a set of Claude Code slash commands (`/ship:*`) that automates the complete development pipeline: from issue intake to PR creation, with persistent MD artifacts and continuous tracking.

## Commands

| Command | Purpose |
|---------|---------|
| `/ship:init` | Initialize Ship in a project (run once) |
| `/ship:spec` | Deep specification: requirements, design, granular tasks (<400 lines), Linear project/milestones/issues |
| `/ship:run` | Development pipeline for a task: develop → verify (test ∥ quality, one consolidated gate) → homolog — a thin loop over `pipeline.sh next` |
| `/ship:plan` | Test-aware planning: decompose the task into modules and map scenarios to a test contract (single source of truth for develop + test), validated against the spec and the repo, then confronted with the files each module claims |
| `/ship:develop` | Direct implementer: reads the plan and implements all modules sequentially in one context |
| `/ship:test` | Standalone test fan-out (unit, integration, e2e) — inside the pipeline, `pipeline.sh next` dispatches the test workers directly |
| `/ship:perf` | Performance analysis of the diff |
| `/ship:security` | OWASP security scan of the diff |
| `/ship:review` | Code review (SOLID, DRY, KISS) |
| `/ship:homolog` | Final report + user homologation |
| `/ship:pr` | Create PR with atomic commits and aggregated quality report |
| `/ship:graph` | Cross-task parallelism: runs a feature's independent tasks in isolated workspaces, one `/ship:run` per node, each opening its own PR against the real trunk; the coordinator only polls whether those PRs actually merged |
| `/ship:audit:backend` | Project-wide backend performance audit (script-scanned candidates, confirmed by the agent) |
| `/ship:audit:frontend` | Project-wide frontend performance audit (Next.js 5-layer or generic 11-category) |
| `/ship:audit:database` | Project-wide database audit (MongoDB / PostgreSQL / MySQL) |
| `/ship:audit:security` | Project-wide AppSec audit — OWASP Top 10, A-F score, PoC for critical/high |
| `/ship:audit:run` | Run all applicable audits in parallel; consolidated gate report |
| `/ship:audit:tests` | Project-wide test coverage audit — maps AC/REQ ↔ existing tests, reports gaps by layer |

## Storage Modes

Ship operates in two modes based on whether Linear is connected:

### Linear Mode (recommended)
All artifacts live in Linear — zero local files except `ship/config.md`:
- **Proposal & Design** → Linear Documents linked to the project
- **Tasks** → Linear Issues with milestones and labels
- **Quality Reports** → Comments on task issues
- **Tracking** → Linear sub-issues

### Local Mode (fallback)
All artifacts live in `ship/changes/<feature>/` as markdown:
```
ship/
├── config.md                    # Project context (always local)
├── changes/
│   ├── <feature-name>/
│   │   ├── proposal.md          # Requirements, acceptance criteria, scope
│   │   ├── design.md            # Technical decisions, architecture
│   │   ├── tasks.md             # Granular tasks (<400 lines each)
│   │   ├── report-<task>.md     # Quality reports per task
│   │   └── tracking.md          # Issue tracking
│   └── archive/                 # Completed features
└── audits/                      # Project-wide audit reports
    ├── backend-<date>.md
    ├── database-<date>.md
    ├── frontend-<date>.md
    ├── security-<date>.md
    ├── tests-<date>.md
    └── run-<date>.md            # Consolidated audit suite report
```

## Conventions

### Language
- Command instructions (LLM prompts): always in English — never configurable
- User-facing text during pipeline execution (reports, summaries, gate results, questions to the user): use the `Artifact language` field from `ship/config.md`
- Code, variable names, commits, branch names: always in English

### Parallelism
- Parallel fan-out is allowed only where independent read-only analysis or disjoint test layers pay for the per-agent startup cost: the quality phases (`/ship:perf`, `/ship:security`, `/ship:review`), the test layers in `/ship:test`, and the `/ship:audit:*` commands
- Everything else runs sequentially in a single context — `/ship:develop` implements all modules itself, in dependency order, with no leaf workers
- Each parallel agent writes to separate files (no race conditions)
- `/ship:graph` is the one exception, and it is parallelism **between tasks**, not inside one: each node is a whole `/ship:run` in its own workspace, admitted only when its dependency and file-conflict edges allow it. Verification happens per node, against the real trunk: the node syncs its own branch and resolves any conflict in the context that implemented the change, then opens its PR. Nothing inside a task changes.

### Pipeline State Machine

- All of `ship:run`'s sequencing lives in `src/hooks/pipeline.sh` (`pipeline.sh next`): phase ordering, scoping, gating and the single remediation round. The plan confrontation pass is not a phase: it is `/ship:develop`'s own first step, paid inside the context that is about to implement. It is a deterministic script, testable in CI with no runtime installed.
- `ship:run` runs forked (`context: fork`) on Sonnet: a non-forked skill's `model:` lasts one turn, and the orchestration loop spans dozens. `ship:graph` is not forked: its loop is a background process (`graph.sh run`), so the session takes a turn only to start it and when it exits for a decision, and stays free for the user in between — never fork it again, a fork cannot wait on a background process. Graph nodes launch on `SHIP_NODE_MODEL` (default `sonnet`) and drive `pipeline.sh` in that session, with no `ship:run` fork on top. `ship:spec` runs on Opus; `ship:plan` stays on Sonnet (its contract and inventory are script-generated). See `src/patterns/model-routing.md`.
- `run/SKILL.md` is only the executor of what `pipeline.sh next` prints — never re-add phase choreography, gate arithmetic, or ordering decisions to a SKILL or agent file.
- Fix-loop counters and the findings ledger NEVER reset on resume — resetting restarts the loop.

### Work Graph

- The graph's scheduling, conflict edges, PR-state gate and caps live in `src/hooks/graph.sh` — a deterministic script, testable in CI with no runtime installed.
- The coordinator's loop is `graph.sh run`, started in the background: it dispatches, waits, polls and merges by itself and exits only for a step that needs judgment (a node's question, a PR a person must look at, the end). One `run` per graph, held by a pid lock; a newer one makes the older step down. `graph/SKILL.md` is only the executor of what it returns — never re-add loop choreography to it, and never have the coordinator script a loop of its own.
- The coordinator never merges into a shared trunk and never runs a test suite. A dependent node is admitted only once its dependency's PR is **merged on the forge** (`graph.sh poll` reads that state); local pipeline completion is not that signal.
- Nothing merges unproven, and the proof is what the change can break, not the whole tree. `pr-land.sh` runs `test-exec.sh --changed <base>` on the synced tree: the project's own `test:changed` script, with `SHIP_BASE_REF` holding the base commit. Which tests a change needs is the project's call; a project without that script (or, on a stack with no package.json, `- Test Changed:` in `ship/config.md`) does not merge. It records `full-proof.txt` (tree + base commit); `graph.sh` merges a CLEAN PR only while its head has that tree and the base tip is that commit, and otherwise re-runs `pr-land.sh` in the node's workspace (`pr_reprove`). A suite that exits 0 without reporting a test is an environment failure, never a pass. The whole suite is the user's own periodic run — never add a per-node full suite, a main sentinel or a nightly CI to Ship. A task with no test file of its own records `skip` in `test-exec.sh`; the runner is never called without a path. While a run is in progress, `guard-full-suite.sh` (PreToolUse on Bash) rewrites any whole-suite command an agent issues, in any phase, into `test-affected.sh`, which picks the tests of the change by script — never add prose to a SKILL or agent telling it how much to test.
- `graph.sh` must never name a workspace runtime. Everything runtime-specific goes through `src/hooks/driver-<name>.sh` and its verbs (`dispatch`/`collect`/`wait`/`ask`/`resume`/`stop`/`dispose`/`probe`); `scripts/check-graph-driver-isolation.sh` enforces it.
- A node's workspace is removed once its PR is **merged on the forge**, through the driver's `dispose` verb — `graph.sh` never deletes a directory itself. Its `.context/ship-run/<task>/` artifacts are harvested into `.context/ship-graph/<feature>/artifacts/<task>/` first, because `done` presents those reports after the workspace is gone. Only a merged node is ever disposed: a failed node's workspace is the record of what went wrong, and one with uncommitted changes is kept (the forge cannot have what was never committed). `graph.sh sweep` is the catch-up; `--keep-workspaces` turns it all off.
- `.context/ship-graph/<feature>/` holds the graph state. `graph.sh` is its only writer.
- `src/hooks/graph-band.tsx` is the only thing that draws the graph's progress in the terminal: a band above the prompt read from `nodes.tsv` and `graph-log.md` on a timer, no model turn. The coordinator still writes nothing to its transcript.

### Hook Scripts

- Every `src/hooks/*.sh` sources `src/hooks/lib.sh` on the line after its `set -e…`. Its ERR trap names the script, line and command when errexit ends a script — a hook never dies silently.
- JSON is read only through `lib.sh` (`json_find`, `json_get`, `json_find_all`, `json_count`, `json_first_like`, `json_stream`) — never with a sed/grep regex over `"key": "value"`. A spec's `## Files` map is read only through `spec_file_rows`.
- Never pipe into a reader that quits early (`grep -q`, `grep -m1`, `head -1`, an awk that `exit`s): under `pipefail` the writer dies of SIGPIPE and the match reads as a miss or ends the script. Write `grep -q … <<< "$(cmd)"`, `sed -n 1p`, or an awk that reads to the end.
- `scripts/check-hook-hygiene.sh` enforces all three plus shellcheck at warning level (the CI image has shellcheck 0.10.0). `scripts/run-hook-tests.sh [name…]` runs the hook tests in parallel (`HOOK_TEST_JOBS`). `scripts/ci-local.sh [commit]` runs the whole CI (`ci/*.yml`) in an Ubuntu container: it is the only CI, nothing runs on GitHub, so it must pass before a merge. The version bump in `plugins/ship/.claude-plugin/plugin.json` is manual, in the PR that changes the plugin.
- Hooks stay bash 3.2-compatible and POSIX-awk-compatible (macOS awk, mawk, gawk): no `declare -A`, no `mapfile`, no gawk-only functions.

### Gates
- `critical` or `high` findings → gate `fail` → pipeline stops
- `medium` findings → gate `warn` → remediated in the same automatic round as failures; residue after that round asks the user
- Only `low` or no findings → gate `pass` → pipeline continues

### Tracking
- With Linear: create detailed sub-issues for each finding, update status continuously
- Without Linear: register everything in `tracking.md` with rich detail (Context, What to do, Acceptance Criteria)

### Commits and PRs
- Follow Conventional Commits: `feat:`, `fix:`, `refactor:`, `test:`, `chore:`
- Atomic commits — one logical change per commit
- Never group unrelated changes
- Co-Authored-By: Claude Fable 5 <noreply@anthropic.com>
- Branch naming: `<type>/<issue-id>-<short-description>`

### Stack Agnostic
- Ship works with any stack. The `/ship:init` command detects the project's stack dynamically.
- All analysis commands adapt their checks based on `ship/config.md`.
- Never hardcode stack-specific assumptions — always read from config.

### Word-Budget Gate
- Each compiled `SKILL.md` and agent `.md` must stay under a flat 1500-word ceiling enforced by `plugins/ship/scripts/build.js` — no per-file exceptions.
- Aggregate per-group budgets (`run`, `spec`, `audit`) are enforced by `plugins/ship/scripts/run-footprint.js`; they are the guard that actually bounds total context cost.
- See `plugins/ship/scripts/BUDGETS.md` for the ceilings, rationale, and the procedure to follow when a skill legitimately grows.

### Anti-Bloat Rule
- This rule exists because Ship's bloat came from an identifiable dynamic: every behavior bug got fixed by adding defensive prose to a SKILL or agent instead of removing surface or moving the fix to a script, and that pushed a run to 6,900 words even under the word-budget ceiling — new prose can fit under the ceiling and still be the wrong fix.
- Every pipeline behavior fix must either (a) move the logic into a deterministic script/hook, or (b) remove the surface that caused the problem — never add defensive prose to a SKILL or agent file.
- See `plugins/ship/scripts/BUDGETS.md` for the ceilings and the change procedure.

### Audit vs Pipeline Phases
- **Pipeline phases** (`/ship:perf`, `/ship:security`) are diff-scoped: they analyze only changed code during the development pipeline.
- **Audit commands** (`/ship:audit:*`) are project-wide: they scan the entire codebase for systemic issues. Run them periodically or before releases.
- `/ship:audit:run` launches all applicable audits in parallel and produces a consolidated gate report.
- `/ship:audit:tests` audits test coverage across **all** layers project-wide, regardless of which layers the pipeline generates.

> **STRICT RULE — audit commands MUST NOT be invoked from within `ship:run`.**
> `ship:run` is a diff-scoped development pipeline. Audit commands (`audit:backend`, `audit:frontend`, `audit:database`, `audit:security`, `audit:tests`, `audit:run`) are project-wide and must be triggered by the user separately at planned moments (pre-release, periodic health checks). Any SKILL.md or command file that calls an `audit:*` command from inside the pipeline is a bug.

### Test Scope Configuration

The `Test Scope` section in `ship/config.md` controls which test layers `/ship:test` generates during the pipeline:

```
## Test Scope
- unit: enabled        # Unit tests (always recommended)
- integration: enabled # Integration/API tests
- e2e: disabled        # End-to-end tests (via /ship:audit:tests for backfill)
```

**Defaults by project type:**

| Type | unit | integration | e2e |
|------|------|-------------|-----|
| `prompt-toolkit` / library | enabled | disabled | disabled |
| `backend` / `fullstack` | enabled | enabled | disabled |
| `frontend` | enabled | disabled | disabled |
| `monorepo` | enabled | enabled | disabled |
| `mobile` | enabled | disabled | disabled |

Disabled layers are **not** generated during the pipeline but can be backfilled via `/ship:audit:tests`.

### Integration with Global Skills
- The `/ship:audit:*` commands incorporate the methodology from global skills (`backend-performance-audit`, `security-audit`, `mongodb-audit`, `frontend-performance-audit`, `nextjs-performance-audit`) translated to English and adapted to Ship conventions.
- `/ship:pr` can replace the default PR workflow by adding the aggregated quality report
