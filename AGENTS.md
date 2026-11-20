# AGENTS.md — k8s-homelab

Agent guidance for working in this repository.

## Repository overview

Homelab Kubernetes infrastructure managed with Terraform, ArgoCD, and k3s.
The cluster runs on Hetzner Cloud nodes connected via Tailscale.
Secrets are encrypted with SOPS + age.

```
terraform/        # Helm releases and Kubernetes resources via Terraform
examples/disaster-recovery/          # Local k3d Postgres DR example (local backend)
examples/complete/    # Local wrapper for the k3d cluster (local state)
argocd/           # ArgoCD application manifests
hetzner/          # hetzner-k3s cluster config
nixos-config/     # NixOS node configuration
justfile          # Root helpers; imports examples/complete/justfile (k3d + provision)
scripts/          # SOPS helpers
devbox.json       # Pinned tool versions (terraform, kubectl, helm, sops, age, …)
```

## Toolchain

All tools are pinned in `devbox.json`. Always run commands inside `devbox shell`
or prefix with `devbox run --`.

Key tools: `terraform 1.15.0`, `kubectl 1.33.3`, `helm 3.19.1`, `sops 3.11.0`,
`age 1.3.1`, `argocd 3.1.9`, `k3d 5.9.0`, `talosctl 1.13.4`, `k9s`, `kubectx`,
`yq`, `docker-client 27.4.1`.

`docker-client` is the CLI (talks to `/var/run/docker.sock`). The engine is
started by the documented environment, not by `devbox` itself:

- **DevContainer** — docker-outside-of-docker (host / Coder sidecar `docker.sock`).
  `wait-for-docker.sh` blocks until `docker info` works.
- **Cloud Agent** — `.cursor/environment.json` uses the thin Dev Container
  image `ghcr.io/vymarkov/k8s-homelab/devcontainer:master` (user `node`).
  That image already has the devbox toolchain and DinD `dockerd`.
  `install.sh` refreshes devbox and dotfiles; `start-docker.sh`
  (environment.json `start`) launches `dockerd` with `setsid --fork` (no
  systemd) and waits for `docker info`. If `start` is skipped, run
  `bash .cursor/start-docker.sh`.
- **Host macOS/Windows** — start Docker Desktop yourself. `start-docker.sh`
  cannot launch Desktop; it no-ops if `docker info` already works.

`k3d` is the local Kubernetes cluster (`just k3d-up`). It runs
k3s in Docker, same distro as the homelab, and is the target for
`examples/complete/`. `talosctl` is for the Proxmox Talos cluster
(`terraform-talos/`).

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

Exceptions (document clearly when they apply):

- **Age private key** for the operator itself = permanent TF / documented
  one-shot bootstrap (**never in Git**; bootstrap forever / DR re-seed).
- **Until the operator is Healthy** (ADR-005 Phase B/C), temporary TF secret
  seeding remains allowed for **migration only**.
- **Offline SOPS + age** for `terraform/terraform.enc.tfvars` stays as today
  (not an in-cluster path).
- **Backstage GitHub token**: TF `Secret/backstage-github` (`platform-apps`,
  key `GITHUB_TOKEN`) reuses `argocd_github_token` (read-only repo token),
  same kind as `coder-github-external-auth`; no `GITHUB_TOKEN` in the
  Backstage SopsSecret ([ADR-018](docs/decisions/ADR-018-backstage.md) §5/§6).
- **Verdaccio S3 + htpasswd** (ADR-026): TF `Secret/verdaccio-s3` and
  `Secret/verdaccio-htpasswd` in `platform-apps`. Garage/Hetzner values are
  per-cluster so they cannot live in one git SopsSecret. Shared Garage
  bootstrap key in v1; no rotation. `verdaccio_htpasswd` is pre-built bcrypt
  (Terraform does not hash).
