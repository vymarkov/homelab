# Design: Homepage Kubernetes CPU/RAM widget (keep cluster RBAC)

Date: 2026-10-25  
Status: approved for implementation planning  
Related: [ADR-013](../../decisions/ADR-013-homepage-dashboard.md)

## Goal

Show **cluster-wide** and **per-node** CPU and RAM usage on the Homepage dashboard, and keep **pod** CPU/RAM on discovered service tiles. Use the existing in-cluster Kubernetes access; do not change RBAC.

## Decisions (from brainstorming)

| Topic | Choice |
| --- | --- |
| Access model | Keep `mode: cluster` + existing ServiceAccount / ClusterRole / Binding |
| Least privilege | Document why each rule exists; do **not** trim or split roles in this change |
| Widget scope | Cluster totals **and** per-node rows (cpu + memory) |
| Service tiles | Keep pod metrics (`metrics.k8s.io` pods) for tile resource numbers |
| Metrics provider | Require live `metrics.k8s.io`; do **not** install metrics-server in this change if missing |

## Architecture

```
Browser (Pocket ID session)
  → Homepage pod (SA homepage)
       → kube-apiserver (in-cluster token)
            → core: nodes, pods, namespaces, ingresses  (discovery + capacity)
            → metrics.k8s.io: nodes, pods               (CPU/RAM numbers)
```

No new secrets, modes (`default` kubeconfig), or ClusterRoles.

### Why current RBAC stays

| Rule | Needed for |
| --- | --- |
| `namespaces`, `pods` (get/list) | Ingress discovery + tile pod status + pod metric association |
| `nodes` (get/list) | Kubernetes info widget (node list / capacity) |
| `networking.k8s.io` / `extensions` `ingresses` (get/list) | Service discovery (unchanged; no trim) |
| `metrics.k8s.io` `nodes` | Cluster + per-node CPU/RAM widget |
| `metrics.k8s.io` `pods` | Per-service tile CPU/RAM |

## Config change

In `argocd/apps/homepage/configmap.yaml`, extend `widgets.yaml` (keep existing `openmeteo`) with:

```yaml
- kubernetes:
    cluster:
      show: true
      cpu: true
      memory: true
      showLabel: true
      label: "cluster"
    nodes:
      show: true
      cpu: true
      memory: true
      showLabel: true
```

`kubernetes.yaml` remains:

```yaml
mode: cluster
ingress: true
```

## Docs and checks

- Amend ADR-013: widgets are no longer an empty list; the Kubernetes info widget is intentional; point at the permission table above (or a short copy in the ADR).
- Update `scripts/check-homepage-manifests.sh` to assert a `kubernetes:` widget with cluster and nodes cpu/memory enabled (alongside existing openmeteo checks).
- Do not require `widgets.yaml` to be `[]` (already superseded by openmeteo).

## Verification (implementation plan will detail)

1. Manifest check script passes.
2. On the target kubecontext: `kubectl get apiservice v1beta1.metrics.k8s.io` is Available; if not, document blank metrics and skip installing a provider in this change.
3. After Argo sync: Homepage shows cluster aggregate CPU/RAM and per-node rows for authenticated `homepage-users` users.

## Out of scope

- Splitting discovery vs metrics ClusterRoles
- Dropping `extensions` Ingress API rules
- External/`default` kubeconfig mode
- Installing or owning metrics-server via Terraform/Argo
- Static `services.yaml` inventory
