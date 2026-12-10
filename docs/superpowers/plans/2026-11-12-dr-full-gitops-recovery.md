# DR Full GitOps Recovery Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use
> superpowers:subagent-driven-development (recommended) or
> superpowers:executing-plans to implement this plan task-by-task. Steps use
> checkbox (`- [ ]`) syntax for tracking.

**Goal:** Make `examples/disaster-recovery/` provision source and recovery
k3d clusters like `examples/complete` (Argo + `features.k3d`-class roster),
restore CNPG from host Compose Garage, wait for apps Synced/Healthy, and
delete `ensure-cnpg-operator.sh`.

**Architecture:** Dual Terraform workspaces keep calling `module.k8s`.
Source uses Argo profile `dr-source` (k3d roster + CNPG backups to
`host.k3d.internal`). Recovery uses profile `dr-recovery` (same roster +
CNPG `mode: recovery` / `object_store`). TF never owns the CNPG Cluster
Helm release. Host Garage remains the shared object store.

**Tech Stack:** Terraform 1.15.0, k3d 5.9.0, Argo CD, CNPG cluster chart
0.8.1 / operator 0.29.0, Docker Compose Garage, just, SOPS, bash

**Spec:**
[DR full GitOps recovery design](../specs/2026-11-11-dr-full-gitops-recovery-design.md)

## Global Constraints

- Match core cluster enables from `examples/complete` (minus ARC).
- `cloudnative_pg_enabled = false` on both DR workspaces.
- Argo `platform-sops-secrets-operator` stays `enabled: "false"`.
- ARC / GHA runners stay off on DR overlays.
- Host Compose Garage for CNPG backup/restore
  (`http://host.k3d.internal:${GARAGE_S3_PORT}`).
- No `PG_CONN_STR` / Neon in the DR justfile or workflow.
- Markdown lines ≤ 100 characters (`.editorconfig`).
- Every new `helm_release` gated by a boolean (none expected for CNPG
  Cluster).

## File map

| Path | Responsibility |
| --- | --- |
| `argocd/platform/cnpg-cluster/values-dr-host-s3.yaml` | Source CNPG backups → host Garage |
| `argocd/platform/cnpg-cluster/values-dr-recovery.yaml` | Recovery CNPG `mode: recovery` |
| `argocd/config/features.dr-source.yaml` | Overlay like k3d + host-S3 valueFile |
| `argocd/config/features.dr-recovery.yaml` | Overlay like k3d + recovery valueFile |
| `argocd/profiles/dr-source/` | Kustomize → `features.dr-source.yaml` |
| `argocd/profiles/dr-recovery/` | Kustomize → `features.dr-recovery.yaml` |
| `terraform/variables.tf` | Allow `dr-source` / `dr-recovery` profiles |
| `examples/disaster-recovery/main.tf` | Complete-like module wiring per workspace |
| `examples/disaster-recovery/providers.tf` | SOPS provider (from complete) |
| `examples/disaster-recovery/secrets.enc.yaml` | Symlink or reuse complete secrets |
| `examples/disaster-recovery/justfile` | Provision, wait Argo, drop ensure script |
| `examples/disaster-recovery/tests/isolation.sh` | Assert new wiring |
| `.github/workflows/dr-test.yaml` | SOPS/Tailscale secrets allowed |
| `scripts/check-features-overlays.sh` | Validate new overlays/profiles |
| Delete `scripts/ensure-cnpg-operator.sh` | Operator from Argo only |

## Review Focus

- Dual ownership of Cluster/postgresql (TF + Argo) must not happen
- Recovery profile must not initdb over an empty PVC when restore intended
- Host Garage down / wrong port → backup or recovery fails visibly
- Verdaccio/GHA overlay checks must see `features.dr-*.yaml` and agree with
  TF flags
- CI without age key / GitHub token must fail clearly at provision, not
  hang forever

---

### Task 1: CNPG host-S3 and recovery value files

**Files:**
- Create: `argocd/platform/cnpg-cluster/values-dr-host-s3.yaml`
- Create: `argocd/platform/cnpg-cluster/values-dr-recovery.yaml`
- Test: `examples/disaster-recovery/tests/isolation.sh` (later task wires
  asserts; this task uses `helm template` locally)

