# Forgejo (ADR-043) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans
> (or superpowers:subagent-driven-development) to implement this plan task by
> task. Repo skills that apply to every task: `adding-an-app`,
> `changing-app-secrets`, `testing-app-changes`, `committing-and-pushing`.
> Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Forgejo running on the k3d sandbox per ADR-043 — Pocket ID login,
HTTPS Git with LFS on Garage, a working push-mirror, and a tested
`forgejo dump` backup and restore. Prod and DR stay off.

**Architecture:** Official Forgejo chart `17.3.3` as Argo app `app-forgejo`
in `platform-apps`; Terraform owns the per-cluster pieces (ConfigMap
`forgejo-public`, Tailscale Ingress, Pocket ID client and Secret, Garage
buckets and S3 Secrets). One DB URI reaches the chart's split `[database]`
settings through an `initPreScript` bridge.

**Tech Stack:** Terraform (hashicorp/kubernetes, trozz/pocketid), Argo CD
ApplicationSet (`argocd/config/features*.yaml`), Forgejo Helm chart
(`code.forgejo.org/forgejo-helm`), CNPG, SOPS operator (`SopsSecret`
v1alpha3), Stakater Reloader, Tailscale operator Ingress, Garage S3, devbox
(helm, yq, gomplate, sops, kubeconform), k3d `homelab-sandbox`.

**Spec:** [2026-12-07-forgejo-implementation-design.md](../specs/2026-12-07-forgejo-implementation-design.md)
(read R1–R8 and the open questions first). **Decision record:**
[ADR-043](../../decisions/ADR-043-forgejo-deploy.md). Issue #103.

## Global Constraints

- **One PR** (`feat/forgejo`), tasks are its commits in order T1 → T4; the
  PR is **not merged** without the owner's explicit approval.
- **Cluster tests only on the owner's k3d sandbox** (DevPod
  `homelab-sandbox-*`), never a cloud runner or cloud agent.
- **Never print secrets** (passwords, tokens, client secrets, URIs with
  credentials, OTPs, age keys): `read -rs`, stdin, key names / lengths /
  sha256 prefixes only.
- **On GitHub write "owner"**, never the owner's name.
- Do not `just destroy`, `k3d-down`, recreate the sandbox, or delete
  Ingresses / Tailscale devices. Stop if a plan replaces or destroys an
  Ingress, Namespace or `ts-*` proxy, or changes a hostname / `tsSuffix`.
- Commits: Conventional Commits, scope `forgejo`, header ≤ 100 chars; the
  head commit has **no** `[skip ci]` (not docs-only).
- Progress: a `СТАТУС:` block (done / next / blockers / model) about every
  5 minutes of work.

| Pinned | Value |
| --- | --- |
| Chart | `code.forgejo.org/forgejo-helm` `forgejo` `17.3.3` (appVersion `15.0.12`) |
| Image | `code.forgejo.org/forgejo/forgejo:15.0.12-rootless@sha256:b670d7724274e1d5c7801b76017b7267e6e5432aa4fe8bed49f781d09476b9dd` (pulled 2026-12-07) |
| Release / names | Argo app `app-forgejo`, `fullnameOverride: forgejo` → Deployment `forgejo`, Service `forgejo-http:3000`, PVC `forgejo-data` |
| Namespace | `platform-apps` (`createNamespace: "false"`) |
| Argo rows | `app-forgejo-database` (directory `argocd/forgejo`, ns `postgresql`, wave `4`, base **on**), `app-forgejo` (helm, `argocd/apps/forgejo`, `secretsPath: argocd/apps/forgejo/secrets`, wave `10`, base off, k3d on with `valueFiles: [values-k3d.yaml, values-backup.yaml]`) |
| TF flags | `forgejo_enabled`, `forgejo_backup_enabled` (bool, default `false`); `examples/complete/main.tf` literals `true` |
| Host | `forgejo${local.ts_suffix}`, `local.forgejo_url = "https://forgejo${local.ts_suffix}.${local.base_domain}"` |
| OIDC | client id `forgejo`, group `forgejo-users`, auth source `pocket-id`, callback `${local.forgejo_url}/user/oauth2/pocket-id/callback` |
| Buckets | `forgejo-k3d-data`, `forgejo-k3d-backup` (TF vars `forgejo_data_bucket`, `forgejo_backup_bucket`, module defaults `forgejo-data` / `forgejo-backup`; `examples/complete` literals the k3d names) |
| Secrets | `forgejo-db` (`DATABASE_URL`), `forgejo-admin` (`username`, `password`), `postgresql-forgejo-role` (ns postgresql) — SopsSecrets; `forgejo-oidc` (`key`, `secret`), `forgejo-s3` (`MINIO_ENDPOINT`, `MINIO_BUCKET`, `MINIO_LOCATION`, `MINIO_ACCESS_KEY_ID`, `MINIO_SECRET_ACCESS_KEY`), `forgejo-backup-s3` (`AWS_ENDPOINT_URL`, `AWS_DEFAULT_REGION`, `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY`, `BUCKET`) — TF |
| ConfigMap | `forgejo-public` (TF): `ROOT_URL` (`${forgejo_url}/`), `DOMAIN` (ts host FQDN), `OIDC_DISCOVERY_URL` (`${pocket_id_app_url}/.well-known/openid-configuration`) |

