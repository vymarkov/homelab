# Vaultwarden (ADR-041) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans
> (or superpowers:subagent-driven-development) to implement this plan task by
> task. Repo skills that apply to every task: `adding-an-app`,
> `changing-app-secrets`, `testing-app-changes`, `committing-and-pushing`.
> Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Vaultwarden 1.37.5 running on the k3d sandbox per ADR-041, with a
tested restore of its database and `/data` PVC (the ADR rollout gate). Prod
and DR stay off.

**Spec:** [2026-12-06-vaultwarden-implementation-design.md](../specs/2026-12-06-vaultwarden-implementation-design.md)
(read its R1–R7 and OQ1–OQ6 first). **Decision record:**
[ADR-041](../../decisions/ADR-041-bitwarden-vaultwarden.md). Issue #71.

**Tech stack:** Terraform (hashicorp/kubernetes, trozz/pocketid), Argo CD
ApplicationSet (`argocd/config/features*.yaml`), bjw-s app-template 4.6.2,
CNPG (chart 0.8.1, barman object store), SOPS operator (`SopsSecret`
v1alpha3), Stakater Reloader 2.2.18, Tailscale operator Ingress, Garage S3
(k3d), devbox (helm, yq, gomplate, sops, kubeconform), k3d `homelab-sandbox`.

## Global constraints (every task)

- **No merge without the owner's explicit "merge" in chat.** Colleague LGTM
  is not permission. Merge commits only (squash/rebase are disabled).
- **Cluster tests only on the owner's machines** (the k3d sandbox inside a
  DevPod `homelab-sandbox-*` workspace). Never a cloud runner or cloud agent.
- **Never print secrets**: no passwords, tokens, client secrets, DSNs with
  credentials, PHC hashes, age keys, OTPs. Read values with `read -rs`, pass
  them on stdin, show only key names, lengths or sha256 prefixes.
