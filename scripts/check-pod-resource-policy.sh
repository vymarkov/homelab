#!/usr/bin/env bash
# Static checks for the Pod resource policy (ADR-060): the policy and binding, the
# set of labeled namespaces, and the resources of every container the charts render
# into a labeled namespace. Needs helm, kustomize, yq and network for the charts.
set -euo pipefail
export LC_ALL=C  # stable sort order
root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
fail() { echo "check-pod-resource-policy: $*" >&2; exit 1; }
want() { yq -e "$2" <<<"$1" >/dev/null 2>&1 || fail "$3"; }
features=argocd/config/features.yaml
row() { yq -r ".[] | select(.name == \"$1\") | .$2" "$features"; }

# --- policy and binding ---
built=$(kustomize build argocd/platform/pod-resource-policy)
[[ $(yq -N '.kind + "/" + .metadata.name' <<<"$built" | sort | paste -sd, -) == ValidatingAdmissionPolicy/require-pod-resources,ValidatingAdmissionPolicyBinding/require-pod-resources-enforce ]] || fail "exactly one policy and one binding"
p=$(yq 'select(.kind == "ValidatingAdmissionPolicy") | .spec' <<<"$built")
b=$(yq 'select(.kind == "ValidatingAdmissionPolicyBinding") | .spec' <<<"$built")
[[ $(yq -r .failurePolicy <<<"$p") == Fail ]] || fail "failurePolicy must be Fail"
[[ $(yq -r '.matchConstraints.resourceRules[] | (.resources | join("+")) + ":" + (.operations | join("+"))' <<<"$p" | paste -sd' ' -) == "pods:CREATE+UPDATE pods/resize:UPDATE" ]] || fail "rules must be pods CREATE+UPDATE and pods/resize UPDATE"
want "$p" '(.validations | length) == 2' "two validations"
for list in containers initContainers; do
  e=$(LIST="variables.$list.all(" yq -r '.validations[].expression | select(contains(strenv(LIST)))' <<<"$p")
  for r in cpu memory; do
    for part in "'$r' in c.resources.requests" "'$r' in c.resources.limits" "!quantity(c.resources.requests['$r']).isGreaterThan(quantity(c.resources.limits['$r']))"; do
      [[ $e == *"$part"* ]] || fail "$list: missing $part"
    done
  done
