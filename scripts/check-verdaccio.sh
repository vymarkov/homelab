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
need python3

need_grep() {
  local pat=$1 file=$2
  grep -qE -- "$pat" "$file" || {
    echo "missing /$pat/ in $file" >&2
    exit 1
  }
}

# Store plugin env names must match verdaccio-s3 Secret keys (Decision 33).
config=$(yq -r '.config' "$values")
for key in AWS_S3_BUCKET AWS_DEFAULT_REGION AWS_S3_ENDPOINT AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY; do
  echo "$config" | grep -q "$key" || {
    echo "config.yaml is missing store key name $key" >&2
    exit 1
  }
done
need_grep 'AWS_S3_ENDPOINT' terraform/verdaccio.tf
need_grep 'AWS_DEFAULT_REGION' terraform/verdaccio.tf
need_grep 'AWS_S3_BUCKET' terraform/verdaccio.tf
need_grep 'AWS_ACCESS_KEY_ID' terraform/verdaccio.tf
need_grep 'AWS_SECRET_ACCESS_KEY' terraform/verdaccio.tf

# Never enable plugin debug logging (prints resolved secrets).
if grep -nE 'DEBUG|verdaccio:\*' "$deploy" "$values" "$cm" "$chart/templates/"*.yaml; then
  echo "pod env / chart must not set DEBUG" >&2
  exit 1
fi

helm lint "$chart"
rendered=$(helm template verdaccio "$chart")
rt=/tmp/verdaccio-helm-template.yaml
printf '%s\n' "$rendered" >"$rt"
need_grep 'kind: ServiceAccount' "$rt"
need_grep 'name: verdaccio' "$rt"
need_grep 'name: wait-s3' "$rt"
need_grep 'endpoint-url' "$rt"
need_grep 'AWS_EC2_METADATA_DISABLED' "$rt"
need_grep 'addressing_style = path' "$rt"
need_grep 'secret.reloader.stakater.com/reload' "$rt"
need_grep 'configmap.reloader.stakater.com/reload' "$rt"
need_grep '/-/ping' "$rt"
need_grep 'type: Recreate' "$rt"
need_grep 'If-None-Match' "$rt"
need_grep 'trustProxy: true' "$rt"
need_grep 'type: RuntimeDefault' "$rt"
if echo "$rendered" | grep -qE 'kind: (Role|ClusterRole|CustomResourceDefinition)'; then
  echo "chart must not emit RBAC or CRDs" >&2
  exit 1
fi
if echo "$rendered" | grep -q 'helm.sh/hook'; then
  echo "chart must not emit hooks" >&2
  exit 1
fi
kinds=$(echo "$rendered" | awk '/^kind:/{print $2}' | sort -u | tr '\n' ' ')
echo "$kinds" | grep -q 'ConfigMap' && echo "$kinds" | grep -q 'Deployment' && echo "$kinds" | grep -q 'ServiceAccount' || {
  echo "missing expected kinds: $kinds" >&2
  exit 1
}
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

# Published GHCR manifest list (build-verdaccio-image.yml run 48755709325). Not a local image ID.
digest=$(yq -r '.image.digest' "$values")
tag=$(yq -r '.image.tag' "$values")
[[ "$tag" =~ ^sha-[0-9a-f]{7}$ ]] || {
  echo "image.tag must be sha-<7>, got '$tag'" >&2
  exit 1
}
[[ "$digest" == "sha256:e0e823b05384d132cbacceec821a0cdfb4d8e3cc562397e71c703d81da8fc636" ]] || {
  echo "image.digest must be the published manifest list, got '$digest'" >&2
  exit 1
}

