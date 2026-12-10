#!/usr/bin/env bash
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"
dir=argocd/apps/homepage

test -f "$dir/deployment.yaml"
img=$(yq -r 'select(.kind == "Deployment") | .spec.template.spec.containers[0].image' "$dir/deployment.yaml")
test "$img" = "ghcr.io/gethomepage/homepage:v2.4.0"
replicas=$(yq -r 'select(.kind == "Deployment") | .spec.replicas' "$dir/deployment.yaml")
test "$replicas" = "1"

if grep -n 'kubernetes.io/service-account-token\|secrets:' "$dir/serviceaccount.yaml" "$dir/rbac.yaml"; then
  echo "static service-account token is not used on Kubernetes 1.33" >&2
  exit 1
fi

# Inline env values may only be the non-secret settings.
names=$(yq -r 'select(.kind == "Deployment") | .spec.template.spec.containers[0].env[] | select(.value != null) | .name' "$dir/deployment.yaml")
printf '%s\n' "$names" | grep -qx 'HOMEPAGE_ALLOWED_HOSTS'
printf '%s\n' "$names" | grep -qx 'HOMEPAGE_AUTH_ENABLED'
printf '%s\n' "$names" | grep -qx 'HOMEPAGE_OIDC_AUTO_LOGIN'
if printf '%s\n' "$names" | grep -qx 'HOMEPAGE_AUTH_SECRET'; then
  echo "HOMEPAGE_AUTH_SECRET is an inline env value" >&2
  exit 1
fi
if printf '%s\n' "$names" | grep -q 'OIDC_CLIENT\|AUTH_PASSWORD\|OIDC_SCOPE'; then
  echo "OIDC client material, a password, or an explicit scope is an inline env value" >&2
  exit 1
fi

hosts=$(yq -r 'select(.kind == "Deployment") | .spec.template.spec.containers[0].env[] | select(.name == "HOMEPAGE_ALLOWED_HOSTS") | .value' "$dir/deployment.yaml")
test "$hosts" = '$(HOMEPAGE_ALLOWED_HOST),$(MY_POD_IP):3000'

yq -e 'select(.kind == "Deployment") | .spec.template.spec.containers[0].env[] | select(.name == "HOMEPAGE_AUTH_SECRET") | .valueFrom.secretKeyRef.name == "homepage-auth"' "$dir/deployment.yaml" >/dev/null
yq -e 'select(.kind == "Deployment") | .spec.template.spec.containers[0].env[] | select(.name == "HOMEPAGE_OIDC_CLIENT_SECRET") | .valueFrom.secretKeyRef.name == "homepage-oidc"' "$dir/deployment.yaml" >/dev/null
yq -e 'select(.kind == "Deployment") | .spec.template.spec.containers[0].env[] | select(.name == "HOMEPAGE_OIDC_CLIENT_SECRET") | .valueFrom.secretKeyRef.optional == true' "$dir/deployment.yaml" >/dev/null
yq -e 'select(.kind == "Deployment") | .spec.template.spec.containers[0].env[] | select(.name == "HOMEPAGE_OIDC_CLIENT_ID") | .valueFrom.secretKeyRef.key == "client_id"' "$dir/deployment.yaml" >/dev/null
yq -e 'select(.kind == "Deployment") | .spec.template.spec.containers[0].env[] | select(.name == "HOMEPAGE_OIDC_CLIENT_ID") | .valueFrom.secretKeyRef.optional == true' "$dir/deployment.yaml" >/dev/null
yq -e 'select(.kind == "Deployment") | .spec.template.spec.serviceAccountName == "homepage"' "$dir/deployment.yaml" >/dev/null
yq -e 'select(.kind == "Deployment") | .metadata.annotations["secret.reloader.stakater.com/reload"] == "homepage-oidc"' "$dir/deployment.yaml" >/dev/null

mode=$(yq -r 'select(.kind == "ConfigMap" and .metadata.name == "homepage") | .data["kubernetes.yaml"]' "$dir/configmap.yaml")
printf '%s\n' "$mode" | grep -q 'mode: cluster'
printf '%s\n' "$mode" | grep -q 'ingress: true'
if printf '%s\n' "$mode" | grep -Eq 'traefik:|gateway:'; then
  echo "kubernetes.yaml enables traefik or gateway" >&2
  exit 1
