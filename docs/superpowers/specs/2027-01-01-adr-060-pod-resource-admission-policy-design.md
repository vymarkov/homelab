# ADR-060 implementation — design

> Historical plan for namespace-wide admission. Use the [amended ADR](../../decisions/ADR-060-pod-resource-admission-policy.md) and [rollout plan](../../rollouts/ADR-060-pod-resource-admission-policy.md) for the service-binding implementation.

Date: 2027-01-01. ADR-060 is Accepted (owner, 2027-01-01). This spec covers one
PR and a k3d sandbox proof. It authorizes no merge and no production change.
Implements [ADR-060](../../decisions/ADR-060-pod-resource-admission-policy.md),
phase 1.
Plan: [2027-01-01-adr-060-pod-resource-admission-policy.md](../plans/2027-01-01-adr-060-pod-resource-admission-policy.md).
Branch: `t3/adr-060-pod-resources`.

## Intent

In seven critical namespaces, the API server refuses a Pod whose containers or
init containers lack CPU and memory requests and limits. The label
`resource-policy=enforce-resources` on a namespace turns this on.

## Goals

- Argo row `platform-pod-resource-policy`, on in the base, with one policy and
  one binding.
- The approved resource values for Argo CD, CNPG operator, sops-secrets-operator
  and External Secrets.
- The label on `arc-systems`, `eso-sops-provider-system`, `pocket-id`, `argocd`,
  `cnpg-system`, `sops` and `external-secrets`, in each owning config.
- `cnpg-system` owned by `argocd/bootstrap/namespaces.yaml`.
- A static check in CI, a Terraform test, sandbox proof and a rollout plan.

## Non-goals

- Labels on any other namespace, including the compliant `atuin`, `coder`,
  `jellyfin`, `plex` and `vaultwarden`. Never `kube-system`, `kube-public` or
  `kube-node-lease`.
- Phase 2 fixes, `local-path-storage`, `homelab-infra`, a production apply.
- A Terraform variable, an `examples/` variable, a new chart, a Secret, a
  ConfigMap, OIDC or a Reloader annotation.

## Findings since the ADR

Checked 2027-01-01 with the pinned charts, upstream source, read-only `kubectl`
on prod, and server-side dry-runs on the sandbox. A dry-run stores nothing.

| # | Found | Resolution |
| --- | --- | --- |
| R1 | The API server fills a missing request from the limit **before** admission. On the sandbox, a Pod with only limits came back with equal requests. | The policy admits it, and the stored Pod is complete. ADR T2 expects a denial there, which cannot happen. **Amendment A1.** The static check still wants all four values in Git. |
| R2 | A request above its limit is refused by built-in Pod validation, before the policy answers (ADR F6). | T2 expects the built-in message. The CEL comparison stays, as the ADR says. |
| R3 | ARC starts a **listener** Pod in `arc-systems`, with no resources unless `listenerTemplate` sets them. Prod has none now because its scale set is `Pending`: the controller fails with `failed to get runner scale set 3`. The ADR therefore counted 1/1 compliant. | Labeling as-is would block the listener when the scale set recovers, and CI runners would stay down. Add `listenerTemplate` resources first. **Amendment A2.** The values are a proposal: see "Owner input". |
| R4 | The sandbox runs k3s `v1.32.5`, which serves no `pods/resize` (`/api/v1` lists none). The policy itself passes a server dry-run there. | The resize half of T3 cannot run on the sandbox. **Amendment A3**, and "Owner input". |
| R5 | Going back to an older release while `cnpg-system` is labeled leaves the label (`Prune=false`) and the policy (no finalizer) in place, and returns the operator to no resources. Its next Pod is denied. | Rollback goes through the labels-free commit first. **Amendment A4**, rollout plan, and a sandbox test. |
| R6 | Chart `argo-cd` 9.3.7 renders 8 containers here, `copyutil` and the `redis-secret-init` hook Job included. `dex` is off and `commitServer` is off by default. | Values for the 8 only. The check fails if `dex` or `commitServer` is turned on. |
| R7 | `examples/complete` has `sops_secrets_operator_enabled = false` and runners off. | `sops` is proven with a local override on the sandbox. `arc-systems` is proven statically and with a Pod built from `listenerTemplate`. Registering a second `gha-runners` scale set would compete with prod (ADR-027). |
| R8 | The sandbox state checkout is at `4011ab9c`, before ADR-037 and ADR-055 to ADR-058. | It first catches up to `master`, as its own apply. See "Sandbox". |
| R9 | `test-terraform-native.sh` fails on `master` in `forgejo_s3.tftest.hcl`. | Not touched. The new test runs with `-filter`. |

