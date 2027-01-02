#!/usr/bin/env bash
# A namespace listed in argocd/platform/reloader/values.yaml that does not exist fails the
# platform-reloader sync (AGENTS.md, ADR-015). Every listed namespace except the two
# long-standing ones must therefore be guaranteed to exist when Reloader syncs:
#   atuin             declared in argocd/bootstrap/namespaces.yaml with Prune=false,Delete=false
#   coder, pocket-id, vaultwarden, jellyfin  Terraform kubernetes_namespace_v1 gated on var.argocd_enabled
# Usage: check-reloader-namespaces.sh [ROOT]   (default: repo root)
set -euo pipefail

root=${1:-$(cd "$(dirname "$0")/.." && pwd)}
cd "$root"
fail=0
violation() { echo "check-reloader-namespaces: $1: $2" >&2; fail=1; }

declare -A tf=([coder]="terraform/coder.tf:coder" [pocket-id]="terraform/pocket-id.tf:pocket_id" [vaultwarden]="terraform/vaultwarden.tf:vaultwarden" [jellyfin]="terraform/jellyfin.tf:jellyfin")

mapfile -t namespaces < <(yq -r '.reloader.reloader.namespaces[]' argocd/platform/reloader/values.yaml)
# Values sit under the wrapper's dependency key (ADR-060); an empty list means the key moved.
(( ${#namespaces[@]} )) || violation values "reloader.reloader.namespaces is empty"
for ns in "${namespaces[@]}"; do
  case $ns in
    homepage | platform-apps) ;;
    atuin)
      f=argocd/bootstrap/namespaces.yaml
      if ! yq -e 'select(.kind == "Namespace" and .metadata.name == "atuin")' "$f" >/dev/null 2>&1; then
        violation "$ns" "not declared as a Namespace in $f"
      elif [[ $(yq -r 'select(.kind == "Namespace" and .metadata.name == "atuin") | .metadata.annotations["argocd.argoproj.io/sync-options"]' "$f") != *Prune=false* ]]; then
        violation "$ns" "$f must set sync-options Prune=false,Delete=false (root prunes)"
      fi
      ;;
    coder | pocket-id | vaultwarden | jellyfin)
      file=${tf[$ns]%%:*}; res=${tf[$ns]##*:}
      gate=$(awk -v r="resource \"kubernetes_namespace_v1\" \"$res\"" 'index($0, r) {f=1} f && /count[[:space:]]*=/ {print; exit}' "$file" 2>/dev/null || true)
      [[ $gate == *var.argocd_enabled* ]] || violation "$ns" "$file kubernetes_namespace_v1.$res is not gated on var.argocd_enabled (got: ${gate:-none})"
      ;;
    *) violation "$ns" "listed for Reloader but not known to exist; declare it (see this script) before listing it" ;;
  esac
done

exit "$fail"