fi

services=$(yq -r '.data["services.yaml"]' "$dir/configmap.yaml")
printf '%s\n' "$services" | grep -qxF '[]'
widgets=$(yq -r '.data["widgets.yaml"]' "$dir/configmap.yaml")
# Weather/location belongs in a consumer overlay, not this repo.
if printf '%s\n' "$widgets" | grep -Eq 'openmeteo:|latitude:|longitude:'; then
  echo "widgets.yaml must not ship a location weather widget" >&2
  exit 1
fi
# Kubernetes info widget — cluster + per-node CPU/RAM (design 2026-10-25).
printf '%s\n' "$widgets" | grep -q 'kubernetes:'
printf '%s\n' "$widgets" | grep -q 'label: "cluster"'
printf '%s\n' "$widgets" | grep -q 'cpu: true'
printf '%s\n' "$widgets" | grep -q 'memory: true'
# nodes block must be enabled (not only cluster).
printf '%s\n' "$widgets" | grep -A20 'nodes:' | grep -q 'show: true'
if grep -n 'openweathermap\|HOMEPAGE_VAR_OPENWEATHERMAP\|homepage-openweathermap' "$dir/configmap.yaml" "$dir/deployment.yaml"; then
  echo "OpenWeatherMap requires an API key; use openmeteo instead" >&2
  exit 1
fi
bookmarks=$(yq -r '.data["bookmarks.yaml"]' "$dir/configmap.yaml")
printf '%s\n' "$bookmarks" | grep -qxF '[]'
if printf '%s\n' "$bookmarks" | grep -qi 'router\|href:'; then
  echo "bookmarks invented a static URL" >&2
  exit 1
fi

if grep -n 'traefik.io\|gateway.networking.k8s.io' "$dir/rbac.yaml"; then
  echo "ClusterRole includes traefik or gateway" >&2
  exit 1
fi
yq -e 'select(.kind == "ClusterRoleBinding") | .subjects[0].namespace == "homepage"' "$dir/rbac.yaml" >/dev/null

nested=$(cd "$dir" && find . -mindepth 2 -name '*.yaml' | sort)
expected=$'./components/mcp/deployment-patch.yaml\n./components/mcp/kustomization.yaml'
if [ "$nested" != "$expected" ]; then
  echo "nested yaml under $dir must be exactly components/mcp/{kustomization,deployment-patch}.yaml" >&2
  printf '%s\n' "$nested" >&2; exit 1
fi
test -f "$dir/sopssecret-homepage-auth.enc.yaml"
grep -q 'ENC\[AES256_GCM' "$dir/sopssecret-homepage-auth.enc.yaml"
if grep -E '^[[:space:]]*HOMEPAGE_AUTH_SECRET: [^E]' "$dir/sopssecret-homepage-auth.enc.yaml"; then
  echo "auth secret is not encrypted" >&2
  exit 1
fi

yq -e '.[] | select(.name == "app-homepage") | .enabled == "true"' argocd/config/features.yaml >/dev/null
yq -e '.[] | select(.name == "app-homepage") | .wave == "10"' argocd/config/features.yaml >/dev/null
yq -e '.[] | select(.name == "app-homepage") | .sourceKind == "directory"' argocd/config/features.yaml >/dev/null
yq -e '.[] | select(.name == "app-homepage") | .sourcePath == "argocd/apps/homepage"' argocd/config/features.yaml >/dev/null
yq -e '.[] | select(.name == "app-homepage") | has("homepage") | not' argocd/config/features.yaml >/dev/null

# ADR-050: optional MCP component
comp="$dir/components/mcp"
# Off by default: the base never lists the component.
if ! yq -e 'has("components") | not' "$dir/kustomization.yaml" >/dev/null; then
  echo "base kustomization must not list components" >&2; exit 1
fi
if grep -nE '^[^#]*components/' "$dir/kustomization.yaml"; then
  echo "base kustomization must not reference components/" >&2; exit 1
