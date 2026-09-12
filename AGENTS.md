# AGENTS.md — k8s-homelab

Agent guidance for working in this repository.

## Repository overview

Homelab Kubernetes infrastructure managed with Terraform, ArgoCD, and k3s.
The cluster runs on Hetzner Cloud nodes connected via Tailscale.
Secrets are encrypted with SOPS + age.

```
terraform/        # Helm releases and Kubernetes resources via Terraform
terraform-dr/     # Disposable DR/test wrapper (Neon pg backend, Hetzner CI)
terraform-dev/    # Local wrapper for Talos docker cluster (local state)
argocd/           # ArgoCD application manifests
hetzner/          # hetzner-k3s cluster config
talos/            # Local/dev Talos cluster config (talosctl docker)
nixos-config/     # NixOS node configuration
scripts/          # SOPS helpers and talos_cluster.sh
devbox.json       # Pinned tool versions (terraform, kubectl, helm, sops, age, …)
```

## Toolchain

All tools are pinned in `devbox.json`. Always run commands inside `devbox shell`
or prefix with `devbox run --`.

Key tools: `terraform 1.14.3`, `kubectl 1.33.3`, `helm 3.19.1`, `sops 3.11.0`,
`age 1.3.1`, `argocd 3.1.9`, `talosctl 1.13.4`, `k9s`, `kubectx`, `yq`.

## Environment setup

1. Copy `.env.example` → `.env` and fill in values (never commit `.env`).
2. `PG_CONN_STR` must be set before any `terraform` command — it points to the
   Neon PostgreSQL backend. For Neon, include
   `?sslmode=require&options=endpoint%3D<endpoint-id>` in the URL.
3. Decrypt tfvars before planning/applying:
   ```bash
   ./scripts/decrypt_secrets.sh   # produces terraform/terraform.tfvars (gitignored)
   ```
4. Run Terraform from the `terraform/` directory:
   ```bash
   cd terraform && terraform init && terraform plan
   ```

## Secrets

- Sensitive tfvars live in `terraform/terraform.enc.tfvars` (SOPS-encrypted, safe to commit).
- Decrypted `terraform.tfvars` is gitignored — never commit it.
- age keys live in `~/.config/sops/age/keys.txt` locally; in CI use the
  `SOPS_AGE_KEY` GitHub Actions secret.
- Do not put `conn_str` in `backend.tf` — the pg backend reads `PG_CONN_STR`
  from the environment.

## Terraform conventions

These rules are documented in full in `docs/best-practices/terraform-k8s.md`:

### Namespace creation
Use `create_namespace = true` on `helm_release`. Do **not** create a separate
`kubernetes_namespace` resource unless the namespace is shared by multiple
releases or requires special labels/annotations.

### Namespace naming
Declare all namespace names in a `locals` block and reference `local.*_namespace`
throughout. Never hardcode namespace strings in multiple places.

### Enable/disable pattern
Every `helm_release` must be gated by a boolean variable:
```hcl
variable "my_app_enabled" {
  description = "Enable my-app deployment"
  type        = bool
  default     = false
}

resource "helm_release" "my_app" {
  count = var.my_app_enabled ? 1 : 0
  ...
}
```
All dependent resources (ingresses, secrets, PVCs) must use the same variable.
Use `[0]` index or splat when referencing counted resources.

### PVC workload scheduling
Workloads that use PVCs must be scheduled on Longhorn nodes:
```hcl
set {
  name  = "nodeSelector.node\\.longhorn\\.io/create-default-disk"
  value = "true"
}
```
Verify Longhorn nodes: `kubectl get nodes -l node.longhorn.io/create-default-disk=true`

### Variable naming
- Component toggle: `<component>_enabled` (bool, default `false`)
- Namespace local: `<component>_namespace`
- Sensitive vars: mark `sensitive = true`

## Adding a new Helm release

1. Create `terraform/<component>.tf`.
2. Add `<component>_enabled` variable to `variables.tf`.
3. Declare namespace in `locals {}` block inside the new file.
4. Gate all resources with `count = var.<component>_enabled ? 1 : 0`.
5. Use `create_namespace = true` on the `helm_release`.
6. Add node selector if the workload uses PVCs.
7. Update `TODO.md` to mark the item done.
8. Wire the variable through `terraform-dr/main.tf` if it should participate in DR tests, and through `terraform-dev/main.tf` if it should be testable on the local Talos cluster.

## ArgoCD applications

ArgoCD manifests live in `argocd/`. The ArgoCD instance itself is deployed via
Terraform (`argocd.tf`). Application manifests follow standard ArgoCD
`Application` CRD structure.

## Cluster provisioning

The homelab cluster is created with `hetzner-k3s` using `hetzner/hetzner-cluster.yaml`.
Worker nodes join via Tailscale (see README for the full join procedure).
NixOS nodes are excluded from Longhorn — label only non-NixOS nodes with
`longhorn.io/node=true` and `node.longhorn.io/create-default-disk=true`.

