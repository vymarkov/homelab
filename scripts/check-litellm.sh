#!/usr/bin/env bash
# Static checks for the LiteLLM app (ADR-047): renders the wrapper chart
# helm/charts/litellm (litellm-helm vendored as its child) with the repo values
# and asserts the rules the chart cannot enforce, plus the app's Pocket ID CRs
# (ADR-037). Needs helm and yq; the child is vendored, no network.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"

values=argocd/apps/litellm/values.yaml
chart=helm/charts/litellm
version=$(yq '.dependencies[] | select(.name == "litellm-helm") | .version' "$chart/Chart.yaml")
[[ -n $version ]] || { echo "FAIL: no litellm-helm dependency in $chart/Chart.yaml" >&2; exit 1; }
[[ -f $chart/charts/litellm-helm-$version.tgz ]] || {
  echo "FAIL: vendored child missing: $chart/charts/litellm-helm-$version.tgz" >&2; exit 1; }

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
failed=0
ok()   { echo "ok: $1"; }
fail() { echo "FAIL: $1"; failed=1; }

out=$work/out.yaml
# --skip-tests: the chart has a `helm test` hook Pod; Argo CD does not apply test hooks.
# Globals stand in for the ApplicationSet clusterParams; the wrapper's CRs need them.
helm template app-litellm "$chart" -n platform-apps --skip-tests -f "$values" \
  --set global.baseDomain=example.test --set global.tsSuffix=-w1 \
  --set-string global.pocketIdStoreClientSecret=true >"$out" 2>"$work/err" \
  || { cat "$work/err" >&2; fail "helm template"; exit 1; }
ok "helm template $values"

sorted() { tr ',' '\n' | sed '/^$/d' | sort -u | paste -sd, -; }
is() { [[ $2 == "$3" ]] && ok "$1" || fail "$1: got '$2', want '$3'"; }

is "kinds" "$(yq -N '.kind' "$out" | sorted)" \
  "ConfigMap,Deployment,PocketIDOIDCClient,PocketIDUserGroup,Service,ServiceAccount"
bad=$(yq -N '.metadata.name | select(test("^litellm(-.*)?$") | not)' "$out")
[[ -z $bad ]] && ok "object names are litellm / litellm-*" || fail "object names outside litellm*: $bad"

crs=$(yq 'select(.apiVersion == "pocketid.internal/v1alpha1")' "$out")
is "CR annotations" "$(yq -N '[.metadata.annotations["argocd.argoproj.io/sync-options"]] | join(",")' <<<"$crs" | sort -u | paste -sd, -)" "Prune=false,Delete=false"
is "client id" "$(yq 'select(.kind == "PocketIDOIDCClient") | .spec.clientID' <<<"$crs")" litellm
is "callback URL from cluster params" \
  "$(yq 'select(.kind == "PocketIDOIDCClient") | .spec.callbackUrls[0]' <<<"$crs")" \
  "https://litellm-w1.example.test/sso/callback"
is "credentials Secret" "$(yq 'select(.kind == "PocketIDOIDCClient") | .spec.secret.name' <<<"$crs")" litellm-oidc
is "group CR in IdP namespace" "$(yq 'select(.kind == "PocketIDUserGroup") | .metadata.namespace' <<<"$crs")" pocket-id

dep=$work/dep.yaml
yq 'select(.kind == "Deployment")' "$out" >"$dep"
pod='.spec.template.spec'

# The NetworkPolicy (terraform/network-policies.tf) and the Homepage pod-selector use these.
is "pod labels" "$(yq '.spec.template.metadata.labels | [.["app.kubernetes.io/instance"], .["app.kubernetes.io/name"]] | join(",")' "$dep")" "app-litellm,litellm"

is "Reloader secret annotation" "$(yq '.metadata.annotations["secret.reloader.stakater.com/reload"]' "$dep")" "litellm,litellm-oidc"
is "Reloader configmap annotation" "$(yq '.metadata.annotations["configmap.reloader.stakater.com/reload"]' "$dep")" "litellm-config,litellm-public"
reads=$(yq '[.. | select(has("secretKeyRef")) | .secretKeyRef.name] + [.. | select(has("secretRef")) | .secretRef.name] + [.. | select(has("secret")) | .secret.secretName] | join(",")' "$dep" | sorted)
is "secrets read" "$reads" "litellm,litellm-oidc"
reads=$(yq '[.. | select(has("configMapKeyRef")) | .configMapKeyRef.name] + [.. | select(has("configMapRef")) | .configMapRef.name] + [.. | select(has("configMap")) | .configMap.name] | join(",")' "$dep" | sorted)
is "configmaps read" "$reads" "litellm-config,litellm-public"

