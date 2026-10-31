#!/usr/bin/env bash
# Offline ADR-026 chart/config guards. No secrets, no cluster.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"

chart=helm/charts/verdaccio
values=$chart/values.yaml
deploy=$chart/templates/deployment.yaml
cm=$chart/templates/configmap.yaml

need() {
  command -v "$1" >/dev/null 2>&1 || {
    echo "$1 is required on PATH" >&2
    exit 1
  }
}
need yq
need helm

# Store plugin env names must match verdaccio-s3 Secret keys (Decision 33).
config=$(yq -r '.config' "$values")
for key in AWS_S3_BUCKET AWS_DEFAULT_REGION AWS_S3_ENDPOINT AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY; do
  echo "$config" | grep -q "$key" || {
    echo "config.yaml is missing store key name $key" >&2
    exit 1
  }
done
grep -q 'AWS_S3_ENDPOINT' terraform/verdaccio.tf
grep -q 'AWS_DEFAULT_REGION' terraform/verdaccio.tf
grep -q 'AWS_S3_BUCKET' terraform/verdaccio.tf
grep -q 'AWS_ACCESS_KEY_ID' terraform/verdaccio.tf
grep -q 'AWS_SECRET_ACCESS_KEY' terraform/verdaccio.tf

# Never enable plugin debug logging (prints resolved secrets).
if grep -nE 'DEBUG|verdaccio:\*' "$deploy" "$values" "$cm" "$chart/templates/"*.yaml; then
  echo "pod env / chart must not set DEBUG" >&2
  exit 1
fi

helm lint "$chart"
rendered=$(helm template verdaccio "$chart")
echo "$rendered" | grep -q 'kind: ServiceAccount'
echo "$rendered" | grep -q 'name: verdaccio'
echo "$rendered" | grep -q 'name: wait-s3'
echo "$rendered" | grep -q -- '--endpoint-url'
echo "$rendered" | grep -q 'AWS_EC2_METADATA_DISABLED'
echo "$rendered" | grep -q 'addressing_style = path'
echo "$rendered" | grep -q 'secret.reloader.stakater.com/reload'
echo "$rendered" | grep -q 'configmap.reloader.stakater.com/reload'
echo "$rendered" | grep -q '/-/ping'
echo "$rendered" | grep -q 'type: Recreate'
if echo "$rendered" | grep -qE 'kind: (Role|ClusterRole|CustomResourceDefinition)'; then
  echo "chart must not emit RBAC or CRDs" >&2
  exit 1
fi
if echo "$rendered" | grep -q 'helm.sh/hook'; then
  echo "chart must not emit hooks" >&2
  exit 1
fi
kinds=$(echo "$rendered" | awk '/^kind:/{print $2}' | sort -u | tr '\n' ' ')
echo "$kinds" | grep -q 'ConfigMap' && echo "$kinds" | grep -q 'Deployment' && echo "$kinds" | grep -q 'ServiceAccount'
if echo "$kinds" | grep -qE 'Role|Job|Ingress|PersistentVolume'; then
  echo "unexpected kinds: $kinds" >&2
  exit 1
fi
names=$(echo "$rendered" | awk '/^metadata:/{m=1;next} m && /^  name:/{print $2; m=0}')
bad_names=$(echo "$names" | grep -vE '^verdaccio(-|$)' || true)
if [[ -n "$bad_names" ]]; then
  echo "unexpected object names: $bad_names" >&2
  exit 1
fi

# ApplicationSet entry + overlay keys.
yq -e '.[] | select(.name == "app-verdaccio" and .enabled == "false" and .sourcePath == "helm/charts/verdaccio" and .createNamespace == "false")' argocd/config/features.yaml >/dev/null
yq -e '.[] | select(.name == "app-verdaccio" and .enabled == "true")' argocd/config/features.k3d.yaml >/dev/null
prod_len=$(yq -r 'length' argocd/config/features.prod.yaml)
[[ "$prod_len" == "0" ]] || {
  echo "features.prod.yaml must stay [] in this PR" >&2
  exit 1
}

# Restore Job lives in the runbook, not in the chart (Jobs are immutable; do
# not sync a restore on every Argo reconcile).
test -f docs/runbooks/verdaccio-restore-job.yaml
grep -q 'EXPECTED_SECRET_SHA8' docs/runbooks/verdaccio-restore-job.yaml
grep -q 'verdaccio-backup/' docs/runbooks/verdaccio-restore-job.yaml

echo "ok"
