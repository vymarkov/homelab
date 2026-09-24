# Pocket ID (lab OIDC IdP)

See [ADR-006](decisions/ADR-006-pocket-id-oidc-deploy-order.md). Pocket ID
workload is Argo CD (`platform-pocket-id`) on shared CNPG PostgreSQL.
**APP_URL** and Tailscale Ingress are Terraform-owned (per-env MagicDNS).

## Packaging

| Piece | Location |
| --- | --- |
| Namespace + ConfigMap `pocket-id-public` + Ingress | `terraform/pocket-id.tf` (when `argocd_enabled`) |
| Database CR + role `SopsSecret` | `argocd/pocket-id/` |
| CNPG managed role | `argocd/platform/cnpg-cluster/values.yaml` (`pocketid`) |
| App secrets | `argocd/apps/pocket-id/secrets/` |
| Helm values (app-template; no chart ingress) | `argocd/apps/pocket-id/values.yaml` |
| Toggles | `argocd/config/features.yaml` |

Image pin: `ghcr.io/pocket-id/pocket-id:v2.15.0`. Chart: bjw-s `app-template`
`4.6.2`.

`APP_URL` formula (same as Argo CD / Atuin TF):

`https://pocket-id${ts_suffix}.{tailnet_network_name}.ts.net`

(`ts_suffix` is empty for `env=prod`, otherwise `-{env}`.) Read it from
ConfigMap `pocket-id-public` or Terraform output `pocket_id_app_url`. Do **not**
hardcode the URL in Helm values.

## Enable order (hard gates)

ApplicationSet **does not** wait for another Application to become Healthy.
Flip toggles in this order only after each step is ready:

1. `terraform apply` with `argocd_enabled` so ConfigMap + Ingress exist; CNPG
   Healthy; `sops-secrets-operator` can decrypt.
2. Set `platform-pocket-id-database` → `enabled: "true"` / `autoSync: "true"`
   (wave **4**). Wait until `Database/pocketid` shows `applied: true` and role
   secret `postgresql-pocketid-role` exists.
3. Set `platform-pocket-id-secrets` → enabled (wave **5**). Confirm Secrets
   `pocket-id-db` and `pocket-id-encryption` in namespace `pocket-id`.
4. Set `platform-pocket-id` → `enabled: "true"` / `autoSync: "true"`. Pod must
   mount `APP_URL` from ConfigMap `pocket-id-public`.
5. Open `{APP_URL}/setup` once; create the first admin (passkey). Store an API
   token offline if you will use Layer 3 Terraform later.
6. **Only then** enable OIDC consumers (wave ≥ 10) with client id/secret in
   encrypted `SopsSecret`s.

## Issuer / discovery

- Issuer / `APP_URL`: Terraform output `pocket_id_app_url` (or
  `kubectl -n pocket-id get cm pocket-id-public -o jsonpath='{.data.APP_URL}'`)
- Discovery: `{APP_URL}/.well-known/openid-configuration`

Register each consumer’s **HTTPS** redirect URI exactly in the Pocket ID admin
UI (or via API after `/setup`).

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
