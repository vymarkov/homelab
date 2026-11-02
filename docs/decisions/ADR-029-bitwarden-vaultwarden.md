# ADR-029: Deploy a Bitwarden-compatible password manager (Vaultwarden)

- Status: Proposed
- Date: 2026-11-02
- Deciders: Vitaly Markov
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
- Numbering: **ADR-027** is reserved by open PR #74 (`docs/adr-027-github-runners`).
  **ADR-028** is OneTimeSecret, written in parallel. This record is **ADR-029**.

## Recommendation

1. **Vaultwarden 1.37.5** (official image
   `ghcr.io/dani-garcia/vaultwarden:1.37.5-alpine`, digest
   `sha256:bbe684a02d6b0db54256ff88eac9754f4519284a7b26314afc241fd7d0918191`,
   verified 2026-11-02). Not official Bitwarden Standard Helm, not Bitwarden
   Lite, not Passbolt.
2. **Day-2 via Argo CD** ApplicationSet: `bjw-s` **app-template 4.6.2** (same
   chart as Pocket ID / Atuin). Overlay `enabled` on k3d first; prod/DR stay
   off until Vitaly flips them. Terraform owns namespace, Tailscale Ingress,
   public `DOMAIN` ConfigMap, and the Pocket ID OIDC client Secret.
3. **Database:** shared CNPG PostgreSQL (`Database` CR + managed role +
   SopsSecret DSN), not SQLite. Attachments / Sends / icon cache on a **PVC**
   (`ReadWriteOnce`, one replica, `Recreate`). Do **not** use Garage S3 in v1
   (official images are not built with the `s3` cargo feature).
4. **Auth:** Pocket ID OIDC **in v1**, `SSO_ENABLED=true`, **`SSO_ONLY=false`**.
   SSO does **not** replace the master password / KDF. Group
   `vaultwarden-users`, client `vaultwarden`, callback
   `{DOMAIN}/identity/connect/oidc-signin`. Wave **≥ 10**.
5. **Exposure:** Tailscale HTTPS only. `SIGNUPS_ALLOWED=false`. Admin token as
   Argon2id PHC in a SopsSecret. Recovery secrets for the cluster and IdP must
   **not** live only in this vault.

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
  `https://pocket-id-homelab-sandbox-101.tailc64409.ts.net`. Pod `1/1 Running`.
- **F3. CNPG.** Cluster `postgresql` Healthy. `Database` CRs: `atuin`,
  `coder`, `pocketid` (`applied: true`). Roles live in
  `argocd/platform/cnpg-cluster/values.yaml`. App DSNs are SopsSecrets
  (`secretKeyRef`), not Helm values. `ScheduledBackup/postgresql-daily`
  exists; `LAST BACKUP` on 2026-11-02 was **13h** before the probe. That
  backup covers PostgreSQL, not the Vaultwarden PVC.
- **F4. S3.** Garage (ADR-025) is the in-cluster S3 on k3d
  (`http://garage.garage.svc.cluster.local:3900`). Prod uses Hetzner Object
  Storage. Cross-namespace TCP 3900 from `platform-apps` is already allowed
  when NetworkPolicies are on. There is **no** Garage allow-from a
  `vaultwarden` namespace today.
- **F5. Shared namespaces (ADR-019).** `platform-apps` has no Secret
  isolation: any pod there can mount any Secret. A password manager’s DB
  URL, admin token, and OIDC client secret do not belong there. Reloader
  watches only `homepage` and `platform-apps` (ADR-015; ~3-namespace
  budget). Pocket ID and Atuin already use **dedicated** namespaces.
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
  default is off. Tables `sso_auth` / `sso_users` exist in 1.37.5 (seen on
  k3d). Pocket ID is not named on that wiki page; Keycloak / Authentik
  notes say add `offline_access` for refresh tokens.
