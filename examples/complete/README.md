# examples/complete — k3d bootstrap with SOPS secrets

Local-state wrapper around `terraform/` for the k3d cluster. Sensitive
inputs come from `secrets.enc.yaml` via the **carlpett/sops** provider (no
plaintext `terraform.tfvars`). Non-secret defaults live in `main.tf`;
override knobs for greenfield live in `variables.tf`.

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

Helm / Kubernetes use `KUBE_CONFIG_PATH`. The Argo CD provider (token mint,
ADR-022) uses `KUBECONFIG` / current-context and port-forwards to
`argocd-server` on plan and apply (resource Read included). Set both.

Recipes live in this directory’s `justfile` and are **imported** by the repo
root `justfile`, so `just k3d-up` / `just provision` / `just destroy` work from
the repository root. Mailpit OTP: `devbox run just mailpit-otp --purge` and
`devbox run just mailpit-otp <email>` (run `just` inside devbox so k3d is on
PATH).

## Ready defaults

Variable defaults (`variables.tf`) assume a cluster that already has the
platform CRDs and a Healthy Pocket ID:

| Variable | Default |
| --- | --- |
| `argocd_root_app_enabled` | `true` |
| `pocketid_oidc_enabled` | `true` |
| `coder_enabled` | `true` |
| `backstage_enabled` | `true` |
| `verdaccio_enabled` | `true` (ADR-026; Secrets/Ingress only — workload is Argo `app-verdaccio`) |
| `github_actions_runners_enabled` | `true` (ADR-027; namespaces/Secret/NP/ConfigMap; Argo runs the charts). Matches `features.k3d.yaml` enabling both ARC apps. Scale-set GitHub name is `gha-runners-${env}` (prod would be `gha-runners`; from `var.env`, not `local.ts_suffix`). Plan **fails** the Secret precondition until `gha_runners.github_token` is in the **committed** SOPS file `examples/complete/secrets.enc.yaml` (maps to Terraform `gha_runner_github_token`). Workaround: `TF_VAR_github_actions_runners_enabled=false`. |
| `tailscale_dnsconfig_enabled` | `false` |
| `coder_template_enabled` | `false` |
| `mailpit_enabled` | `true` (ADR-023 k3d SMTP catcher for UI OTP; set false to skip) |
| `object_storage_bucket` | `"default"` (Garage bootstrap bucket; override with `TF_VAR_object_storage_bucket`) |
| `object_storage_access_key_id` | `null` (Terraform generates `GK` + 24 lowercase hex; or set both keys) |
| `object_storage_secret_access_key` | `null` (Terraform generates 64 lowercase hex; sensitive; set both or neither) |

Hardcoded in `main.tf`: Tailscale operator, Argo CD (+ UI),
sops-secrets-operator, `coder_external_auth_enabled = true`,
cursor self-hosted agents (`enabled = true`),
`object_storage_enabled = true` (`terraform/` default remains `false`),
and `object_storage_buckets = ["argocd", "verdaccio"]`.
Those need the nested secrets below.

Bare `plan` / `apply` without `-var` uses the ready defaults. On a **cold**
cluster that fails plan-time CRD lookups — use Step 1 overrides or
`just provision`.

Day-2 apps (CNPG, Pocket ID, Coder, Linkding, …) are toggled in
`argocd/config/features.yaml` after the root Application exists — not as
extra Terraform enable flags beyond what `main.tf` already sets.

## Secrets (`secrets.enc.yaml`)

Nested keys consumed by `main.tf`:

| Path | Used for |
| --- | --- |
| `sops_operator.age_private_key` | In-cluster sops-secrets-operator |
| `cloudflare.api_token` | Cloudflare provider / tunnel inputs |
| `tailscale.oauth_client_id` / `oauth_client_secret` | Tailscale operator |
| `tailscale.network_name` | Tailnet MagicDNS suffix (before `.ts.net`) |
| `argocd.github_token` | Argo CD repo credentials |
| `argocd.backup.s3_access_key` / `s3_secret_key` | Argo CD backup (release off by default) |
| `pocket_id.api_token` | Pocket ID API (≥16 chars whenever Argo CD is enabled, even with OIDC off) |
| `coder.api_token` / `coder.github_app.*` | Coder API + GitHub external auth |
| `backstage.coder_token` | Optional Coder token for the Backstage workspaces card (ADR-024). Missing or empty keeps the card hidden. Do not commit plaintext. |
| `cursor.api_key` / `github_token` / `github_username` | Cursor self-hosted agents |
| `cursor.extra_env` | Extra agent env (SOPS); `main.tf` also merges `KUBE_CONFIG_PATH=/workspace/kubeconfig` (file not provisioned) |
| `verdaccio.htpasswd` | Pre-built bcrypt lines for Secret `verdaccio-htpasswd` (user `ci`) |
| `gha_runners.github_token` | Fine-grained PAT for ARC. YAML key in the **committed** SOPS `secrets.enc.yaml`; `examples/complete/main.tf` maps it to Terraform `gha_runner_github_token`. Missing with the default-true flag → plan fails (precondition names this key). Workaround: `TF_VAR_github_actions_runners_enabled=false`. |

## Greenfield flags (CRD chicken-egg)

These flags cannot be `true` on the first plan. `kubernetes_manifest` looks up
the custom resource kind while planning, and those kinds appear only after
their Helm releases have been applied:

| Flag | Default | Kind it needs | Installed by |
| --- | --- | --- | --- |
| `argocd_root_app_enabled` | `true` — override to `false` on first plan | `Application` (`argoproj.io`) | `helm_release.argocd` |
| `tailscale_dnsconfig_enabled` | `false` | `DNSConfig` (`tailscale.com`) | `helm_release.tailscale_operator` |

`depends_on` does not fix plan-time CRD lookups. Wire DNSConfig with
`-var='tailscale_dnsconfig_enabled=true'` only after the operator CRDs exist.

## Step 1 — platform, no custom resources

On a cold cluster, turn off root app, Pocket ID OIDC, and Coder (same overrides
`just provision` uses before Argo CD is in state):

```bash
devbox run -- terraform -chdir=examples/complete plan \
  -var='argocd_root_app_enabled=false' \
  -var='pocketid_oidc_enabled=false' \
  -var='coder_enabled=false'
devbox run -- terraform -chdir=examples/complete apply \
  -var='argocd_root_app_enabled=false' \
  -var='pocketid_oidc_enabled=false' \
  -var='coder_enabled=false'
```

Or: `just provision` (automated staged applies through full defaults).
Stage 1 (`argocd_root_app_enabled=false`) does **not** run the ARC
`runnerScaleSetName` patch (`terraform_data.gha_runner_scale_set_helm_name`
count is 0 until the root Application is enabled).

CLI login: [argocd-cli-login.md](../../docs/argocd-cli-login.md).

## Step 2 — root Application (and optional DNSConfig)

After `applications.argoproj.io` exists, enable the root app. Keep OIDC and
Coder off until Pocket ID is Healthy. Optionally enable DNSConfig after
`dnsconfigs.tailscale.com` exists:

```bash
devbox run -- terraform -chdir=examples/complete plan \
  -var='argocd_root_app_enabled=true' \
  -var='pocketid_oidc_enabled=false' \
  -var='coder_enabled=false'
# optional:
#   -var='tailscale_dnsconfig_enabled=true'
```

The name patch runs in this stage (count 1). If it times out waiting for
Application `self-hosted-github-runners`, re-run the apply or
`-replace='module.k8s.terraform_data.gha_runner_scale_set_helm_name[0]'`.

## Step 3 — full defaults (Pocket ID Healthy)

Pocket ID must be Healthy or the OIDC plan fails. Create a passkey account when
someone needs to sign in: [pocket-id-account.md](../../docs/pocket-id-account.md).
`coder_template_enabled` stays `false` until you publish templates with the
Coder CLI after `platform-coder` is Healthy.

```bash
devbox run -- terraform -chdir=examples/complete plan
```

That uses the ready defaults (`argocd_root_app_enabled`, `pocketid_oidc_enabled`,
and `coder_enabled` all `true`).