Current prod memory against the approved limits:

| Container | Now | Limit | Used |
| --- | --- | --- | --- |
| external-secrets cert-controller | 113Mi | 128Mi | **88%** |
| external-secrets controller | 104Mi | 128Mi | **81%** |
| argocd application-controller | 312Mi | 512Mi | 61% |
| argocd applicationset-controller | 59Mi | 128Mi | 46% |
| cnpg-system manager | 91Mi | 200Mi | 46% |
| argocd repo-server | 51Mi (idle) | 128Mi | 40% |

These are single readings. The approved values stay. An out-of-memory kill
after the resources stage stops the rollout before any label is added.

## Design

### Two stages in one PR

The ADR requires resources first and labels second. Both ship in one PR and one
release, as separate commits:

1. **Resources stage.** Policy, binding, resources, `cnpg-system` ownership,
   check and CI. No label anywhere. Its last commit is `RESOURCES_SHA`.
2. **Labels stage.** The seven labels and their tests.

A consumer pins the module `ref` and `argocd_code_revision` to `RESOURCES_SHA`,
verifies, then moves to the release tag. This needs no new variable. It works
only if the PR merges with a **merge commit**, this repository's normal way; a
squash or rebase would lose the SHA.

Jumping straight to the tag still ends in a compliant state, because every new
Pod template has resources. What it skips is the chance to see an
out-of-memory kill before the label makes recovery harder.

### Policy and binding

`argocd/platform/pod-resource-policy/` holds `policy.yaml` and `binding.yaml`,
verbatim from ADR decisions 2 and 3, and a `kustomization.yaml`. The row is ADR
decision 4.

### Resources

| Target | Where | Why there |
| --- | --- | --- |
| Argo CD, External Secrets, sops operator | `terraform/helm-values/<name>-resources.yaml`, added as a last `values` entry with `file()` | `helm template -f` reads the same file that Terraform applies, so the check tests the real values. Helm merges it over the inline map. |
| CNPG operator | `argocd/platform/cnpg-operator/values.yaml` | The row already reads it |
| ARC listener | `argocd/platform/gha-runner-scale-set/values.yaml`, `listenerTemplate` | ARC merges the container named `listener` into its own (`resourcebuilder.go`, tag `gha-runner-scale-set-0.15.1`) |

### Namespace labels

| Namespace | Owner today | Change |
| --- | --- | --- |
| `arc-systems`, `eso-sops-provider-system`, `pocket-id`, `sops` | `kubernetes_namespace_v1` | `labels` in `metadata`, an in-place update |
| `argocd`, `external-secrets` | The Helm release creates them | `kubernetes_labels` with `depends_on` the release, as `tailscale_system_psa` |
| `cnpg-system` | `CreateNamespace=true` on the row | Moves to `namespaces.yaml`, then gets the label |

- `kubernetes_labels` manages one key and ignores the rest, such as the `name`
  label on `external-secrets`. Importing these namespaces into
  `kubernetes_namespace_v1` was rejected: it needs an import in every consumer
  root, and a later destroy would delete the namespace.
- For `argocd` and `external-secrets`, `depends_on` and `wait = true` also order
  the label after the rollout inside one apply. For `sops` the namespace comes
  before the release, so only the two stages give that order.

### Moving `cnpg-system`

- Argo CD created the namespace through a sync option. It carries no Argo
  tracking metadata, so no Application owns it and none prunes it.
- The manifest has sync wave `-1` and `Prune=false,Delete=false`, like `atuin`.
  Root applies it over the live object: same UID, no recreation.
