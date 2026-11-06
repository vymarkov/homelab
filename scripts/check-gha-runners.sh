#!/usr/bin/env bash
# Offline ADR-027 guards. No secrets, no cluster apply.
# Uses grep/yq/helm like the other Homepage check scripts (no ripgrep).
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"

need() {
  command -v "$1" >/dev/null 2>&1 || {
    echo "$1 is required on PATH" >&2
    exit 1
  }
}

need yq
need helm
need grep

tf=terraform/gha-runners.tf
features=argocd/config/features.yaml
values=argocd/platform/gha-runner-scale-set/values.yaml
controller_values=argocd/platform/gha-runner-scale-set-controller/values.yaml
appset=argocd/bootstrap/applicationset.yaml
placeholder=gha-runners-UNSET

grep -q 'variable "github_actions_runners_enabled"' "$tf"
awk '/variable "github_actions_runners_enabled"/,/^}/' "$tf" | grep -q 'default[[:space:]]*=[[:space:]]*false'
grep -q 'variable "gha_runner_github_token"' "$tf"
grep -q 'sensitive[[:space:]]*=[[:space:]]*true' "$tf"
grep -q 'name[[:space:]]*=[[:space:]]*"gha-runner-github"' "$tf"
grep -q 'github_token' "$tf"
grep -q 'depends_on = \[kubernetes_namespace_v1.arc_systems\]' "$tf"
grep -q 'pod-security.kubernetes.io/enforce"[[:space:]]*=[[:space:]]*"privileged"' "$tf"
grep -q 'kubernetes_network_policy_v1" "arc_systems_default_deny_ingress"' "$tf"
grep -q 'kubernetes_network_policy_v1" "arc_runners_default_deny_ingress"' "$tf"
grep -F -q 'gha_runner_scale_set_name = var.env == "prod" ? "gha-runners" : "gha-runners-${var.env}"' "$tf"
grep -q 'ignoreApplicationDifferences' "$appset"
grep -F -q "value: $placeholder" "$appset"
grep -q 'scripts/patch-gha-runner-scale-set-name.sh' "$tf"
grep -q 'gha_runner_scale_set_patch_enabled' "$tf"
grep -q 'argocd_root_app_enabled' "$tf"
grep -F -q 'PruneLast=true' "$appset"
grep -q 'check-gha-runners.sh' .github/workflows/homepage-checks.yaml
grep -q 'patch-gha-runner-scale-set-name.sh' .github/workflows/homepage-checks.yaml
grep -q 'azure/setup-helm@v4' .github/workflows/homepage-checks.yaml
if grep -q 'echo .*skip runnerScaleSetName' "$tf" scripts/patch-gha-runner-scale-set-name.sh; then
  echo "patch must not skip with exit 0" >&2
  exit 1
fi

if grep -q 'github_actions_runners_enabled' terraform-dr/main.tf terraform-dr/variables.tf; then
  echo "terraform-dr must not wire github_actions_runners_enabled (ADR-027 v1)" >&2
  exit 1
fi

for name in platform-gha-runner-scale-set-controller self-hosted-github-runners; do
  enabled=$(yq -r ".[] | select(.name == \"$name\") | .enabled" "$features")
  [[ "$enabled" == "false" ]] || {
    echo "$name must be enabled: \"false\" in $features" >&2
    exit 1
  }
  create=$(yq -r ".[] | select(.name == \"$name\") | .createNamespace" "$features")
  [[ "$create" == "false" ]] || {
    echo "$name must set createNamespace: \"false\"" >&2
    exit 1
  }
  repo=$(yq -r ".[] | select(.name == \"$name\") | .chartRepo" "$features")
  [[ "$repo" == "ghcr.io/actions/actions-runner-controller-charts" ]] || {
    echo "$name chartRepo must be ghcr.io without oci://; got $repo" >&2
    exit 1
  }
  ver=$(yq -r ".[] | select(.name == \"$name\") | .chartVersion" "$features")
  [[ "$ver" == "0.15.1" ]] || {
    echo "$name chartVersion must be 0.15.1; got $ver" >&2
    exit 1
  }
done

k3d_controller=$(yq -r '.[] | select(.name == "platform-gha-runner-scale-set-controller") | .enabled' argocd/config/features.k3d.yaml)
k3d_scaleset=$(yq -r '.[] | select(.name == "self-hosted-github-runners") | .enabled' argocd/config/features.k3d.yaml)
[[ "$k3d_controller" == "true" && "$k3d_scaleset" == "true" ]] || {
  echo "features.k3d.yaml must enable both ARC apps" >&2
  exit 1
}

if [[ "$(yq -r '[.[] | select(.name == "platform-gha-runner-scale-set-controller" or .name == "self-hosted-github-runners")] | length' argocd/config/features.prod.yaml)" != "0" ]]; then
  echo "features.prod.yaml must not mention ARC apps (base stays false)" >&2
  exit 1
fi

if [[ "$(yq -r 'has("containerMode")' "$values")" == "true" ]]; then
  echo "$values must not set containerMode" >&2
  exit 1
fi

