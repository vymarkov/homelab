# DR: Terraform-owned CNPG Cluster (source + recovery)

**Status:** draft — awaiting user review  
**Date:** 2026-11-14  
**Supersedes (DR Cluster ownership):** imperative Argo `valueFiles` patch in `provision.sh` (`patch_cnpg_recovery`) and “Argo owns Cluster on both workspaces” in the single-profile offline harness.  
**Related:** [2026-11-11-dr-flatten-module-k8s-workspaces-design.md](./2026-11-11-dr-flatten-module-k8s-workspaces-design.md) (TF restore vars), [2026-11-11-dr-full-gitops-recovery-design.md](./2026-11-11-dr-full-gitops-recovery-design.md) (GitOps recovery profile — **not** used for Cluster ownership here), [2026-11-13-dr-no-tailscale-design.md](./2026-11-13-dr-no-tailscale-design.md) (offline profile; still applies except Cluster owner).

## Goal

On the disaster-recovery harness, **Terraform owns the CNPG Cluster Helm release on both workspaces**. Recovery mode is selected **only** via Terraform (`postgresql_restore_from_object_store` and related vars). No kubectl patch of Argo `valueFiles` for recovery.

## Non-goals

- Changing prod: prod keeps Argo-owned Cluster (`cloudnative_pg_enabled=false`).
- Reintroducing TF ownership of the **CNPG operator** (stays Argo `platform-cnpg-operator`).
- Bringing back `ensure-cnpg-operator.sh`.
- Re-adding Tailscale/OIDC to the default DR offline path.
- Dual-writing Cluster from TF and Argo on the same cluster.

## Architecture

```text
source k3d                    host Garage                 recovery k3d
─────────                     ───────────                 ────────────
Argo: operator only           S3 :19091                   Argo: operator only
TF: helm_release.postgresql   ◄── backups ── TF source    TF: helm_release.postgresql
    mode=standalone                WAL/base                    mode=recovery
    backups → host Garage                                      object_store ←──┘
```

| Concern | Owner |
| --- | --- |
| CNPG operator | Argo (`platform-cnpg-operator`) |
| CNPG Cluster (DR only) | Terraform `helm_release.postgresql_cluster` (`cloudnative_pg_enabled=true`) |
| S3 creds Secret | TF `postgresql-s3-backup` when backups on; TF chart-managed recovery secret when restore on (existing `postgresql.tf` shape) |
| Host Garage | Compose (`examples/disaster-recovery/compose.yml`) |
| Argo day-2 roster | Profile `disaster-recovery-test` (offline); **Cluster Helm app off** |

## Workspace contract (`examples/disaster-recovery/main.tf`)

`locals.dr` (or equivalent) keyed by `terraform.workspace`:

| Field | `source` | `recovery` |
| --- | --- | --- |
| `argocd_features_profile` | `disaster-recovery-test` | `disaster-recovery-test` |
| `cloudnative_pg_enabled` | `true` | `true` |
| `postgresql_backup_enabled` | `true` (when wrapper allows) | **`false`** |
| `postgresql_restore_from_object_store` | `false` | **`true`** |
| `postgresql_restore_cluster_name` | n/a / unused | `postgresql` (must match source Cluster name / barman prefix) |
| `postgresql_restore_destination_path` | unused | same as source backup path |

`module.k8s` must pass those restore vars from the recovery map (not hardcode `postgresql_restore_from_object_store = false`).

S3 endpoint / bucket / keys continue to come from `provision.sh` `-var` / Garage env (host `host.k3d.internal:19091`, bucket `cnpg`). **Canonical object path** for both backup and restore:

`s3://cnpg/cluster/postgresql`

Implement must ensure TF chart values (`destinationPath` / `s3.path`) for **source backups** and **recovery** agree with that path (today’s Argo overlays used `/cluster/postgresql`; TF `postgresql.tf` restore currently encodes `s3.path = "/"` — fix or parameterize so restore finds source backups).

## Argo overlay

In `argocd/config/disaster-recovery-test.yaml`:

- Set `platform-cnpg-cluster-helm` to `enabled: "false"` (or remove the entry’s enablement so the Cluster is not synced).
- Do **not** rely on `values-dr-host-s3.yaml` / `values-dr-recovery.yaml` for the live DR Cluster once TF owns it. Overlays may remain in-tree for reference or non-DR profiles; DR harness must not require them.

`ARGO_WAIT_APPS` (offline default): drop `platform-cnpg-cluster-helm` (and `platform-cnpg-cluster` if unused); keep operator (+ other offline apps such as reloader / verdaccio as today). Cluster readiness is proven via `kubectl` / restore-check against the TF-managed Cluster, not Argo app Healthy for Cluster Helm.

## Provision / scripts

- **Delete** `patch_cnpg_recovery` (AppSet `ignoreApplicationDifferences` for valueFiles, suspend sync, wipe-for-patch race). Recovery apply is a normal `terraform apply` with restore vars.
- Optional: keep a **targeted** wipe of a leftover Cluster/PVC on recovery **only if** a previous failed run left initdb state and TF cannot replace cleanly — document as break-glass, not the primary recovery path. Prefer TF destroy/recreate of `helm_release.postgresql_cluster` + PVC cleanup if needed.
- `provision.sh` still: Garage env, workspace select, greenfield flags, pin git revision, wait operator, apply, wait allowlisted Argo apps, then (recovery) restore-check / (source) marker+backup flow via `ci-e2e`.
- Pass restore destination (and cluster name if not fixed in `main.tf`) on recovery apply, e.g. `-var=postgresql_restore_destination_path=…` matching backup `dest`.

## Isolation / docs

Update `examples/disaster-recovery/tests/isolation.sh` and README:

- Expect `cloudnative_pg_enabled = true` (per workspace / literal wiring).
- Expect recovery `postgresql_restore_from_object_store = true` (and backup off on recovery).
- Fail if `patch_cnpg_recovery` remains or if DR overlay still enables `platform-cnpg-cluster-helm`.
- Keep: no `ensure-cnpg-operator.sh`, offline defaults, Garage port pin.

## Relation to prior ADRs / specs

| Doc | Effect |
| --- | --- |
| ADR-003 | Operator stays Argo; TF Cluster when `cloudnative_pg_enabled` is an allowed DR/test exception (already present in module). |
| ADR-002 | Day-2 apps stay GitOps; this change is **harness-only** Cluster ownership for DR. |
| Full-GitOps recovery design | Deferred for DR Cluster: no Git `dr-recovery` profile for mode switch; TF vars instead. |
| No-tailscale design | Unchanged except Cluster owner and wait allowlist. |

## Acceptance

1. Source provision: TF creates Cluster in standalone mode; backup to host Garage at `s3://cnpg/cluster/postgresql`.
2. Recovery provision: TF creates Cluster with `mode: recovery` / `object_store`; **no** Argo Cluster Helm sync; **no** `patch_cnpg_recovery`.
3. `restore-check` finds marker / expected data from source backup.
4. Isolation + check-features overlays pass.
5. Live `ci-e2e` (or equivalent) green once, with evidence.

## Out of scope follow-ups

- ADR amendment text for ADR-003 / ADR-025 Garage wording (docs only).
- Deleting unused `values-dr-*.yaml` if nothing else references them.
