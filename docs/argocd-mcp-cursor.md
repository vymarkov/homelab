# Argo CD MCP for Cursor

Connect Cursor Agent to the homelab Argo CD API via the
[argoproj-labs/mcp-for-argocd](https://github.com/argoproj-labs/mcp-for-argocd)
server (npm package [`argocd-mcp`](https://www.npmjs.com/package/argocd-mcp)).
There is no separate Cursor Marketplace plugin — this is a normal **MCP**
stdio server.

## Prerequisites

- Cursor on a machine that can reach Argo CD over the **tailnet**
  (default URL: `https://argocd.tailc64409.ts.net`)
- Argo CD UI up (`argocd_enabled` + `argocd_ui_enabled` in Terraform)
- Node.js / `npx` available to Cursor (used to run `argocd-mcp`)
- Gitignored [`.env`](../.env) at the repo root (copy from
  [`.env.example`](../.env.example) if needed)

## Project config

Committed [`.cursor/mcp.json`](../.cursor/mcp.json):

```json
{
  "mcpServers": {
    "argocd-mcp": {
      "command": "npx",
      "args": ["-y", "argocd-mcp@latest", "stdio"],
      "envFile": "${workspaceFolder}/.env"
    }
  }
}
```

Cursor loads secrets from `.env` via `envFile` (stdio only). Do **not** put
tokens in `mcp.json`.

### `.env` variables

```bash
ARGOCD_BASE_URL=https://argocd.tailc64409.ts.net
ARGOCD_API_TOKEN=
```

## Dedicated account `cursor-mcp`

Terraform ([`terraform/argocd.tf`](../terraform/argocd.tf)) enables a local
Argo CD account when Argo is installed:

- `accounts.cursor-mcp: apiKey` — API token only (no interactive UI login)
- RBAC: `g, cursor-mcp, role:readonly` (list/get apps and status; no sync or mutate)

Prefer minting tokens for **`cursor-mcp`**, not `admin` or GitHub users.

## Getting an API token

Terraform does **not** create the JWT (see [Why no Terraform token](#why-no-terraform-token) below). Generate it once and store it in `.env`.

### Option A — Argo CD UI

1. Open `https://argocd.tailc64409.ts.net` (Tailscale).
2. Log in as `admin` (or another account that can manage accounts).
3. Open **Settings → Accounts** (wording may vary by UI version).
4. Select **`cursor-mcp`** (or `admin` for a temporary smoke test).
5. Click **Generate New Token** (optional expiry).
6. Copy the JWT immediately — it is shown once.
7. Set `ARGOCD_API_TOKEN=<jwt>` in `.env`.

### Option B — Argo CD CLI

```bash
# Admin password:
#   terraform -chdir=terraform output -raw argocd_admin_password
argocd login argocd.tailc64409.ts.net --grpc-web

argocd account generate-token --account cursor-mcp
# break-glass: argocd account generate-token --account admin
```

Paste the printed JWT into `.env` as `ARGOCD_API_TOKEN`.

## Enable in Cursor

1. Ensure `.env` has `ARGOCD_BASE_URL` and `ARGOCD_API_TOKEN`.
2. Reload the Cursor window (or toggle the `argocd-mcp` server under Customize → MCP).
3. Confirm tools appear (e.g. list applications).
4. Smoke test in Agent mode: ask to list Argo CD applications.

## Troubleshooting

| Symptom | Check |
|---------|--------|
| MCP server fails / no tools | Cursor Output → **MCP Logs**; ensure `npx` works; reload window |
| 401 / unauthorized | Regenerate token for `cursor-mcp`; confirm `.env` has no quotes/spaces issues |
| Connection / TLS errors | On the tailnet? `curl -fsS "$ARGOCD_BASE_URL"/healthz` (or open the UI) |
| Empty app list via MCP | Account RBAC — `cursor-mcp` must exist and have `role:readonly` (or broader) after `terraform apply` |
| MCP cannot sync / mutate | Expected — `cursor-mcp` is `role:readonly`; use admin or GitHub SSO for writes |

## Why no Terraform token (`cursor-mcp`)

[`argocd_account_token`](https://registry.terraform.io/providers/argoproj-labs/argocd/latest/docs/resources/account_token)
(on the `argoproj-labs/argocd` provider) *can* mint a JWT after Argo is up,
using admin username/password from the same Terraform root.

We do **not** use it for **`cursor-mcp`** because Cursor still needs the
value in local `.env` — TF would only expose `terraform output -raw`, not
auto-wire MCP. Account `backstage` **does** use this resource (ADR-022).

## Backstage JWT rotation (ADR-022)

The Backstage token has **no `expires_in` / `renew_after`**: it does not
expire until replaced or revoked. Reloader restarts the pod after the
Secret changes.

Every `terraform plan` / `apply` that Reads `argocd_account_token` needs a
live **port-forward** to `argocd-server` and **admin** login. The Argo
provider uses **`KUBECONFIG` / current-context**; Helm and Kubernetes use
**`KUBE_CONFIG_PATH`**. Export both to the same file.

Confirm the address (`terraform state list | grep argocd_account_token`),
then:

```bash
# terraform/ (prod)
terraform apply -replace='argocd_account_token.backstage[0]'

# examples/complete/ only (DR has no Backstage token; ADR-022 F11)
terraform apply -replace='module.k8s.argocd_account_token.backstage[0]'
```
