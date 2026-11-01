# ADR-027: Self-hosted GitHub Actions runners (ARC `gha-runner-scale-set`) for `vymarkov/k8s-homelab`

- Status: **Proposed** (Vitaly confirms the Decision; not Accepted until then)
- Date: 2026-11-01
- Deciders: Vitaly Markov
- Related: [issue #73](https://github.com/vymarkov/k8s-homelab/issues/73),
  [ADR-002](ADR-002-argocd-gitops-minimal-terraform.md) (Argo CD GitOps, minimal Terraform),
  [ADR-003](ADR-003-two-command-platform-bootstrap.md) (platform vs day-2),
  [ADR-005](ADR-005-sops-in-cluster.md) (SOPS / credentials),
  [ADR-010](ADR-010-cursor-my-machines-dind.md) (privileged DinD on the cluster),
  [ADR-011](ADR-011-coder-devcontainer-ghcr-prebuild.md) (GHCR image builds),
  [ADR-019](ADR-019-shared-platform-namespaces.md) (operators and Secret-read Roles),
  [ADR-025](ADR-025-in-cluster-s3.md) / overlay convention (ADR-026): `features.yaml` plus
  `features.<profile>.yaml` via ApplicationSet merge generator; new apps on k3d first,
  off on prod/DR until Vitaly enables.
  [PR #44](https://github.com/vymarkov/k8s-homelab/pull/44) (pre-public checklist).
- Spec: GitHub Actions Runner Controller (ARC) **scale-set** charts only
  (`gha-runner-scale-set-controller` + `gha-runner-scale-set`), not the
  legacy summerwind `actions-runner-controller` chart.

## Context

Issue #73 asks to record the decision **before** implementation: deploy
self-hosted GitHub Actions runners and connect them to
`vymarkov/k8s-homelab`.

Facts checked 2026-11-01:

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
- **F3. GitOps ownership (ADR-002 / ADR-003 / overlay convention).** Day-2
  apps are Argo CD via `argocd/config/features.yaml` plus
  `features.<profile>.yaml` (ApplicationSet **merge** generator). Terraform
  owns bootstrap, namespaces it must write into first, and secrets the
  ADRs say it owns. New apps are **enabled on k3d first**; prod/DR overlays
  stay off until Vitaly flips them. Platform operators whose CRs carry
  **finalizers** get their **own** namespace (ADR-019), not
  `platform-apps` / `platform-system`.
- **F4. Official ARC.** GitHub documents
  [Actions Runner Controller](https://docs.github.com/en/actions/hosting-your-own-runners/managing-self-hosted-runners-with-actions-runner-controller/about-actions-runner-controller)
  as Helm OCI charts:
  `oci://ghcr.io/actions/actions-runner-controller-charts/gha-runner-scale-set-controller`
  and `…/gha-runner-scale-set`. Pin for this ADR:
  **chart/appVersion `0.15.1`** (released 2026-10-23). Controller chart
  digest `sha256:c2497a6dedaaa723322abfe9ea2f5a81b9b8fbb90b38e45d7835b6c7629a3aae`.
  Scale-set chart digest
  `sha256:2ae7e43db61047aa3c4182e73c8f58ace35e796fa07d41b64fb3c39e81e1f365`.
  Runners are **ephemeral** (`EphemeralRunner` CRs; job pod, then delete).
  `containerMode.type` is `dind`, `kubernetes`, or `kubernetes-novolume`.
  The scale-set name **is** the `runs-on` label.
- **F5. Auth to GitHub (official docs, 2026-11-01).** ARC accepts a GitHub
  App, a classic PAT, or a **fine-grained PAT**. The GitHub App procedure
  is written as an **organization-owned** App, installed on the org, with
  Organization permission **Self-hosted runners: Read and write**, and
  Repository **Administration: Read and write** only when registering at
  **repository** scope. Classic PAT: `repo` for repository runners.
  Fine-grained PAT for repository runners: **Administration: Read and
  write** on that repository. Vault/Azure Key Vault (chart ≥ 0.12.0) is
  unused here.
- **F6. Credentials in this repo (ADR-005 / ADR-026 pattern).** Day-2 app
  passwords go through encrypted `SopsSecret` CRs. Exceptions already used:
  TF `Secret` objects for bootstrap (age key) and for **per-cluster**
  material that cannot be one Git ciphertext (Verdaccio S3/htpasswd). Helm
  values in Git must not contain tokens.
- **F7. DinD today (ADR-010).** Cursor My Machines workers run **nested
  privileged DinD** in `cursor-agents` with namespace PSA `privileged`.
  Coder workspaces use a privileged `docker:dind` sidecar
  (`coder-workspaces`). Those workers are **Cursor**, not GitHub Actions.
  Reusing them as GHA runners would mix products and identities.
- **F8. NetworkPolicy.** `terraform/network-policies.tf` is **ingress-only**,
  gated by `network_policies_enabled`, on `platform-apps`,
  `platform-system`, and `garage`. Prod Talos uses flannel and does not
  enforce NetworkPolicy (ADR-019). On k3d `homelab-sandbox` the objects
  can exist while kube-router FORWARD/OUTPUT stay empty, so **deny is not
  a k3d proof**. On 2026-11-01 this cluster had **no** NetworkPolicy
  objects (`kubectl get networkpolicy -A` empty).
- **F9. Workflows on `master` (this ADR’s base).** There is **no**
  workflow named `test-cluster`. `TODO.md` item “Setup GitHub Actions
  Workflow to create Kubernetes cluster…” is checked; the closest file is
  `.github/workflows/dr-test.yaml` (`workflow_dispatch` only; `push:` is
  commented out). Local k3d is `just k3d-up` / `examples/complete/`, not
  GHA.

  | File | `on` | `runs-on` | Docker / k3d? |
  | --- | --- | --- | --- |
  | `homepage-checks.yaml` | `push`, `pull_request` (paths) | `ubuntu-latest` | No (Go/yq/kustomize/terraform) |
  | `helm-charts.yaml` | `push`, `pull_request` (paths) | `ubuntu-latest` | No (`helm lint` / `helm template`) |
  | `backstage-image.yml` | `pull_request`, `push` `master`, `workflow_dispatch` | `ubuntu-24.04` | Docker Buildx; no k3d |
  | `devcontainer-prebuild.yml` | `schedule` `30 8 * * *`, `push` `master` (paths), `workflow_dispatch` | matrix `ubuntu-24.04` + `ubuntu-24.04-arm`; manifest `ubuntu-24.04` | Docker / `devcontainers/ci`; **native arm64**; 180 min; `free-disk-space` because runner disk fills |
  | `devcontainer-build-and-push.yml` | `schedule` `0 8 * * *`, `push` (paths), `workflow_dispatch` | `ubuntu-24.04` | Docker Buildx + cosign; `free-disk-space` |
  | `dr-test.yaml` | `workflow_dispatch` only | `ubuntu-latest` | Creates a **Hetzner** k3s cluster (`hetzner-k3s`); not k3d |

  Unmerged ADR-026 work adds `verdaccio-image.yml` and `verdaccio-npm.yml`
  (Buildx / QEMU, and Tailscale `tag:ci`). Those follow the same
  self-hosted rules when they land; they are not on `master` today.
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

## Native vs custom

| Piece | Native (use this) | Custom (this repo only) |
| --- | --- | --- |
| Controller + CRDs | Official `gha-runner-scale-set-controller` 0.15.1 OCI | Values files under `argocd/…`; pin + `controllerServiceAccount` |
| Scale set / ephemeral pods | Official `gha-runner-scale-set` 0.15.1; `minRunners` / `maxRunners`; `runnerScaleSetName` as `runs-on` | Per-profile scale-set **name**; resource requests |
| DinD | Chart `containerMode.type: dind` (privileged `docker:dind` sidecar, `DOCKER_HOST` unix socket) | Pin images by digest; PSA labels |
| Kubernetes mode | Chart `containerMode.type: kubernetes` | Not used in v1 |
| Enable per cluster | ApplicationSet **merge** generator + `features.<profile>.yaml` (`enabled` only) | Two new `features.yaml` helm rows |
| Secrets | Chart `githubConfigSecret: <name>` (pre-defined Secret, variation C) | Terraform `kubernetes_secret_v1` from SOPS tfvars (Decision 3) |
| Namespaces / PSA / NetworkPolicy | — | Terraform, dedicated ns (ADR-019) |
| Workflow rollout | GitHub `runs-on` | Repo variable `RUNNER_LABEL`; fork-PR `if:` |
| Cursor My Machines / extra controller code | — | **Out of scope** |

Do **not** vendor the charts under `helm/charts/` (no Chart.yaml bump).
Do **not** write a custom runner Deployment.

## Options

### 1. Where they run and who deploys them

1. **ARC in the existing Kubernetes cluster, Argo CD from git, Terraform
   only for namespace / PSA / Secret / NetworkPolicy.** **Chosen
   (Proposed).** Aligns with ADR-002/003/026. Enable via overlay: k3d
   first, prod/DR off.
2. Terraform `helm_release` of the same charts. Rejected for the
   workload: that is a day-2 app with an upstream Helm chart, which Argo
   already deploys (CNPG operator, Backstage, …). TF `helm_release` would
   dual-own if Argo also synced it.
3. Separate VMs + systemd `actions/runner`. Rejected for v1: more
   machines, no GitOps, persistent dirty disks unless extra cleanup.
4. Cursor My Machines workers (ADR-010) as GHA runners. Rejected:
   different product, Cursor API key, not registered with GitHub Actions.
5. Only on Talos/prod, skip k3d. Rejected: lab rule is k3d first.

Placement inside the cluster:

- **Not** `platform-apps` / `platform-system`: AutoscalingRunnerSet CRs
  have **finalizers**; the scale-set Role **`get`/`list`/`patch` Secrets**
  with no `resourceNames` (chart 0.15.1 `manager_role.yaml`). ADR-019
  forbids that Role in a shared namespace.
- Controller namespace **`arc-systems`**, runner namespace
  **`arc-runners`** (GitHub quickstart names). Terraform creates both
  when the TF flag is on; Argo `createNamespace: "false"`.

Target cluster: **k3d `homelab-sandbox` first**. Homelab k3s/Talos only
when Vitaly sets `features.prod.yaml`. DR does not get runners in v1
(`terraform-dr` does not wire the flag).

### 2. Scope and `runs-on`

1. **Repository-level** for `vymarkov/k8s-homelab` only. **Chosen.**
2. User-account-wide runners. **Impossible** on a personal account.
3. Org-level. **Impossible** until there is an org.

Scale-set names (must be unique in the GitHub repo; two clusters must not
share one name):

| Cluster | `runnerScaleSetName` / `runs-on` |
| --- | --- |
| k3d | `k8s-homelab-k3d` |
| prod/Talos (later) | `k8s-homelab-talos` |

Jobs use `runs-on: ${{ vars.RUNNER_LABEL }}` with repository variable
default `ubuntu-24.04` (or `ubuntu-latest` where that is today’s value)
until Vitaly points it at `k8s-homelab-k3d`.

### 3. Authentication and storage

1. **Fine-grained PAT, one repository, Terraform Secret.** **Chosen
   (Proposed).** Matches GitHub’s repository-runner path on a **user**
   account. Blast radius: this repo’s Administration permission only.
   Rotation: Vitaly mints a new token and updates SOPS tfvars + apply
   (Reloader is **not** watching `arc-runners`; rolling the listener is
   an implement detail: annotate or bounce the scale set).
2. Classic PAT `repo`. Rejected: every private repo the user owns.
3. GitHub App (org procedure). Better long-term (installation token,
   no user PAT, rotation of the private key is rare). **Blocked for v1
   by GitHub’s org-owned App write-up** and by not having an org. If
   Vitaly creates a **user-owned** App, installs it on his account, and
   grants repository Administration R/W, ARC’s Secret keys
   (`github_app_id`, `github_app_installation_id`,
   `github_app_private_key`) are the same shape — Open question 1.
4. Committed encrypted `SopsSecret` for the PAT. Valid ADR-005 path
   (same ciphertext on every cluster). **Not chosen for v1:** the PAT is
   minted by Vitaly and already fits **SOPS tfvars → Terraform Secret**,
   like other operator credentials; the scale set must not start until
   the Secret exists (same order as Verdaccio TF secrets). A SopsSecret
   directory app remains a follow-up if he wants Git as the only copy.

**Manual (Vitaly):** GitHub → Settings → Developer settings → Fine-grained
PAT:

1. Resource owner `vymarkov`, repository **Only select repositories** →
   `k8s-homelab`.
2. Repository permissions: **Administration: Read and write**; Metadata
   stays Read (mandatory).
3. No account-level permissions.
4. Put the token in encrypted tfvars as
   `gha_runner_github_token` (name locked in the implement PR). Never
   Helm values, never the ADR, never CI logs.

If he chooses a GitHub App instead, create it himself (Homepage URL
`https://github.com/actions/actions-runner-controller`), permissions
above, generate a private key, install on the account/repo, then TF
Secret keys `github_app_*` instead of `github_token`.

### 4. Ephemeral vs persistent, scale, cache, DinD

1. **Ephemeral ARC scale set, `containerMode.type: dind`, `minRunners: 0`,
   `maxRunners: 1` on k3d (`2` later on Talos).** **Chosen.** Official
   dind sidecar is privileged (`privileged: true` on container `dind` in
   chart 0.15.1). Same class of risk as ADR-010, isolated to
   `arc-runners`.
2. Persistent VM runners. Rejected (dirty workspace, no scale-to-zero).
3. `containerMode: kubernetes` / `kubernetes-novolume`. Rejected for v1:
   `docker/build-push-action`, `devcontainers/ci`, and any future k3d-in-CI
   need a Docker daemon. Keep as the path if privileged is later forbidden.
4. Hand-written privileged sidecar next to a custom runner. Rejected:
   reimplements official dind mode.

Resources (homelab, starting point for values; tune in implement):

- Runner pod requests `500m` / `1Gi`, limits `2` CPU / `4Gi` (runner +
  dind share the pod).
- k3d **max 1** so a job cannot starve Argo/CNPG/Garage on the single
  node.
- Cache: GitHub Actions cache (`type=gha`) stays on GitHub. No extra
  PVC for `/var/lib/docker` in v1 (ephemeral; cold Docker layers). A
  cache PVC is a follow-up if bakes are too slow on self-hosted.

Privileged-pod risk: dind is root on the **node kernel** of the cluster
that runs the runner. A malicious workflow can use that. Mitigations:
repository-only registration, no fork PRs, `minRunners: 0`, dedicated
namespace, runner SA is the chart’s
`*-gha-rs-no-permission` account, no prod Secret mounts.

### 5. Security

1. **Private repo today; self-hosted jobs only for this repository’s
   branches / trusted events; stay off fork PRs even after public.**
   **Chosen.**
2. Run `pull_request` from forks on self-hosted. **Rejected.**
3. `pull_request_target` on self-hosted. **Rejected.**

When public (PR #44): keep image/check workflows on `pull_request` (not
`_target`); require approval for first-time contributors in repo Actions
settings; self-hosted jobs get

`if: github.event.pull_request.head.repo.full_name == github.repository`
(and skip when that is false so GitHub-hosted can still run the PR).

Network:

- Runners need **egress** to `github.com`, `*.actions.githubusercontent.com`,
  GHCR, Docker Hub (and Tailscale only if a job uses
  `tailscale/github-action`, as `verdaccio-npm` will). Existing policies
  do not restrict egress — **compatible**.
- **Ingress:** runners serve nothing. When `network_policies_enabled`,
  Terraform adds **default-deny ingress** on `arc-systems` and
  `arc-runners` (same shape as shared namespaces). Do not add allow-from
  `tailscale-system` unless a UI appears (none in v1).
- In-cluster runners can reach ClusterIPs (CNPG, Garage, Verdaccio
  Service) **without** Tailscale. That is more cluster access than
  GitHub-hosted + `tag:ci`. Do not mount `arcocd` / `postgresql` /
  `garage` Secrets. No extra Tailscale ACL tag for the pods themselves
  in v1 (they are not tailnet nodes). Ephemeral tagged keys stay a
  **GitHub-hosted** pattern (ADR-026 CI) until a job that still needs
  MagicDNS runs in-cluster.
- Image provenance: implement PR **pins**
  `ghcr.io/actions/actions-runner` and `docker:dind` **by digest**. Chart
  defaults use `:latest` / `docker:dind` floating tags — do not ship
  those.

### 6. Impact on existing workflows

| Workflow | v1 | Reason |
| --- | --- | --- |
| `homepage-checks.yaml` | **Stay GitHub-hosted** | Cheap, no Docker, proves nothing about DinD |
| `helm-charts.yaml` | **Stay GitHub-hosted** | Same |
| `backstage-image.yml` | **First candidate** to `vars.RUNNER_LABEL` (PR `build` job first, then `publish`) | Needs Docker; amd64; bounded 45 min |
| `devcontainer-build-and-push.yml` | Stay hosted until bakers fit on `maxRunners: 1` disk | Disk was the GitHub-hosted pain; self-hosted disk is the k3d node |
| `devcontainer-prebuild.yml` | **Stay GitHub-hosted** for **arm64**; amd64 **optional later** | No arm64 homelab node (F11) |
| `dr-test.yaml` | **Stay GitHub-hosted** | Must not create Hetzner DR from inside the homelab cluster; `push` stays off |
| “test-cluster” / k3d-in-GHA | **Does not exist** on `master` | Do not invent a workflow in this ADR. Nested k3d-in-DinD is a later ticket if someone adds it |

Rollout: add `vars.RUNNER_LABEL` (default current hosted label) → migrate
**one** Docker job (`backstage-image` `build`) → keep the variable so a
revert is changing the GitHub variable, not a git revert. No dual
`matrix.os` in v1.

## Decision (Proposed)

1. **Run ARC on the cluster that already exists**, not on VMs and not on
   Cursor workers. **Argo CD** deploys the two official OCI charts
   **0.15.1**. **Terraform** owns `arc-systems` + `arc-runners`, PSA
   `privileged` on `arc-runners`, the GitHub credential Secret, and
   ingress-deny NetworkPolicies when that flag is on.
2. **`gha_runners_enabled`** in `terraform/` default **`false`**.
   `examples/complete` sets **`true`**. **Not** wired in `terraform-dr/`.
   `features.yaml` lists both apps `enabled: "false"`; **`features.k3d.yaml`**
   sets them `"true"`; **`features.prod.yaml` stays off** until Vitaly.
3. Two ApplicationSet helm rows (native merge generator):
   - `platform-gha-runner-scale-set-controller` → namespace `arc-systems`,
     wave before the scale set, `chartRepo: ghcr.io/actions/actions-runner-controller-charts`,
     `chart: gha-runner-scale-set-controller`, `chartVersion: "0.15.1"`.
     First OCI helm `chartRepo` in this repo (no `oci://` prefix in Argo).
   - `app-gha-runner-scale-set` → namespace `arc-runners`,
     `chart: gha-runner-scale-set`, same version, values:
     `githubConfigUrl: https://github.com/vymarkov/k8s-homelab`,
     `githubConfigSecret: gha-runner-github` (string, variation C),
     `runnerScaleSetName: k8s-homelab-k3d` (prod values file later uses
     `k8s-homelab-talos`), `containerMode.type: dind`, `minRunners: 0`,
     `maxRunners: 1`, `controllerServiceAccount` set explicitly,
     image digests pinned.
4. **Repository-level** runners only. `runs-on` is the scale-set name,
   selected through **`vars.RUNNER_LABEL`**.
5. **Fine-grained PAT** in TF Secret `gha-runner-github` in `arc-runners`
   (keys `github_token`). Vitaly creates the PAT (permissions in Options
   §3).
6. **Ephemeral DinD**, privileged sidecar from the official chart. PSA
   labels on `arc-runners` even though unlabeled k3d namespaces currently
   **accept** privileged pods (Verification).
7. **Security defaults:** no fork PRs on self-hosted; no
   `pull_request_target`; no Secret mounts from other apps; default-deny
   ingress when NP is on; pin runner/dind images.
8. **Workflows:** table in Options §6. First migrate
   `backstage-image.yml` PR `build` only after registration works.

## Verification

Cluster: `k3d-homelab-sandbox` (`k3d-homelab-sandbox-server-0`,
`v1.32.5+k3s1`). Date: 2026-11-01. Helm `v3.19.1`. Throwaway names
`adr027-arc-systems`, `adr027-arc-runners`, `adr027-arc-baseline`.
**No GitHub App/PAT was present. Registration against GitHub was NOT RUN.**

### RUN — chart pull and `helm template`

```text
helm pull oci://ghcr.io/actions/actions-runner-controller-charts/gha-runner-scale-set-controller --version 0.15.1
# Digest: sha256:c2497a6dedaaa723322abfe9ea2f5a81b9b8fbb90b38e45d7835b6c7629a3aae
helm pull oci://ghcr.io/actions/actions-runner-controller-charts/gha-runner-scale-set --version 0.15.1
# Digest: sha256:2ae7e43db61047aa3c4182e73c8f58ace35e796fa07d41b64fb3c39e81e1f365

helm template adr027-arc oci://…/gha-runner-scale-set-controller --version 0.15.1 \
  --namespace adr027-arc-systems --include-crds
# kinds: 4 CustomResourceDefinition, ClusterRole, ClusterRoleBinding,
# Deployment, Role, RoleBinding, ServiceAccount

helm template adr027-runners oci://…/gha-runner-scale-set --version 0.15.1 \
  --namespace adr027-arc-runners \
  --set githubConfigUrl=https://github.com/vymarkov/k8s-homelab \
  --set githubConfigSecret=adr027-placeholder \
  --set minRunners=0 --set maxRunners=1 --set containerMode.type=dind \
  --set runnerScaleSetName=k8s-homelab-k3d \
  --set controllerServiceAccount.name=adr027-arc-gha-rs-controller \
  --set controllerServiceAccount.namespace=adr027-arc-systems
# Without controllerServiceAccount, template fails:
# "No gha-rs-controller deployment found using label
#  (app.kubernetes.io/part-of=gha-rs-controller)"
# Rendered AutoscalingRunnerSet with privileged container `dind`
# image docker:dind, runner ghcr.io/actions/actions-runner:latest,
# SA k8s-homelab-k3d-gha-rs-no-permission.
# Manager Role includes secrets get/list/patch/update (no resourceNames).
```

### RUN — CRDs + controller in throwaway namespace

```text
helm upgrade --install adr027-arc \
  oci://ghcr.io/actions/actions-runner-controller-charts/gha-runner-scale-set-controller \
  --version 0.15.1 --namespace adr027-arc-systems --create-namespace --wait --timeout 180s
# STATUS: deployed
# pod adr027-arc-gha-rs-controller-… 1/1 Running 10.42.0.207
# CRDs: autoscalinglisteners, autoscalingrunnersets,
#       ephemeralrunners, ephemeralrunnersets.actions.github.com
```

Scale-set **helm install was not applied** (would call GitHub with a
placeholder Secret).

### RUN — privileged DinD under k3d

Unlabeled namespace `adr027-arc-baseline`: privileged `docker:27.4.1-dind`
pod **created and became Running** (this k3d has **no** PSA enforce on
unlabeled ns).

Namespace `adr027-arc-runners` labeled
`pod-security.kubernetes.io/enforce=privileged` (and audit/warn): same
image, `privileged: true`. Pod Ready. After dockerd’s TLS-warning delay:

```text
docker info → ServerVersion=27.4.1 CgroupDriver=cgroupfs
docker run --rm hello-world → success (pulled amd64 hello-world)
```

**Privileged DinD is allowed on this k3d node.** Nested k3d-in-DinD was
not attempted.

### RUN — NetworkPolicy layout

`kubectl get networkpolicy -A` → no resources. Proposed `arc-*`
namespaces are **outside** `platform-apps` / `platform-system` /
`garage`, so they do not inherit those default-deny objects. Compatible.
**Deny enforcement was NOT RUN** (flag off; k3d does not prove deny).

### NOT RUN — GitHub registration

No App, no PAT, no `github_token` in cluster. Did **not** install
`gha-runner-scale-set`, did **not** create `AutoscalingRunnerSet` live,
did **not** appear under repo Settings → Actions → Runners. Implement PR
cannot mark “runner lists as Idle/Offline” until Vitaly mints the token.

### Cleanup (throwaway only)

```text
helm uninstall adr027-arc -n adr027-arc-systems
kubectl delete ns adr027-arc-systems adr027-arc-runners adr027-arc-baseline
# Helm left the four actions.github.com CRDs (Helm does not delete CRDs).
kubectl delete crd autoscalinglisteners.actions.github.com \
  autoscalingrunnersets.actions.github.com \
  ephemeralrunners.actions.github.com \
  ephemeralrunnersets.actions.github.com
```

No leftover `adr027` namespaces, ClusterRoles, or those CRDs. Cluster
`k3d-homelab-sandbox` still Ready. No `just destroy` / `k3d-down` /
Tailscale deletes.

## Follow-up implementation tickets

Each ticket is a later PR. This ADR does not implement them.

1. **`feat(runners): Terraform arc-systems/arc-runners, PAT Secret, PSA, NetworkPolicy`**
   - Scope: `gha_runners_enabled`, namespaces, labels, `kubernetes_secret_v1`
     `gha-runner-github`, ingress-deny when `network_policies_enabled`,
     wire `examples/complete` true, do not wire DR/prod apply.
   - Acceptance: `terraform plan` on `examples/complete` shows the objects
     when the flag is on; prod module default remains no objects; no
     plaintext token in git.
2. **`feat(runners): Argo CD ARC controller and k3d scale set (charts 0.15.1)`**
   - Scope: `features.yaml` entries `enabled: "false"`, k3d overlay
     `"true"`, values with dind, pins, `controllerServiceAccount`,
     `createNamespace: "false"`.
   - Acceptance: Argo apps Synced/Healthy on k3d **after** ticket 1
     Secret exists; no Helm values token; prod overlay still false.
3. **`chore(runners): Vitaly PAT + confirm runner in repo Settings`** (manual)
   - Scope: mint fine-grained PAT, SOPS tfvars, apply sandbox only.
   - Acceptance: Settings → Actions → Runners shows scale set
     `k8s-homelab-k3d`; a `workflow_dispatch` smoke job with
     `runs-on: k8s-homelab-k3d` completes. **Blocked on Vitaly.**
4. **`ci(runners): RUNNER_LABEL and migrate backstage-image PR build`**
   - Scope: repository variable; `backstage-image.yml` `build` job only;
     fork-PR `if:` ready for public.
   - Acceptance: a non-fork PR build runs on the scale set; `publish` and
     other workflows unchanged; changing the variable back restores hosted
     runners without a git revert.
5. **`ci(runners): remaining Docker workflows after smoke`**
   - Scope: `backstage-image` publish, then
     `devcontainer-build-and-push` if node disk is enough; **never** the
     arm64 prebuild matrix; **never** `dr-test`.
   - Acceptance: table in this ADR updated in the same PR; arm64 still
     `ubuntu-24.04-arm`.
6. **`docs(runners): runbook (PAT rotation, scale-set names, fork-PR)`**
   - Scope: `docs/runbooks/` ; link from AGENTS.md only if Vitaly wants
     agent rules in that PR.
   - Acceptance: rotation steps without printing secrets; public-repo
     checklist points at PR #44.

## Open questions for Vitaly

Answer “all as recommended” or replace a row.

1. **GitHub App vs fine-grained PAT?**
   **Recommend:** fine-grained PAT on `vymarkov/k8s-homelab` only
   (Administration: Read and write). Switch to a GitHub App if/when the
   repo is under an org.
2. **In-cluster ARC vs VMs vs Cursor workers?**
   **Recommend:** in-cluster ARC on k3d first (Decision 1).
3. **Enable on prod/Talos in the first implement PR?**
   **Recommend:** no. `features.prod.yaml` stays `[]` / off.
4. **Is official privileged DinD acceptable** (same class as ADR-010)?
   **Recommend:** yes, confined to `arc-runners`, `maxRunners: 1` on k3d.
   If no, v1 cannot run the image-build workflows; use kubernetes mode
   only for helm/Go checks (which we leave on GitHub-hosted anyway).
5. **TF Secret vs committed `SopsSecret`?**
   **Recommend:** Terraform Secret from SOPS tfvars (Decision 5).
6. **First workflow to move?**
   **Recommend:** `backstage-image.yml` job `build` via `vars.RUNNER_LABEL`.
7. **Scale-set names `k8s-homelab-k3d` / `k8s-homelab-talos`?**
   **Recommend:** those strings (must differ per cluster).
8. **`maxRunners` on k3d = 1 (Talos later 2)?**
   **Recommend:** yes.

## Consequences

- CI image builds can use homelab CPU/disk and **do not use GitHub-hosted
  minutes** once `RUNNER_LABEL` points at the scale set. Arm64 GitHub
  runners remain required for ADR-011.
- A job on the scale set is **in the cluster network**. Compromise of a
  workflow is compromise of that node’s privileged dind. Fork PRs must
  never land there.
- ARC CRDs and a ClusterRole appear on any cluster that installs the
  controller. Helm will **not** delete CRDs on uninstall; uninstall
  runbook must delete CRs first (finalizers), then helm, then CRDs.
- k3d already runs many platform pods; `maxRunners: 1` and `minRunners: 0`
  avoid idle tax. Large Dev Container bakes may still not fit; measure
  before moving `devcontainer-prebuild.yml`.
- Prod is unchanged until Vitaly edits the overlay and tfvars.
- Chart 0.15.1 defaults to **`:latest` runner and unpinned `docker:dind`**;
  the implement PR must pin digests or we inherit moving tags.

## Rollout

1. Accept this ADR (status → Accepted).
2. Tickets 1–2 on k3d only; ticket 3 is Vitaly.
3. Ticket 4 one workflow.
4. Prod: Vitaly only (`features.prod.yaml` + PAT in prod tfvars). Agents
   do not apply `terraform/` or `terraform-dr/`.
