#!/usr/bin/env bash
# Runs the CI on this machine, in an Ubuntu 24.04 container, for when GitHub
# Actions is unavailable. Needs Docker.
#
#   ci-local.sh [commit]     default: HEAD — what is committed, never the working tree
#
# The steps are read from .github/workflows (ci.yml and release.yml), so a
# change to the CI is a change here. Every job gets its own copy of the commit
# and the jobs run at the same time. Two things differ from GitHub: `uses:`
# steps are provided by the image, and the CPU is this machine's. version-guard
# and version-bump are not run: they act on the push, not on the code.

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
IMAGE="ship-ci-local"

command -v docker >/dev/null 2>&1 && docker info >/dev/null 2>&1 \
  || { echo "ci-local.sh: Docker is not running" >&2; exit 2; }
commit="$(git -C "$REPO_ROOT" rev-parse --verify --quiet "${1:-HEAD}^{commit}")" \
  || { echo "ci-local.sh: unknown commit '${1:-HEAD}'" >&2; exit 2; }

if [ -z "${1:-}" ] && [ -n "$(git -C "$REPO_ROOT" status --porcelain)" ]; then
  echo "! uncommitted changes are not part of this run"
fi

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
git clone -q --no-hardlinks --no-checkout "$REPO_ROOT" "$WORK/repo"
git -C "$WORK/repo" fetch -q "$REPO_ROOT" "$commit" 2>/dev/null || true
git -C "$WORK/repo" checkout -q --detach "$commit"

cat > "$WORK/run.py" <<'PY'
import os, subprocess, sys, threading, time, yaml

jobs = []
for wf in ("ci.yml", "release.yml"):
    with open(f"/src/.github/workflows/{wf}") as f:
        for key, job in yaml.safe_load(f)["jobs"].items():
            jobs.append((f"{wf[:-4]}-{key}", job))

results = {}

def run(key, job):
    root = f"/home/runner/{key}"
    subprocess.run(["cp", "-R", "/src", root], check=True)
    start, log = time.time(), ""
    for step in job["steps"]:
        name = step.get("name", step.get("run", ""))
        if "run" not in step or name.startswith("Install shellcheck"):
            continue
        if "${{" in step["run"]:
            results[key] = (False, f"step '{name}' uses a GitHub expression this script cannot resolve", 0)
            return
        env = {**os.environ, "CI": "true", **{k: str(v) for k, v in step.get("env", {}).items()}}
        p = subprocess.run(["bash", "-e", "-c", step["run"]], env=env, text=True, errors="replace",
                           cwd=os.path.join(root, step.get("working-directory", ".")),
                           stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        if p.returncode:
            lines = p.stdout.splitlines()
            marks = [l for l in lines if l.startswith(("FAIL", "not ok", "✗", "::error"))]
            log = "\n".join([f"step: {name} (exit {p.returncode})", *marks[:40], "--- last lines", *lines[-40:]])
            break
    results[key] = (not log, log, time.time() - start)

threads = [threading.Thread(target=run, args=j) for j in jobs]
for t in threads: t.start()
for t in threads: t.join()

failed = False
for key, job in jobs:
    ok, log, took = results.get(key, (False, "the job did not finish", 0))
    failed |= not ok
    print(f"{'✓' if ok else '✗'} {job.get('name', key)} ({took:.0f}s)")
    if not ok:
        print("\n".join("    " + l for l in log.splitlines()))
sys.exit(1 if failed else 0)
PY

mkdir "$WORK/image"
cat > "$WORK/image/Dockerfile" <<'DOCKER'
FROM node:20-bookworm-slim AS node
FROM ubuntu:24.04
RUN apt-get update -qq && apt-get install -y -qq git jq curl xz-utils gawk python3-yaml procps ca-certificates bsdextrautils perl >/dev/null
COPY --from=node /usr/local /usr/local
RUN set -e; arch="$(uname -m)"; \
  case "$arch" in \
    x86_64) sum=6c881ab0698e4e6ea235245f22832860544f17ba386442fe7e9d629f8cbedf87 ;; \
    aarch64) sum=324a7e89de8fa2aed0d0c28f3dab59cf84c6d74264022c00c22af665ed1a09bb ;; \
  esac; \
  curl -fsSL -o /tmp/sc.tar.xz "https://github.com/koalaman/shellcheck/releases/download/v0.10.0/shellcheck-v0.10.0.linux.$arch.tar.xz"; \
  echo "$sum  /tmp/sc.tar.xz" | sha256sum -c -; \
  tar -xJf /tmp/sc.tar.xz -C /tmp; install -m 0755 /tmp/shellcheck-v0.10.0/shellcheck /usr/local/bin/shellcheck
RUN useradd -m runner
USER runner
DOCKER

echo "Preparing the image (cached after the first run)..."
docker build -q -t "$IMAGE" "$WORK/image" >/dev/null
echo "Running the CI on $(git -C "$REPO_ROOT" log -1 --format='%h %s' "$commit")"
echo ""
docker run --rm -e PYTHONUNBUFFERED=1 -v "$WORK/repo:/src:ro" -v "$WORK/run.py:/run.py:ro" "$IMAGE" python3 /run.py
