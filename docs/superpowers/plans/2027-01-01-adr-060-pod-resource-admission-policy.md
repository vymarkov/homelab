# ADR-060 Pod Resource Admission Policy Implementation Plan

> Historical plan for namespace-wide admission. Use the [amended ADR](../../decisions/ADR-060-pod-resource-admission-policy.md) and [rollout plan](../../rollouts/ADR-060-pod-resource-admission-policy.md) for the service-binding implementation.

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans
> (or superpowers:subagent-driven-development) to implement this plan task by
> task. Repo skills: `testing-app-changes`, `terraform-skill`,
> `committing-and-pushing`, `ponytail-review`, `writing-an-adr` (step 5).
> Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Seven critical namespaces refuse Pods without CPU and memory requests
and limits, and every component in them already complies.

**Architecture:** One always-on Argo row applies a native
ValidatingAdmissionPolicy and its binding. Resources land first, namespace labels
second, as two stages of one PR.

**Tech Stack:** `admissionregistration.k8s.io/v1`, CEL, Argo CD ApplicationSet,
Terraform and `terraform test`, bash with `helm`, `kustomize` and `yq` from mise.

**Spec:** [2027-01-01-adr-060-pod-resource-admission-policy-design.md](../specs/2027-01-01-adr-060-pod-resource-admission-policy-design.md)
(read R1–R9 and "Owner input" first).
**Decision record:** [ADR-060](../../decisions/ADR-060-pod-resource-admission-policy.md).

## Global Constraints

- One PR from `t3/adr-060-pod-resources`, on Forgejo. Merge only with the owner's
  explicit approval, and with a **merge commit**: consumers pin `RESOURCES_SHA`.
- No production apply, no change to `homelab-infra`.
- Label: `resource-policy: enforce-resources`. Only these seven: `arc-systems`,
  `eso-sops-provider-system`, `pocket-id`, `argocd`, `cnpg-system`, `sops`,
  `external-secrets`.
- No label in any commit before Task 5.
- No new Terraform variable and no `variable` under `examples/`.
- Labels live in Git or Terraform (ADR-033). `kubectl label` is allowed only on
  the throwaway namespace `adr060-test`.
- Do not recreate the sandbox, and do not delete or rename a Tailscale Ingress.

The code below was run in a scratch clone of `7910bdbd`: both stages pass their
checks, and the Terraform test fails before Task 5 and passes after it.

## File map

| File | Change | Task |
| --- | --- | --- |
| `argocd/platform/pod-resource-policy/{kustomization,policy,binding}.yaml` | new | 1 |
| `argocd/config/features.yaml` | policy row; `createNamespace` on CNPG | 1, 3 |
| `scripts/check-features-overlays.sh` | allowlists; CNPG comparison | 1, 3 |
| `scripts/check-pod-resource-policy.sh` | new | 1, 3, 5 |
| `terraform/helm-values/*-resources.yaml` | three new files | 2 |
| `terraform/argocd.tf`, `external-secrets.tf`, `sops-secrets-operator.tf` | values; labels | 2, 5 |
| `argocd/platform/cnpg-operator/values.yaml` | resources | 2 |
| `argocd/platform/gha-runner-scale-set/values.yaml` | listener resources | 2 |
| `argocd/bootstrap/namespaces.yaml` | `cnpg-system`; its label | 3, 5 |
| `.github/workflows/helm-charts.yaml` | run the check | 4 |
| ADR-060, `terraform-k8s.md`, `adding-an-app`, `TODO.md` | amendment, touchpoints | 4 |
| `terraform/{gha-runners,eso-sops-provider,pocket-id}.tf` | labels | 5 |
| `terraform/tests/pod_resource_policy.tftest.hcl` | new | 5 |
| `docs/rollouts/ADR-060-pod-resource-admission-policy.md` | new | 11 |

---

## Resources stage

### Task 1: Policy, binding and row

**Produces:** row `platform-pod-resource-policy`; policy `require-pod-resources`;
binding `require-pod-resources-enforce`.

- [ ] **Step 1: Write the check** `scripts/check-pod-resource-policy.sh`
  (`chmod +x`). `tf_want` and `git_want` stay empty until Task 5: nothing may be
  labeled yet. Do not commit it before Task 3, when it first passes.

```bash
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
tf_want=
git_want=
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
```

- [ ] **Step 2: Run** `mise exec -- bash scripts/check-pod-resource-policy.sh`.
  Expect FAIL from `kustomize`: the directory does not exist.
- [ ] **Step 3: Create the three manifests.**

`argocd/platform/pod-resource-policy/kustomization.yaml`:

```yaml
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization
resources:
  - policy.yaml
  - binding.yaml
```

`policy.yaml`:

