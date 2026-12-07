# ADR-044: Availability monitoring: Gatus for checks and alerts, Uptime Kuma as the status page

- Status: Proposed — owner answers to Q1–Q8 recorded 2026-12-07 (Q6 revised
  the same day; see
  [Owner decisions](#owner-decisions-q1q8-answered-2026-12-07)); not
  implemented.
- Date: 2026-12-07
- Deciders: owner
- Related:
  - [issue #105](https://github.com/vymarkov/k8s-homelab/issues/105)
  - [ADR-002](ADR-002-argocd-gitops-minimal-terraform.md), [ADR-003](ADR-003-two-command-platform-bootstrap.md)
    (day-2 apps are Argo CD rows, Terraform only for per-cluster pieces)
  - [ADR-005](ADR-005-sops-in-cluster.md) (day-2 secrets via SopsSecret; TF-seeded exceptions)
  - [ADR-006](ADR-006-pocket-id-oidc-deploy-order.md), [ADR-012](ADR-012-argocd-pocket-id-oidc.md)
    (Pocket ID OIDC for Gatus: wave ≥ 10, seed group, HTTPS callbacks)
  - [ADR-013](ADR-013-homepage-dashboard.md) (Homepage; the `uptimekuma` widget)
  - [ADR-015](ADR-015-stakater-reloader.md) (Reloader annotations on the workload)
  - [ADR-019](ADR-019-shared-platform-namespaces.md) (`platform-apps`)
  - [ADR-025](ADR-025-in-cluster-s3.md) (Garage: k3d backup bucket)
  - [ADR-033](ADR-033-prefer-git-over-runtime-scripts.md) (Git over runtime state: why alerting lives in Gatus)
  - [ADR-035](ADR-035-argo-cluster-parameters.md), [ADR-040](ADR-040-consumer-overlay-values.md)
    (cluster parameters, consumer overlays: host names and private check targets)
  - [ADR-036](ADR-036-cloudflare-operator-atuin-public.md) (public path; not used, Q5)
  - [ADR-041](ADR-041-bitwarden-vaultwarden.md) (Vaultwarden: app-template + PVC + backup CronJob precedent)
  - [ADR-043](ADR-043-forgejo-deploy.md) (Forgejo: Cloudflare R2 as the off-site backup target, R2 unproven)
- Numbering: highest number on `master` or in an open PR is ADR-043 (ADR-042 in
  PR #139, ADR-043 on `master`); this is **ADR-044**
  (`.agents/skills/writing-an-adr`). First drafted as Uptime-Kuma-only; the
  owner chose both tools (Q1), so the file is `ADR-044-gatus-uptime-kuma.md`.

Refs #105

## Context

Issue #105 asks for uptime / availability monitoring of homelab services:
monitors for cluster apps, TrueNAS and external endpoints, a notification
channel, persistence and backup, access over Tailscale, a Homepage widget
backed by an Uptime Kuma status page (url + slug), and a clear line against a
future kube-prometheus-stack.

Nothing in the repo monitors availability today. Homepage (ADR-013) shows pod
status of discovered Ingresses, but it does not alert and does not see
anything outside the cluster (TrueNAS, Proxmox, public endpoints).

### What there is to monitor (from the repo, checked 2026-12-07)

From `argocd/config/features*.yaml`, `terraform/*.tf` and
`examples/complete/main.tf` (no cluster was queried):

| Target | How it is reached | Check |
|---|---|---|
| Argo CD, Pocket ID, Homepage, Coder, Backstage | Tailscale HTTPS `<app>${ts_suffix}.<base domain>` (prod and k3d) | HTTP status + body |
| OneTimeSecret, Verdaccio | Tailscale HTTPS, on in `features.prod.yaml` | HTTP |
| Vaultwarden | Tailscale HTTPS, k3d only today | HTTP |
| Atuin | Tailscale and public via Cloudflare (ADR-036) | HTTP + certificate expiry |
| Hermes, T3 relay | off by default | HTTP when enabled |
| CNPG PostgreSQL | Service `:5432` in `postgresql` | TCP (Gatus) |
| Garage S3 | `garage.garage.svc:3900`, k3d only | HTTP/TCP |
| TrueNAS UI, SMB 445, NFS 2049; Immich on TrueNAS; Proxmox `:8006`; Hetzner nodes | outside the cluster, private names | HTTP / TCP; ICMP needs `NET_RAW` |
| Operators, Reloader, ARC runners | no URL | none — white-box, kube-prometheus-stack |

Both tools cover every row (HTTP, TCP, TLS expiry, push); coverage did not
decide the tool, the way of working did.

### Findings (checked 2026-12-07)

**Gatus** ([TwiN/gatus README](https://github.com/TwiN/gatus)):

- Latest **v5.38.0** (2026-10-28), image `twinproduction/gatus:v5.38.0`,
  digest `sha256:085ed63da963728965d00a3c78aa6167e3bf135218485b893201758e079e8415`
  (Docker Hub). Apache-2.0, one edition (edition gate: no paid tier).
- **Config is YAML.** `GATUS_CONFIG_PATH` may point to a directory; all
  `*.yaml` files are deep-merged and `endpoints` lists appended, so a consumer
  overlay can add a file. Environment variables are substituted in the config
  (`${VAR}`; a literal `$` is `$$`). The file is reloaded on change.
- **Storage** `memory` | `sqlite` | `postgres`; for `postgres`,
  `storage.path` **is the connection URL** — the one-URI rule holds.
- **OIDC:** `security.oidc` with `issuer-url`, `redirect-url` (must end with
  `/authorization-code/callback`), `client-id`, `client-secret`,
  `scopes: [openid]`, optional `allowed-subjects`, `session-ttl` (default 8h).
- **Alerting → Telegram:** `alerting.telegram.token`, `alerting.telegram.id`.
- **External endpoints** take pushed results (push monitors).
- `web.port` 8080; `/metrics` off by default (`metrics: true`).
- Official chart `twin/gatus` **1.5.0** has appVersion **v5.34.0** (behind).
- Homepage has a `gatus` widget (fields `up`, `down`, `uptime`); it reads
  `/api/v1/endpoints/statuses`, which is behind `security` (below).
- **Routes that stay open under `security.oidc`** (`api/api.go`, master,
  read 2026-12-07): `/api/v1/endpoints/{key}/health/badge.svg`,
  `…/health/badge.shields` (JSON `{"schemaVersion":1,"label":"gatus","message":"up|down|?","color":…}`),
  `…/uptimes/{duration}`, `…/response-times/{duration}` (+ badges, chart,
  history), `/api/v1/config`, `/health`, `/metrics`; the external-endpoint
  `POST` needs a bearer token. Protected: `/api/v1/endpoints/statuses`,
  `/api/v1/endpoints/{key}/statuses`, suites.
- **Endpoint key** = `sanitize(group) + "_" + sanitize(name)`; `sanitize`
  lower-cases, trims, and turns `/ _ . , space # + &` into `-`
  (`config/key/key.go`).
- No mobile app from upstream; the web UI ships a `manifest.json`
  (`display: standalone`), so it can be added to a phone home screen.

**Uptime Kuma** (`gh release list -R louislam/uptime-kuma`, [wiki](https://github.com/louislam/uptime-kuma/wiki)):

- Latest stable **2.5.13** (2026-12-01), image `louislam/uptime-kuma:2.5.13`,
  digest `sha256:d4cc60d8f4f2b103425ae4206ddbb2f2cc8f01b3280c7b9f9b4f1a5dc9eb279e`.
  MIT, one edition. Rootless variants exist; the wiki warns some features may
  not work there ([Docker Tags](https://github.com/louislam/uptime-kuma/wiki/Docker-Tags)).
- **3.0.0 is beta** (`3.0.0-beta.4`, 2026-12-01): in-place DB migration with
  **no downgrade**, `/metrics` off by default, auth moved to Better Auth
  (third-party API clients "will probably be broken"), adds
  `UK_INITIAL_ADMIN_USERNAME` / `_PASSWORD`
  ([Migration v2 → v3](https://github.com/louislam/uptime-kuma/wiki/Migration-From-v2-To-v3)).
- **Database** `UPTIME_KUMA_DB_TYPE` = `sqlite` | `mariadb`; **no PostgreSQL**
  (upstream [#959](https://github.com/louislam/uptime-kuma/issues/959) open).
  SQLite → MariaDB migration is unsupported upstream.
- JSON backup/restore was removed in v2: backing up the `data` directory
  (`/app/data`) is "the only supported backup method"
  ([Migration v1 → v2](https://github.com/louislam/uptime-kuma/wiki/Migration-From-v1-To-v2)).
- **No OIDC / SAML / multi-user** in 2.5.13 or 3.0 beta
  ([#553](https://github.com/louislam/uptime-kuma/issues/553),
  [#6200](https://github.com/louislam/uptime-kuma/issues/6200) open). One
  local admin with optional TOTP; v2 creates it in a first-open setup wizard.
  "Disable Auth" exists for an auth proxy in front.
- Status pages are public by design at `/status/<slug>`. Monitors and
  notifications are UI-only, stored in the database.
- Homepage `uptimekuma` widget: `url` + `slug` of one status page
  ([docs](https://github.com/gethomepage/homepage/blob/main/docs/widgets/services/uptime-kuma.md));
  it reaches Kuma over the in-cluster Service.
- Community chart `dirsigler/uptime-kuma-helm` **4.2.0**, appVersion 2.5.0,
  `strategy.type: RollingUpdate` default (deadlocks on an RWO volume).

**AutoKuma** ([BigBoot/AutoKuma](https://github.com/BigBoot/AutoKuma)),
evaluated for Q6: stable **v2.0.0** (2025-11-12, Uptime Kuma v2 by default);
`v2.1.0-rc.2` (2026-06-18) has an open bug breaking the Kubernetes source
([#197](https://github.com/BigBoot/AutoKuma/issues/197)); the Kubernetes and
Swarm sources are "as-is" and looking for a maintainer; it logs in with the
Kuma admin password; no stated v3 support. Not adopted (Q6).

**Gatus → Kuma sync (Q6), GitHub search 2026-12-07** (repo names,
descriptions, READMEs, code, topics):

- **No direct Gatus → Kuma sync exists.** The only Gatus/Kuma importer found,
  [Unagikuma](https://github.com/githubflyideas/Unagikuma) (0★), imports both
  into a third tool.
- [breml/terraform-provider-uptimekuma](https://github.com/breml/terraform-provider-uptimekuma)
  ★74, **v0.7.0** (2026-11-30), MPL-2.0, active: resources
  `uptimekuma_monitor_http_json_query` (`json_path`, `json_path_operator`,
  `expected_value`), `uptimekuma_monitor_group`, `uptimekuma_status_page`
  (`public_group_list[].monitor_list`), notifications, maintenance. Provider
  auth: `username`/`password`, `totp_secret`, `session_token` (2.x: a JWT
  that does not expire until a password change; bypasses 2FA), `api_key`
  (3.x only); `auth_scheme = auto` detects 2.x Socket.IO vs 3.x HTTP login.
  Pre-1.0.
- Ingress-driven tools: [home-operations/gatus-sidecar](https://github.com/home-operations/gatus-sidecar)
  ★93, 0.6.2 (host from "first rule with `host`", `url:` override
  annotation) and [Roxxas96/uptime-kuma-operator](https://github.com/Roxxas96/uptime-kuma-operator)
  ★2, v0.5.0 ("one monitor per distinct `spec.rules[].host`"; host override
  is Service-only; finalizer and `uptime-kuma.io/monitor-ids` annotation on
  the source object; checks targets itself). **The Tailscale operator takes
  the host only from `spec.tls.hosts` and ignores/rejects `rules[].host`**
  ([tailscale#9548](https://github.com/tailscale/tailscale/issues/9548),
  [L7 ingress docs](https://tailscale.com/docs/kubernetes-operator/ingress/expose-workload-to-tailnet-l7)),
  so our Ingresses give the Kuma operator no host.
- Others: [kuma-importer](https://github.com/andrewbergman/kuma-importer)
  (★8, interactive CSV CLI),
  [uptime-kuma-gitops](https://github.com/AlessandroZanatta/uptime-kuma-gitops)
  (★1, last push 2025-01, beta-only).

**Repo facts:** Reloader watches `platform-apps`
(`argocd/platform/reloader/values.yaml`); Garage buckets via
`object_storage_buckets` (`terraform/object-storage.tf`); the Pocket ID
client secret is only returned at create time, so OIDC client Secrets are
Terraform-seeded (`coder-oidc`, `vaultwarden-oidc`,
[secret-exceptions.md](../agents/secret-exceptions.md)); bjw-s
`app-template` **4.6.2** is the chart for Pocket ID, Atuin and Vaultwarden.
Prod StorageClass and pod egress to the LAN/tailnet were not checked (no
cluster access in this phase).

## Options

1. **Tool.**
   - A: Uptime Kuma only. UI editing, rich status pages, widget. Cost: no SSO,
     alerting config in the DB not Git, SQLite only.
   - B: Gatus only. Checks and alerts in Git, Pocket ID, PostgreSQL on CNPG.
     Cost: no UI editor, plainer status page; the issue asked for Kuma's widget.
   - **C: both, split by role** (owner, Q1): Gatus = checks and alerts,
     Uptime Kuma = status page and Homepage widget, no notifications. Cost:
     two apps; the showcase must be fed from Gatus (Option 5).
   - D: wait for kube-prometheus-stack + blackbox-exporter. Cost: heavy, no
     status page, nothing until then.
2. **Chart** (both apps).
   - **A: bjw-s `app-template` 4.6.2** (repo default; we pin the images to
     current releases, set `Recreate`, own the backup CronJob and Reloader
     annotations). Cost: probes and env written by us.
   - B: upstream charts (`twin/gatus` 1.5.0, `dirsigler/uptime-kuma` 4.2.0).
     Cost: both lag their app (v5.34.0, 2.5.0); Kuma's `RollingUpdate`
     default must be overridden; two more chart repos.
3. **Gatus storage.**
   - **A: PostgreSQL on shared CNPG**, `storage.path: ${GATUS_DB_URI}` (one
     URI). Cost: a Database CR + role, like every other app.
   - B: SQLite on a PVC. Cost: a PVC and a second backup path.
   - C: memory. Cost: history lost on every restart.
4. **Uptime Kuma storage / backup.** SQLite on an RWO PVC (PostgreSQL
   unsupported, MariaDB not worth a new engine). Backup:
   - **A: CronJob `sqlite3 .backup` + archive of `/app/data`, age-encrypted,
     to S3** (owner, Q4). Cost: the CronJob mounts the RWO PVC (same node).
   - B: no backup, rebuild by hand. Cost: lost history and hand work.
5. **Kuma monitor source.**
   - A: UI by hand (first answer to Q6). Cost: drifts from Gatus.
   - B: UI by hand, each monitor a JSON Query on Gatus's `badge.shields`.
     Cost: the list is still kept by hand.
   - C: AutoKuma Files source. Cost: another component, Kuma admin password
     in a SopsSecret, v3 risk.
   - D: Ingress → gatus-sidecar + Roxxas96 uptime-kuma-operator (owner's
     interim pick). Cost: does not work as-is — Tailscale Ingresses have no
     `rules[].host`; the operator would need Service annotations (finalizer
     and Argo drift on every app Service) or `Monitor` CRs; Kuma checks
     targets itself, so it can disagree with Gatus; operator ★2.
   - **E: Terraform provider `breml/uptimekuma` mirrors the Gatus endpoint
     list** (owner, Q6 revised): one JSON Query monitor per mirrored Gatus
     endpoint against its `badge.shields`, plus the status page. Cost: Kuma
     credentials in `.env` / private tfvars, a second apply after Kuma is up
     (Q8), pre-1.0 provider.

## Decision

### Owner decisions (Q1–Q8, answered 2026-12-07)

| # | Question | Answer |
|---|---|---|
| Q1 | Tool | **Both.** Gatus owns checks and alerts; Uptime Kuma is the status page / Homepage widget with **no notifications**. |
| Q2 | Alert channel | **Telegram** (Gatus `alerting.telegram`). |
| Q3 | Cluster-down alert | **healthchecks.io** dead-man's switch pinged by Gatus. |
| Q4 | Kuma backup | **Cloudflare R2, archive encrypted with age**; Garage on k3d. |
| Q5 | Status page exposure | **Tailscale only.** |
| Q6 | Kuma monitors | **Revised: Terraform mirror of the Gatus endpoints** (provider `breml/uptimekuma`, JSON Query on Gatus `badge.shields`). Earlier answers in the same session: by hand in the UI; then Ingress → gatus-sidecar + kuma-operator, dropped because Tailscale Ingresses carry no `rules[].host`. AutoKuma not adopted. |
| Q7 | Prod | **Both on prod in the implement PR** (after the k3d test in the same PR). |
| Q8 | Mirror flag in `examples/complete` | **Wrapper variable** `uptime_kuma_monitors_enabled = var.uptime_kuma_monitors_enabled`, as `pocketid_oidc_enabled` (owner-approved new `examples/` variable). |

### Gatus (checks and alerts)

1. **Gatus v5.38.0** (`twinproduction/gatus:v5.38.0`, digest pinned) via
   bjw-s `app-template` 4.6.2. Argo rows `app-gatus-database` (directory,
   `argocd/gatus/`, namespace `postgresql`, wave 4) and `app-gatus` (helm,
   namespace **`platform-apps`**, `createNamespace: "false"`, wave **10**
   — after CNPG and Pocket ID, ADR-006). One replica (alert state is
   per-process).
2. **Config in Git.** `GATUS_CONFIG_PATH=/config` (a directory):
   - `gatus-config` ConfigMap from `argocd/apps/gatus/` with `alerting`,
     `security`, `storage` and the **public-safe endpoints**: every Tailscale
     Ingress host of enabled apps (`https://<app>${TS_SUFFIX}.${BASE_DOMAIN}`),
     CNPG TCP, Garage (k3d), Atuin public host + certificate expiry.
     Groups: `apps` (user-facing apps; mirrored to Kuma, Decision 18),
     `infra` (CNPG, Garage, overlay targets), `meta` (heartbeat).
   - **Private targets** (TrueNAS, Immich, Proxmox, node addresses) come from
     a consumer overlay ConfigMap (ADR-040) mounted into the same directory —
     no private names in the public repo.
   - `TS_SUFFIX`, `BASE_DOMAIN`, OIDC issuer and redirect URL come from a
     Terraform ConfigMap `gatus-public` (per-cluster, ADR-035 pattern as
     `vaultwarden-public`).
3. **Storage:** `storage.type: postgres`, `storage.path: ${GATUS_DB_URI}`;
   shared CNPG `Database` CR, managed role in
   `argocd/platform/cnpg-cluster/values.yaml` (prod has the role Secret,
   since prod is on, Q7), URI in **one key** of SopsSecret `gatus-db`
   (`changing-app-secrets`). Covered by the existing CNPG backups.
4. **Alerting (Q2):** `alerting.telegram` with `token: ${TELEGRAM_BOT_TOKEN}`,
   `id: ${TELEGRAM_CHAT_ID}`; a default alert (e.g. 3 failures to open, 2
   successes to resolve, `send-on-resolved: true`) on every endpoint group.
5. **Dead-man's switch (Q3):** endpoint `healthchecks-heartbeat` calls
   `${HEALTHCHECKS_PING_URL}` every minute, no alert of its own.
   healthchecks.io (free account, owner) alerts the same Telegram chat when
   pings stop — that covers "cluster down, Gatus down, egress down".
6. **SSO (Pocket ID):** `security.oidc` with `issuer-url` = Pocket ID URL,
   `redirect-url` = **`https://gatus${ts_suffix}.<base domain>/authorization-code/callback`**,
   `scopes: [openid]`. Terraform Layer 3 (`terraform/pocketid-oidc.tf`):
   group **`gatus-users`**, confidential client **`gatus`**,
   `allowed_user_groups = [gatus-users]`; group, client, `Secret/gatus-oidc`
   and outputs gated on `var.pocketid_oidc_enabled && var.gatus_enabled`
   (issue #109); the group `depends_on` the seed group `immich_users`
   (ADR-006 401 race).
7. **Secrets:**
   - SopsSecret (ADR-005): `gatus-db` (URI), `gatus-alerting`
     (`TELEGRAM_BOT_TOKEN`, `TELEGRAM_CHAT_ID`, `HEALTHCHECKS_PING_URL`),
     role Secret `postgresql-gatus-role` in `argocd/gatus/`.
   - Terraform-seeded: `gatus-oidc` (`client-id`, `client-secret`), same
     reason as `vaultwarden-oidc`; added to
     [secret-exceptions.md](../agents/secret-exceptions.md) in the implement PR.
8. **Reloader (ADR-015):** `controllers.main.annotations` on the Gatus
   Deployment list Secrets `gatus-db,gatus-alerting,gatus-oidc` and
   ConfigMaps `gatus-config,gatus-public` plus the overlay ConfigMap name.
   `platform-apps` is already watched. (Gatus also hot-reloads its file; the
   annotation covers env-var changes, which hot reload does not.)
9. **Exposure:** Terraform Tailscale Ingress `gatus${ts_suffix}`, ingress
   NetworkPolicy from `tailscale-system`; whole UI behind OIDC. No Homepage
   widget (the API is behind OIDC); a plain tile only.

### Uptime Kuma (status page)

10. **Uptime Kuma 2.5.13** (`louislam/uptime-kuma:2.5.13`, digest pinned,
    non-rootless) via `app-template` 4.6.2, Argo row `app-uptime-kuma`,
    namespace `platform-apps`, wave 10. **v3 is out of scope** until GA; that
    upgrade is its own PR with a tested backup first (no downgrade).
11. **Role: showcase only (Q1).** It mirrors Gatus (Decisions 18–22): one
    monitor per mirrored Gatus endpoint, one status page **`homelab`**, **no
    notification providers**. Kuma is itself a Gatus endpoint.
12. **Storage:** SQLite (`UPTIME_KUMA_DB_TYPE=sqlite`) on RWO PVC
    `uptime-kuma-data` at `/app/data`, one replica, strategy `Recreate`. No
    CNPG (unsupported upstream), so the one-URI rule does not apply.
13. **Backup (Q4):** `backup` controller (CronJob) in the same release,
    behind `uptime_kuma_backup_enabled`: `sqlite3 kuma.db ".backup …"` + the
    rest of `/app/data`, **age-encrypted** to the owner's backup recipient,
    uploaded to **`uptime-kuma-prod-backup` on Cloudflare R2** (prod) /
    `uptime-kuma-k3d-backup` on Garage (k3d, `object_storage_buckets`). Pod
    affinity to the Kuma pod (RWO). Restore steps in the runbook.
14. **Auth:** local admin + TOTP; Pocket ID evaluated and **deferred** (no
    OIDC upstream, #553/#6200), so no group/client and nothing gated on
    `pocketid_oidc_enabled`. When upstream ships OIDC: group
    `uptime-kuma-users`, client `uptime-kuma`, same #109 gate and seed-group
    `depends_on`. oauth2-proxy + "Disable Auth" rejected (extra proxy, bypass
    rules for status/push URLs).
15. **Exposure (Q5):** Terraform Tailscale Ingress `uptime-kuma${ts_suffix}`
    only; "Trust Proxy" on; no public host.
16. **Homepage:** tile via `gethomepage.dev/*` on the Terraform Ingress, with
    `gethomepage.dev/widget.type: uptimekuma`, `widget.url` = in-cluster
    Service URL, `widget.slug: homelab`; assertions added to
    `scripts/check-homepage-tf.sh`.
17. **Secrets / Reloader:** the Kuma Deployment reads no Secret or ConfigMap
    in v1 (SQLite, wizard admin, no notifications), so it has no reload
    annotation; anything added later is listed in the same PR. The backup
    CronJob reads TF-seeded `uptime-kuma-backup-s3` (bucket keys, per
    cluster, like `vaultwarden-backup-s3`; exception list entry) and a
    ConfigMap with the age recipient (public key); it is not a Reloader
    target.

### Mirror Gatus → Uptime Kuma (Q6, Q8)

18. **Source of truth is the Gatus endpoint file in Git.** Terraform
    (`terraform/uptime-kuma-monitors.tf`) reads the same file Argo deploys
    for Gatus (`yamldecode(file(...))`; exact path set by the implement PR)
    and mirrors every endpoint whose `group` is in
    `var.uptime_kuma_mirror_groups` (default `["apps"]`; infra and `meta`
    groups such as TrueNAS or the heartbeat are not shown). Private overlay
    endpoints are not mirrored (they are not in the public file).
19. **Per mirrored endpoint:** `uptimekuma_monitor_http_json_query` named
    after the endpoint, `url` =
    `http://app-gatus.platform-apps.svc.cluster.local:8080/api/v1/endpoints/<key>/health/badge.shields`
    (`<key>` built with Gatus's `sanitize` rules), `json_path = "$.message"`,
    `json_path_operator = "=="`, `expected_value = "up"`, interval 60s,
    parented to one `uptimekuma_monitor_group` `homelab`. The badge route is
    open under OIDC (Findings), so Kuma needs no Gatus credentials. Kuma
    shows **Gatus's verdict**, not its own check.
20. **Status page in Terraform too:** `uptimekuma_status_page` slug
    `homelab`, `published = true`, `public_group_list` = the mirrored
    monitors. The Homepage widget (Decision 16) reads this slug.
21. **Provider and credentials.** `breml/uptimekuma` pinned to `0.7.0`;
    `endpoint` = the Kuma Tailscale URL (override variable as
    `pocketid_base_url_override`), `username` + `session_token` (no TOTP code
    race; password as fallback) from sensitive variables
    `uptime_kuma_username` / `uptime_kuma_password` /
    `uptime_kuma_session_token`, set from `.env` on k3d and from the private
    tfvars on prod — the same pattern as `pocketid_api_token`. Provider
    configuration is not written to Terraform state. Nothing is put into the
    cluster, so no new SopsSecret or secret exception.
22. **Gate (Q8):** every mirror resource is `count`/`for_each`-gated on
    `var.uptime_kuma_monitors_enabled` (default `false`) **and**
    `var.uptime_kuma_enabled`. `examples/complete` passes it through a
    wrapper variable `uptime_kuma_monitors_enabled = var.uptime_kuma_monitors_enabled`
    (owner-approved, like `pocketid_oidc_enabled`): first apply without it,
    finish the Kuma wizard, put the credentials in `.env`, second apply with
    it.

### Both

23. **Terraform flags** (`terraform/variables.tf`, `bool`, default `false`):
    `gatus_enabled` (Ingress, NetworkPolicy, `gatus-public`, OIDC pieces),
    `uptime_kuma_enabled` (Ingress, NetworkPolicy, Homepage annotations),
    `uptime_kuma_backup_enabled` (bucket, Secret, CronJob),
    `uptime_kuma_monitors_enabled` (mirror, Decision 22). `examples/complete`
    sets the first three as literals `true` and the fourth through the
    wrapper variable (Q8).
24. **Rollout (Q7):** rows off in `features.yaml`, on in `features.k3d.yaml`
    **and `features.prod.yaml`** in the implement PR; prod allowlists in
    `check-features-overlays.sh` and the prod row count in
    `check-verdaccio.sh` updated. Prod TF flags and R2 bucket/keys go in the
    private infra repo tfvars (owner). The prod part gets its own heading in
    the PR body (`committing-and-pushing`).
25. **Relation to kube-prometheus-stack (future):** Gatus/Kuma own
    **black-box, user-facing availability** and targets outside the cluster;
    the stack owns **white-box** metrics and alerts (node, pod, PVC, CNPG,
    Argo). No pod/node checks in Gatus; no blackbox-exporter probes that
    duplicate Gatus unless that ADR retires Gatus. The stack may scrape Gatus
    `/metrics` (`metrics: true`) later; that wiring is its ADR.

## Consequences

- Alerting and the showcase are both driven from Git (ADR-033): adding an
  app means one Gatus endpoint; the Kuma monitor and status-page entry follow
  on the next apply with the mirror flag. Hand edits to mirrored monitors in
  the Kuma UI are reverted by the next apply.
- The showcase lags Gatus by up to one Gatus interval plus one Kuma interval
  (~1–2 min), and Kuma's response-time graph is the time to reach Gatus, not
  the service.
- **Gatus exposes per-endpoint status without login.** The badge, uptime and
  response-time routes are open even with OIDC (Findings), so anyone on the
  tailnet who knows or guesses an endpoint key sees its name-derived key,
  up/down state, uptime and response times. Accepted: tailnet only, no
  private host names in mirrored keys; the full list (`statuses`) stays
  behind OIDC.
- The mirror needs a second Terraform apply on a fresh cluster (Kuma must be
  up and its wizard done); the Kuma `session_token` gives full admin access
  and lives in `.env` / private tfvars like `pocketid_api_token`.
- Pre-1.0 provider: a breaking provider release or the Kuma v3 move (the
  provider already supports 3.x login) is checked in that upgrade's PR.
- Kuma holds no notification credentials (no notifications), so its archive
  holds the admin hash and history; age encryption is defence in depth.
- **Auth quirks.** Gatus: users outside `gatus-users` are refused by Pocket
  ID; the callback must be HTTPS and end with `/authorization-code/callback`;
  OIDC protects the whole UI and API, so the Homepage `gatus` widget is not
  used. Kuma: no SSO; until the v2 setup wizard is finished anyone on the
  tailnet who opens it first becomes admin — the implement PR finishes the
  wizard right after the first sync on k3d **and on prod** (Q7) and says so in
  the runbook. Kuma status pages are reachable without login on the tailnet.
- **Prod on immediately (Q7):** R2 is unproven (ADR-043 OQ1) and the Kuma
  backup is proven only on Garage before prod is enabled; the prod backup
  CronJob's first run is the R2 proof. Gatus prod needs the `gatus` CNPG role
  Secret on prod and the Pocket ID client created by the prod apply.
- Healthchecks.io is a new external account; its ping URL is a secret.
- Monitoring TrueNAS/Proxmox from pods needs pod egress to the LAN/tailnet
  from the nodes; checked on k3d, recorded as a prod prerequisite
  ([cluster-prereqs.md](../agents/cluster-prereqs.md)). ICMP from pods needs
  `NET_RAW`; TCP checks are preferred.
- Kuma v3 later: in-place DB migration, no downgrade, `/metrics` off; own PR.
- Implement PR touchpoints: `check-features-overlays.sh` allowlists (k3d and
  prod), `check-verdaccio.sh` prod count, `check-homepage-tf.sh`,
  `scripts/secrets-init.sh` / `test-secrets-init.sh` (new templates),
  `docs/sops-age-secrets.md`, `secret-exceptions.md`, `docs/oidc-pocket-id.md`,
  `docs/testing/ui-checks.md`, `examples/complete/README.md` (two-phase
  apply for the mirror), `TODO.md`.

## Open questions for the owner

None open; Q1–Q8 are answered above. The implement PR raises a new question
if the k3d test contradicts a finding (e.g. pod egress to TrueNAS).

## Test plan

On the reused k3d sandbox (`testing-app-changes` skill), evidence in the
implement PR, before the prod rows take effect:

- Argo `app-gatus-database`, `app-gatus`, `app-uptime-kuma` Synced / Healthy;
  Kuma strategy `Recreate`, PVC Bound; Reloader annotations list every Secret
  and ConfigMap Gatus reads.
- Gatus: Pocket ID login works for a `gatus-users` member and is refused
  otherwise; endpoints for every enabled app are green; scaling a test
  Deployment to 0 sends a Telegram alert (test chat) and a resolve message;
  the healthchecks.io check receives pings (test check).
- Gatus history survives a pod restart (PostgreSQL storage).
- An overlay ConfigMap endpoint (TrueNAS-style LAN/tailnet target) is merged
  and checked — proves directory merge and pod egress.
- Kuma: wizard done, 2FA on; no notification provider configured.
- Mirror: second apply with `uptime_kuma_monitors_enabled = true` creates one
  JSON Query monitor per `apps` endpoint and the `homelab` status page;
  scaling a test app to 0 turns its Gatus endpoint and then its Kuma monitor
  red; a hand-deleted Kuma monitor comes back on the next apply; a new Gatus
  endpoint appears in Kuma after one apply. Homepage tile shows the
  `uptimekuma` widget counts.
- `curl` without a session to `…/health/badge.shields` returns the status
  JSON and `/api/v1/endpoints/statuses` is refused (confirms the open/closed
  split in Findings).
- Kuma backup: CronJob run uploads an age-encrypted archive to
  `uptime-kuma-k3d-backup`; decrypt + restore into a fresh PVC brings back
  monitors and the status page.
- Static checks: `check-features-overlays.sh --against origin/master`,
  `check-homepage-tf.sh`, `check-verdaccio.sh`, `terraform validate`,
  `test-secrets-init.sh`.
- Prod (owner, after merge): Argo apps Healthy, one Telegram test alert, first
  R2 backup object present.
