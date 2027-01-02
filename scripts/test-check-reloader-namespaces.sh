#!/usr/bin/env bash
# Fixture tests for scripts/check-reloader-namespaces.sh.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
guard="$root/scripts/check-reloader-namespaces.sh"
failed=0

# run_case <name> <want-exit> <reloader namespaces json list> <atuin-ns-yaml|none> <coder tf gate> <pocket tf gate>
run_case() {
  local name=$1 want=$2 list=$3 atuin=$4 coder_gate=$5 pocket_gate=$6 tmp got
  tmp=$(mktemp -d)
  mkdir -p "$tmp/argocd/platform/reloader" "$tmp/argocd/bootstrap" "$tmp/terraform"
  printf 'reloader:\n  reloader:\n    namespaces: %s\n' "$list" >"$tmp/argocd/platform/reloader/values.yaml"
  case $atuin in
    none) : >"$tmp/argocd/bootstrap/namespaces.yaml" ;;
    noprune) printf 'apiVersion: v1\nkind: Namespace\nmetadata:\n  name: atuin\n  annotations:\n    argocd.argoproj.io/sync-wave: "-1"\n' >"$tmp/argocd/bootstrap/namespaces.yaml" ;;
    ok) printf 'apiVersion: v1\nkind: Namespace\nmetadata:\n  name: atuin\n  annotations:\n    argocd.argoproj.io/sync-wave: "-1"\n    argocd.argoproj.io/sync-options: Prune=false,Delete=false\n' >"$tmp/argocd/bootstrap/namespaces.yaml" ;;
  esac
  printf 'resource "kubernetes_namespace_v1" "coder" {\n  count = %s ? 1 : 0\n}\n' "$coder_gate" >"$tmp/terraform/coder.tf"
  printf 'resource "kubernetes_namespace_v1" "pocket_id" {\n  count = %s ? 1 : 0\n}\n' "$pocket_gate" >"$tmp/terraform/pocket-id.tf"
  got=0
  bash "$guard" "$tmp" >/dev/null 2>&1 || got=$?
  rm -rf "$tmp"
  if [[ $got -eq $want ]]; then echo "ok: $name"; else echo "FAIL: $name (want exit $want, got $got)"; failed=1; fi
}

all='[homepage, platform-apps, atuin, coder, pocket-id]'
run_case all_guaranteed 0 "$all" ok 'var.argocd_enabled || var.coder_enabled' 'var.argocd_enabled'
run_case only_existing_two 0 '[homepage, platform-apps]' none 'var.coder_enabled' 'var.coder_enabled'
run_case atuin_not_in_git 1 "$all" none 'var.argocd_enabled || var.coder_enabled' 'var.argocd_enabled'
run_case atuin_without_prune_false 1 "$all" noprune 'var.argocd_enabled || var.coder_enabled' 'var.argocd_enabled'
run_case coder_gate_not_guaranteed 1 "$all" ok 'var.coder_enabled' 'var.argocd_enabled'
run_case pocket_gate_not_guaranteed 1 "$all" ok 'var.argocd_enabled || var.coder_enabled' 'var.pocket_id_enabled'
run_case unknown_namespace 1 '[homepage, platform-apps, mystery]' ok 'var.argocd_enabled' 'var.argocd_enabled'

exit "$failed"