- **U3. S3 file backend** was labelled experimental in **1.34.2** (compile
  with cargo feature `s3`, OpenDAL). Discussion #7900 (2026): official
  Dockerfiles still build with `--features ${DB}` only; `s3://` paths fail
  with “S3 support is not enabled.” No official `*-s3` tag as of 1.37.5.
  Building a custom image is custom glue. **v1 uses a PVC.**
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
| Enable per cluster | ApplicationSet merge + overlay `enabled` | Three rows (db / secrets / app) |
| Reloader | — | **Not** in v1 (dedicated ns) |
| Cluster recovery pack | — | Offline copy; not only in the vault |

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
   false until Vitaly. Wave: Database **4**, secrets **5**, app **10**.
   `createNamespace: "false"`.
2. Terraform `helm_release` of app-template or guerzon. Rejected for the
   workload (ADR-002/003/026): it is a day-2 app with a chart Argo already
   knows. Dual-owning with Argo is the failure mode AGENTS.md forbids.
3. guerzon chart 0.46.3 via ApplicationSet helm. Rejected: extra supply
   chain, image 1.37.4, not the repo’s app-template convention.
4. Vendor a local `helm/charts/vaultwarden`. Rejected: no templates of our
   own; app-template is enough (unlike Garage/Verdaccio).

### 3. Namespace

1. **Dedicated `vaultwarden`.** **Chosen.** Password-manager Secrets must
   not sit in `platform-apps`. No operator CRs with finalizers, so not an
   `*-system` operator ns. Terraform creates the namespace when the TF
   flag is on (Pocket ID / Coder pattern).
2. `platform-apps`. Rejected (ADR-019 Secret isolation).
3. Share `platform-system`. Rejected: that ns is for things other apps
   depend on, and it is still shared.

### 4. Database and files

1. **CNPG PostgreSQL + PVC for `/data` (minus SQLite).** **Chosen.**
   `DATABASE_URL=postgresql://…@postgresql-rw.postgresql.svc.cluster.local:5432/vaultwarden`
   (same host pin as Pocket ID). PVC `ReadWriteOnce` 2 Gi (raise in
   implement if needed), one replica, rolling strategy **Recreate**.
   CNPG logical backup (existing `postgresql-daily`) covers the SQL;
   PVC is **not** in that backup — Velero/volume snapshot is a follow-up.
2. SQLite on the PVC only. Rejected for prod-shaped k3d: this lab
   already standardised on CNPG; SQLite plus files on one disk is a
   worse restore story than SQL-in-CNPG + files-on-PVC.
3. Garage S3 for attachments. Rejected for v1 (U3). Revisit when
   upstream ships `s3` in the official image; then a `vaultwarden`
   bucket + TF Secret (Verdaccio pattern) is the native path.

### 5. Auth / Pocket ID

1. **OIDC in v1, `SSO_ONLY=false`.** **Chosen (pending Q3).** Login can
   use Pocket ID; unlocking the vault still needs the master password.
   IdP outage must not lock the vault. Do not set
   `SSO_ALLOW_UNKNOWN_EMAIL_VERIFICATION` unless Pocket ID omits
   `email_verified` (default false is safer). `SSO_SIGNUPS_MATCH_EMAIL`
   stays default true so an invited local user can be linked on first
   SSO login. `SSO_SCOPES=openid profile email offline_access`. PKCE on
   (Vaultwarden default and Pocket ID clients). `SSO_AUTHORITY` = Pocket
   ID `APP_URL` with **no** trailing path; it must match discovery
   `issuer` (on this sandbox that is the MagicDNS HTTPS URL, **not** the
   ClusterIP). Client via Layer 3; Secret `vaultwarden-oidc` in ns
   `vaultwarden` (Coder exception). Chart env `secretKeyRef`.
2. Defer OIDC. Viable: SSO does not replace KDF, so v1 could be
   email+master password only. Rejected as the default because every
   other human UI in this lab already uses Pocket ID groups, and SSO is
   stable since 1.35.0.
3. `SSO_ONLY=true`. Rejected: circularity with Pocket ID; break-glass
   local login must remain.

