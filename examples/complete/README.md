# examples/complete — k3d bootstrap with SOPS secrets

Local-state wrapper around `terraform/` for the k3d cluster. Sensitive
inputs come from `secrets.enc.yaml` via the **carlpett/sops** provider (no
plaintext `terraform.tfvars`). Non-secret defaults live in `main.tf`.

This is complementary to [ADR-005](../../docs/decisions/ADR-005-sops-in-cluster.md):
the SOPS Terraform provider decrypts **Terraform inputs** at plan/apply; the
in-cluster sops-secrets-operator materializes day-2 Kubernetes Secrets from
encrypted `SopsSecret` CRs.

Use this root only. `terraform/` and `terraform-dr/` use the Neon `pg` backend.

## Prerequisites

1. Age private key available (`SOPS_AGE_KEY` or `~/.config/sops/age/keys.txt`).
2. Edit secrets when needed: `sops examples/complete/secrets.enc.yaml`
3. Cluster: `just k3d-up` then `eval "$(just k3d-env)"` — see
   [k3d-dev-cluster.md](../../docs/k3d-dev-cluster.md).

```bash
export KUBECONFIG=/absolute/path/to/kubeconfig
export KUBE_CONFIG_PATH="$KUBECONFIG"
kubectl get nodes
devbox run -- terraform -chdir=examples/complete init
```

Recipes live in this directory’s `justfile` and are **imported** by the repo
root `justfile`, so `just k3d-up` / `just provision` / `just destroy` work from
the repository root.

## Greenfield flags (CRD chicken-egg)

Two flags cannot be `true` on the first plan. `kubernetes_manifest` looks up
the custom resource kind while planning, and those kinds appear only after
their Helm releases have been applied:

| Flag | Kind it needs | Installed by |
| --- | --- | --- |
| `argocd_root_app_enabled` | `Application` (`argoproj.io`) | `helm_release.argocd` |
| `tailscale_dnsconfig_enabled` | `DNSConfig` (`tailscale.com`) | `helm_release.tailscale_operator` |

Defaults in this example keep both **false**. Override with `-var` after the
Helm releases exist. `depends_on` does not fix plan-time CRD lookups.

Day-2 apps (CNPG, Pocket ID, Coder, Linkding, …) are toggled in
`argocd/config/features.yaml` after the root Application exists — not as
extra Terraform enable flags beyond what `main.tf` already sets.

## Step 1 — platform, no custom resources

`main.tf` defaults: Tailscale operator, Argo CD (+ UI), sops-secrets-operator
on; root app, DNSConfig, Pocket ID OIDC, and Coder off.

`pocketid_api_token` in `secrets.enc.yaml` must be at least 16 characters
whenever Argo CD is enabled (even with OIDC off). Tailscale OAuth and the
age private key for the in-cluster operator also live in that file.

```bash
devbox run -- terraform -chdir=examples/complete plan \
  -var='argocd_root_app_enabled=false'
devbox run -- terraform -chdir=examples/complete apply \
  -var='argocd_root_app_enabled=false'
```

Or: `just provision` (automated staged applies).

CLI login: [argocd-cli-login.md](../../docs/argocd-cli-login.md).

## Step 2 — root Application and DNSConfig

After `applications.argoproj.io` and `dnsconfigs.tailscale.com` exist:

```bash
devbox run -- terraform -chdir=examples/complete plan \
  -var='argocd_root_app_enabled=true' \
  -var='tailscale_dnsconfig_enabled=true'
```

## Step 3 — Coder and Pocket ID clients

Pocket ID must be Healthy or the OIDC plan fails. Create a passkey account when
someone needs to sign in: [pocket-id-account.md](../../docs/pocket-id-account.md).
Coder templates are pushed with the Coder CLI after `platform-coder` is Healthy.

```bash
devbox run -- terraform -chdir=examples/complete plan \
  -var='argocd_root_app_enabled=true' \
  -var='pocketid_oidc_enabled=true' \
  -var='coder_enabled=true'
```