- **GitHub Actions runner PAT** (ADR-027): TF `Secret/gha-runner-github` in
  `arc-runners` (key `github_token`) from `gha_runner_github_token`. k3d:
  YAML `gha_runners.github_token` in the **committed** SOPS file
  `examples/complete/secrets.enc.yaml` (`examples/complete/main.tf` maps it).
  Prod: `gha_runner_github_token` in that cluster’s `terraform.enc.tfvars`.
  Fixed scale-set name `gha-runners` in Git values. `examples/complete`
  defaults the TF flag **false** and `features.k3d.yaml` omits ARC apps
  (shared name; opt-in). Enable on **one** cluster with
  `TF_VAR_github_actions_runners_enabled=true` plus both ARC entries in
  that profile overlay. Never Helm values.
- **Cloudflare API token** (ADR-036): TF `Secret/cloudflare-secrets` in
  `cloudflare-operator-system` (key `CLOUDFLARE_API_TOKEN`) from
  `cloudflare_api_token`, only when that var is set. Terraform also uses it
  (zone lookup, Atuin WAF rule), so it cannot be a SopsSecret. Unset in
  `examples/*`. Never Helm values.
- **Hermes Agent keys** (ADR-029): TF `Secret/hermes-leader` in
  `platform-apps` (`OPENROUTER_API_KEY`, `TELEGRAM_BOT_TOKEN`,
  `API_SERVER_KEY`) from `hermes_openrouter_api_key` /
  `hermes_telegram_bot_token` / `hermes_api_server_key`. k3d: YAML
  `hermes.*` in committed `examples/complete/secrets.enc.yaml`. Prod:
  those vars in that cluster’s `terraform.enc.tfvars`. Workload is Argo
  `hermes-roster`; never Helm values.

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

`terraform -chdir=terraform fmt` also parses `terraform.enc.tfvars` (SOPS
ciphertext) and fails with `Argument or block definition required`. That is
pre-existing, not a features-overlay change. Format listed `.tf` files
(`terraform fmt terraform/argocd.tf`) or decrypt first.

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

Shared namespaces ([ADR-019](docs/decisions/ADR-019-shared-platform-namespaces.md)):
new apps go into `platform-apps` (apps people open) or `platform-system`
(things other apps depend on). Terraform owns both in `terraform/namespaces.tf`
with no `count`, no flag and no `prevent_destroy`. Reference them as
`kubernetes_namespace_v1.platform_apps.metadata[0].name`, never by literal or
`local.platform_*_namespace` (exception to Namespace naming below: the local
carries no dependency, so create/destroy order breaks).
A shared namespace has no runtime Secret isolation: any pod in it can mount
any Secret in it, so review is the only wall. Check every change there:

- Every object an app creates or references is `<app>` or `<app>-*`
  (`kube-root-ca.crt` is fine): no other app's Secret, ConfigMap or
  ServiceAccount via `secretKeyRef`, `envFrom`, volumes, `imagePullSecrets`,
  `existingSecret` or `extraEnvVars*`.
- The Argo entry sets `createNamespace: "false"` and its own
  `serviceAccount.name: <app>`; no manifest sets another `metadata.namespace`.
  **Exception (ADR-026):** `app-verdaccio` is `sourceKind: directory` (own
  chart at `helm/charts/verdaccio`); the chart hard-codes ServiceAccount
  `verdaccio`. The ApplicationSet template cannot set `serviceAccount.name`.
- No two apps share a name, and no app key starts with `<other-key>-`.
- The namespaces live only in `terraform/namespaces.tf` (no `count` or
  `for_each`) and are referenced via
  `kubernetes_namespace_v1.platform_*.metadata[0].name`, not literals or locals.
- No operator whose CRs carry finalizers (see below); a CRD manifest or an
  operator chart in the entry is the sign to check.
