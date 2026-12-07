# DR harness: flatten into one root + dual `module.k8s` via workspaces

**Date:** 2026-11-11  
**Status:** Approved (design dialogue)  
**Scope:** `examples/disaster-recovery/` flatten; `terraform/postgresql.tf` restore wiring; Just/scripts/CI for dual-cluster proof

## Goal

Put the entire local CNPG disaster-recovery harness under **one** Terraform root at `examples/disaster-recovery/` (no nested `k3d-local/`). Both source and recovery k3d clusters are provisioned by **live `terraform apply` → `module.k8s`**, with state separated by Terraform workspaces (`source` / `recovery`). Postgres on recovery uses **TF-owned** `bootstrap.recovery` from the host Garage object store (not a separate Helm Cluster install).

## Non-goals

- In-cluster Garage / changes to `examples/complete` day-2 roster beyond what DR already skips
- Neon `pg` backend for this example (local backend stays)
- Argo-owned CNPG Cluster as the DR restore path
- New Just teardown recipes
- Prod default-on for restore (new vars default `false`)
- Source-storage-loss drills (Garage remains on the worker host)
- Changing Garage Compose layout from the approved `2026-11-11-dr-garage-compose` design

## Decisions

| Choice | Decision |
| --- | --- |
| Layout | Flat `examples/disaster-recovery/` only; delete `k3d-local/` |
| Live path | `terraform apply` → `module.k8s` (not Helm-only Cluster scripts) |
| Clusters | Both source and recovery get full `module.k8s` apply |
| State | One TF root + workspaces `source` and `recovery` |
| Workspace config | Workspace-keyed `locals.dr` map (not dual `-var-file`) |
| Postgres restore | Add `bootstrap.recovery` support in `terraform/`; enable on recovery workspace |
| Host S3 | Existing Compose Garage + `host.k3d.internal` (unchanged contract) |
| Isolation | Shell asserts on the flat tree; drop nested `isolation.tftest.hcl` |

## Architecture

```text
  examples/disaster-recovery/          # single TF root (local backend)
    module.k8s → ../../terraform
    workspace "source"   → kubeconfig-k3d-dr-source,   initdb + backups
    workspace "recovery" → kubeconfig-k3d-dr-recovery, recovery from object store

  [worker host]
    compose Garage :19091
         ^
         | host.k3d.internal:19091 / bucket cnpg / run-id prefix
  k3d-dr-source   --Backup CR--> S3
  k3d-dr-recovery --recovery---> same endpoint/prefix
```

- Just recipes always export the kubeconfig that matches the selected workspace before apply.
- Run-id object prefix stays script-owned (same as today); TF restore inputs consume that prefix/destination path for the recovery apply.

## Components

### `terraform/` (module.k8s)

New variables (defaults safe for prod):

| Variable | Type | Default | Role |
| --- | --- | --- | --- |
| `postgresql_restore_from_object_store` | bool | `false` | Switch Helm cluster values to recovery mode |
| `postgresql_restore_cluster_name` | string | `""` | Source cluster name in the object store |
| `postgresql_restore_destination_path` | string | `""` | e.g. `s3://cnpg/<prefix>` |

S3 endpoint / bucket / keys for restore **reuse** existing `postgresql_backup_s3_*` (and/or Garage-derived locals when those are set). No duplicate credential vars unless a gap appears during implement.

When `postgresql_restore_from_object_store` is true:

- Cluster chart values use recovery / object_store bootstrap (equivalent of today’s `cnpg-restore-values.yaml`: `mode: recovery`, method object_store, backups off on target).
- Do **not** emit `bootstrap.initdb`.
- `postgresql_backup_enabled` must be false for that apply (target does not write WAL into the source prefix).

When false: keep today’s `initdb` + optional backups behavior.

