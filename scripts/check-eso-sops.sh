#!/usr/bin/env bash
# ADR-052: public-module contract for ESO + eso-sops-provider. Offline.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"
fail() { echo "check-eso-sops: $*" >&2; exit 1; }

grep -q 'version *= *"3.0.0"' terraform/external-secrets.tf || fail "ESO chart pin must be 3.0.0"
[[ $(yq -r '.dependencies[0] | .repository + " " + .version' helm/charts/eso-sops-provider/Chart.yaml) == "oci://ghcr.io/vymarkov/charts 0.1.2" ]] || fail "provider chart pin must be 0.1.2 (helm/charts/eso-sops-provider)"
grep -q 'eso_sops_provider_image_tag *= *"v0.1.2"' terraform/eso-sops-provider.tf || fail "provider image pin must be v0.1.2"
grep -q 'eso_sops_additional_ca_pems' terraform/variables.tf || fail "CA rotation needs eso_sops_additional_ca_pems"
grep -q 'eso_sops_ca_cert_pem' terraform/variables.tf || fail "CA rotation needs eso_sops_ca_cert_pem"
grep -q 'httpPlain = false' terraform/eso-sops-provider.tf || fail "httpPlain must stay false"
grep -A20 'resource "helm_release" "eso_sops_provider"' terraform/eso-sops-provider.tf | grep -q 'wait *= *false' || fail "provider Helm wait must be false so first apply can create ClusterGitRepository"
grep -q 'eso-sops-provider-system' docs/best-practices/terraform-k8s.md || fail "namespace exception missing"
grep -q 'https://example.invalid/secrets.git' argocd/bootstrap/eso-sops/clustergitrepository.yaml || fail "ClusterGitRepository must use the placeholder URL"
grep -q 'external_secrets_enabled *= *true' examples/complete/main.tf || fail "examples/complete must enable ESO"
grep -q 'eso_sops_provider_enabled *= *true' examples/complete/main.tf || fail "examples/complete must enable eso-sops-provider"
grep -q 'sops_secrets_operator_enabled *= *false' examples/complete/main.tf || fail "examples/complete must leave sops-secrets-operator off"
if grep -q 'sops_secrets_operator_enabled *= *false' examples/complete/main.tf; then
  grep -q 'eso_sops_cutover *= *false' examples/complete/main.tf || fail "examples/complete has the operator off, so it must set eso_sops_cutover = false"
fi
grep -qF 'secretsBackend = local.eso_sops_gitops_enabled ? "eso" : "sops"' terraform/argocd.tf || fail "secretsBackend must follow the two ESO flags, not the cutover flag"
grep -qF 'esoSopsCutover = var.eso_sops_cutover ? "true" : "false"' terraform/argocd.tf || fail "esoSopsCutover must follow eso_sops_cutover"
grep -qF 'local.eso_sops_gitops_enabled ? "${local.argocd_root_source_path_base}-eso"' terraform/argocd.tf || fail "root *-eso path must follow the two ESO flags, not cutover"
grep -qF '$eso := eq .values.secretsBackend "eso"' argocd/bootstrap/applicationset.yaml || fail "ApplicationSet must switch paths on secretsBackend=eso"
grep -qF '$cutover := and $eso $cutoverFlag' argocd/bootstrap/applicationset.yaml || fail "ApplicationSet must keep the orphan prune behind esoSopsCutover"
grep -q 'secrets_repo_path *= *"examples/complete/secrets"' examples/complete/main.tf || fail "examples/complete must read dummy secrets from examples/complete/secrets"
grep -q 'allowOwnNamespace: true' argocd/bootstrap/eso-sops/clustergitrepository.yaml || fail "allowOwnNamespace must be true"

if grep -RInE 'https://[^[:space:]]+\.ts\.net' --include='*.tf' --include='*.yaml' --include='*.md' \
  terraform/eso-sops-provider.tf terraform/external-secrets.tf terraform/argocd.tf \
  argocd/bootstrap/eso-sops argocd/bootstrap-eso argocd/apps/homepage-eso \
  docs/rollouts/ADR-052-eso-sops-provider.md docs/runbooks/eso-sops-provider.md \
  >/dev/null 2>&1; then
  fail "public ADR-052 files must not name a private Git host"
fi

for f in \
  argocd/apps/atuin/externalsecrets/externalsecret-atuin-db.yaml \
  argocd/apps/homepage-eso/externalsecret-homepage-auth.yaml \
  argocd/apps/homepage-eso/externalsecret-homepage-mcp.yaml \
  argocd/atuin/eso/externalsecret-postgresql-atuin-role.yaml \
  argocd/postgresql/eso/externalsecret-postgresql-app.yaml
do
  [[ -f $f ]] || fail "missing $f"
done

yq -e '.spec.target.template.type == "kubernetes.io/basic-auth"' argocd/atuin/eso/externalsecret-postgresql-atuin-role.yaml >/dev/null \
  || fail "CNPG role ExternalSecret must set basic-auth type"
yq -e '.spec.refreshInterval == "1h"' argocd/apps/atuin/externalsecrets/externalsecret-atuin-db.yaml >/dev/null \
  || fail "ExternalSecret refreshInterval must be 1h after release N+1"

for f in configmap.yaml deployment.yaml rbac.yaml service.yaml serviceaccount.yaml; do
  cmp -s "argocd/apps/homepage/$f" "argocd/apps/homepage-eso/$f" || fail "homepage-eso/$f drifted from parent"
done
for app in atuin pocket-id vaultwarden forgejo coder onetimesecret litellm; do
  cmp -s "argocd/$app/postgresql-database.yaml" "argocd/$app/eso/postgresql-database.yaml" \
    || fail "$app/eso/postgresql-database.yaml drifted from parent"
done
cmp -s argocd/postgresql/scheduled-backup.yaml argocd/postgresql/eso/scheduled-backup.yaml \
  || fail "postgresql/eso/scheduled-backup.yaml drifted from parent"

bash "$root/scripts/check-dummy-secrets.sh"

echo "check-eso-sops: ok"