To iterate on Terraform locally, create a disposable Talos cluster with
`./scripts/talos_cluster.sh up` and apply `terraform-dev/` (local backend).
See [docs/talos-dev-cluster.md](docs/talos-dev-cluster.md). Do not point
`terraform/` (production `pg` backend) at that cluster.

## GitHub Actions

CI workflow provisions a test cluster on every push to `main` to validate the
Terraform configuration end-to-end. The `SOPS_AGE_KEY` secret must be set in
the repository for secret decryption to work in CI.

## Proxmox (`pmx`)

The DevContainer installs the community Proxmox CLI (`pmx`) via the `pmx-cli`
feature (`ghcr.io/vymarkov/devcontainer-features/pmx-cli`), which uses `eget`
from `zyedidia-eget`. Persona symlinks `pve`, `pbs`, and `pdm` are also on
`PATH`. Pin is currently **v0.6.1**.

```bash
pmx --help
pve --help
```

## Cursor Agent CLI

The DevContainer installs the Cursor Agent CLI via
`ghcr.io/vymarkov/devcontainer-features/cursor-agent` (also requires
`zyedidia-eget`). The binary is reinstalled on each rebuild; `~/.cursor` is
persisted with a named volume. Pin is currently **2026.09.08-6caf4ff**.

```bash
agent --version
cursor-agent --version
```

## TrueNAS (`midclt`)

The DevContainer installs the official TrueNAS websocket client (`midclt`) via
the `truenas-cli` feature (`ghcr.io/vymarkov/devcontainer-features/truenas-cli`).
Credentials live in `.env` (gitignored):

- `TRUENAS_API_URL` — websocket URI (`wss://<host>/api/current`)
- `TRUENAS_USERNAME` — user the API key belongs to (required by the TS-26 client)
- `TRUENAS_API_KEY` — raw key (`{id}-{secret}`) or path to a key file

> For diagnosing a stuck/failing TrueNAS app (Plex, qBittorrent, etc.) — reading
> `app_lifecycle.log`, finding the failing job, known failure patterns — see
> `docs/truenas-troubleshooting.md`.

### Calling the server

Against TrueNAS **25.10** with the current DevContainer client (**TS-26 beta**),
authenticated calls need TLS, username, PLAIN auth, and (for self-signed certs)
`--insecure`:

```bash
set -a && source .env && set +a

# connectivity only — does not prove the API key works
midclt -u "$TRUENAS_API_URL" ping

# authenticated call (working pattern for this lab)
midclt -u "$TRUENAS_API_URL" \
  -U "$TRUENAS_USERNAME" \
  -K "$TRUENAS_API_KEY" \
  --plain --insecure \
  call system.info
```

Useful examples:

```bash
# list filesystem datasets (compact)
midclt -u "$TRUENAS_API_URL" -U "$TRUENAS_USERNAME" -K "$TRUENAS_API_KEY" \
  --plain --insecure \
  call pool.dataset.query \
  '[["type", "=", "FILESYSTEM"]]' \
  '{"select":["name","used.parsed","available.parsed","mountpoint","quota","refquota"]}'

# installed apps and bind mounts
midclt -u "$TRUENAS_API_URL" -U "$TRUENAS_USERNAME" -K "$TRUENAS_API_KEY" \
  --plain --insecure \
  call app.query '[]' '{"select":["name","state","active_workloads"]}'
```

### Gotchas (from lab use)

- Prefer **`wss://…/api/current`**. On TrueNAS 25.04+, API keys used over
  insecure `ws://` can be **auto-revoked**; reset the key in the UI after that.
- `midclt` does **not** read the API key from an env var by itself — pass `-K`
  (and `-U`). Exporting `TRUENAS_API_*` only helps shell expansion.
- TS-26 `midclt` defaults to SCRAM; TrueNAS before 26 needs **`--plain`**.
- Self-signed NAS certs need **`--insecure`** (or install the CA in the trust store).
- `ping` can succeed without auth; treat `call …` login errors as the real check.
- Do not set a dataset `quota`/`refquota` below current used space.

## What NOT to do

- Do not commit `.env`, `terraform.tfvars`, or any decrypted secrets.
- Do not apply `terraform/` (production Neon backend) against the local Talos cluster; use `terraform-dev/`.
- Do not hardcode `count = 0` or `count = 1` — use the enable variable.
- Do not create `kubernetes_namespace` resources for Helm-managed namespaces.
- Do not put `conn_str` in `backend.tf`.
- Do not run `terraform` outside `devbox shell` — tool versions will differ.
- Do not add Mullvad exit node IPs to `tailscale_acl` without verifying they
  are still active nodes in the tailnet.
- Do not authenticate to TrueNAS with `ws://` when using user-linked API keys.
