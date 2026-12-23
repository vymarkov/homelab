# Pocket ID (lab OIDC IdP)

See [ADR-006](decisions/ADR-006-pocket-id-oidc-deploy-order.md). Pocket ID
workload is Argo CD (`platform-pocket-id`) on shared CNPG PostgreSQL.
**APP_URL** and Tailscale Ingress are Terraform-owned (per-env MagicDNS).

## Packaging

| Piece | Location |
| --- | --- |
| Namespace + ConfigMap `pocket-id-public` + Ingress + `STATIC_API_KEY` Secret | `terraform/pocket-id.tf` (when `argocd_enabled`) |
| OIDC clients (Immich, Coder, Argo CD, Homepage, Backstage) via pocket-id/pocketid | `terraform/pocketid-oidc.tf` (when `pocketid_oidc_enabled`) |
| Database CR + role `SopsSecret` | `argocd/pocket-id/` |
| CNPG managed role | `argocd/platform/cnpg-cluster/values.yaml` (`pocketid`) |
| App secrets (`DB_CONNECTION_STRING`, `ENCRYPTION_KEY`) | `argocd/apps/pocket-id/secrets/` |
| Helm values (app-template; no chart ingress) | `argocd/apps/pocket-id/values.yaml` |
| Toggles | `argocd/config/features.yaml` |

Image pin: `ghcr.io/pocket-id/pocket-id:v3.3.0` with its digest (ADR-055;
upgrading an existing deployment from v2:
[rollout plan](rollouts/ADR-055-pocket-id-v3-upgrade.md)). Chart: bjw-s
`app-template` `4.6.2`.

`APP_URL` formula (same as Argo CD / Atuin TF):

`https://pocket-id${ts_suffix}.{tailnet_network_name}.ts.net`

(`ts_suffix` is empty for `env=prod`, otherwise `-{env}`.) Read it from
ConfigMap `pocket-id-public` or Terraform output `pocket_id_app_url`. Do **not**
hardcode the URL in Helm values.

## Enable order (hard gates)

ApplicationSet **does not** wait for another Application to become Healthy.
Flip toggles in this order only after each step is ready:

1. Generate a UUID for Pocket ID `STATIC_API_KEY` and put it in `.env` **before**
   plan (mise loads `.env` through `[env]`):

   ```bash
   # e.g. uuidgen   or:  python3 -c 'import uuid; print(uuid.uuid4())'
   TF_VAR_pocketid_api_token=<uuid>
   # optional same value for tools that read the provider env name:
   POCKETID_API_TOKEN=<uuid>
   ```

2. `terraform apply` with `argocd_enabled` so ConfigMap + Ingress + Secret
   `pocket-id-static-api` (`STATIC_API_KEY` from that UUID) exist; CNPG Healthy;
   `sops-secrets-operator` can decrypt.
3. Set `platform-pocket-id-database` → `enabled: "true"` / `autoSync: "true"`
   (wave **4**). Wait until `Database/pocketid` shows `applied: true` and role
   secret `postgresql-pocketid-role` exists.
4. The `pocket-id` SopsSecrets sync inside the `platform-pocket-id` Application
   (`secretsPath: argocd/apps/pocket-id/secrets`, #119; no separate
   `platform-pocket-id-secrets` row). Confirm Secrets `pocket-id-db` and
   `pocket-id-encryption` in namespace `pocket-id` once step 5 enables it.
5. Set `platform-pocket-id` → `enabled: "true"` / `autoSync: "true"`. Pod must
   mount `APP_URL` from ConfigMap `pocket-id-public` and `STATIC_API_KEY` from
   Secret `pocket-id-static-api`.
6. Open `{APP_URL}/setup` once; create the first **human** admin (passkey).
   Layer 3 Terraform uses the same UUID (no UI API token).
7. **Layer 3 — OIDC clients in Terraform** (see below), then wire each
   consumer. Immich: paste outputs into admin OAuth UI. Coder: TF seeds
   `Secret/coder-oidc` on the cluster (no Git SopsSecret for OIDC). Other
   day-2 secrets stay encrypted `SopsSecret`s (ADR-005) where applicable.

## Layer 3: pocket-id/pocketid in `terraform/`

OIDC clients are managed in the main `terraform/` root
([`terraform/pocketid-oidc.tf`](../terraform/pocketid-oidc.tf)), gated by
`pocketid_oidc_enabled` (default `false`). Provider `base_url` is
`local.pocket_id_app_url` (same MagicDNS as the ConfigMap). Provider
`api_token` and Secret `pocket-id-static-api` / `STATIC_API_KEY` both use
`var.pocketid_api_token` (from `TF_VAR_pocketid_api_token` / `.env`) — an
operator-generated **UUID set before plan**, not `random_password` and not a
SopsSecret (ADR-005 exception — see ADR-006).

