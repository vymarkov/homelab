#!/usr/bin/env bash
# Render the VAP and each prepared opt-in against the pinned workload chart.
set -euo pipefail
export LC_ALL=C
cd "$(dirname "$0")/.."
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
fail() { echo "check-pod-resource-policy: $*" >&2; exit 1; }
want() { yq -e "$2" <<<"$1" >/dev/null || fail "$3"; }
row() { yq -r ".[] | select(.name == \"$1\") | .$2" argocd/config/features.yaml; }
json() { yq -o=json -I0 '.' "$1" | jq -s '[.[] | objects]'; }

policy_dir=argocd/platform/pod-resource-policy
built=$(kustomize build "$policy_dir")
[[ $(yq -N 'select(.kind != "ValidatingAdmissionPolicyBinding") | .kind + "/" + .metadata.name' <<<"$built") == ValidatingAdmissionPolicy/require-pod-resources ]] ||
  fail "the platform source must contain one shared policy and only optional bindings"
p=$(yq 'select(.kind == "ValidatingAdmissionPolicy") | .spec' <<<"$built")
want "$p" '.failurePolicy == "Fail" and (.validations | length) == 2' 'fail closed with two validations'
[[ $(yq -r '.matchConstraints.resourceRules[] | (.resources | join("+")) + ":" + (.operations | join("+"))' <<<"$p" | paste -sd' ' -) == "pods:CREATE+UPDATE pods/resize:UPDATE" ]] ||
  fail "rules must be pods CREATE+UPDATE and pods/resize UPDATE"
[[ $(yq -r '.variables[] | select(.name == "sidecars") | .expression' <<<"$p") == *"object.spec.initContainers.filter(c, has(c.restartPolicy) && c.restartPolicy == 'Always')"* ]] ||
  fail "only native sidecars belong in the init-container validation"
for list in containers sidecars; do
  expression=$(LIST="variables.$list.all(" yq -r '.validations[].expression | select(contains(strenv(LIST)))' <<<"$p")
  for resource in cpu memory; do
    for part in "'$resource' in c.resources.requests" "'$resource' in c.resources.limits" "!quantity(c.resources.requests['$resource']).isGreaterThan(quantity(c.resources.limits['$resource']))"; do
      [[ $expression == *"$part"* ]] || fail "$list: missing $part"
    done
  done
done
[[ $(row platform-pod-resource-policy sourcePath) == "$policy_dir" &&
   $(row platform-pod-resource-policy enabled) == true &&
   $(row platform-pod-resource-policy createNamespace) == false ]] || fail "policy-only platform row"
