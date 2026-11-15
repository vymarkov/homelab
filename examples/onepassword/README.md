# examples/onepassword — k3d bootstrap with 1Password secrets

Local-state wrapper around `terraform/` that reads **required** module inputs
from a 1Password vault via the official **1Password/onepassword** provider
instead of SOPS. Feature flags that need extra secrets (Coder, Pocket ID,
Argo CD, sops-secrets-operator, Tailscale operator, …) stay at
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

Vault: `k8s-homelab-example` (default). Item title: `terraform` (default).

| Field label | Module variable | Sensitive |
| --- | --- | --- |
| `tailnet_network_name` | `tailnet_network_name` | no (`nonsensitive()`) |
| `tailscale_oauth_client_id` | `tailscale_oauth_client_id` | yes |
| `tailscale_oauth_client_secret` | `tailscale_oauth_client_secret` | yes |

Labels must be unique on the item. Put them in any custom section; `main.tf`
flattens every section.

### Pocket ID API token — create it before `plan`

The default example keeps Argo CD off, so `plan` does not read this field. The
moment you enable Argo CD, though, `terraform/variables.tf` validation rejects
`pocketid_api_token` shorter than 16 characters and **`plan` fails**.

Before the first `plan`/`apply` with Argo CD on:

1. Add a field labelled `pocketid_api_token` (sensitive) to the **same
   `terraform` item** as the fields above. Make it a UUID, for example:
   ```bash
   uuidgen   # paste into the terraform item's pocketid_api_token field
   ```
2. Map it in `main.tf` alongside the other inputs:
   ```hcl
   pocketid_api_token = local.op_fields["pocketid_api_token"]
   ```

Keep it out of tfvars and Git; it also becomes the in-cluster
`Secret/pocket-id-static-api` `STATIC_API_KEY`, so the value must stay stable
across applies.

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

Or use the shared provision recipe (`examples/justfile.common`), which does
`init` + a single `apply` and exports `KUBECONFIG`/`KUBE_CONFIG_PATH` for you:

```bash
devbox run -- just --justfile examples/onepassword/justfile provision
```

The manual `export` lines above are only needed for bare `terraform` calls.
Pass `just … provision <env>` to override the environment name.

Use a local k3d cluster. Do not point this root at the production or DR
`pg` backends.

A real `plan` / `apply` needs a 1Password account, the vault/item above, and
`OP_SERVICE_ACCOUNT_TOKEN` (or Connect). This example is validated with
`fmt` / `init -backend=false` / `validate` only.
