# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What this is

Terraform + ArgoCD configuration for a self-hosted k3s homelab cluster. Nodes run on
Hetzner Cloud (provisioned by `hetzner-k3s`) and join over Tailscale. Terraform deploys
Helm releases and Kubernetes resources; ArgoCD manages GitOps applications; persistent
volumes use the cluster StorageClass (local-path on k3s); secrets are SOPS + age encrypted.

`AGENTS.md` and `docs/best-practices/terraform-k8s.md` contain the full, authoritative
Terraform conventions. This file is the fast-start summary; the imports below pull the full
conventions into context automatically so they are always considered during planning and edits:

@AGENTS.md
@docs/best-practices/terraform-k8s.md

## Toolchain — always use devbox

All CLI tool versions are pinned in `devbox.json`. Running `terraform`/`kubectl`/`helm`/`sops`/`docker`
from a bare shell will use unpinned versions and cause drift.

`docker-client` (pinned in `devbox.json`) provides the `docker` CLI. The engine
is started by the environment: DevContainer DOOD (`wait-for-docker.sh`), Cloud
Agent (base image `ghcr.io/vymarkov/k8s-homelab/devcontainer:master`, then
`.cursor/start-docker.sh` with setsid dockerd, no systemd), or a host Docker
Desktop/Engine that is already running. After entering the documented
environment, `docker info` must talk to a daemon.

**First check whether you're already inside devbox** — the `DEVBOX_SHELL_ENABLED` env var is
set inside a `devbox shell`:
- If `DEVBOX_SHELL_ENABLED` is set → run commands directly (`terraform …`); no prefix needed.
- If it's unset → prefix every command with `devbox run --` (or start a `devbox shell` first).

## Environment setup (required before any terraform command)

1. Copy `.env.example` → `.env` and fill values (gitignored). `devbox.json` has
   `env_from: .env`, so devbox auto-loads these into every `devbox shell`/`devbox run`
   — no manual `export` needed.
2. `PG_CONN_STR` **must** be set in `.env` for `terraform/` and `terraform-dr/` — those
   roots use a `pg` backend (Neon). `backend.tf` is intentionally empty (`backend "pg" {}`);
   the connection string comes only from the `PG_CONN_STR` env var. Never put `conn_str`
   in `backend.tf`. For Neon, append `?sslmode=require&options=endpoint%3D<endpoint-id>`
   to the URL. `examples/complete/` uses a local backend and does **not** need `PG_CONN_STR`.
3. Decrypt secrets: `./scripts/decrypt_secrets.sh` — produces `terraform/terraform.tfvars`
   and `terraform-dr/terraform.tfvars` (both gitignored). Encrypt back with
   `./scripts/encrypt_secrets.sh`.

## Common commands

```bash
# Terraform (main infra) — always -chdir into the dir
terraform -chdir=terraform init
terraform -chdir=terraform plan
terraform -chdir=terraform apply
terraform -chdir=terraform fmt && terraform -chdir=terraform validate

# Single-target plan/apply
terraform -chdir=terraform plan -target=helm_release.linkding

# Local Kubernetes (k3d) and examples/complete (local state). See docs/k3d-dev-cluster.md
just k3d-up
eval "$(just k3d-env)"
terraform -chdir=examples/complete init
terraform -chdir=examples/complete plan -var='argocd_root_app_enabled=false'
just destroy

# Edit encrypted secrets in place
sops terraform/terraform.enc.tfvars
sops examples/complete/secrets.enc.yaml

# justfile (guards gh CLI version against devbox.json)
just check-gh-version
```

There is no test/lint runner configured (`devbox run test` is a stub). Validation is
`terraform fmt`/`validate` plus the DR integration test (below).

## Architecture

Bootstrap ([ADR-003](docs/decisions/ADR-003-two-command-platform-bootstrap.md)):
`terraform apply` installs platform and (by default) the Argo CD root Application
(`argocd_root_app_enabled`). Break-glass: `kubectl apply -f argocd/root-app.yaml`.
Greenfield: keep `argocd_root_app_enabled` and `tailscale_dnsconfig_enabled`
false until those Helm releases exist. Sequence: `examples/complete/README.md`.
Platform operators (incl. sops-secrets-operator) stay in Terraform; Argo CD owns apps.

- **`terraform/`** — the single source of infrastructure. Each component is one file
  (`postgresql.tf`, `argocd.tf`, `tailscale.tf`, `cloudflare-tunnel.tf`,
  etc.), each gated by a `<component>_enabled` boolean. This directory is also a reusable
  **module**.
- **`terraform-talos/`** — parallel Talos Kubernetes cluster on Proxmox VE (1 CP + 3 workers).
  Separate pg backend schema (`talos`). Does not replace Hetzner k3s or `terraform/` apps.
- **`terraform-dr/`** — a thin wrapper that consumes `terraform/` as a module (`source = "../terraform"`)
  with its own `pg` backend and tfvars. It exists to spin up a disposable cluster from
  backups and verify disaster recovery. Changing a variable in `terraform/variables.tf`
  usually requires wiring it through `terraform-dr/main.tf` too.
- **`examples/complete/`** — the same module wrapper for the **local k3d** cluster.
  Uses a local state file so `plan`/`apply` cannot touch production or DR Neon
  state. See `docs/k3d-dev-cluster.md`. Wire new module variables through
  `examples/complete/main.tf` when they should be testable locally.
- **`argocd/`** — ArgoCD app manifests and ApplicationSet toggles. ArgoCD itself is
  deployed via `terraform/argocd.tf`. Keep TF-owned platform chart entries
  `enabled: "false"` (or remove them) — see ADR-003.
- **`hetzner/hetzner-cluster.yaml`** — `hetzner-k3s` cluster definition.
- **`justfile`** — root helpers + `import` of `examples/complete/justfile` (`just k3d-up`, provision, destroy). See `docs/k3d-dev-cluster.md`.
- **`nixos-config/`** — NixOS node configs.
- **`.github/workflows/dr-test.yaml`** — on push to `master`, creates an ephemeral Hetzner
  k3s cluster, applies `terraform-dr/`, validates resources, then destroys everything.
  Requires `HETZNER_TOKEN`, `SOPS_AGE_KEY`, `TF_DR_PG_CONN_STR` repo secrets.

## Terraform conventions (enforced — see AGENTS.md / .cursor rule for detail)

- **Enable/disable pattern**: every `helm_release` and its dependent resources use
  `count = var.<component>_enabled ? 1 : 0`. Never hardcode `count = 0/1`. Reference
  counted resources with `[0]`.
- **Namespaces**: use `create_namespace = true` on `helm_release`; do not create a separate
  `kubernetes_namespace` resource unless the namespace is shared or needs special labels.
  Declare namespace names in a `locals {}` block as `<component>_namespace` and reference
  `local.*` everywhere — never hardcode the string twice.
- Mark sensitive variables `sensitive = true`.

To add a component: create `terraform/<component>.tf`, add `<component>_enabled` to
`variables.tf`, declare its namespace in `locals`, gate all resources on the variable,
wire the variable through `terraform-dr/main.tf` if it should participate in DR tests,
and through `examples/complete/main.tf` if it should be testable on the local k3d cluster.

## Never

- Commit `.env`, `terraform/terraform.tfvars`, `terraform-dr/terraform.tfvars`,
  kubeconfigs, or any decrypted secret. Encrypted `.enc.tfvars` and
  `examples/complete/secrets.enc.yaml` are safe to commit.
- Put `conn_str` in `backend.tf` (use `PG_CONN_STR`).
- Run terraform outside devbox.