## Review Focus

1. **DB URI shapes** — no port, `postgres://` vs `postgresql://`, `?sslmode=`
   and other params, percent-encoded `@ : / %` in the password: the bridge
   must produce the exact decoded values or fail loudly, never write a
   half-parsed `[database]`. Pinned by `scripts/test-forgejo-db-uri.sh` (T3).
2. **Restart with an existing `app.ini`** — the chart keeps the generated
   secret keys, but a changed `DATABASE_URL` or `ROOT_URL` must win on the
   next roll. Pinned live in T3 (Reloader roll after a ConfigMap change, and
   `app.ini` shows the new value).
3. **Pocket ID unreachable at pod start** — `configure-gitea` runs
   `gitea admin auth add/update-oauth` with the discovery URL; if that fails
   the pod must not stay down for the local admin. Checked live in T3
   (scale Pocket ID to 0 briefly is **not** allowed on a shared sandbox →
   instead read the `configure-gitea` script behaviour and record it in the
   runbook; if it blocks start, note it under Consequences in the PR).
4. **Backup pod placement and consistency** — RWO PVC: the CronJob must land
   on the Forgejo node; a dump during a push must still restore. Pinned by
   podAffinity in `check-forgejo.sh` (T4) and by the restore drill.
5. **Argo prune / app delete** must not delete `forgejo-data`. Pinned by the
   PVC annotation assertion in `check-forgejo.sh` (T3).

---

## Task 0 — Preflight (no repo changes)

- [ ] **0.1 Lease and locate the sandbox.** If the `devpod-lease` skill is
  installed on the host, follow it (`status`, sweep, `claim <ws> --ticket
  vymarkov/k8s-homelab#103`); otherwise stop and ask the owner which sandbox
  to use. Then `testing-app-changes` step 2: running `homelab-sandbox`, state
  checkout (highest serial), `ENV` from the Homepage Ingress host, root
  `targetRevision` must be `master` (otherwise coordinate). Record the
  baseline (step 3) into a scratch dir.
- [ ] **0.2 Pin the image digest:** `devbox run -- crane digest
  code.forgejo.org/forgejo/forgejo:15.0.12-rootless` (or `skopeo inspect`);
  write it into the Pinned table of this plan in the T3 commit.
- [ ] **0.3 Forgejo 15 facts** (cheat sheet for the v15 docs, or the binary:
  `docker run --rm <image> forgejo help`/source): (a) does the OIDC client
  send PKCE (decides `pkce_enabled`); (b) valid `oauth2_client.USERNAME`
  values; (c) does `MINIO_BUCKET_LOOKUP_TYPE` exist. Record the answers in
  the spec's "Left to the builder" with sources.
- [ ] **0.4 CNPG backup health** (read-only, as Vaultwarden plan 0.5):
  `ContinuousArchiving=True` and a completed `Backup`. Failing → record, do
  not fix here.

## Task 1 — `feat(forgejo): terraform host, OIDC client, S3 secrets and buckets`

**Files:**
- Modify: `terraform/variables.tf` (`forgejo_enabled`, `forgejo_backup_enabled`, `forgejo_data_bucket`, `forgejo_backup_bucket`)
- Create: `terraform/forgejo.tf` (copy `terraform/vaultwarden.tf` shape, **no namespace**: use `kubernetes_namespace_v1.platform_apps.metadata[0].name`)
- Modify: `terraform/pocketid-oidc.tf`, `terraform/locals.tf` (`homepage_annotations["forgejo"]`), `terraform/network-policies.tf`
- Modify: `examples/complete/main.tf`, `examples/complete/variables.tf` (default bucket list only), `examples/complete/README.md`
- Modify: `scripts/check-homepage-tf.sh`
- Modify: `docs/agents/secret-exceptions.md`, `docs/oidc-pocket-id.md`

