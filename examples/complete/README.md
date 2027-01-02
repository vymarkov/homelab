# examples/complete — k3d bootstrap with SOPS secrets

Local-state wrapper around `terraform/` for the k3d cluster. Sensitive
inputs come from `secrets.enc.yaml` via the **carlpett/sops** provider (no
plaintext `terraform.tfvars`). Non-secret defaults live in `main.tf`;
override knobs for greenfield live in `variables.tf`.

This is complementary to [ADR-005](../../docs/decisions/ADR-005-sops-in-cluster.md):
the SOPS Terraform provider decrypts **Terraform inputs** at plan/apply; the
in-cluster sops-secrets-operator materializes day-2 Kubernetes Secrets from
encrypted `SopsSecret` CRs. Dummy `SopsSecret` files for this example live in
[`secrets/`](secrets/README.md) and use a separate local age key.

Use this root only. `terraform/` is a backend-free module; this root keeps local state (`terraform.tfstate`). `examples/disaster-recovery/` is a local-state k3d example.

Existing checkouts that ran `init` before #124 (when this root had an explicit `backend "local"`) need one `terraform init -migrate-state` to unset it. The state file is unchanged.

## Prerequisites

1. Age private key available (`SOPS_AGE_KEY` or `~/.config/sops/age/keys.txt`).
2. Dummy SopsSecret age key at `examples/complete/secrets/age.key` (`just dummy-secrets-init` creates it if missing).
3. Edit secrets when needed: `sops examples/complete/secrets.enc.yaml`
4. Cluster: `just k3d-up` then `eval "$(just k3d-env)"` — see
   [k3d-dev-cluster.md](../../docs/k3d-dev-cluster.md).

```bash
export KUBECONFIG=/absolute/path/to/kubeconfig
export KUBE_CONFIG_PATH="$KUBECONFIG"
kubectl get nodes
mise exec -- terraform -chdir=examples/complete init
```

Helm / Kubernetes use `KUBE_CONFIG_PATH`. The Argo CD provider (token mint,
ADR-022) uses `KUBECONFIG` / current-context and port-forwards to
`argocd-server` on plan and apply (resource Read included). Set both.

Recipes live in this directory’s `justfile` and are **imported** by the repo
root `justfile`, so `just k3d-up` / `just provision` / `just destroy` work from
the repository root. Mailpit OTP: `mise exec -- just mailpit-otp --purge` and
`mise exec -- just mailpit-otp <email>` (run `just` through mise so k3d is on
PATH).

## Ready defaults

Variable defaults (`variables.tf`) assume a cluster that already has the
platform CRDs and a Healthy Pocket ID:

| Variable | Default |
| --- | --- |
| `argocd_root_app_enabled` | `true` |
| `coder_enabled` | `true` |
| `backstage_enabled` | `true` |
| `onetimesecret_enabled` | `true` (ADR-028; ConfigMap `onetimesecret-config` + operator-made OIDC client/Secret in `platform-apps`; workload is Argo `app-onetimesecret`) |
| Hermes (ADR-029) | Off in `main.tf` (`hermes_agent_enabled = false`; the roster in `argocd/apps/hermes-agent/roster/leader.yaml` is `enabled: "false"` to match). When on: ConfigMap `hermes-config` (incl. `TELEGRAM_ALLOWED_USERS`), Secret `hermes-leader`, operator-made group `hermes-users` and public client `hermes`; no OIDC Secret; workload is Argo `hermes-roster` |
| `vaultwarden_enabled` | `true` (ADR-041; ConfigMap `vaultwarden-public`, Tailscale Ingress, Pocket ID group `vaultwarden-users` + client `vaultwarden` and Secret `vaultwarden-oidc` in namespace `vaultwarden`; workload is Argo `app-vaultwarden`) |
| `jellyfin_enabled` | `true` (ADR-056; Tailscale Ingress and Homepage tile in namespace `jellyfin`; workload, Pocket ID group `jellyfin-users` and client `jellyfin` are Argo `app-jellyfin`; k3d plays two generated sample clips instead of NFS) |
| `plex_enabled` | `true` (ADR-057; namespace `plex` with PodSecurity `privileged`, Tailscale Ingress and Homepage tile; workload is Argo `app-plex` on the pod network; k3d scans two generated sample clips instead of NFS; claiming needs a plex.tv account) |
| `forgejo_enabled` | `true` (ADR-043; ConfigMap `forgejo-public`, Tailscale Ingress, Pocket ID group `forgejo-users` + client `forgejo`, Secrets `forgejo-oidc`, `forgejo-s3` in `platform-apps`; buckets `forgejo-k3d-data` / `forgejo-k3d-backup`; workload is Argo `app-forgejo`) |
| `forgejo_backup_enabled` | `false` (ADR-043, owner decision 2026-12-07: no backup CronJob on k3d; the restore drill turns it on, see `docs/runbooks/forgejo.md`) |
| `litellm_enabled` | `true` (ADR-047; ConfigMap `litellm-public`, Tailscale Ingress, Pocket ID group `litellm-admins` + client `litellm`, Secret `litellm-oidc` in `platform-apps`; workload is Argo `app-litellm` + `app-litellm-database`; needs provider, Tailscale and Argo CD keys in Secret `litellm`) |
| `verdaccio_enabled` | `true` (ADR-026; Secrets/Ingress only — workload is Argo `app-verdaccio`) |
| `github_actions_runners_enabled` | `false` (ADR-027; namespaces/Secret/NP; Argo runs the charts). Shared GitHub name `gha-runners` is opt-in — enable with `TF_VAR_github_actions_runners_enabled=true` on **one** cluster at a time and add both ARC entries to `features.k3d.yaml` (PAT in committed `examples/complete/secrets.enc.yaml` as `gha_runners.github_token`). |
| `tailscale_dnsconfig_enabled` | `false` |
| `coder_template_enabled` | `false` |
| `mailpit_enabled` | `true` (ADR-023 k3d SMTP catcher for UI OTP; set false to skip) |
| `object_storage_bucket` | `"default"` (Garage bootstrap bucket; override with `TF_VAR_object_storage_bucket`) |
| `object_storage_buckets` | `["argocd", "verdaccio", "cnpg"]` (must include `cnpg` when `postgresql_backup_enabled`) |
| `object_storage_access_key_id` | `null` (Terraform generates `GK` + 24 lowercase hex; or set both keys) |
| `object_storage_secret_access_key` | `null` (Terraform generates 64 lowercase hex; sensitive; set both or neither) |
| `postgresql_backup_enabled` | `true` (k3d GitOps CNPG → Garage). Secret is Terraform; Cluster spec is `features.k3d.yaml` → `values-k3d.yaml`. **Not** a `terraform/` / prod default. |

Hardcoded in `main.tf`: Tailscale operator, Argo CD (+ UI),
ESO + eso-sops-provider with `eso_sops_cutover = false` (the operator is off,
so apps stay on ExternalSecrets), `coder_external_auth_enabled = true`,
cursor self-hosted agents (`enabled = true`),
`object_storage_enabled = true` (`terraform/` default remains `false`),
and `object_storage_buckets` default `["argocd", "verdaccio", "cnpg"]`.
Those need the nested secrets below.

### Consumer overlay values (ADR-040)

Off by default. Four passthrough variables layer a values file from another
Git repo onto named helm apps of the `homelab` ApplicationSet:

| Variable | Default | Meaning |
| --- | --- | --- |
| `argocd_overlay_repo_url` | `""` | Repo with the value files; empty = off |
| `argocd_overlay_revision` | `"HEAD"` | Its revision, independent of `argocd_code_revision` |
| `argocd_overlay_path` | `"overlay"` | Directory with `<Application name>.yaml` |
| `argocd_overlay_apps` | `[]` | Application names (Helm apps or local-chart directory apps, e.g. `app-verdaccio`) that get the file |

```hcl
# terraform.tfvars (local, gitignored)
argocd_overlay_repo_url = "https://git.example.com/me/homelab-overlay.git"
argocd_overlay_revision = "main"
argocd_overlay_apps     = ["app-t3-relay"]
```