fi
yq -e '.apiVersion == "kustomize.config.k8s.io/v1alpha1" and .kind == "Component"' "$comp/kustomization.yaml" >/dev/null
if grep -rnE '^[^#]*HOMEPAGE_MCP_ALLOW_WRITE' "$dir"; then
  echo "MCP is read-only (ADR-050): HOMEPAGE_MCP_ALLOW_WRITE is forbidden" >&2; exit 1
fi

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
kustomize build "$dir" > "$tmp/base.yaml"
if grep -n 'HOMEPAGE_MCP' "$tmp/base.yaml"; then
  echo "base output must not enable MCP" >&2; exit 1
fi
mkdir "$tmp/overlay"
rel() { realpath --relative-to="$tmp/overlay" "$root/$1"; }
cat > "$tmp/overlay/kustomization.yaml" <<EOF
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization
resources: ["$(rel "$dir")"]
components: ["$(rel "$comp")"]
EOF
kustomize build "$tmp/overlay" > "$tmp/mcp.yaml"

d='select(.kind == "Deployment" and .metadata.name == "homepage")'

# HOMEPAGE_MCP_ENABLED value == "true"
yq -e "$d | .spec.template.spec.containers[0].env[] | select(.name == \"HOMEPAGE_MCP_ENABLED\") | .value == \"true\"" "$tmp/mcp.yaml" >/dev/null

# HOMEPAGE_MCP_TOKEN from secretKeyRef
yq -e "$d | .spec.template.spec.containers[0].env[] | select(.name == \"HOMEPAGE_MCP_TOKEN\") | .valueFrom.secretKeyRef.name == \"homepage-mcp\"" "$tmp/mcp.yaml" >/dev/null
yq -e "$d | .spec.template.spec.containers[0].env[] | select(.name == \"HOMEPAGE_MCP_TOKEN\") | .valueFrom.secretKeyRef.key == \"HOMEPAGE_MCP_TOKEN\"" "$tmp/mcp.yaml" >/dev/null
yq -e "$d | .spec.template.spec.containers[0].env[] | select(.name == \"HOMEPAGE_MCP_TOKEN\") | .valueFrom.secretKeyRef.optional != true" "$tmp/mcp.yaml" >/dev/null
yq -e "$d | .spec.template.spec.containers[0].env[] | select(.name == \"HOMEPAGE_MCP_TOKEN\") | has(\"value\") | not" "$tmp/mcp.yaml" >/dev/null

# Sorted HOMEPAGE_MCP_* env names
names=$(yq -r "$d | .spec.template.spec.containers[0].env[] | select(.name | test(\"^HOMEPAGE_MCP_\")) | .name" "$tmp/mcp.yaml" | sort | paste -sd,)
if [ "$names" != "HOMEPAGE_MCP_ENABLED,HOMEPAGE_MCP_TOKEN" ]; then
  echo "unexpected HOMEPAGE_MCP_* env names: $names" >&2; exit 1
fi

# Object count identical
base_objs=$(yq -r '.kind + "/" + .metadata.name' "$tmp/base.yaml" | sort)
mcp_objs=$(yq -r '.kind + "/" + .metadata.name' "$tmp/mcp.yaml" | sort)
if [ "$base_objs" != "$mcp_objs" ]; then
  echo "object count mismatch between base and mcp output" >&2; exit 1
fi

# Reloader coverage - secrets
secret_reloader=$(yq -r "$d | .metadata.annotations[\"secret.reloader.stakater.com/reload\"]" "$tmp/mcp.yaml")
secret_expected="homepage-auth,homepage-mcp,homepage-oidc"
secret_reloader_sorted=$(echo "$secret_reloader" | tr ',' '\n' | sort | paste -sd,)
secret_expected_sorted=$(echo "$secret_expected" | tr ',' '\n' | sort | paste -sd,)
if [ "$secret_reloader_sorted" != "$secret_expected_sorted" ]; then
  echo "secret reloader annotation mismatch: expected $secret_expected, got $secret_reloader" >&2; exit 1
fi