**Interfaces:**
- Consumes: chart 0.8.1 keys from `values-k3d.yaml` / upstream recovery
  schema
- Produces: basenames `values-dr-host-s3.yaml`, `values-dr-recovery.yaml`
  for overlay `valueFiles`

- [x] **Step 1: Write failing isolation asserts (add temporarily or skip
  until Task 6)**

Prefer implementing files first; Task 6 adds greps. Local check:

```bash
test -f argocd/platform/cnpg-cluster/values-dr-host-s3.yaml
# Expected before create: exit 1
```

- [x] **Step 2: Add `values-dr-host-s3.yaml`**

Copy structure from `values-k3d.yaml`. Set:

```yaml
backups:
  enabled: true
  method: barmanObjectStore
  provider: s3
  destinationPath: s3://cnpg/cluster/postgresql
  endpointURL: http://host.k3d.internal:19091
  s3:
    bucket: cnpg
    path: /cluster/postgresql
    region: garage
    inheritFromIAMRole: false
  secret:
    create: false
    name: postgresql-s3-backup
  scheduledBackups: []
  retentionPolicy: "7d"
cluster:
  env:
    - name: AWS_DEFAULT_REGION
      value: garage
    - name: AWS_REGION
      value: garage
```

Note in a one-line comment: CI may publish Garage on a non-default port;
if so, a later overlay or TF-rendered note must document that DR source
defaults expect `GARAGE_S3_PORT=19091` unless values are templated. For
v1 pin port **19091** in Git (unique CI ports require either fixed 19091
in CI or a follow-up). Prefer fixing CI `GARAGE_S3_PORT` back to `19091`
with unique `COMPOSE_PROJECT_NAME` only (volumes isolated by project).

- [x] **Step 3: Add `values-dr-recovery.yaml`**

```yaml
mode: recovery
type: postgresql
fullnameOverride: postgresql
backups:
  enabled: false
recovery:
  method: object_store
  clusterName: postgresql
  database: app
  owner: app
  provider: s3
  destinationPath: s3://cnpg/cluster/postgresql
  endpointURL: http://host.k3d.internal:19091
  s3:
    bucket: cnpg
    path: /cluster/postgresql
    region: garage
    inheritFromIAMRole: false
  secret:
    create: false
    name: postgresql-s3-backup
cluster:
  instances: 1
  enableSuperuserAccess: true
  storage:
    size: 10Gi
    storageClass: local-path
  env:
    - name: AWS_DEFAULT_REGION
      value: garage
    - name: AWS_REGION
      value: garage
```

Align keys with chart 0.8.1 / old `cnpg-restore-values.yaml`. Do not invent
`bootstrap.recovery` blobs.

- [x] **Step 4: Helm-template sanity**

```bash
tmpdir=$(mktemp -d)
helm pull --repo https://cloudnative-pg.github.io/charts cluster \
  --version 0.8.1 --untar --untardir "$tmpdir"
helm template postgresql "$tmpdir/cluster" \
  -f argocd/platform/cnpg-cluster/values.yaml \
  -f argocd/platform/cnpg-cluster/values-dr-host-s3.yaml \
  | yq -e 'select(.kind=="Cluster") | .spec.backup.barmanObjectStore.endpointURL'
# Expected: http://host.k3d.internal:19091
helm template postgresql "$tmpdir/cluster" \
  -f argocd/platform/cnpg-cluster/values-dr-recovery.yaml \
  | yq -e 'select(.kind=="Cluster") | .spec.bootstrap.recovery'
# Expected: non-null recovery bootstrap (not initdb-only)
```

- [x] **Step 5: Commit**

```bash
git add argocd/platform/cnpg-cluster/values-dr-host-s3.yaml \
  argocd/platform/cnpg-cluster/values-dr-recovery.yaml
git commit -m "feat(cnpg): add DR host-S3 and recovery value overlays"
```

---

### Task 2: Features overlays + Argo profiles

**Files:**
- Create: `argocd/config/features.dr-source.yaml`
- Create: `argocd/config/features.dr-recovery.yaml`
- Create: `argocd/profiles/dr-source/kustomization.yaml`
- Create: `argocd/profiles/dr-recovery/kustomization.yaml`
- Modify: `scripts/check-features-overlays.sh`