if grep -nE 'resource-policy"?[[:space:]]*[:=][[:space:]]*"?enforce-resources' terraform/*.tf argocd/bootstrap/namespaces.yaml; then
  fail "legacy namespace opt-in must not be reapplied"
fi

validate_binding() {
  jq -e '
    .kind == "ValidatingAdmissionPolicyBinding" and
    .apiVersion == "admissionregistration.k8s.io/v1" and
    (.metadata.name | startswith("require-pod-resources-") and . != "require-pod-resources-enforce") and
    .metadata.namespace == null and
    .spec.policyName == "require-pod-resources" and .spec.validationActions == ["Deny"] and
    (.spec.matchResources.namespaceSelector.matchLabels."kubernetes.io/metadata.name" |
      type == "string" and length > 0 and
      . != "kube-system" and . != "kube-public" and . != "kube-node-lease") and
    (.spec.matchResources.objectSelector.matchLabels | type == "object" and length > 0)
  ' <<<"$1" >/dev/null
}

# ADR-060 rule: a binding lives with the app that deploys its Pods. Only apps
# that cannot carry one keep it here (Terraform installs, workloads outside
# this repo).
platform_only="argocd cursor-agent eso-sops-provider external-secrets local-path-provisioner sops-secrets-operator tailscale-nameserver tailscale-operator tailscale-proxy"
[[ $(cd "$policy_dir/bindings" && ls -- *.yaml | sed 's/\.yaml$//' | paste -sd' ') == "$platform_only" ]] ||
  fail "bindings/ must hold only the ADR-060 platform exceptions; put the binding with its app"
for file in "$policy_dir"/bindings/*.yaml; do
  binding=$(json "$file" | jq -ec 'if length == 1 then .[0] else error("expected one binding") end')
  validate_binding "$binding" || fail "invalid service selector in $file"
  [[ $(jq -r .metadata.name <<<"$binding") == "require-pod-resources-$(basename "$file" .yaml)" ]] ||
    fail "binding name must match $file"
done
while IFS= read -r binding; do
  validate_binding "$binding" || fail "invalid binding in built platform source"
done < <(yq -N -o=json -I0 'select(.kind == "ValidatingAdmissionPolicyBinding")' <<<"$built")

version() { awk -v r="resource \"helm_release\" \"$2\"" 'index($0, r) {f = 1} f && $1 == "version" {gsub(/"/, "", $3); print $3; exit}' "$1"; }
# Run from $work: a repo-root folder named like a chart (coder/) hides the repo chart.
render() { local out=$1; shift; (cd "$work" && helm template "$@") >"$work/$out.yaml" 2>"$work/$out.err"; }
argo_row() {
  local out=$1 app=$2 repo ref
  shift 2
  if [[ $(row "$app" chartPath) != null ]]; then
    # Wrapper chart (ADR-060): the upstream chart is vendored in charts/.
    ref=("$PWD/$(row "$app" chartPath)")
  else
    repo=$(row "$app" chartRepo)
    ref=("$(row "$app" chart)" --repo "$repo" --version "$(row "$app" chartVersion)")
    [[ $repo == https://* ]] || ref=("oci://$repo/$(row "$app" chart)" --version "$(row "$app" chartVersion)")
  fi
  # clusterParams rows get global.* from the ApplicationSet (ADR-037).
  [[ $(row "$app" clusterParams) == true ]] && set -- --set global.baseDomain=example.test "$@"
  render "$out" "$app" "${ref[@]}" -n "$(row "$app" namespace)" \
    -f "$PWD/$(row "$app" valuesPath)/$(row "$app" valueFile)" "$@"
}

v=$PWD/terraform/helm-values
esop=$(awk -F'"' '/eso_sops_provider_chart_version *=/ {print $2}' terraform/eso-sops-provider.tf)
declare -A pids
render argocd argocd argo-cd --repo https://argoproj.github.io/argo-helm --version "$(version terraform/argocd.tf argocd)" -n argocd --set dex.enabled=false -f "$v/argocd-resources.yaml" & pids[argocd]=$!
render external-secrets external-secrets external-secrets --repo https://charts.external-secrets.io --version "$(version terraform/external-secrets.tf external_secrets)" -n external-secrets -f "$v/external-secrets-resources.yaml" & pids[external-secrets]=$!
render sops-secrets-operator sops-secrets-operator sops-secrets-operator --repo https://isindir.github.io/sops-secrets-operator/ --version "$(version terraform/sops-secrets-operator.tf sops_secrets_operator)" -n sops -f "$v/sops-secrets-operator-resources.yaml" & pids[sops-secrets-operator]=$!
render eso-sops-provider eso-sops-provider oci://ghcr.io/vymarkov/charts/eso-sops-provider --version "$esop" -n eso-sops-provider-system & pids[eso-sops-provider]=$!
# Wrapper charts (ADR-060): render each with its binding switch off and on.
declare -A wrapper_rows=([cnpg-operator]=platform-cnpg-operator [arc-controller]=platform-gha-runner-scale-set-controller [arc-runners]=self-hosted-github-runners [reloader]=platform-reloader [pocket-id-operator]=platform-pocket-id-operator [postgresql]=platform-cnpg-cluster-helm)
# A wrapper renders whatever charts/ holds: Chart.yaml, Chart.lock and the
# vendored archive must name the same upstream version.
for app in "${wrapper_rows[@]}"; do
  dir=$(row "$app" chartPath)
  dep=$(yq -r '.dependencies[0] | .name + "-" + .version' "$dir/Chart.yaml")
  [[ $(yq -r '.dependencies[0] | .name + "-" + .version' "$dir/Chart.lock") == "$dep" && $(ls "$dir/charts") == "$dep.tgz" ]] ||
    fail "$dir: Chart.yaml, Chart.lock and charts/ disagree on $dep; run helm dependency update"
done
for service in "${!wrapper_rows[@]}"; do
  on=(--set resourcePolicy.enabled=true)
  [[ $service == arc-runners ]] && on=(--set resourcePolicy.runners.enabled=true --set resourcePolicy.listener.enabled=true)
  argo_row "$service-off" "${wrapper_rows[$service]}" & pids[$service-off]=$!
  argo_row "$service" "${wrapper_rows[$service]}" "${on[@]}" & pids[$service]=$!
done

declare -A app_rows=([pocket-id]=platform-pocket-id [atuin]=app-atuin [jellyfin]=app-jellyfin [plex]=app-plex [vaultwarden]=app-vaultwarden [onetimesecret]=app-onetimesecret [t3-relay]=app-t3-relay [forgejo]=app-forgejo [coder]=platform-coder)
# Each binding sits in the app's values.yaml behind enabled: false.
flag() { [[ $1 == forgejo || $1 == coder ]] && echo resourcePolicy.enabled || echo rawResources.resource-policy.enabled; }
for service in "${!app_rows[@]}"; do
  args=()
  if [[ $service == jellyfin || $service == plex ]]; then
    args+=(-f "$PWD/argocd/apps/$service/values-k3d.yaml")
  fi
  argo_row "$service-off" "${app_rows[$service]}" "${args[@]}" & pids[$service-off]=$!
  argo_row "$service" "${app_rows[$service]}" "${args[@]}" --set "$(flag "$service")=true" & pids[$service]=$!
done
for service in "${!pids[@]}"; do
  wait "${pids[$service]}" || fail "helm template $service: $(cat "$work/$service.err")"
done
for service in "${!app_rows[@]}"; do
  [[ -z $(yq 'select(.kind == "ValidatingAdmissionPolicyBinding") | .metadata.name' "$work/$service-off.yaml") ]] ||
    fail "$service renders its binding while enabled is false"
done

# values-backup.yaml replaces extraDeploy, so it must keep the binding item too.
f=$PWD/argocd/apps/forgejo
argo_row forgejo-backup app-forgejo -f "$f/values-k3d.yaml" -f "$f/values-backup.yaml" --set resourcePolicy.enabled=true ||
  fail "helm template forgejo-backup: $(cat "$work/forgejo-backup.err")"
[[ $(yq 'select(.kind == "ValidatingAdmissionPolicyBinding") | .metadata.name' "$work/forgejo-backup.yaml") == require-pod-resources-forgejo ]] ||
  fail "values-backup.yaml drops the Forgejo binding"

# ARC generates the listener Pod from the scale-set CR rather than a workload
# template. These are the labels assigned by ARC 0.15.1's resource builder.
yq 'select(.kind == "AutoscalingRunnerSet") | {
    "kind": "Pod", "metadata": {"name": "listener", "namespace": "arc-systems", "labels": {
      "app.kubernetes.io/component": "runner-scale-set-listener",
      "actions.github.com/scale-set-name": .metadata.name,
      "actions.github.com/scale-set-namespace": .metadata.namespace}},
    "spec": .spec.listenerTemplate.spec}' "$work/arc-runners.yaml" >"$work/arc-listener.yaml"

check_binding() {
  local service=$1 namespace=$2 templates=$3 binding=$4
  validate_binding "$binding" || fail "$service binding scope"
  jq -e --arg namespace "$namespace" --arg service "$service" '
    .metadata.name == ("require-pod-resources-" + $service) and
    .spec.matchResources.namespaceSelector == {matchLabels: {"kubernetes.io/metadata.name": $namespace}}
  ' <<<"$binding" >/dev/null || fail "$service namespace selector"

  jq --argjson binding "$binding" --arg ns "$namespace" '
    def template: .spec.jobTemplate.spec.template // .spec.template // (select(.kind == "Pod"));
    $binding.spec.matchResources.objectSelector.matchLabels as $labels |
    [ .[] | . as $workload | template | select(.spec.containers) | {
      name: $workload.metadata.name,
      selected: (($workload.metadata.namespace // $ns) == $ns and
        (.metadata.labels as $actual | all($labels | to_entries[]; $actual[.key] == .value))),
      containers: (.spec.containers + [.spec.initContainers[]? | select(.restartPolicy == "Always")])
    } ] |
    if length == 0 or any(.[]; .selected | not) then error("binding does not match all rendered Pod templates") else . end
  ' <<<"$templates" >"$work/$service.selected.json" || fail "$service binding does not match its Pod templates"
}

declare -A platform_namespaces=([argocd]=argocd [external-secrets]=external-secrets [eso-sops-provider]=eso-sops-provider-system [sops-secrets-operator]=sops)
for service in "${!platform_namespaces[@]}"; do
  binding=$(json "$policy_dir/bindings/$service.yaml" | jq -ec 'if length == 1 then .[0] else error("expected one binding") end')
  check_binding "$service" "${platform_namespaces[$service]}" "$(json "$work/$service.yaml")" "$binding"
done
named() { jq -ec --arg n "require-pod-resources-$2" '[.[] | select(.kind == "ValidatingAdmissionPolicyBinding" and .metadata.name == $n)] | if length == 1 then .[0] else error("expected one binding") end' <<<"$(json "$work/$1.yaml")"; }
for service in "${!wrapper_rows[@]}"; do
  [[ -z $(yq 'select(.kind == "ValidatingAdmissionPolicyBinding") | .metadata.name' "$work/$service-off.yaml") ]] ||
    fail "$service renders its binding while it is off"
done
declare -A wrapper_namespaces=([cnpg-operator]=cnpg-system [arc-controller]=arc-systems [reloader]=reloader [pocket-id-operator]=pocket-id-operator-system)
for service in "${!wrapper_namespaces[@]}"; do
  check_binding "$service" "${wrapper_namespaces[$service]}" "$(json "$work/$service.yaml")" "$(named "$service" "$service")"
done
check_binding arc-listener arc-systems "$(json "$work/arc-listener.yaml")" "$(named arc-runners arc-listener)"
# Runner and PostgreSQL Pods are operator-generated: check the binding itself.
binding=$(named arc-runners arc-runners)
validate_binding "$binding" && jq -e '.spec.matchResources.namespaceSelector.matchLabels."kubernetes.io/metadata.name" == "arc-runners" and
  .spec.matchResources.objectSelector.matchLabels."actions.github.com/scale-set-name" == "gha-runners"' <<<"$binding" >/dev/null || fail "arc-runners binding"
binding=$(named postgresql postgresql)
validate_binding "$binding" && jq -e '.spec.matchResources.namespaceSelector.matchLabels."kubernetes.io/metadata.name" == "postgresql" and
  .spec.matchResources.objectSelector.matchLabels == {"cnpg.io/cluster": "postgresql"}' <<<"$binding" >/dev/null || fail "postgresql binding"
for service in "${!app_rows[@]}"; do
  templates=$(json "$work/$service.yaml")
  binding=$(jq -ec '[.[] | select(.kind == "ValidatingAdmissionPolicyBinding")] | if length == 1 then .[0] else error("expected one binding") end' <<<"$templates")
  check_binding "$service" "$(row "${app_rows[$service]}" namespace)" "$templates" "$binding"
done

one_binding() { jq -ec '[.[] | select(.kind == "ValidatingAdmissionPolicyBinding")] | if length == 1 then .[0] else error("expected one binding") end' <<<"$1"; }
no_binding() { [[ -z $(yq 'select(.kind == "ValidatingAdmissionPolicyBinding") | .metadata.name' "$work/$1.yaml") ]] || fail "$1 renders its binding while it is off"; }

# Kustomize apps list their binding file in kustomization.yaml only once it is
# enabled. Pods the operator creates are not in the build; the operator's are.
for app in app-homepage platform-cloudflare-operator; do
  dir=$(row "$app" sourcePath) service=$(basename "$(row "$app" sourcePath)")
  kustomize build "$dir" >"$work/$service.yaml" || fail "kustomize build $dir"
  no_binding "$service"
  check_binding "$service" "$(row "$app" namespace)" "$(json "$work/$service.yaml")" "$(json "$dir/resource-policy-binding.yaml" | jq -ec '.[0]')"
done

# Local charts gate a template on resourcePolicy.enabled.
for chart in verdaccio cloudflare-public-edge; do
  app=$([[ $chart == verdaccio ]] && echo app-verdaccio || echo platform-cloudflare-public-edge)
  ns=$(row "$app" namespace)
  render "$chart-off" "$chart" "$PWD/helm/charts/$chart" -n "$ns" || fail "helm template $chart: $(cat "$work/$chart-off.err")"
  no_binding "$chart-off"
  render "$chart" "$chart" "$PWD/helm/charts/$chart" -n "$ns" --set resourcePolicy.enabled=true || fail "helm template $chart: $(cat "$work/$chart.err")"
done
check_binding verdaccio platform-apps "$(json "$work/verdaccio.yaml")" "$(one_binding "$(json "$work/verdaccio.yaml")")"
# cloudflared and the T3 Relay database Pods are operator-generated: check the
# binding itself; their labels are verified live before enabling (rollout plan).
binding=$(one_binding "$(json "$work/cloudflare-public-edge.yaml")")
validate_binding "$binding" && jq -e '.metadata.name == "require-pod-resources-cloudflare-public-tunnel" and
  .spec.matchResources.objectSelector.matchLabels == {"cfargotunnel.com/app": "cloudflared", "cfargotunnel.com/tunnel": "homelab-public"}' <<<"$binding" >/dev/null ||
  fail "cloudflare-public-edge binding"
argo_row t3-relay-db app-t3-relay --set rawResources.resource-policy-db.enabled=true || fail "helm template t3-relay-db: $(cat "$work/t3-relay-db.err")"
binding=$(jq -ec '[.[] | select(.metadata.name == "require-pod-resources-t3-relay-db")] | .[0]' <<<"$(json "$work/t3-relay-db.yaml")")
validate_binding "$binding" && jq -e '.spec.matchResources.objectSelector.matchLabels == {"cnpg.io/cluster": "t3-relay-db"}' <<<"$binding" >/dev/null ||
  fail "t3-relay-db binding"

# Phase 1 chart resources are ready for sandbox trials. Later services have
# selectors prepared, but each still has to pass its own rollout gate.
for service in "${!platform_namespaces[@]}" cnpg-operator arc-controller arc-listener pocket-id; do
  jq -r '.[] | .name as $name | .containers[] |
    [$name, .name, .resources.requests.cpu // "-", .resources.requests.memory // "-", .resources.limits.cpu // "-", .resources.limits.memory // "-"] | join(" ")' \
    "$work/$service.selected.json" | awk '
    function q(s, unit) { if (s !~ /^[0-9.]+(m|Ki|Mi|Gi)?$/) return -1; unit=s; gsub(/[0-9.]/, "", unit); return (s+0)*(unit=="m"?.001:unit=="Ki"?1024:unit=="Mi"?1048576:unit=="Gi"?1073741824:1) }
    { for (i=3; i<=6; i++) if (q($i)<0) { print; bad=1; next } }
    q($3)>q($5) || q($4)>q($6) { print; bad=1 }
    END { exit bad || NR==0 }' >&2 || fail "$service has non-compliant app containers or sidecars"
done
echo "check-pod-resource-policy: ok"
