# Pocket ID (lab OIDC IdP)

See [ADR-006](decisions/ADR-006-pocket-id-oidc-deploy-order.md). Pocket ID
workload is Argo CD (`platform-pocket-id`) on shared CNPG PostgreSQL.
**APP_URL** and Tailscale Ingress are Terraform-owned (per-env MagicDNS).

## Packaging

| Piece | Location |
| --- | --- |
| Namespace + ConfigMap `pocket-id-public` + Ingress + `STATIC_API_KEY` Secret | `terraform/pocket-id.tf` (when `argocd_enabled`) |
| OIDC clients and groups as pocket-id-operator CRs (ADR-037) | each app's own values (Coder, Backstage, Forgejo, OneTimeSecret, Vaultwarden, Jellyfin, T3 relay), LiteLLM's wrapper chart `helm/charts/litellm` (upstream litellm-helm vendored as its child; the official chart cannot template CRs) and the hermes-roster ApplicationSet's `templatePatch` (the roster already interpolates the cluster URL); `helm/charts/pocket-id-clients` (Argo row `platform-pocket-id-clients`) keeps the instance, Argo CD and Homepage; operator `argocd/platform/pocket-id-operator` (row `platform-pocket-id-operator`); always on (ADR-037) |
| `removed` blocks that make Terraform forget the old Layer 3 objects | `terraform/pocketid-oidc.tf` |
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
   The operator uses the same UUID (`STATIC_API_KEY`; no UI API token).
7. **OIDC clients through pocket-id-operator** (see below). The consumers read
   the Secrets the operator writes; other day-2 secrets stay encrypted
   `SopsSecret`s (ADR-005) where applicable.

## OIDC clients: pocket-id-operator (ADR-037)

Clients and groups are Kubernetes CRs, not Terraform resources. Terraform no
longer has a Pocket ID provider or client secrets in its state.