**Interfaces:**
- Produces: ConfigMap `forgejo-public` keys `ROOT_URL`, `DOMAIN`,
  `OIDC_DISCOVERY_URL`; Secrets `forgejo-oidc` (`key`, `secret`),
  `forgejo-s3`, `forgejo-backup-s3` (keys in the Pinned table); Ingress
  `forgejo` → Service `forgejo-http:3000`; outputs `forgejo_url`.

- [ ] **Step 1: Failing check.** Add to `scripts/check-homepage-tf.sh`, next
  to the Vaultwarden lines:
  `grep -q 'merge(local.tailscale_ingress_annotations, local.homepage_annotations\["forgejo"\])' terraform/forgejo.tf`,
  `grep -q 'forgejo\${local.ts_suffix}' terraform/locals.tf`,
  `grep -q 'app.kubernetes.io/instance=app-forgejo' terraform/locals.tf`.
  Run `devbox run -- bash scripts/check-homepage-tf.sh` → FAIL (no
  `terraform/forgejo.tf`).
- [ ] **Step 2: Variables.** Four variables above; descriptions cite ADR-043;
  `forgejo_backup_enabled` says it gates only the backup Secret (spec R7).
- [ ] **Step 3: `terraform/forgejo.tf`.** Locals `forgejo_ts_host`,
  `forgejo_url`, `forgejo_service = "forgejo-http"`, `forgejo_port = 3000`.
  ConfigMap (`argocd_enabled && forgejo_enabled`); Ingress (`… &&
  tailscale_operator_enabled`, Homepage annotations); `forgejo-s3`
  (`… && object_storage_enabled`; `MINIO_ENDPOINT` = Garage endpoint without
  scheme, `MINIO_LOCATION` = `local.object_storage_region`, precondition
  bucket ∈ `object_storage_buckets`); `forgejo-backup-s3` (`… &&
  forgejo_backup_enabled && object_storage_enabled`, Vaultwarden key shape,
  same precondition); output `forgejo_url`.
- [ ] **Step 4: Pocket ID.** Copy the Vaultwarden block:
  `pocketid_group.forgejo_users` (`depends_on = [pocketid_group.immich_users]`),
  `pocketid_client.forgejo` (`is_public = false`, `pkce_enabled` per 0.3,
  callback above, `allowed_user_groups`), `kubernetes_secret_v1.forgejo_oidc`
  (`key` = client id, `secret` = client secret). Counts
  `var.pocketid_oidc_enabled && var.forgejo_enabled` (+ `&& argocd_enabled`
  on the Secret).
- [ ] **Step 5: Homepage + NetworkPolicy.** `homepage_annotations["forgejo"]`
  (name `Forgejo`, group `Development`, icon `forgejo.png`, description
  `Git forge`, pod-selector `app.kubernetes.io/instance=app-forgejo`);
  `forgejo-allow-ingress` copying the OTS policy, port 3000, count
  `network_policies_enabled && forgejo_enabled`.
- [ ] **Step 6: Examples.** `examples/complete/main.tf`: `forgejo_enabled =
  true`, `forgejo_backup_enabled = true`, `forgejo_data_bucket =
  "forgejo-k3d-data"`, `forgejo_backup_bucket = "forgejo-k3d-backup"`
  (literals); append both buckets to the `object_storage_buckets` default and
  its description; README "Ready defaults" row.
- [ ] **Step 7: Docs.** `secret-exceptions.md`: `forgejo-oidc`,
  `forgejo-s3`, `forgejo-backup-s3` (reason: per cluster; Garage only, owner
  creates them without Garage). `docs/oidc-pocket-id.md`: Forgejo client
  row.
- [ ] **Step 8: Verify.** `devbox run -- terraform fmt -check -recursive
  terraform examples`; `devbox run -- bash -c 'cd terraform && terraform init
  -backend=false -input=false >/dev/null && terraform validate'`;
  `check-homepage-tf.sh` and `check-terraform-module.sh` → PASS.
- [ ] **Step 9: Commit** `feat(forgejo): terraform host, OIDC client, S3 secrets and buckets`.

