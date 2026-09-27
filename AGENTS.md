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

Key tools: `terraform 1.15.0`, `kubectl 1.33.3`, `helm 3.19.1`, `sops 3.11.0`,
`age 1.3.1`, `argocd 3.1.9`, `talosctl 1.13.4`, `k9s`, `kubectx`, `yq`,
`docker-client 27.4.1`.

`docker-client` is the CLI (talks to `/var/run/docker.sock`). The engine is
started by the documented environment, not by `devbox` itself:

- **DevContainer** — Docker-in-Docker feature + `runArgs: ["--init", "--privileged"]`.
  `postStartCommand` / `wait-for-docker.sh` block until `docker info` works.
- **Cloud Agent** — `install.sh` apt-installs `docker.io`; `start-docker.sh`
  (environment.json `start`) launches `dockerd` with `setsid --fork` (no
  systemd) and waits for `docker info`. Privileged Ubuntu VMs can run this;
  if `start` is skipped, run `bash .cursor/start-docker.sh`.
- **Host macOS/Windows** — start Docker Desktop yourself. `start-docker.sh`
  cannot launch Desktop; it no-ops if `docker info` already works.

`talosctl` drives the disposable local Talos cluster used for **Terraform
development** via `terraform-dev/` (see Cluster provisioning). It depends on
`docker-client` since that cluster runs as Docker containers.

## Local Kubernetes testing

Two local cluster paths — pick by purpose:

| Purpose | Tool | Notes |
| --- | --- | --- |
| Argo CD / GitOps manifest smoke tests (ApplicationSet, `features.yaml`, sync) | **`k3d` (default)** | Short-lived: create → apply/test → delete |
| Iterate on Terraform against a live API | **Talos** via `./scripts/talos_cluster.sh` + `terraform-dev/` | See [docs/talos-dev-cluster.md](docs/talos-dev-cluster.md) |
| Production-like homelab | **k3s** (`hetzner-k3s`) | Not for disposable agent testing |

Rules for agents:

- For validating `argocd/` wiring, **use k3d by default**. Do not use kind
  unless k3d cannot run. Do not spin up Talos only to test Argo YAML.
- Prefer short-lived k3d clusters; do not leave orphans on shared machines.
- GitOps under test: `argocd/root-app.yaml` → `argocd/bootstrap/` (ApplicationSet)
  → `argocd/config/features.yaml` (`enabled` / `sourcePath`). Private GitHub
  from inside the cluster may need a git mirror or repo credentials; CNPG CRs
  stay OutOfSync until operator CRDs exist.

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

### Day-2 app secrets (hard rule — ADR-005)

When deploying apps to Kubernetes, **app secrets MUST always go through the
SOPS Secrets Operator** (`isindir/sops-secrets-operator`):

1. Commit **encrypted `SopsSecret` CRs** (isindir CRD) under Argo-synced paths —
   not arbitrary encrypted Secret YAML (that is KSOPS, not this operator).
2. Apps consume materialized Secrets via `secretKeyRef` / `envFrom` /
   `existingSecret`.
3. **Never** inline passwords into Helm values in Git or Terraform for day-2
   apps.

Exceptions (document clearly when they apply):

- **Age private key** for the operator itself = permanent TF / documented
  one-shot bootstrap (**never in Git**; bootstrap forever / DR re-seed).
- **Until the operator is Healthy** (ADR-005 Phase B/C), temporary TF secret
  seeding remains allowed for **migration only**.
- **Offline SOPS + age** for `terraform/terraform.enc.tfvars` stays as today
  (not an in-cluster path).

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
3. Declare namespace in a `locals {}` block inside the new file.
4. Gate all resources with `count = var.<component>_enabled ? 1 : 0`.
5. Use `create_namespace = true` on the `helm_release`.
6. Add node selector if the workload uses PVCs.
7. Update `TODO.md` to mark the item done.
8. Wire the variable through `terraform-dr/main.tf` if it should participate in DR tests, and through `terraform-dev/main.tf` if it should be testable on the local Talos cluster.

## ArgoCD applications

Bootstrap ([ADR-003](docs/decisions/ADR-003-two-command-platform-bootstrap.md)):

