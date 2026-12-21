#!/usr/bin/env bash
# Fixture tests for scripts/check-fork-safe-workflows.sh.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
guard="$root/scripts/check-fork-safe-workflows.sh"
failed=0

# Each case runs the guard against a mktemp dir. A mise shim there cannot pick
# a tool version (no mise.toml above it), so run the guard through `mise exec`
# from the repo root, where the pinned yq resolves.
guard_cmd=(bash "$guard")
if command -v mise >/dev/null 2>&1 && (cd "$root" && mise exec -- true) >/dev/null 2>&1; then
  guard_cmd=(mise exec -- bash "$guard")
fi

# run_case <name> <expected-exit> <workflow-yaml>
run_case() {
  local name=$1 want=$2 content=$3 tmp got
  tmp=$(mktemp -d)
  mkdir -p "$tmp/.github/workflows"
  printf '%s\n' "$content" >"$tmp/.github/workflows/w.yml"
  got=0
  (cd "$root" && "${guard_cmd[@]}" "$tmp") >/dev/null 2>&1 || got=$?
  rm -rf "$tmp"
  if [[ $got -eq $want ]]; then
    echo "ok: $name"
  else
    echo "FAIL: $name (want exit $want, got $got)"
    failed=1
  fi
}

job() { printf 'name: w\non: push\njobs:\n  j:\n%s\n    steps:\n      - run: echo hi\n' "$1"; }

run_case hosted_job 0 "$(job '    runs-on: ubuntu-24.04')"
run_case bare_gha_runners 1 "$(job '    runs-on: gha-runners')"
run_case gha_runners_in_expression 1 "$(job "    runs-on: \${{ github.ref == 'x' && 'gha-runners' || 'ubuntu-24.04' }}")"
run_case runner_label_variable 0 "$(job "    runs-on: \${{ vars.RUNNER_LABEL || 'ubuntu-24.04' }}")"
run_case k3d_without_if 1 "$(job '    runs-on: k3d-runner')"
run_case k3d_with_enable_flag 0 "$(job $'    if: vars.ENABLE_DR_TEST == \'true\'\n    runs-on: k3d-runner')"
run_case k3d_with_other_if 1 "$(job $'    if: github.event_name == \'push\'\n    runs-on: k3d-runner')"
run_case owner_literal_in_comment 1 "# image ghcr.io/vymarkov/x
$(job '    runs-on: ubuntu-24.04')"
run_case map_form_runs_on 1 "$(job $'    runs-on:\n      group: g\n      labels: [k3d-runner]')"
run_case multiline_if_with_flag 0 "$(job $'    if: |\n      vars.ENABLE_DR_TEST == \'true\' &&\n      github.event_name == \'push\'\n    runs-on: k3d-runner')"
run_case matrix_carries_gha_runners 1 "$(job $'    strategy:\n      matrix:\n        runner: [gha-runners]\n    runs-on: ${{ matrix.runner }}')"
run_case inverted_flag 1 "$(job $'    if: vars.ENABLE_X != \'true\'\n    runs-on: k3d-runner')"
run_case malformed_yaml 1 'jobs: [unclosed'

exit "$failed"