## Task 2 — `feat(forgejo): CNPG database, role and SopsSecrets`

**Files:**
- Create: `argocd/forgejo/postgresql-database.yaml`, `argocd/forgejo/sopssecret-postgresql-forgejo-role.yaml.example` (+ `.enc.yaml`)
- Create: `argocd/apps/forgejo/secrets/sopssecret-forgejo-db.yaml.example`, `sopssecret-forgejo-admin.yaml.example` (+ `.enc.yaml` each)
- Modify: `argocd/platform/cnpg-cluster/values.yaml` (role `forgejo`, `passwordSecret: postgresql-forgejo-role`)
- Modify: `argocd/config/features.yaml` (row `app-forgejo-database`, base `enabled: "true"`), `argocd/config/disaster-recovery-test.yaml` (off, as Vaultwarden)
- Modify: `scripts/secrets-init.sh` header (`FORGEJO_DATABASE_URI`), `scripts/test-secrets-init.sh` (template count +3), `docs/sops-age-secrets.md` (contract rows)

**Interfaces:**
- Produces: Secret `forgejo-db` key `DATABASE_URL` =
  `postgresql://forgejo:<pw>@postgresql-rw.postgresql.svc.cluster.local:5432/forgejo`
  (override `FORGEJO_DATABASE_URI`); Secret `forgejo-admin` keys `username`
  (`forgejo-admin`), `password` (`tmpl.Exec "password" "forgejo-admin"`).

- [ ] **Step 1: Failing test.** Bump the expected template count in
  `scripts/test-secrets-init.sh` by 3; run it → FAIL (count mismatch).
- [ ] **Step 2: Templates.** Copy the Vaultwarden `.yaml.example` files,
  rename to forgejo (role password shared by role + URI through the same
  `tmpl.Exec "password" "forgejo"` id).
- [ ] **Step 3: Encrypt.** `devbox run -- just secrets-init` (creates only
  the three new `.enc.yaml`; never overwrites). Verify with `sops -d … | yq
  'keys'`-style key listing only.
- [ ] **Step 4: Database CR, role, features row.** As Vaultwarden (spec R8).
- [ ] **Step 5: Verify.** `test-secrets-init.sh`, `check-secret-templates.sh`,
  `check-secrets-path.sh`, `check-features-overlays.sh --against
  origin/master` (add `app-forgejo-database` to the allowlists and filters in
  the `--against` blocks, as `app-vaultwarden-database`) → PASS.
- [ ] **Step 6: Commit** `feat(forgejo): CNPG database, role and SopsSecrets`.

## Task 3 — `feat(forgejo): chart values, URI bridge, k3d overlay and Reloader`

**Files:**
- Create: `argocd/apps/forgejo/values.yaml`
- Create: `scripts/test-forgejo-db-uri.sh`, `scripts/check-forgejo.sh`
- Modify: `argocd/config/features.yaml` (row `app-forgejo`), `argocd/config/features.k3d.yaml`, `scripts/check-features-overlays.sh`
- Modify: `docs/testing/ui-checks.md` (Forgejo login), `TODO.md`

**Interfaces:**
- Consumes: T1 ConfigMap/Secrets, T2 Secrets.
- Produces: Deployment `forgejo`, Service `forgejo-http`, PVC `forgejo-data`;
  `initPreScript` contract: reads `$DATABASE_URL`, writes
  `$FORGEJO_DB_INI_DIR/.d/database` + symlink `$FORGEJO_DB_INI_DIR/database`
  (default dir `/env-to-ini-mounts/additionals/zz-db`).

- [ ] **Step 1: Failing test `scripts/test-forgejo-db-uri.sh`.** Extracts
  `.initPreScript` from `argocd/apps/forgejo/values.yaml` with `yq`, runs it
  in `bash -euo pipefail` with `FORGEJO_DB_INI_DIR=$tmp` per case, and
  asserts the fragment:

  | `DATABASE_URL` | Expect |
  | --- | --- |
  | `postgresql://forgejo:s3cret@postgresql-rw.postgresql.svc.cluster.local:5432/forgejo` | `HOST=postgresql-rw.postgresql.svc.cluster.local:5432`, `NAME=forgejo`, `USER=forgejo`, `PASSWD=s3cret`, `SSL_MODE=disable` |
  | `postgres://u:p@h/db?sslmode=require` | `HOST=h:5432`, `NAME=db`, `SSL_MODE=require` |
  | `postgresql://u:p%40ss%3Aw%2Fd%25@h:6543/db` | `PASSWD=p@ss:w/d%`, `HOST=h:6543` |
  | `mysql://u:p@h/db`, `postgresql://h/db`, empty | exit ≠ 0, no `database` file |

  Also asserts the symlink exists and the script prints no password. Run →
  FAIL (no values file).