### 6. Exposure, admin, mail, Homepage

- Tailscale only; no public Ingress / Cloudflare.
- `SIGNUPS_ALLOWED=false`. First user: `/admin` invite (SMTP) or a
  **one-shot** `SIGNUPS_ALLOWED=true` that is turned off again (Q9).
- `ADMIN_TOKEN` Argon2id PHC in SopsSecret `vaultwarden-admin`. Do not
  persist admin-UI `config.json` overrides that fight Git (or accept
  that `/admin` writes become the source of truth — Q10).
- k3d SMTP: Mailpit (optional ConfigMap, same trick as Pocket ID). Prod
  SMTP is Vitaly’s (Q7).
- Homepage: add `homepage_annotations["vaultwarden"]` on the TF Ingress
  (group **Security**).

## Decision

Until Vitaly answers the open questions, implement PRs should follow the
Recommendation.

| # | Decision | v1 value |
| --- | --- | --- |
| D1 | Product | Vaultwarden 1.37.5-alpine, digest above |
| D2 | Chart | app-template 4.6.2; no guerzon, no official Bitwarden chart |
| D3 | GitOps | ApplicationSet rows `app-vaultwarden-database`, `app-vaultwarden-secrets`, `app-vaultwarden`; overlays `enabled` only |
| D4 | TF | `vaultwarden_enabled` default `false`; ns + Ingress + ConfigMap `vaultwarden-public` (`DOMAIN`); OIDC Secret when `pocketid_oidc_enabled`; wire `examples/complete` true; do not wire DR |
| D5 | Namespace | `vaultwarden` |
| D6 | DB | CNPG Database `vaultwarden`, owner `vaultwarden`, DSN SopsSecret |
| D7 | Files | PVC `/data`; no S3 |
| D8 | SSO | Pocket ID OIDC; `SSO_ONLY=false`; group `vaultwarden-users`; client `vaultwarden` |
| D9 | Network | Tailscale HTTPS; `SIGNUPS_ALLOWED=false`; no public |
| D10 | Admin | Argon2id `ADMIN_TOKEN` SopsSecret |
| D11 | Reloader | Do not add `vaultwarden` to Reloader in v1; bounce the Deployment on Secret change |
| D12 | Recovery | Offline recovery pack (see Consequences). Cluster/IdP break-glass **must not** exist only in this vault |
| D13 | Replicas | 1; `Recreate` because RWO PVC |

### Intended env (implement PR; not in this PR)

`DOMAIN` from ConfigMap; `DATABASE_URL` from SopsSecret; `ADMIN_TOKEN`
from SopsSecret; `SSO_*` from ConfigMap + OIDC Secret; `ROCKET_PORT=80`;
probes `GET /alive`; `automountServiceAccountToken: false`;
`enableServiceLinks: false` (chart default). Do not enable chart
ingress.

### Failure modes this ADR accepts as in-scope

1. **Bootstrap / recovery circularity.** Vaultwarden needs CNPG +
   Tailscale (+ Pocket ID for SSO). Pocket ID needs CNPG + Tailscale.
   Age key, Tailscale OAuth, Pocket ID first-admin passkey, VW admin
   token **plaintext**, and the VW **master password** stay in an
   **offline** pack (paper / existing password manager / encrypted USB),
   not only in this vault. After a cluster rebuild, restore CNPG first,
   then the PVC (or accept empty attachments), then Vaultwarden.
2. **Backups.** CNPG `ScheduledBackup` already runs on this sandbox
   (`postgresql-daily`, last backup 13h before the 2026-11-02 probe).
   That is SQL. Attachments on the PVC need a **tested** restore in an
   implement ticket (volume snapshot or documented “SQL-only is enough
   because attachments are rare”). Do not claim PVC backup exists today.
3. **Admin token.** Store the PHC in Git (Sops). The plaintext lives in
   the offline pack. Regenerating the PHC is `vaultwarden hash` (Bitwarden
   preset m=64 MiB, t=3, p=4) or `argon2 -id`.