**Interfaces:**
- Consumes: value file basenames from Task 1
- Produces: profile names `dr-source` / `dr-recovery` for
  `argocd_features_profile`

- [x] **Step 1: Write `features.dr-source.yaml`**

Start from `features.k3d.yaml`. Keep Verdaccio / OTS enables. Change CNPG
cluster helm entry to:

```yaml
- name: platform-cnpg-cluster-helm
  enabled: "true"
  valueFiles:
    - values-dr-host-s3.yaml
```

Do not enable ARC entries.

- [x] **Step 2: Write `features.dr-recovery.yaml`**

Same as k3d extras (Verdaccio / OTS), CNPG:

```yaml
- name: platform-cnpg-cluster-helm
  enabled: "true"
  valueFiles:
    - values-dr-recovery.yaml
```

- [x] **Step 3: Add profiles (copy `argocd/profiles/k3d`)**

`argocd/profiles/dr-source/kustomization.yaml`: patch overlay path to
`argocd/config/features.dr-source.yaml`; hermes `profileValues` stay
`values-k3d.yaml` (same as k3d).

`argocd/profiles/dr-recovery/kustomization.yaml`: overlay
`features.dr-recovery.yaml`; hermes `values-k3d.yaml`.

- [x] **Step 4: Extend `check-features-overlays.sh`**

After the k3d CNPG `values-k3d.yaml` check, add:

```bash
dr_src_after=$(merge_enabled "$features" argocd/config/features.dr-source.yaml)
dr_src_vf=$(echo "$dr_src_after" | yq -r \
  '.[] | select(.name == "platform-cnpg-cluster-helm") | (.valueFiles // [])[]')
if [[ "$dr_src_vf" != *values-dr-host-s3.yaml* ]]; then
  echo "dr-source CNPG must layer values-dr-host-s3.yaml" >&2
  exit 1
fi
dr_rec_after=$(merge_enabled "$features" argocd/config/features.dr-recovery.yaml)
dr_rec_vf=$(echo "$dr_rec_after" | yq -r \
  '.[] | select(.name == "platform-cnpg-cluster-helm") | (.valueFiles // [])[]')
if [[ "$dr_rec_vf" != *values-dr-recovery.yaml* ]]; then
  echo "dr-recovery CNPG must layer values-dr-recovery.yaml" >&2
  exit 1
fi
# kustomize build both profiles; assert overlay paths
```

Mirror the existing k3d kustomize assertions for the new profiles.

- [x] **Step 5: Run overlay check**

```bash
bash scripts/check-features-overlays.sh
# Expected: exit 0
```

- [x] **Step 6: Commit**

```bash
git add argocd/config/features.dr-source.yaml \
  argocd/config/features.dr-recovery.yaml \
  argocd/profiles/dr-source argocd/profiles/dr-recovery \
  scripts/check-features-overlays.sh
git commit -m "feat(argo): add dr-source and dr-recovery feature profiles"
```

---

### Task 3: Allow new profiles in Terraform

**Files:**
- Modify: `terraform/variables.tf` (`argocd_features_profile` validation)

**Interfaces:**
- Consumes: profile directory names from Task 2
- Produces: validation allowing `"prod"`, `"k3d"`, `"dr-source"`,
  `"dr-recovery"`

- [x] **Step 1: Update validation**

```hcl
variable "argocd_features_profile" {
  description = "Argo features overlay / profiles/<name> (prod, k3d, dr-source, dr-recovery)"
  type        = string
  default     = "prod"

  validation {
    condition = contains(
      ["prod", "k3d", "dr-source", "dr-recovery"],
      var.argocd_features_profile
    )
    error_message = "argocd_features_profile must be prod, k3d, dr-source, or dr-recovery."
  }
}
```

- [x] **Step 2: Commit**

```bash
git add terraform/variables.tf
git commit -m "feat(tf): allow dr-source and dr-recovery Argo profiles"
```

---

### Task 4: Rewire DR example module like complete