1. `terraform apply` — **platform** (Argo CD, Tailscale, Longhorn,
   sops-secrets-operator + age key Secret, bootstrap Secrets, cloud APIs) and,
   when `argocd_root_app_enabled` (default `true`), the **root** Application
   from `argocd/root-app.yaml` via `kubernetes_manifest.argocd_root`
2. Break-glass: `kubectl apply -f argocd/root-app.yaml` if the TF flag is off

Greenfield: `kubernetes_manifest` needs Application CRDs at plan time — apply
Helm first (`-target=…helm_release.argocd` or `argocd_root_app_enabled=false`),
then full `terraform apply`.

Day-2 apps are toggled in Git (ADR-002, amended by ADR-003 for platform ownership):

- `argocd/root-app.yaml` → syncs `argocd/bootstrap/` (ApplicationSet only)
- `argocd/config/features.yaml` — `enabled` / `autoSync` / `sourcePath` / `wave`
- Workload paths under `argocd/` (and stubs under `argocd/apps/stubs/`)
- Keep TF-owned platform chart entries (`platform-sops-secrets-operator`,
  `platform-longhorn`) `enabled: "false"` while Terraform owns those Helm
  releases. CNPG operator is Argo-owned (`platform-cnpg-operator` enabled).

Prefer flipping `enabled` in `features.yaml` over deleting Application files.
Disabling an app preserves cluster resources (`preserveResourcesOnDeletion`);
full uninstall (e.g. Longhorn) is a separate explicit step.

Do **not** reintroduce **day-2 apps** as Terraform `kubernetes_manifest` (CRD
chicken-egg on first apply; ADR-003). The **root** Application is the allowed
exception. Platform Secrets/Helm stay in Terraform.
Day-2 app credentials: follow ADR-005 / Secrets — encrypted `SopsSecret` CRs
via the SOPS Secrets Operator; do not put plaintext passwords in Argo Helm
values. `features.yaml` will gain operator (and optional secrets-path) entries
in implement PRs; schema stays the same.

### Argo CD SSO (Dex + GitHub)

See [ADR-004](docs/decisions/ADR-004-argocd-dex-github-sso.md). Create a GitHub
OAuth App (callback `https://argocd.<tailnet>.ts.net/api/dex/callback`), put
client ID/secret in SOPS tfvars, set `argocd_dex_github_enabled = true` and
`argocd_dex_github_admins = ["<github-username>"]`, then `terraform apply`.
Local `admin` remains break-glass. OAuth Apps cannot be created via Terraform.

### Argo CD MCP (Cursor)

See [docs/argocd-mcp-cursor.md](docs/argocd-mcp-cursor.md). Project
`.cursor/mcp.json` + `.env` (`ARGOCD_BASE_URL`, `ARGOCD_API_TOKEN`). Generate
a token for the Terraform-managed `cursor-mcp` account (UI or CLI).

### PostgreSQL backups (always check)

Before calling postgres backup work done, verify these paths exist in Git and
are covered by ApplicationSet (`platform-cnpg-cluster` → `argocd/postgresql/`):

| Kind | Path | Notes |
|------|------|--------|
| CNPG `ScheduledBackup` | `argocd/postgresql/scheduled-backup.yaml` | Logical backup (~3 AM); needs TF `postgresql_backup_enabled` + S3 secret |
| CNPG `Backup` (optional/manual) | `argocd/postgresql/backup.yaml` | On-demand style CR |


## Cluster provisioning

The homelab cluster is created with `hetzner-k3s` using `hetzner/hetzner-cluster.yaml`.
Worker nodes join via Tailscale (see README for the full join procedure).
NixOS nodes are excluded from Longhorn — label only non-NixOS nodes with
`longhorn.io/node=true` and `node.longhorn.io/create-default-disk=true`.

To iterate on Terraform locally, create a disposable Talos cluster with
`./scripts/talos_cluster.sh up` and apply `terraform-dev/` (local backend).
See [docs/talos-dev-cluster.md](docs/talos-dev-cluster.md). Do not point
`terraform/` (production `pg` backend) at that cluster.

**Order matters:** Docker up → `./scripts/talos_cluster.sh up` must finish
completely (nodes `Ready`) → `eval "$(./scripts/talos_cluster.sh env)"` →
only then `terraform -chdir=terraform-dev init/plan/apply`. Never run any
`terraform-dev` command before `up`/`status` shows `Ready` nodes, and never
run `terraform/` (production Neon `pg` backend) against this cluster. See
the "Order of operations" section in
[docs/talos-dev-cluster.md](docs/talos-dev-cluster.md) for the full
sequence including teardown order.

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

