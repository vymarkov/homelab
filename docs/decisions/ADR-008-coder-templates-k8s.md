# ADR-008: Coder templates via Terraform (`coder-workspaces`)

## Status

Accepted (amended 2026-09-27: ADR-009 extends template for DinD / Dev Containers)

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
4. **Home disk:** `coder_parameter` at create — default/min **64** Gi, max
   **128** Gi, `mutable = false`.
5. **Storage:** Explicit `storage_class_name = "local-path"`. No Longhorn.
   TrueNAS NFS is a later successor.
6. **In-cluster auth:** `use_kubeconfig = false`; namespace fixed to
   `coder-workspaces`.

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

## Consequences

**Risks:** `coderd` token in state/SOPS; apply before Coder Healthy fails;
`local-path` pins a workspace to one node until NFS; 128 Gi × N stresses
node disk; must set `storage_class_name` explicitly so a Longhorn default SC
cannot bind.

## Implementation notes

**Done when:** `terraform apply` publishes an active template; creating a
workspace with 64 Gi and 128 Gi home disk places pods/PVCs in
`coder-workspaces` on `local-path`.

**Follow-on (ADR-009):** private GitHub auto-clone + Dev Container requires
extending or replacing this **kubernetes** template (DinD / privileged). Amend
this ADR in the same implement PR if disk, namespace, or RBAC assumptions change.
