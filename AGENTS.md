# AGENTS.md — k8s-homelab

Agent guidance for working in this repository.

Homelab Kubernetes infrastructure managed with Terraform, ArgoCD, and k3s.
The cluster runs on Hetzner Cloud nodes connected via Tailscale.
Secrets are encrypted with SOPS + age.

**Read before you work on these areas** (lazy-loaded detail, moved out of this file):

| Topic | File |
| --- | --- |
| Toolchain, Docker engine per environment, Proxmox `pmx`, Cursor CLI | [docs/agents/environment.md](docs/agents/environment.md) |
| Argo CD apps, `root` field-manager conflict recovery, SSO, MCP | [docs/agents/argocd.md](docs/agents/argocd.md) |
| Shared `platform-apps` / `platform-system` review checklist (ADR-019) | [docs/agents/shared-namespaces.md](docs/agents/shared-namespaces.md) |
| Day-2 secret exceptions (Backstage, Verdaccio, ARC runners, Hermes, T3 relay) | [docs/agents/secret-exceptions.md](docs/agents/secret-exceptions.md) |
| Cluster prerequisites (HPA/metrics-server, known cases table) | [docs/agents/cluster-prereqs.md](docs/agents/cluster-prereqs.md) |
| Writing or updating an ADR | [docs/agents/adr-guidelines.md](docs/agents/adr-guidelines.md) |
| Local k3d cluster and Tailscale certificate (Let's Encrypt) limits | [docs/agents/tailscale-certificates.md](docs/agents/tailscale-certificates.md) |

## Toolchain

All tools are pinned in `devbox.json`. Always run commands inside `devbox shell`
or prefix with `devbox run --`. Docker engine startup differs per environment
(DevContainer / Cloud Agent / host) — see `docs/agents/environment.md`.

## Local Kubernetes testing

Pick the cluster by purpose:

| Purpose | Tool | Notes |
| --- | --- | --- |
| `kubectl`, Helm, Argo CD smoke tests, Terraform via `examples/complete/` | **`k3d`** via `just k3d-up` | [docs/k3d-dev-cluster.md](docs/k3d-dev-cluster.md), [docs/testing/ui-checks.md](docs/testing/ui-checks.md) |
| Production-like homelab | **k3s** (`hetzner-k3s`) | Not for disposable agent testing |

Rules for agents:

- GitOps under test: `argocd/root-app.yaml` → `argocd/bootstrap/` (ApplicationSet)
  → `argocd/config/features.yaml` plus `features.<profile>.yaml` (`enabled` /
  `sourcePath`; overlays may set `name`, `enabled`, and optional
  `valueFiles`). Private GitHub
  from inside the cluster may need a git mirror or repo credentials; CNPG CRs
  stay OutOfSync until operator CRDs exist.
- **Reuse the running k3d cluster; never recreate it or its Tailscale
  Ingresses to get a clean state.** Each Tailscale Ingress hostname needs a
  Let's Encrypt certificate, and issuance is rate-limited. Read
  [docs/agents/tailscale-certificates.md](docs/agents/tailscale-certificates.md)
  before `just provision`, an Argo revision change, or disabling and
  re-enabling an app that owns an Ingress.
- **Required live k3d verify:** Before calling an implement PR, plan, or
  day-2 app change **done**, run a live check on the local **k3d** cluster
  (`just k3d-up` → `eval "$(just k3d-env)"` → Terraform via
  `examples/complete/` only). Helm template, `kubeconform`, unit scripts, and
  CI alone are not enough. Prove the change on the cluster: relevant Argo apps
  Synced/Healthy (or equivalent rollout Ready), plus a smoke that exercises
  the new behavior (HTTP/API, sync, or the feature’s happy path). Record
  evidence in the PR (commands + outcome); do not commit secrets, OTP, or age
  keys. If Docker/k3d is unavailable, **stop** and say so — do not claim
  success offline. Owner may waive a sub-check in writing with a reason; a
  silent skip is not a pass. Wire new apps through `examples/complete/main.tf`
  **enabled by default** (literal `true`; see **Examples wrappers** and
  “Adding a new Helm release”).
- After the sandbox is provisioned, Tailscale UI login (Pocket ID email OTP
  via Mailpit) is [docs/testing/ui-checks.md](docs/testing/ui-checks.md). Run
  those checks on the tailnet worker, not the cloud box. `mailpit_enabled`
  defaults true in `examples/complete/` (k3d SMTP catcher for UI OTP; set
  false to skip). Use `devbox run just mailpit-otp` (just must run inside
  devbox so k3d is on PATH; do not log its stdout).
  Playwright for those checks is pinned: `@playwright/mcp@0.0.83` and
  `playwright@1.56.1` / image `mcr.microsoft.com/playwright:v1.56.1-noble`.

## Environment setup

1. Copy `.env.example` → `.env` and fill in values (never commit `.env`).
2. `terraform/` is a reusable module and declares **no backend** (issue #124).
   State/backend config (e.g. Neon `pg`, with `PG_CONN_STR`) lives in the root
   module of each deployment, not here.
3. Prod tfvars and secrets live in the private `homelab-infra` repo, not here.
4. Run `init`/`plan`/`apply` from a root module that consumes `terraform/`
   (e.g. `examples/complete/`, or the private deployment repo), not from
   `terraform/` itself. `terraform -chdir=terraform validate` needs
   `init -backend=false`.

## Secrets

- Prod tfvars (SOPS-encrypted) live in the private `homelab-infra` repo. A
  decrypted `terraform.tfvars` is gitignored — never commit it.
- age keys live in `~/.config/sops/age/keys.txt` locally; in CI use the
  `SOPS_AGE_KEY` GitHub Actions secret.
- Do not add a `backend` block to `terraform/` — it is a module; backends belong
  in the consuming root module.
- Exception: `examples/disaster-recovery/.env` is **committed on purpose** with
  fixed, non-production DR test keys (Garage/S3 plus its AWS aliases). It is
  the single source for Compose `env_file`, Just `dotenv-load`, and the DR
  scripts. Never put real credentials there.

### Day-2 app secrets (hard rule — ADR-005)

When deploying apps to Kubernetes, **app secrets MUST always go through the
SOPS Secrets Operator** (`isindir/sops-secrets-operator`):

1. Commit **encrypted `SopsSecret` CRs** (isindir CRD) under Argo-synced paths —
   not arbitrary encrypted Secret YAML (that is KSOPS, not this operator).
2. Apps consume materialized Secrets via `secretKeyRef` / `envFrom` /
   `existingSecret`.
3. **Never** inline passwords into Helm values in Git or Terraform for day-2
   apps.

Documented exceptions only: age private key bootstrap (TF/one-shot, never
Git); temporary TF seeding until the operator is Healthy (Phase B/C); offline
encrypted tfvars in the private deployment repo; and the TF-seeded Secrets for Backstage (ADR-018),
Verdaccio (ADR-026), ARC runners (ADR-027), Cloudflare (ADR-036), Hermes
(ADR-029) and the T3 relay mint key (ADR-039). Details and where each value comes from:
[docs/agents/secret-exceptions.md](docs/agents/secret-exceptions.md).
Do not add another exception without asking.

### Reloader (hard rule — ADR-015)

Stakater Reloader restarts pods when an opted-in Secret or ConfigMap is
**created or updated**. `autoReloadAll` is **false** — workloads reload only
when their own Deployment / StatefulSet / DaemonSet names the object.
Reloader watches only `homepage` and `platform-apps`
(`argocd/platform/reloader/values.yaml`). Prefer those namespaces for apps
that need reloads; do **not** add a namespace to Reloader’s list unless it
always exists (a missing listed ns fails `platform-reloader` sync). Do **not**
copy Reloader’s Role onto another SA.

**Always** wire Reloader when an app consumes a Secret or ConfigMap
(`secretKeyRef`, `envFrom`, volume mount, `existingSecret`, chart
`extraEnvFrom`, etc.) — including TF-seeded OIDC/public config and
SopsSecret-materialized Secrets. Ship the annotations in the same PR that
adds or changes the mount:

1. Put annotations on the **workload object metadata** (Deployment /
   StatefulSet / DaemonSet), **not** the pod template. Chart knobs vary
   (`annotations`, `deploymentAnnotations`, raw `deployment.yaml`).
2. List every Secret the workload reads:
   `secret.reloader.stakater.com/reload: "name-a,name-b"`.
3. List every ConfigMap the workload reads:
   `configmap.reloader.stakater.com/reload: "name-c"`.
4. When you add or rename a Secret/ConfigMap later, **update the annotation
   list** in the same change. Omitting a name means no roll on create/update.
5. Do not use `reloader.stakater.com/auto` or `search`/`match`. ApplicationSet
   already ignores Reloader’s `last-reloaded-from` annotation for every app.

Examples: Homepage (`homepage-oidc`), Backstage, Verdaccio, One-Time Secret,
Hermes (`hermes-leader` / `hermes-config`).

## Terraform conventions

These rules are documented in full in `docs/best-practices/terraform-k8s.md`:

### Namespace creation
Use `create_namespace = true` on `helm_release`. Do **not** create a separate
`kubernetes_namespace` resource unless the namespace is shared by multiple
releases or requires special labels/annotations.

Exceptions (`helm_release` `create_namespace = false` so Terraform can create
Secrets in the namespace first): `sops` (`sops-secrets-operator.tf`),
PostgreSQL (namespace created separately; `create_namespace` omitted), and
`garage` (namespace `garage`, `helm_release.garage` in
`terraform/object-storage.tf`). Local Helm charts still follow the
`helm/charts/` version-bump rule; this exception is only the namespace.

Shared namespaces (ADR-019): new apps go into `platform-apps` (apps people
open) or `platform-system` (things other apps depend on). Terraform owns both
in `terraform/namespaces.tf` with no `count`, no flag and no `prevent_destroy`.
Reference them as `kubernetes_namespace_v1.platform_apps.metadata[0].name`,
never by literal or `local.platform_*_namespace`. A shared namespace has no
runtime Secret isolation — **run the review checklist in
[docs/agents/shared-namespaces.md](docs/agents/shared-namespaces.md) for every
change there.** Operators whose CRs carry finalizers never go there; each gets
its own `<operator>-system` namespace.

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

### Variable naming
- Component toggle: `<component>_enabled` (bool, default `false`)
- Namespace local: `<component>_namespace`
- Sensitive vars: mark `sensitive = true`

### Examples wrappers (hard rule)

**`examples/complete/` always enables apps by default.** When wiring a new
day-2 / platform app into the k3d wrapper, set its module input to on in
`examples/complete/main.tf` with a **literal** (`foo_enabled = true`), not a
new wrapper variable defaulted false. Pair that with the k3d Argo profile /
roster so the workload is on too. Secrets still come from
`local.secrets` / `secrets.enc.yaml`.

**Ask the human before adding any new `variable` block under `examples/`**
(especially `examples/complete/variables.tf`). Do not invent new toggles or
passthrough vars for the k3d wrapper without explicit approval. New
root-module variables in `terraform/variables.tf` (default `false` for prod
safety) and `examples/disaster-recovery/` (usually off) are fine; the complete example
stays thin and **on**.

Exceptions (keep off or gated unless the human says otherwise): greenfield
chicken-egg flags (`argocd_root_app_enabled`, `tailscale_dnsconfig_enabled`,
`pocketid_oidc_enabled` sequencing in README), shared cross-cluster names
(`github_actions_runners_enabled`), and anything the ADR marks opt-in for
k3d. Ask before adding another exception.

### Local Helm charts (`helm/charts/`)
Any change under `helm/charts/**` must bump that chart's `Chart.yaml`
`version`. The provider does **not** diff rendered templates, so an
unbumped template edit can plan as No changes. Do **not** set
`helm_release.version` in HCL: for a local chart, hashicorp/helm **3.1.1**
reads `version` from `Chart.yaml` (`ModifyPlan`). A mismatched
`helm_release.version` pin **fails plan** (`Planned version is different
from configured version`). Do **not** set `upgrade_install = true` (the
plan then uses the installed version, not `Chart.yaml`). CI: `.github/workflows/helm-charts.yaml` runs `helm lint`, `helm template`,
and a version check that loops over every changed `helm/charts/*/`
directory; a chart with no `Chart.yaml` on `master` passes (the PR that
adds the chart). That job uses `fetch-depth: 0` and fetches `master`.

### Pocket ID per-app gate (issue #109)

**Always gate a dedicated Pocket ID group behind its app's enable flag.**
`pocketid_oidc_enabled` alone must **not** create a group/client/Secret for
an app that is not deployed. Gate `pocketid_group`, `pocketid_client`, the
TF-seeded `kubernetes_secret_v1`, and the outputs on
`var.pocketid_oidc_enabled && var.<app>_enabled` (add `<app>_enabled`, default
`false`, if missing — [issue #109](https://github.com/vymarkov/k8s-homelab/issues/109)).
Keep exactly one always-created **seed group** (created whenever
`pocketid_oidc_enabled` is true) and anchor every consumer group's
`depends_on` to it, so any subset of apps can be enabled without losing the
first-auth 401-race serialization (ADR-006, `terraform/pocketid-oidc.tf`).

## Adding a new Helm release

1. Create `terraform/<component>.tf`.
2. Add `<component>_enabled` variable to `variables.tf`.
3. Declare namespace in a `locals {}` block inside the new file.
4. Gate all resources with `count = var.<component>_enabled ? 1 : 0`.
5. Use `create_namespace = true` on the `helm_release`.
6. Update `TODO.md` to mark the item done.
7. Wire the variable through `examples/disaster-recovery/main.tf` if it should participate in DR tests, and through `examples/complete/main.tf` for local k3d. **Do not** add a new `examples/complete` variable unless the human approved it (see **Examples wrappers**); use a literal `*_enabled = true` in `main.tf` so the complete example enables the app by default.

## ArgoCD applications

Full detail (bootstrap, `root` SSA recovery, SSO, MCP):
[docs/agents/argocd.md](docs/agents/argocd.md). Hard rules:

- Do **not** change the `root` Application with plain `kubectl patch` /
  `kubectl edit` — it registers field manager `kubectl-patch` and the next
  `terraform apply` / `just provision` fails. Recovery steps are in the doc.
- **Prefer Git over scripts for GitOps state** (ADR-033): edit a committed
  file and let Terraform/Argo apply it; runtime `kubectl`/`yq`/`patch`
  mutators are a last resort, temporary, with a documented revert.
- Toggle day-2 apps via `enabled` in `argocd/config/features.yaml` (or a
  profile overlay), not by deleting Application files. Keep TF-owned platform
  chart entries (`platform-sops-secrets-operator`) `enabled: "false"`.
- Do **not** reintroduce **day-2 apps** as Terraform `kubernetes_manifest`
  (CRD chicken-egg; ADR-003). The **root** Application is the only exception.

### PostgreSQL backups (always check)

Before calling postgres backup work done, verify these paths exist in Git and
are covered by ApplicationSet (`platform-cnpg-cluster` → `argocd/postgresql/`):

| Kind | Path | Notes |
|------|------|--------|
| CNPG `ScheduledBackup` | `argocd/postgresql/scheduled-backup.yaml` | Logical backup (~3 AM); needs TF `postgresql_backup_enabled` + S3 secret |
| CNPG `Backup` (optional/manual) | `argocd/postgresql/backup.yaml` | On-demand style CR |

## Cluster prerequisites

For **each** new or newly enabled Kubernetes resource, ask whether it needs a
cluster-side controller, APIService, CRD, CSI, webhook or addon that this
change does not install. If yes, **verify on the live target kubecontext**
before claiming it works (“object exists in plan” ≠ “feature works”); if
missing, keep it off or plan an owned install. Known cases (HPA needs
metrics-server, etc.): [docs/agents/cluster-prereqs.md](docs/agents/cluster-prereqs.md).

## Cluster provisioning

The homelab cluster is created with `hetzner-k3s` (cluster config moved to private infra repo).
Worker nodes join via Tailscale (see [docs/k3s-node-setup.md](docs/k3s-node-setup.md#adding-a-k3s-worker-node-ubuntu-2404)
for the full join procedure).

Local Kubernetes is k3d: `just k3d-up` ([docs/k3d-dev-cluster.md](docs/k3d-dev-cluster.md)).
Apply Terraform against it through `examples/complete/` (local backend). Do not
point `terraform/` (production `pg` backend) at that cluster.

**Order matters:** Docker up → `just k3d-up` must finish → `eval "$(just k3d-env)"`
→ `kubectl get nodes` shows `Ready` → only then
`terraform -chdir=examples/complete init/plan/apply`. `terraform/` is a
backend-free module; never run it directly against this cluster. See
[docs/k3d-dev-cluster.md](docs/k3d-dev-cluster.md).

## GitHub Actions

CI workflow provisions a test cluster on every push to `main` to validate the
Terraform configuration end-to-end. The `SOPS_AGE_KEY` secret must be set in
the repository for secret decryption to work in CI.

Forks run workflows via repository Variables (`RUNNER_LABEL`, `ENABLE_*`); never
hard-code `gha-runners`, `k3d-runner` or an owner in `.github/workflows/`
(`scripts/check-fork-safe-workflows.sh` enforces it). See
[docs/forking.md](docs/forking.md).

### When to skip CI (`[skip ci]`)

- **Skip when no pipeline result is expected.** If you will not look at the CI
  pipelines for a commit (work in progress, intermediate commits, notes or
  docs-only changes you will verify later), end the subject with `[skip ci]`
  to save runner time. When in doubt, do not skip.
- **Always run CI when the work is considered ready for code review.** Before
  you mark a PR ready or ask for review, push without `[skip ci]`, wait for
  the checks and fix the failures. Do not hand work to review on a head commit
  that never ran CI.
- GitHub skips a push if any commit in it carries the marker, and skips a PR's
  checks when its head commit does. Keep skipped commits out of the final
  push: finish with a normal commit pushed on its own (empty if nothing is
  left to change: `git commit --allow-empty -m "ci: run checks"`).
- A skipped head commit leaves required checks pending, so the PR cannot merge
  until a normal commit has run them.
- Run the local equivalents first (the scripts in
  `.github/workflows/homepage-checks.yaml`, `npx commitlint`), so a skip never
  hides a failure that CI would have caught.
- The marker still sits inside a conventional-commit subject
  (`type(scope): description [skip ci]`); the whole header must stay within
  commitlint's 100-character limit.

## What NOT to do

Beyond the hard rules above:

- Do not commit `.env`, `terraform.tfvars`, or any decrypted secrets
  (exception: the fixed test-only `examples/disaster-recovery/.env`).
- Do not hardcode `count = 0` or `count = 1` — use the enable variable.
- Do not create `kubernetes_namespace` resources for Helm-managed namespaces.
  Exceptions: namespaces Terraform writes into before Argo syncs (for example
  `coder`, `homepage`, `pocket-id`); the shared `platform-apps` /
  `platform-system` (ADR-019, `terraform/namespaces.tf` only); `garage`
  (`helm_release.garage` sets `create_namespace = false`); and TF-owned
  `arc-systems` / `arc-runners` (ADR-027, `github_actions_runners_enabled`;
  Argo `createNamespace: "false"`; `arc_runners` `depends_on` `arc_systems`
  so runners destroy first); `cloudflare-operator-system` (ADR-036, always
  created in `terraform/cloudflare.tf`; Argo `createNamespace: "false"`).
- Do not run `terraform` outside `devbox shell` — tool versions will differ.
- Do not add Mullvad exit node IPs to reusable Terraform modules.
- Do not use kind for a local cluster. Use **k3d**
  (`just k3d-up`) for kubectl and `examples/complete/`.
- Do not recreate the k3d cluster, or delete or rename a Tailscale Ingress, to
  get a clean state ([docs/agents/tailscale-certificates.md](docs/agents/tailscale-certificates.md)).