```yaml
apiVersion: admissionregistration.k8s.io/v1
kind: ValidatingAdmissionPolicy
metadata:
  name: require-pod-resources
spec:
  failurePolicy: Fail
  matchConstraints:
    resourceRules:
      - apiGroups: [""]
        apiVersions: ["v1"]
        operations: ["CREATE", "UPDATE"]
        resources: ["pods"]
        scope: Namespaced
      - apiGroups: [""]
        apiVersions: ["v1"]
        operations: ["UPDATE"]
        resources: ["pods/resize"]
        scope: Namespaced
  variables:
    - name: containers
      expression: "has(object.spec.containers) ? object.spec.containers : []"
    - name: initContainers
      expression: "has(object.spec.initContainers) ? object.spec.initContainers : []"
  validations:
    - expression: >-
        variables.containers.all(c,
          has(c.resources)
          && has(c.resources.requests) && has(c.resources.limits)
          && 'cpu' in c.resources.requests && 'memory' in c.resources.requests
          && 'cpu' in c.resources.limits && 'memory' in c.resources.limits
          && !quantity(c.resources.requests['cpu']).isGreaterThan(quantity(c.resources.limits['cpu']))
          && !quantity(c.resources.requests['memory']).isGreaterThan(quantity(c.resources.limits['memory']))
        )
      message: "Every container must set cpu and memory requests and limits, and requests must not exceed limits."
    - expression: >-
        variables.initContainers.all(c,
          has(c.resources)
          && has(c.resources.requests) && has(c.resources.limits)
          && 'cpu' in c.resources.requests && 'memory' in c.resources.requests
          && 'cpu' in c.resources.limits && 'memory' in c.resources.limits
          && !quantity(c.resources.requests['cpu']).isGreaterThan(quantity(c.resources.limits['cpu']))
          && !quantity(c.resources.requests['memory']).isGreaterThan(quantity(c.resources.limits['memory']))
        )
      message: "Every initContainer must set cpu and memory requests and limits, and requests must not exceed limits."
```

`binding.yaml`:

```yaml
apiVersion: admissionregistration.k8s.io/v1
kind: ValidatingAdmissionPolicyBinding
metadata:
  name: require-pod-resources-enforce
spec:
  policyName: require-pod-resources
  validationActions: ["Deny"]
  matchResources:
    namespaceSelector:
      matchLabels:
        resource-policy: enforce-resources
```

- [ ] **Step 4: Add the row** to `argocd/config/features.yaml`, before
  `platform-cnpg-operator`. No profile overlay mentions it.

```yaml
# Pod resource admission policy (ADR-060): cluster-scoped VAP and binding, on everywhere.
# A namespace opts in with the label resource-policy=enforce-resources in its owning
# config. Removing this row leaves both objects behind (preserveResourcesOnDeletion).
- name: platform-pod-resource-policy
  enabled: "true"
  autoSync: "true"
  sourceKind: directory
  sourcePath: argocd/platform/pod-resource-policy
  namespace: platform-system
  createNamespace: "false"
  wave: "-10"
```

- [ ] **Step 5: Allowlist the row** in the blocks that compare with `master`:

```bash
sed -i 's/"platform-pocket-id-clients"\]/"platform-pocket-id-clients", "platform-pod-resource-policy"]/; s/\.name != "platform-pocket-id-clients")) | sort_by/.name != "platform-pocket-id-clients" and .name != "platform-pod-resource-policy")) | sort_by/' scripts/check-features-overlays.sh
git diff --stat scripts/check-features-overlays.sh   # 8 insertions, 8 deletions
```

- [ ] **Step 6: Run** `mise exec -- bash scripts/check-features-overlays.sh --against origin/master`
  (ends in `ok`). Run the new check again: it now fails on `platform-cnpg-operator`
  or `cnpg-system`, which is Task 3.
- [ ] **Step 7: Commit** without the check script:
  `feat(policy): add the Pod resource admission policy (ADR-060)`.

### Task 2: Resources for the components

- [ ] **Step 1: Create the values files.**

`terraform/helm-values/argocd-resources.yaml`:

```yaml
# Resources for every container chart argo-cd renders here; argocd enforces them (ADR-060).
# Merged over the inline values in terraform/argocd.tf.
controller:
  resources:
    requests: {cpu: 250m, memory: 256Mi}
    limits: {cpu: 500m, memory: 512Mi}
server:
  resources:
    requests: {cpu: 50m, memory: 64Mi}
    limits: {cpu: 100m, memory: 128Mi}
repoServer:
  resources:
    requests: {cpu: 10m, memory: 64Mi}
    limits: {cpu: 50m, memory: 128Mi}
  copyutil:
    resources:
      requests: {cpu: 50m, memory: 64Mi}
      limits: {cpu: 100m, memory: 128Mi}
applicationSet:
  resources:
    requests: {cpu: 100m, memory: 128Mi}
    limits: {cpu: 100m, memory: 128Mi}
notifications:
  resources:
    requests: {cpu: 100m, memory: 128Mi}
    limits: {cpu: 100m, memory: 128Mi}
redis:
  resources:
    requests: {cpu: 100m, memory: 64Mi}
    limits: {cpu: 200m, memory: 128Mi}
redisSecretInit:
  resources:
    requests: {cpu: 100m, memory: 64Mi}
    limits: {cpu: 200m, memory: 128Mi}
```

`terraform/helm-values/external-secrets-resources.yaml`:

```yaml
# Resources for the three ESO Deployments; external-secrets enforces them (ADR-060).
resources:
  requests: {cpu: 10m, memory: 32Mi}
  limits: {cpu: 100m, memory: 128Mi}
webhook:
  resources:
    requests: {cpu: 10m, memory: 32Mi}
    limits: {cpu: 100m, memory: 128Mi}
certController:
  resources:
    requests: {cpu: 10m, memory: 32Mi}
    limits: {cpu: 100m, memory: 128Mi}
```

`terraform/helm-values/sops-secrets-operator-resources.yaml`:

```yaml
# Resources for the operator; sops enforces them (ADR-060).
resources:
  requests: {cpu: 10m, memory: 64Mi}
  limits: {cpu: 500m, memory: 128Mi}
```

- [ ] **Step 2: Wire them in**, and set the two Argo values files:

```diff
--- a/argocd/platform/cnpg-operator/values.yaml
+++ b/argocd/platform/cnpg-operator/values.yaml
@@ -1,3 +1,5 @@
 # CloudNativePG operator — Argo Application platform-cnpg-operator.
-# Chart defaults; add overrides as needed.
-{}
+# Resources: cnpg-system enforces them (ADR-060).
+resources:
+  requests: {cpu: 100m, memory: 100Mi}
+  limits: {cpu: 100m, memory: 200Mi}
--- a/argocd/platform/gha-runner-scale-set/values.yaml
+++ b/argocd/platform/gha-runner-scale-set/values.yaml
@@ -43,4 +43,14 @@ controllerServiceAccount:
   name: platform-gha-runner-scale-set-controller-gha-rs-controller
 
+# The listener runs in arc-systems, which enforces resources (ADR-060). ARC merges
+# this into its own container by name; another name would add a side-car.
+listenerTemplate:
+  spec:
+    containers:
+      - name: listener
+        resources:
+          requests: {cpu: 50m, memory: 64Mi}
+          limits: {cpu: 200m, memory: 128Mi}
+
 template:
   spec:
--- a/terraform/argocd.tf
+++ b/terraform/argocd.tf
@@ -393,5 +393,5 @@ resource "helm_release" "argocd" {
       }
     }
-  })]
+  }), file("${path.module}/helm-values/argocd-resources.yaml")]
 
   depends_on = [
--- a/terraform/external-secrets.tf
+++ b/terraform/external-secrets.tf
@@ -13,3 +13,5 @@ resource "helm_release" "external_secrets" {
   wait             = true
   timeout          = 600
+
+  values = [file("${path.module}/helm-values/external-secrets-resources.yaml")]
 }
--- a/terraform/sops-secrets-operator.tf
+++ b/terraform/sops-secrets-operator.tf
@@ -58,5 +58,5 @@ resource "helm_release" "sops_secrets_operator" {
       value = "/etc/sops-age-key-file/key"
     }]
-  })]
+  }), file("${path.module}/helm-values/sops-secrets-operator-resources.yaml")]
 
   depends_on = [kubernetes_secret_v1.sops_age_key_file]
```

  `dex` and `commitServer` get no values: neither renders. The listener values are
  the spec's open proposal; list them in the PR.
- [ ] **Step 3: Run** `mise exec -- terraform fmt -check -recursive terraform`, then
  validate (test setup only, no deployment):

```bash
(cd terraform && mise exec -- terraform init -backend=false -input=false >/dev/null && mise exec -- terraform validate)
```

- [ ] **Step 4: Commit** `feat(platform): set resources for Argo CD, ESO, SOPS, CNPG and the ARC listener`.

### Task 3: Move `cnpg-system` to Git

- [ ] **Step 1: Declare the namespace and stop the row creating it:**

```diff
--- a/argocd/bootstrap/namespaces.yaml
+++ b/argocd/bootstrap/namespaces.yaml
@@ -11,2 +11,11 @@ metadata:
     argocd.argoproj.io/sync-wave: "-1"
     argocd.argoproj.io/sync-options: Prune=false,Delete=false
+---
+# Moved from the platform-cnpg-operator row's CreateNamespace (ADR-060), so Git owns its labels.
+apiVersion: v1
+kind: Namespace
+metadata:
+  name: cnpg-system
+  annotations:
+    argocd.argoproj.io/sync-wave: "-1"
+    argocd.argoproj.io/sync-options: Prune=false,Delete=false
--- a/argocd/config/features.yaml
+++ b/argocd/config/features.yaml
@@ platform-cnpg-operator @@
   valueFile: values.yaml
   namespace: cnpg-system
+  createNamespace: "false"
   wave: "-5"
```

- [ ] **Step 2: Teach `check-features-overlays.sh` about the change.** It compares
  rows and rendered patches with `master`. In `current_norm` and in
  `render_patches`, replace `select(.name == "app-atuin")` with
  `select(.name == "app-atuin" or .name == "platform-cnpg-operator")`, and name
  ADR-060 in the comment above `secrets_removed`:

```bash
sed -i -e '/^current_norm=/s/select(.name == "app-atuin")/select(.name == "app-atuin" or .name == "platform-cnpg-operator")/' \
  -e 's/with(select(.name == "app-atuin"); .patch.spec.syncPolicy/with(select(.name == "app-atuin" or .name == "platform-cnpg-operator"); .patch.spec.syncPolicy/' \
  scripts/check-features-overlays.sh
```

- [ ] **Step 3: Run**, all must pass:

```bash
mise exec -- bash scripts/check-pod-resource-policy.sh      # check-pod-resource-policy: ok
mise exec -- bash scripts/check-features-overlays.sh --against origin/master   # ok
mise exec -- bash scripts/check-reloader-namespaces.sh
for p in bootstrap bootstrap-eso profiles/k3d-eso profiles/disaster-recovery-test; do
  mise exec -- kustomize build "argocd/$p" | grep -c 'name: cnpg-system$'; done   # at least 1 each
```

- [ ] **Step 4: Prove the check can fail.** One at a time, and restore after each:
  `failurePolicy: Ignore`; `pods/*` for `pods/resize`; remove the CNPG `limits`
  line; add the label to `homepage` in `terraform/homepage.tf`. Each exits 1 with
  a message that names the problem.
- [ ] **Step 5: Commit** with the check script:
  `feat(cnpg): own the cnpg-system namespace in Git (ADR-060)`.

