# ADR-044: Deploy Uptime Kuma via Argo CD for availability monitoring

- Status: Proposed
- Date: 2026-12-07
- Deciders: owner
- Related:
  - [issue #105](https://github.com/vymarkov/k8s-homelab/issues/105)
  - [ADR-002](ADR-002-argocd-gitops-minimal-terraform.md), [ADR-003](ADR-003-two-command-platform-bootstrap.md)
    (day-2 apps are Argo CD rows, Terraform only for per-cluster pieces)
  - [ADR-005](ADR-005-sops-in-cluster.md) (day-2 secrets via SopsSecret; TF-seeded exceptions)
  - [ADR-006](ADR-006-pocket-id-oidc-deploy-order.md), [ADR-012](ADR-012-argocd-pocket-id-oidc.md)
    (Pocket ID OIDC; evaluated and deferred here, see Decision 6)
  - [ADR-013](ADR-013-homepage-dashboard.md) (Homepage; the `uptimekuma` widget)
  - [ADR-015](ADR-015-stakater-reloader.md) (Reloader annotations on the workload)
  - [ADR-019](ADR-019-shared-platform-namespaces.md) (`platform-apps`)
  - [ADR-025](ADR-025-in-cluster-s3.md) (Garage: k3d backup bucket)
  - [ADR-026](ADR-026-verdaccio-npm-registry.md) (`features.yaml` + profile overlay; TF-seeded S3 Secret precedent)
  - [ADR-035](ADR-035-argo-cluster-parameters.md), [ADR-040](ADR-040-consumer-overlay-values.md)
    (cluster parameters, consumer overlays: host names and private monitor targets)
  - [ADR-036](ADR-036-cloudflare-operator-atuin-public.md) (public exposure path, if a status page ever goes public)
  - [ADR-041](ADR-041-bitwarden-vaultwarden.md) (Vaultwarden: app-template + PVC + backup CronJob precedent)
  - [ADR-043](ADR-043-forgejo-deploy.md) (Forgejo: R2 vs Garage backup target question)
- Numbering: highest number on `master` or in an open PR is ADR-043 (ADR-042 in
  PR #139, ADR-043 on `master`); this is **ADR-044**
  (`.agents/skills/writing-an-adr`).

Refs #105

## Context

Issue #105 asks for uptime / availability monitoring of homelab services: an
Uptime Kuma deployment via Argo CD, monitors for cluster apps, TrueNAS and
external endpoints, a notification channel, persistence and backup, access
over Tailscale, a Homepage widget backed by an Uptime Kuma status page, and a
clear line against a future kube-prometheus-stack.

Nothing in the repo monitors availability today. Homepage (ADR-013) shows
pod status of discovered Ingresses, but it does not alert and does not see
anything outside the cluster (TrueNAS, the Proxmox host, public endpoints).

### Findings (checked 2026-12-07)

**Uptime Kuma releases** (`gh release list -R louislam/uptime-kuma`):

- Latest stable is **2.5.13** (2026-12-01). Docker Hub tag `louislam/uptime-kuma:2.5.13`,
  digest `sha256:d4cc60d8f4f2b103425ae4206ddbb2f2cc8f01b3280c7b9f9b4f1a5dc9eb279e`
  (`hub.docker.com/v2/repositories/louislam/uptime-kuma/tags/2.5.13`). Variants
  `2.5.13-slim`, `2.5.13-rootless`, `2.5.13-slim-rootless` exist; the wiki
  warns that rootless images may not run every feature
  ([Docker Tags](https://github.com/louislam/uptime-kuma/wiki/Docker-Tags)).
- **3.0.0 is in beta** (`3.0.0-beta.4`, 2026-12-01). v3 migrates the database
  in place with **no downgrade path**, disables `/metrics` by default, moves
  auth to Better Auth (third-party API clients "will probably be broken"), and
  adds `UK_INITIAL_ADMIN_USERNAME` / `UK_INITIAL_ADMIN_PASSWORD`
  ([Migration v2 → v3](https://github.com/louislam/uptime-kuma/wiki/Migration-From-v2-To-v3),
  [Environment Variables](https://github.com/louislam/uptime-kuma/wiki/Environment-Variables)).
- Edition gate: Uptime Kuma is MIT-licensed with one edition; no feature below
  is behind a paid tier.

**Storage** ([Environment Variables](https://github.com/louislam/uptime-kuma/wiki/Environment-Variables),
[Migration v1 → v2](https://github.com/louislam/uptime-kuma/wiki/Migration-From-v1-To-v2)):

- `UPTIME_KUMA_DB_TYPE` is `sqlite` or `mariadb` (embedded or external).
  **PostgreSQL is not supported** (upstream issue
  [#959](https://github.com/louislam/uptime-kuma/issues/959) still open), so
  shared CNPG cannot be used. External MariaDB takes split
  `UPTIME_KUMA_DB_HOSTNAME` / `_PORT` / `_NAME` / `_USERNAME` / `_PASSWORD`
  (plus `_FILE` variants); there is no URI key.
- SQLite → MariaDB migration is "not supported by official", so the first
  choice sticks.
- JSON backup/restore was removed in v2; **"backing up the `data` directory
  is currently the only supported backup method."** The data directory is
  `/app/data` (`kuma.db`, `db-config.json`, uploads).

**Auth / SSO:**

- **No OIDC, SAML or multi-user** in 2.5.13 or 3.0 beta. Upstream requests:
  [#553](https://github.com/louislam/uptime-kuma/issues/553) (OpenID, open),
  [#6200](https://github.com/louislam/uptime-kuma/issues/6200) (Better Auth
  external providers, open). One local admin, optional TOTP 2FA.
- Settings → Security has **"Disable Auth"**, meant for "third-party auth in
  front of Uptime Kuma such as Cloudflare Access, Authelia"
  (`src/lang/en.json` at tag 2.5.13). "Trust Proxy" trusts `X-Forwarded-*`.
- v2 has no env var for the first admin: the setup wizard runs on first open.

**Status pages, metrics, notifications:**

- Status pages are public by design (served at `/status/<slug>` without
  login), and can be bound to their own domain
  ([Status Page](https://github.com/louislam/uptime-kuma/wiki/Status-Page)).
- `/metrics` (Prometheus format: `monitor_status`, `monitor_response_time`)
  is protected by basic auth or an API key
  ([Prometheus Integration](https://github.com/louislam/uptime-kuma/wiki/Prometheus-Integration)).
- Notifications (ntfy, Telegram, SMTP, Discord, Apprise, 90+ others) and
  monitors are configured in the UI and stored **in the database**; there is
  no config file. Declarative config exists only through third parties:
  AutoKuma (Kubernetes CRDs marked partial ⚠️ in its README; latest releases
  are `v2.1.0-rc.*`) and the Socket.IO-based client libraries, which v3's auth
  change may break.

**Homepage widget** ([gethomepage docs](https://github.com/gethomepage/homepage/blob/main/docs/widgets/services/uptime-kuma.md)):
`widget.type: uptimekuma`, `url`, `slug`; it reads a single status page
(fields `up`, `down`, `uptime`, `incident`). Homepage reaches it over the
in-cluster Service, so the status page needs no exposure for the widget.

**Helm charts:**

- Community chart `dirsigler/uptime-kuma-helm` **4.2.0** (2026-08-13),
  appVersion **2.5.0** (behind 2.5.13). Values: `volume` (RWO PVC, 4Gi),
  `externalDatabase` (MariaDB, `existingSecret`), `serviceMonitor`,
  `networkPolicy`, `podEnv`; `strategy.type` defaults to `RollingUpdate`,
  which deadlocks on an RWO volume and must be changed to `Recreate`. No
  backup job, no workload-level annotations other than `podAnnotations`.
- bjw-s `app-template` **4.6.2** is the chart this repo already uses for
  Pocket ID, Atuin and Vaultwarden, including Vaultwarden's backup CronJob as
  a second controller in the same release.

**Alternative product:** Gatus **v5.38.0** (2026-10-28) is config-as-code
(YAML), has built-in **OIDC**, and stores history in `sqlite` or `postgres`
with `storage.path` as one connection string; Homepage has a `gatus` widget
(TwiN/gatus README). It has no UI editor and simpler status pages.

**Repo facts:**

- Reloader already watches `platform-apps`
  (`argocd/platform/reloader/values.yaml`).
- Garage buckets are declared through `object_storage_buckets`
  (`terraform/object-storage.tf`), as Vaultwarden's backup bucket.
- Prod backup target is not settled repo-wide: ADR-043 proposes Cloudflare R2
  for Forgejo and leaves R2 proof open.
- The prod StorageClass was not checked (no prod context in this phase, and
  this phase does not touch any cluster).

## Options

1. **Which tool.**
   - **A: Uptime Kuma 2.5.x** (issue #105). UI-driven monitors, rich status
     pages, 90+ notification providers, Homepage widget. Cost: no SSO, no
     PostgreSQL, monitor and notification config lives in the database, not
     Git; backup is a copy of the data directory.
   - B: Gatus. Config in Git (fits ADR-033), OIDC to Pocket ID, PostgreSQL on
     CNPG with one URI. Cost: no UI editor, plainer status pages, not what
     the issue asked for.
   - C: wait for kube-prometheus-stack + blackbox-exporter. Cost: much
     heavier, no status page, and nothing until that stack lands.
2. **Chart.**
   - **A: bjw-s `app-template` 4.6.2** (repo default). One release holds the
     Deployment, PVC and backup CronJob; workload annotations for Reloader;
     image pinned by us to 2.5.13. Cost: we write the probes and env ourselves.
   - B: `dirsigler/uptime-kuma-helm` 4.2.0. Uptime-Kuma-aware defaults and
     `serviceMonitor`. Cost: appVersion lags (2.5.0), `RollingUpdate` default
     must be overridden, backup needs a second Application or raw manifests.
3. **Database.**
   - **A: SQLite on an RWO PVC.** Upstream default, nothing else to run.
     Cost: one replica, `Recreate`; heavy heartbeat history grows `kuma.db`.
   - B: embedded MariaDB (same container, same PVC). Cost: a database server
     inside the pod for no gain at homelab scale.
   - C: external MariaDB. Cost: a new database engine (operator or chart) in
     the platform only for this app; split credentials break the one-URI rule.
   - D: PostgreSQL / CNPG: **not available** (upstream #959).
4. **Backup.**
   - **A: CronJob in the same release** that takes a consistent SQLite copy
     (`sqlite3 kuma.db ".backup …"`, works on a live WAL database), tars it
     with the rest of `/app/data`, uploads to an S3 bucket. Cost: the CronJob
     mounts the RWO PVC, so it must land on the same node (pod affinity).
   - B: copy the files without the SQLite backup API. Cost: a torn copy if a
     heartbeat write lands mid-copy.
   - C: no backup ("monitors are cheap to recreate"). Cost: monitors,
     notifications, status pages and history are hand work to rebuild.
5. **Access / SSO.**
   - **A: Tailscale HTTPS only, local admin + TOTP 2FA**, Pocket ID deferred
     until upstream ships OIDC. Cost: one more local credential.
   - B: "Disable Auth" behind oauth2-proxy with a Pocket ID client. Cost: a
     new proxy component; status pages, `/metrics` and push-monitor URLs then
     also need bypass rules; the Tailscale Ingress has no forward-auth, so the
     proxy sits in the request path as its own Service.
6. **Where it runs.**
   - **A: in the prod cluster.** Close to what it watches, GitOps-managed.
     Cost: a full cluster outage silences it too — needs a dead-man's switch
     outside the cluster (Open question 3).
   - B: outside the cluster (TrueNAS app, Proxmox LXC). Cost: outside GitOps,
     a second management path.

## Decision

1. **Uptime Kuma 2.5.13** (`louislam/uptime-kuma:2.5.13`, digest pinned in
   values), non-rootless, non-slim image. **v3 is out of scope** until it is
   GA; that upgrade is a separate PR with a tested backup first (no downgrade).
2. **Day-2 via Argo CD**, bjw-s `app-template` **4.6.2**: row `app-uptime-kuma`
   in `argocd/config/features.yaml` (`enabled: "false"`), on in
   `features.k3d.yaml`, prod off until the owner flips `features.prod.yaml`.
   Namespace **`platform-apps`** (ADR-019; app people open), row
   `createNamespace: "false"`, wave **10** (no hard dependency, kept with the
   other user apps). The shared-namespace checklist
   ([docs/agents/shared-namespaces.md](../agents/shared-namespaces.md)) runs
   in the implement PR.
3. **Storage.** SQLite (`UPTIME_KUMA_DB_TYPE=sqlite`) on an RWO PVC
   `uptime-kuma-data` mounted at `/app/data`, 2Gi on k3d; one replica,
   strategy `Recreate`. No CNPG database (PostgreSQL unsupported), so the
   one-URI rule does not apply; no MariaDB.
4. **Backup.** A `backup` controller (CronJob) in the same release, behind
   its own Terraform flag `uptime_kuma_backup_enabled` (default `false`):
   `sqlite3 .backup` of `kuma.db` plus the rest of `/app/data`, archived and
   uploaded to `uptime-kuma-<env>-backup`; pod affinity to the main pod
   (RWO). k3d target: Garage bucket via `object_storage_buckets`. Prod target:
   Open question 4. Restore runbook `docs/runbooks/uptime-kuma.md` in the
   implement PR, proven on k3d (Test plan).
5. **Exposure.** Terraform-owned Tailscale Ingress (host
   `uptime-kuma${ts_suffix}.<base domain>`, ADR-035), chart ingress off,
   ingress NetworkPolicy from `tailscale-system`
   (`terraform/network-policies.tf`). "Trust Proxy" on. No public exposure;
   making a status page public later goes through ADR-036 (Cloudflare
   operator) with its own decision.
6. **Auth / SSO (Pocket ID evaluated, deferred).** Uptime Kuma has no OIDC
   (upstream #553, #6200), so **no Pocket ID group or client** is created and
   nothing is gated on `pocketid_oidc_enabled`. Login is the single local
   admin with TOTP 2FA, reachable only over the tailnet. Revisit when upstream
   ships OIDC: then a group `uptime-kuma-users`, confidential client
   `uptime-kuma`, gated on `var.pocketid_oidc_enabled && var.uptime_kuma_enabled`
   (issue #109), group `depends_on` the seed group (ADR-006), wave ≥ 10.
   oauth2-proxy + "Disable Auth" is rejected for v1 (Options 5B).
7. **Monitors and notifications live in the database**, created in the UI (or
   later by a declarative tool, Open question 6). The implement PR documents
   the baseline monitor set in the runbook: every Tailscale Ingress host of
   enabled apps (HTTPS keyword/status checks), Argo CD, Pocket ID, TrueNAS
   web UI and its SMB/NFS ports, the Proxmox host, and the owner's external
   endpoints. Private hostnames/IPs stay out of the public repo; the list
   lives in the runbook as categories, the values in the owner's instance.
   Notification channel: Open question 2.
8. **Secrets.**
   - Main workload: **reads no Secret** in v1 (SQLite, no SMTP env, admin via
     wizard). Notification credentials are entered in the UI and stored in
     `kuma.db` (therefore also in the backup archive — encrypt it, Open
     question 4).
   - `Secret/uptime-kuma-backup-s3` (bucket keys): **Terraform-seeded**, same
     reason and shape as `vaultwarden-backup-s3`/`verdaccio-s3` (values per
     cluster); added to [docs/agents/secret-exceptions.md](../agents/secret-exceptions.md)
     in the implement PR. Namespace referenced as
     `kubernetes_namespace_v1.platform_apps.metadata[0].name`.
9. **Reloader (ADR-015).** `platform-apps` is already watched. The main
   controller reads no Secret or ConfigMap in v1, so it carries no reload
   annotation; any Secret/ConfigMap added later (e.g. `TZ` ConfigMap, v3
   initial-admin SopsSecret) is listed on `controllers.main.annotations` in
   the same PR. The backup CronJob is not a Reloader target (each run reads
   the Secret fresh).
10. **Homepage.** Tile via `gethomepage.dev/*` annotations on the Terraform
    Ingress (as Vaultwarden), plus `gethomepage.dev/widget.type: uptimekuma`,
    `widget.url` = in-cluster Service URL, `widget.slug: homelab`. The
    implement PR adds the assertions to `scripts/check-homepage-tf.sh`. The
    `homelab` status page is created in the UI (runbook step).
11. **Terraform flags** (`terraform/variables.tf`, `bool`, default `false`):
    `uptime_kuma_enabled` (Ingress, NetworkPolicy, Homepage annotations) and
    `uptime_kuma_backup_enabled` (bucket, Secret, CronJob toggle), independent.
    `examples/complete/main.tf` sets both as literals `true` (no new
    examples variable), paired with the k3d overlay.
12. **Relation to kube-prometheus-stack (future).** Uptime Kuma owns
    **black-box, user-facing availability**: "is the URL/port up from inside
    the lab", status page, human notifications, and targets outside the
    cluster. A future kube-prometheus-stack owns **white-box** metrics and
    alerts (node, pod, PVC, CNPG, Argo). No Uptime Kuma monitors for pod or
    node health; no blackbox-exporter probes duplicating Kuma's URL checks
    unless that ADR retires Uptime Kuma. When the stack lands, it may scrape
    Uptime Kuma `/metrics` (API key in a SopsSecret) so alerts route through
    one Alertmanager — that is the stack's ADR, not this one.

## Consequences

- Monitors, notifications and status pages are **not in Git** (ADR-033
  tension). Loss of the PVC without a backup means rebuilding them by hand;
  the backup flag and a tested restore are therefore part of v1.
- One replica on an RWO PVC: brief downtime on every rollout or node drain,
  and the backup CronJob is pinned to the pod's node.
- Notification credentials (bot tokens, SMTP password) live in `kuma.db`, not
  in a SopsSecret; anyone with the backup archive has them.
- **Auth quirks.** No SSO; the one local admin is the only login. Until the
  setup wizard is completed, anyone on the tailnet who opens the URL first
  becomes admin — the implement PR completes the wizard immediately after the
  first sync and records it in the runbook. Status pages and push-monitor
  URLs are reachable without login on the tailnet by design.
- An in-cluster monitor cannot report a full cluster outage; the
  dead-man's-switch answer (Open question 3) decides whether that gap is
  closed.
- Monitoring TrueNAS / Proxmox from pods needs pod egress to the tailnet or
  LAN from the cluster nodes; the implement PR checks that path on k3d and
  records the prod prerequisite ([cluster-prereqs.md](../agents/cluster-prereqs.md)).
- v3 upgrade later: in-place DB migration, no downgrade, `/metrics` off by
  default, third-party API clients may break; its own PR.
- New CI touchpoints in the implement PR: `check-features-overlays.sh`
  allowlists, `check-homepage-tf.sh`, `secret-exceptions.md`, `TODO.md`.

## Open questions for the owner

1. Tool: Uptime Kuma (as the issue asks) or Gatus?
   - A: Uptime Kuma 2.5.13 — UI-driven, best status pages and widget; cost:
     no SSO, config in the DB not Git, SQLite only.
   - B: Gatus — config in Git, Pocket ID OIDC, CNPG PostgreSQL with one URI;
     cost: no UI editor, plainer status pages, rewrites this ADR.
   - Something else: <owner's answer>
   - Recommendation: A, because the issue names it, the Homepage widget and
     UI editing are the point for a homelab, and the gaps (SSO, Git) are
     acceptable behind Tailscale with a tested backup.
2. Notification channel.
   - A: ntfy (self-hosted later, or ntfy.sh topic now) — cost: a public
     ntfy.sh topic name is the only secret; self-hosting is another app.
   - B: Telegram bot — cost: a bot token stored in `kuma.db`; third-party
     service.
   - C: Email through the existing SMTP relay (as Vaultwarden) — cost: slow
     to notice; mail delivery issues hide alerts.
   - Something else: <owner's answer>
   - Recommendation: B (Telegram) for v1 because it needs no new app and
     pushes to the phone; C as a second channel for low-urgency monitors.
3. Who watches the watcher (full cluster outage)?
   - A: an external dead-man's switch: an Uptime Kuma HTTP monitor that pings
     a free healthchecks.io check every minute; healthchecks.io alerts when
     the pings stop — cost: one external account.
   - B: run a second Uptime Kuma outside the cluster (TrueNAS app) watching
     the cluster — cost: outside GitOps, second config to keep in sync.
   - C: accept the gap — cost: a dead cluster is noticed by hand.
   - Something else: <owner's answer>
   - Recommendation: A, because it is cheapest and closes the gap.
4. Prod backup target and encryption.
   - A: Cloudflare R2 bucket `uptime-kuma-prod-backup`, archive encrypted
     with age (recipient = the owner's backup key) before upload — cost: R2
     unproven as in ADR-043 OQ1; age recipient in values.
   - B: Hetzner Object Storage (docs/hetzner-object-storage.md) with the same
     age encryption — cost: another provider's keys in tfvars.
   - C: back up to the TrueNAS share — cost: needs a share reachable from
     prod pods; same site as the cluster.
   - Something else: <owner's answer>
   - Recommendation: A, to share one off-site target with Forgejo, and age
     because the archive holds notification credentials.
5. Status page exposure.
   - A: tailnet only; the Homepage widget reads it in-cluster — cost: family
     or friends outside the tailnet cannot see it.
   - B: a public status page through the Cloudflare operator (ADR-036) on its
     own host — cost: a public surface; needs its own ADR amendment and
     care that private hostnames are not shown.
   - Something else: <owner's answer>
   - Recommendation: A for v1.
6. Monitors as code.
   - A: UI only in v1; the runbook lists the baseline set — cost: drift is
     invisible; rebuild relies on the backup.
   - B: AutoKuma CRDs (monitors as `KumaEntity` objects in Git) — cost:
     third-party, Kubernetes provider marked partial, rc releases, and v3's
     auth change may break it.
   - Something else: <owner's answer>
   - Recommendation: A, revisit after v3 GA.
7. Prod enablement.
   - A: k3d first; prod off until the owner flips `features.prod.yaml` and
     the TF flags after a restore drill (as Vaultwarden) — cost: no prod
     monitoring until then.
   - B: enable on prod in the implement PR — cost: prod change before the
     backup is proven.
   - Something else: <owner's answer>
   - Recommendation: A.

## Test plan

On the reused k3d sandbox (`testing-app-changes` skill), evidence in the
implement PR:

- Argo `app-uptime-kuma` Synced / Healthy; pod Ready; strategy `Recreate`;
  PVC `uptime-kuma-data` Bound.
- UI reachable at the Tailscale HTTPS host; wizard completed; 2FA on.
- Monitors: one in-cluster Ingress host, one Service URL, one TrueNAS-style
  LAN/tailnet target (proves pod egress), one external URL — all Up; a
  stopped test Deployment flips its monitor Down and the notification
  arrives (k3d: Mailpit SMTP or a test channel).
- Status page `homelab` renders; Homepage tile shows the `uptimekuma` widget
  with up/down counts.
- Backup: CronJob triggered once uploads an archive to `uptime-kuma-k3d-backup`
  (Garage); restore into a fresh PVC brings back monitors, notifications and
  the status page.
- Static checks: `check-features-overlays.sh`, `check-homepage-tf.sh`,
  `terraform validate`, secret-exceptions entry present.
- Prod: nothing enabled.