4. **Signups.** Closed by default. Open registration on a Tailscale URL
   is still a footgun if a device is compromised.
5. **HTTPS / WebAuthn.** `DOMAIN=https://vaultwarden${ts_suffix}.{tailnet}.ts.net`.
   No HTTP `DOMAIN`. Do not use `ROCKET_TLS`.
6. **SSO does not unlock the vault.** A stolen OIDC session is not a
   stolen vault; a forgotten master password is still total loss.
7. **`config.json` override.** If someone saves `/admin`, Git env stops
   winning. Prefer not to use the admin UI for settings Git already sets.

## Consequences

### Positive

- Official mobile/desktop/browser apps point at a Tailscale HTTPS URL.
- Organisations, TOTP, Send, emergency access without a Bitwarden
  subscription.
- Fits CNPG, SOPS, Pocket ID, ApplicationSet overlays, Tailscale.
- One container, ~64 Mi request; throwaway k3d pod was Running in seconds.

### Negative / risks

- Unofficial server; report bugs to Vaultwarden, not Bitwarden. No
  vendor SOC2. Wiki lists community audits; this ADR did not re-read
  them.
- Missing vs official: passkey **login**, new-device verification,
  Secrets Manager, full Public API, some enterprise policies (U9).
- SSO still needs a master password — two secrets to remember, on
  purpose.
- PVC attachments are outside CNPG backup.
- Official image cannot use Garage. Custom image would be ours to
  rebuild on every 1.37.x security tag (1.37.5 itself is a security
  release).
- Reloader will not bounce this ns until ADR-015 grows another
  namespace.
- `SSO_AUTHORITY` must be the HTTPS issuer. Using the in-cluster
  ClusterIP as `SSO_AUTHORITY` will fail issuer matching (Evidence row
  8: ClusterIP discovery document still advertises the MagicDNS
  `issuer`).

### Rollout

1. This docs PR.
2. Implement: TF ns/Ingress/ConfigMap/OIDC + CNPG role/Database +
   SopsSecrets + Argo values + k3d overlay. k3d only.
3. Vitaly: first user, offline recovery pack, prod overlay later.
4. Do not `just destroy`, `k3d-down`, or delete Tailscale devices as
   part of this work.

## Open questions for Vitaly

1. **Confirm Vaultwarden (not Bitwarden Standard/Lite)?**  
   **Recommend:** yes, Vaultwarden 1.37.5 as in D1.
2. **Dedicated namespace `vaultwarden` vs `platform-apps`?**  
   **Recommend:** dedicated (`vaultwarden`).
3. **Pocket ID OIDC in v1 or defer?**  
   **Recommend:** v1, `SSO_ONLY=false` (D8). Defer only if you want a
   thinner first PR.
4. **`SSO_ONLY`?**  
   **Recommend:** false (break-glass password login).
5. **PVC vs wait for official S3 images?**  
   **Recommend:** PVC now; S3 only after upstream enables `s3` on the
   published image.
6. **k3d overlay on in the implement PR, prod/DR off?**  
   **Recommend:** yes (lab rule).
7. **Prod SMTP for invites / email 2FA?**  
   **Recommend:** k3d Mailpit; prod SMTP is your call (existing mail
   or none + one-shot signup).
8. **Add `vaultwarden` to Reloader `namespaces`?**  
   **Recommend:** not in v1 (ADR-015 budget). Bounce on Secret change.
9. **First user: `/admin` invite vs temporary `SIGNUPS_ALLOWED`?**  
   **Recommend:** one-shot signup on k3d if Mailpit invite is painful;
   then false. Prod: invite only once SMTP exists.
10. **Allow `/admin` UI to persist `config.json`?**  
    **Recommend:** no for settings Git owns (`DOMAIN`, SSO, signups).
    Use `/admin` for user invites and diagnostics.
