# ADR-041: Deploy a Bitwarden-compatible password manager (Vaultwarden)

- Status: Accepted — implemented on k3d 2026-12-06 (PRs #153–#155 and the
  backup/restore PR; restore drill passed, see Verification rows 21–26);
  prod stays off until the owner enables it. Owner answers to Q1–Q10 recorded
  2026-12-06 (see
  [Owner decisions](#owner-decisions-q1q10-answered-2026-12-06)).
- Date: 2026-11-02 (owner decisions 2026-12-06)
- Deciders: owner
- Related:
  - [issue #71](https://github.com/vymarkov/k8s-homelab/issues/71)
  - [ADR-002](ADR-002-argocd-gitops-minimal-terraform.md) (Argo CD GitOps, minimal Terraform)
  - [ADR-003](ADR-003-two-command-platform-bootstrap.md) (platform vs day-2)
  - [ADR-005](ADR-005-sops-in-cluster.md) (SOPS / day-2 secrets)
  - [ADR-006](ADR-006-pocket-id-oidc-deploy-order.md) (Pocket ID, consumer wave ≥ 10)
  - [ADR-012](ADR-012-argocd-pocket-id-oidc.md) (OIDC to Pocket ID, HTTPS callbacks)
  - [ADR-015](ADR-015-stakater-reloader.md) (Reloader namespaces)
  - [ADR-019](ADR-019-shared-platform-namespaces.md) (shared namespaces)
  - [ADR-023](ADR-023-mailpit-k3d.md) (k3d SMTP catcher)
  - [ADR-025](ADR-025-in-cluster-s3.md) (Garage)
  - [ADR-026](ADR-026-verdaccio-npm-registry.md) (`features.yaml` + `features.<profile>.yaml`)
  - [ADR-034](ADR-034-public-homelab-repo.md), [ADR-035](ADR-035-argo-cluster-parameters.md),
    [ADR-040](ADR-040-consumer-overlay-values.md) (public repo, cluster parameters,
    consumer overlays; added after this draft was written — **the implement PR
    must re-check** the `DOMAIN` / `ts_suffix` shape and the Homepage tile
    against them)
- Numbering: this record was drafted as ADR-029; that number is now taken on
  `master` by [ADR-029](ADR-029-hermes-agent.md) (Hermes Agent). Renumbered to
  **ADR-041**, the next free number after `master` and open PRs
  (see `.agents/skills/writing-an-adr`).

## Recommendation

1. **Vaultwarden 1.37.5** (official image
   `ghcr.io/dani-garcia/vaultwarden:1.37.5-alpine`, digest
   `sha256:bbe684a02d6b0db54256ff88eac9754f4519284a7b26314afc241fd7d0918191`,
   verified 2026-11-02). Not official Bitwarden Standard Helm, not Bitwarden
   Lite, not Passbolt.
2. **Day-2 via Argo CD** ApplicationSet: `bjw-s` **app-template 4.6.2** (same
   chart as Pocket ID / Atuin). Overlay `enabled` on k3d first; prod/DR stay
   off until the owner flips them. Terraform owns namespace, Tailscale Ingress,
   public `DOMAIN` ConfigMap, and the Pocket ID OIDC client Secret.
3. **Database:** shared CNPG PostgreSQL (`Database` CR + managed role +
   SopsSecret DSN), not SQLite. Attachments / Sends / `rsa_key.pem` / icon
   cache on a **PVC** (`ReadWriteOnce`, one replica, `Recreate`). Do **not**
   use Garage S3 in v1 (official images are not built with the `s3` cargo
   feature; [Discussion #7900](https://github.com/dani-garcia/vaultwarden/discussions/7900)).
   A tested restore of the Vaultwarden DB **and** PVC is a **rollout gate**;
   today CNPG backups on this cluster are **not** working (F3).
4. **Auth:** Pocket ID OIDC **in v1**, `SSO_ENABLED=true`, **`SSO_ONLY=true`**
   (owner, Q4), **`SSO_SIGNUPS_ALLOWED=true`** (owner, Q9). SSO does **not**
   replace the master password / KDF. Confidential client `vaultwarden`
   (`is_public = false`, PKCE on), group `vaultwarden-users`,
   `allowed_user_groups` required. Callback
   `{DOMAIN}/identity/connect/oidc-signin`. Wave **≥ 10**. Pocket ID users
   in that group must have **email verified** (fact, not an owner choice).
   With both flags above, **membership of `vaultwarden-users` is the only
   signup gate** and there is no password break-glass (see Consequences).
5. **Exposure:** Tailscale HTTPS only. `SIGNUPS_ALLOWED=false` (email
   registration); `SSO_SIGNUPS_ALLOWED=true` (SSO registration, gated by the
   Pocket ID group).
   `IP_HEADER=X-Forwarded-For` (leave `IP_HEADER_TRUSTED_PROXIES` at default
   `local`). Admin token as Argon2id PHC in a SopsSecret. Recovery secrets
   for the cluster and IdP must **not** live only in this vault; the offline
   pack is an **age-encrypted USB** (owner, Q10).
6. **Mail:** the existing SMTP relay, through a **dedicated** SopsSecret
   `vaultwarden-smtp` used only by Vaultwarden (owner, Q5). k3d keeps Mailpit.
7. **Reloader:** namespace `vaultwarden` is added to Reloader (owner, Q6); the
   workload carries the ADR-015 annotations for every Secret and ConfigMap it
   reads.

This PR is the decision record. It does not install Vaultwarden on prod, DR,
or the sandbox GitOps path.

## Context

Issue #71 asks to record, before implementation, which Bitwarden-compatible
variant to run in `vymarkov/k8s-homelab` and how it fits Pocket ID.

A password manager is unusual among day-2 apps: the vault will hold
credentials used to operate the same cluster and IdP. If those credentials
exist **only** inside a Vaultwarden that itself depends on CNPG, Tailscale,
and Pocket ID, a restore becomes circular. That constraint is part of v1,
not a later hardening pass.

Facts checked 2026-11-02 on private worker **homelab-sandbox-101** (container
hostname `2cec80576e94`), kubecontext **`k3d-homelab-sandbox`**, node
`k3d-homelab-sandbox-server-0` (`v1.32.5+k3s1`). Helm **v3.19.1**. Upstream
docs and GitHub releases were fetched the same day (not copied in full).

### Findings (repo)

- **F1. GitOps.** Day-2 apps go through Argo CD (`argocd/config/features.yaml`
  plus `features.<profile>.yaml`). Overlays may only set `enabled`. New apps
  are enabled on k3d first; prod overlay is `[]` today. Terraform keeps
  bootstrap, namespaces it must write into first, Tailscale Ingress / public
  URL ConfigMaps, and secrets the ADRs say it owns. AGENTS.md: do not
  reintroduce day-2 apps as Terraform `kubernetes_manifest`.
- **F2. Pocket ID.** Workload is Argo (`platform-pocket-id`, app-template
  4.6.2, image `ghcr.io/pocket-id/pocket-id:v2.15.0`). `APP_URL` and Ingress
  are Terraform. OIDC clients are Layer 3 (`terraform/pocketid-oidc.tf`) when
  `pocketid_oidc_enabled`. Consumers are wave **≥ 10**. Callbacks must be
  HTTPS (ADR-006 / ADR-012). On this sandbox, ConfigMap `pocket-id-public`
  `APP_URL` is
  `https://pocket-id-homelab-sandbox-101.<tailnet>.ts.net`. Pod `1/1 Running`.
- **F3. CNPG.** Cluster `postgresql` Healthy. `Database` CRs: `atuin`,
  `coder`, `pocketid` (`applied: true`). Roles live in
  `argocd/platform/cnpg-cluster/values.yaml`. App DSNs are SopsSecrets
  (`secretKeyRef`), not Helm values. On `master`, that chart has
  `backups.enabled: false` and **no** object store.
  `argocd/postgresql/scheduled-backup.yaml` is a CNPG `ScheduledBackup`
  (physical **barmanObjectStore**, not `pg_dump` logical). It says it
  needs `postgresql_backup_enabled = true` in Terraform for S3
  credentials. On this sandbox (2026-11-02, rechecked the same day):
  `ScheduledBackup/postgresql-daily` `lastScheduleTime=2026-11-02T03:00:00Z`;
  every `Backup` it spawned (`postgresql-daily-20261026…` through
  `…20261102…`) is **`phase=failed`**, error **`cannot proceed with the
  backup as the cluster has no backup section`**. A schedule firing is
  not a completed backup. **Nothing in CNPG is verified restorable
  today.** The PVC is not in that path at all.
- **F4. S3.** Garage (ADR-025) is the in-cluster S3 on k3d
  (`http://garage.garage.svc.cluster.local:3900`). Prod uses Hetzner Object
  Storage. Cross-namespace TCP 3900 from `platform-apps` is already allowed
  when NetworkPolicies are on. There is **no** Garage allow-from a
  `vaultwarden` namespace today.
- **F5. Shared namespaces (ADR-019).** `platform-apps` has no Secret
  isolation: any pod there can mount any Secret. ADR-019 §Risks: “Secrets
  must stay hidden from the other apps; give it its own namespace.”
  AGENTS.md already lists TF-owned ns exceptions (`coder`, `homepage`,
  `pocket-id`). A password manager’s DB URL, admin token, and OIDC client
  secret follow that rule. Reloader watches only `homepage` and
  `platform-apps` (ADR-015; ~3-namespace budget). The implement PR must
  add `vaultwarden` to the AGENTS.md exception list.
- **F6. Ingress.** Pocket ID / Backstage / Verdaccio / Coder: Terraform
  `kubernetes_ingress_v1` + `ingressClassName: tailscale`. Atuin’s Argo
  values also set chart ingress `className: tailscale`. Vaultwarden’s
  `DOMAIN` must be the public HTTPS URL (WebAuthn + web-crypto), which is
  per-cluster MagicDNS, so it follows the **Pocket ID** pattern: TF
  ConfigMap + TF Ingress, chart ingress off.
- **F7. Homepage.** Tile annotations live in `terraform/locals.tf`
  `homepage_annotations` and are merged onto the TF Ingress.
- **F8. NetworkPolicy.** `terraform/network-policies.tf` is ingress-only,
  gated by `network_policies_enabled`, on `platform-apps`,
  `platform-system`, and `garage`. On 2026-11-02 this cluster had **no**
  NetworkPolicy objects. Deny is not a k3d proof (same as ADR-025/026/027).
- **F9. Mail.** k3d Mailpit (ADR-023) is the SMTP catcher for UI OTP.
  Invitations and email 2FA need SMTP; prod has no Mailpit.
- **F10. Secrets.** Day-2 passwords go through encrypted `SopsSecret` CRs
  (ADR-005). Existing TF Secret exceptions: age key, Pocket ID
  `STATIC_API_KEY`, Coder/Backstage OIDC, Verdaccio S3/htpasswd. A
  per-cluster OIDC client secret is the Coder pattern, not a Git
  SopsSecret.
- **F11. Tailscale Ingress headers.** This repo’s Ingresses use
  `ingressClassName: tailscale` (operator L7). Tailscale documents that
  the proxy uses **Serve**. Serve `addProxyForwardedHeaders`
  (`ipn/ipnlocal/serve.go`, also tag `v1.100.0`) **sets**
  `X-Forwarded-For` (client `SrcAddr`), `X-Forwarded-Host`, and
  `X-Forwarded-Proto` when TLS is on. It does **not** set `X-Real-IP`.
  Incoming `X-Forwarded-*` is overwritten, not appended (spoofing). Live
  capture from a Tailscale Ingress on this cluster was **NOT RUN** (no
  new Tailscale device).

### Findings (upstream, 2026-11-02)

- **U1. Vaultwarden 1.37.5** (GitHub release 2026-11-01, immutable, not
  prerelease). Security fixes (icons, emergency access). Bundled web vault
  **v2026.10.1**. Official images:
  `ghcr.io/dani-garcia/vaultwarden:1.37.5-alpine` and
  `vaultwarden/server:1.37.5-alpine`. AGPL-3.0. Unofficial Bitwarden API
  compatible with **official Bitwarden clients** (web, desktop, browser,
  mobile). Wiki: organisations, collections, groups (env flag), event logs
  (env flag), attachments, TOTP, Send, emergency access, trash, WebAuthn /
  YubiKey / Duo / email 2FA, Directory Connector (partial Public API).
- **U2. SSO** landed in **1.35.0** (2025-12-27) on the **stable** tag, wiki
  [Enabling SSO support using OpenID Connect](https://github.com/dani-garcia/vaultwarden/wiki/Enabling-SSO-support-using-OpenId-Connect).
  It is not a testing-only image. `SSO_ENABLED`, `SSO_AUTHORITY` (issuer
  **without** `/.well-known/openid-configuration`, must equal the discovery
  `issuer` byte-for-byte), `SSO_CLIENT_ID` / `SSO_CLIENT_SECRET`. PKCE
  default **true**. Callback `{DOMAIN}/identity/connect/oidc-signin`.
  **A master password is still required and is not controlled by SSO**
  (key derivation unchanged). `SSO_ONLY` can disable email+password login;
  default is off. `SSO_SIGNUPS_ALLOWED` defaults **true** (`config.rs`);
  `is_sso_signup_allowed()` (`config.rs`) does **not** read
  `SIGNUPS_ALLOWED`. New SSO users are created in `identity.rs` when that
  check passes. `SSO_AUTH_ONLY_NOT_SESSION` defaults **false**: SSO-linked
  sessions refresh through the IdP; if Pocket ID is down those sessions
  end; with `SSO_ONLY=false` email+master-password login would be the
  break-glass (the owner chose `SSO_ONLY=true`, so it is not available).
  `SSO_AUTH_ONLY_NOT_SESSION=true` was considered (wiki: 2h access / 7-day
  idle refresh without the IdP; the 1.37.5 `config.rs` doc comment says a
  30-day idle refresh, so the figure is not pinned here); rejected for v1 so a stolen OIDC session
  dies with the IdP. Tables `sso_auth` / `sso_users` exist in 1.37.5 (seen
  on k3d). Pocket ID is not named on that wiki page; Keycloak / Authentik
  notes say add `offline_access` for refresh tokens. Wiki **Desktop
  Client**: browser-to-app redirect is flaky (Chrome
  bitwarden/clients#12929; Firefox needs `bitwarden://` protocol handler
  registration, especially on Linux).
- **U2b. `email_verified` (fact, not an owner decision).** Pocket ID
  v2.15.0 emits `email_verified` when scope `email` is requested and the
  user has an email (`backend/internal/oidc/claims_service.go`). The
  value is `user.EmailVerified`. App-config `EMAILS_VERIFIED` defaults
  **false** (Pocket ID env docs; this repo’s Pocket ID values do **not**
  set it). Changing a user’s email resets verification to that default
  (`user_service.go`) unless an admin sets the flag. Vaultwarden 1.37.5
  **rejects `email_verified: false`** for both linking and new SSO users
  (`identity.rs`: “Email is not verified by the SSO provider” /
  “You need to verify your email with your provider…”).
  `SSO_ALLOW_UNKNOWN_EMAIL_VERIFICATION` covers only an **absent** claim,
  not `false`. Keep it **false**. Members of `vaultwarden-users` must be
  marked verified in Pocket ID (admin toggle, or `EMAILS_VERIFIED=true`
  on k3d). Same constraint as Backstage (ADR-018).
- **U3. S3 file backend** was labelled experimental in **1.34.2** (compile
  with cargo feature `s3`, OpenDAL).
  [Discussion #7900](https://github.com/dani-garcia/vaultwarden/discussions/7900)
  (2026): official Dockerfiles still build with `--features ${DB}` only;
  `s3://` paths fail with “S3 support is not enabled.” No official `*-s3`
  tag as of 1.37.5. Building a custom image is custom glue. **v1 uses a
  PVC.** This is forced by upstream, not an owner choice.
- **U4. Admin token.** Wiki: enable `/admin` with `ADMIN_TOKEN`; prefer an
  Argon2id PHC (`vaultwarden hash` or `argon2 -id`). HTTPS before exposing
  `/admin`. Saving settings in the admin UI writes `config.json` under
  `DATA_FOLDER` and **overrides** env.
- **U5. HTTPS.** Wiki: web vault uses Web Crypto, available in a secure
  context; terminate TLS on a reverse proxy. Set `DOMAIN` to the public
  `https://…` URL or WebAuthn and attachments misbehave. Built-in
  `ROCKET_TLS` is not recommended. Tailscale Ingress already terminates
  HTTPS for other apps.
- **U6. Signups.** `SIGNUPS_ALLOWED` (wiki compose: create the first
  account, then false). `INVITATIONS_ALLOWED` for admin/org invites (needs
  SMTP).
- **U7. Official Bitwarden Helm** `bitwarden/self-host` **2.5.3**
  (appVersion **2026.10.1**, Helm search 2026-11-02). Defaults:
  `general.databaseProvider: mssql`, bundled SQL Server StatefulSet
  (`mcr.microsoft.com/mssql/server:2025-CU5-ubuntu-24.04`),
  `database.enabled: true`. PostgreSQL is **bring-your-own**
  (`database.enabled: false` + connection string). Chart README: workloads
  share data and need **ReadWriteMany**. New installs prefer Gateway API;
  default ingress-nginx is retired upstream (March 2026). `helm template`
  of 2.5.3 with dummy domain/SMTP/storageClass rendered **9 Deployments +
  1 StatefulSet**, 10 Services, 6 PVCs, 5 Jobs. Argo needs extra hook
  annotations. Installation ID/key from https://bitwarden.com/host/.
  Self-hosted **premium** features (TOTP, emergency access, etc. on
  official) need a **paid cloud license file**.
- **U8. Bitwarden Lite** (`ghcr.io/bitwarden/lite`, renamed from Unified,
  December 2025). One container, Docker docs, PostgreSQL/SQLite/MySQL/
  MSSQL. Min ~200 MiB RAM. Still needs installation ID/key. Documented as
  personal/homelab, not business. **No** first-class chart in
  `charts.bitwarden.com` matching this repo’s ApplicationSet helm mode.
  SSO/SCIM flags exist (`BW_ENABLE_SSO`, default false) and target
  Enterprise organisations.
- **U9. What Vaultwarden does not implement** (wiki “Missing features”,
  2026-11-02): Bitwarden Public API (partial; Directory Connector only),
  **Login with Passkeys**, **New Device Login Protection**, custom roles,
  some enterprise policies whose UI is not open source (require-SSO
  policy, vault timeout, remove individual vault export). Secrets Manager
  / full SCIM are not in the unofficial server. Client **passkey 2FA**
  (FIDO2 as a second step) **is** listed as supported; **passkey as the
  account login** is the missing piece.
- **U10. Community charts.** `gabe565/vaultwarden` 0.16.1 still pins
  image **1.33.2-alpine** (no SSO). `guerzon/vaultwarden` **0.46.3** pins
  **1.37.4** (one patch behind 1.37.5) and is a third-party chart, not
  used elsewhere in this repo.
- **U11. Client IP.** `IP_HEADER` defaults to **`X-Real-IP`**
  (`config.rs`). Login rate limit: burst **10** / **60s**; admin: burst
  **3** / **300s**. `IP_HEADER_TRUSTED_PROXIES` default **`local`** trusts
  non-global remotes (`auth.rs`), which includes the proxy pod’s 10.x and
  also a tailnet `100.64.0.0/10` address (`util.rs`). The client IP is still
  right because Serve sends **exactly one** XFF entry (the tailnet
  `SrcAddr`, overwritten, not appended), and the walk returns the leftmost
  entry when every entry is trusted (`auth.rs`). The result therefore
  depends on Serve overwriting XFF. Invalid
  `IP_HEADER_TRUSTED_PROXIES` **stops startup** in 1.37.5 (release notes:
  invalid config values now error).
- **U12. Websocket.** `ENABLE_WEBSOCKET` defaults **true** (`config.rs`);
  live sync is `/notifications/hub` on the main HTTP port (since 1.31.0).
  Through Tailscale Serve this is **NOT RUN**. Official clients keep a
  **read-only offline cache**, which helps if the server is down.
- **U13. CPU.** `PASSWORD_ITERATIONS` default **600_000** server-side
  (`config.rs`). Login spikes CPU; set CPU and memory **limits** in the
  implement PR (not requests-only).

### Native vs custom

| Piece | Native (use this) | Custom (this repo only) |
| --- | --- | --- |
| Server + web vault | Official Vaultwarden image 1.37.5-alpine | Pin tag + digest in values |
| Process chart | bjw-s app-template **4.6.2** (already in repo) | Values under `argocd/apps/vaultwarden/` |
| PostgreSQL | CNPG `Database` + cluster `roles[]` | Role SopsSecret + app DSN SopsSecret |
| Attachments / Sends | Vaultwarden local folders on a PVC | Size/class only |
| S3 attachments | Upstream `s3` feature (not in official image) | **Do not** custom-build in v1 |
| SSO | Vaultwarden OIDC (`SSO_*`) | Pocket ID client/group via trozz provider; TF Secret |
| Admin token | `ADMIN_TOKEN` Argon2id PHC | SopsSecret; hash offline |
| TLS / hostname | Tailscale Ingress HTTPS | TF Ingress + ConfigMap `DOMAIN` |
| Client IP | Vaultwarden `IP_HEADER` | Set `X-Forwarded-For`; keep trusted proxies `local` |
| Enable per cluster | ApplicationSet merge + overlay `enabled` | Three rows (db / secrets / app) |
| Reloader | ADR-015 | Add ns `vaultwarden` to Reloader `namespaces` (owner, Q6) |
| Cluster recovery pack | — | age-encrypted USB (owner, Q10); not only in the vault |

## Options considered

### 1. Which product

1. **Vaultwarden 1.37.5, official image, PostgreSQL, PVC.** **Chosen.** One
   container, official Bitwarden clients, organisations / TOTP / Send /
   emergency access without a Bitwarden license, SSO on the stable tag,
   CNPG-shaped, matches this repo’s single-container apps. AGPL is
   acceptable to **run unmodified**.
2. **Official Bitwarden Standard Helm (`bitwarden/self-host` 2.5.3).**
   Rejected for this lab: many pods, RWX, MSSQL-default (or BYO Postgres
   still plus ~9 other Deployments), Gateway API / ingress-nginx mess,
   installation ID phone-home, premium features licensed. Heavier than
   the homelab needs.
3. **Bitwarden Lite (`ghcr.io/bitwarden/lite`).** Rejected: still
   installation ID/key; premium still licensed; packaging is Docker
   Compose, not a maintained Helm path we already use; SSO is the
   Enterprise path. Smaller than Standard, but Vaultwarden already
   unlocked the features we care about without that license.
4. **Passbolt / KeePass + Syncthing / OneTimeSecret.** Rejected: different
   client ecosystem. OneTimeSecret is ADR-028 (share-once), not a vault.
5. **Stay on Bitwarden cloud.** Rejected: issue #71 is self-host in this
   cluster.

### 2. Who deploys it

1. **Argo CD app-template 4.6.2 + TF for ns / Ingress / DOMAIN ConfigMap /
   OIDC Secret.** **Chosen.** Same split as Pocket ID. `features.yaml`
   `enabled: "false"` in the base; k3d overlay `"true"`; prod/DR stay
   false until the owner. Wave: Database **4**, secrets **5**, app **10**.
   `createNamespace: "false"`.
2. Terraform `helm_release` of app-template or guerzon. Rejected for the
   workload (ADR-002/003/026): it is a day-2 app with a chart Argo already
   knows. Dual-owning with Argo is the failure mode AGENTS.md forbids.
3. guerzon chart 0.46.3 via ApplicationSet helm. Rejected: extra supply
   chain, image 1.37.4, not the repo’s app-template convention.
4. Vendor a local `helm/charts/vaultwarden`. Rejected: no templates of our
   own; app-template is enough (unlike Garage/Verdaccio).

### 3. Namespace

1. **Dedicated `vaultwarden`.** **Recommended** (ADR-019 already requires
   this shape; confirm in Q2). Password-manager Secrets must not sit in
   `platform-apps`. No operator CRs with finalizers, so not an
   `*-system` operator ns. Terraform creates the namespace when the TF
   flag is on (Pocket ID / Coder pattern). Implement PR adds `vaultwarden`
   to the AGENTS.md TF-namespace exception list.
2. `platform-apps`. Rejected (ADR-019 Secret isolation).
3. Share `platform-system`. Rejected: that ns is for things other apps
   depend on, and it is still shared.

### 4. Database and files

1. **CNPG PostgreSQL + PVC for `/data` (minus SQLite).** **Chosen.**
   `DATABASE_URL=postgresql://…@postgresql-rw.postgresql.svc.cluster.local:5432/vaultwarden`
   (same host pin as Pocket ID). PVC `ReadWriteOnce` 2 Gi (raise in
   implement if needed), one replica, rolling strategy **Recreate**.
   `/data` holds more than attachments: **`rsa_key.pem`** (losing it
   invalidates every client session), **Sends**, icon cache, and
   `config.json` if someone saves `/admin`. CNPG does **not** currently
   back this SQL up (F3: ScheduledBackup objects exist; every spawned
   `Backup` failed; no object store). A **tested** restore of the
   Vaultwarden database **and** of the PVC is a **rollout gate**, not a
   follow-up after prod. Alternative if CNPG barman stays off: a per-app
   `pg_dump` CronJob to S3 (custom glue; only if the owner rejects waiting
   on cluster backups).
2. SQLite on the PVC only. Rejected for prod-shaped k3d: this lab
   already standardised on CNPG; SQLite plus files on one disk is a
   worse restore story than SQL-in-CNPG + files-on-PVC.
3. Garage S3 for attachments. **Not available** on the official image
   (U3 / #7900). Not an owner choice for v1. Revisit when upstream ships
   `s3` in the published image; then a `vaultwarden` bucket + TF Secret
   (Verdaccio pattern) is the native path.

### 5. Auth / Pocket ID

1. **OIDC in v1, `SSO_ONLY=true`, `SSO_SIGNUPS_ALLOWED=true`.** **Chosen
   (owner, 2026-12-06: Q3, Q4, Q9).** Login goes only through Pocket ID;
   unlocking the vault still needs the master password. IdP outage:
   SSO-linked sessions stop refreshing (default
   `SSO_AUTH_ONLY_NOT_SESSION=false`) and, with `SSO_ONLY=true`, there is
   **no** email+master-password login either, so recovery goes through Pocket
   ID or the offline pack. Keep `SSO_ALLOW_UNKNOWN_EMAIL_VERIFICATION=false`.
   Users **must** be email-verified in Pocket ID (U2b). With
   `SSO_SIGNUPS_ALLOWED=true`, the first SSO login of any member of
   `vaultwarden-users` **creates** a vault user; no `/admin` invite is
   needed (Q7). `SIGNUPS_ALLOWED=false` does **not** control that SSO path.
   `SSO_SIGNUPS_MATCH_EMAIL` only links an SSO login to an existing user
   who already has a master password; it does not gate signups.
   Pocket ID `allowed_user_groups =
   [vaultwarden-users]` and `is_public = false` are still required
   (confidential client, ID + secret). `SSO_SCOPES=openid profile email
   offline_access`. PKCE on. `SSO_AUTHORITY` = Pocket ID `APP_URL` with
   **no** trailing path; it must match discovery `issuer` (on this
   sandbox that is the MagicDNS HTTPS URL, **not** the ClusterIP).
   Client via Layer 3; Secret `vaultwarden-oidc` in ns `vaultwarden`
   (Coder exception). Chart env `secretKeyRef`.
2. Defer OIDC. Viable: SSO does not replace KDF, so v1 could be
   email+master password only. Rejected as the default because every
   other human UI in this lab already uses Pocket ID groups, and SSO is
   stable since 1.35.0.
3. `SSO_ONLY=false`. Rejected by the owner (Q4): it keeps a local
   email+master-password login as break-glass, which the owner does not
   want. The cost of the choice is recorded in Consequences.

### 6. Exposure, admin, mail, Homepage

- Tailscale only; no public Ingress / Cloudflare.
- `SIGNUPS_ALLOWED=false` closes **email** registration only.
  `SSO_SIGNUPS_ALLOWED=true` (owner, Q9) leaves **SSO** self-registration
  open: every member of `vaultwarden-users` gets a vault on first login.
  The Pocket ID group (`allowed_user_groups`) is therefore the **only**
  signup gate.
- First user: no `/admin` invite and no one-shot `SIGNUPS_ALLOWED` (Q7 not
  needed). The first member of `vaultwarden-users` to sign in with a
  verified email is created.
- `ADMIN_TOKEN` Argon2id PHC in SopsSecret `vaultwarden-admin`. Do not
  persist admin-UI `config.json` overrides that fight Git (or accept
  that `/admin` writes become the source of truth — Q8).
- SMTP: k3d uses Mailpit (optional ConfigMap, same trick as Pocket ID).
  Prod uses the owner’s existing SMTP relay, with credentials in a
  **dedicated** SopsSecret `vaultwarden-smtp` that only Vaultwarden mounts
  (owner, Q5). A relay shared by other apps would need its own ADR.
- Homepage: add `homepage_annotations["vaultwarden"]` on the TF Ingress
  (group **Security**).

## Decision

The owner answered Q1–Q10 on 2026-12-06; implement PRs follow the decisions
below. Where an answer differs from the first Recommendation draft, the owner’s
answer wins.

| # | Decision | v1 value |
| --- | --- | --- |
| D1 | Product | Vaultwarden 1.37.5-alpine, digest above |
| D2 | Chart | app-template 4.6.2; no guerzon, no official Bitwarden chart |
| D3 | GitOps | ApplicationSet rows `app-vaultwarden-database`, `app-vaultwarden-secrets`, `app-vaultwarden`; overlays `enabled` only |
| D4 | TF | `vaultwarden_enabled` default `false`; ns + Ingress + ConfigMap `vaultwarden-public` (`DOMAIN`); OIDC Secret when `pocketid_oidc_enabled`; wire `examples/complete` true; do not wire DR |
| D5 | Namespace | `vaultwarden` |
| D6 | DB | CNPG Database `vaultwarden`, owner `vaultwarden`, DSN SopsSecret |
| D7 | Files | PVC `/data` (rsa_key, attachments, Sends, icons); S3 not possible on official image (#7900) |
| D8 | SSO | Pocket ID OIDC; `SSO_ONLY=true` (Q4); `SSO_SIGNUPS_ALLOWED=true` (Q9); confidential client `vaultwarden`; group `vaultwarden-users` + `allowed_user_groups` (the only signup gate) |
| D9 | Network | Tailscale HTTPS; `SIGNUPS_ALLOWED=false`; `IP_HEADER=X-Forwarded-For`; trusted proxies default `local`; no public |
| D10 | Admin | Argon2id `ADMIN_TOKEN` SopsSecret |
| D11 | Reloader | Add `vaultwarden` to Reloader `namespaces`; workload annotations list every Secret and ConfigMap it reads (ADR-015; Q6) |
| D12 | Recovery | Offline recovery pack on an age-encrypted USB (Q10). Cluster/IdP break-glass **must not** exist only in this vault |
| D14 | Mail | Existing SMTP relay on prod via dedicated SopsSecret `vaultwarden-smtp`; Mailpit on k3d (Q5) |
| D13 | Replicas | 1; `Recreate` because RWO PVC; set CPU/memory **limits** (PBKDF2 600k) |

### Intended env (implement PR; not in this PR)

`DOMAIN` from ConfigMap; `DATABASE_URL` from SopsSecret; `ADMIN_TOKEN`
from SopsSecret; `SSO_*` from ConfigMap + OIDC Secret;
`SIGNUPS_ALLOWED=false`; `SSO_ONLY=true`; `SSO_SIGNUPS_ALLOWED=true`;
`SMTP_*` from SopsSecret `vaultwarden-smtp` (prod) or Mailpit ConfigMap (k3d);
`SSO_ALLOW_UNKNOWN_EMAIL_VERIFICATION=false`;
`SSO_AUTH_ONLY_NOT_SESSION` unset (default false);
`IP_HEADER=X-Forwarded-For`; do **not** set `IP_HEADER_TRUSTED_PROXIES`
(default `local`); do **not** set `SIGNUPS_DOMAINS_WHITELIST` (when non-empty it
overrides `SSO_SIGNUPS_ALLOWED`: `config.rs` `is_sso_signup_allowed()`). `ROCKET_PORT=80`; probes `GET /alive`;
`automountServiceAccountToken: false`; `enableServiceLinks: false`
(chart default). Do not enable chart ingress. **1.37.5:** invalid values
(`SSO_*`, `IP_HEADER_TRUSTED_PROXIES`, numeric ranges) **exit the
process** — a bad Git value crash-loops the pod. Do not persist
`/admin` `config.json` for keys Git owns (Q8); that file also sits on
the PVC.

### Failure modes this ADR accepts as in-scope

1. **Bootstrap / recovery circularity.** Vaultwarden needs CNPG +
   Tailscale (+ Pocket ID for SSO). Pocket ID needs CNPG + Tailscale.
   Age key, Tailscale OAuth, Pocket ID first-admin passkey, VW admin
   token **plaintext**, and the VW **master password** stay in an
   **offline** pack on an **age-encrypted USB** (owner, Q10), not only in this
   vault. After a cluster rebuild, restore CNPG first,
   then the PVC (or accept empty attachments), then Vaultwarden.
2. **Backups (rollout gate).** Today: no working CNPG backup (F3). SQL
   is **not** covered. The PVC is **not** covered. `/data` includes
   `rsa_key.pem`, attachments, Sends, icons, optional `config.json`.
   Do not enable Vaultwarden on prod until a restore of the
   `vaultwarden` database **and** of that PVC has been tested on k3d
   (or the owner accepts a documented `pg_dump` CronJob instead).
3. **Admin token.** Store the PHC in Git (Sops). The plaintext lives in
   the offline pack. Regenerating the PHC is `vaultwarden hash` (Bitwarden
   preset m=64 MiB, t=3, p=4) or `argon2 -id`.
4. **Signups.** Email registration closed (`SIGNUPS_ALLOWED=false`). SSO
   registration is a **separate** switch and the owner leaves it **open**
   (`SSO_SIGNUPS_ALLOWED=true`, Q9). Pocket ID `vaultwarden-users`
   (`allowed_user_groups`) is therefore the **only** gate: a wrong group
   member or a Pocket ID account takeover yields a vault account.
   Accepted by the owner; keep the group small and review it.
5. **HTTPS / WebAuthn.** `DOMAIN=https://vaultwarden${ts_suffix}.{tailnet}.ts.net`.
   No HTTP `DOMAIN`. Do not use `ROCKET_TLS`.
6. **SSO does not unlock the vault.** A stolen OIDC session is not a
   stolen vault; a forgotten master password is still total loss. SSO
   sessions need a live IdP unless `SSO_AUTH_ONLY_NOT_SESSION=true`.
   With `SSO_ONLY=true` (Q4) a Pocket ID outage also blocks **new** logins;
   there is no password break-glass. Accepted by the owner; the mitigation is
   the offline pack (Q10) and restoring Pocket ID first (failure mode 1).
7. **`config.json` override.** If someone saves `/admin`, Git env stops
   winning. Prefer not to use the admin UI for settings Git already sets.
8. **Shared rate-limit bucket.** Without `IP_HEADER=X-Forwarded-For`,
   every client looks like the proxy pod; login burst 10/60s and admin
   burst 3/300s are shared. Event logs would show the proxy IP.

## Consequences

### Positive

- Official mobile/desktop/browser apps point at a Tailscale HTTPS URL.
- Organisations, TOTP, Send, emergency access without a Bitwarden
  subscription.
- Fits CNPG, SOPS, Pocket ID, ApplicationSet overlays, Tailscale.
- One container; throwaway k3d pod was Running in seconds. Implement
  PR sets requests **and** limits (PBKDF2 600k at login).

### Negative / risks

- Unofficial server; report bugs to Vaultwarden, not Bitwarden. No
  vendor SOC2. Wiki lists community audits; this ADR did not re-read
  them.
- Missing vs official: passkey **login**, new-device verification,
  Secrets Manager, full Public API, some enterprise policies (U9).
- SSO still needs a master password — two secrets to remember, on
  purpose.
- No verified backup today (SQL or PVC). `rsa_key.pem` on the PVC is
  session-critical.
- Official image cannot use Garage. Custom image would be ours to
  rebuild on every 1.37.x security tag (1.37.5 itself is a security
  release).
- Reloader namespaces grow by `vaultwarden` (ADR-015 budget); the implement
  PR must update the Reloader values and the ADR-015 namespace list.
- `SSO_ONLY=true` removes local login: a Pocket ID outage or a deleted
  Pocket ID account locks the vault UI out until Pocket ID is back.
- `SSO_SIGNUPS_ALLOWED=true` makes group membership the only signup gate.
- `SSO_AUTHORITY` must be the HTTPS issuer. Using the in-cluster
  ClusterIP as `SSO_AUTHORITY` will fail issuer matching (Evidence row
  8: ClusterIP discovery document still advertises the MagicDNS
  `issuer`).

### Rollout

1. This docs PR.
2. **Ticket 1 (TF first):** namespace, Ingress, `vaultwarden-public`,
   OIDC client/Secret, AGENTS.md exception. `examples/complete` only.
3. **Ticket 2:** CNPG role/Database + SopsSecrets.
4. **Ticket 3:** Argo values. The k3d overlay for `app-vaultwarden*`
   must **not** land before ticket 1 (`createNamespace: "false"`).
5. **Ticket 4 (gate):** tested restore of the Vaultwarden DB and PVC
   (or accepted `pg_dump` CronJob). Not optional before prod.
6. the owner: add the first user to `vaultwarden-users` (email verified in
   Pocket ID), prepare the age-encrypted USB recovery pack, prod overlay
   later.
7. Do not `just destroy`, `k3d-down`, or delete Tailscale devices as
   part of this work.

k3d overlay on / prod-DR off is **lab policy** (ADR-026), not an owner
choice. S3 in v1 is **not available** on the official image (#7900).

### Rollback

This docs PR: revert the commit / close the PR; no cluster objects.

After implement tickets: disable the k3d overlay (`enabled: "false"`;
`preserveResourcesOnDeletion` keeps live objects). Then delete the
Argo apps if uninstall is explicit. TF flag off removes Ingress /
ConfigMap / OIDC Secret / namespace last. CNPG `Database` `ensure:
absent` is a separate, explicit step. Do not `helm uninstall` a
release Argo owns. Do not delete CNPG CRDs.

### Test plan (implement / k3d)

1. `helm lint` / `helm template` / kubeconform of the values file
   (requests **and** limits; `IP_HEADER`; signup flags).
2. First SSO login of a Pocket ID user with `email_verified=false`
   fails with the provider-verification message. First SSO login of a
   verified member of `vaultwarden-users` creates the vault user, and a
   Pocket ID user outside the group is rejected. The login page offers no
   password login (`SSO_ONLY=true`).
3. Two tailnet devices: Vaultwarden logs show distinct `100.x` client
   IPs (not one proxy 10.x bucket).
4. Browser `/notifications/hub` websocket through the Tailscale
   Ingress (101 Switching Protocols).
5. Restore drill: CNPG (or `pg_dump`) + PVC/`rsa_key.pem` before any
   prod overlay.

## Owner decisions (Q1–Q10, answered 2026-12-06)

The owner answered every question. Rows marked **differs** override the
first Recommendation draft (recommended default in brackets).

| Q | Question | Owner decision | vs. draft |
| --- | --- | --- | --- |
| 1 | Product | Vaultwarden 1.37.5 (D1) | same |
| 2 | Namespace | Dedicated `vaultwarden`. First answered `platform-apps`, then reverted so ADR-019 holds | same |
| 3 | Pocket ID OIDC in v1 | Yes | same |
| 4 | `SSO_ONLY` | **`true`** (no password break-glass) | **differs** [false] |
| 5 | Prod SMTP | Existing SMTP relay; credentials in a dedicated SopsSecret used only by Vaultwarden. k3d: Mailpit | **differs** [prod your call, none + one-shot signup] |
| 6 | Reloader | **Add** `vaultwarden` to Reloader namespaces | **differs** [not in v1] |
| 7 | First user | Not needed: SSO signups are open (Q9) | n/a |
| 8 | `/admin` persists `config.json` | No for settings Git owns | same |
| 9 | SSO self-registration | **`SSO_SIGNUPS_ALLOWED=true`**: every member of `vaultwarden-users` gets a vault | **differs** [false] |
| 10 | Offline recovery pack | Age-encrypted USB. Must hold SOPS age key, Tailscale OAuth, Pocket ID first admin, VW admin token plaintext, VW master password | no default |

Consequences of the overrides are in Consequences and failure modes 4 and 6.

Not questions (forced / already answered in source):

- **Storage:** PVC in v1. Official image has no `s3` feature (#7900).
- **Enablement:** k3d overlay on, prod/DR off (ADR-026). TF ticket
  before the overlay.
- **`email_verified`:** Pocket ID sends it; default is unverified;
  Vaultwarden rejects `false` even with
  `SSO_ALLOW_UNKNOWN_EMAIL_VERIFICATION`. Mark users verified in
  Pocket ID. Keep that flag false.

## Verification

Worker **homelab-sandbox-101** (`2cec80576e94`), cluster
**k3d-homelab-sandbox**, 2026-11-02. Helm v3.19.1, kubectl against
`k3d-homelab-sandbox`. kubeconform **v0.6.7** (downloaded to `/tmp`,
not a repo pin). Throwaway namespace **`vaultwarden-adr029-tmp` only**
(created and deleted). No `just provision`, no terraform plan/apply,
no Tailscale Ingress (no new Tailscale devices), no CRD installs, no
prod/DR. Parallel agent ns `adr028-ots` was not touched.

| # | Command / check | Host | Result | Date |
| --- | --- | --- | --- | --- |
| 1 | `curl` GitHub API `dani-garcia/vaultwarden/releases/latest`; wiki Home, SSO, HTTPS, admin; Bitwarden Helm README; Bitwarden Lite help | homelab-sandbox-101 | Latest **1.37.5** (2026-11-01). SSO since **1.35.0** stable. Master password still required. Official Helm **2.5.3** / app **2026.10.1**. Lite is Docker + installation ID. | 2026-11-02 |
| 2 | `docker pull ghcr.io/dani-garcia/vaultwarden:1.37.5-alpine` | homelab-sandbox-101 | Digest **`sha256:bbe684a02d6b0db54256ff88eac9754f4519284a7b26314afc241fd7d0918191`**. | 2026-11-02 |
| 3 | `helm search` / `helm pull` `bjw-s/app-template` **4.6.2**, `bitwarden/self-host` **2.5.3**, `guerzon/vaultwarden` **0.46.3** | homelab-sandbox-101 | 4.6.2 present (repo pin). guerzon appVersion **1.37.4**. | 2026-11-02 |
| 4 | `helm lint` app-template 4.6.2 with proposed values (PVC + `/alive` probes + `secretKeyRef` DSN) | homelab-sandbox-101 | **0 failed** (icon INFO only). | 2026-11-02 |
| 5 | `helm template` same values; kubeconform v0.6.7 `-kubernetes-version 1.32.5 -strict -summary` | homelab-sandbox-101 | Deployment + Service + PVC. Image `ghcr.io/dani-garcia/vaultwarden:1.37.5-alpine`. `automountServiceAccountToken: false`. **Valid: 3, Invalid: 0**. | 2026-11-02 |
| 6 | `helm template bitwarden/self-host --version 2.5.3` (dummy domain/SMTP/`local-path`) | homelab-sandbox-101 | **9 Deployments + 1 StatefulSet**, 10 Services, 6 PVCs, 5 Jobs. **Not installed.** | 2026-11-02 |
| 7 | k3d throwaway: ns `vaultwarden-adr029-tmp`; `postgres:16-alpine`; Secret DSN (redacted); `helm upgrade --install adr029-vw` app-template 4.6.2, emptyDir `/data`, `IfNotPresent`; `k3d image import` of both images | homelab-sandbox-101 | Postgres **1/1**. VW pod **1/1 Running**. Log: `Starting Vaultwarden` **Version 1.37.5**, `Rocket has launched from http://0.0.0.0:80`. `GET /alive` → RFC3339 timestamp. `psql \dt`: **29** tables including `users`, `ciphers`, `attachments`, `sends`, `emergency_access`, `sso_users`. | 2026-11-02 |
| 8 | From VW pod: `wget` Pocket ID `/.well-known/openid-configuration` via ClusterIP `platform-pocket-id.pocket-id.svc:1411` and via MagicDNS HTTPS `APP_URL` | homelab-sandbox-101 | Both **HTTP 200**. `issuer` = `https://pocket-id-homelab-sandbox-101.<tailnet>.ts.net`. `id_token_signing_alg_values_supported`: **RS256**. `code_challenge_methods_supported`: **S256**. `scopes_supported` includes `openid`, `email`, `offline_access`. | 2026-11-02 |
| 9 | Full SSO login (create Pocket ID client, `SSO_ENABLED=true`, browser/OIDC code exchange) | — | **NOT RUN** (would need a new OIDC client / TF apply / Tailscale Ingress). | 2026-11-02 |
| 10 | Shared CNPG `Database` CR `vaultwarden` | — | **NOT RUN** (would leave objects in `postgresql`; throwaway used its own Postgres). | 2026-11-02 |
| 11 | WebAuthn / HTTPS `DOMAIN` / Tailscale Ingress | — | **NOT RUN** (no Tailscale device created). | 2026-11-02 |
| 12 | Official-image S3 `s3://` against Garage | — | **NOT RUN** (feature not in official image; U3). | 2026-11-02 |
| 13 | CNPG backup restore of a Vaultwarden database; PVC restore | homelab-sandbox-101 (observation only) | **Observed:** live `kubectl get backup -A` (row 20): `Backup` CRs `postgresql-daily-20261026…`–`…20261102` all **failed** (`no backup section`). `lastScheduleTime` is not a successful backup. **NOT RUN:** the restore itself. | 2026-11-02 |
| 14 | `helm uninstall adr029-vw`; `kubectl delete ns vaultwarden-adr029-tmp` | homelab-sandbox-101 | Namespace **gone**. Pocket ID still Running. CNPG Databases unchanged (`atuin`/`coder`/`pocketid`). No `adr029` Helm leftovers. `adr028-ots` (other agent) left alone. | 2026-11-02 |
| 15 | `just destroy` / `k3d-down` / `terraform apply` prod or DR | — | **NOT RUN** (forbidden). | 2026-11-02 |
| 16 | `helm lint` / `template` / kubeconform v0.6.7 of app-template 4.6.2 values with `IP_HEADER=X-Forwarded-For`, `SSO_SIGNUPS_ALLOWED=false` (draft value; the owner later chose `true`), `SSO_ALLOW_UNKNOWN_EMAIL_VERIFICATION=false`, CPU limit 500m / memory 512Mi | homelab-sandbox-101 | lint 0 failed. Rendered Deployment env includes `IP_HEADER=X-Forwarded-For` and `SSO_SIGNUPS_ALLOWED`. kubeconform 1.32.5 `-strict`: **Valid: 3**. | 2026-11-02 |
| 17 | Two tailnet devices; logs show distinct `100.x` with `IP_HEADER=X-Forwarded-For` | — | **NOT RUN** (no Tailscale Ingress / devices). | 2026-11-02 |
| 18 | First SSO login of unverified Pocket ID user | — | **NOT RUN** (no OIDC client). Expected from source: reject `email_verified=false`. | 2026-11-02 |
| 19 | Websocket `/notifications/hub` through Tailscale Ingress | — | **NOT RUN**. | 2026-11-02 |
| 20 | Read Vaultwarden 1.37.5 `config.rs`/`identity.rs`/`auth.rs`; Pocket ID v2.15.0 `claims_service.go`/`user_service.go`; Tailscale `serve.go` `addProxyForwardedHeaders`; live `kubectl get backup -A` | homelab-sandbox-101 | Confirmed U2, U2b, F11/U11 and F3 as written above. | 2026-11-02 |
| 21 | Terraform plan/apply on a new k3d sandbox: namespace, `vaultwarden-public` (`SSO_AUTHORITY` = Pocket ID issuer), Tailscale Ingress, Pocket ID client + group, Secret `vaultwarden-oidc` (replaces rows 9–11, 19 `NOT RUN`) | homelab-sandbox-103 | **Plan `6 to add, 0 to change, 0 to destroy`**; applied. Proxy pod `ts-vaultwarden-*`, Let's Encrypt certificate, `GET /alive` **200** through the Tailscale Ingress; `/notifications/anonymous-hub` **101**; `/admin` disabled without `vaultwarden-admin`. | 2026-12-06 |
| 22 | Shared CNPG `Database` `vaultwarden` and role (row 10) | homelab-sandbox-103 | `Database.status.applied=true`; role `vaultwarden` listed as reconciled in `managedRolesStatus`; login with the role Secret returned `vaultwarden\|vaultwarden`. | 2026-12-06 |
| 23 | SSO matrix (rows 9, 18) | homelab-sandbox-103 | Verified member: token exchange 200, account created. Unverified e-mail: **400** "You need to verify your email with your provider". Non-member: Pocket ID "You are not allowed to access this service". Password grant: "SSO sign-in is required". | 2026-12-06 |
| 24 | Live CNPG backup state (F3; row 13 observation) | homelab-sandbox-103 | WAL archiving to Garage working (`ContinuousArchiving=True`); on-demand base backup **completed**. `argocd/postgresql/backup.yaml` names a non-existent cluster `postgresql-cluster`, so that Backup stays `pending` (not part of this change). | 2026-12-06 |
| 25 | Reloader on the workload; client IP in logs (row 17, one device) | homelab-sandbox-103 | A test key in `vaultwarden-public` rolled the pod (`last-reloaded-from` set); logs show the caller's `100.x` address. | 2026-12-06 |
| 26 | **Restore drill** (row 13): CNPG PITR + `/data` archive, database dropped and PVC wiped | homelab-sandbox-103 | **Passed**: see `docs/runbooks/vaultwarden.md` drill table. Findings: Argo reverts a disabled auto-sync and scale-down, so the runbook pauses `argocd-application-controller`; a hand-typed SSO identifier breaks the first-login master-password step. Attachments, Sends and an "after backup" item were deliberately not tested (owner decision). | 2026-12-06 |

## Follow-up implementation tickets

Each ticket is a later PR. This ADR does not add Argo apps or Terraform.

1. **`feat(vaultwarden): Terraform namespace, Tailscale Ingress, DOMAIN ConfigMap, OIDC client`**
   (must land before any k3d overlay; add `vaultwarden` to AGENTS.md
   TF-namespace exceptions).
2. **`feat(vaultwarden): CNPG role/Database + SopsSecrets (DSN, admin PHC, SMTP)`**
3. **`feat(vaultwarden): Argo app-template 4.6.2 values + k3d overlay`**
   (after ticket 1; include `IP_HEADER`, `SSO_ONLY`/signup flags, resource
   limits, ADR-015 Reloader annotations and `vaultwarden` in the Reloader
   namespaces).
4. **`docs(vaultwarden): tested restore (CNPG or pg_dump + PVC/rsa_key) and age-USB offline recovery pack`**
   — **rollout gate**, not optional before prod.
5. **Revisit Garage S3** only after official images include the `s3`
   feature ([#7900](https://github.com/dani-garcia/vaultwarden/discussions/7900)).