Provider: [pocket-id/pocketid](https://registry.terraform.io/providers/pocket-id/pocketid)
`~> 3.1` on the public registry (official provider; 3.x works with Pocket ID
v3 only, 2.x with v2 only — [ADR-055](decisions/ADR-055-pocket-id-v3-upgrade.md)).
Resource names (`pocketid_client`, `pocketid_group`) are unchanged. An existing
state that used `trozz/pocketid` needs one `terraform state replace-provider`
in a fixed order around the Pocket ID upgrade: follow the
[rollout plan](rollouts/ADR-055-pocket-id-v3-upgrade.md). No filesystem mirror
/ `TF_CLI_CONFIG_FILE` required.

1. Confirm `TF_VAR_pocketid_api_token` is set (UUID) and IdP is Healthy with
   Secret `pocket-id-static-api` mounted.
2. Set `pocketid_oidc_enabled = true`. Adjust `pocketid_coder_callback_urls`
   if hosts differ from defaults.
   On Pocket ID v2 the first successful `STATIC_API_KEY` auth creates a
   fixed-ID admin user; parallel first-time creates race and return HTTP 401.
   v3 has no such race (ADR-055); the seed group stays until ADR-037. Terraform seeds via
   `pocketid_group.immich_users` (`depends_on` on other groups). DR wrappers
   keep `pocketid_oidc_enabled = false`, so the offline harness never reaches
   the IdP API.
3. Plan/apply from the deployment root (private `homelab-infra` repo):

   ```bash
   mise exec -- terraform -chdir=<deployment-root> plan
   # review, then apply
   ```

4. **Immich:** not managed by this module (ADR-034). A `removed` block with
   `destroy = false` dropped `pocketid_client.immich` from state and left the
   live client in Pocket ID; the consumer manages it (or deletes it by hand).
   Group **immich-users** is still created here.
5. **Coder:** with `coder_enabled=true`, the same apply creates group
   **coder-users**, client **coder**, and cluster `Secret/coder-oidc`
   (TF-managed — do not commit OIDC secrets to a SopsSecret). Add users to
   **coder-users**. Prefer signup tokens for new humans.
6. **Argo CD:** with `argocd_enabled=true`, the same apply creates group
   **argocd-admins** and client **argocd** (PKCE, confidential). The client
   secret is written into the Argo CD Helm release as
   `oidc.pocketid.clientSecret` (no output to paste, no Git SopsSecret).
   Add the human user to **argocd-admins**. Login callback is
   `{argocd URL}/auth/callback` (`local.argocd_url` in Terraform). CLI
   callback is `http://localhost:8085/auth/callback`. Issuer is
   `pocket_id_app_url`. Logout returns to the Argo CD URL.
7. **Homepage:** the same apply creates group **homepage-users**, client
   **homepage**, and cluster `Secret/homepage-oidc` (TF-managed — do not
   commit the OIDC client secret to a SopsSecret). Callback is
   `{homepage URL}/api/auth/callback/homepage-oidc` (`local.homepage_url` in
   Terraform). Add the human user to **homepage-users**. Homepage does not
   filter claims; a user outside the group is denied by Pocket ID. Homepage
   namespace / Ingress / `app-homepage` are always deployed; this apply only
   adds login. Reloader (ADR-015) restarts the Homepage pod when
   `homepage-oidc` appears.
8. **Backstage (ADR-018):** with `backstage_enabled=true`, the same apply
   creates group **backstage-users**, client **backstage** (PKCE,
   confidential) and cluster `Secret/backstage-oidc` in the shared namespace
   `platform-apps` (TF-managed, ADR-019). Callback is
   `{backstage URL}/api/auth/oidc/handler/frame` (`local.backstage_url`).
   Add the human user to **backstage-users** and mark the email
   **verified**: Backstage drops the email unless `email_verified` is true,
   and its resolver matches that email to a catalog `User` entity.

9. **Vaultwarden (ADR-041):** with `vaultwarden_enabled=true` (and
   `argocd_enabled`), the same apply creates group **vaultwarden-users**,
   client **vaultwarden** (PKCE, confidential, group-restricted) and cluster
   `Secret/vaultwarden-oidc` in namespace `vaultwarden` (TF-managed, no Git
   SopsSecret). Callback is `{vaultwarden URL}/identity/connect/oidc-signin`
   (`local.vaultwarden_url`). Add the human user to **vaultwarden-users** and
   mark the email **verified**: Vaultwarden rejects a login whose
   `email_verified` is not true (`SSO_ALLOW_UNKNOWN_EMAIL_VERIFICATION=false`).
   Password login is off (`SSO_ONLY=true`); the first SSO login creates the
   account and the user sets the master password in the Bitwarden client.

10. **Forgejo (ADR-043):** with `forgejo_enabled=true` (and `argocd_enabled`), the
    same apply creates group **forgejo-users**, client **forgejo** (confidential,
    group-restricted) and `Secret/forgejo-oidc` (keys `key`, `secret`) in
    `platform-apps` (TF-managed, no Git SopsSecret). Callback is
    `{forgejo URL}/user/oauth2/pocket-id/callback` (`local.forgejo_url`); the
    Forgejo auth source is named `pocket-id`, so renaming it breaks logins. Add
    the human user to **forgejo-users**; the first login auto-registers the
    account. Local registration is closed.

11. **LiteLLM (ADR-047):** with `litellm_enabled=true` (and `argocd_enabled`), the
    same apply creates group **litellm-admins**, client **litellm** (confidential,
    group-restricted) and `Secret/litellm-oidc` (keys `client_id`,
    `client_secret`) in `platform-apps` (TF-managed, no Git SopsSecret). The pod
    stays in `CreateContainerConfigError` until that Secret exists, so enable
    `pocketid_oidc_enabled`. Callback is `{litellm URL}/sso/callback`
    (`local.litellm_url`, equal to `PROXY_BASE_URL`). Only members of
    **litellm-admins** can sign in (up to 5 users without a LiteLLM licence); the
    proxy admin is the Pocket ID `sub` in `PROXY_ADMIN_ID` (Secret `litellm`).

Rotate `STATIC_API_KEY`: put a new UUID in `.env` → `terraform apply` → restart
the Pocket ID pod.

**Import note:** If a Pocket ID client for Immich, Coder, or Argo CD already
exists, delete it in the Pocket ID UI, then apply so Terraform creates it and
receives a `client_secret`. Import does not return `client_secret`, and the
Helm release rejects an empty client secret (Argo CD login breaks). Do not
`terraform import` `argocd`, `coder`, `homepage`, or `backstage`.

**Provider migration:** If state still references
`registry.terraform.io/irashack/pocketid` (temporary fork), run:

```bash
mise exec -- terraform -chdir=terraform state replace-provider \
  registry.terraform.io/irashack/pocketid \
  registry.terraform.io/trozz/pocketid
```

then `terraform init -upgrade` (no secret rotation expected). This note is for
the old `irashack` fork on provider 2.x; for v2 → v3 use the ADR-055 rollout
plan, which targets `pocket-id/pocketid`.

Leave `pocketid_oidc_enabled = false` on DR/dev wrappers unless that
environment has a reachable IdP.

## Issuer / discovery

- Issuer / `APP_URL`: Terraform output `pocket_id_app_url` (or
  `kubectl -n pocket-id get cm pocket-id-public -o jsonpath='{.data.APP_URL}'`)
- Discovery: `{APP_URL}/.well-known/openid-configuration`

Callback URLs on each Pocket ID client must match the consumer’s URL exactly
(scheme, host, port, path).

In-cluster consumers (e.g. Coder) need MagicDNS hairpin so pods can reach that
HTTPS discovery URL — see [coder-platform.md](coder-platform.md) (DNSConfig +
Talos CoreDNS `ts.net` stub + Ingress
`experimental-forward-cluster-traffic-via-ingress`). Do not point OIDC issuer at
the Pocket ID ClusterIP Service URL.

## One-off DB URI / encryption key

Secrets are age-encrypted. Edit with:

```bash
sops argocd/apps/pocket-id/secrets/sopssecret-pocket-id-db.enc.yaml
sops argocd/apps/pocket-id/secrets/sopssecret-pocket-id-encryption.enc.yaml
sops argocd/pocket-id/sopssecret-postgresql-pocketid-role.enc.yaml
```

DSN host pin: `postgresql-rw.postgresql.svc.cluster.local:5432`, database and
user `pocketid`. Generate a new encryption key with
`openssl rand -base64 32` if rotating (breaks existing encrypted IdP data).

## Out of scope here

First consumer wiring beyond Coder — Linkding / Immich OIDC (ADR-006). Coder
OIDC consumer packaging: [coder-platform.md](coder-platform.md) (ADR-007).