### Task 4: CI, ADR amendment and docs

- [ ] **Step 1: CI.** In `.github/workflows/helm-charts.yaml` add
  `./scripts/check-pod-resource-policy.sh` after `./scripts/check-playwright-mcp.sh`,
  and add to **both** `paths` lists: `scripts/check-pod-resource-policy.sh`,
  `argocd/platform/**`, `argocd/bootstrap/namespaces.yaml`, and `terraform/**` in
  place of the two single `terraform/*.tf` entries (a label can appear in any file).
  Then run `mise exec -- bash scripts/check-fork-safe-workflows.sh`.
- [ ] **Step 2: ADR.** Append `## Amendment (2027-01-01): implementation findings`.
  Leave the status line alone. Mark each changed place "(Amendment 2027-01-01)".
  - **A1 (T2).** A missing request is copied from the limit before admission, so
    such a Pod is admitted. Missing limits and missing `resources` are denied. A
    request above its limit gets the built-in error.
  - **A2 (baseline table, decision 6).** `arc-systems` also hosts the ARC listener,
    absent during the inventory. It gets resources before the label.
  - **A3 (T3).** k3s `v1.32.5` has no `pods/resize`. That test needs Kubernetes
    1.33 or newer.
  - **A4 (decision 7).** Never downgrade straight past this release. Return to
    `RESOURCES_SHA` first, so the `cnpg-system` label is gone before the operator
    loses its resources.
- [ ] **Step 3: Docs.** In `docs/best-practices/terraform-k8s.md`, "`atuin` is the
  one Git-owned exception" becomes "`atuin` and `cnpg-system` (ADR-060) are the
  Git-owned exceptions". In the `adding-an-app` skill, section 3, add: "**Labeled
  namespaces (ADR-060).** Every container and init container in a namespace with
  `resource-policy=enforce-resources` sets CPU and memory requests and limits;
  extend `scripts/check-pod-resource-policy.sh` for a new one." In `TODO.md`, add
  a row for ADR-060 phase 2 that links the ADR's non-compliant table.
- [ ] **Step 4: Commit** `docs(adr): record ADR-060 findings and run its check in CI`.
- [ ] **Step 5: Record `RESOURCES_SHA`** = `git rev-parse HEAD`. Do not rebase or
  amend after this point. If a fix is needed later, recompute it and say so in the PR.

---

## Labels stage

### Task 5: Label the seven namespaces

- [ ] **Step 1: Write the failing test** `terraform/tests/pod_resource_policy.tftest.hcl`:

```hcl
# ADR-060: resource-policy labels on the phase 1 namespaces Terraform reaches, and
# no label while the component is off. Plan-only, every provider mocked.

mock_provider "kubernetes" {}
mock_provider "helm" {}
mock_provider "random" {}
mock_provider "tailscale" {}
mock_provider "aws" {}
mock_provider "coderd" {}
mock_provider "argocd" {}
mock_provider "cloudflare" {}
mock_provider "tls" {}

override_module {
  target = module.cursor_self_hosted_agents
  outputs = {
    deploy             = false
    enabled_incomplete = false
    namespace          = "cursor-agents"
    machine_names      = []
  }
}

# Same baseline as pocketid_clients.tftest.hcl.
variables {
  tailscale_oauth_client_id      = "test-id"
  tailscale_oauth_client_secret  = "test-secret"
  argocd_enabled                 = true
  base_domain                    = "example.test"
  pocketid_api_token             = "00000000-0000-0000-0000-000000000000"
  object_storage_enabled         = true
  object_storage_bucket          = "argocd"
  object_storage_buckets         = ["argocd", "verdaccio", "forgejo-data", "forgejo-backup"]
  postgresql_backup_enabled      = false
  verdaccio_enabled              = true
  verdaccio_htpasswd             = "test:$2y$05$testtesttesttesttesttu"
  verdaccio_s3_endpoint          = "http://s3.test"
  verdaccio_s3_region            = "test"
  verdaccio_s3_bucket            = "verdaccio"
  verdaccio_s3_access_key_id     = "test"
  verdaccio_s3_secret_access_key = "test"
  github_actions_runners_enabled = true
  gha_runner_github_token        = "test"
}

run "phase_1_labels" {
  command = plan

  variables {
    sops_secrets_operator_enabled = true
    sops_age_private_key          = "test"
    external_secrets_enabled      = true
    eso_sops_provider_enabled     = true
    secrets_repo_clone_url        = "https://example.test/secrets.git"
    secrets_repo_read_token       = "test"
  }

  assert {
    condition = alltrue([for labels in [
      kubernetes_namespace_v1.arc_systems[0].metadata[0].labels,
      kubernetes_namespace_v1.eso_sops_provider[0].metadata[0].labels,
      kubernetes_namespace_v1.pocket_id[0].metadata[0].labels,
      kubernetes_namespace_v1.sops[0].metadata[0].labels,
      kubernetes_labels.argocd_resource_policy[0].labels,
      kubernetes_labels.external_secrets_resource_policy[0].labels,
    ] : labels["resource-policy"] == "enforce-resources"])
    error_message = "every phase 1 namespace must carry resource-policy=enforce-resources"
  }
  assert {
    condition = (
      kubernetes_labels.argocd_resource_policy[0].metadata[0].name == "argocd" &&
      kubernetes_labels.external_secrets_resource_policy[0].metadata[0].name == "external-secrets"
    )
    error_message = "the labels must target the chart-created namespaces"
  }
}

run "no_label_without_the_component" {
  command = plan

  variables {
    external_secrets_enabled      = false
    sops_secrets_operator_enabled = false
  }

  assert {
    condition     = length(kubernetes_labels.external_secrets_resource_policy) == 0 && length(kubernetes_namespace_v1.sops) == 0
    error_message = "a disabled component must leave no label resource"
  }
}
```