- The row gets `createNamespace: "false"`.
- On a new cluster, wave `-1` creates the namespace before the ApplicationSet.
  Every profile builds from `argocd/bootstrap`, including the DR one.

### Checks

- `scripts/check-pod-resource-policy.sh` (new) asserts the policy and binding,
  the exact set of labeled namespaces, and all four values with request ≤ limit
  on every container the charts render into a labeled namespace, plus the
  listener. It takes about 2 seconds and was run against 13 single-change
  breakages. It caught 12. The thirteenth, removing `copyutil`, is not a gap:
  the chart then falls back to the repo-server values, which comply.
- It runs in `helm-charts.yaml`, whose path filters gain the files it reads.
- `terraform/tests/pod_resource_policy.tftest.hcl` (new) asserts the six
  Terraform labels, and none for a disabled component.
- `scripts/check-features-overlays.sh` gets the new row in its allowlists and
  the `createNamespace` change in its two comparisons.

## Failure modes

| Failure | Effect | Answer |
| --- | --- | --- |
| A limit is too low | Out-of-memory restarts; the Pod is still admitted | Resources stage stops before labels |
| A chart bump adds a container without resources | Its Pod is denied in a labeled namespace | The check's container count fails in CI |
| The policy row is removed | The policy keeps enforcing | Delete the binding, then the policy |
| A leftover non-compliant Pod when the label lands | Any update to it is denied, finalizer removal included | Preflight lists every Pod, completed ones too |
| The CEL fails to evaluate | Pods in labeled namespaces are denied | T1 type check before labels; label removal is the switch |

## Sandbox

Owner-confirmed state checkout:
`/home/vymarkov/.t3/worktrees/k8s-homelab/t3-76890b40-f6f039d56826c684`, env
`homelab-sandbox-105`, state serial 210, k3s `v1.32.5`. Its Argo CD reads the
GitHub mirror.

- **Two clusters use env 105.** The tailnet names `*-homelab-sandbox-105` belong
  to the one inside DevPod. This host cluster's `ts-*` proxies restart in a loop
  (about 3000 times in 22 days). All checks use `kubectl`, not tailnet URLs.
- **Catch-up to `master` comes first**, as its own plan and apply. It moves
  Pocket ID from v2.15.0 to v3.3.0, and that database migration is one-way
  ([ADR-055 rollout](../../rollouts/ADR-055-pocket-id-v3-upgrade.md)).
- **No new Tailscale hosts.** The local override keeps `jellyfin_enabled`,
  `plex_enabled` and `litellm_enabled` false. Their Argo rows may then be
  unhealthy; that is recorded as baseline drift.
- **`sops`** is turned on in the same override for the proof and off afterwards.

## Test plan mapping

| Test | Proof | Plan task |
| --- | --- | --- |
| T1 | Type check clean, no webhook or CRD added | 8 |
| T2 | 17-case matrix by server dry-run, with A1 | 8 |
| T3 | Metadata update, delete and `kubectl debug` on the sandbox; resize needs Kubernetes 1.33 or newer (R4) | 8 |
| T4 | Label removed and added in a test namespace | 8 |
| T5 | Deployment, CronJob and CNPG Cluster in a test namespace. Tailscale ProxyClass is phase 2 | 8 |
| T6 | Plan shows in-place updates; same namespace UIDs; exact label list | 7, 9 |
| T7 | Row disabled: objects remain; removal order | 10 |
| T8, T9 | Prod gates. Written in the rollout plan, not run here. The rollback path is rehearsed on the sandbox | 10, 11 |

## Owner input

None of these stops Tasks 1 to 6.

1. **ARC listener values** (R3). Proposed: requests `50m`/`64Mi`, limits
   `200m`/`128Mi`. They were not in the approved list. Without an answer, the
   PR keeps them and lists them as open. If they are rejected, `arc-systems`
   must stay unlabeled.
2. **Sandbox catch-up** (R8). It migrates the sandbox's Pocket ID one way. Needed
   before Task 7.
3. **Resize proof** (R4). Recommended: a disposable k3d cluster on k3s 1.36 with
   only the policy in it, which the repo allows only when the owner asks.
   Otherwise resize stays "not verified" until the prod gate.