Credentials live in `.env` (gitignored): `PMX_TOKEN_ID`, `PMX_TOKEN`. Contexts are
typically under `~/.config/pmx/config.yml`. Lab TLS often needs `--insecure`.

## Talos on Proxmox (`terraform-talos/`)

Parallel cluster (does **not** replace Hetzner k3s). Terraform root module under
`terraform-talos/` provisions 1 control plane + 3 worker VMs on Proxmox, bootstraps
Talos, and writes `kubeconfig-talos` + `talosconfig` (gitignored). State uses the
pg backend with `schema_name = "talos"`. See [`terraform-talos/README.md`](terraform-talos/README.md).

```bash
devbox run -- terraform -chdir=terraform-talos init
devbox run -- terraform -chdir=terraform-talos plan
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

### TrueNAS catalog apps vs. native app configuration

When evaluating or implementing a TrueNAS SCALE community/catalog app
(via Terraform `truenas_app` values, `midclt`, or the UI), agents MUST
compare two distinct surfaces before assuming a feature is available:

- what can be configured through the TrueNAS app **`values` / `questions.yaml`
  / catalog schema** (i.e. what the chart author exposed as app config), versus
- what the **application itself** supports for configuration independent of
  the deployment platform (official upstream docs, environment variables,
  config file, admin UI).

The catalog schema is frequently a strict subset of what the upstream app
supports — do not assume TrueNAS `values` cover a feature just because the
app documents it upstream. Concretely:

1. Read the catalog app's `questions.yaml` / rendered `values` schema (via
   `midclt call catalog.get_item_details` or the app's edit form in the UI)
   *before* claiming a setting is or isn't configurable through TrueNAS.
2. Read the upstream app's own docs/config reference to see the full set of
   options it supports, independent of any packaging.
3. If a feature exists upstream but has no corresponding catalog `values`
   field, **document the gap explicitly** (in the PR description, ADR, or a
   code comment) rather than silently assuming TrueNAS handles it. State the
   gap in terms of: what's missing, what native workaround exists (env var
   injection, mounting a custom config file, using an admin API/UI), and any
   consequence (e.g. hand-editing a config file usually locks the
   corresponding section out of the app's own admin UI going forward).
4. Prefer the native/upstream configuration path (or a deliberate, documented
   workaround) over inventing a TrueNAS-values-only solution that doesn't
   actually exist in the catalog schema.

See `docs/decisions/ADR-001-truenas-immich-terraform.md` for a worked example
of validating `values` against `questions.yaml` before implementation.

## Architecture Decision Records (ADRs)

ADRs live in `docs/decisions/`. When writing or updating an ADR:

- **License / edition gate:** Before an ADR depends on a product feature,
  confirm it exists on the **edition this lab runs** (vendor docs/pricing).
  Record edition + source in Context. Higher tier only → defer, or an
  explicit upgrade exception. **Coder:** CE = one external auth provider;
  multiple need Premium — see [external auth](https://coder.com/docs/admin/external-auth).

When writing or updating an ADR for an app that needs authentication:

- **Consider OIDC up front** (e.g. via the lab's Pocket ID instance) as part
  of the "Decision" and "Consequences" sections, even if the initial scope
  excludes it — future agents need to know whether OIDC was considered and
  why it was deferred, not discover it was never evaluated.
- **Lab IdP + deploy order (ADR-006):** Pocket ID is the default lab IdP,
  delivered as Argo CD Application `platform-pocket-id` (not Terraform Helm)
  on **shared CNPG PostgreSQL** (`Database` CR + role, Atuin-style; no
  SQLite). Keep OIDC-required apps `enabled: "false"` until identity is
  Healthy (`features.yaml` waves **4** = Pocket ID DB, **5** = IdP are
  conventions only — ApplicationSet does not serialize cross-app health).
  Consumers use wave **≥ 10**. See
  `docs/decisions/ADR-006-pocket-id-oidc-deploy-order.md` — do not stop at
  “consider OIDC” without the order / Postgres rules.
- **Per-app Pocket ID group + OIDC client (default):** When OIDC via Pocket
  ID is in scope (or deferred but planned), the ADR must specify a
  **dedicated user group** (e.g. `immich-users`, `coder-users`) and a
  **dedicated OIDC client** for that app only, with the group assigned via
  `allowed_user_groups` (or the Pocket ID UI equivalent). Prefer Terraform
  Layer 3 (`terraform/pocketid-oidc.tf`, `pocketid_oidc_enabled`) once the
  IdP is Healthy; otherwise document UI provisioning. For in-cluster consumers
  created by the same TF root (e.g. Coder), seed `kubernetes_secret_v1` from
  provider outputs (not a Git SopsSecret). Other apps may still use encrypted
  `SopsSecret` (ADR-005). Name the planned group,
  client id, and callback URIs in the ADR; note that users must be added to
  the group or they cannot use the restricted client (see
  `docs/oidc-pocket-id.md`). Do **not** reuse another app’s client or an
  unrestricted “all users” client without an **explicit ADR exception**.
- **Coder platform (ADR-007):** self-hosted Coder (workspaces) via Argo at
  sync-wave **10**, after Pocket ID identity wave **5** when OIDC is in
  scope. UI login: **Pocket ID OIDC only** (no GitHub OAuth / social login
  for the Coder UI). Private clone (still open): Coder external auth
  (prefer GitHub App + user OAuth; interim fine-grained PAT OK). **TF
  exceptions (bootstrap/seed only — not day-2 Helm):** (1) namespace +
  Tailscale Ingress + `coder-public` ConfigMap (`coder_enabled`); (2)
  dedicated Pocket ID OIDC client + group for Coder when OIDC is in scope
  (Layer 3 TF seeds `Secret/coder-oidc`; not a Git SopsSecret); (3) optional interim GitHub PAT seed. Coder
  server Helm stays Argo (ADR-002/007). Never put plaintext PAT/client
  secrets in Helm values — use `SopsSecret` (ADR-005). Chart:
  `https://helm.coder.com/v2` `coder` (pin in `features.yaml`). See
  `docs/decisions/ADR-007-coder-platform-k8s.md`.
