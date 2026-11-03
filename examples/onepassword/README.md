# examples/onepassword — k3d bootstrap with 1Password secrets

Local-state wrapper around `terraform/` that reads **required** module inputs
from a 1Password vault via the official **1Password/onepassword** provider
instead of SOPS. Feature flags that need extra secrets (Coder, Pocket ID,
Argo CD, sops-secrets-operator, Tailscale operator, Linkding, …) stay at
the module defaults (off).

The SOPS variant is [`examples/complete`](../complete).

Values read from 1Password are written into **Terraform state**, the same as
SOPS-decrypted inputs. Marking them `sensitive` only hides them from CLI
output.

## Native vs custom

| Piece | Kind |
| --- | --- |
| Provider `1Password/onepassword` `~> 3.4` | Native |
| Empty `provider "onepassword" {}` and env auth (`OP_SERVICE_ACCOUNT_TOKEN`, or Connect `OP_CONNECT_HOST` + `OP_CONNECT_TOKEN`) | Native |
| `data.onepassword_vault` / `data.onepassword_item` | Native |
| Flatten `section[].field[]` by field label in `main.tf` | Custom |

## 1Password setup

1. Create a **dedicated vault** (default name `k8s-homelab-example`). Do not
   reuse a personal vault.
2. Create one item titled `terraform` (category can be Login or API Credential)
   with a custom section whose field **labels** match the table below. Use
   obvious placeholders until you point this at a real cluster.
3. Create a **service account** with **read-only** access to that vault only.
4. Export the token in the shell that runs Terraform (never commit it, never
   put it in tfvars):

```bash
export OP_SERVICE_ACCOUNT_TOKEN
```

Connect is an alternative: set `OP_CONNECT_HOST` and `OP_CONNECT_TOKEN`
instead. See [1Password Terraform provider](https://developer.1password.com/docs/terraform/).

Override vault or item title with `-var='onepassword_vault=…'` /
`-var='onepassword_item=…'` if you did not use the defaults.

### Field map

Vault: `k8s-homelab-example` (default). Item title: `terraform` (default).

| Field label | Module variable | Sensitive |
| --- | --- | --- |
| `cloudflare_api_token` | `cloudflare_api_token` | yes |
| `cloudflare_account_id` | `cloudflare_account_id` | no (`nonsensitive()`) |
| `cloudflare_zone_id` | `cloudflare_zone_id` | no (`nonsensitive()`) |
| `linkding_hostname` | `linkding_hostname` | no (`nonsensitive()`) |
| `tailnet_network_name` | `tailnet_network_name` | no (`nonsensitive()`) |
| `tailscale_oauth_client_id` | `tailscale_oauth_client_id` | yes |
| `tailscale_oauth_client_secret` | `tailscale_oauth_client_secret` | yes |

Labels must be unique on the item. Put them in any custom section; `main.tf`
flattens every section.

## How to run

Same kubeconfig convention as [`examples/complete`](../complete): Helm and
Kubernetes use `KUBE_CONFIG_PATH`; set `KUBECONFIG` as well.

```bash
export KUBECONFIG=/absolute/path/to/kubeconfig
export KUBE_CONFIG_PATH="$KUBECONFIG"
kubectl get nodes
devbox run -- terraform -chdir=examples/onepassword init
devbox run -- terraform -chdir=examples/onepassword plan
devbox run -- terraform -chdir=examples/onepassword apply
```

Use a local k3d cluster. Do not point this root at the production or DR
`pg` backends.

A real `plan` / `apply` needs a 1Password account, the vault/item above, and
`OP_SERVICE_ACCOUNT_TOKEN` (or Connect). This example is validated with
`fmt` / `init -backend=false` / `validate` only.