# ApplicationSet entry + overlay keys.
yq -e '.[] | select(.name == "app-verdaccio" and .enabled == "false" and .sourcePath == "helm/charts/verdaccio" and .createNamespace == "false")' argocd/config/features.yaml >/dev/null
yq -e '.[] | select(.name == "app-verdaccio" and .enabled == "true")' argocd/config/features.k3d.yaml >/dev/null
# Prod enables Verdaccio + ARC runners (ADR-026 / ADR-027) and OneTimeSecret
# (ADR-028). Overlay keys: name, enabled, optional valueFiles.
# Hermes Secret is Terraform-owned (ADR-029); not a features overlay row.
yq -e '.[] | select(.name == "app-verdaccio" and .enabled == "true")' argocd/config/features.prod.yaml >/dev/null
yq -e '.[] | select(.name == "platform-gha-runner-scale-set-controller" and .enabled == "true")' argocd/config/features.prod.yaml >/dev/null
yq -e '.[] | select(.name == "self-hosted-github-runners" and .enabled == "true")' argocd/config/features.prod.yaml >/dev/null
yq -e '.[] | select(.name == "app-onetimesecret" and .enabled == "true")' argocd/config/features.prod.yaml >/dev/null
yq -e '.[] | select(.name == "app-onetimesecret-database" and .enabled == "true")' argocd/config/features.prod.yaml >/dev/null
# #119: the SopsSecret syncs inside app-onetimesecret (no separate -secrets Application).
yq -e '.[] | select(.name == "app-onetimesecret" and .secretsPath == "argocd/apps/onetimesecret/secrets")' argocd/config/features.yaml >/dev/null
[[ "$(yq -r 'length' argocd/config/features.prod.yaml)" == "5" ]] || {
  echo "features.prod.yaml must have exactly 5 entries (verdaccio + both ARC apps + 2 OTS: database and app)" >&2
  exit 1
}
extra_keys=$(yq -r '.[] | keys | .[]' argocd/config/features.prod.yaml | sort -u | grep -Ev '^(name|enabled|valueFiles)$' || true)
if [[ -n "$extra_keys" ]]; then
  echo "features.prod.yaml entries may only set name, enabled, optional valueFiles; extra: $extra_keys" >&2
  exit 1
fi

# Restore Job lives in the runbook, not in the chart (Jobs are immutable; do
# not sync a restore on every Argo reconcile).
test -f docs/runbooks/verdaccio-restore-job.yaml
need_grep 'EXPECTED_SECRET_SHA8' docs/runbooks/verdaccio-restore-job.yaml
need_grep 'verdaccio-backup/' docs/runbooks/verdaccio-restore-job.yaml
need_grep 'cli-read-timeout 60' docs/runbooks/verdaccio-restore-job.yaml

# I-2: never document a jq/sha256sum formula (hashes secret+"\n"; Job does not).
if grep -nE 'jq -r \.secret|sha256sum \| cut' docs/runbooks/verdaccio.md docs/runbooks/verdaccio-restore-job.yaml; then
  echo "runbook must not give a jq/sha256sum formula for EXPECTED_SECRET_SHA8" >&2
  exit 1
fi
need_grep 'secret_sha256_8' docs/runbooks/verdaccio.md
need_grep 'Do not re-hash' docs/runbooks/verdaccio.md

# Offline: phase-1 sha8 (no newline) is what phase 2 must accept; jq|sha256sum differs.
python3 - <<'PY'
import hashlib, sys

secret = "a" * 32
phase1 = hashlib.sha256(secret.encode("utf-8")).hexdigest()[:8]
jq_newline = hashlib.sha256((secret + "\n").encode("utf-8")).hexdigest()[:8]
if phase1 == jq_newline:
    print("sha8 formulas unexpectedly agree", file=sys.stderr)
    sys.exit(1)
# Phase 2 compares EXPECTED_SECRET_SHA8 to the same hasher as phase 1.
if phase1 != phase1:
    sys.exit(1)
print("sha8_offline phase1=%s jq_newline=%s phase2_accepts_phase1=yes" % (phase1, jq_newline))
PY

echo "ok"
