#!/usr/bin/env bash
# Every features.yaml row with secretsPath (helm or directory rows, #119;
# directory = a local chart like the litellm wrapper, ADR-047) must point at an
# existing directory under argocd/ -- Argo fails the whole Application on a missing path.
# Usage: check-secrets-path.sh [ROOT]   (default: repo root)
set -euo pipefail

root=${1:-$(cd "$(dirname "$0")/.." && pwd)}
cd "$root"
features=argocd/config/features.yaml
fail=0
violation() { echo "check-secrets-path: $1: $2" >&2; fail=1; }

# Parse first: a YAML error must fail the guard, not pass silently.
if ! rows=$(yq -r '.[] | select(has("secretsPath") or has("esoSecretsPath")) | [.name, .sourceKind, (.secretsPath // ""), (.esoSecretsPath // ""), (.valuesPath // ""), (.valueFile // "")] | @tsv' "$features" 2>&1); then
  violation "$features" "not parseable YAML: ${rows%%$'\n'*}"
  exit 1
fi

while IFS=$'\t' read -r name kind path eso_path vpath vfile; do
  [[ -n $name ]] || continue
  case $kind in
    helm | directory) ;;
    *) violation "$name" "secretsPath is only supported on sourceKind: helm or directory (got '$kind')" ;;
  esac
  # The ApplicationSet's directory branch renders $values/{{ .valuesPath }}/{{
  # .valueFile }} whenever a secrets path is set; a row without them would
  # break the whole templatePatch render (missingkey=error).
  if [[ $kind == directory && (-n $path || -n $eso_path) && (-z $vpath || -z $vfile) ]]; then
    violation "$name" "directory row with a secrets path must also set valuesPath and valueFile"
  fi
  for p in "$path" "$eso_path"; do
    [[ -n $p ]] || continue
    case $p in
      /* | *..*) violation "$name" "secrets path must be a relative path inside the repo: $p"; continue ;;
      argocd/*) ;;
      *) violation "$name" "secrets path must be under argocd/: $p"; continue ;;
    esac
    [[ -d $p ]] || violation "$name" "secrets path directory does not exist: $p"
  done
done <<<"$rows"

exit "$fail"