- **On GitHub write "owner"**, never the owner's name.
- Shipped as one PR (#156) at the owner's request; T1 → T4 are its commits
  in that order. The per-ticket PR flow below is superseded.
- One PR per ticket, in order T1 → T2 → T3 → T4. Each PR: draft →
  static checks → live k3d proof → evidence comment → ready for review →
  owner merges → sandbox root back to `master` (testing skill step 8).
- Do not `just destroy`, `k3d-down`, recreate the sandbox, delete Ingresses
  or Tailscale devices. Stop and ask if a Terraform plan replaces/destroys an
  Ingress, Namespace or `ts-*` proxy, or changes a hostname / `tsSuffix`.
- Progress report about every 5 minutes of work: a block starting with
  `СТАТУС:` — done / next / blockers / `Модель: <exact model id>`.
- Reply to the owner in Ukrainian; repo files and commits in English
  (commitlint conventional commits, scope `vaultwarden`).

## Pinned values

| Item | Value |
| --- | --- |
| Image | `ghcr.io/dani-garcia/vaultwarden:1.37.5-alpine@sha256:bbe684a02d6b0db54256ff88eac9754f4519284a7b26314afc241fd7d0918191` |
| Chart | `https://bjw-s-labs.github.io/helm-charts` `app-template` `4.6.2` |
| Namespace | `vaultwarden` |
| Argo rows | `app-vaultwarden-database` (directory `argocd/vaultwarden`, ns `postgresql`, wave `4`), `app-vaultwarden` (helm, `argocd/apps/vaultwarden`, `secretsPath: argocd/apps/vaultwarden/secrets`, ns `vaultwarden`, `createNamespace: "false"`, wave `10`) |
| TF flag | `vaultwarden_enabled` (default `false`); `examples/complete/main.tf` literal `true` |
| Host | `vaultwarden${local.ts_suffix}` → `DOMAIN=https://vaultwarden${ts_suffix}.${base_domain}` |
| OIDC | client_id `vaultwarden`, group `vaultwarden-users`, callback `${DOMAIN}/identity/connect/oidc-signin` |
| Secrets | `vaultwarden-db` (`DATABASE_URL`, SopsSecret), `postgresql-vaultwarden-role` (SopsSecret, ns postgresql), `vaultwarden-oidc` (TF), `vaultwarden-admin` (owner, optional), `vaultwarden-smtp` (optional), `vaultwarden-backup-s3` (TF, T4) |
| ConfigMaps | `vaultwarden-public` (TF: `DOMAIN`, `SSO_AUTHORITY`, `INGRESS_HOST`), `vaultwarden-smtp` (k3d Mailpit) |

---

## Task 0 — Preflight (no repo changes)

- [ ] **0.1 Owner answers.** Confirm OQ1–OQ6 from the spec are answered in
  chat. Record the answers in the spec (`Status:` line + an "Owner answers"
  table) as the first commit of PR T1. If any is unanswered: ask, and stop
  before the task that depends on it (OQ2/OQ6 block T1; OQ5 blocks T2;
  OQ1/OQ3/OQ4 block T4).
- [ ] **0.2 Lease a sandbox.** Follow the `devpod-lease` skill on the host:
  `status --repo vymarkov/k8s-homelab`, sweep finished leases, show the table,
  `claim <ws> --ticket vymarkov/k8s-homelab#71 --link '<thread link>'`. No
  free workspace → ask the owner. Record each PR with `$lease pr <ws> <url>`.
- [ ] **0.3 Locate the k3d sandbox** per `testing-app-changes` step 2:
  running `homelab-sandbox` cluster, its **state checkout** (highest
  `terraform.tfstate` serial), `ENV` from the Homepage Ingress host, root
  `targetRevision` (must be `master`; otherwise coordinate).
- [ ] **0.4 Baseline** (testing step 3) into a scratch dir: apps list, Ingress
  hosts.
- [ ] **0.5 CNPG backup health (R3).** Read-only first:

  ```bash
  kubectl -n postgresql get cluster postgresql -o jsonpath='{range .status.conditions[*]}{.type}={.status} {.reason}{"\n"}{end}'
  kubectl -n postgresql get scheduledbackup,backup -o wide
  kubectl -n postgresql get cluster postgresql -o jsonpath='{.status.firstRecoverabilityPoint} {.status.lastSuccessfulBackup}{"\n"}'
  ```

  Pass = `ContinuousArchiving=True` and at least one `Backup` in
  `phase=completed`. If no completed backup exists, trigger one (same shape
  as `examples/disaster-recovery/manifests/backup.yaml`, name
  `vw-preflight-<UTC>`), wait for `completed` (10 min). Still failing → stop,
  report the `Backup` status message, and take the OQ4 path the owner chose.
- [ ] **0.6 Pocket ID test users (OQ6).** Confirm the three accounts exist
  (verified member of `vaultwarden-users` — the group is created in T1;
  unverified user; non-member) and how the agent may log in (Mailpit OTP on
  k3d per `docs/testing/ui-checks.md`). Never create the owner's own account.

## Task 1 — PR T1 `feat(vaultwarden): terraform namespace, ingress, DOMAIN configmap, OIDC client`

Branch `feat/vaultwarden-terraform` from `origin/master`.

**Files**

- [ ] `terraform/variables.tf`: `variable "vaultwarden_enabled"` (bool,
  default `false`, description cites ADR-041).
- [ ] `terraform/vaultwarden.tf` (new; copy `terraform/pocket-id.tf` shape):

  ```hcl
  locals {
    vaultwarden_namespace = "vaultwarden"
    vaultwarden_ts_host   = "vaultwarden${local.ts_suffix}"
    vaultwarden_url       = "https://${local.vaultwarden_ts_host}.${local.base_domain}"
    vaultwarden_service   = "app-vaultwarden"   # verify with helm template in T3
    vaultwarden_port      = 80
  }

  # Always present with Argo so Reloader can list it (spec R2, OQ2).
  resource "kubernetes_namespace_v1" "vaultwarden" {
    count = var.argocd_enabled ? 1 : 0
    metadata { name = local.vaultwarden_namespace }
  }

  resource "kubernetes_config_map_v1" "vaultwarden_public" {
    count = var.argocd_enabled && var.vaultwarden_enabled ? 1 : 0
    metadata {
      name      = "vaultwarden-public"
      namespace = kubernetes_namespace_v1.vaultwarden[0].metadata[0].name
    }
    data = {
      DOMAIN        = local.vaultwarden_url
      SSO_AUTHORITY = local.pocket_id_app_url   # must equal discovery issuer, no trailing path
      INGRESS_HOST  = local.vaultwarden_ts_host
    }
  }

  resource "kubernetes_ingress_v1" "vaultwarden_tailscale" {
    count = var.argocd_enabled && var.vaultwarden_enabled && var.tailscale_operator_enabled ? 1 : 0
    # name "vaultwarden"; annotations = merge(local.tailscale_ingress_annotations,
    #   local.homepage_annotations["vaultwarden"]); tls.hosts = [local.vaultwarden_ts_host];
    # backend local.vaultwarden_service:local.vaultwarden_port; depends_on the ConfigMap
  }
  ```

  Outputs `vaultwarden_namespace` (null when Argo off — Mailpit in T3 uses it)
  and `vaultwarden_url`.
- [ ] `terraform/locals.tf`: `homepage_annotations["vaultwarden"]` — name
  `Vaultwarden`, group `Security`, icon `vaultwarden.png`, description
  `Password manager`, href `https://vaultwarden${local.ts_suffix}.${local.base_domain}`,
  pod-selector `app.kubernetes.io/instance=app-vaultwarden`.
- [ ] `terraform/pocketid-oidc.tf` (copy the `onetimesecret` block):
  `pocketid_group.vaultwarden_users` (`depends_on = [pocketid_group.immich_users]`),
  `pocketid_client.vaultwarden` (`is_public = false`, `pkce_enabled = true`,
  `callback_urls = ["${local.vaultwarden_url}/identity/connect/oidc-signin"]`,
  `allowed_user_groups = [group id]`), `kubernetes_secret_v1.vaultwarden_oidc`
  (`client_id`, `client_secret`) in `kubernetes_namespace_v1.vaultwarden[0]`.
  **Every** count: `var.pocketid_oidc_enabled && var.vaultwarden_enabled`
  (never `pocketid_oidc_enabled` alone, issue #109).
- [ ] `examples/complete/main.tf`: `vaultwarden_enabled = true` (literal) +
  `examples/complete/README.md` "Ready defaults" row. No new example
  variables. `examples/disaster-recovery`: nothing (module default off).
- [ ] `docs/best-practices/terraform-k8s.md`: add `vaultwarden` to the TF-owned namespace exception list (AGENTS.md no longer carries that list).
- [ ] `docs/agents/secret-exceptions.md`: `vaultwarden-oidc` under the existing
  per-cluster OIDC client exception (Coder/OTS pattern).
- [ ] Spec: owner answers table (Task 0.1).

**Static checks**

- [ ] `devbox run -- terraform fmt -check -recursive terraform examples`
- [ ] `devbox run -- bash scripts/check-terraform-module.sh`
- [ ] All `scripts/check-*.sh` / `scripts/test-*.sh` (testing step 1 loop).

**Live proof (k3d, after OQ6 approval of the new host)**

- [ ] State checkout on the branch per testing step 2 rules (Terraform change:
  ask the owner if the state checkout has other work). Override file for
  `argocd_code_revision` = branch.
- [ ] `terraform plan` → expect only **adds**: namespace, ConfigMap, Ingress,
  group, client, Secret (+ root revision change). Any replace/destroy → stop.
- [ ] Apply; then verify: `kubectl get ns vaultwarden`; ConfigMap `DOMAIN`
  equals `https://vaultwarden-<env>.<tailnet>.ts.net`; `SSO_AUTHORITY` equals
  the Pocket ID discovery `issuer` (curl `.well-known/openid-configuration`
  from inside the cluster, compare byte-for-byte); Ingress has a TLS host and
  the `ts-*` proxy is Ready (backend 503 is expected until T3); Pocket ID API
  lists client `vaultwarden` with the callback and group; Secret
  `vaultwarden-oidc` has keys `client_id`, `client_secret` (print key names
  and lengths only). Hosts list = baseline + one new host.
- [ ] Evidence comment, mark ready, `$lease pr`. **Wait for the owner to
  merge.** After merge: sandbox back to `master` (testing step 8).

## Task 2 — PR T2 `feat(vaultwarden): CNPG role, database and SopsSecrets`

Branch `feat/vaultwarden-database` from updated `origin/master`.

- [ ] `argocd/vaultwarden/postgresql-database.yaml`: copy
  `argocd/pocket-id/postgresql-database.yaml` → `name: vaultwarden`,
  `owner: vaultwarden`.
- [ ] `argocd/vaultwarden/sopssecret-postgresql-vaultwarden-role.yaml.example`:
  copy the Pocket ID role template; `password "vaultwarden"`.
- [ ] `argocd/apps/vaultwarden/secrets/sopssecret-vaultwarden-db.yaml.example`:
  Secret `vaultwarden-db` in ns `vaultwarden`, key `DATABASE_URL` =
  `getenv "VAULTWARDEN_DATABASE_URI" (print "postgresql://vaultwarden:" $pw "@postgresql-rw.postgresql.svc.cluster.local:5432/vaultwarden")`
  (same id `password "vaultwarden"` so role and URI share one password).
- [ ] `devbox run -- just secrets-init` → exactly two new `*.enc.yaml`
  (it skips existing files). Do not print them decrypted.
- [ ] `argocd/platform/cnpg-cluster/values.yaml` `cluster.roles`: entry
  `vaultwarden` (login, inherit, `connectionLimit: -1`,
  `passwordSecret.name: postgresql-vaultwarden-role`); update the comment
  listing Database CR locations.
- [ ] `argocd/config/features.yaml`: row `app-vaultwarden-database`
  (`enabled: "true"` per OQ5, `autoSync: "true"`, directory
  `argocd/vaultwarden`, ns `postgresql`, wave `"4"`), with a comment citing
  ADR-041 and spec R7. `argocd/config/disaster-recovery-test.yaml`:
  `app-vaultwarden-database` `enabled: "false"`.
- [ ] `scripts/test-secrets-init.sh`: template count 14 → 16 (every
  occurrence). `scripts/secrets-init.sh` header: `VAULTWARDEN_DATABASE_URI`.
  `docs/sops-age-secrets.md`: both Secrets in the contract table.
- [ ] `scripts/check-features-overlays.sh`: if it fails for the new base row,
  extend the matching allowlist + `select(.name != …)` filter.

**Live proof**

- [ ] Argo-only change: plan = exactly `1 to change` (root). Apply.
- [ ] `app-vaultwarden-database` Synced/Healthy on the branch SHA;
  `Database/vaultwarden` `status.applied=true`; Cluster
  `status.managedRolesStatus` lists `vaultwarden` as reconciled; SopsSecret →
  Secret `postgresql-vaultwarden-role` exists in `postgresql`.
- [ ] Login test without printing the password: a throwaway pod
  (`postgres:16.4`, env from `postgresql-vaultwarden-role`) runs
  `psql -h postgresql-rw.postgresql.svc -U vaultwarden -d vaultwarden -c 'select current_user'`.
  Delete the pod.
- [ ] `platform-cnpg-cluster-helm` still Synced/Healthy; other roles intact.
- [ ] Evidence, ready, wait for owner merge, sandbox back to `master`.

## Task 3 — PR T3 `feat(vaultwarden): app-template values, k3d overlay and Reloader`

Branch `feat/vaultwarden-app`. Needs T1 + T2 merged (ADR: overlay never
before the namespace exists).

- [ ] `argocd/apps/vaultwarden/values.yaml` per the spec "Workload contract".
  Sketch:

  ```yaml
  # Vaultwarden (ADR-041). DOMAIN / SSO_AUTHORITY / Ingress are Terraform
  # (terraform/vaultwarden.tf). Chart ingress stays off.
  defaultPodOptions:
    automountServiceAccountToken: false
    enableServiceLinks: false
  controllers:
    main:
      strategy: Recreate
      replicas: 1
      annotations:
        secret.reloader.stakater.com/reload: "vaultwarden-db,vaultwarden-oidc,vaultwarden-admin,vaultwarden-smtp"
        configmap.reloader.stakater.com/reload: "vaultwarden-public,vaultwarden-smtp"
      containers:
        main:
          image:
            repository: ghcr.io/dani-garcia/vaultwarden
            tag: "1.37.5-alpine@sha256:bbe684a02d6b0db54256ff88eac9754f4519284a7b26314afc241fd7d0918191"
          env:
            DOMAIN: { valueFrom: { configMapKeyRef: { name: vaultwarden-public, key: DOMAIN } } }
            SSO_AUTHORITY: { valueFrom: { configMapKeyRef: { name: vaultwarden-public, key: SSO_AUTHORITY } } }
            DATABASE_URL: { valueFrom: { secretKeyRef: { name: vaultwarden-db, key: DATABASE_URL } } }
            SSO_CLIENT_ID: { valueFrom: { secretKeyRef: { name: vaultwarden-oidc, key: client_id } } }
            SSO_CLIENT_SECRET: { valueFrom: { secretKeyRef: { name: vaultwarden-oidc, key: client_secret } } }
            ADMIN_TOKEN: { valueFrom: { secretKeyRef: { name: vaultwarden-admin, key: ADMIN_TOKEN, optional: true } } }
            SSO_ENABLED: "true"
            SSO_ONLY: "true"
            SSO_SIGNUPS_ALLOWED: "true"
            SSO_SCOPES: "openid profile email offline_access"
            SSO_PKCE: "true"
            SSO_ALLOW_UNKNOWN_EMAIL_VERIFICATION: "false"
            SIGNUPS_ALLOWED: "false"
            IP_HEADER: X-Forwarded-For
            ROCKET_PORT: "80"
            DATA_FOLDER: /data
          envFrom:
            - configMapRef: { name: vaultwarden-smtp, optional: true }
            - secretRef: { name: vaultwarden-smtp, optional: true }
          probes: # liveness / readiness / startup: httpGet /alive :80 (custom: true)
          resources:
            requests: { cpu: 50m, memory: 128Mi }
            limits: { cpu: "1", memory: 512Mi }
  service:
    main:
      controller: main
      ports:
        http: { port: 80 }
  persistence:
    data:
      type: persistentVolumeClaim
      accessMode: ReadWriteOnce
      size: 2Gi
      storageClass: local-path
      annotations:
        argocd.argoproj.io/sync-options: Delete=false,Prune=false
      globalMounts:
        - path: /data
  ```

  Check against the chart schema (`helm template` + kubeconform) — the probe
  and persistence keys must match app-template 4.6.2. Confirm the rendered
  Service name equals `local.vaultwarden_service` from T1; if not, fix T1's
  local in this PR.
- [ ] `argocd/config/features.yaml`: row `app-vaultwarden` (`enabled: "false"`
  base, `autoSync: "true"`, helm app-template 4.6.2, `valuesPath`,
  `valueFile: values.yaml`, `secretsPath`, ns `vaultwarden`,
  `createNamespace: "false"`, wave `"10"`; no `homepage:` block — the tile is
  on the TF Ingress). `features.k3d.yaml`: `app-vaultwarden` `enabled: "true"`.
  `disaster-recovery-test.yaml`: `app-vaultwarden` `enabled: "false"`.
  `features.prod.yaml`: untouched.
- [ ] `scripts/check-features-overlays.sh`: k3d allowlist + filter for
  `app-vaultwarden` (prod lists unchanged, `check-verdaccio.sh` prod count
  unchanged).
- [ ] Reloader (spec R2): `argocd/platform/reloader/values.yaml` namespaces
  `+ "vaultwarden"`; `scripts/check-reloader-namespaces.sh`: add
  `[vaultwarden]="terraform/vaultwarden.tf:vaultwarden"` to the `tf` map and
  `vaultwarden` to the `coder | pocket-id` case; update its header comment.
  Update the namespace list in `ADR-015` and in the
  `changing-app-secrets` skill text.
- [ ] `examples/complete/mailpit.tf`: ConfigMap `vaultwarden-smtp` in
  `module.k8s.vaultwarden_namespace` (`SMTP_HOST`, `SMTP_PORT`,
  `SMTP_SECURITY=off`, `SMTP_FROM`) gated like `pocket_id_smtp`; extend
  `mailpit_allow_smtp` NetworkPolicy to also allow from ns `vaultwarden`.
- [ ] Docs: `docs/oidc-pocket-id.md` (Vaultwarden client/group, verified
  email requirement), `docs/testing/ui-checks.md` (Vaultwarden SSO login
  check), `TODO.md` (link this plan; keep the item open until prod).

**Static checks**

- [ ] `helm lint` / `helm template app-template 4.6.2 -f argocd/apps/vaultwarden/values.yaml`
  → kubeconform `-kubernetes-version 1.32.5 -strict -summary`; grep the
  render for `IP_HEADER`, `SSO_ONLY`, `SSO_SIGNUPS_ALLOWED`, limits, Reloader
  annotations on the Deployment metadata, no Ingress.
- [ ] Reloader annotation set == every Secret/ConfigMap the render reads
  (`changing-app-secrets` enumerate recipe).
- [ ] Every `scripts/check-*.sh` / `test-*.sh`; kustomize builds.

**Live proof (ADR test plan rows 1–4)**

- [ ] Plan: `1 to change` root (+ Mailpit ConfigMap/NP adds). Apply.
- [ ] `app-vaultwarden` Synced/Healthy on the branch SHA; `rollout status`;
  log shows `Version 1.37.5`, `Rocket has launched`; no config error exit.
- [ ] `GET https://<DOMAIN>/alive` through the Tailscale Ingress → 200.
- [ ] `platform-reloader` Synced/Healthy with `vaultwarden` listed.
- [ ] SSO (Mailpit OTP for Pocket ID login): unverified user → rejected with
  the email-verification message; verified member → vault created
  (`users` count +1, master password set in the client); non-member →
  refused by Pocket ID; login page shows no password login.
- [ ] Two tailnet devices → two distinct `100.x` client IPs in logs.
- [ ] `/notifications/hub` websocket → `101 Switching Protocols` (browser
  devtools or `websocat`/`curl --http1.1 -H 'Upgrade: websocket'`).
- [ ] `/admin` disabled while `vaultwarden-admin` is absent.
- [ ] Reloader: touch `vaultwarden-public` (TF re-apply no-op is fine; or
  annotate a test key on k3d only and revert) → pod rolls,
  `last-reloaded-from` set.
- [ ] Hosts list unchanged since T1; app list diff shows only Vaultwarden rows.
- [ ] Evidence, ready, wait for owner merge, sandbox back to `master`.

## Task 4 — PR T4 `feat(vaultwarden): data backup, restore runbook and tested restore`

Branch `feat/vaultwarden-backup-restore`. Shape depends on OQ1/OQ3/OQ4; this
is the recommended path (CronJob + S3 tarball, CNPG barman PITR).

**Backup of `/data`**

- [ ] `examples/complete/variables.tf` default `object_storage_buckets`
  `+ "vaultwarden-backup"` (a default change, not a new variable); check
  `terraform/object-storage.tf` creates it on Garage.
- [ ] `terraform/vaultwarden.tf`: `kubernetes_secret_v1.vaultwarden_backup_s3`
  (`AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY`, `AWS_ENDPOINT_URL`,
  `AWS_DEFAULT_REGION`, `BUCKET`) gated on `vaultwarden_enabled` and object
  storage being on — copy the Verdaccio S3 Secret logic.
  `docs/agents/secret-exceptions.md`: new row (OQ3).
- [ ] `terraform/network-policies.tf`: allow TCP 3900 into ns `garage` from
  ns `vaultwarden` (gated `network_policies_enabled && vaultwarden_enabled`).
- [ ] `argocd/apps/vaultwarden/values.yaml`: `controllers.backup`
  (`type: cronjob`, schedule `30 3 * * *` — after CNPG's 03:00 base backup,
  `concurrencyPolicy: Forbid`, image = the `amazon/aws-cli` pin from
  `docs/runbooks/verdaccio-restore-job.yaml`), pod affinity to
  `app.kubernetes.io/controller=main` of this instance (RWO), `data` PVC
  mounted **read-only** via `advancedMounts`, `envFrom` Secret
  `vaultwarden-backup-s3`. Script: `tar -C /data --exclude=icon_cache
  --exclude=tmp -czf - . | tee >(sha256sum) | aws s3 cp - s3://$BUCKET/data/<UTC>.tar.gz`
  (write the `.sha256` sibling; use `bash`, the image has it), keep the last
  14 (delete older). No Reloader annotation on the CronJob: each run reads
  the Secret fresh.

**Runbook and restore manifests**

- [ ] `docs/runbooks/vaultwarden.md`: enable/disable, backup layout, restore
  procedure (spec "Backup and restore design" steps, exact commands),
  rollback, offline-pack checklist (names only, no values), and the drill
  record table.
- [ ] `docs/runbooks/vaultwarden-restore-db-cluster.yaml`: side Cluster
  `vw-restore` in ns `vaultwarden-restore`, `bootstrap.recovery` from the
  `postgresql` object store with `recoveryTarget.targetTime` placeholder, no
  `backup` section, credentials from a copy of `postgresql-s3-backup`
  (runbook shows the `kubectl get secret … | kubectl apply -n vaultwarden-restore`
  copy without printing it).
- [ ] `docs/runbooks/vaultwarden-restore-db-job.yaml`: `pg_dump -Fc` from
  `vw-restore-rw` → `pg_restore --clean --if-exists --no-owner --role=vaultwarden`
  into `postgresql-rw/vaultwarden` (credentials by `secretKeyRef`).
- [ ] `docs/runbooks/vaultwarden-restore-data-job.yaml`: download one archive
  (`PICK` env), verify sha256, wipe `/data` (keep the mount), untar,
  `chown` to the image's uid/gid.

**Restore drill (the gate; spec acceptance criteria)** — on the k3d sandbox

- [ ] Seed via SSO as the verified test member: login item, item with
  attachment, file Send. Record counts + file sha256s (no secret values).
- [ ] Trigger CNPG `Backup` (wait `completed`) and
  `kubectl -n vaultwarden create job --from=cronjob/<backup> vw-drill-<UTC>`
  (wait complete). Note both timestamps. Create the "after backup" item.
- [ ] Damage: disable auto-sync on `app-vaultwarden` (Argo UI/CLI, k3d only),
  scale to 0, drop + recreate DB `vaultwarden` owned by `vaultwarden`, wipe
  PVC contents with a one-off pod.
- [ ] Restore per runbook (side cluster PITR → dump/restore → data job).
  Delete ns `vaultwarden-restore`. Scale to 1; re-enable auto-sync (Argo
  returns to Synced with no diff).
- [ ] Pass checks: counts and hashes equal; "after backup" item absent;
  `rsa_key.pem` hash unchanged and an already-open browser session keeps
  working; attachment downloads; Send opens; fresh SSO login works.
- [ ] Record the drill in the runbook table and in the PR evidence.

**Close the ADR loop (same PR)**

- [ ] ADR-041: Status → `Accepted (implemented on k3d, 2026-12-xx; prod off)`;
  add Verification rows for T1–T4 checks that were `NOT RUN` before (rows 9,
  10, 11, 13, 17, 18, 19); refresh F3 with the live CNPG backup state; note
  R1–R7 deviations with a link to the spec.
- [ ] `TODO.md`: Vaultwarden on k3d done; prod enablement remains (owner).
- [ ] Evidence, ready, wait for owner merge, sandbox back to `master`,
  `devpod-lease` release (only when every PR is merged or closed).

## Owner-only steps (not for the agent)

1. Answer OQ1–OQ6; approve the new Tailscale host.
2. Mark Vaultwarden users email-verified in Pocket ID and add them to
   `vaultwarden-users` (prod: keep the group small, review it — ADR failure
   mode 4).
3. If `/admin` is wanted: `vaultwarden hash` offline, then
   `read -rs` + `sops set` into `argocd/apps/vaultwarden/secrets/sopssecret-vaultwarden-admin.enc.yaml`
   (template committed by T3 as `*.yaml.example`; plaintext only in the pack).
4. Build the age-encrypted USB recovery pack (D12/Q10).
5. Prod: SopsSecret `vaultwarden-smtp` (relay credentials), prod CNPG backups
   + a prod restore check, then `features.prod.yaml` + prod allowlists +
   `check-verdaccio.sh` count, and `vaultwarden_enabled = true` in
   homelab-infra. Separate PRs, after this plan.

## Rollback (per ADR-041)

- Workload: `features.k3d.yaml` `app-vaultwarden` → `"false"` (PVC kept by
  `Delete=false,Prune=false`).
- Terraform: `vaultwarden_enabled = false` removes Ingress, ConfigMap, OIDC
  client/group/Secret, backup Secret; the namespace stays (R2).
- Database: `Database` `ensure: absent` is a separate explicit owner step.
  Never `helm uninstall` an Argo release; never delete CNPG CRDs.
