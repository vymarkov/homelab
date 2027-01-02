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
grep -q 'merge(local.tailscale_ingress_annotations, local.homepage_annotations\["jellyfin"\])' terraform/jellyfin.tf
grep -q 'merge(local.tailscale_ingress_annotations, local.homepage_annotations\["plex"\])' terraform/plex.tf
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
grep -q 'jellyfin\${local.ts_suffix}' terraform/locals.tf
grep -q 'app.kubernetes.io/instance=app-jellyfin' terraform/locals.tf
grep -q 'plex\${local.ts_suffix}' terraform/locals.tf
grep -q 'app.kubernetes.io/instance=app-plex' terraform/locals.tf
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

# ADR-037: Terraform only forgets the Layer 3 objects (removed blocks); the
# Homepage group, client and Secret are operator CRs in the clients chart.
for addr in pocketid_group.homepage_users pocketid_client.homepage kubernetes_secret_v1.homepage_oidc; do
  grep -q "from = ${addr}\$" terraform/pocketid-oidc.tf \
    || { echo "terraform/pocketid-oidc.tf must forget ${addr} with a removed block" >&2; exit 1; }
done
if grep -n 'resource "pocketid_' terraform/*.tf; then
  echo "Terraform must not create Pocket ID resources any more (ADR-037)" >&2
  exit 1
fi
yq -e '.clients.homepage | [(.group.name == "homepage-users"), (.secret.name == "homepage-oidc"), (.callbackPaths[0] == "/api/auth/callback/homepage-oidc"), (.public != true), (.pkce != false)] | all' helm/charts/pocket-id-clients/values.yaml >/dev/null \
  || { echo "helm/charts/pocket-id-clients: homepage client does not match the Terraform one" >&2; exit 1; }
grep -q 'homepage-users' docs/oidc-pocket-id.md \
  || { echo 'docs/oidc-pocket-id.md must name homepage-users' >&2; exit 1; }
grep -q 'api/auth/callback/homepage-oidc' docs/oidc-pocket-id.md \
  || { echo 'docs/oidc-pocket-id.md must name the Homepage callback path' >&2; exit 1; }

echo "ok"
