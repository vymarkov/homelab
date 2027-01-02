#!/usr/bin/env bash
# Static checks for Playwright MCP (ADR-058 T1, T9): renders app-template (version
# from the app-playwright-mcp row) with the repo values, and ties the Host
# allowlist to the LiteLLM upstream URL. Needs helm, yq and network for the chart.
set -euo pipefail
export LC_ALL=C  # stable sort order
root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
fail() { echo "check-playwright-mcp: $*" >&2; exit 1; }
row() { yq -r ".[] | select(.name == \"app-playwright-mcp\") | .$1" argocd/config/features.yaml; }
want() { yq -e "$2" <<<"$1" >/dev/null 2>&1 || fail "$3"; }

[[ $(row enabled) == false && $(row namespace) == platform-apps && $(row createNamespace) == false ]] || fail "base row: off, platform-apps, no namespace creation"
[[ $(yq '.[] | select(.name == "app-playwright-mcp") | [has("pocketIdClient"), has("waitForCrds"), has("secretsPath"), has("homepage")] | any' argocd/config/features.yaml) == false ]] || fail "row must carry no OIDC, CRD, secrets or homepage key"
[[ $(yq '[.[] | select(.name == "app-playwright-mcp")] | length' argocd/config/features.prod.yaml) == 0 ]] || fail "prod stays off"
# The upstream and the browser are enabled together, or LiteLLM gets a dead upstream.
[[ $(yq '[.[] | select(.name == "app-playwright-mcp" or .name == "app-litellm") | .enabled] | unique | length' argocd/config/features.k3d.yaml) == 1 ]] || fail "k3d rows app-playwright-mcp and app-litellm must be on or off together"
[[ $(yq '.[] | select(.name == "app-litellm") | .valueFiles // [] | join(",")' argocd/config/features.k3d.yaml) == values-k3d.yaml ]] || fail "k3d app-litellm must use values-k3d.yaml"

out=$(helm template app-playwright-mcp "$(row chart)" --repo "$(row chartRepo)" --version "$(row chartVersion)" -n platform-apps -f argocd/apps/playwright-mcp/values.yaml 2>"$work/err") || fail "helm template: $(cat "$work/err")"
[[ $(yq -N '.kind + "/" + .metadata.name' <<<"$out" | sort | paste -sd, -) == Deployment/app-playwright-mcp,Service/app-playwright-mcp,ServiceAccount/app-playwright-mcp ]] || fail "exactly Deployment, Service and ServiceAccount app-playwright-mcp"
want "$out" 'select(.kind == "Service") | ((.spec.type == "ClusterIP") and ((.spec.ports | length) == 1) and (.spec.ports[0].port == 8931))' "Service must be ClusterIP:8931"

d=$(yq 'select(.kind == "Deployment")' <<<"$out"); p=$(yq '.spec.template.spec' <<<"$d")
want "$d" '.spec.replicas == 1 and .spec.strategy.type == "Recreate"' "one replica, Recreate"
# terraform/network-policies.tf selects the pod by this label.
want "$d" '.spec.template.metadata.labels["app.kubernetes.io/instance"] == "app-playwright-mcp"' "pod label the NetworkPolicy selects"
want "$p" '.serviceAccountName == "app-playwright-mcp" and .automountServiceAccountToken == false and .enableServiceLinks == false' "own ServiceAccount, no token, no service links"
want "$p" '.securityContext | ((.runAsNonRoot == true) and (.runAsUser == 1000) and (.runAsGroup == 1000) and (.seccompProfile.type == "RuntimeDefault"))' "pod securityContext"
want "$p" '((.containers | length) == 1) and (((.initContainers // []) | length) == 0)' "one container"
want "$p" '.containers[0].securityContext | ((.readOnlyRootFilesystem == true) and (.allowPrivilegeEscalation == false) and ((.capabilities.drop | join(",")) == "ALL") and (.privileged != true) and (.capabilities.add == null))' "container securityContext"
want "$p" '.containers[0].image | test("^mcr\.microsoft\.com/playwright/mcp:v[0-9.]+@sha256:[0-9a-f]{64}$")' "image pinned by tag and digest"
[[ $(yq '[.. | select(tag == "!!map") | select(has("secretKeyRef") or has("configMapKeyRef") or has("secretRef") or has("configMapRef") or has("secret") or has("configMap") or has("projected") or has("hostPath") or has("persistentVolumeClaim"))] | length' <<<"$p") == 0 ]] || fail "no Secret, ConfigMap, hostPath or PVC (add a Reloader annotation with the first Secret or ConfigMap)"
[[ $(yq '[.volumes[] | select(.emptyDir.sizeLimit)] | length' <<<"$p") == 2 && $(yq '[.containers[0].volumeMounts[].mountPath] | sort | join(",")' <<<"$p") == /home/node,/tmp ]] || fail "two size-limited emptyDirs at /home/node and /tmp"
want "$p" '[.containers[0] | (.startupProbe, .readinessProbe, .livenessProbe) | select(.tcpSocket.port == 8931)] | length == 3' "three TCP probes on 8931"
want "$p" '.containers[0].resources | ((.requests.memory != null) and (.limits.memory != null))' "memory request and limit"

args=$(yq -r '.containers[0].args[]' <<<"$p")
# LiteLLM sends the URL's host:port as Host and the server compares the whole header.
url=$(yq -r '.litellm.proxy_config.mcp_servers.playwright_mcp.url' argocd/apps/litellm/values-k3d.yaml)
[[ $url =~ ^http://([^/]+)/mcp$ ]] || fail "unexpected LiteLLM URL: $url"
expected="--allowed-hosts=${BASH_REMATCH[1]} --host=0.0.0.0 --isolated --output-max-size=10485760 --port=8931 --timeout-navigation=45000"
[[ $(sort <<<"$args" | paste -sd' ' -) == "$expected" ]] || fail "args: got '$(sort <<<"$args" | paste -sd' ' -)', want '$expected'"
echo "check-playwright-mcp: ok"