done
want "$b" '.policyName == "require-pod-resources" and (.validationActions | length) == 1 and .validationActions[0] == "Deny"' "binding must Deny with require-pod-resources"
[[ $(yq -o=json -I0 .matchResources <<<"$b") == '{"namespaceSelector":{"matchLabels":{"resource-policy":"enforce-resources"}}}' ]] || fail "binding must select only resource-policy=enforce-resources"
[[ $(row platform-pod-resource-policy enabled) == true && $(row platform-pod-resource-policy createNamespace) == false ]] || fail "row must be on in the base, no namespace creation"
for f in argocd/config/*.yaml; do
  [[ $f == "$features" ]] || [[ $(yq '[.[] | select(.name == "platform-pod-resource-policy")] | length' "$f") == 0 ]] || fail "$f must not override the policy row"
done

# --- labeled namespaces: phase 1 only ---
tf_want=kubernetes_labels.argocd_resource_policy,kubernetes_labels.external_secrets_resource_policy,kubernetes_namespace_v1.arc_systems,kubernetes_namespace_v1.eso_sops_provider,kubernetes_namespace_v1.pocket_id,kubernetes_namespace_v1.sops
git_want=cnpg-system
tf_labeled=$(awk '/^resource "/ {r = $2 "." $3; gsub(/"/, "", r)} /"resource-policy"[[:space:]]*=/ {print r}' terraform/*.tf | sort | paste -sd, -)
[[ $tf_labeled == "$tf_want" ]] || fail "Terraform labels: $tf_labeled"
[[ $(yq -N 'select(.metadata.labels["resource-policy"] == "enforce-resources") | .metadata.name' argocd/bootstrap/namespaces.yaml) == "$git_want" ]] || fail "namespaces.yaml must label exactly: ${git_want:-nothing}"
want "$(yq 'select(.metadata.name == "cnpg-system")' argocd/bootstrap/namespaces.yaml)" '.metadata.annotations["argocd.argoproj.io/sync-options"] == "Prune=false,Delete=false"' "cnpg-system must survive a prune"
[[ $(row platform-cnpg-operator createNamespace) == false ]] || fail "platform-cnpg-operator must not create cnpg-system"

# --- every container in a labeled namespace ---
version() { awk -v r="resource \"helm_release\" \"$2\"" 'index($0, r) {f = 1} f && $1 == "version" {gsub(/"/, "", $3); print $3; exit}' "$1"; }
render() { local out=$1; shift; helm template "$@" >"$work/$out.yaml" 2>"$work/$out.err"; }
argo_row() { # <out> <row>: the chart reference as the ApplicationSet builds it
  local repo; repo=$(row "$2" chartRepo)
  local ref=("$(row "$2" chart)" --repo "$repo"); [[ $repo == https://* ]] || ref=("oci://$repo/$(row "$2" chart)")
  render "$1" "$2" "${ref[@]}" --version "$(row "$2" chartVersion)" -n "$(row "$2" namespace)" -f "$(row "$2" valuesPath)/$(row "$2" valueFile)"
}
grep -Pzq 'dex = \{\s*enabled = false' terraform/argocd.tf && ! grep -q commitServer terraform/argocd.tf || fail "dex or commitServer is on: give it resources and render it here"
v=terraform/helm-values
esop=$(awk -F'"' '/eso_sops_provider_chart_version *=/ {print $2}' terraform/eso-sops-provider.tf)
declare -A pids
render argocd argocd argo-cd --repo https://argoproj.github.io/argo-helm --version "$(version terraform/argocd.tf argocd)" -n argocd --set dex.enabled=false -f $v/argocd-resources.yaml & pids[argocd]=$!
render external-secrets external-secrets external-secrets --repo https://charts.external-secrets.io --version "$(version terraform/external-secrets.tf external_secrets)" -n external-secrets -f $v/external-secrets-resources.yaml & pids[external-secrets]=$!
render sops sops-secrets-operator sops-secrets-operator --repo https://isindir.github.io/sops-secrets-operator/ --version "$(version terraform/sops-secrets-operator.tf sops_secrets_operator)" -n sops -f $v/sops-secrets-operator-resources.yaml & pids[sops]=$!
render eso-sops-provider eso-sops-provider oci://ghcr.io/vymarkov/charts/eso-sops-provider --version "$esop" -n eso-sops-provider-system & pids[eso-sops-provider]=$!
argo_row cnpg platform-cnpg-operator & pids[cnpg]=$!
argo_row arc platform-gha-runner-scale-set-controller & pids[arc]=$!
argo_row pocket-id platform-pocket-id & pids[pocket-id]=$!
for name in "${!pids[@]}"; do wait "${pids[$name]}" || fail "helm template $name: $(cat "$work/$name.err")"; done
# The listener Pod is built by the ARC controller, not rendered by a chart.
yq '{"kind": "Pod", "metadata": {"name": "listener"}, "spec": .listenerTemplate.spec}' argocd/platform/gha-runner-scale-set/values.yaml >"$work/listener.yaml"

# name requests.cpu requests.memory limits.cpu limits.memory, "-" when missing
containers='select(.spec.template.spec.containers or .spec.jobTemplate or .kind == "Pod") | .kind + "/" + .metadata.name as $w
  | (.spec.jobTemplate.spec.template.spec // .spec.template.spec // .spec) | ((.containers // []) + (.initContainers // []))[]
  | $w + "/" + .name + " " + (.resources.requests.cpu // "-") + " " + (.resources.requests.memory // "-") + " " + (.resources.limits.cpu // "-") + " " + (.resources.limits.memory // "-")'
declare -A count=([argocd]=8 [external-secrets]=3 [sops]=1 [eso-sops-provider]=1 [cnpg]=1 [arc]=1 [pocket-id]=1 [listener]=1)
for name in "${!count[@]}"; do
  yq -N "$containers" "$work/$name.yaml" >"$work/$name.txt"
  [[ $(grep -c . "$work/$name.txt") == "${count[$name]}" ]] || fail "$name: want ${count[$name]} containers, got: $(cat "$work/$name.txt")"
  awk -v n="$name" '
    function q(s, u) { if (s !~ /^[0-9.]+(m|Ki|Mi|Gi)?$/) return -1; u = s; gsub(/[0-9.]/, "", u); return (s + 0) * (u == "m" ? 0.001 : u == "Ki" ? 1024 : u == "Mi" ? 1048576 : u == "Gi" ? 1073741824 : 1) }
    { for (i = 2; i <= 5; i++) if (q($i) < 0) { print n ": " $0; bad = 1; next } }
    q($2) > q($4) || q($3) > q($5) { print n ": request above limit: " $0; bad = 1 }
    END { exit bad }' "$work/$name.txt" >&2 || fail "$name: a container would be denied"
done
echo "check-pod-resource-policy: ok"