Push `overlay/app-t3-relay.yaml` first, then list the app: a listed app whose
file is missing fails its sync on purpose. A name that matches no app does
nothing. A private repo needs a credential: `argocd_github_token` covers a
`https://github.com/` URL it can read (Secret `repo-overlay`); for any other
host or an SSH URL, create your own Argo CD `repository` Secret for the URL.
[`overlay/app-t3-relay.yaml`](overlay/app-t3-relay.yaml) is an example file
(Homepage tile for the relay); [`overlay/app-verdaccio.yaml`](overlay/app-verdaccio.yaml)
shows a directory app (local chart) raising `maxBodySize`. Merge rules: ADR-040 Decision 7.

### PostgreSQL backups (k3d example only)

GitOps Cluster `postgresql` (`platform-cnpg-cluster-helm`) is the source of
truth. Base `argocd/platform/cnpg-cluster/values.yaml` keeps
`backups.enabled: false` (prod). The k3d overlay
`argocd/config/features.k3d.yaml` layers `values-k3d.yaml` (Garage
`http://garage.garage.svc.cluster.local:3900`, bucket `cnpg`, prefix
`/cluster/postgresql`). Keys stay in Secret `postgresql-s3-backup` from
Terraform when `postgresql_backup_enabled` and Garage are on — **not** in
Helm values.

Disable (both; overlay without the Secret makes the Cluster unhealthy):

1. Remove the `platform-cnpg-cluster-helm` `valueFiles` entry from
   `features.k3d.yaml`, or set `backups.enabled: false` in `values-k3d.yaml`.
2. `TF_VAR_postgresql_backup_enabled=false`.

External S3 instead of Garage: set `postgresql_backup_s3_endpoint` /
`bucket` / keys on the module (not committed) and keep `object_storage_enabled`
or point `destinationPath` at that bucket. Do not put credentials in git.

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
| `gha_runners.github_token` | Fine-grained PAT for ARC. YAML key in the **committed** SOPS `secrets.enc.yaml`; `examples/complete/main.tf` maps it to Terraform `gha_runner_github_token`. Required when `github_actions_runners_enabled=true` (precondition names this key); with the default-false flag, plan skips the Secret. |
| `hermes.openrouter_api_key` / `telegram_bot_token` / `api_server_key` | Hermes Secret `hermes-leader` (ADR-029). Mapped to `hermes_*` Terraform vars. Required when `hermes_agent_enabled = true`. |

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

On a cold cluster, turn off root app and Coder (same overrides
`just provision` uses before Argo CD is in state):

```bash
mise exec -- terraform -chdir=examples/complete plan \
  -var='argocd_root_app_enabled=false' \
  -var='coder_enabled=false'
mise exec -- terraform -chdir=examples/complete apply \
  -var='argocd_root_app_enabled=false' \
  -var='coder_enabled=false'
```

Or: `just provision` (automated staged applies through full defaults).

CLI login: [argocd-cli-login.md](../../docs/argocd-cli-login.md).

## Step 2 — root Application (and optional DNSConfig)

After `applications.argoproj.io` exists, enable the root app. Keep Coder off
until Pocket ID is Healthy. Optionally enable DNSConfig after
`dnsconfigs.tailscale.com` exists:

```bash
mise exec -- terraform -chdir=examples/complete plan \
  -var='argocd_root_app_enabled=true' \
  -var='coder_enabled=false'
# optional:
#   -var='tailscale_dnsconfig_enabled=true'
```

ARC scale-set name comes from Git values (`runnerScaleSetName: gha-runners`);
Terraform does not patch the Application. Default TF flag is off so
provision does not register the shared name. With
`TF_VAR_github_actions_runners_enabled=true` and the k3d overlay on, Argo
syncs `self-hosted-github-runners` once root is Healthy and the Ticket 1
Secret/namespaces exist; overlay alone leaves those apps Degraded.

## Step 3 — full defaults

Terraform no longer calls Pocket ID (ADR-037): the operator creates the OIDC clients once
Argo CD has synced its rows, so the plan does not wait for the IdP. Create a passkey account when
someone needs to sign in: [pocket-id-account.md](../../docs/pocket-id-account.md).
`coder_template_enabled` stays `false` until you publish templates with the
Coder CLI after `platform-coder` is Healthy.

```bash
mise exec -- terraform -chdir=examples/complete plan
```

That uses the ready defaults (`argocd_root_app_enabled` and `coder_enabled`
both `true`). Pocket ID OIDC has no switch (ADR-037): one client + group per
enabled app, as operator CRs.