pod_secrets=$(yq -r "$d | .spec.template.spec.containers[0].env[] | select(.valueFrom.secretKeyRef != null) | .valueFrom.secretKeyRef.name" "$tmp/mcp.yaml" | sort -u)
pod_secrets2=$(yq -r "$d | .spec.template.spec.containers[0].envFrom[] | select(.secretRef != null) | .secretRef.name" "$tmp/mcp.yaml" | sort -u)
pod_secrets3=$(yq -r "$d | .spec.template.spec.volumes[] | select(.secret != null) | .secret.secretName" "$tmp/mcp.yaml" | sort -u)
pod_secrets4=$(yq -r "$d | .spec.template.spec.volumes[] | select(.projected != null) | .projected.sources[] | select(.secret != null) | .secret.name" "$tmp/mcp.yaml" | sort -u)
pod_secrets_all=$(printf '%s\n' "$pod_secrets" "$pod_secrets2" "$pod_secrets3" "$pod_secrets4" | grep -v '^$' | sort -u)
secret_reloader_sorted=$(echo "$secret_reloader" | tr ',' '\n' | sort -u)
if [ "$pod_secrets_all" != "$secret_reloader_sorted" ]; then
  echo "secret reloader coverage mismatch: pod reads $pod_secrets_all, annotation has $secret_reloader" >&2; exit 1
fi

# Reloader coverage - configmaps
cm_reloader=$(yq -r "$d | .metadata.annotations[\"configmap.reloader.stakater.com/reload\"]" "$tmp/mcp.yaml")
cm_expected="homepage,homepage-public"
cm_reloader_sorted=$(echo "$cm_reloader" | tr ',' '\n' | sort | paste -sd,)
cm_expected_sorted=$(echo "$cm_expected" | tr ',' '\n' | sort | paste -sd,)
if [ "$cm_reloader_sorted" != "$cm_expected_sorted" ]; then
  echo "configmap reloader annotation mismatch: expected $cm_expected, got $cm_reloader" >&2; exit 1
fi

pod_cms=$(yq -r "$d | .spec.template.spec.containers[0].env[] | select(.valueFrom.configMapKeyRef != null) | .valueFrom.configMapKeyRef.name" "$tmp/mcp.yaml" | sort -u)
pod_cms2=$(yq -r "$d | .spec.template.spec.containers[0].envFrom[] | select(.configMapRef != null) | .configMapRef.name" "$tmp/mcp.yaml" | sort -u)
pod_cms3=$(yq -r "$d | .spec.template.spec.volumes[] | select(.configMap != null) | .configMap.name" "$tmp/mcp.yaml" | sort -u)
pod_cms4=$(yq -r "$d | .spec.template.spec.volumes[] | select(.projected != null) | .projected.sources[] | select(.configMap != null) | .configMap.name" "$tmp/mcp.yaml" | sort -u)
pod_cms_all=$(printf '%s\n' "$pod_cms" "$pod_cms2" "$pod_cms3" "$pod_cms4" | grep -v '^$' | sort -u)
cm_reloader_sorted=$(echo "$cm_reloader" | tr ',' '\n' | sort -u)
if [ "$pod_cms_all" != "$cm_reloader_sorted" ]; then
  echo "configmap reloader coverage mismatch: pod reads $pod_cms_all, annotation has $cm_reloader" >&2; exit 1
fi

# Isolation: reset annotations to base, delete MCP env, diff
yq "$d" "$tmp/base.yaml" > "$tmp/base_deploy.yaml"
yq "$d" "$tmp/mcp.yaml" > "$tmp/mcp_deploy.yaml"
base_annotations=$(yq "$d | .metadata.annotations" "$tmp/base.yaml")
echo "$base_annotations" > "$tmp/base_annotations.yaml"
yq -i ".metadata.annotations = load(\"$tmp/base_annotations.yaml\")" "$tmp/mcp_deploy.yaml"
yq -i '.spec.template.spec.containers[0].env = [.spec.template.spec.containers[0].env[] | select(.name | test("^HOMEPAGE_MCP_") | not)]' "$tmp/mcp_deploy.yaml"
if ! diff <(yq '.' "$tmp/base_deploy.yaml") <(yq '.' "$tmp/mcp_deploy.yaml") >/dev/null; then
  echo "isolation check failed: component modifies more than env + annotations" >&2; exit 1
fi

echo "ok"
