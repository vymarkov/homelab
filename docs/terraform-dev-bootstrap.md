# terraform-dev bootstrap by variable

`terraform-dev/` is the local-state wrapper around `terraform/`. Every
component is a boolean (or, for Cursor agents, `cursor_self_hosted_agents_config.enabled`).
Leave a flag `false` and that resource is absent from the plan.

Two flags cannot be `true` on the first plan. `kubernetes_manifest` looks up
the custom resource kind while planning, and those kinds appear only after
their Helm releases have been applied:

| Flag | Kind it needs | Installed by |
| --- | --- | --- |
| `argocd_root_app_enabled` | `Application` (`argoproj.io`) | `helm_release.argocd` |
| `tailscale_dnsconfig_enabled` | `DNSConfig` (`tailscale.com`) | `helm_release.tailscale_operator` |

`argocd_root_app_enabled` defaults to `true`. `tailscale_dnsconfig_enabled`
defaults to `true`. A greenfield plan with either one still `true` exits 1
with `no matches for kind`. `depends_on` does not change that: it only orders
apply.

Use `terraform-dev/` only. `terraform/` and `terraform-dr/` use the Neon
`pg` backend.

Day-2 apps (CNPG, Pocket ID, Coder, Linkding, and the rest) are not Terraform
flags. After the root Application exists they are toggled in
`argocd/config/features.yaml`.

## Before any plan

Cluster API reachable, both kubeconfig variables set (the Helm and Kubernetes
providers read `KUBE_CONFIG_PATH`):

```bash
export KUBECONFIG=/absolute/path/to/kubeconfig
export KUBE_CONFIG_PATH="$KUBECONFIG"
kubectl get nodes
```

This file is the Terraform path. The cluster under it is Talos docker:
`./scripts/talos_cluster.sh up` then `eval "$(./scripts/talos_cluster.sh env)"`.
See [talos-dev-cluster.md](talos-dev-cluster.md). Everyday Kubernetes is
[k3d](k3d-dev-cluster.md) (`just k3d-up`).

```bash
cp terraform-dev/terraform.tfvars.example terraform-dev/terraform.tfvars
devbox run -- terraform -chdir=terraform-dev init
```

Secrets and endpoints stay in `terraform.tfvars` (gitignored). Step toggles
are separate files passed with `-var-file`. A later `-var-file` overrides
the same key in `terraform.tfvars`.

## Step 1 — platform, no custom resources

Flags: [`terraform-dev/step1.tfvars`](../terraform-dev/step1.tfvars).

That file turns on the Tailscale operator, Argo CD (UI Ingress included),
and the SOPS operator. Root Application and DNSConfig are
[`step2.tfvars`](../terraform-dev/step2.tfvars). Coder and Pocket ID clients are
[`step3.tfvars`](../terraform-dev/step3.tfvars).

`argocd_enabled = true` also creates the Pocket ID namespace, public
ConfigMap, static API Secret, and Tailscale Ingress. The Pocket ID
Deployment itself stays an Argo app. `pocketid_api_token` must be a string
of at least 16 characters whenever `argocd_enabled` is true, even while
`pocketid_oidc_enabled` is false. Tailscale OAuth, the age private key, and
the Cursor API key and GitHub PAT stay in `terraform.tfvars`.

```bash
devbox run -- terraform -chdir=terraform-dev plan -var-file=step1.tfvars
devbox run -- terraform -chdir=terraform-dev apply -var-file=step1.tfvars
```

Plan must exit 0. Apply this step before step 2. `step1.tfvars` is applied
after the auto-loaded `terraform.tfvars`, so it wins on every key it sets.

CLI login after this apply: [argocd-cli-login.md](argocd-cli-login.md).

## Step 2 — root Application and DNSConfig

[`step2.tfvars`](../terraform-dev/step2.tfvars) after `applications.argoproj.io` and `dnsconfigs.tailscale.com` exist:

```bash
devbox run -- terraform -chdir=terraform-dev plan \
  -var-file=step1.tfvars -var-file=step2.tfvars
```

## Step 3 — Coder and Pocket ID clients

[`step3.tfvars`](../terraform-dev/step3.tfvars). Pocket ID must be Healthy or the OIDC plan fails. The human admin account is not required for this plan; `STATIC_API_KEY` is the API credential. Create that passkey account when someone needs to sign in: [pocket-id-account.md](pocket-id-account.md). Coder templates are not in this apply; push them with the Coder CLI after `platform-coder` is Healthy (`terraform/coder-workspaces.tf`).

```bash
devbox run -- terraform -chdir=terraform-dev plan \
  -var-file=step1.tfvars -var-file=step2.tfvars -var-file=step3.tfvars
```
