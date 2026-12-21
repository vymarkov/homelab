# examples/onepassword — k3d bootstrap with 1Password secrets

Local-state wrapper around `terraform/` that reads **required** module inputs
from a 1Password vault via the official **1Password/onepassword** provider
instead of SOPS. It runs the **same phased provision flow as
[`examples/complete`](../complete)** (Argo CD + Pocket ID bootstrap); only the
secret source differs (1Password instead of SOPS).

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

1. Create a **dedicated vault** (default name `homelab-vault`). Do not
   reuse a personal vault.
2. Create one item titled `terraform` (category can be Login or API Credential)
   with a custom section whose field **labels** match the table below. Use
   obvious placeholders until you point this at a real cluster.
3. Create a **service account** with **read-only** access to that vault only
   (requires a Business/Teams account). In the 1Password web app as an
   owner/admin go to **Developer → Service Accounts**
   ([direct link](https://start.1password.com/developer-tools/infrastructure-secrets/serviceaccount/)),
   click **Create a Service Account**, give it a name (e.g.
   `k8s-homelab-terraform`), and grant **Read only** access to the dedicated
   vault — never a personal vault. See the
   [service-accounts docs](https://developer.1password.com/docs/service-accounts/).
4. Copy the generated token (`ops_…`, shown only once) and export it in the
   shell that runs Terraform (never commit it, never put it in tfvars):

```bash
export OP_SERVICE_ACCOUNT_TOKEN="ops_…"
```

Connect is an alternative: set `OP_CONNECT_HOST` and `OP_CONNECT_TOKEN`
instead. See [1Password Terraform provider](https://developer.1password.com/docs/terraform/).

Override vault or item title with `-var='onepassword_vault=…'` /
`-var='onepassword_item=…'` if you did not use the defaults.

### Field map

Vault: `homelab-vault` (default). Item title: `terraform` (default).

| Field label | Module variable | Sensitive |
| --- | --- | --- |
| `tailnet_network_name` | `tailnet_network_name` | no (`nonsensitive()`) |
| `tailscale_oauth_client_id` | `tailscale_oauth_client_id` | yes |
| `tailscale_oauth_client_secret` | `tailscale_oauth_client_secret` | yes |
| `argocd_github_token` | `argocd_github_token` (read-only PAT, Contents: read on this repo; private repo only, the label may be absent) | yes |
| `pocketid_api_token` | `pocketid_api_token` (UUID, ≥ 16 chars) | yes |
| `sops_age_private_key` | `sops_age_private_key` (the repo's SOPS age key, `AGE-SECRET-KEY-…`) | yes |

Every field above except `argocd_github_token` must exist **before `plan`** —
`main.tf` indexes the item by label, so a missing label fails the plan with
`Invalid index`.

Labels must be unique on the item. Put them in any custom section; `main.tf`
flattens every section.

### Pocket ID API token

`argocd_enabled = true` makes `terraform/variables.tf` reject a
`pocketid_api_token` shorter than 16 characters, so the value in the item must
be a real UUID:

```bash
uuidgen   # paste into the terraform item's pocketid_api_token field
```

It is read on every `plan`/`apply` and also becomes the in-cluster
`Secret/pocket-id-static-api` `STATIC_API_KEY`, so keep the value stable.

## How to run

Same kubeconfig convention as [`examples/complete`](../complete): Helm and
Kubernetes use `KUBE_CONFIG_PATH`; set `KUBECONFIG` as well.

```bash
export KUBECONFIG=/absolute/path/to/kubeconfig
export KUBE_CONFIG_PATH="$KUBECONFIG"
kubectl get nodes
mise exec -- terraform -chdir=examples/onepassword init
mise exec -- terraform -chdir=examples/onepassword plan
mise exec -- terraform -chdir=examples/onepassword apply
```

Or use the shared provision recipe (`examples/justfile.common`), which runs
the same phased Argo CD / Pocket ID bootstrap as `examples/complete` and
exports `KUBECONFIG`/`KUBE_CONFIG_PATH` for you:

```bash
mise exec -- just --justfile examples/onepassword/justfile provision
```

> **Greenfield:** a bare `plan`/`apply` on a fresh k3d cluster fails while the
> `Application` CRD does not exist yet (`argocd_root_app_enabled` defaults
> `true`). Use `just provision` (it applies with the root app off first), or
> `-var 'argocd_root_app_enabled=false'` for the first apply — see
> [`examples/complete/README.md`](../complete/README.md).

The manual `export` lines above are only needed for bare `terraform` calls.
`env` defaults to `1password-example` (this example's `variables.tf`); pass an
argument to override it (`just --justfile examples/onepassword/justfile provision myenv`).

Use a local k3d cluster. State stays local; do not add a remote backend here.

A real `plan` / `apply` needs a 1Password account, the vault/item fields above,
and `OP_SERVICE_ACCOUNT_TOKEN` (or Connect).
