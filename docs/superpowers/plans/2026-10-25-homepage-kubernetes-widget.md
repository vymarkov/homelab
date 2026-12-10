# Homepage Kubernetes CPU/RAM Widget Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Show cluster-wide and per-node CPU/RAM on Homepage via the built-in Kubernetes info widget, without changing RBAC.

**Architecture:** Homepage already runs with `kubernetes.yaml` `mode: cluster` and a ClusterRole that can read nodes, pods, ingresses, and `metrics.k8s.io`. This change only adds a `kubernetes` entry to `widgets.yaml`, locks that shape in `check-homepage-manifests.sh`, and updates ADR-013 so empty-widgets guidance matches reality (Open-Meteo + Kubernetes). No new ServiceAccount, secret, or metrics-server install.

**Tech Stack:** Homepage `v2.4.0`, Argo directory app under `argocd/apps/homepage/`, bash + `yq` check script, ADR-013.

## Global Constraints

- Spec: `docs/superpowers/specs/2026-10-25-homepage-kubernetes-widget-design.md`.
- Do **not** edit `argocd/apps/homepage/rbac.yaml`, `serviceaccount.yaml`, or `kubernetes.yaml` mode.
- Do **not** install or Terraform-own metrics-server in this change.
- Keep existing `openmeteo` widget; append `kubernetes` alongside it.
- Commands assume a `devbox` shell (`DEVBOX_SHELL_ENABLED` set). If unset, prefix with `devbox run --`.
- Do not commit `.env`, decrypted secrets, or unrelated working-tree edits (e.g. Atuin ADR/check-script churn unless the operator explicitly includes them).

---

## File structure

| File | Responsibility |
| --- | --- |
| `scripts/check-homepage-manifests.sh` | Assert kubernetes widget shape in ConfigMap (fail first, then pass) |
| `argocd/apps/homepage/configmap.yaml` | `widgets.yaml` content mounted into Homepage |
| `docs/decisions/ADR-013-homepage-dashboard.md` | Record intentional widgets + RBAC purpose table |
| `argocd/apps/homepage/rbac.yaml` | **Unchanged** — reference only |

---

### Task 1: Failing check for kubernetes widget

**Files:**
- Modify: `scripts/check-homepage-manifests.sh` (after the existing openmeteo greps, ~lines 59–62)
- Test: same script

**Interfaces:**
- Consumes: ConfigMap key `widgets.yaml` as a multi-line string via `yq`
- Produces: script exits non-zero until Task 2 adds the widget

- [ ] **Step 1: Add assertions after the openmeteo checks**

In `scripts/check-homepage-manifests.sh`, immediately after:

```bash
printf '%s\n' "$widgets" | grep -q 'Europe/Lisbon'
```

insert:

```bash
# Kubernetes info widget — cluster + per-node CPU/RAM (design 2026-10-25).
printf '%s\n' "$widgets" | grep -q 'kubernetes:'
printf '%s\n' "$widgets" | grep -q 'label: "cluster"'
printf '%s\n' "$widgets" | grep -q 'cpu: true'
printf '%s\n' "$widgets" | grep -q 'memory: true'
# nodes block must be enabled (not only cluster).
printf '%s\n' "$widgets" | grep -A20 'nodes:' | grep -q 'show: true'
```

Leave the OpenWeatherMap rejection and bookmarks checks unchanged.

- [ ] **Step 2: Run check — expect fail**

```bash
devbox run -- bash scripts/check-homepage-manifests.sh
```

Expected: non-zero exit; `grep` fails on `kubernetes:` (or the first missing pattern).

- [ ] **Step 3: Commit**

```bash
git add scripts/check-homepage-manifests.sh
git commit -m "$(cat <<'EOF'
test(homepage): require kubernetes CPU/RAM widget in ConfigMap

EOF
)"
```

---

### Task 2: Enable kubernetes widget in ConfigMap

**Files:**
- Modify: `argocd/apps/homepage/configmap.yaml` (`data.widgets.yaml`)
- Test: `scripts/check-homepage-manifests.sh`

**Interfaces:**
- Consumes: Task 1 assertions
- Produces: Homepage ConfigMap with `openmeteo` then `kubernetes` widgets

- [ ] **Step 1: Replace `widgets.yaml` value with openmeteo + kubernetes**

Set `data.widgets.yaml` in `argocd/apps/homepage/configmap.yaml` to exactly:

```yaml
  widgets.yaml: |
    # Open-Meteo — no API key (https://gethomepage.dev/widgets/info/openmeteo/).
    - openmeteo:
        label: <city>
        latitude: <latitude>
        longitude: <longitude>
        timezone: Europe/Lisbon
        units: metric
        cache: 10
        format:
          maximumFractionDigits: 1
    # Cluster + per-node CPU/RAM (https://gethomepage.dev/widgets/info/kubernetes/).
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

Do not change `kubernetes.yaml`, `services.yaml`, `bookmarks.yaml`, or other keys.

- [ ] **Step 2: Run check — expect pass**

```bash
devbox run -- bash scripts/check-homepage-manifests.sh
```

Expected: stdout ends with `ok`, exit 0.

- [ ] **Step 3: Commit**

```bash
git add argocd/apps/homepage/configmap.yaml
git commit -m "$(cat <<'EOF'
feat(homepage): show cluster and node CPU/RAM widget