is "no split database env" "$(yq "[$pod.containers[].env[] | select(.name == \"DATABASE_HOST\" or .name == \"DATABASE_USERNAME\" or .name == \"DATABASE_PASSWORD\")] | length" "$dep")" 0
is "DATABASE_URL from Secret litellm only" "$(yq "[$pod.containers[].env[] | select(.name == \"DATABASE_URL\") | .valueFrom.secretKeyRef.name] | join(\",\")" "$dep")" litellm
is "litellm container has no upstream MCP credentials" "$(yq "[$pod.containers[] | select(.name == \"litellm\") | .env[] | select(.name == \"TAILSCALE_API_KEY\" or .name == \"ARGOCD_API_TOKEN\" or .valueFrom.secretKeyRef.key == \"TAILSCALE_API_KEY\" or .valueFrom.secretKeyRef.key == \"ARGOCD_API_TOKEN\")] | length" "$dep")" 0
is "no envFrom secretRef" "$(yq "[$pod.containers[].envFrom[] | select(has(\"secretRef\"))] | length" "$dep")" 0

is "containers" "$(yq "[$pod.containers[].name] | join(\",\")" "$dep" | sorted)" "argocd-mcp,litellm,tailscale-mcp"
is "images pinned by digest" "$(yq "[$pod.containers[].image | select(test(\"@sha256:[0-9a-f]{64}$\") | not)] | length" "$dep")" 0
is "litellm image" "$(yq "$pod.containers[] | select(.name == \"litellm\") | .image" "$dep")" \
  "ghcr.io/berriai/litellm:v1.113.0@sha256:fa0193a7d76e0c23df25d7dc1012724a18e833267242572001a7b470f4e1c982"

# Sidecars: loopback only, no published port.
for c in tailscale-mcp argocd-mcp; do
  spec=$(yq "$pod.containers[] | select(.name == \"$c\")" "$dep")
  [[ $(yq '.command | join(" ")' <<<"$spec") == *"127.0.0.1"* ]] && ok "$c binds 127.0.0.1" || fail "$c command lacks 127.0.0.1"
  is "$c has no ports" "$(yq '.ports | length' <<<"$spec")" 0
  is "$c non-root read-only" "$(yq '.securityContext | [.runAsNonRoot, .readOnlyRootFilesystem, .allowPrivilegeEscalation] | join(",")' <<<"$spec")" "true,true,false"
done
sidecars=$(yq "[$pod.containers[] | select(.name != \"litellm\")]" "$dep")
[[ $sidecars != *0.0.0.0* ]] && ok "no 0.0.0.0 in sidecars" || fail "a sidecar names 0.0.0.0"
is "no Service port 3000/3001" "$(yq -N 'select(.kind == "Service") | .spec.ports[].port' "$out" | sorted)" 4000

cfg=$work/config.yaml
yq 'select(.kind == "ConfigMap" and .metadata.name == "litellm-config") | .data["config.yaml"]' "$out" >"$cfg"
is "config.yaml model_list" "$(yq '.model_list | length' "$cfg")" 6
is "config.yaml groups" "$(yq '[.model_list[].model_name] | unique | join(",")' "$cfg")" "free,paid"
is "config.yaml num_retries" "$(yq '.litellm_settings.num_retries' "$cfg")" 5
is "config.yaml max_budget" "$(yq '.litellm_settings.max_budget' "$cfg")" 10
is "config.yaml mcp_servers" "$(yq '.mcp_servers | keys | join(",")' "$cfg" | sorted)" "argocd_mcp,cloudflare_mcp,openrouter_mcp,tailscale_mcp"
is "config.yaml cloudflare_mcp url" "$(yq '.mcp_servers.cloudflare_mcp.url' "$cfg")" "https://mcp.cloudflare.com/mcp"
is "config.yaml cloudflare_mcp auth" "$(yq '.mcp_servers.cloudflare_mcp | [.transport, .auth_type, .auth_value, .allow_all_keys] | join(",")' "$cfg")" "http,bearer_token,os.environ/CLOUDFLARE_API_KEY,true"
is "config.yaml ui_access_mode" "$(yq '.general_settings.ui_access_mode' "$cfg")" admin_only
is "config.yaml no disable_env_credential_login" "$(yq '.general_settings | has("disable_env_credential_login")' "$cfg")" false
is "config.yaml secrets are os.environ refs" "$(yq '[.. | select(key == "api_key" or key == "auth_value" or key == "master_key" or key == "database_url") | select(test("^os\\.environ/") | not)] | length' "$cfg")" 0

# ADR-058: the k3d overlay adds playwright_mcp and keeps the four base servers.
# Template the wrapper chart like the base render above: the app deploys the
# wrapper (upstream vendored as the `litellm` child), not the OCI chart.
k3d=$work/k3d.yaml
helm template app-litellm "$chart" -n platform-apps --skip-tests \
  -f "$values" -f argocd/apps/litellm/values-k3d.yaml \
  --set global.baseDomain=example.test --set global.tsSuffix=-w1 \
  --set-string global.pocketIdStoreClientSecret=true >"$k3d" 2>"$work/err" \
  || { cat "$work/err" >&2; fail "helm template values-k3d.yaml"; exit 1; }
k3dcfg=$work/config-k3d.yaml
yq 'select(.kind == "ConfigMap" and .metadata.name == "litellm-config") | .data["config.yaml"]' "$k3d" >"$k3dcfg"
is "k3d config.yaml mcp_servers" "$(yq '.mcp_servers | keys | join(",")' "$k3dcfg" | sorted)" "argocd_mcp,cloudflare_mcp,openrouter_mcp,playwright_mcp,tailscale_mcp"
is "k3d playwright_mcp url" "$(yq '.mcp_servers.playwright_mcp.url' "$k3dcfg")" "http://app-playwright-mcp.platform-apps.svc.cluster.local:8931/mcp"
is "k3d playwright_mcp transport/auth" "$(yq '.mcp_servers.playwright_mcp | [.transport, .auth_type, .allow_all_keys] | join(",")' "$k3dcfg")" "http,none,true"
is "k3d playwright_mcp disallowed_tools" "$(yq '.mcp_servers.playwright_mcp.disallowed_tools | join(",")' "$k3dcfg")" "browser_run_code_unsafe"

if command -v kubeconform >/dev/null; then
  kubeconform -strict -summary -ignore-missing-schemas -kubernetes-version 1.32.0 "$out" >/dev/null && ok "kubeconform -strict" || fail "kubeconform"
else
  echo "skip: kubeconform not installed"
fi

exit $failed