- [ ] **Step 2: Run it**, expect `0 passed, 1 failed, 1 skipped` (undeclared
  resource). Check the count every time: with a wrong `-filter` path Terraform
  prints `Success! 0 passed`.

```bash
(cd terraform && mise exec -- terraform test -no-color -filter=tests/pod_resource_policy.tftest.hcl)
```

- [ ] **Step 3: Add the labels**, and fill `tf_want` and `git_want` in the check:

```diff
--- a/argocd/bootstrap/namespaces.yaml
+++ b/argocd/bootstrap/namespaces.yaml
@@ -17,4 +17,6 @@ kind: Namespace
 metadata:
   name: cnpg-system
+  labels:
+    resource-policy: enforce-resources
   annotations:
     argocd.argoproj.io/sync-wave: "-1"
--- a/scripts/check-pod-resource-policy.sh
+++ b/scripts/check-pod-resource-policy.sh
@@ -37,6 +37,6 @@ done
 
 # --- labeled namespaces: phase 1 only ---
-tf_want=
-git_want=
+tf_want=kubernetes_labels.argocd_resource_policy,kubernetes_labels.external_secrets_resource_policy,kubernetes_namespace_v1.arc_systems,kubernetes_namespace_v1.eso_sops_provider,kubernetes_namespace_v1.pocket_id,kubernetes_namespace_v1.sops
+git_want=cnpg-system
 tf_labeled=$(awk '/^resource "/ {r = $2 "." $3; gsub(/"/, "", r)} /"resource-policy"[[:space:]]*=/ {print r}' terraform/*.tf | sort | paste -sd, -)
 [[ $tf_labeled == "$tf_want" ]] || fail "Terraform labels: $tf_labeled"
--- a/terraform/argocd.tf
+++ b/terraform/argocd.tf
@@ -401,4 +401,21 @@ resource "helm_release" "argocd" {
 }
 
+# The chart creates this namespace, so only the label is managed here (as
+# kubernetes_labels.tailscale_system_psa). After the release: resources first (ADR-060).
+resource "kubernetes_labels" "argocd_resource_policy" {
+  count = var.argocd_enabled ? 1 : 0
+
+  api_version = "v1"
+  kind        = "Namespace"
+  metadata {
+    name = "argocd"
+  }
+  labels = {
+    "resource-policy" = "enforce-resources"
+  }
+
+  depends_on = [helm_release.argocd]
+}
+
 # Private clone credentials for Application/ApplicationSet sources, any Git
 # host over HTTPS. Set argocd_github_token via sops in the deployment tfvars
--- a/terraform/eso-sops-provider.tf
+++ b/terraform/eso-sops-provider.tf
@@ -30,4 +30,7 @@ resource "kubernetes_namespace_v1" "eso_sops_provider" {
   metadata {
     name = local.eso_sops_provider_namespace
+    labels = {
+      "resource-policy" = "enforce-resources"
+    }
   }
 }
--- a/terraform/external-secrets.tf
+++ b/terraform/external-secrets.tf
@@ -16,2 +16,19 @@ resource "helm_release" "external_secrets" {
   values = [file("${path.module}/helm-values/external-secrets-resources.yaml")]
 }
+
+# The chart creates this namespace, so only the label is managed here (as
+# kubernetes_labels.tailscale_system_psa). After the release: resources first (ADR-060).
+resource "kubernetes_labels" "external_secrets_resource_policy" {
+  count = var.external_secrets_enabled ? 1 : 0
+
+  api_version = "v1"
+  kind        = "Namespace"
+  metadata {
+    name = "external-secrets"
+  }
+  labels = {
+    "resource-policy" = "enforce-resources"
+  }
+
+  depends_on = [helm_release.external_secrets]
+}
--- a/terraform/gha-runners.tf
+++ b/terraform/gha-runners.tf
@@ -58,4 +58,7 @@ resource "kubernetes_namespace_v1" "arc_systems" {
   metadata {
     name = local.arc_systems_namespace
+    labels = {
+      "resource-policy" = "enforce-resources"
+    }
   }
 }
--- a/terraform/pocket-id.tf
+++ b/terraform/pocket-id.tf
@@ -16,4 +16,7 @@ resource "kubernetes_namespace_v1" "pocket_id" {
   metadata {
     name = local.pocket_id_namespace
+    labels = {
+      "resource-policy" = "enforce-resources"
+    }
   }
 }
--- a/terraform/sops-secrets-operator.tf
+++ b/terraform/sops-secrets-operator.tf
@@ -13,4 +13,7 @@ resource "kubernetes_namespace_v1" "sops" {
   metadata {
     name = local.sops_namespace
+    labels = {
+      "resource-policy" = "enforce-resources"
+    }
   }
 }
```

- [ ] **Step 4: Run** the test (`2 passed, 0 failed`),
  `mise exec -- terraform fmt -check -recursive terraform`, and the two check
  scripts from Task 3.
- [ ] **Step 5: `terraform-skill` review**, at least twice, fixing findings between
  runs, until a run reports nothing new.
- [ ] **Step 6: Commit** `feat(policy): enforce Pod resources in the phase 1 namespaces (ADR-060)`.