- No Role or ClusterRole in the entry (including chart RBAC and
  `extraManifests`) that grants `get`, `list` or `watch` on `secrets` in the
  shared namespace, with no `resourceNames` limit to the app's own `<app>-*`
  Secrets; a wildcard resource or verb counts too.
  **Exception (ADR-019 / ADR-015 Decision 6, Vitaly 2026-10-25 «Так, робимо
  виключення для reloader»; 2026-10-26 «Даю дозвіл на всі три питання»):
  Stakater Reloader only.** Chart 2.2.18 namespaced Role (cannot be narrowed
  via values): `get`/`list`/`watch` Secrets and ConfigMaps;
  `list`/`get`/`update`/`patch` Deployments, DaemonSets, StatefulSets;
  `list`/`get` CronJobs; `create`/`delete`/`list`/`get` Jobs; `create`/`patch`
  Events; no ClusterRole. Same Role in `homepage`, `platform-apps`, and
  `reloader`. Keep `watchGlobally: false`. Do not copy this Role onto
  another app SA.

Operators whose CRs carry finalizers never go there; each gets its own
`<operator>-system` namespace (a Terraform-managed one is added to the
namespaces' `depends_on`), so destroy does not hang or cycle.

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

## Adding a new Helm release

1. Create `terraform/<component>.tf`.
2. Add `<component>_enabled` variable to `variables.tf`.
3. Declare namespace in a `locals {}` block inside the new file.
4. Gate all resources with `count = var.<component>_enabled ? 1 : 0`.
5. Use `create_namespace = true` on the `helm_release`.
6. Update `TODO.md` to mark the item done.
7. Wire the variable through `examples/disaster-recovery/main.tf` if it should participate in DR tests, and through `examples/complete/main.tf` for local k3d. **Do not** add a new `examples/complete` variable unless the human approved it (see **Examples wrappers**); use a literal `*_enabled = true` in `main.tf` so the complete example enables the app by default.

## ArgoCD applications

Bootstrap ([ADR-003](docs/decisions/ADR-003-two-command-platform-bootstrap.md)):

1. `terraform apply` — **platform** (Argo CD, Tailscale,
   sops-secrets-operator + age key Secret, bootstrap Secrets, cloud APIs) and,
   when `argocd_root_app_enabled` (default `true`), the **root** Application
   from `argocd/root-app.yaml` via `kubernetes_manifest.argocd_root`
2. Break-glass: `kubectl apply -f argocd/root-app.yaml` if the TF flag is off.
   That file is the prod profile. On k3d it resets `spec.source.path` off
   `argocd/profiles/k3d`; re-run `just provision` instead.

**`root` `targetRevision` (SSA / field managers).** Terraform always applies
`spec.source.targetRevision` from `argocd/root-app.yaml` (today `HEAD`). There
is no TF variable to pin a feature branch. Non-prod only rewrites
`spec.source.path` via `argocd_features_profile` (`k3d` →
`argocd/profiles/k3d`).

Do **not** change `root` with plain `kubectl patch` / `kubectl edit` — that
registers field manager `kubectl-patch` on `.spec.source.targetRevision`. The
next `terraform apply` / `just provision` then fails with:

```text
Apply failed with 1 conflict: conflict with "kubectl-patch" using
argoproj.io/v1alpha1: .spec.source.targetRevision
```

Reclaim the field for Terraform (manager name **`Terraform`**, capital T —
matches the kubernetes provider), then provision. Use the revision from
`root-app.yaml` (usually `HEAD`) unless you are only clearing the conflict
before TF resets it:

```bash
eval "$(just k3d-env)"
REV=HEAD   # must match argocd/root-app.yaml for a clean TF apply
kubectl -n argocd get application root -o yaml \
  | yq ".spec.source.targetRevision = \"$REV\"
      | del(.metadata.resourceVersion, .metadata.uid, .metadata.generation,
           .metadata.creationTimestamp, .metadata.managedFields, .status)" \
  | kubectl apply --server-side --force-conflicts --field-manager=Terraform -f -
devbox run -- just provision
```

Permanent pins belong in `argocd/root-app.yaml` + Terraform apply. Prefer
merging the branch so `HEAD` has the manifests over a long-lived live pin.

**Prefer Git over scripts for GitOps state.** If a cluster-side GitOps value
(an Argo Application/ApplicationSet `revision`/`targetRevision`, a feature
flag, a manifest field) can be set by editing a committed file and letting
Terraform/Argo apply it, do that. Do **not** add `kubectl`/`yq`/`patch`
mutators that rewrite live objects to work around a hardcoded value. Runtime
mutation is a last resort, only when Git genuinely cannot express the value
(e.g. testing an unmerged branch), and then it must be temporary with a
documented revert. ([ADR-033](docs/decisions/ADR-033-prefer-git-over-runtime-scripts.md))

Greenfield: `kubernetes_manifest` needs CRDs at plan time. On `examples/complete/`,
keep `argocd_root_app_enabled` and `tailscale_dnsconfig_enabled` false, apply,
then set them true. Sequence: [examples/complete/README.md](examples/complete/README.md).

Day-2 apps are toggled in Git (ADR-002, amended by ADR-003 for platform ownership):

- `argocd/root-app.yaml` → syncs `argocd/bootstrap/` (ApplicationSet only; k3d
  uses `argocd/profiles/k3d` via `argocd_features_profile`)
- `argocd/config/features.yaml` — `enabled` / `autoSync` / `sourcePath` / `wave`.
  Global unless a profile overlay (`features.<profile>.yaml`) sets `enabled`
  (and optionally `valueFiles`; ADR-026).
- Workload paths under `argocd/` (and stubs under `argocd/apps/stubs/`)
- Keep TF-owned platform chart entries (`platform-sops-secrets-operator`)
  `enabled: "false"` while Terraform owns those Helm releases. CNPG operator
  is Argo-owned (`platform-cnpg-operator` enabled).

Prefer flipping `enabled` in `features.yaml` (or a profile overlay) over deleting Application files.
Disabling an app preserves cluster resources (`preserveResourcesOnDeletion`);
full uninstall is a separate explicit step.

Do **not** reintroduce **day-2 apps** as Terraform `kubernetes_manifest` (CRD
chicken-egg on first apply; ADR-003). The **root** Application is the allowed
exception. Platform Secrets/Helm stay in Terraform.
Day-2 app credentials: follow ADR-005 / Secrets — encrypted `SopsSecret` CRs
via the SOPS Secrets Operator; do not put plaintext passwords in Argo Helm
values. `features.yaml` will gain operator (and optional secrets-path) entries
in implement PRs; schema stays the same.
When the app mounts those Secrets/ConfigMaps, also follow **Reloader (hard
rule — ADR-015)** so create/rotate rolls the pods without a manual restart.

### Argo CD SSO (Pocket ID)

See [ADR-012](docs/decisions/ADR-012-argocd-pocket-id-oidc.md). Argo CD talks
to Pocket ID directly (`oidc.config`). Dex is off. Group `argocd-admins` and
client `argocd` are created when `pocketid_oidc_enabled` is true after the
IdP is Healthy. Callback is `https://argocd.<tailnet>.ts.net/auth/callback`.
Add the human user to `argocd-admins` in the Pocket ID UI. Local `admin`
remains break-glass. `argocd_github_token` only clones the repo; Backstage
reuses it read-only (`Secret/backstage-github`, ADR-018 §5). Keep it
fine-grained, Contents: read on this repo only.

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


## Cluster prerequisites for Kubernetes resources

Some Kubernetes APIs create objects that **look** ready after `terraform apply`
but do nothing useful until a **cluster-side dependency** is present. Distros
differ: do not assume the homelab k3s layout matches Talos, k3d, or CI.

### Planning rule (every change that adds or enables a K8s resource)

1. For **each** new or newly enabled Kubernetes resource / feature in the plan
   (not only rows already in the table below), ask: does this need a
   **cluster-side** controller, APIService, CRD, CSI, webhook, or addon that
   Terraform/Helm will **not** install as part of this change?
2. If yes, **verify on the live target kubecontext** you intend to apply to
   (hint columns below are not a guarantee). Prove with a concrete check
   (`kubectl get …`, `kubectl top`, APIService status, etc.).
3. If the dependency is **missing**: do not silently rely on “usually ships
   with this distro.” Keep the feature off / use a non-dependent shape on that
   cluster, **or** plan an **owned** install path in this repo (platform TF /
   Argo — details per component in an ADR/implement PR). Do not dual-install
   on top of a working bundled component without an explicit coexistence plan.
4. When you discover a recurring dep, **add a row** to the table and document
   it in the ADR / module README.

### Known cases (expand when new ones appear)

| Resource / feature | Needs ahead of time | Homelab k3s / k3d (hint) | Proxmox Talos (hint) | Notes |
| --- | --- | --- | --- | --- |
| **HPA** (CPU/memory) | **metrics-server** (or another `metrics.k8s.io` provider); container **CPU/memory requests** on the target Pods | Often bundled with k3s (homelab and k3d) — still confirm with `kubectl top nodes` / `kubectl get apiservice v1beta1.metrics.k8s.io` | **Not** installed by default on `terraform-talos/` | HPA controller is built-in; without metrics it stays inactive / `FailedGetResourceMetric`. Fixed `replicas` (no HPA) does **not** need metrics-server. Owning metrics-server via TF (manual enable, default off, no live detect) is a **follow-up** implement/ADR — not defined here. |

Agent rules:

- Creating an HPA (or similar) in Terraform does **not** install its metrics
  provider. “Object exists in plan” ≠ “feature works.”
- Always verify on the **same kubecontext** you will apply to before claiming
  autoscaling (or any metrics-/webhook-/CRD-backed behavior) is ready.

## Cluster provisioning

The homelab cluster is created with `hetzner-k3s` using `hetzner/hetzner-cluster.yaml`.
Worker nodes join via Tailscale (see [docs/k3s-node-setup.md](docs/k3s-node-setup.md#adding-a-k3s-worker-node-ubuntu-2404)
for the full join procedure).

Local Kubernetes is k3d: `just k3d-up` ([docs/k3d-dev-cluster.md](docs/k3d-dev-cluster.md)).
Apply Terraform against it through `examples/complete/` (local backend). Do not
point `terraform/` (production `pg` backend) at that cluster.

**Order matters:** Docker up → `just k3d-up` must finish → `eval "$(just k3d-env)"`
→ `kubectl get nodes` shows `Ready` → only then
`terraform -chdir=examples/complete init/plan/apply`. Never run `terraform/`
(production Neon `pg` backend) against this cluster. See
[docs/k3d-dev-cluster.md](docs/k3d-dev-cluster.md).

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

Authenticated calls need `-U` / `-K` / `--plain` / `--insecure`. Recipes and
stuck-app diagnosis: [docs/truenas-troubleshooting.md](docs/truenas-troubleshooting.md).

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

When writing or updating an ADR for an app that mounts Secrets or ConfigMaps:

- **Require Reloader annotations** (ADR-015) in Decision/Acceptance — list
  every Secret/ConfigMap name on the workload metadata; note the namespace is
  already watched (`homepage` / `platform-apps`) or document why Reloader is
  out of scope. Do not leave “manual rollout restart” as the default path.

When writing or updating an ADR for an app that needs authentication:

- **Consider OIDC up front** (Pocket ID) in Decision/Consequences even if
  deferred — record that it was evaluated.
- **Lab IdP + deploy order:** Pocket ID on shared CNPG; keep OIDC apps
  disabled until IdP is Healthy; consumers wave **≥ 10**. See
  [ADR-006](docs/decisions/ADR-006-pocket-id-oidc-deploy-order.md).
- **Per-app Pocket ID group + OIDC client:** dedicated group + client
  (`allowed_user_groups`); prefer TF Layer 3 (`terraform/pocketid-oidc.tf`).
  Name group, client id, and callbacks in the ADR. No shared/unrestricted
  clients without an ADR exception. See [docs/oidc-pocket-id.md](docs/oidc-pocket-id.md).
- **Always gate a dedicated Pocket ID group behind its app's enable flag.**
  `pocketid_oidc_enabled` alone must **not** create a group/client/Secret for
  an app that is not deployed. Gate `pocketid_group`, `pocketid_client`, the
  TF-seeded `kubernetes_secret_v1`, and the outputs on
  `var.pocketid_oidc_enabled && var.<app>_enabled` (add `<app>_enabled`, default
  `false`, if missing — [issue #109](https://github.com/vymarkov/k8s-homelab/issues/109)).
  Keep exactly one always-created **seed group** (created whenever
  `pocketid_oidc_enabled` is true) and anchor every consumer group's
  `depends_on` to it, so any subset of apps can be enabled without losing the
  first-auth 401-race serialization (ADR-006, `terraform/pocketid-oidc.tf`).
- **Coder:** Pocket ID UI login only; private clone = external auth (CE: one
  provider) — [ADR-009](docs/decisions/ADR-009-coder-github-external-auth.md).
  Bootstrap/seed exceptions and chart pin:
  [ADR-007](docs/decisions/ADR-007-coder-platform-k8s.md).
- Put auth quirks (HTTPS callbacks, catalog-vs-native OIDC gaps, connector
  setup) in the ADR Consequences — not only the PR.

## What NOT to do

- Do not commit `.env`, `terraform.tfvars`, or any decrypted secrets
  (exception: the fixed test-only `examples/disaster-recovery/.env`).
- Do not apply `terraform/` (production Neon backend) against the local k3d cluster; use `examples/complete/`.
- Do not add new `variable` blocks under `examples/` (e.g. `examples/complete/variables.tf`) without asking first — prefer literals / `local.secrets` in `examples/*/main.tf` (see **Examples wrappers**).
- Do not leave a new app disabled in `examples/complete/` by default — enable it with a literal `*_enabled = true` in `main.tf` unless it is a documented exception (greenfield sequencing, shared-name opt-in, or human-approved).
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
- Do not put `conn_str` in `backend.tf`.
- Do not run `terraform` outside `devbox shell` — tool versions will differ.
- Do not add Mullvad exit node IPs to `tailscale_acl` without verifying they
  are still active nodes in the tailnet.
- Do not authenticate to TrueNAS with `ws://` when using user-linked API keys.
- Do not use kind for a local cluster. Use **k3d**
  (`just k3d-up`) for kubectl and `examples/complete/`.
- Do not mark cluster-facing work done without the **Required live k3d
  verify** under Local Kubernetes testing (offline template/CI is not a
  substitute).
- Do not assume HPA (or other cluster-dep-backed APIs) work from distro hints
  alone — follow **Cluster prerequisites for Kubernetes resources** (verify on
  the target kubecontext; check every new/enabled resource type, not only
  table rows).
- Do not ship (or ADR) a workload that mounts Secrets/ConfigMaps in
  `homepage` or `platform-apps` without Reloader reload annotations naming
  those objects on the Deployment/StatefulSet/DaemonSet metadata (ADR-015).
  Do not add Reloader `namespaces` entries for namespaces that may be absent.
  Do not copy Reloader’s namespaced Role onto another app SA.
- Do not inline day-2 app passwords into Helm values in Git or Terraform —
  use encrypted `SopsSecret` CRs + SOPS Secrets Operator (ADR-005). Exceptions:
  age private key bootstrap (TF/one-shot, never Git); temporary TF seeding only
  until operator Healthy (Phase B/C); offline `terraform.enc.tfvars` SOPS+age;
  TF `Secret/backstage-github` = `argocd_github_token` (ADR-018 §6);
  TF `Secret/verdaccio-s3` and `Secret/verdaccio-htpasswd` (ADR-026);
  TF `Secret/gha-runner-github` from `gha_runner_github_token` (ADR-027;
  k3d ciphertext is committed `examples/complete/secrets.enc.yaml`
  `gha_runners.github_token`);
  TF `Secret/hermes-leader` from `hermes_*` vars (ADR-029; k3d
  `examples/complete/secrets.enc.yaml` `hermes.*`).
