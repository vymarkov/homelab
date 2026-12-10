#!/usr/bin/env bash
# Fixture tests for scripts/check-secrets-path.sh.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
guard="$root/scripts/check-secrets-path.sh"
failed=0

# run_case <name> <expected-exit> <features.yaml content> [dir-to-create ...]
run_case() {
  local name=$1 want=$2 content=$3 tmp got d
  shift 3
  tmp=$(mktemp -d)
  mkdir -p "$tmp/argocd/config"
  printf '%s\n' "$content" >"$tmp/argocd/config/features.yaml"
  for d in "$@"; do mkdir -p "$tmp/$d"; done
  got=0
  bash "$guard" "$tmp" >/dev/null 2>&1 || got=$?
  rm -rf "$tmp"
  if [[ $got -eq $want ]]; then echo "ok: $name"; else echo "FAIL: $name (want exit $want, got $got)"; failed=1; fi
}

row() { printf -- '- name: app-x\n  enabled: "true"\n  sourceKind: helm\n%s\n' "$1"; }

run_case dir_exists 0 "$(row '  secretsPath: argocd/apps/x/secrets')" argocd/apps/x/secrets
run_case dir_missing 1 "$(row '  secretsPath: argocd/apps/x/secrets')"
run_case no_secrets_path 0 "$(row '  valuesPath: argocd/apps/x')"
run_case outside_argocd 1 "$(row '  secretsPath: ../etc')" ../etc
run_case absolute_path 1 "$(row '  secretsPath: /etc')"
run_case directory_kind_not_allowed 1 $'- name: app-y\n  enabled: "true"\n  sourceKind: directory\n  sourcePath: argocd/y\n  secretsPath: argocd/y/secrets' argocd/y/secrets
run_case unparseable 1 'x: [unclosed'

exit "$failed"