### Task 6: Static sweep and draft PR

- [ ] **Step 1: Run every check** (`testing-app-changes` step 1). Only
  `test-terraform-native.sh` may fail, in `forgejo_s3.tftest.hcl`. Confirm that it
  fails on `origin/master` too.
- [ ] **Step 2: `ponytail-review`** on `git diff origin/master...HEAD`; fix every
  Must-fix.
- [ ] **Step 3: Push** to `origin` and to `github`. The sandbox and CI read the
  mirror. Wait for its checks to pass.
- [ ] **Step 4: Open a draft PR on Forgejo:**
  `feat(policy): require Pod CPU and memory resources in critical namespaces (ADR-060)`.
  The body names `RESOURCES_SHA`, the merge-commit requirement, A1–A4, the three
  "Owner input" items, and "Rollout plan: pending, Task 11".

---

## Sandbox proof

Follow `testing-app-changes`. Only the specifics are here. Run Terraform **only**
in the state checkout:

```bash
cd /home/vymarkov/.t3/worktrees/k8s-homelab/t3-76890b40-f6f039d56826c684
export ENV=homelab-sandbox-105 TF_VAR_env=homelab-sandbox-105
export SOPS_AGE_KEY_FILE=$PWD/examples/complete/secrets/age.key
eval "$(mise exec -- just k3d-env)"
mise exec -- printenv KUBECONFIG KUBE_CONFIG_PATH   # both end in this checkout's kubeconfig
mise exec -- kubectl get nodes                      # k3d-homelab-sandbox-server-0 only
```

`kubectl` below means `mise exec -- kubectl` with that environment.

### Task 7: Preflight, catch-up, resources stage

- [ ] **Step 1: Gate.** The owner has agreed to the one-way Pocket ID migration on
  this cluster. Otherwise stop: the proof is NOT done.
- [ ] **Step 2: Back up.** `git status --short` is empty. Copy `terraform.tfstate`
  to `~/.local/share/homelab-sandbox-state/<date>/`; its serial is 210 or higher,
  and no other copy is higher. Take the Pocket ID backup that the
  [ADR-055 rollout](../../rollouts/ADR-055-pocket-id-v3-upgrade.md) describes.
- [ ] **Step 3: Override.** Replace the gitignored
  `examples/complete/argocd_code_revision_override.tf`. Keep a copy of the old one.

```hcl
module "k8s" {
  argocd_code_revision = "master"
  # No new Tailscale hosts for the ADR-060 proof.
  jellyfin_enabled = false
  plex_enabled     = false
  litellm_enabled  = false
}
```

- [ ] **Step 4: Catch up.** `git fetch origin && git checkout --detach origin/master`;
  confirm `github/master` has the same commit. Then `terraform init`, plan to
  `$B/catchup.plan`, and read it. **Stop and ask** if it destroys or replaces a
  Namespace, an Ingress or a `ts-*` object, or changes a hostname. Apply, wait for
  root Synced, and let the apps settle.
- [ ] **Step 5: Baseline.** Save `apps.txt` and `hosts.txt`, plus the UIDs:
  `kubectl get ns -o custom-columns=N:.metadata.name,U:.metadata.uid > "$B/ns.txt"`.
- [ ] **Step 6: Turn on the SOPS operator without resources.** Add
  `sops_secrets_operator_enabled = true` to the override, plan (3 to add: namespace,
  Secret, release), apply. This gives the next step a real upgrade to prove.
- [ ] **Step 7: Resources stage.** `git checkout --detach <RESOURCES_SHA>`, set
  `argocd_code_revision` to the same SHA, plan. Expect updates in place of three
  Helm releases and `argocd_root`, nothing added or destroyed. Apply.
- [ ] **Step 8: Verify.**
  - `platform-pod-resource-policy` and root are Synced and Healthy on the SHA.
  - `kubectl get ns -l resource-policy=enforce-resources` returns nothing.
  - `cnpg-system` has its baseline UID, and its annotations are the Git ones.
  - Every Deployment and StatefulSet in `argocd`, `cnpg-system`, `sops` and
    `external-secrets` is rolled out.
  - This lists no Pod, completed ones included:

```bash
for ns in argocd cnpg-system sops external-secrets eso-sops-provider-system pocket-id; do
  kubectl -n "$ns" get pods -o json | jq -r '.items[] | .metadata as $m | (.spec.containers + (.spec.initContainers // []))[]
    | select((.resources | .requests.cpu and .requests.memory and .limits.cpu and .limits.memory) | not) | "\($m.namespace)/\($m.name)/\(.name)"'
done
```

- [ ] **Step 9: Soak for 30 minutes** with one hard refresh of every Application.
  Record `kubectl top pods --containers` for the four namespaces. **Stop** if a
  container restarted with `OOMKilled`; report the number to the owner instead of
  changing an approved value.

### Task 8: Policy behavior (T1–T5)

- [ ] **T1.** `kubectl get validatingadmissionpolicy require-pod-resources -o yaml`:
  `status.observedGeneration` is set and `status.typeChecking` has no
  `expressionWarnings`. A warning about `pods/resize` on k3s 1.32 is recorded and
  judged, not ignored. No new CRD or `validatingwebhookconfiguration`.
- [ ] **T2.** Save this as `$B/matrix.sh` (not committed). Against a cluster without
  the policy it printed 8 `FAIL` rows, all `want vap`, and 9 `ok`.

