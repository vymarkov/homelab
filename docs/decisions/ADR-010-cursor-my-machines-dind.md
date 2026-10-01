# ADR-010: Cursor My Machines worker on Kubernetes (platform Terraform + DinD)

## Status

Proposed (amended 2026-10-01: My Machines via Terraform platform; min/max
STS; one PVC/ordinal; homelab + dotfiles bootstrap; DinD data-root /
HOME / PVC-GC clarifications)

## Date

2026-09-30

## Context

Lab agents (and humans) want **Cursor Cloud Agents** whose tool execution
runs on **homelab Kubernetes** with **Docker-in-Docker** — outbound HTTPS
only; repos, Docker, and build caches stay in-cluster. The operator’s
laptop is insufficient: the worker must be always-on on the cluster
network.

Product facts (edition gate — [AGENTS.md](../../AGENTS.md)):

- **My Machines** — personal Self-Hosted worker: `agent login` or a
  **personal / user API key**. No Enterprise plan required. Docs:
  [My Machines](https://cursor.com/docs/cloud-agent/self-hosted/my-machines),
  [Self-Hosted overview](https://cursor.com/docs/cloud-agent/self-hosted).
- **Team Pools** / [anysphere/k8s-workers](https://github.com/anysphere/k8s-workers)
  — shared fleet + service-account key. **Requires Cursor Enterprise**
  (Teams is not enough). Sources:
  [Self-Hosted](https://cursor.com/docs/cloud-agent/self-hosted),
  [Enterprise billing](https://cursor.com/help/account-and-billing/enterprise).
  **Out of scope** until the lab upgrades (amendment).
- Deprecated Kubernetes **operator** / `WorkerDeployment` — do not start
  new installs.
- Workers need outbound HTTPS to `api2.cursor.sh`, `api2direct.cursor.sh`,
  and (for artifacts) `cloud-agent-artifacts.s3.us-east-1.amazonaws.com`.
  No inbound ports.

Homelab facts:

- **Orthogonal to Coder** ([ADR-007](ADR-007-coder-platform-k8s.md)); no
  Coder Agent Relay.
- Worker image for v1: reuse
  `ghcr.io/vymarkov/k8s-homelab/devcontainer:master`
  ([ADR-011](ADR-011-coder-devcontainer-ghcr-prebuild.md) bake — DinD +
  `cursor-agent` Feature already included). Nested vfs hosts are out of
  Acceptance. Needs writable `--worker-dir`; no `kubectl` (no pool
  controller). Coder’s usual path may use a DinD **sidecar**; this worker
  runs **nested privileged DinD in-process** on the same Pod (see Decision).

My Machines is personal, but the lab needs **always-on + DinD on cluster
nodes** and accepts a **personal Cursor API key in SOPS tfvars**. Treat as
**platform Terraform** ([ADR-003](ADR-003-two-command-platform-bootstrap.md)),
not an Argo day-2 app.

**Goal:** TF-managed privileged My Machines workers with **min/max replica
bounds**, using that `:master` image, picker-visible on cursor.com/agents.

## Decision

1. **My Machines only** — long-lived `agent worker start` (`--name`,
   `--worker-dir`). **Reject** Team Pools / `k8s-workers` / service-account
   pool auth until Enterprise (amendment).
2. **Platform Terraform** (ADR-003 platform ownership):
   `terraform/cursor-my-machine.tf` (name flexible). **No** Argo Application
   / `features.yaml` entry. Wire through **`terraform/`** and
   **`terraform-dev/`**. **Not** `terraform-dr` for v1.
3. **Enable when both secrets present:** deploy iff
   `var.cursor_api_key != ""` **and** `var.cursor_my_machine_github_pat != ""`
   (both sensitive, default `""`). Either empty → no worker resources.
   Cursor key = operator **personal user** API key; GitHub PAT = HTTPS
   clone/fetch for **both** `k8s-homelab` and `dotfiles` (Contents read on
   each private repo). Offline SOPS `terraform.enc.tfvars` only. Never
   service-account Cursor key; never plaintext in Git.
4. **Replica bounds:** `cursor_my_machine_replicas_min` and
   `cursor_my_machine_replicas_max` (number, defaults **1** / **1**).
   When enabled: require `max >= min >= 1`. Each replica is a **separate**
   My Machines registration (`homelab-${HOSTNAME}`).
   - `min == max` → StatefulSet `replicas = min` (fixed).
   - `max > min` → StatefulSet + **HorizontalPodAutoscaler** with those
     min/max; metric = **CPU** (v1 — no My Machines pending-queue metric).
5. **Workload:** **StatefulSet** with **one** per-ordinal **`local-path`**
   PVC via `volumeClaimTemplates`. **Volumes are not shared across
   agents.** PVC subdirs: `workspace/` (`--worker-dir` = k8s-homelab),
   `dotfiles/`, `docker/` (DinD graph). RWO forbids one shared PVC +
   `replicas > 1`. **Image (U0):**
   `ghcr.io/vymarkov/k8s-homelab/devcontainer:master`. **No** separate
   worker Dockerfile. GHCR pull secret if private.
6. **Nested DinD (not Coder sidecar):** privileged Pod; start `dockerd`
   in the worker (or entrypoint wrapper) with
   **`--data-root` (or bind) → PVC `docker/`** so layers persist. Confirm
   `docker info` uses that graph before `agent worker start`. Prefer
   `preStop` → `agent worker stop`. **Not Longhorn.** **No SSH.**
7. **Identity:** `--name "homelab-${HOSTNAME}"` (STS hostname
   `<name>-<ordinal>`). Same ordinal restart **reuses** name + PVC.
   Scale-down → unregister. Scale-up reuses ordinal ids / **retained**
   PVCs (default STS retain — see Risks).
8. **Bootstrap (start script, idempotent):** same PAT for both clones.
   Mirror [`.cursor/install.sh`](../../.cursor/install.sh) §9 for
   dotfiles:
   1. Clone/fetch **`https://github.com/vymarkov/k8s-homelab.git`**
      (overridable) into PVC `workspace/` → `--worker-dir`.
   2. Clone/fetch **`https://github.com/vymarkov/dotfiles.git`**
      (overridable) into PVC `dotfiles/` with `--recurse-submodules`;
      `ff-only` pull if `.git` exists.
   3. **Setup dotfiles as user `node`:** `HOME=/home/node` (image default).
      `cd dotfiles` → `setup.sh` if present else `install.sh` (GNU Stow;
      image has `stow`). Restow on every start so links into `/home/node`
      survive ephemeral container rootfs while `dotfiles/` stays on the PVC.
      Do **not** stow as root unless implement proves the agent runs only
      as root (prefer matching the image login user).
9. **Private git at runtime:** same PAT for agent `git` in workspace.
   **Always PAT.**
10. **Out of scope:** Argo worker app; Team Pools; Coder Relay;
    claim-queue HPA; multi-repo `--worker-dir` lists (dotfiles = bootstrap
    only); SSH; Longhorn; dedicated worker image; `terraform-dr` v1;
    shared PVC across replicas; separate workspace vs Docker PVCs;
    Nix/flake-only dotfiles path; Coder-style DinD sidecar for this Pod.

Host-only `agent worker start` remains fine for local smoke; not what this
ADR provisions.

### Checklist (human, once)

1. Cursor account with Cloud Agents + My Machines (non-Enterprise OK).
2. Personal user API key → `cursor_api_key`.
3. GitHub PAT with Contents access to **`k8s-homelab` and `dotfiles`**
   (if either is private) → `cursor_my_machine_github_pat`.
4. Set `cursor_my_machine_replicas_min` / `_max` (defaults 1/1).
5. Node disk for **1 × max** `local-path` PVCs (overlay for DinD; size for
   checkout + dotfiles + image layers).
6. `terraform apply` → Pod(s) Running → machine(s) in cursor.com/agents.

### Acceptance

| # | Check | Pass when |
| --- | --- | --- |
| 1 | Smoke | ≥1 Pod as `homelab-<hostname>` → claim → `docker info` + `hello-world` (graph on PVC `docker/`) |
| 2 | Gate | Either secret empty → no resources; both set → STS (+ HPA if max>min) |
| 3 | Bounds | `min == max` → that many Pods; `max > min` → HPA respects bounds |
| 4 | Multi | If max≥2, distinct ordinals → distinct My Machines names + own PVC |
| 5 | Workspace | PVC `workspace/` is a git checkout whose remote is the configured k8s-homelab URL |
| 6 | Dotfiles | PVC `dotfiles/` clone; `setup.sh`/`install.sh` ran as `node`; stow links under `/home/node` |

## Alternatives Considered

### Team Pools + `k8s-workers`

**Rejected for now** — Enterprise + service-account. Amendment later.

### Argo day-2 Application (`features.yaml`)

**Rejected** — platform TF (Decision 2).

### TF Secret only + Argo Deployment

**Rejected** — full platform TF (P).

### Single Deployment + one shared PVC + replicas>1

**Rejected** — RWO `local-path` cannot attach to multiple Pods; use
StatefulSet `volumeClaimTemplates` (one PVC **per ordinal**) instead.

### Two PVCs per ordinal (workspace + Docker separate)

**Rejected for v1** — one PVC with `workspace/` + `dotfiles/` + `docker/`
subdirs is enough.

### Deployment + unique Pod names (no STS)

**Rejected for v1** once min/max + per-machine persistence were required.

### Coder DinD sidecar on this Pod

**Rejected for v1** — single privileged container with nested `dockerd`
and PVC `docker/` data-root; sidecars add another moving part.

### Cursor-managed Cloud Agents only

**Rejected as the only path** — no in-cluster DinD / lab network.

### Coder Agent Relay

**Rejected** — My Machines is the product choice.

### Longhorn PVCs

**Rejected** — explicit `local-path` (ADR-008 style).

### SSH deploy key for clone

**Rejected for v1** — always HTTPS + PAT.

### Nested vfs `docker run` failure as product blocker

**Rejected** — host storage limitation.

### `terraform-dr` wiring in v1

**Deferred** — `terraform/` + `terraform-dev/` only until smoke passes.

### Separate lean worker Dockerfile

**Rejected for v1 (U0)** — `:master` already has DinD + cursor-agent.

### Skip personal dotfiles on the worker

**Rejected** — match Cloud Agent / install.sh layout; cheap + idempotent.

### Bake repo into the worker image

**Rejected** — start-script clone (homelab + dotfiles).

### Claim-queue / Cursor-API-driven autoscaling

**Deferred** — CPU HPA only when `max > min`.

## Consequences

**Positive:** Works without Enterprise; DinD + always-on; dual-secret
gate; min/max capacity knobs; per-machine disks; platform TF conventions.

**Risks / ops:**

- **Personal only / no real fleet** — still one Cursor user’s machines;
  min/max is **your** capacity, not a shared Team Pool. No claim queue.
- **Personal key in platform state** — operator key; rotate via tfvars +
  apply; do not share across humans.
- **Privileged DinD** — trusted operator surface on shared nodes;
  nested `dockerd` must be wired to PVC `docker/` or layers reset every
  time.
- **ADR-003 boundary** — do not cargo-cult day-2 apps into TF.
- **ADR-005 skip (v1)** — offline tfvars → TF Secret, not in-cluster
  `SopsSecret`.
- **Ordinal identity + local-path** — name `homelab-<sts>-<ordinal>`; one
  PVC per ordinal; node-sticky; node loss → Pending/data stuck; stale
  workspace after crash is ops. Scale-down should unregister; hard kill
  may leave ghosts until heartbeat GC. Dotfiles **restow as `node`** on
  start (`HOME=/home/node`).
- **STS scale-down retains PVCs** — default reclaim keeps orphan
  `local-path` volumes after ordinal removal; disk grows with churn.
  Implement: document manual PVC GC and/or set an explicit
  `persistentVolumeClaimRetentionPolicy` when the API/cluster supports it.
- **Disk cost scales with max** — **1 × max** volumes (checkout +
  dotfiles + Docker layers).
- **CPU HPA is a blunt instrument** — not “agent waiting for a machine.”
- **Not Longhorn** — do not apply AGENTS.md Longhorn PVC pin here.
- **Clone credentials** — PAT must cover **homelab + dotfiles**; rotate
  with apply.
- **Fat privileged image** — full Coder `:master` float; pin `sha-*` if
  needed; headless `agent worker start` + in-Pod `dockerd` must keep
  working on that bake.
- **Private GHCR** — pull secret required; bad secret → CrashLoop.
- **DR untested in v1** — `terraform-dr` not wired.
- **Tradeoffs vs simpler paths** — heavier than laptop My Machines; you
  own DinD/nodes/secrets unlike managed Cloud Agents; not a Team Pool.

### Authentication / edition

| Item | Value |
| --- | --- |
| Cursor edition | Non-Enterprise OK (My Machines) |
| Credential | Operator **personal user** API key → `cursor_api_key` tfvars |
| Secret delivery | Offline SOPS tfvars → TF `kubernetes_secret` (not `SopsSecret` v1) |
| Private git | **GitHub PAT** (HTTPS) for **k8s-homelab + dotfiles** |
| Replicas | `cursor_my_machine_replicas_min` / `_max` (default 1/1) |
| Dotfiles user | `node` (`HOME=/home/node`) |
| Lab OIDC / Pocket ID | **Not required** (evaluated) |
| Team Pools | Deferred until Enterprise |
| GitOps | **None** — Terraform only (`terraform/` + `terraform-dev/`) |

## Implementation notes

ADR-only until implement PR. Implement: `terraform/cursor-my-machine.tf` +
variables (`cursor_api_key`, `cursor_my_machine_github_pat`,
`cursor_my_machine_replicas_min`, `cursor_my_machine_replicas_max`,
workspace + dotfiles clone URLs, image override defaulting to
`ghcr.io/vymarkov/k8s-homelab/devcontainer:master`, GHCR pull secret);
validation `max >= min >= 1` when enabled; Secret + privileged
**StatefulSet** + per-ordinal `local-path` PVC; start wrapper:
(1) ensure `dockerd --data-root` → PVC `docker/`, (2) clone/fetch
workspace + dotfiles, (3) dotfiles setup as `node`, (4) `agent worker
start`; **HPA** when `max > min`; document PVC GC / retention on
scale-down; `count` gated on **both** secrets; wire
**`terraform-dev/main.tf`**; skip `terraform-dr` v1; `terraform fmt` /
`validate`. Machine name `homelab-${HOSTNAME}`; `preStop` unregister.
**No** new worker image.