Chart pin: today’s `helm_release.postgresql_cluster` uses cloudnative-pg `cluster` **0.5.0** with `bootstrap.initdb`; the deleted harness used chart **0.8.1** `mode: recovery`. Implement must pick one compatible chart API and bump the TF release if needed so restore values and operator CRDs match — do not mix 0.5.0 initdb shape with 0.8.1 recovery keys on the wrong chart.

### `examples/disaster-recovery/`

- Keep `main.tf` / `variables.tf` / `backend.tf` (local); thin day-2 profile (apps mostly off) as today.
- Add `locals.dr` keyed by `terraform.workspace` with entries only for `source` and `recovery`. Unknown workspace → `precondition` / explicit error.
- Map fields at minimum: implied kubeconfig/env naming for docs+Just, `cloudnative_pg_enabled=true`, backup vs restore flags, S3 endpoint/bucket/keys, restore cluster name + destination path inputs (path may be injected via `TF_VAR_` / env from scripts that know the run-id).
- Both workspaces call the same `module "k8s"` with map-selected arguments.

### Scripts and Just

Move under `examples/disaster-recovery/scripts/`:

- Keep: `k3d-create.sh`, `common.sh`, `marker.sh`, `backup-now.sh`, `restore-check.sh`
- Drop: `enable-source-backups.sh`, `restore.sh`, and Helm value YAMLs (`cnpg-source-backup-values.yaml`, `cnpg-restore-values.yaml`)

Just:

- `provision-source` / `provision-recovery`: `terraform workspace select` (create if needed) + apply with matching `KUBECONFIG` / `KUBE_CONFIG_PATH`
- `ci-e2e`: Garage two-step start → source k3d → provision-source → marker → backup-now → recovery k3d → provision-recovery → restore-check
- Remove recipes that only wrapped the deleted Helm installers
- Paths stop referencing `k3d-local/`

### Isolation / tests

- Delete `k3d-local/tests/isolation.tftest.hcl` and the nested TF root files.
- Extend `tests/isolation.sh` (or equivalent) to assert: no `k3d-local/` tree; no Helm Cluster installer scripts; `locals.dr` / workspaces; restore vars wired in root module; ci-e2e uses provision recipes not Helm restore.

## Flow

1. Ensure `.env` + `docker compose` Garage + `garage-init` (existing design).
2. Create source k3d cluster; `workspace select source`; apply → CNPG Cluster with initdb + barman to Garage.
3. Insert marker; create Backup CR; wait Completed; confirm objects under run-id prefix.
4. Create recovery k3d cluster; `workspace select recovery`; apply with restore vars pointing at same endpoint/prefix/cluster name → CNPG recovery.
5. `restore-check`: marker count/hash; optional target-only write if primary writable.
6. No teardown in Just (CI may delete unique cluster names / Compose in `always()`).

## Failure modes

| Failure | Expected behavior |
| --- | --- |
| Workspace not `source`/`recovery` | Plan/apply fails via precondition |
| Restore apply without completed backup / wrong prefix | Cluster stuck recovering; `restore-check` fails — do not claim pass |
| Garage down / bad `host.k3d.internal` | Backup or recovery fails; surface via Backup/Cluster status |
| Mismatched kubeconfig vs workspace | Prevented by Just exporting the matching kubeconfig before apply |

## Verification

- Isolation shell asserts (layout + wiring)
- Live `just ci-e2e` on k3d with host Garage (required before calling the implement done)
- `terraform fmt` on touched `.tf` files; plan against both workspaces when a cluster context exists

## Out of scope / follow-ups

- Switching DR Postgres ownership to Argo ApplicationSet overlays
- Auto-detecting restore completion inside Terraform (stay wait-in-scripts)
- Sharing one Terraform state across clusters without workspaces

## Relationship to prior spec

Builds on `docs/superpowers/specs/2026-11-11-dr-garage-compose-design.md` (host Garage Compose). This spec replaces the nested `k3d-local` Helm Cluster path with dual workspace `module.k8s` applies and TF recovery.