```bash
#!/usr/bin/env bash
# ADR-060 T2. Usage: matrix.sh <namespace> [kubectl command...]. Server dry-run: nothing is created.
set -uo pipefail
ns=$1; shift; k=("${@:-kubectl}")
ok='{requests: {cpu: 10m, memory: 16Mi}, limits: {cpu: 100m, memory: 64Mi}}'
t() { # <want: allow|vap|builtin> <name> <containers> [initContainers]
  local out got
  out=$(printf 'apiVersion: v1\nkind: Pod\nmetadata: {name: adr060-%s}\nspec:\n  containers: [%s]\n  initContainers: [%s]\n' "$2" "$3" "${4:-}" \
    | "${k[@]}" -n "$ns" create --dry-run=server -f - 2>&1) && got=allow || case $out in
      *require-pod-resources*) got=vap ;; *"less than or equal to"*) got=builtin ;; *) got="error: $out" ;; esac
  [[ $got == "$1" ]] && echo "ok    $2 ($got)" || echo "FAIL  $2: want $1, got $got"
}
c() { echo "{name: $1, image: registry.k8s.io/pause:3.10, resources: $2}"; }
{
t allow   compliant        "$(c a "$ok")" &
t allow   init-and-two     "$(c a "$ok"), $(c b "$ok")" "$(c i "$ok")" &
t vap     no-resources     "$(c a '{}')" &
t vap     no-limits        "$(c a '{requests: {cpu: 10m, memory: 16Mi}}')" &
t vap     no-limits-cpu    "$(c a '{requests: {cpu: 10m, memory: 16Mi}, limits: {memory: 64Mi}}')" &
t vap     no-limits-memory "$(c a '{requests: {cpu: 10m, memory: 16Mi}, limits: {cpu: 100m}}')" &
t vap     second-bad       "$(c a "$ok"), $(c b '{}')" &
wait
t vap     init-none        "$(c a "$ok")" "$(c i '{}')" &
t vap     init-no-cpu      "$(c a "$ok")" "$(c i '{requests: {cpu: 10m, memory: 16Mi}, limits: {memory: 64Mi}}')" &
t vap     init-no-memory   "$(c a "$ok")" "$(c i '{requests: {cpu: 10m, memory: 16Mi}, limits: {cpu: 100m}}')" &
# The API server copies a missing request from the limit before admission (R1).
t allow   only-limits      "$(c a '{limits: {cpu: 100m, memory: 64Mi}}')" &
t allow   no-request-cpu   "$(c a '{requests: {memory: 16Mi}, limits: {cpu: 100m, memory: 64Mi}}')" &
t allow   init-only-limits "$(c a "$ok")" "$(c i '{limits: {cpu: 100m, memory: 64Mi}}')" &
wait
# Built-in Pod validation answers before the policy (ADR F6).
t builtin cpu-above        "$(c a '{requests: {cpu: 1001m, memory: 16Mi}, limits: {cpu: "1", memory: 64Mi}}')" &
t builtin memory-above     "$(c a '{requests: {cpu: 10m, memory: 2Gi}, limits: {cpu: 100m, memory: 1Gi}}')" &
t allow   equal-units      "$(c a '{requests: {cpu: 500m, memory: 1Gi}, limits: {cpu: "0.5", memory: 1024Mi}}')" &
t allow   scientific       "$(c a '{requests: {cpu: 1e-1, memory: 1e6}, limits: {cpu: "0.5", memory: 1Gi}}')" &
wait
} | sort
```

```bash
kubectl create namespace adr060-test
kubectl label namespace adr060-test resource-policy=enforce-resources
mise exec -- bash "$B/matrix.sh" adr060-test     # 17 rows, all ok
mise exec -- bash "$B/matrix.sh" homepage        # the same 8 rows FAIL: unlabeled is unaffected
```

  Also create a Pod from the `listener` container in `listenerTemplate` plus an
  image, as a server dry-run: admitted.
- [ ] **T4.** Remove the label from `adr060-test`: a Pod with no resources is
  created for real. Add the label again: a second such Pod is denied, and the
  first keeps running.
- [ ] **T3.** On that first Pod: `kubectl annotate pod` is denied;
  `kubectl debug` with an ephemeral container: record the result;
  `kubectl delete pod` works. Resize, only with the owner's go: create a disposable
  cluster with its own name and kubeconfig on a k3s 1.36 image, apply the
  kustomization and a labeled namespace, and use
  `kubectl patch pod <p> --subresource resize`. Removing the CPU limit is denied
  (record which check answered); a compliant resize works. Delete the cluster.
  Without the go, write "resize: not verified".
- [ ] **T5.** In `adr060-test`:
  - A Deployment without resources makes no Pod, and its ReplicaSet has a
    `FailedCreate` event that names the policy. Adding resources fixes it.
  - A CronJob whose init container has no limits: a manual Job makes no Pod. With
    limits it completes.
  - A one-instance CNPG `Cluster` with `spec.resources` and 1Gi of storage reaches
    Ready, so its initdb Job and Postgres Pod were admitted. One without
    `resources` does not; record the event.
- [ ] **Clean up:** delete both `Cluster` objects, then `kubectl delete namespace adr060-test`.

### Task 9: Labels stage on the sandbox (T6)

- [ ] **Step 1:** `git checkout --detach` the branch head and set
  `argocd_code_revision` to `t3/adr-060-pod-resources`. Plan: **2 to add**
  (`kubernetes_labels`), namespaces `eso_sops_provider`, `pocket_id`, `sops` and
  `argocd_root` updated in place, **0 to destroy**. Any replacement: stop. Apply.