11. **Does Pocket ID emit `email_verified`?**  
    **Recommend:** keep `SSO_ALLOW_UNKNOWN_EMAIL_VERIFICATION=false`;
    flip only if first SSO login fails on unverified email. **NOT RUN**
    here (no OIDC client was created).
12. **Where does the offline recovery pack live?**  
    **Recommend:** you choose (existing cloud Bitwarden, paper, age
    encrypted USB). It must include: SOPS age key, Tailscale OAuth,
    Pocket ID first admin, VW admin token plaintext, VW master
    password. **Do not** put that pack only inside this new vault.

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
| 7 | k3d throwaway: ns `vaultwarden-adr029-tmp`; `postgres:16-alpine`; Secret DSN (redacted); `helm upgrade --install adr029-vw` app-template 4.6.2, emptyDir `/data`, `IfNotPresent`; `k3d image import` of both images | k3d-homelab-sandbox | Postgres **1/1**. VW pod **1/1 Running**. Log: `Starting Vaultwarden` **Version 1.37.5**, `Rocket has launched from http://0.0.0.0:80`. `GET /alive` → RFC3339 timestamp. `psql \dt`: **29** tables including `users`, `ciphers`, `attachments`, `sends`, `emergency_access`, `sso_users`. | 2026-11-02 |
| 8 | From VW pod: `wget` Pocket ID `/.well-known/openid-configuration` via ClusterIP `platform-pocket-id.pocket-id.svc:1411` and via MagicDNS HTTPS `APP_URL` | k3d-homelab-sandbox | Both **HTTP 200**. `issuer` = `https://pocket-id-homelab-sandbox-101.tailc64409.ts.net`. `id_token_signing_alg_values_supported`: **RS256**. `code_challenge_methods_supported`: **S256**. `scopes_supported` includes `openid`, `email`, `offline_access`. | 2026-11-02 |
| 9 | Full SSO login (create Pocket ID client, `SSO_ENABLED=true`, browser/OIDC code exchange) | — | **NOT RUN** (would need a new OIDC client / TF apply / Tailscale Ingress). | 2026-11-02 |
| 10 | Shared CNPG `Database` CR `vaultwarden` | — | **NOT RUN** (would leave objects in `postgresql`; throwaway used its own Postgres). | 2026-11-02 |
| 11 | WebAuthn / HTTPS `DOMAIN` / Tailscale Ingress | — | **NOT RUN** (no Tailscale device created). | 2026-11-02 |
| 12 | Official-image S3 `s3://` against Garage | — | **NOT RUN** (feature not in official image; U3). | 2026-11-02 |
| 13 | CNPG backup restore of a Vaultwarden database; PVC restore | — | **NOT RUN**. `ScheduledBackup/postgresql-daily` **exists**, last backup 13h before probe. | 2026-11-02 |
| 14 | `helm uninstall adr029-vw`; `kubectl delete ns vaultwarden-adr029-tmp` | k3d-homelab-sandbox | Namespace **gone**. Pocket ID still Running. CNPG Databases unchanged (`atuin`/`coder`/`pocketid`). No `adr029` Helm leftovers. `adr028-ots` (other agent) left alone. | 2026-11-02 |
| 15 | `just destroy` / `k3d-down` / `terraform apply` prod or DR | — | **NOT RUN** (forbidden). | 2026-11-02 |

## Follow-up implementation tickets

Each ticket is a later PR. This ADR does not add Argo apps or Terraform.

1. **`feat(vaultwarden): Terraform namespace, Tailscale Ingress, DOMAIN ConfigMap, OIDC client`**
2. **`feat(vaultwarden): CNPG role/Database + SopsSecrets (DSN, admin PHC)`**
3. **`feat(vaultwarden): Argo app-template 4.6.2 values + k3d overlay`**
4. **`docs(vaultwarden): restore runbook (CNPG + PVC) and offline recovery pack`**
5. **Revisit Garage S3** only after official images include the `s3` feature.
