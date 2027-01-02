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
# Upstream values sit under the wrapper's dependency key (ADR-060).
rs='.["gha-runner-scale-set"]'
ctl='.["gha-runner-scale-set-controller"]'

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
grep -q 'check-gha-runners.sh' .github/workflows/homepage-checks.yaml
grep -q 'jdx/mise-action@' .github/workflows/homepage-checks.yaml

# Must not reintroduce the patch
if grep -q 'patch-gha-runner-scale-set-name.sh' "$tf"; then
  echo "terraform must not call patch-gha-runner-scale-set-name.sh" >&2
  exit 1
fi
if grep -q 'terraform_data" "gha_runner_scale_set_helm_name"' "$tf" || grep -q 'gha_runner_scale_set_helm_name' "$tf"; then
  echo "terraform_data.gha_runner_scale_set_helm_name must be removed" >&2
  exit 1
fi
if grep -q 'kubernetes_config_map_v1" "gha_runner_scale_set"' "$tf"; then
  echo "ConfigMap gha_runner_scale_set must be removed" >&2
  exit 1
fi

if grep -q 'github_actions_runners_enabled' examples/disaster-recovery/main.tf examples/disaster-recovery/variables.tf; then
  echo "examples/disaster-recovery must not wire github_actions_runners_enabled (ADR-027 v1)" >&2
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
  # Wrapper chart (ADR-060): the upstream pin lives in its Chart.yaml dependency.
  chart_path=$(yq -r ".[] | select(.name == \"$name\") | .chartPath" "$features")
  [[ "$chart_path" == helm/charts/gha-runner-scale-set* ]] || {
    echo "$name chartPath must be a helm/charts/gha-runner-scale-set* wrapper; got $chart_path" >&2
    exit 1
  }
  dep=$(yq -r '.dependencies[0] | .repository + " " + .version' "$chart_path/Chart.yaml")
  [[ "$dep" == "oci://ghcr.io/actions/actions-runner-controller-charts 0.15.1" ]] || {
    echo "$chart_path must depend on ARC 0.15.1 from ghcr.io; got $dep" >&2
    exit 1
  }
done

# Shared GitHub name gha-runners: k3d overlay must not enable ARC by default
# (matches examples/complete TF flag default false).
if [[ "$(yq -r '[.[] | select(.name == "platform-gha-runner-scale-set-controller" or .name == "self-hosted-github-runners")] | length' argocd/config/features.k3d.yaml)" != "0" ]]; then
  echo "features.k3d.yaml must not mention ARC apps (opt-in per cluster; TF flag default false)" >&2
  exit 1
fi

prod_controller=$(yq -r '.[] | select(.name == "platform-gha-runner-scale-set-controller") | .enabled' argocd/config/features.prod.yaml)
prod_scaleset=$(yq -r '.[] | select(.name == "self-hosted-github-runners") | .enabled' argocd/config/features.prod.yaml)
[[ "$prod_controller" == "true" && "$prod_scaleset" == "true" ]] || {
  echo "features.prod.yaml must enable both ARC apps" >&2
  exit 1
}

if [[ "$(yq -r "$rs | has(\"containerMode\")" "$values")" == "true" ]]; then
  echo "$values must not set containerMode" >&2
  exit 1
fi

secret_kind=$(yq -r "$rs.githubConfigSecret | tag" "$values")
[[ "$secret_kind" == "!!str" ]] || {
  echo "githubConfigSecret must be a string (variation C); got $secret_kind" >&2
  exit 1
}
[[ "$(yq -r "$rs.githubConfigSecret" "$values")" == "gha-runner-github" ]]
[[ "$(yq -r "$rs.runnerScaleSetName" "$values")" == "gha-runners" ]]
[[ "$(yq -r "$rs.maxRunners" "$values")" == "3" ]]
[[ "$(yq -r "$rs.minRunners" "$values")" == "0" ]]

runner_pin=$(yq -r "$rs.template.spec.containers[] | select(.name == \"runner\") | .image" "$values")
init_pin=$(yq -r "$rs.template.spec.initContainers[] | select(.name == \"init-dind-externals\") | .image" "$values")
[[ "$runner_pin" == "$init_pin" ]]
# Custom ARC image (ADR-027 / images/gha-runner): same digest on init + runner.
[[ "$runner_pin" == ghcr.io/*/actions-runner:*@sha256:* ]]
[[ "$(yq -r "$ctl.image.tag" "$controller_values")" == 0.15.1@sha256:* ]]
[[ "$(yq -r "$ctl.flags.logLevel" "$controller_values")" == "info" ]]

sa_suffix="-gha-rs-no-permission"
# Scale-set name stays fixed (gha-runners); only the per-env suffix varies.
# Sample 19-char env (not a real worker) for the override render below.
long_name="gha-runners-sandbox-example-101"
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
  helm/charts/gha-runner-scale-set \
  --namespace arc-runners \
  --skip-crds \
  -f "$values" >"$tmpdir/scaleset.yaml"

ars_name=$(yq -r 'select(.kind == "AutoscalingRunnerSet") | .metadata.name' "$tmpdir/scaleset.yaml")
[[ "$ars_name" == "gha-runners" ]] || {
  echo "AutoscalingRunnerSet name is $ars_name (want gha-runners)" >&2
  exit 1
}

helm template self-hosted-github-runners \
  helm/charts/gha-runner-scale-set \
  --namespace arc-runners \
  --skip-crds \
  -f "$values" \
  --set gha-runner-scale-set.runnerScaleSetName="$long_name" >"$tmpdir/scaleset-long.yaml"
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
  helm/charts/gha-runner-scale-set-controller \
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

dind_args=$(yq -r '
  select(.kind == "AutoscalingRunnerSet")
  | .spec.template.spec
  | ((.initContainers // []) + (.containers // []))
  | .[] | select(.name == "dind") | .args[]
' "$tmpdir/scaleset.yaml")
dind_mtu=$(printf '%s\n' "$dind_args" | sed -n 's/^--mtu=//p')
[[ "$dind_mtu" == "1450" ]] || {
  echo "dind --mtu must be 1450 (pod eth0 / overlay CNI); got ${dind_mtu:-<missing>}" >&2
  exit 1
}
printf '%s\n' "$dind_args" | grep -qx -- "--default-network-opt=bridge=com.docker.network.driver.mtu=${dind_mtu}" || {
  echo "dind --default-network-opt must reuse --mtu=${dind_mtu} for user-defined bridges" >&2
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