- [ ] **Step 2:** `kubectl get ns -l resource-policy=enforce-resources -o name` lists
  exactly `argocd`, `cnpg-system`, `eso-sops-provider-system`, `external-secrets`,
  `pocket-id` and `sops`. (`arc-systems` needs runners, which are off here.) Every
  UID equals `ns.txt`. The `tailscale-system` PSA labels are unchanged.
- [ ] **Step 3: Replace a Pod in each.** `kubectl -n <ns> rollout restart` every
  Deployment and StatefulSet in the six namespaces, one namespace at a time, and
  wait. All become Ready. For `argocd`, also prove the hook Job: render
  `argocd-redis-secret-init` with the values file and create its Pod spec as a
  server dry-run.
- [ ] **Step 4:** A second `terraform plan` shows no changes. `apps.txt` and
  `hosts.txt` match the baseline, apart from the new policy row.

### Task 10: Lifecycle and rollback (T7, T9 rehearsal)

- [ ] **T7.** On a temporary branch `t3/adr-060-rollback-test` at the branch head,
  disable the policy row, push it to `github`, and point root at it. The
  Application goes away; the policy and the binding **remain**, and a
  non-compliant Pod in `sops` is still denied (server dry-run).
- [ ] **Downgrade in the right order.** Return the checkout and root to
  `RESOURCES_SHA`. Plan: 2 to destroy (only `kubernetes_labels`), namespaces
  updated in place. Apply. No namespace has the label, all seven still exist, and
  the dry-run Pod in `sops` is now admitted.
- [ ] **Full removal.** Point root at `master` and check out `origin/master`; plan
  and apply. `cnpg-system` survives with its UID, and its operator rolls out with
  no resources. Then delete what Argo CD keeps:

```bash
kubectl delete validatingadmissionpolicybinding require-pod-resources-enforce
kubectl delete validatingadmissionpolicy require-pod-resources
```

- [ ] **Return** to the branch head, apply, and wait for Synced and Healthy. Delete
  the temporary branch from `github`.
- [ ] **Evidence.** Post the `testing-app-changes` comment: both SHAs, a row per
  test, memory after the soak, baseline drift. Under "Not verified": `arc-systems`
  and a live listener, prod, and resize if it was not run.

### Task 11: Rollout plan

**File:** `docs/rollouts/ADR-060-pod-resource-admission-policy.md`, in the sections
[`writing-an-adr`](../../../.agents/skills/writing-an-adr/SKILL.md) step 5
requires. Write it from the final code and the measured numbers.

- [ ] **Scope.** ADR and PR links; starting point; target `<TAG>`, pending until
  published, and the literal `RESOURCES_SHA`. Argo CD, ESO, CNPG operator and the
  SOPS operator each restart once; databases do not. Breaking: Pods without limits
  are refused in the seven namespaces, including a consumer's own Pods there.
- [ ] **Prerequisites.** Kubernetes 1.30 or newer. No backup is needed. Node room
  for about 0.8 CPU of new requests. Current memory from `kubectl top` against the
  limits; on the owner's prod the ESO cert-controller used 113Mi of 128Mi on
  2027-01-01. A list of non-compliant Pods in the seven namespaces (the Task 7
  command) explained or empty.
- [ ] **Upgrade**, from `<CONSUMER_ROOT>`:
  1. Set the module `ref` **and** `argocd_code_revision` to `RESOURCES_SHA`.
     `terraform init -upgrade`, plan, apply. Nothing is labeled.
  2. Verify as in Task 7 step 8, run T1, and soak for 24 hours. Stop on
     `OOMKilled`, a non-compliant Pod or a type-check warning.
  3. Set both to `<TAG>`. Plan: label changes only, 0 to destroy. Apply.
  4. Restart one workload in each labeled namespace and wait for Ready.
- [ ] **Verification.** ADR T8 as a table with stop criteria: the exact label list,
  Pod counts before and after, other namespaces untouched. When the ARC scale set
  recovers, its listener must start; on the owner's prod it was `Pending` before
  this change.
- [ ] **Recovery.** In this order, with the commands from Task 10:
  1. Emergency: remove the label in the owning config. If Argo CD or Terraform
     cannot run, `kubectl label namespace <ns> resource-policy-` is the
     break-glass; the next apply restores the label.
  2. Downgrade: first `RESOURCES_SHA`, then the older tag. **Never skip the first
     step**, or the CNPG operator's next Pod is denied.
  3. Full removal: delete the binding, then the policy. Nothing is irreversible.
- [ ] **PR.** Add a **Rollout plan** section that links the file and summarizes the
  consumer actions, with the prod steps under their own heading.
- [ ] **Commit** `docs(rollout): add ADR-060 upgrade and rollback plan`, without a
  skip marker, because it is the head. Push to both remotes. Mark the PR ready when
  the mirror's checks are green and the evidence is posted.

## After merge (`testing-app-changes` step 8)

1. Confirm that `git merge-base --is-ancestor <RESOURCES_SHA> origin/master` exits 0.
2. In the state checkout, check out `origin/master`, set `argocd_code_revision` to
   `master`, and remove `sops_secrets_operator_enabled`. The plan destroys the
   `sops` namespace, its Secret and its release, all created in Task 7. Show that
   plan to the owner before you apply it.
3. Root is on `master`, Synced and Healthy.
4. Prod waits for the owner's separate go (T8, T9).
