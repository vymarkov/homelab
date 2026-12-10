#!/usr/bin/env bash
# A fork must be able to run every workflow: no owner literal, no hard-wired
# self-hosted label (use vars.RUNNER_LABEL), and k3d-runner jobs only behind a
# vars.ENABLE_* == 'true' condition (spec 2026-11-21-fork-safe-workflows-design.md).
# Usage: check-fork-safe-workflows.sh [ROOT]   (default: repo root)
set -euo pipefail

root=${1:-$(cd "$(dirname "$0")/.." && pwd)}
cd "$root"
fail=0
violation() { echo "check-fork-safe-workflows: $1: $2" >&2; fail=1; }

shopt -s nullglob
files=(.github/workflows/*.yml .github/workflows/*.yaml)

for f in "${files[@]}"; do
  grep -q 'vymarkov' "$f" && violation "$f" "owner literal 'vymarkov'"

  # Parse first: a YAML error must fail the guard, not pass silently.
  if ! json=$(yq -o=json '.' "$f" 2>&1); then
    violation "$f" "not parseable YAML: ${json%%$'\n'*}"
    continue
  fi

  problems=$(printf '%s' "$json" | python3 -I -c '
import json, re, sys
doc = json.load(sys.stdin)
jobs = doc.get("jobs") if isinstance(doc, dict) else None
for name, job in (jobs or {}).items():
    if not isinstance(job, dict):
        continue
    # runs-on may be a string, list or {group, labels}; a matrix can carry the label.
    where = json.dumps([job.get("runs-on"), job.get("strategy")])
    cond = str(job.get("if", ""))
    if "gha-runners" in where:
        print(f"job {name!r} hard-codes gha-runners (use vars.RUNNER_LABEL)")
    if "k3d-runner" in where and not re.search(r"vars\.ENABLE_[A-Z_]+\s*==\s*.true.", cond):
        print(f"job {name!r} uses k3d-runner without a vars.ENABLE_* == true condition")
')
  while IFS= read -r line; do
    [[ -n $line ]] && violation "$f" "$line"
  done <<<"$problems"
done

exit "$fail"
