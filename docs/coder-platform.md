# Coder (self-hosted workspaces)

See [ADR-007](decisions/ADR-007-coder-platform-k8s.md). Coder server Helm is
Argo CD (`platform-coder`) on shared CNPG PostgreSQL. **ACCESS_URL**, OIDC
issuer, and Tailscale Ingress are Terraform-owned (`coder_enabled`).

## Packaging

| Piece | Location |
| --- | --- |
| Namespace + ConfigMap `coder-public` + Ingress | `terraform/coder.tf` (`coder_enabled`) |
| Database CR + role `SopsSecret` | `argocd/coder/` |
| CNPG managed role | `argocd/platform/cnpg-cluster/values.yaml` (`coder`) |
| App secrets (DB URL, OIDC client) | `argocd/apps/coder/secrets/` |
| Helm values | `argocd/apps/coder/values.yaml` |
| Toggles | `argocd/config/features.yaml` |

Chart: `https://helm.coder.com/v2` `coder` (pin in `features.yaml`). UI login
is Pocket ID OIDC only (`CODER_DISABLE_PASSWORD_AUTH=true`, no GitHub UI
login). External auth / private `git clone` is still out of scope.

`CODER_ACCESS_URL` formula (same as Argo CD / Pocket ID TF):

`https://coder${ts_suffix}.{tailnet_network_name}.ts.net`

OIDC redirect URI:

`{CODER_ACCESS_URL}/api/v2/users/oidc/callback`

Issuer: Pocket ID `APP_URL` (also written to ConfigMap as
`CODER_OIDC_ISSUER_URL`).

## Enable order

1. `terraform apply` with `coder_enabled=true` so ConfigMap + Ingress exist.
2. Enable `platform-coder-database` (wave **4**); wait until `Database/coder`
   is `applied: true` and secret `postgresql-coder-role` exists.
3. Enable `platform-coder-secrets` (wave **5**); confirm Secrets `coder-db-url`
   and `coder-oidc` in namespace `coder`.
4. Register Pocket ID OIDC client (callbacks above); store id/secret in the
   `coder-oidc` `SopsSecret`.
5. Enable `platform-coder` (wave **10**).

## Out of scope here

Coder external auth (GitHub App / user OAuth), interim PAT, first template /
quotas / wildcard workspace DNS.
