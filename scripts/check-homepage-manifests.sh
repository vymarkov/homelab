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

# Homepage copies skeleton files into /app/config when missing; subPath mounts
# must cover every skeleton file (including unused proxmox.yaml).
yq -e 'select(.kind == "ConfigMap" and .metadata.name == "homepage") | .data | has("proxmox.yaml")' "$dir/configmap.yaml" >/dev/null
yq -e 'select(.kind == "Deployment") | .spec.template.spec.containers[0].volumeMounts[] | select(.mountPath == "/app/config/proxmox.yaml") | .subPath == "proxmox.yaml"' "$dir/deployment.yaml" >/dev/null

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
printf '%s\n' "$widgets" | grep -q 'openmeteo:'
printf '%s\n' "$widgets" | grep -q 'label: Viseu'
printf '%s\n' "$widgets" | grep -q 'Europe/Lisbon'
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
if printf '%s\n' "$bookmarks" | grep -qi 'router\|truenas.example.com\|href:'; then
  echo "bookmarks invented a static URL" >&2
  exit 1
fi

if grep -n 'traefik.io\|gateway.networking.k8s.io' "$dir/rbac.yaml"; then
  echo "ClusterRole includes traefik or gateway" >&2
  exit 1
fi
yq -e 'select(.kind == "ClusterRoleBinding") | .subjects[0].namespace == "homepage"' "$dir/rbac.yaml" >/dev/null

if find "$dir" -mindepth 2 -name '*.yaml' -print | grep -q .; then
  echo "nested yaml is not synced; ApplicationSet directory.recurse is false" >&2
  exit 1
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

echo "ok"