- Explicitly check and record:
  - Whether OIDC/SSO can be configured through the **catalog `values` /
    `questions.yaml`** for a TrueNAS app, or only through the app's own
    **admin UI or native config file** (see the TrueNAS catalog-vs-native
    guidance above — OIDC support is a common example of a gap between the
    two).
  - **Callback/redirect URL requirements** — most OIDC clients require
    HTTPS callback URLs, which has implications for reverse proxy/Tailscale
    Serve/Cloudflare Tunnel setup that must be called out even if those are
    out of scope for the current ADR.
  - **Dedicated Pocket ID group + client** — planned group name, client id,
    `allowed_user_groups` assignment, and how humans are added to the group
    (same pattern as Immich in `docs/oidc-pocket-id.md` / 
    `terraform/pocketid-oidc.tf`).
  - **Terraform implications**: if OIDC can only be set via a full
    application config file (not discrete catalog fields), note that
    Terraform can manage the file's contents but that hand-managing it
    typically **locks the corresponding settings out of the app's admin
    UI** — e.g. Immich has no native OIDC fields in `questions.yaml`; OIDC
    is only reachable by supplying a full config file via
    `IMMICH_CONFIG_FILE`, after which OAuth settings can no longer be
    edited from the Immich admin UI.
  - Any Pocket ID (or other OIDC provider) **connector setup quirks** —
    e.g. client ID/secret provisioning, required scopes, redirect URI
    format — so the next agent doesn't have to rediscover them.
- Capture these limitations and quirks directly in the ADR's "Consequences"
  or a dedicated "Authentication / OIDC" subsection, not just in a PR
  description, so the constraints survive after the PR is merged.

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
- Do not use kind as the default disposable cluster for Argo/GitOps tests —
  use **k3d** (see Local Kubernetes testing). Talos remains for `terraform-dev/` only.
- Do not inline day-2 app passwords into Helm values in Git or Terraform —
  use encrypted `SopsSecret` CRs + SOPS Secrets Operator (ADR-005). Exceptions:
  age private key bootstrap (TF/one-shot, never Git); temporary TF seeding only
  until operator Healthy (Phase B/C); offline `terraform.enc.tfvars` SOPS+age.