**Files:**
- Create: `examples/disaster-recovery/providers.tf` (from complete)
- Create: `examples/disaster-recovery/secrets.enc.yaml` — prefer
  `ln -s ../complete/secrets.enc.yaml secrets.enc.yaml` if git allows
  symlinks; else document copy + decrypt path. Prefer symlink.
- Modify: `examples/disaster-recovery/main.tf`
- Modify: `examples/disaster-recovery/variables.tf` (add missing complete
  passthroughs only if required; ask before inventing new toggles —
  prefer literals in `main.tf`)

**Interfaces:**
- Consumes: `local.secrets` from SOPS file; workspace →
  `argocd_features_profile`
- Produces: module inputs matching complete enables;
  `cloudnative_pg_enabled = false`

- [x] **Step 1: Add providers + secrets symlink**

```bash
cp examples/complete/providers.tf examples/disaster-recovery/providers.tf
# Adjust if paths differ; keep carlpett/sops.
cd examples/disaster-recovery && ln -sf ../complete/secrets.enc.yaml \
  secrets.enc.yaml
```

- [x] **Step 2: Rewrite `locals.dr` and `module.k8s`**

Workspace map (concept):

```hcl
locals {
  secrets = yamldecode(data.sops_file.secrets.raw)
  dr = {
    source = {
      argocd_features_profile = "dr-source"
      postgresql_backup_enabled = true
    }
    recovery = {
      argocd_features_profile = "dr-recovery"
      postgresql_backup_enabled = true # Secret still needed for restore chart
    }
  }
  _ws = local.dr[terraform.workspace]
}
```

Module must set (literals / secrets like complete):

- `argocd_enabled = true`, `argocd_ui_enabled = true`
- `argocd_root_app_enabled` sequenced like complete greenfield if needed
- `argocd_features_profile = local._ws.argocd_features_profile`
- `cloudnative_pg_enabled = false`
- `sops_secrets_operator_enabled = true`
- `tailscale_operator_enabled = true` (+ OAuth from secrets)
- `object_storage_enabled = true` (in-cluster Garage for Verdaccio)
- `postgresql_backup_enabled = true`
- `postgresql_backup_s3_endpoint = "http://host.k3d.internal:19091"`
- `postgresql_backup_s3_bucket = "cnpg"`
- `postgresql_backup_s3_access_key` / `secret_key` from host Garage
  `.env` at apply time (Just passes `-var`), **not** empty — overrides
  in-cluster Garage keys for the CNPG Secret
- Coder / Backstage / OTS / Hermes / Verdaccio / Mailpit / cursor as
  complete
- `github_actions_runners_enabled = false`
- Remove dependency on TF restore vars for Cluster ownership; recovery is
  GitOps values

Keep `check "dr_workspace"`.

- [x] **Step 3: `terraform validate` in DR with workspace source**

```bash
export SOPS_AGE_KEY=... # or age keys file
devbox run -- terraform -chdir=examples/disaster-recovery init -input=false
devbox run -- terraform -chdir=examples/disaster-recovery \
  workspace select source || \
  terraform -chdir=examples/disaster-recovery workspace new source
devbox run -- terraform -chdir=examples/disaster-recovery validate
# Expected: Success
```

- [x] **Step 4: Commit**

```bash
git add examples/disaster-recovery/
git commit -m "feat(dr): wire disaster-recovery like complete with DR profiles"
```

---

### Task 5: Justfile + drop ensure-cnpg-operator

**Files:**
- Modify: `examples/disaster-recovery/justfile`
- Delete: `examples/disaster-recovery/scripts/ensure-cnpg-operator.sh`
- Create: `examples/disaster-recovery/scripts/wait-argo-healthy.sh`
- Modify: `examples/disaster-recovery/README.md`

**Interfaces:**
- Consumes: provision apply; Argo apps in cluster
- Produces: `ci-e2e` without ensure script; wait helper exit 0 when apps
  Healthy

- [x] **Step 1: Write `wait-argo-healthy.sh`**

```bash
#!/usr/bin/env bash
set -euo pipefail
# Wait until every Application in argocd ns is Synced+Healthy or timeout.
# Skip apps with sync status Unknown if disabled — list enabled only via
# kubectl get applications -n argocd.
# Exit 1 on timeout with kubectl get applications -n argocd printed.
```

