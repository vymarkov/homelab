# ADR-027: Self-hosted GitHub Actions runners (ARC `gha-runner-scale-set`) for `vymarkov/k8s-homelab`

- Status: Accepted (Vitaly, 2026-11-01). This docs
  PR does not install runners. Implementation is the numbered follow-up
  tickets.
- Date: 2026-11-01
- Deciders: Vitaly Markov
- Related:
  - [issue #73](https://github.com/vymarkov/k8s-homelab/issues/73)
  - [ADR-002](ADR-002-argocd-gitops-minimal-terraform.md) (Argo CD GitOps, minimal Terraform)
  - [ADR-003](ADR-003-two-command-platform-bootstrap.md) (platform vs day-2)
  - [ADR-005](ADR-005-sops-in-cluster.md) (SOPS / credentials)
  - [ADR-008](ADR-008-coder-templates-k8s.md) / [ADR-009](ADR-009-coder-github-external-auth.md) (Coder privileged `docker:dind` sidecar)
  - [ADR-010](ADR-010-cursor-my-machines-dind.md) (Cursor My Machines nested privileged DinD)
  - [ADR-011](ADR-011-coder-devcontainer-ghcr-prebuild.md) (GHCR image builds)
  - [ADR-019](ADR-019-shared-platform-namespaces.md) (operators, Secret-read Roles, destroy order)
  - [ADR-025](ADR-025-in-cluster-s3.md) (Garage; TF Secret / k3d-first pattern)
  - [ADR-026](ADR-026-verdaccio-npm-registry.md) (`features.yaml` plus `features.<profile>.yaml` via ApplicationSet merge generator; overlays may only set `enabled`; new apps on k3d first, off on prod/DR until Vitaly enables)
  - [PR #44](https://github.com/vymarkov/k8s-homelab/pull/44) (pre-public checklist)
- Spec: GitHub Actions Runner Controller (ARC) **scale-set** charts only
  (`gha-runner-scale-set-controller` + `gha-runner-scale-set`), not the
  legacy summerwind `actions-runner-controller` chart.

## Recommendation (accepted by Vitaly, 2026-11-01)

1. Fine-grained PAT, because it is for a **single repository**.
2. Runners **in the Kubernetes cluster** (official ARC), not VMs.
3. Do **not** enable on prod now.
4. Privileged DinD is an **accepted risk**, confined to `arc-runners`.
5. Credentials via **Terraform Secret** from SOPS (k3d: committed
   `examples/complete/secrets.enc.yaml`; prod: cluster tfvars).
6. Migrating `backstage-image` is **not** this ADR’s PR; it stays a
   follow-up ticket (no workflow file changes here).
7. **Per-cluster GitHub scale-set name** (Vitaly, 2026-11-03; was one
   name). `runnerScaleSetName` / `runs-on` is **`gha-runners` when
   `env=prod`, else `gha-runners-<env>`** (Terraform
   `var.env == "prod" ? "gha-runners" : "gha-runners-${var.env}"`; not
   `local.ts_suffix`). ApplicationSet `name` / Helm release stay
   **`self-hosted-github-runners`**. One values file; overlays only set
   `enabled`; Terraform injects the unique Helm parameter.
8. k3d **`maxRunners: 3`**, **`minRunners: 0`**. Those values live in the
   single values file (overlays cannot change them).

## Context

Issue #73 asks to record the decision **before** implementation: deploy
self-hosted GitHub Actions runners and connect them to
`vymarkov/k8s-homelab`.

Facts checked 2026-11-01 on private worker **`homelab-sandbox-101`**,
cluster **`k3d-homelab-sandbox`** (kubecontext `k3d-homelab-sandbox`):

- **F1. Account and visibility.** The repo is **private**, owner is the
  **user** `vymarkov` (not an organization). `gh repo view` returned
  `isPrivate: true`. A personal GitHub account has **no organization-level
  or enterprise-level runners**. The only supported GitHub scope here is
  **repository-level** for `https://github.com/vymarkov/k8s-homelab`.
  User-account-wide runner pools do not exist. If the repo later moves
  under an org, org-level runners become an option; that is a follow-up,
  not v1.
- **F2. Public / fork-PR risk.** Open [PR #44](https://github.com/vymarkov/k8s-homelab/pull/44)
  is a **pre-public** TODO checklist. While the repo stays private, fork
  PRs from strangers are not the usual path. **When it becomes public**,
  GitHub’s rule applies: **never run untrusted fork PRs on self-hosted
  runners** (they share the cluster, Tailscale, and any mounted
  credentials). `pull_request_target` is out of scope for self-hosted jobs.
  A job-level `if:` **skips** the job; it cannot send the same job to a
  GitHub-hosted runner. Choose the label inside `runs-on` (Decision 4).
- **F3. GitOps ownership (ADR-002 / ADR-003 / ADR-026).** Day-2 apps are
  Argo CD via `argocd/config/features.yaml` plus
  `features.<profile>.yaml` (ApplicationSet **merge** generator). Overlays
  may only set `enabled`. Each `features.yaml` row has a single
  `valueFile`. Terraform owns bootstrap, namespaces it must write into
  first, and secrets the ADRs say it owns. New apps are **enabled on k3d
  first**; prod/DR overlays stay off until Vitaly flips them. Platform
  operators whose CRs carry **finalizers** get their **own** namespace
  (ADR-019), not `platform-apps` / `platform-system`.
- **F4. Official ARC.** GitHub documents
  [Actions Runner Controller](https://docs.github.com/en/actions/hosting-your-own-runners/managing-self-hosted-runners-with-actions-runner-controller/about-actions-runner-controller)
  as Helm OCI charts:
  `oci://ghcr.io/actions/actions-runner-controller-charts/gha-runner-scale-set-controller`
  and `…/gha-runner-scale-set`. Pin for this ADR:
  **chart/appVersion `0.15.1`** (released 2026-10-23). Controller chart
  digest `sha256:c2497a6dedaaa723322abfe9ea2f5a81b9b8fbb90b38e45d7835b6c7629a3aae`
  (helm pull 2026-11-01). Scale-set chart digest
  `sha256:2ae7e43db61047aa3c4182e73c8f58ace35e796fa07d41b64fb3c39e81e1f365`.
  Runners are **ephemeral** (`EphemeralRunner` CRs; job pod, then delete).
  Chart `containerMode.type` can be `dind`, `kubernetes`, or
  `kubernetes-novolume`. v1 **does not set** `containerMode` (any
  DinD customization must be a full `template` copy). The scale-set name
  **is** the `runs-on` label. `minRunners: 0` scales **job pods** to
  zero; the **controller and listener pods still run** (listener in
  **`arc-systems`**).
- **F5. Auth to GitHub (official docs, 2026-11-01).** ARC accepts a GitHub
  App, a classic PAT, or a **fine-grained PAT**. The GitHub App procedure
  is written as an **organization-owned** App, installed on the org, with
  Organization permission **Self-hosted runners: Read and write**, and
  Repository **Administration: Read and write** only when registering at
  **repository** scope. Classic PAT: `repo` for repository runners.
  Fine-grained PAT for repository runners: **Administration: Read and
  write** on that repository. Vault/Azure Key Vault (chart ≥ 0.12.0) is
  unused here.
- **F6. Credentials in this repo (ADR-005 / ADR-026).** Day-2 app
  passwords go through encrypted `SopsSecret` CRs. Exceptions already used:
  TF `Secret` objects for bootstrap (age key) and for **per-cluster**
  material that cannot be one Git ciphertext (Verdaccio S3/htpasswd,
  ADR-026). Helm values in Git must not contain tokens. ARC’s GitHub
  credential is the same PAT on every cluster, but Vitaly chose the TF
  Secret path (Recommendation 5). k3d ciphertext is the committed
  `examples/complete/secrets.enc.yaml` key `gha_runners.github_token`.
- **F7. DinD today.** Cursor My Machines workers (ADR-010) run **nested
  privileged DinD** in `cursor-agents` with namespace PSA `privileged`.
  Coder workspaces use a privileged `docker:dind` sidecar in
  `coder-workspaces` (**ADR-008 / ADR-009**, not ADR-010). Those are not
  GitHub Actions. Reusing them as GHA runners would mix products and
  identities.
- **F8. NetworkPolicy.** `terraform/network-policies.tf` is **ingress-only**,
  gated by `network_policies_enabled`, on `platform-apps`,
  `platform-system`, and `garage`. Prod Talos uses flannel and does not
  enforce NetworkPolicy (ADR-019). On k3d `homelab-sandbox` the objects
  can exist while kube-router FORWARD/OUTPUT stay empty, so **deny is not
  a k3d proof**. On 2026-11-01 this cluster had **no** NetworkPolicy
  objects (`kubectl get networkpolicy -A` empty).
- **F9. Workflows on `master` (`f4db6cce`, 2026-11-01).** There is **no**
  workflow named `test-cluster`. `TODO.md` item “Setup GitHub Actions
  Workflow to create Kubernetes cluster…” is checked; the closest file is
  `.github/workflows/dr-test.yaml` (`workflow_dispatch` only; `push:` is
  commented out). Local k3d is `just k3d-up` / `examples/complete/`, not
  GHA. `verdaccio-image.yml` and `verdaccio-npm.yml` **are on master**
  (ADR-026).

  | File | `on` | `runs-on` | Docker / k3d? |
  | --- | --- | --- | --- |
  | `homepage-checks.yaml` | `push`, `pull_request` (paths) | `ubuntu-latest` | No (Go/yq/kustomize/terraform) |
  | `helm-charts.yaml` | `push`, `pull_request` (paths) | `ubuntu-latest` | No (`helm lint` / `helm template`) |
  | `backstage-image.yml` | `pull_request`, `push` `master`, `workflow_dispatch` | `ubuntu-24.04` | Docker Buildx; no k3d. PR `build` never pushes. `publish` uses job-scoped `secrets.GITHUB_TOKEN` (`packages: write`). |
  | `verdaccio-image.yml` | `pull_request`, `push` `master`, `workflow_dispatch` | `ubuntu-24.04` | QEMU + Buildx `linux/amd64,linux/arm64`. PR `build` never pushes. `publish` has `packages: write` and `secrets.GITHUB_TOKEN`. |
  | `verdaccio-npm.yml` | `workflow_dispatch` only | `ubuntu-24.04` | No Docker. Tailscale OAuth (`TS_OAUTH_*`, `tag:ci`) plus `VERDACCIO_URL` / `VERDACCIO_NPM_TOKEN`. **Stay GitHub-hosted.** |
  | `devcontainer-prebuild.yml` | `schedule` `30 8 * * *`, `push` `master` (paths), `workflow_dispatch` | matrix key **`matrix.runner`**: `ubuntu-24.04` + `ubuntu-24.04-arm`; manifest `ubuntu-24.04` | Docker / `devcontainers/ci`; **native arm64**; 180 min; `free-disk-space`; long-lived **`secrets.GHCR_TOKEN`**. |
  | `devcontainer-build-and-push.yml` | `schedule` `0 8 * * *`, `push` (paths), `workflow_dispatch` | `ubuntu-24.04` | Docker Buildx + cosign; `free-disk-space`; **`secrets.GHCR_TOKEN`**. |
  | `dr-test.yaml` | `workflow_dispatch` only | `ubuntu-latest` | Creates a **Hetzner** k3s cluster (`hetzner-k3s`); not k3d |
- **F10. Billing / minutes.** GitHub documents self-hosted runners as
  **not consuming GitHub-hosted minutes**. This repo’s workflows do **not**
  record a minutes-quota incident. What **is** in git: GitHub-hosted
  **disk** pressure on the Dev Container bakes (`free-disk-space`,
  “No space left on device”) and a **180 minute** prebuild timeout; DR
  `push` to master is commented out (ephemeral **Hetzner** cluster cost,
  not stated as GHA minutes). Do not treat minute billing as a verified
  driver.
- **F11. Homelab CPU.** Nodes in comments: Talos/Hetzner **x86**. The
  k3d node `k3d-homelab-sandbox-server-0` on 2026-11-01: k3s
  `v1.32.5+k3s1`, allocatable **24 CPU / ~92 Gi**. Self-hosted v1 cannot
  replace `ubuntu-24.04-arm`.
- **F12. Unset `vars.X`.** GitHub documents an unset Actions variable as
  an empty string, so
  `runs-on: ${{ vars.RUNNER_LABEL }}` with no variable configured is
  **not** a hosted runner. The `|| 'ubuntu-24.04'` fallback in Decision 4
  is required. Whether `vars` are empty on **fork-PR** `pull_request`
  runs is **UNVERIFIED** (no GitHub docs found in this work).

## Native vs custom

| Piece | Native (use this) | Custom (this repo only) |
| --- | --- | --- |
| Controller + CRDs | Official `gha-runner-scale-set-controller` 0.15.1 OCI | Values files under `argocd/…`; pin + `controllerServiceAccount` |
| Scale set / ephemeral pods | Official `gha-runner-scale-set` 0.15.1; `minRunners` / `maxRunners`; `runnerScaleSetName` as `runs-on` | Name `gha-runners` (prod) / `gha-runners-<env>` (Terraform `var.env` / Helm parameter). Git default `gha-runners-UNSET` (invalid DNS-1123). ApplicationSet `name` stays `self-hosted-github-runners`. Resource + `ephemeral-storage` requests |
| DinD | Chart’s documented DinD pod spec (native sidecar, `restartPolicy: Always`, `DOCKER_HOST`) copied into `template` with `containerMode` **unset** | Pin images by digest; CPU/memory/`ephemeral-storage`; PSA; `automountServiceAccountToken: false` |
| Kubernetes mode | Chart `containerMode.type: kubernetes` | Not used in v1 |
| Enable per cluster | ApplicationSet **merge** generator + `features.<profile>.yaml` (`enabled` only) | Two new `features.yaml` helm rows (controller + scale set) |
| Secrets | Chart `githubConfigSecret: <name>` (pre-defined Secret, variation C) | Terraform `kubernetes_secret_v1` from SOPS (k3d: committed `examples/complete/secrets.enc.yaml` `gha_runners.github_token`; prod: tfvars `gha_runner_github_token`) |
| Namespaces / PSA / NetworkPolicy | — | Terraform, dedicated ns (ADR-019 destroy order) |
| Workflow rollout | GitHub `runs-on` expression | Repo variable `RUNNER_LABEL` plus hosted fallback (follow-up ticket, not this PR) |
| Cursor My Machines / extra controller code | — | **Out of scope** |

Do **not** vendor the charts under `helm/charts/` (no Chart.yaml bump).
Do **not** write a custom runner Deployment.

## Options

### 1. Where they run and who deploys them

1. **ARC in the existing Kubernetes cluster, Argo CD from git, Terraform
   only for namespace / PSA / Secret / NetworkPolicy.** **Chosen
   (Vitaly, 2026-11-01).** Aligns with ADR-002/003/026. Enable via
   overlay: k3d first, prod/DR off.
2. Terraform `helm_release` of the same charts. Rejected for the
   workload: that is a day-2 app with an upstream Helm chart, which Argo
   already deploys (CNPG operator, Backstage, …). TF `helm_release` would
   dual-own if Argo also synced it.
3. Separate VMs + systemd `actions/runner`. Rejected (Vitaly, 2026-11-01).
4. Cursor My Machines workers (ADR-010) as GHA runners. Rejected:
   different product, Cursor API key, not registered with GitHub Actions.
5. Only on Talos/prod, skip k3d. Rejected: lab rule is k3d first.

Placement inside the cluster:

- **Not** `platform-apps` / `platform-system`: AutoscalingRunnerSet CRs
  have **finalizers**; the scale-set Role **`get`/`list`/`patch`/`update`
  Secrets** with no `resourceNames` (chart 0.15.1 `manager_role.yaml`,
  helm template 2026-11-01). ADR-019 forbids that Role in a shared
  namespace.
- Controller namespace **`arc-systems`** (controller Deployment **and**
  AutoscalingListener / listener pod). Runner namespace **`arc-runners`**
  (EphemeralRunner job pods). GitHub quickstart names. Terraform creates
  both when the TF flag is on; Argo `createNamespace: "false"`.

Target cluster: **k3d `homelab-sandbox` first**. Homelab k3s/Talos only
when Vitaly sets `features.prod.yaml`. DR does not get runners in v1
(`terraform-dr` does not wire the flag).

### 2. Scope and `runs-on`

1. **Repository-level** for `vymarkov/k8s-homelab` only. **Chosen.**
2. User-account-wide runners. **Impossible** on a personal account.
3. Org-level. **Impossible** until there is an org.

**Scale-set name:** **`gha-runners` when `env=prod`, else
`gha-runners-<env>`** (Vitaly, 2026-11-03; Terraform
`var.env == "prod" ? "gha-runners" : "gha-runners-${var.env}"`, not
`local.ts_suffix`). GitHub `runs-on`, chart `runnerScaleSetName`,
AutoscalingRunnerSet `metadata.name`, and the listener prefix
`<scale-set>-<hash>-listener` in `arc-systems` all use that string.
ApplicationSet `name` / Helm **release** stay
`self-hosted-github-runners` (stable merge key). Prefix is `gha-runners`
not `self-hosted-github-runners` so Helm
`{name}-gha-rs-no-permission` stays ≤ 63 with env
`homelab-sandbox-101` (31 + 21 = 52). Longest allowed-host name
`gha-runners-homelab-cursor-agent-prod-0` is 39 + 21 = 60. DNS-1123
`^[a-z0-9]([-a-z0-9]*[a-z0-9])?$`; Terraform preconditions the same
limit. Distinct from GitHub’s reserved label `self-hosted`.

Overlays still only set `enabled` (ADR-026). The unique name is **custom
injection** (fail-closed, not native AppSet): Terraform
`helm.parameters` `runnerScaleSetName`. Git default in values and the
AppSet parameter is **`gha-runners-UNSET`** (uppercase, not DNS-1123),
so an unpatched cluster **cannot** register prod `gha-runners`. Prod
also gets `gha-runners` from Terraform (`env=prod`), not from
git. ApplicationSet `ignoreApplicationDifferences` on that parameter is
**best-effort only** (a JSON MergePatch of `.spec.sources[]` can reset
it; then the placeholder fails the sync). Workflows target one cluster
with `runs-on: gha-runners` (prod) or `runs-on: gha-runners-<env>`.
Repo `vars.RUNNER_LABEL` is a **single** GitHub variable (Ticket 4);
set it to the cluster that should take those jobs, or hard-code
`runs-on` per workflow. A shared extra `scaleSetLabels` entry is
optional later, not v1.

**Alternatives (I-3, 2026-11-03).** (a) **Native AppSet:** wrap the
existing merge generator in a `matrix` with a `clusters` generator and
`templatePatch` reads a per-cluster env name (`missingkey=error`).
Rejected for this PR: that restructures **every** generated Application
(ADR-026 merge contract, overlay zero-diff vs master, Homepage renderer)
and cannot be proven on the shared sandbox without retargeting `root`. (b)
**Fail-closed custom patch (chosen).** Invalid git default; Terraform
`local-exec` uses `KUBE_CONFIG_PATH` (same as the kubernetes provider),
exits **non-zero** if `kubectl` / kubeconfig / the Application is
missing, and reads back the live parameter. No silent skip. `count` is
0 unless `github_actions_runners_enabled && argocd_enabled &&
argocd_root_app_enabled` (stage 1 of `just provision` must not wait
180s). `depends_on` on `kubernetes_manifest.argocd_root` is **not**
used: a targeted apply of the patch would otherwise apply root and can
retarget `spec.source.path`. After Application recreate or a sources
MergePatch, re-run `-replace` on
`terraform_data.gha_runner_scale_set_helm_name[0]` (`module.k8s.` prefix
in `examples/complete`; no prefix on a `terraform/` root apply). Until
that runs, the git placeholder `gha-runners-UNSET` cannot register prod
`gha-runners`. **PruneLast=true** (native Argo `syncOption`, set in
ApplicationSet `templatePatch` for this app) keeps prune tasks after the
failing wave, so a reset to `UNSET` does **not** delete the live
AutoscalingRunnerSet / GitHub registration before the invalid name is
rejected. It does **not** re-apply the unique name; `-replace` still
does that. Without PruneLast, Argo would prune the old scale set first
and deregister that cluster’s runners until the patch runs.

k3d overlay on for every k3d cluster is **consistent** with unique names
(I-1/I-2). `examples/complete` defaults the TF flag **true** to match.
k3d PAT lives in the **committed** SOPS file
`examples/complete/secrets.enc.yaml` under `gha_runners.github_token`
(mapped to `gha_runner_github_token`). Prod uses that cluster’s
`terraform.enc.tfvars`. Plan **fails** when the token is missing.
Two clusters with the same `env` would still collide — use distinct
`env` the same way Tailscale hostnames do.

Jobs that move in a **later** PR use Decision 4’s `runs-on` expression.
Do **not** write `runs-on: ${{ vars.RUNNER_LABEL }}` alone: an unset
variable is `""`.

### 3. Authentication and storage

1. **Fine-grained PAT, one repository, Terraform Secret.** **Chosen
   (Vitaly, 2026-11-01).** Blast radius: this repo’s Administration
   permission only. Rotation: Vitaly mints a new token and updates SOPS
   tfvars + apply (Reloader is **not** watching `arc-runners`; rolling
   the listener is an implement detail: annotate or bounce the scale
   set).
2. Classic PAT `repo`. Rejected: every private repo the user owns.
3. GitHub App (org procedure). Better long-term if the repo moves under
   an org. Not v1. Whether a **user-owned** App works for repository-scope
   ARC is **UNVERIFIED**.
4. Committed encrypted `SopsSecret`. Valid ADR-005 path. **Not chosen**
   (Vitaly, 2026-11-01).

**Manual (Vitaly):** GitHub → Settings → Developer settings → Fine-grained
PAT:

1. Resource owner `vymarkov`, repository **Only select repositories** →
   `k8s-homelab`.
2. Repository permissions: **Administration: Read and write**; Metadata
   stays Read (mandatory).
3. No account-level permissions.
4. Put the token in SOPS: k3d uses YAML `gha_runners.github_token` in the
   committed `examples/complete/secrets.enc.yaml` (mapped to Terraform
   `gha_runner_github_token`); prod uses `gha_runner_github_token` in that
   cluster’s `terraform.enc.tfvars`. Never Helm values, never the ADR,
   never CI logs.

### 4. Ephemeral vs persistent, scale, cache, DinD

1. **Ephemeral ARC scale set, `minRunners: 0`, `maxRunners: 3`, DinD
   via a full `template` with `containerMode` unset.** **Chosen**
   (Vitaly, 2026-11-01: privileged DinD accepted in `arc-runners`; k3d
   max 3). Chart 0.15.1: if DinD is customized (pins, resources),
   **leave `containerMode` empty** and copy the documented spec
   (`init-dind-externals`, native sidecar `dind` with
   `restartPolicy: Always`, `privileged: true`, `startupProbe`, volumes
   `work` / `dind-sock` / `dind-externals`, runner `DOCKER_HOST`).
   Setting `containerMode.type: dind` **and** a `dind` override renders
   **two** init containers named `dind` (API reject).
2. Persistent VM runners. Rejected.
3. `containerMode: kubernetes` / `kubernetes-novolume`. Rejected for v1:
   image builds need a Docker daemon.
4. `containerMode.type: dind` with no template override. Rejected: ships
   unpinned `docker:dind` and `:latest` runner with no resource limits.

Resources (homelab starting point for the values `template`; sized so
**three** concurrent runner+DinD pods stay inside the k3d node’s
allocatable **24 CPU / ~92 Gi** while leaving headroom for Argo, CNPG,
Garage; tune in implement):

- Runner container: requests `250m` CPU / `512Mi` memory /
  `1Gi` ephemeral-storage; limits `1` CPU / `2Gi` / `2Gi`.
- DinD container: requests `500m` / `1Gi` / `4Gi` ephemeral-storage;
  limits `2` CPU / `4Gi` / `8Gi`.
- Three concurrent jobs (requests): **2.25 CPU / 4.5 Gi / 15 Gi**
  ephemeral-storage. Three at limit: **9 CPU / 18 Gi / 30 Gi**
  ephemeral-storage.
- Cache: GitHub Actions cache (`type=gha`) stays on GitHub. No extra
  PVC for `/var/lib/docker` in v1.
- **Cost:** `minRunners: 0` means **no idle runner/DinD pods**. The
  **controller and the listener** both run in **`arc-systems`** all the
  time while the apps are enabled (ARC creates the listener pod in the
  controller namespace). Runner/DinD job pods are the only workload in
  `arc-runners`.

Privileged-pod risk: dind is root on the **node kernel**. Mitigations:
repository-only registration, no fork PRs on self-hosted,
`minRunners: 0`, dedicated namespace, runner SA is the chart’s
`*-gha-rs-no-permission` account with
`automountServiceAccountToken: false`, no prod Secret mounts,
`ephemeral-storage` limits so a bake cannot fill the node disk
silently.

### 5. Security

1. **Private repo today; self-hosted jobs only for this repository’s
   trusted events; stay off fork PRs even after public.** **Chosen.**
2. Run `pull_request` from forks on self-hosted. **Rejected.**
3. `pull_request_target` on self-hosted. **Rejected.**

When public (PR #44): keep image/check workflows on `pull_request` (not
`_target`); require approval for first-time contributors in repo Actions
settings. Use Decision 4’s `runs-on` expression so a fork PR lands on
`ubuntu-24.04`, not on the scale set.

Network:

- **Ingress:** runners serve nothing. When `network_policies_enabled`,
  Terraform adds **default-deny ingress** on `arc-systems` and
  `arc-runners`.
- **Egress (plan, not enforced on flannel or k3d):** from **`arc-systems`**
  (controller **and listener**) and from **`arc-runners`** (job pods),
  allow DNS and HTTPS to `github.com`,
  `*.actions.githubusercontent.com`, `ghcr.io`, Docker Hub (and
  Tailscale only if a job uses `tailscale/github-action`). Deny
  ClusterIP to `postgresql`, `garage`, `argocd`, `platform-apps` except
  what a later job explicitly needs. **Until a CNI enforces NetworkPolicy
  (prod flannel does not; k3d did not on 2026-11-01), this is
  documentation.** The **accepted risk** is that a job on the scale set
  can reach the kube API (unless the SA token is not mounted) and every
  ClusterIP. See Consequences.
- Do not mount `argocd` / `postgresql` / `garage` Secrets. No extra
  Tailscale ACL tag for the pods in v1. Ephemeral tagged keys stay a
  **GitHub-hosted** pattern (ADR-026 `verdaccio-npm`) — that workflow
  stays hosted.
- Image provenance: implement PR **pins**
  `ghcr.io/actions/actions-runner` and `docker:dind` **by digest**. Chart
  0.15.1 defaults (helm template 2026-11-01): runner
  `ghcr.io/actions/actions-runner:latest`, sidecar `docker:dind`
  unpinned. Do not ship those floating tags. **Keep the runner pin
  current:** ARC disables runner auto-update, so a deprecated pin
  fails jobs (`pods exit 0` without taking work; listener/broker **403**
  `Runner version vX is deprecated and cannot receive messages`). Use the
  newest **stable** tag on
  [actions/runner releases](https://github.com/actions/runner/releases)
  that GHCR publishes as `ghcr.io/actions/actions-runner:<ver>`; digest
  from `docker buildx imagetools inspect
  ghcr.io/actions/actions-runner:<ver>` (not guessed). Pin
  `<ver>@sha256:<digest>` in
  `argocd/platform/gha-runner-scale-set/values.yaml` (both the `runner`
  container and `init-dind-externals`). This repo has **no** Renovate or
  Dependabot; do not add a custom bump job unless someone enables one of
  those later. **Who / when:** Vitaly, or whoever is implementing a
  runners change, when GitHub deprecates the pin or a new stable runner
  ships (GitHub asks for an update within ~30 days of a new stable
  release when auto-update is off) — not a calendar cron.
- **Tokens in workflows:** jobs that need the long-lived **`GHCR_TOKEN`**
  PAT (`devcontainer-prebuild.yml`, `devcontainer-build-and-push.yml`)
  **stay GitHub-hosted**. `backstage-image.yml` `publish` (and
  `verdaccio-image.yml` `publish`) use the job-scoped **`GITHUB_TOKEN`**,
  which is a lower risk if they later move.

### 6. Impact on existing workflows

No workflow files change in this ADR PR (Vitaly, 2026-11-01).

| Workflow | v1 (this ADR) | Later ticket |
| --- | --- | --- |
| `homepage-checks.yaml` | **Stay GitHub-hosted** | — |
| `helm-charts.yaml` | **Stay GitHub-hosted** | — |
| `backstage-image.yml` | Unchanged in this PR | Ticket 4: PR `build` first via Decision 4 `runs-on`; then `publish` |
| `verdaccio-image.yml` | Unchanged; QEMU amd64+arm64 | After smoke; arm64 still needs QEMU or hosted |
| `verdaccio-npm.yml` | **Stay GitHub-hosted** | Tailscale OAuth + Verdaccio secrets |
| `devcontainer-build-and-push.yml` | **Stay GitHub-hosted** (`GHCR_TOKEN`) | Optional later if node disk fits |
| `devcontainer-prebuild.yml` | **Stay GitHub-hosted** (`GHCR_TOKEN`; **arm64** via `matrix.runner`) | Never replace `ubuntu-24.04-arm` |
| `dr-test.yaml` | **Stay GitHub-hosted** | Never run from inside the homelab cluster |
| “test-cluster” / k3d-in-GHA | **Does not exist** on `master` | Do not invent it here |

## Decision (accepted by Vitaly, 2026-11-01)

1. **Run ARC on the cluster that already exists**, not on VMs and not on
   Cursor workers. **Argo CD** deploys the two official OCI charts
   **0.15.1**. **Terraform** owns `arc-systems` + `arc-runners`, PSA
   `privileged` on `arc-runners`, the GitHub credential Secret, and
   ingress-deny NetworkPolicies when that flag is on.
2. **`github_actions_runners_enabled`** in `terraform/` default **`false`**.
   `examples/complete` sets **`true`**. **Not** wired in `terraform-dr/`.
   `features.yaml` lists both apps `enabled: "false"`; **`features.k3d.yaml`**
   sets them `"true"`; **`features.prod.yaml` stays off**.
3. Two ApplicationSet helm rows (native merge generator), **one
   `valueFile` each**, overlays only `enabled`:
   - `platform-gha-runner-scale-set-controller` → namespace `arc-systems`,
     wave **convention only** (ApplicationSet children autoSync on their
     own; ADR-006). Automatic sync does **not** retry a failed sync for
     the same commit (no `syncPolicy.retry`). If the scale set lands
     before CRDs exist, the app recovers on a later refresh once CRDs
     are there (the comparison error clears), not because of selfHeal.
     `chartRepo: ghcr.io/actions/actions-runner-controller-charts`
     (**no `oci://` prefix**; Evidence row 8),
     `chart: gha-runner-scale-set-controller`, `chartVersion: "0.15.1"`.
   - `self-hosted-github-runners` (ApplicationSet `name` = Helm release)
     → namespace `arc-runners`, `chart: gha-runner-scale-set`, same
     version, values:
     `githubConfigUrl: https://github.com/vymarkov/k8s-homelab`,
     `githubConfigSecret: gha-runner-github` (string, variation C),
     `runnerScaleSetName: gha-runners` / `gha-runners-<env>` (Helm
     parameter from `var.env`; git default `gha-runners-UNSET`; also
     `runs-on`),
     **`containerMode` unset**, `minRunners: 0`, `maxRunners: 3`,
     `controllerServiceAccount` set explicitly, full DinD `template`
     (Options §4) with both images pinned by digest and
     CPU/memory/`ephemeral-storage` on runner and `dind`,
     `automountServiceAccountToken: false`.
4. **Repository-level** runners only. Follow-up workflows (not this PR)
   select the runner with:

   ```yaml
   runs-on: ${{ (github.event_name != 'pull_request' || github.event.pull_request.head.repo.full_name == github.repository) && vars.RUNNER_LABEL || 'ubuntu-24.04' }}
   ```

   Set `vars.RUNNER_LABEL` to that **cluster’s** `gha-runners` /
   `gha-runners-<env>` when it should take the job. Unset
   `vars.RUNNER_LABEL` is `""`, so the `|| 'ubuntu-24.04'` fallback is
   required. There is **no** GitHub “repository variable default
   ubuntu-24.04”.
5. **Fine-grained PAT** in TF Secret `gha-runner-github` in `arc-runners`
   (key `github_token`).
6. **Ephemeral DinD**, privileged sidecar from the official chart, accepted
   risk in `arc-runners`. PSA labels on that namespace even though
   unlabeled k3d namespaces currently **accept** privileged pods
   (Evidence row 5).
7. **Security defaults:** no fork PRs on self-hosted; no
   `pull_request_target`; no Secret mounts from other apps; default-deny
   ingress when NP is on; pin runner/dind images; no SA token on the
   runner pod; `GHCR_TOKEN` jobs stay hosted.
8. **Workflows:** table in Options §6. First migrate
   `backstage-image.yml` PR `build` in **Ticket 4**, not this PR.

### Teardown, disable, upgrade, flags, failures

1. **Destroy order.** `AutoscalingRunnerSet` / `EphemeralRunner` carry
   finalizers the controller must clear. **`arc-runners` is destroyed
   while `arc-systems` still runs.** ADR-019: the namespace that holds
   the CRs `depends_on` the operator, so Terraform deletes the
   **dependent** resource first. Ticket 1:
   `kubernetes_namespace_v1.arc_runners` **`depends_on`
   `kubernetes_namespace_v1.arc_systems`** (and on the controller
   Helm release **if** Terraform ever owns it). That deletes
   `arc-runners` first, then `arc-systems`. The inverted edge
   (`arc_systems` depends_on `arc_runners`) would kill the controller
   first and leave CRs `Terminating`. Destroying this cluster’s
   AutoscalingRunnerSet unregisters **that cluster’s `gha-runners` /
   `gha-runners-<env>` only**, not another cluster’s scale set.
2. **Disable path** (ApplicationSet
   `preserveResourcesOnDeletion: true`): turning the overlay to
   `"false"` **removes the Application CRs and leaves cluster objects**.
   Explicit uninstall, in order: (1) disable / delete the scale-set
   Application (`self-hosted-github-runners`) and wait until
   EphemeralRunner objects are gone, (2) disable / delete
   `platform-gha-runner-scale-set-controller`, (3) delete the four
   `actions.github.com` CRDs only after no CRs remain, (4) TF flag off
   to remove namespaces/Secret/NP. Helm/Argo will **not** delete CRDs
   on step 2.
3. **Upgrade.** Bump **both** charts to the **same** version in
   `features.yaml`. Helm and Argo **do not upgrade CRDs** on chart
   bump; apply the new CRD YAML (SSA) from the new controller chart
   **before** or with the controller sync (Ticket 2 runbook).
4. **TF flag vs overlay.** They are independent. Overlay on +
   `github_actions_runners_enabled` off + `createNamespace: "false"` →
   Argo sync **fails** (namespace and Secret missing). Flag on + overlay
   off → empty namespaces + Secret, no controller. Intended: both on
   for k3d, both off for prod/DR in v1. Ticket 1 may warn on mismatch
   (same idea as Verdaccio overlay-vs-flag).
5. **Failure modes.**
   1. PAT expired/revoked: listener cannot refresh jobs; queued
      workflows sit on that cluster’s `gha-runners` / `gha-runners-<env>`
      until the Secret is rotated and the listener restarted.
   2. Listener down: same symptom; controller logs show
      AutoscalingListener unhealthy.
   3. `maxRunners: 3` already running: further jobs wait.
   4. Node CPU / memory / disk pressure: up to **three** privileged
      DinD pods share `homelab-sandbox-101` with the rest of k3d.
      `ephemeral-storage` and CPU/memory limits (Options §4) evict or
      throttle a bake; without them the node fills (GitHub-hosted
      already hits this; that is why `free-disk-space` exists). Three
      concurrent **runner-like** pods **did schedule** on k3d (Evidence
      row 10); that check was idle `hello-world`, not a bake, so
      eviction under a real image build is still unproven.
   5. Deprecated runner pin: same queued-jobs symptom as (1)/(2);
      listener/broker **403** `Runner version vX is deprecated and
      cannot receive messages`; pods exit 0 without taking work. Fix:
      bump the digest pin (Options §5 Security, image provenance).

## Verification

All k3d commands ran on Vitaly’s private worker **`homelab-sandbox-101`**
(Cursor private worker id `65a84aeb-8012-463b-9453-c16bd5fddbcf`;
container hostname `2cec80576e94`), cluster **`k3d-homelab-sandbox`**,
kubecontext `k3d-homelab-sandbox`, node
`k3d-homelab-sandbox-server-0` (`v1.32.5+k3s1`). Date: 2026-11-01.
Helm `v3.19.1`. Argo CD image `quay.io/argoproj/argocd:v3.2.6`.
**No GitHub App/PAT was present. Registration against GitHub was NOT RUN.**

Machine rule for every implement ticket: **Vitaly’s own machines only**
(`homelab-sandbox-101` or `homelab-cursor-agent-prod-0/1/2`). Never a
cloud VM. Never prod/DR apply.

**CRDs before the first helm install:** `kubectl api-resources | rg -i
'runner|autoscalingrunner'` printed **no names**. Helm history of that
throwaway release is **gone** after uninstall, so this is not a helm
history proof. CRD `creationTimestamp`s after that install were
`2026-11-01T17:25:14Z`, aligned with `helm upgrade --install` at
`17:25:17Z`. Those four CRDs were then deleted. They are **not** claimed
to have been absent by any stronger evidence. **This document does not
delete `actions.github.com` CRDs again.** The later Argo probe
recreated them (`creationTimestamp` `2026-11-01T17:39:54Z`). **Dated
live state (2026-11-01, homelab-sandbox-101 / k3d-homelab-sandbox):**
those four CRDs were left installed with **no** controller. Ticket 2
may adopt them via SSA. Cleanup is **Vitaly’s** call; this ADR does
not treat that snapshot as forever-true cluster inventory.

| # | Command / check | Host | Result | Date |
| --- | --- | --- | --- | --- |
| 1 | `helm pull oci://ghcr.io/actions/actions-runner-controller-charts/gha-runner-scale-set-controller --version 0.15.1` | homelab-sandbox-101 | Digest `sha256:c2497a6dedaaa723322abfe9ea2f5a81b9b8fbb90b38e45d7835b6c7629a3aae`. Chart/appVersion 0.15.1. | 2026-11-01 |
| 2 | `helm pull …/gha-runner-scale-set --version 0.15.1` | homelab-sandbox-101 | Digest `sha256:2ae7e43db61047aa3c4182e73c8f58ace35e796fa07d41b64fb3c39e81e1f365`. | 2026-11-01 |
| 3 | `helm template` controller `--include-crds` | homelab-sandbox-101 | 4 CRDs, ClusterRole, ClusterRoleBinding, Deployment, Role, RoleBinding, ServiceAccount. | 2026-11-01 |
| 4 | `helm template` scale set, `containerMode` **unset**, full DinD `template` (chart 0.15.1 documented spec + pins/resources), Helm release / `runnerScaleSetName=self-hosted-github-runners`, `maxRunners=3`, `controllerServiceAccount` set | homelab-sandbox-101 (offline, no cluster change) | **Exactly one** container `name: dind` (plus `init-dind-externals`, one `runner`). `privileged: true`, `restartPolicy: Always`, `startupProbe` `docker info`, volumes `work`/`dind-sock`/`dind-externals`, runner `DOCKER_HOST`. DinD image `docker:27.4.1-dind` (implement PR pins digest). AutoscalingRunnerSet name `self-hosted-github-runners`. Manager Role secrets verbs: **create, delete, get, list, patch, update** (no `resourceNames`). Combining `containerMode.type: dind` with a `dind` override was **not** used; that path is known to emit two `dind` init containers. | 2026-11-01 |
| 5 | Privileged `docker:27.4.1-dind` in unlabeled ns `adr027-arc-baseline` and PSA-privileged `adr027-arc-runners`; `docker info`; `docker run --rm hello-world` | homelab-sandbox-101 / k3d-homelab-sandbox | Both pods Running. Unlabeled ns **accepted** privileged (no PSA enforce). `ServerVersion=27.4.1`. `hello-world` succeeded. Nested k3d-in-DinD **NOT RUN**. Namespaces deleted. | 2026-11-01 |
| 6 | `helm upgrade --install adr027-arc` controller 0.15.1 in `adr027-arc-systems --wait` | homelab-sandbox-101 / k3d-homelab-sandbox | STATUS deployed; controller pod 1/1 Running. Then `helm uninstall` + delete those throwaway namespaces. Scale-set chart **not** installed (would call GitHub). | 2026-11-01 |
| 7 | `kubectl get networkpolicy -A` | homelab-sandbox-101 / k3d-homelab-sandbox | No resources. `arc-*` would not inherit `platform-apps` default-deny. Deny enforcement **NOT RUN**. | 2026-11-01 |
| 8 | Standalone Argo CD `Application` `adr027-arc-oci-probe` in namespace `argocd`, `repoURL: ghcr.io/actions/actions-runner-controller-charts` (no `oci://`), `chart: gha-runner-scale-set-controller`, `targetRevision: 0.15.1`, dest ns `adr027-argo-oci`, `CreateNamespace=true`, `ServerSideApply=true`. **Did not** retarget `root`, **did not** `just provision`. No extra repository Secret. `argocd app sync --core` from ns `argocd`. | homelab-sandbox-101 / k3d-homelab-sandbox | Sync **Succeeded** in 1s. CRDs **serverside-applied**. Deploy Available; pod 1/1 Running. **No** `enableOCI` Secret. `root` stayed `Synced/Healthy` `path=argocd/bootstrap`. Application object `sync=Synced` **`health=Degraded`** ~10s after sync while the Deployment was Available. **Unexplained:** the Application was deleted before a second health poll; `status.resources[].health` was **not** dumped, so the degraded kind/name is unknown. Sync progress listed some CRDs as `Running` then `Synced/Healthy`, which is consistent with CRDs still establishing, but that is an inference. Ticket 2 waits for Application **Healthy** or records the degraded resource. Deleted Application, dest ns, probe ClusterRole/Binding. Four CRDs left (dated note above). | 2026-11-01 |
| 9 | GitHub registration | — | **NOT RUN** (no App/PAT). | 2026-11-01 |
| 10 | Throwaway ns `adr027-cap3` (PSA privileged). Three pods `adr027-cap-{0,1,2}` mirroring Options §4 / chart 0.15.1 DinD `template`: `init-dind-externals` (`actions-runner:latest`), native sidecar `dind` (`docker:27.4.1-dind`, `privileged: true`, `restartPolicy: Always`, requests `500m`/`1Gi`/`4Gi` eph, limits `2`/`4Gi`/`8Gi`), `runner` (`actions-runner:latest`, `DOCKER_HOST=unix:///var/run/docker.sock`, requests `250m`/`512Mi`/`1Gi` eph, limits `1`/`2Gi`/`2Gi`, `docker run --rm hello-world` then `sleep`), volumes `work`/`dind-sock`/`dind-externals`, `automountServiceAccountToken: false`. Concurrent `kubectl wait --for=condition=Ready`. Before/during: `kubectl top node`, `kubectl describe node` Allocated, `docker exec k3d-homelab-sandbox-server-0 df -h /`. Then `kubectl delete ns adr027-cap3` only. | homelab-sandbox-101 / k3d-homelab-sandbox (`2cec80576e94`) | All three **Scheduled** then **2/2 Ready** on `k3d-homelab-sandbox-server-0` (IPs `10.42.0.211`–`213`) in ~27s. Node allocatable **24 CPU / ~92 Gi**. **Before** (same node after later ns delete; matches pre-delta): allocated **827m (3%) / 1843Mi (1%) / eph 0**; `kubectl top` ~88–216m / ~3100–3251Mi (3%). **During:** allocated **3077m (12%) / 11900m (49%)**, mem **6451Mi (6%) / 23210Mi (24%)**, eph **15Gi (1%) / 30Gi (3%)** (= +2.25 CPU / 4.5 Gi / 15 Gi req, +9 CPU / 18 Gi / 30 Gi lim). `kubectl top` while Ready: **95–112m / 3336Mi (3%)** (hello-world already finished; containers ~1m/33Mi dind, ~0m runner). `df` overlay **930G 568G used 62%** (before ~566G / 62%). Conditions: MemoryPressure/DiskPressure/PIDPressure **False**; node Events **none**; ns Warning/Evicted **none**. All three runners printed `Hello from Docker!`. Nested k3d-in-DinD still **NOT RUN**. GitHub registration still **NOT RUN**. Namespace deleted; no other ns/CRD/Tailscale change. | 2026-11-01 |

## Follow-up implementation tickets

Each ticket is a later PR. This ADR does not implement them and does
**not** change `.github/workflows/`.

1. **`feat(runners): Terraform arc-systems/arc-runners, PAT Secret, PSA, NetworkPolicy`**
   - Scope: `github_actions_runners_enabled`; namespaces;
     **`kubernetes_namespace_v1.arc_runners` `depends_on`
     `arc_systems`** (ADR-019: CR namespace depends on the operator so
     **runners destroy first**); if TF ever owns the controller
     release, `arc_runners` depends_on that too; PSA;
     `kubernetes_secret_v1` `gha-runner-github`; ingress-deny when
     `network_policies_enabled` (listener egress is from `arc-systems`);
     wire `examples/complete` true; do not wire DR/prod apply. Update
     **AGENTS.md “What NOT to do”** exception lists: secret-inlining
     exception for TF `Secret/gha-runner-github`; namespace-creation
     exception for TF-owned `arc-systems` / `arc-runners`.
   - Acceptance: `terraform plan` on `examples/complete` shows the objects
     when the flag is on; prod module default remains no objects; no
     plaintext token in git; destroy plan deletes **`arc-runners` before
     `arc-systems`**.
2. **`feat(runners): Argo CD ARC controller and k3d scale set (charts 0.15.1)`**
   - Scope: `features.yaml` entries `enabled: "false"`, k3d overlay
     `"true"`, ApplicationSet name / Helm release /
     `runnerScaleSetName` from `var.env` (`gha-runners` /
     `gha-runners-<env>`), **one** values file,
     **`containerMode` unset**, full DinD `template` (chart documented
     spec), image digest pins, `controllerServiceAccount`,
     `automountServiceAccountToken: false`, `ephemeral-storage`,
     `createNamespace: "false"`. `chartRepo` without `oci://`. CRD
     upgrade note. SSA may **adopt** the four `actions.github.com` CRDs
     left by the 2026-11-01 ADR probe (Vitaly decides any cleanup).
   - Acceptance: `helm template` of the values file renders **exactly
     one** container `name: dind` (plus `init-dind-externals` and
     `runner`). Argo apps **Synced and Healthy** on k3d after ticket 1
     Secret exists (or the degraded kind/name is recorded); public OCI,
     SSA CRDs, no repository Secret required on this cluster; no Helm
     values token; prod overlay still false.
3. **`chore(runners): Vitaly PAT + confirm runner in repo Settings`** (manual)
   - Scope: mint fine-grained PAT; put encrypted
     `gha_runners.github_token` in committed
     `examples/complete/secrets.enc.yaml` (k3d) and/or
     `gha_runner_github_token` in that cluster’s SOPS tfvars (prod);
     apply **only** on Vitaly’s own machines (`homelab-sandbox-101` or
     `homelab-cursor-agent-prod-0/1/2`), never a cloud VM, never
     prod/DR terraform.
   - Acceptance: Settings → Actions → Runners shows scale set
     `gha-runners` / `gha-runners-<env>` for that cluster; a `workflow_dispatch`
     smoke job with `runs-on:` matching that name completes.
     **Blocked on Vitaly.**
4. **`ci(runners): RUNNER_LABEL and migrate backstage-image PR build`**
   - Scope: **separate PR** (not this ADR). Repository variable
     `RUNNER_LABEL`; Decision 4 `runs-on` expression on the `build`
     job only; do not move `publish` yet.
   - Acceptance: a non-fork PR `build` runs on
     `gha-runners` / `gha-runners-<env>` (via `vars.RUNNER_LABEL`) when the variable is set; fork PRs
     (once public) use `ubuntu-24.04`; unsetting the variable + fallback
     keeps hosted runners.
5. **`ci(runners): remaining Docker workflows after smoke`**
   - Scope: `backstage-image` publish (job-scoped `GITHUB_TOKEN` only);
     never `GHCR_TOKEN` workflows until explicitly accepted; **never**
     the arm64 prebuild matrix; **never** `dr-test`; **never**
     `verdaccio-npm.yml`.
   - Acceptance: table in this ADR updated in that PR.
6. **`docs(runners): runbook (PAT rotation, disable/upgrade, fork-PR)`**
   - Scope: `docs/runbooks/`; disable path (Decision teardown);
     CRD upgrade; GitHub names `gha-runners` / `gha-runners-<env>`.
   - Acceptance: rotation steps without printing secrets; public-repo
     checklist points at PR #44.

## Open questions for Vitaly

None remaining. Items 1–8 from the first draft were answered
2026-11-01 (Recommendation), plus per-cluster
`gha-runners` / `gha-runners-<env>` (2026-11-03) and `maxRunners: 3` /
`minRunners: 0`.

Still **UNVERIFIED** (not owner decisions): fork-PR emptiness of
`vars.*`; whether a user-owned GitHub App registers repository-scope
ARC; NetworkPolicy **deny** on a CNI that enforces it; nested
k3d-in-DinD; GitHub registration of the scale set.

## Consequences

- CI image builds *can* use homelab CPU/disk and skip GitHub-hosted
  minutes once a later PR points `RUNNER_LABEL` at that cluster’s
  `gha-runners` / `gha-runners-<env>`. Arm64 GitHub runners remain required
  for ADR-011.
- A job on the scale set is **in the cluster network**. Egress
  restriction is **not enforced** on prod flannel or on this k3d.
  **Accepted risk (Vitaly, 2026-11-01, privileged DinD):** a malicious
  workflow can use the node kernel via dind and can reach ClusterIPs
  until NP egress exists. Fork PRs must never use a
  `gha-runners*` scale set.
- **Capacity (Vitaly, 2026-11-01, `maxRunners: 3`):** up to three
  privileged DinD pods compete with the rest of k3d for CPU, memory and
  disk on `homelab-sandbox-101`. Requests/limits in Options §4 are the
  intended cap. On 2026-11-01 those three **runner-like** pods
  **scheduled and stayed Ready** next to the existing platform
  (Evidence row 10): node allocated requests rose **827m → 3077m**
  CPU and **1843Mi → 6451Mi** memory, plus **15Gi** ephemeral-storage
  requests, with **no** Memory/Disk/PID pressure and **no** eviction.
  That load was idle `hello-world`, not a bake; a real image build can
  still fill ephemeral-storage up to the 30 Gi limit.
- Two clusters with the **same** `env` still share one GitHub name; use
  distinct `env` values (same practice as Tailscale hostnames).
- Hand-applied Argo Applications (sandbox probes tracking a feature
  branch) must be deleted or adopted by the ApplicationSet **before**
  deleting that branch or switching `root` to `argocd/profiles/k3d`, or
  they drift from Git (review N-2). After adopt or recreate of
  `self-hosted-github-runners`, re-run
  `terraform apply -replace='module.k8s.terraform_data.gha_runner_scale_set_helm_name[0]'`
  with the same `env` and `KUBE_CONFIG_PATH` as that cluster
  (`terraform/` root apply omits `module.k8s.`). Until then
  `gha-runners-UNSET` cannot register prod `gha-runners`. `PruneLast=true`
  keeps the live ARS until `-replace` (it does not inject the name).
- ARC CRDs and a ClusterRole appear when the controller syncs. Helm/Argo
  **do not** delete CRDs on uninstall. Do not treat a dated k3d leftover
  as current inventory (Verification, 2026-11-01).
- `minRunners: 0` avoids idle runner/DinD cost; controller + listener
  remain in **`arc-systems`**.
- Chart 0.15.1 defaults to **`:latest` runner and unpinned `docker:dind`**;
  the implement PR must pin digests and **re-pin** when GitHub deprecates
  the runner (Options §5 Security, image provenance).
- Prod is unchanged until Vitaly edits the overlay and tfvars.
- `GHCR_TOKEN` stays off self-hosted runners in v1.

## Rollout

1. This docs PR. Decisions already accepted by Vitaly, 2026-11-01.
2. Tickets 1–2 **only** on worker `homelab-sandbox-101` (or the listed
   homelab Cursor machines) and cluster `k3d-homelab-sandbox`. Never a
   cloud VM. Never `terraform/` or `terraform-dr/` apply.
3. Ticket 3 is Vitaly (PAT).
4. Ticket 4 is a **separate** workflow PR.
5. Prod: Vitaly only (`features.prod.yaml` + PAT in prod tfvars). Prod
   GitHub name is `gha-runners` (empty suffix), distinct from k3d
   `gha-runners-<env>`.