EOF
)"
```

---

### Task 3: Amend ADR-013 for widgets and RBAC rationale

**Files:**
- Modify: `docs/decisions/ADR-013-homepage-dashboard.md` (§3 Discovery rules and §4 widgets sentence)

**Interfaces:**
- Consumes: permission table from `docs/superpowers/specs/2026-10-25-homepage-kubernetes-widget-design.md`
- Produces: ADR text that matches Git (widgets not empty; RBAC kept on purpose)

- [ ] **Step 1: Update §3 after the ClusterRole bullet**

After the bullet that ends with “metrics) + binding ship with the Homepage app in Git, owned by Argo.”, add:

```markdown
- **RBAC kept as-is for the Kubernetes info widget** (2026-10-25): do not trim or split the ClusterRole. Purpose of each rule:

  | Rule | Needed for |
  | --- | --- |
  | `namespaces`, `pods` (get/list) | Ingress discovery + tile pod status + pod metric association |
  | `nodes` (get/list) | Kubernetes info widget (node list / capacity) |
  | `networking.k8s.io` / `extensions` `ingresses` (get/list) | Service discovery |
  | `metrics.k8s.io` `nodes` | Cluster + per-node CPU/RAM widget |
  | `metrics.k8s.io` `pods` | Per-service tile CPU/RAM |

  Numbers require APIService `v1beta1.metrics.k8s.io` Available on the target cluster. Missing metrics → blank widget numbers; do not install metrics-server as part of enabling the widget.
```

- [ ] **Step 2: Replace the empty-widgets sentence in §4**

Replace:

```markdown
- `services.yaml`, `bookmarks.yaml`, and `widgets.yaml` are empty lists. This repo has no committed TrueNAS UI URL or router URL; do not invent one. A later edit can add a bookmark when a real href exists.
```

with:

```markdown
- `services.yaml` and `bookmarks.yaml` stay empty lists (no invented TrueNAS/router hrefs). `widgets.yaml` holds Open-Meteo (no API key) and the Kubernetes info widget (cluster + per-node CPU/RAM). Discovered service tiles still come from Ingress annotations.
```

If the working tree already has an unrelated Atuin amendment in this ADR, keep that amendment only if it is intentional and already reviewed; otherwise leave it out of this commit.

- [ ] **Step 3: Commit**

```bash
git add docs/decisions/ADR-013-homepage-dashboard.md
git commit -m "$(cat <<'EOF'
docs(ADR-013): document Homepage kubernetes CPU/RAM widget RBAC

EOF
)"
```

---

### Task 4: Cluster verification (read-only)

**Files:** none (live cluster checks only)

**Interfaces:**
- Consumes: synced ConfigMap from Task 2 (Argo or manual apply)
- Produces: evidence note for the PR / operator (metrics Available vs blank numbers)

- [ ] **Step 1: Confirm metrics API on the kubecontext you will use**

```bash
kubectl get apiservice v1beta1.metrics.k8s.io
kubectl top nodes
```

Expected if healthy: APIService `Available=True`; `kubectl top nodes` prints CPU/memory.  
If not Available: stop — do **not** install metrics-server here; record that the widget will show blank numbers until a separate change owns the provider.

- [ ] **Step 2: Confirm Homepage still has the metrics RBAC (unchanged)**

```bash
kubectl get clusterrole homepage -o yaml | grep -A2 'metrics.k8s.io'
```

Expected: rules include `resources: ["nodes", "pods"]` under `apiGroups: ["metrics.k8s.io"]`.

- [ ] **Step 3: After Argo syncs `app-homepage` (or `kubectl apply -f argocd/apps/homepage/configmap.yaml`)**

```bash
kubectl -n homepage get configmap homepage -o jsonpath='{.data.widgets\.yaml}' | grep -A5 kubernetes
```

Expected: `cluster` / `nodes` blocks with `cpu: true` and `memory: true`.

- [ ] **Step 4: UI check (operator)**

Sign in as a user in Pocket ID group `homepage-users`. Confirm the header shows cluster aggregate CPU/RAM and per-node rows. No separate commit for this step unless you add a short note to the PR body.

---

## Self-review (plan vs spec)

| Spec requirement | Task |
| --- | --- |
| Keep `mode: cluster` + existing RBAC | Global constraints; Task 2 does not touch RBAC/`kubernetes.yaml` |
| Cluster + per-node cpu/memory | Task 2 ConfigMap |
| Keep pod metrics for tiles | No RBAC trim; ADR table in Task 3 |
| Assert widget in check script | Task 1 |
| Amend ADR-013 | Task 3 |
| metrics.k8s.io prerequisite; no metrics-server install | Task 4 + ADR note |
| Out of scope (split roles, extensions drop, kubeconfig mode) | Global constraints |

No TBD/placeholder steps. Property names match Homepage docs (`cluster` / `nodes` / `show` / `cpu` / `memory` / `showLabel` / `label`).