- [ ] **Step 2: `argocd/apps/forgejo/values.yaml`** per the spec's
  "Workload contract", with `initPreScript` implementing the table above
  (one bash regex, percent-decoding with `printf '%b'`, `SSL_MODE` from
  `sslmode` default `disable`, `install -m 600`). Memory `emptyDir`
  `forgejo-db-ini` via `extraVolumes` + `extraInitVolumeMounts` at
  `/env-to-ini-mounts/additionals/zz-db`. `deployment.env` sets
  `FORGEJO_DB_INI_DIR` too.
- [ ] **Step 3: Run `test-forgejo-db-uri.sh`** → PASS.
- [ ] **Step 4: Failing check `scripts/check-forgejo.sh`.** `helm template
  app-forgejo oci://code.forgejo.org/forgejo-helm/forgejo --version 17.3.3
  -n platform-apps -f argocd/apps/forgejo/values.yaml` (+ `-f
  values-backup.yaml` once T4 exists) and assert with `yq`: Deployment
  `forgejo` metadata reload annotations equal exactly
  `forgejo-db,forgejo-admin,forgejo-oidc,forgejo-s3` and `forgejo-public`;
  PVC `forgejo-data` has `Delete=false,Prune=false`; no Ingress; image has
  `@sha256:`; values contain no `HOST`/`USER`/`PASSWD` under
  `gitea.config.database`; oauth `existingSecret: forgejo-oidc`;
  kubeconform `-strict` passes. Run → FAIL until the row/values agree, then
  wire the features row (`app-forgejo`, base off) and the k3d overlay entry
  (`enabled: "true"`, `valueFiles: [values-backup.yaml]` — add the file as
  an empty map now, filled in T4), and `app-forgejo` in the
  `check-features-overlays.sh` `--against` allowlists.
- [ ] **Step 5: Run all static checks** (testing step 1 loop, plus both new
  scripts) → PASS.
- [ ] **Step 6: Commit** `feat(forgejo): chart values, URI bridge, k3d overlay and Reloader`.
- [ ] **Step 7: Live proof (sandbox).** Override `argocd_code_revision` →
  `feat/forgejo` in the state checkout (Terraform change: state checkout must
  carry the branch's Terraform; ask the owner if it has other work). Plan:
  only adds (ConfigMap, Ingress, Secrets, group, client, buckets Job
  re-run) + root revision; anything else → stop. Apply, hard-refresh root.
  Verify the spec test-plan rows "Argo/Reloader", "UI over Tailscale", "SSO"
  (agent-created test users per Q-E, deleted afterwards), "HTTPS push + LFS +
  attachment", "Push-mirror", "DB URI"; plus Review Focus 2 (edit a
  `forgejo-public` value via Terraform override, pod rolls, `app.ini`
  updated, then revert). Save outputs for the evidence comment.

## Task 4 — `feat(forgejo): dump backup CronJob, restore runbook and drill`

**Files:**
- Modify: `argocd/apps/forgejo/values-backup.yaml` (`extraDeploy`: CronJob `forgejo-backup`)
- Create: `docs/runbooks/forgejo.md`, `docs/runbooks/forgejo-restore-job.yaml`
- Modify: `scripts/check-forgejo.sh`

**Interfaces:**
- Consumes: Secret `forgejo-backup-s3` (T1), PVC `forgejo-data` (T3).
- Produces: objects `s3://$BUCKET/dump/forgejo-<UTC>.tar.gz` + `.sha256`.

- [ ] **Step 1: Failing check.** `check-forgejo.sh` renders with
  `values-backup.yaml` and asserts: CronJob `forgejo-backup`, schedule
  `45 3 * * *`, `concurrencyPolicy: Forbid`, required podAffinity on
  `app.kubernetes.io/instance: app-forgejo` with `topologyKey:
  kubernetes.io/hostname`, PVC `forgejo-data` mounted `readOnly`, `envFrom`
  `forgejo-backup-s3`, both images digest-pinned. Run → FAIL.
