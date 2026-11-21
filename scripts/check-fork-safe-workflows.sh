#!/usr/bin/env bash
# A fork must be able to run every workflow: no owner literal, no hard-wired
# self-hosted label (use vars.RUNNER_LABEL), and k3d-runner jobs only behind a
# vars.ENABLE_* flag (spec 2026-11-21-fork-safe-workflows-design.md).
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

  while IFS=$'\t' read -r job runs_on cond; do
    [[ $runs_on == *gha-runners* ]] &&
      violation "$f" "job '$job' hard-codes gha-runners (use vars.RUNNER_LABEL)"
    if [[ $runs_on == *k3d-runner* && $cond != *vars.ENABLE_* ]]; then
      violation "$f" "job '$job' uses k3d-runner without a vars.ENABLE_* condition"
    fi
  done < <(yq -r '.jobs | to_entries[] | [.key, (.value["runs-on"] | tostring), (.value["if"] // "" | tostring)] | @tsv' "$f")
done

exit "$fail"