secret_kind=$(yq -r '.githubConfigSecret | tag' "$values")
[[ "$secret_kind" == "!!str" ]] || {
  echo "githubConfigSecret must be a string (variation C); got $secret_kind" >&2
  exit 1
}
[[ "$(yq -r '.githubConfigSecret' "$values")" == "gha-runner-github" ]]
name_from_values=$(yq -r '.runnerScaleSetName' "$values")
[[ "$name_from_values" == "$placeholder" ]]
[[ "$name_from_values" == *[[:upper:]]* ]]
[[ "$(yq -r '.maxRunners' "$values")" == "3" ]]
[[ "$(yq -r '.minRunners' "$values")" == "0" ]]

runner_pin=$(yq -r '.template.spec.containers[] | select(.name == "runner") | .image' "$values")
init_pin=$(yq -r '.template.spec.initContainers[] | select(.name == "init-dind-externals") | .image' "$values")
[[ "$runner_pin" == "$init_pin" ]]
[[ "$runner_pin" == ghcr.io/actions/actions-runner:*@sha256:* ]]
[[ "$(yq -r '.image.tag' "$controller_values")" == 0.15.1@sha256:* ]]
[[ "$(yq -r '.flags.logLevel' "$controller_values")" == "info" ]]

sa_suffix="-gha-rs-no-permission"
long_name="gha-runners-homelab-sandbox-101"
[[ ${#long_name} -eq 31 ]]
[[ ${#long_name} -le 63 ]]
[[ $((${#long_name} + ${#sa_suffix})) -le 63 ]]
worst="gha-runners-homelab-cursor-agent-prod-0"
[[ $((${#worst} + ${#sa_suffix})) -le 63 ]]

if grep -nE 'ghp_|github_pat_' "$values" "$controller_values"; then
  echo "Helm values must not contain a token" >&2
  exit 1
fi

tmpdir=$(mktemp -d)
trap 'rm -rf "$tmpdir"' EXIT
helm template self-hosted-github-runners \
  oci://ghcr.io/actions/actions-runner-controller-charts/gha-runner-scale-set \
  --version 0.15.1 \
  --namespace arc-runners \
  --skip-crds \
  -f "$values" >"$tmpdir/scaleset.yaml"

ars_name=$(yq -r 'select(.kind == "AutoscalingRunnerSet") | .metadata.name' "$tmpdir/scaleset.yaml")
[[ "$ars_name" == "$placeholder" ]] || {
  echo "AutoscalingRunnerSet name is $ars_name (want $placeholder)" >&2
  exit 1
}

helm template self-hosted-github-runners \
  oci://ghcr.io/actions/actions-runner-controller-charts/gha-runner-scale-set \
  --version 0.15.1 \
  --namespace arc-runners \
  --skip-crds \
  -f "$values" \
  --set runnerScaleSetName="$long_name" >"$tmpdir/scaleset-long.yaml"
ars_long=$(yq -r 'select(.kind == "AutoscalingRunnerSet") | .metadata.name' "$tmpdir/scaleset-long.yaml")
[[ "$ars_long" == "$long_name" ]] || {
  echo "parameter override AutoscalingRunnerSet name is $ars_long" >&2
  exit 1
}
sa_long=$(yq -r 'select(.kind == "ServiceAccount") | .metadata.name' "$tmpdir/scaleset-long.yaml")
[[ "$sa_long" == "${long_name}${sa_suffix}" ]] || {
  echo "ServiceAccount name is $sa_long" >&2
  exit 1
}
[[ ${#sa_long} -le 63 ]]

helm template platform-gha-runner-scale-set-controller \
  oci://ghcr.io/actions/actions-runner-controller-charts/gha-runner-scale-set-controller \
  --version 0.15.1 \
  --namespace arc-systems \
  -f "$controller_values" >"$tmpdir/controller.yaml"
grep -q 'image: "ghcr.io/actions/gha-runner-scale-set-controller:0.15.1@sha256:' "$tmpdir/controller.yaml"
grep -F -q -- '--log-level=info' "$tmpdir/controller.yaml"

dind_containers=$(yq -r '
  select(.kind == "AutoscalingRunnerSet")
  | .spec.template.spec
  | ((.initContainers // []) + (.containers // []))
  | .[] | select(.name == "dind") | .name
' "$tmpdir/scaleset.yaml")
dind_count=$(printf '%s\n' "$dind_containers" | sed '/^$/d' | wc -l)
[[ "$dind_count" -eq 1 ]] || {
  echo "expected exactly one container name: dind; got $dind_count" >&2
  exit 1
}

secret_names=$(yq -r 'select(.kind == "Secret") | .metadata.name' "$tmpdir/scaleset.yaml" | sed '/^$/d')
if [[ -n "$secret_names" ]]; then
  echo "scale-set template must not create a GitHub Secret (variation C); got: $secret_names" >&2
  exit 1
fi

if ! grep -q 'name: init-dind-externals' "$tmpdir/scaleset.yaml"; then
  echo "missing init-dind-externals" >&2
  exit 1
fi
if ! grep -q 'name: runner' "$tmpdir/scaleset.yaml"; then
  echo "missing runner container" >&2
  exit 1
fi

echo "ok"
