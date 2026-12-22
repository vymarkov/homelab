#!/usr/bin/env bash
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"

grep -q 'homepage_annotations\["pocket-id"\]' terraform/pocket-id.tf
grep -q 'merge(local.tailscale_ingress_annotations, local.homepage_annotations\["pocket-id"\])' terraform/pocket-id.tf
grep -q 'homepage_annotations\["coder"\]' terraform/coder.tf
grep -q 'merge(local.tailscale_ingress_annotations, local.homepage_annotations\["coder"\])' terraform/coder.tf
grep -q 'homepage_annotations\["argocd"\]' terraform/argocd.tf
grep -q 'merge(local.tailscale_ingress_annotations, local.homepage_annotations\["argocd"\])' terraform/argocd.tf
grep -q 'merge(local.tailscale_ingress_annotations, local.homepage_annotations\["backstage"\])' terraform/backstage.tf
grep -q 'merge(local.tailscale_ingress_annotations, local.homepage_annotations\["verdaccio"\])' terraform/verdaccio.tf
grep -q 'merge(local.tailscale_ingress_annotations, local.homepage_annotations\["vaultwarden"\])' terraform/vaultwarden.tf
grep -q 'merge(local.tailscale_ingress_annotations, local.homepage_annotations\["forgejo"\])' terraform/forgejo.tf
grep -q 'merge(local.tailscale_ingress_annotations, local.homepage_annotations\["litellm"\])' terraform/litellm.tf
grep -q 'gethomepage.dev/pod-selector' terraform/locals.tf
grep -q 'app.kubernetes.io/instance=platform-pocket-id' terraform/locals.tf
grep -q 'app.kubernetes.io/instance=platform-coder' terraform/locals.tf
grep -q 'app.kubernetes.io/name=argocd-server' terraform/locals.tf
grep -q 'app.kubernetes.io/instance=app-backstage' terraform/locals.tf
grep -q 'pocket-id\${local.ts_suffix}' terraform/locals.tf
grep -q 'coder\${local.ts_suffix}' terraform/locals.tf
grep -q 'argocd\${local.ts_suffix}' terraform/locals.tf
grep -q 'backstage\${local.ts_suffix}' terraform/locals.tf
grep -q 'verdaccio\${local.ts_suffix}' terraform/locals.tf
grep -q 'app.kubernetes.io/name=verdaccio' terraform/locals.tf
grep -q 'vaultwarden\${local.ts_suffix}' terraform/locals.tf
grep -q 'app.kubernetes.io/instance=app-vaultwarden' terraform/locals.tf
grep -q 'forgejo\${local.ts_suffix}' terraform/locals.tf
grep -q 'app.kubernetes.io/instance=app-forgejo' terraform/locals.tf
grep -q 'litellm\${local.ts_suffix}' terraform/locals.tf
grep -q 'app.kubernetes.io/instance=app-litellm' terraform/locals.tf

for f in terraform/pocket-id.tf terraform/coder.tf terraform/argocd.tf terraform/backstage.tf terraform/verdaccio.tf; do
  if awk '/resource "kubernetes_ingress_v1"/,/^}/' "$f" | grep -q 'ignore_changes'; then
    echo "Ingress resources must not ignore annotation drift ($f)" >&2
    exit 1
  fi
done

if grep -n 'gethomepage.dev' terraform/atuin.tf terraform/linkding.tf; then
  echo "homepage annotations leaked onto an Ingress this ADR does not list" >&2
  exit 1
fi

if grep -n 'homepage_enabled' terraform/variables.tf terraform/homepage.tf \
  terraform/pocketid-oidc.tf examples/complete/variables.tf examples/complete/main.tf \
  examples/disaster-recovery/variables.tf examples/disaster-recovery/main.tf; then
  echo "homepage_enabled was removed; Homepage is always deployed" >&2
  exit 1
fi

grep -q 'resource "kubernetes_namespace_v1" "homepage"' terraform/homepage.tf
grep -q 'name      = "homepage-public"' terraform/homepage.tf
grep -q 'HOMEPAGE_OIDC_ISSUER  = local.pocket_id_app_url' terraform/homepage.tf
grep -q 'HOMEPAGE_ALLOWED_HOST' terraform/homepage.tf
grep -q 'output "homepage_url"' terraform/homepage.tf
grep -q 'value       = local.homepage_url' terraform/homepage.tf
# Always-on: no count on namespace and homepage-public (moved blocks ok).
# Ingress MAY use count when gated on var.tailscale_operator_enabled.
if awk '/^resource "kubernetes_namespace_v1" "homepage"/,/^}/' terraform/homepage.tf | grep -q 'count'; then
  echo "homepage namespace must not use count" >&2
  exit 1
fi
if awk '/^resource "kubernetes_config_map_v1" "homepage_public"/,/^}/' terraform/homepage.tf | grep -q 'count'; then
  echo "homepage-public ConfigMap must not use count" >&2
  exit 1
fi
awk '/^resource "kubernetes_ingress_v1" "homepage_tailscale"/,/^}/' terraform/homepage.tf \
  | grep -q 'count = var.tailscale_operator_enabled' \
  || { echo "homepage Ingress count must be gated on var.tailscale_operator_enabled" >&2; exit 1; }
if grep -n 'HOMEPAGE_ALLOWED_HOSTS' terraform/homepage.tf; then
  echo "pod IP expansion belongs on the Deployment, not the ConfigMap" >&2
  exit 1
fi
if grep -n 'gethomepage.dev' terraform/homepage.tf; then
  echo "homepage ingress must not be a discovered tile" >&2
  exit 1
fi

grep -q 'resource "pocketid_group" "homepage_users"' terraform/pocketid-oidc.tf
grep -q 'name          = "homepage-users"' terraform/pocketid-oidc.tf
grep -q 'resource "pocketid_client" "homepage"' terraform/pocketid-oidc.tf
grep -q 'client_id    = "homepage"' terraform/pocketid-oidc.tf
awk '/resource "pocketid_client" "homepage"/,/^}/' terraform/pocketid-oidc.tf | grep -q 'pkce_enabled = true'
awk '/resource "pocketid_client" "homepage"/,/^}/' terraform/pocketid-oidc.tf | grep -q 'is_public    = false'
grep -q 'api/auth/callback/homepage-oidc' terraform/pocketid-oidc.tf
grep -q 'resource "kubernetes_secret_v1" "homepage_oidc"' terraform/pocketid-oidc.tf
grep -q 'count = var.pocketid_oidc_enabled ? 1 : 0' terraform/pocketid-oidc.tf
# Homepage OIDC trio must not reintroduce homepage_enabled (covered above); assert group count shape.
awk '/resource "pocketid_group" "homepage_users"/,/^}/' terraform/pocketid-oidc.tf | grep -q 'count = var.pocketid_oidc_enabled ? 1 : 0'
awk '/resource "kubernetes_secret_v1" "homepage_oidc"/,/^}/' terraform/pocketid-oidc.tf | grep -q 'count = var.pocketid_oidc_enabled ? 1 : 0'
grep -q 'homepage-users' docs/oidc-pocket-id.md
grep -q 'api/auth/callback/homepage-oidc' docs/oidc-pocket-id.md

echo "ok"
