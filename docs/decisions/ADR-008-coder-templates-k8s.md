# ADR-008: Coder templates via Terraform (`coder-workspaces`)

## Status

Accepted (amended 2026-09-27: ADR-009 — privileged workspace for Dev Container;
amended 2026-09-28: [ADR-010](ADR-010-coder-envbuilder-codespaces-ux.md)
**target** — privileged **envbuilder** workspace + disk at `/workspaces`, not
nested DinD sidecar / outer home PVC. Until ADR-010 is **Accepted**, the
published template may still be the nested interim.)

## Date

2026-09-26

## Context

[ADR-007](ADR-007-coder-platform-k8s.md) shipped the Coder **server** and
deferred the first workspace template. Operators need:

- Workspace pods/PVCs in a dedicated namespace (not `coder`)
- Templates published as infrastructure-as-code (not ad-hoc `coder templates
push`)
- Codespace-sized home disks, chosen at create time, with a hard ceiling
- A non-Longhorn storage backend for those PVCs

Use `coder/coder` inside the template; use `coder/coderd` to publish it.

Private GitHub auto-clone is owned by
[ADR-009](ADR-009-coder-github-external-auth.md); Codespaces-like Dev Container
runtime (envbuilder) by
[ADR-010](ADR-010-coder-envbuilder-codespaces-ux.md). This ADR records the
namespace/disk/RBAC baseline and the privileged-pod amend.

## Decision

1. **Namespace:** Workspaces land in **`coder-workspaces`** (Terraform-owned,
   same pattern as `coder` in `terraform/coder.tf`).
2. **RBAC:** Grant the Coder server ServiceAccount workspace perms in that
   namespace via chart `coder.serviceAccount.workspaceNamespaces` (update
   `argocd/apps/coder/`).
3. **Template publish:** `coderd_template` from `terraform/`, gated boolean
   (default `false`). Template source tree in Git. Provider: `url` =
   `CODER_ACCESS_URL`, `token` = sensitive SOPS tfvar. Enable only after
   `platform-coder` is Healthy.
4. **Home disk (create parameter):** `coder_parameter` at create — default/min
   **64** Gi, max **128** Gi, `mutable = false`. **Mount path:** nested interim
   uses agent home; **[ADR-010](ADR-010-coder-envbuilder-codespaces-ux.md)
   target** mounts the same size ceiling as the envbuilder **`/workspaces`**
   PVC (no separate outer `/home/coder` PVC for the primary path).
5. **Storage:** Explicit `storage_class_name = "local-path"`. No Longhorn.
   TrueNAS NFS is a later successor.
6. **In-cluster auth:** `use_kubeconfig = false`; namespace fixed to
   `coder-workspaces`.
7. **Privileged workspace (ADR-010 target / ADR-009 interim):** After
   ADR-010 is **Accepted**, the **kubernetes** template runs a **privileged**
   envbuilder-built workspace so this repo’s `.devcontainer` can run Docker
   **in** the agent container (Codespaces-like single layer). Nested
   `docker:dind` sidecar + `coder_devcontainer` (ADR-009 §5 interim, DOOD in
   `.devcontainer`) are **not** the primary path once Accepted. Disk,
   namespace, and RBAC above are unchanged aside from the `/workspaces` mount
   in §4. Label `coder-workspaces` with PSA **`privileged`**
   (`pod-security.kubernetes.io/enforce|audit|warn`) — default **baseline**
   forbids privileged containers and pods never schedule.

## Alternatives Considered

### `coder templates push` / CI-only publish as the primary path

Drifts from infrastructure-as-code. **Rejected**; `coderd_template` is the
source of truth.

### Argo applying template Terraform as cluster manifests

Templates are Coder API objects, not ApplicationSet apps. **Rejected.**

### Workspaces in the `coder` namespace

Mixes control plane and user workloads. **Rejected.**

### Longhorn PVCs for workspace home disks

**Rejected.** `local-path` now; TrueNAS NFS later.

### Sysbox / non-privileged DinD

Safer host isolation. **Deferred** — not installed on this lab’s k3s nodes;
privileged envbuilder workspace is the accepted path once ADR-010 is Accepted.

## Consequences

**Risks:** `coderd` token in state/SOPS; apply before Coder Healthy fails;
`local-path` pins a workspace to one node until NFS; 128 Gi × N stresses
node disk; must set `storage_class_name` explicitly so a Longhorn default SC
cannot bind; **privileged workspace enlarges blast radius** (in-image Docker
can reach host root) — keep the namespace unshared and operators few.

## Implementation notes

**Done when:** `terraform apply` publishes an active template; creating a
workspace with 64 Gi and 128 Gi home disk places pods/PVCs in
`coder-workspaces` on `local-path`.

**ADR-009 / ADR-010:** same template also requires Link GitHub, default
auto-clone, and envbuilder Dev Container startup — verify with ADR-009 A+B
and [ADR-010](ADR-010-coder-envbuilder-codespaces-ux.md) done-when.