Implement a 45–90 minute friendly loop for CI (`timeout-minutes: 90`).

- [x] **Step 2: Update provision recipes**

- Remove all `ensure-cnpg-operator.sh` calls.
- After `terraform apply`, call `wait-argo-healthy.sh`.
- Pass Garage keys into apply for `postgresql_backup_s3_*`.
- Pin `GARAGE_S3_PORT=19091` in ci-e2e (unique Compose project name only)
  so Git values match.
- `marker-insert` / `backup-now` / `restore-check` stay; Cluster name
  `postgresql`.
- Source: after Healthy, marker + backup.
- Recovery: after Healthy, restore-check.

- [x] **Step 3: Delete ensure script**

```bash
git rm examples/disaster-recovery/scripts/ensure-cnpg-operator.sh
```

- [x] **Step 4: README** — document full GitOps recovery, secrets, profiles
  `dr-source` / `dr-recovery`, host Garage, ARC off. Wrap ≤100 cols.

- [x] **Step 5: Commit**

```bash
git add examples/disaster-recovery/
git commit -m "feat(dr): Argo-wait provision; remove ensure-cnpg-operator"
```

---

### Task 6: Isolation tests + CI workflow

**Files:**
- Modify: `examples/disaster-recovery/tests/isolation.sh`
- Modify: `.github/workflows/dr-test.yaml`

**Interfaces:**
- Consumes: files from Tasks 1–5
- Produces: isolation exit 0; workflow with SOPS secrets

- [x] **Step 1: Update isolation asserts**

Must fail if:

- `ensure-cnpg-operator.sh` exists
- `cloudnative_pg_enabled = true` in DR `locals.dr`
- missing `features.dr-source.yaml` / `dr-recovery` / value files
- ci-e2e lacks wait-argo / still calls ensure script
- ARC recipes enabled in DR overlays

Must pass host Garage compose inline config checks (existing).

Remove asserts that forbid SOPS/Tailscale in `dr-test.yaml`.

- [x] **Step 2: Run isolation**

```bash
bash examples/disaster-recovery/tests/isolation.sh
# Expected: PASS lines, exit 0
```

- [x] **Step 3: Update `dr-test.yaml`**

- Add `SOPS_AGE_KEY` (and any secrets complete CI uses for apply) from
  GitHub Actions secrets.
- Keep `gha-runners`, unique cluster names, Compose project name.
- Set `GARAGE_S3_PORT: "19091"` (fixed to match Git values).
- Paths: include `argocd/config/features.dr-*.yaml`,
  `argocd/platform/cnpg-cluster/values-dr-*.yaml`,
  `argocd/profiles/dr-*`.

- [x] **Step 4: Commit**

```bash
git add examples/disaster-recovery/tests/isolation.sh \
  .github/workflows/dr-test.yaml
git commit -m "test(dr): isolation + CI for full GitOps recovery"
```

---

### Task 7: Live k3d verify (required)

**Files:** none committed (evidence in PR description only)

- [x] **Step 1: Run local or CI `ci-e2e`**

```bash
devbox run -- just --justfile examples/disaster-recovery/justfile ci-e2e
```

Expected: source Synced/Healthy → backup completed → recovery
Synced/Healthy → restore-check pass.

- [ ] **Step 2: Record evidence in PR** (commands + outcomes; no secrets)

- [x] **Step 3: If failures, fix in follow-up commits on same branch**

---

## Spec coverage (self-review)

| Spec requirement | Task |
| --- | --- |
| Core cluster roster / complete-like TF | 4 |
| Avoid ARC + Argo SOPS + TF CNPG Cluster | 2, 4, 6 |
| Host Compose Garage for CNPG | 1, 5 |
| `dr-recovery` profile + mode recovery | 1, 2, 3 |
| Delete ensure-cnpg-operator | 5 |
| Dual workspaces | 4, 5 |
| Synced/Healthy success | 5, 7 |
| CI may use SOPS/Tailscale | 6 |
| Reuse complete secrets pattern | 4 |

No TBD placeholders in task steps. Profile names consistent:
`dr-source` / `dr-recovery`.