- [ ] **Step 2: CronJob** per spec "Backup and restore design" §1 (Forgejo
  image init container `dump`, `amazon/aws-cli:2.22.35@sha256:6977c83a…`
  upload container, memory-limited `emptyDir` `/work` 3Gi, keep newest 14).
- [ ] **Step 3: Run `check-forgejo.sh`** → PASS. **Commit** `feat(forgejo): dump backup CronJob`.
- [ ] **Step 4: Live backup.** Sync; `kubectl -n platform-apps create job
  --from=cronjob/forgejo-backup forgejo-backup-manual-<ts>`; Job Complete;
  `aws s3 ls` shows archive + `.sha256`; answer ADR OQ2 (`tar -tzf | grep -E
  '(lfs|attachments)/'`). Missing objects → add the bucket sync (spec §2),
  re-run, commit `feat(forgejo): back up S3 objects with the dump`.
- [ ] **Step 5: Runbook + restore Job** (`docs/runbooks/forgejo.md`: backup,
  restore, OQ2 result, GitHub mirror owner step with `read -rs` token per
  R5, prod enablement checklist incl. R2 proof and StorageClass check).
- [ ] **Step 6: Restore drill** exactly as spec §4; pass criteria there.
  Commit `docs(forgejo): restore runbook and drill result`.

## Task 5 — Evidence and PR

- [ ] Re-run all static checks; push the branch with a head commit **without**
  `[skip ci]`; open the PR as draft (`gh pr create --draft --base master`),
  title `feat(forgejo): deploy Forgejo on k3d (ADR-043)`, body: summary,
  per-task sections, "Open questions for the owner" (spec table, chosen
  options with reasons), `Refs #103`, no personal names.
- [ ] Post the evidence comment in the `testing-app-changes` step 7 shape.
- [ ] Wait for CI green → `gh pr ready`. **Do not merge.** After the owner
  merges: sandbox back to `master` (testing step 8) and release the lease.

## Rollback

Flip `app-forgejo` off in `features.k3d.yaml` and `forgejo_enabled = false`;
the PVC survives (annotations), the DB row stays; delete PVC / DB only on the
owner's word.

## Execution log (2026-12-07)

Deviations from the plan above, in the order they happened:

- **Lease.** `devpod-lease` lives in the owner's dotfiles (not in this repo): the only pool
  workspace `homelab-sandbox-103` was held by the finished Vaultwarden thread (settled, 0 open
  PRs, verdict `done`); released it with `--force` per the skill and claimed it for #103.
- **Task 0.3.** Forgejo 15 facts: PKCE is undocumented, so the client is created with
  `pkce_enabled = false` (safe either way); `USERNAME` / `ACCOUNT_LINKING` left at defaults;
  `MINIO_BUCKET_LOOKUP_TYPE` not set.
- **Task 3.** Added `values-k3d.yaml` (`migrations.ALLOW_LOCALNETWORKS`) for the push-mirror test;
  the Reloader list also names the chart's own `forgejo`, `forgejo-init` and
  `forgejo-inline-config` Secrets (mounted volumes), derived by `scripts/check-forgejo.sh`.
- **Task 4.** The restore drill found that `forgejo-db.sql` cannot be replayed with `psql`
  (foreign-key table before its parent; two passes duplicate rows of tables without a unique
  key). The CronJob gained a `pg_dump -Fc` step and the restore Job uses `pg_restore`
  (runbook "Findings"). Re-ran the whole drill on a fresh seed with the final design.
- **Review Focus 3** (Pocket ID unreachable at pod start) was not exercised: stopping the shared
  Pocket ID on a shared sandbox is not allowed. `configure-gitea` runs `gitea migrate`, then the
  admin user, then the OAuth source in one script under `set -e` (read in the chart); so an
  unreachable Pocket ID at pod start would probably block the pod, local admin included
  (read, **not tested**). Noted as a risk in the PR.
- **Owner review (2026-12-07).** The owner answered the open questions one by one (ADR-043
  "Owner decisions"). Code changes that followed: backup off on k3d (`forgejo_backup_enabled =
  false`, `values-backup.yaml` out of the k3d overlay) and the `forgejo_s3_*` variables for a
  cluster without Garage (TLS now from `MINIO_USE_SSL` in `forgejo-s3`). Re-tested on the
  sandbox: Garage path after the change, then the variable path with temporary local files
  that fed the Garage keys through the new variables (Secrets, Reloader roll, LFS push and
  clone, attachment, push-mirror), then reverted; final `terraform plan`: no changes.
