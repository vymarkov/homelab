#!/usr/bin/env bash
# Offline ADR-018 rollout guards. No secrets, no cluster. Needs yq.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"
features=argocd/config/features.yaml
values=argocd/apps/backstage/values.yaml
role_secret=argocd/backstage/sopssecret-postgresql-backstage-role.enc.yaml

enabled() {
  yq -e ".[] | select(.name == \"$1\") | .enabled == \"true\"" "$features" >/dev/null 2>&1
}

# Every SopsSecret value is encrypted.
for f in argocd/apps/backstage/secrets/*.enc.yaml argocd/backstage/*.enc.yaml; do
  [[ -f "$f" ]] || continue
  if yq -r '.spec.secretTemplates[].stringData[]' "$f" | grep -v '^ENC\[AES256_GCM' | grep -q .; then
    echo "$f has a plaintext value" >&2
    exit 1
  fi
done

# Decision 4 / 1a: the CNPG role and its SopsSecret exist together or not at all.
role=$(yq -r '[.cluster.roles[] | select(.name == "backstage")] | length' argocd/platform/cnpg-cluster/values.yaml)
if [[ "$role" == "1" ]]; then
  test -f "$role_secret" || { echo "CNPG role backstage without $role_secret" >&2; exit 1; }
  enabled app-backstage-db-role || { echo "CNPG role backstage without enabled app-backstage-db-role" >&2; exit 1; }
  yq -e '.cluster.roles[] | select(.name == "backstage" and .createdb == true and .connectionLimit == 40)' argocd/platform/cnpg-cluster/values.yaml >/dev/null
elif [[ -f "$role_secret" ]]; then
  echo "$role_secret without CNPG role backstage" >&2
  exit 1
fi

# Enabled app: role present and a real image tag.
if enabled app-backstage; then
  [[ "$role" == "1" ]] || { echo "app-backstage enabled without CNPG role backstage" >&2; exit 1; }
  enabled app-backstage-secrets || { echo "app-backstage enabled without app-backstage-secrets" >&2; exit 1; }
  tag=$(yq -r '.backstage.image.tag' "$values")
  [[ "$tag" =~ ^sha-[0-9a-f]{7}$ ]] || { echo "app-backstage enabled with image tag '$tag'" >&2; exit 1; }
fi

# Service name the TF Ingress points at.
yq -e '.fullnameOverride == "backstage"' "$values" >/dev/null
grep -q 'backstage_service   = "backstage"' terraform/backstage.tf

echo "ok"