| Piece | What it does |
| --- | --- |
| Always on with Argo CD | No switch: both Argo rows below are on in `features.yaml` and Argo CD SSO is configured (owner decision 2026-12-24: Pocket ID is part of the platform). The `disaster-recovery-test` profile turns Pocket ID and both rows off. |
| `platform-pocket-id-operator` | pocket-id-operator chart `1.2.0` (image pinned by digest in the chart) in `pocket-id-operator-system`. Needs Pocket ID `>=v3.0.0 <v4.0.0`. |
| App rows | Coder, Backstage, Forgejo, OneTimeSecret, Vaultwarden, Jellyfin and T3 relay carry their own `PocketIDUserGroup` and `PocketIDOIDCClient` in their values, in their own namespace; they come and go with the app. Their rows set `waitForCrds` (and `clusterParams` / `pocketIdClient` for `global.*` and the adoption switch). |
| `platform-pocket-id-clients` | Local chart [`helm/charts/pocket-id-clients`](../helm/charts/pocket-id-clients): the `PocketIDInstance` (`spec.external`, API key `pocket-id-static-api`) and the group + client of the apps whose chart cannot carry them: Argo CD (Terraform release) and Homepage (kustomize manifests, no templating). Hermes lives in the hermes-roster ApplicationSet's `templatePatch`, LiteLLM in the wrapper chart `helm/charts/litellm`. Groups in `pocket-id`, clients in the app's namespace. Terraform lists them (`local.pocketid_clients`, each app's own `var.<app>_enabled`, issue #109). |
| `pocketid_adopt_existing_secrets` | Default `false`. `true` only while adopting clients an older module created: every client CR gets `storeClientSecret: false` ([rollout plan](rollouts/ADR-037-pocket-id-operator.md), step 5). |

Client ids, group names, Secret names and keys are the ones Layer 3 used
(`coder`, `argocd`, `homepage`, `backstage`, `onetimesecret`, `vaultwarden`,
`forgejo`, `litellm`, `hermes`, `t3-code`), so consumers did not change. Each
confidential client has Secret `<app>-oidc` in its consumer namespace; Argo CD
reads `argocd-oidc` itself (`$argocd-oidc:client_secret`, label
`app.kubernetes.io/part-of: argocd`). Hermes and T3 Code are public clients
and have no Secret. Callback URLs are built from `global.baseDomain` and
`global.tsSuffix`, as Terraform builds its hostnames.

| Client id | Group | Callback path on the app host (plus extras) | Secret (keys) |
| --- | --- | --- | --- |
| `coder` | `coder-users` | `/api/v2/users/oidc/callback` | `coder-oidc` (`client_id`, `client_secret`) |
| `argocd` | `argocd-admins` | `/auth/callback`, `http://localhost:8085/auth/callback`; logout: the Argo CD URL | `argocd-oidc` |
| `homepage` | `homepage-users` | `/api/auth/callback/homepage-oidc` | `homepage-oidc` |
| `backstage` | `backstage-users` | `/api/auth/oidc/handler/frame` | `backstage-oidc` |
| `onetimesecret` | `onetimesecret-users` | `/oauth2/callback` | `onetimesecret-oidc` |
| `vaultwarden` | `vaultwarden-users` | `/identity/connect/oidc-signin` | `vaultwarden-oidc` |
| `jellyfin` | `jellyfin-users` | `/sso/OID/redirect/pocket-id`, `/sso/OID/r/pocket-id` | `jellyfin-oidc` |
| `forgejo` (no PKCE) | `forgejo-users` | `/user/oauth2/pocket-id/callback` | `forgejo-oidc` (`key`, `secret`) |
| `litellm` (no PKCE) | `litellm-admins` | `/sso/callback` | `litellm-oidc` |
| `hermes` (public) | `hermes-users` | `/auth/callback` | none |
| `t3-code` (public) | `t3-relay-users` | `t3code://app/oidc/callback`, `http://127.0.0.1:34338/callback`, `t3code://oidc` | none |

**Membership is managed in the Pocket ID UI.** `spec.users` is unset, so the
operator never touches a group's members. Add the human user to the group of
each app (`coder-users`, `argocd-admins`, `homepage-users`, `backstage-users`,
`onetimesecret-users`, `vaultwarden-users`, `jellyfin-users`, `forgejo-users`, `litellm-admins`,
`hermes-users`, `t3-relay-users`). A user outside the group is refused by
Pocket ID. Per-app notes:

- **Backstage:** mark the user's email **verified**; Backstage drops the email
  unless `email_verified` is true and matches a catalog `User`.
- **Vaultwarden:** `SSO_ONLY=true`, so membership of `vaultwarden-users` is the
  only signup gate: keep it small and mark the email **verified**.
- **Jellyfin:** membership of `jellyfin-users` decides who may sign in;
  administrators are chosen in Jellyfin. A new account sees no libraries until an
  administrator grants them. `jf-admin` is the local break-glass administrator:
  no Pocket ID user may have that name.
- **Forgejo:** the auth source is named `pocket-id`; renaming it breaks the
  callback URL and existing logins. Membership of `forgejo-users` is the only
  signup gate.
- **LiteLLM:** only members of `litellm-admins` can sign in; the proxy admin is
  the Pocket ID `sub` in `PROXY_ADMIN_ID` (Secret `litellm`).
- **Argo CD:** the CLI callback is `http://localhost:8085/auth/callback`
  (loopback, allowed by Pocket ID v3). If `argocd-oidc` is missing, Argo CD logs
  a warning and SSO fails; the local `admin` login (ADR-012) stays.

**Order and timing.** Applying a CR only stores desired state. A client waits for
its group CR; Pocket ID creates it without groups first and the operator then
attaches the group, writes the Secret and sets the client `Ready`. A confidential
consumer with a required `secretKeyRef` waits (`CreateContainerConfigError`) until
its Secret exists. Public clients (Hermes, T3 Code) can fail closed for a few
seconds on a new cluster. Read readiness from the CR, not from Argo CD:

```bash
kubectl get pocketidoidcclients -A      # READY column
kubectl get pocketidusergroups -n pocket-id
```

**Delete and prune safety.** Every CR carries
`argocd.argoproj.io/sync-options: Prune=false,Delete=false`: removing a CR from Git
does not delete the Pocket ID client. A `kubectl delete` of a CR, or a namespace
delete, does run the operator finalizer and deletes the client or group in Pocket
ID. To leave clients in place while removing the operator, delete the
`PocketIDInstance` first (finalizers then release without calling the IdP).

**Operator down:** existing clients and logins keep working; changes stop. **IdP
down:** CRs go not Ready and deletions wait.

**Client secrets** are rotated by hand only (`clientSecretRotation` stays off; the
operator's manual trigger is the annotation `pocketid.internal/regenerate-client-secret=true`
on the client CR, read its release notes before use). A
generated secret that is missing or unrecognised is regenerated by the operator;
that is recovery, not rotation, and every confidential consumer restarts (Reloader)
and signs in with the new value.

**Existing deployments** (clients created by the old Terraform Layer 3) follow
[the rollout plan](rollouts/ADR-037-pocket-id-operator.md): same client ids, no
new secrets, labels on the existing Secrets first.

Rotate `STATIC_API_KEY`: put a new UUID in `.env` → `terraform apply` → restart
the Pocket ID pod. The operator re-reads the Secret on its resync (`resyncInterval`,
10 minutes by default).

**Immich** is not managed by this module (ADR-034). The `removed` block for
`pocketid_client.immich` left the live client in Pocket ID; the consumer manages it
(or deletes it by hand) and, if it wants the operator, writes its own CR with
`spec.clientSecretRef` pointing at its ESO Secret. Group **immich-users** stays in
Pocket ID untouched.

A cluster without Pocket ID (the `disaster-recovery-test` profile) keeps both
operator rows off in its overlay; Argo CD then shows an SSO button that fails and the
local `admin` login stays.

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
