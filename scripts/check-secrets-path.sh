#!/usr/bin/env bash
# Every features.yaml row with secretsPath (helm rows only, #119) must point at an
# existing directory under argocd/ -- Argo fails the whole Application on a missing path.
# Usage: check-secrets-path.sh [ROOT]   (default: repo root)
set -euo pipefail

root=${1:-$(cd "$(dirname "$0")/.." && pwd)}
cd "$root"
features=argocd/config/features.yaml
fail=0
violation() { echo "check-secrets-path: $1: $2" >&2; fail=1; }

# Parse first: a YAML error must fail the guard, not pass silently.
if ! rows=$(yq -r '.[] | select(has("secretsPath")) | [.name, .sourceKind, .secretsPath] | @tsv' "$features" 2>&1); then
  violation "$features" "not parseable YAML: ${rows%%$'\n'*}"
  exit 1
fi

while IFS=$'\t' read -r name kind path; do
  [[ -n $name ]] || continue
  [[ $kind == helm ]] || violation "$name" "secretsPath is only supported on sourceKind: helm (got '$kind')"
  case $path in
    /* | *..*) violation "$name" "secretsPath must be a relative path inside the repo: $path"; continue ;;
    argocd/*) ;;
    *) violation "$name" "secretsPath must be under argocd/: $path"; continue ;;
  esac
  [[ -d $path ]] || violation "$name" "secretsPath directory does not exist: $path"
done <<<"$rows"

exit "$fail"
