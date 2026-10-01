# ADR-010: Cursor My Machines worker on Kubernetes (platform Terraform + DinD)

## Status

Proposed (amended 2026-10-01: My Machines via Terraform platform; min/max
STS; one PVC/ordinal; homelab + dotfiles bootstrap; DinD data-root /
HOME / PVC-GC clarifications; amended again 2026-10-01: nested module
`cursor-self-hosted-agents`, object tfvars API, wire `terraform-dr`,
extract trigger for non-homelab consumers)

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

The worker Terraform should be a **bounded, extractable module** (not a
flat file forever): this monorepo consumes it via a **local path** today;
a later flip to private Git `source` is justified when a **non-homelab**
consumer needs the same module.

**Goal:** TF-managed privileged My Machines workers with **min/max replica
bounds**, using that `:master` image, picker-visible on cursor.com/agents,
packaged as `terraform/modules/cursor-self-hosted-agents`.

## Decision

1. **My Machines only** — long-lived `agent worker start` (`--name`,
   `--worker-dir`). **Reject** Team Pools / `k8s-workers` / service-account
   pool auth until Enterprise (amendment). Module directory name
   `cursor-self-hosted-agents` is **aspirational**; v1 implements My
   Machines only (no Team Pools API surface beyond a required
   `mode = "my_machines"` field).

2. **Platform Terraform nested module** (ADR-003 platform ownership):
   - Code lives in **`terraform/modules/cursor-self-hosted-agents/`**.
   - Thin root wrapper (e.g. `terraform/cursor-self-hosted-agents.tf`)
     **always** instantiates the module with
     `source = "./modules/cursor-self-hosted-agents"` (local path for v1).
   - Enable / no-op logic lives **inside** the module (root does not
     `count` the module away).
   - **No** Argo Application / `features.yaml` entry.
   - Wire the object variable through **`terraform/`**,
     **`terraform-dev/`**, and **`terraform-dr/`** (DR tfvars keep workers
     off via `enabled = false` and/or empty secrets).
   - **Extract later:** flip to private Git `source` (HTTPS + token) only
     when a **non-homelab** consumer needs the module without vendoring
     this path; until then stay on local `source`. Pin strategy at extract
     time is a follow-up (branch OK only while iterating; prefer tag/SHA
     for external consumers).

3. **Root API — single object** `var.cursor_self_hosted_agents` (default
   suitable for “off”, e.g. `enabled = false` and empty secrets). Hybrid
   naming: object matches the module; product mode is explicit.
   First-class fields (defaults allowed on non-secret knobs):

   | Field | Role |
   | --- | --- |
   | `enabled` | Hard off when `false` even if secrets are set |
   | `mode` | Required conceptually; **only** `"my_machines"` in v1 |
   | `api_key` | Operator **personal** Cursor user API key (sensitive) |
   | `github_pat` | HTTPS clone/fetch for **k8s-homelab + dotfiles** (sensitive) |
   | `replicas_min` / `replicas_max` | Bounds (defaults **1** / **1**) |
   | `image` | Default `:master` bake above |
   | `workspace_repo_url` / `dotfiles_repo_url` | Clone URLs (overridable) |
   | `pvc` (size, storage class) | Default `local-path`; not Longhorn |
   | `namespace` | Worker namespace |
   | `ghcr_pull_secret` | Name/data as needed for private GHCR |

   **Deploy gate (inside module):**
   `enabled && api_key != "" && github_pat != ""`.
   - `enabled = false` → **no** worker resources (secrets may remain in
     tfvars for later).
   - `enabled = true` but either secret empty → **no-op** (do not fail
     plan).
   - Offline SOPS `terraform.enc.tfvars` only. Never service-account
     Cursor key; never plaintext in Git.

4. **Replica bounds:** object `replicas_min` / `replicas_max`. When the
   deploy gate passes: require `max >= min >= 1`. Each replica is a
   **separate** My Machines registration (`homelab-${HOSTNAME}`).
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
    only); SSH; Longhorn; dedicated worker image; shared PVC across
    replicas; separate workspace vs Docker PVCs; Nix/flake-only
    dotfiles path; Coder-style DinD sidecar for this Pod; **Git module
    `source` from day one** (local path until extract trigger); Team
    Pools-shaped module API beyond `mode = "my_machines"`.

Host-only `agent worker start` remains fine for local smoke; not what this
ADR provisions.

### Checklist (human, once)

1. Cursor account with Cloud Agents + My Machines (non-Enterprise OK).
2. Fill `cursor_self_hosted_agents` in SOPS tfvars: `mode = "my_machines"`,
   personal `api_key`, GitHub PAT with Contents on **`k8s-homelab` and
   `dotfiles`**, `replicas_min` / `replicas_max`, optional image/URLs/PVC/
   namespace/pull-secret overrides.
3. Set `enabled = true` when ready to deploy.
4. Node disk for **1 × max** `local-path` PVCs (overlay for DinD; size for
   checkout + dotfiles + image layers).
5. `terraform apply` → Pod(s) Running → machine(s) in cursor.com/agents.
6. DR: keep object off in `terraform-dr` tfvars unless deliberately
   testing workers.

### Acceptance

| # | Check | Pass when |
| --- | --- | --- |
| 1 | Smoke | ≥1 Pod as `homelab-<hostname>` → claim → `docker info` + `hello-world` (graph on PVC `docker/`) |
| 2 | Gate | `enabled = false` or either secret empty → no resources; gate true → STS (+ HPA if max>min) |
| 3 | Bounds | `min == max` → that many Pods; `max > min` → HPA respects bounds |
| 4 | Multi | If max≥2, distinct ordinals → distinct My Machines names + own PVC |
| 5 | Workspace | PVC `workspace/` is a git checkout whose remote is the configured k8s-homelab URL |
| 6 | Dotfiles | PVC `dotfiles/` clone; `setup.sh`/`install.sh` ran as `node`; stow links under `/home/node` |
| 7 | Module | Resources owned by `module.cursor_self_hosted_agents` (or equivalent); path `source` under `terraform/modules/cursor-self-hosted-agents` |
| 8 | Wrappers | Object passed through `terraform-dev` and `terraform-dr` |

## Alternatives Considered

### Team Pools + `k8s-workers`

**Rejected for now** — Enterprise + service-account. Amendment later.

### Argo day-2 Application (`features.yaml`)

**Rejected** — platform TF (Decision 2).

### TF Secret only + Argo Deployment

**Rejected** — full platform TF (P).

### Flat `terraform/cursor-my-machine.tf` only (no nested module)

**Rejected** — want a clear extractable boundary and object API; first
nested module under `terraform/modules/`.

### Git `source` from day one (same or separate private repo)

**Rejected for v1** — local path avoids push-to-try friction while
implementing; extract when a non-homelab consumer needs private Git
`source` (HTTPS + token).

### Sibling root module / separate state for workers

**Rejected for v1** — stay inside platform `terraform/` state; nested
module only.

### Flat root variables (`cursor_api_key`, `cursor_my_machine_*`)

**Rejected** — single object `cursor_self_hosted_agents` with hybrid
`mode` field.

### Root `count` on the module / secrets-only gate without `enabled`

**Rejected** — module always instantiated; gate =
`enabled && api_key != "" && github_pat != ""` inside the module;
`enabled = false` is a hard off.

### Fail plan when `enabled = true` and secrets empty

**Rejected** — no-op instead (secrets remain the deploy prerequisite).

### Skip `terraform-dr` wiring in v1

**Rejected (amended)** — pass the object through DR; keep workers disabled
in DR tfvars unless testing.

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

### Separate lean worker Dockerfile

**Rejected for v1 (U0)** — `:master` already has DinD + cursor-agent.

### Skip personal dotfiles on the worker

**Rejected** — match Cloud Agent / install.sh layout; cheap + idempotent.

### Bake repo into the worker image

**Rejected** — start-script clone (homelab + dotfiles).

### Claim-queue / Cursor-API-driven autoscaling

**Deferred** — CPU HPA only when `max > min`.

### Shape module API for Team Pools now (`mode` union fully implemented)

**Rejected for v1** — aspirational directory name + `mode = "my_machines"`
only; Team Pools later via ADR amendment.

## Consequences

**Positive:** Works without Enterprise; DinD + always-on; explicit
enabled + dual-secret gate; min/max capacity knobs; per-machine disks;
platform TF conventions; nested module boundary ready for a later private
Git extract; DR/dev roots share the same object passthrough.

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
- **First nested module** — establishes `terraform/modules/` convention;
  keep Cursor the only occupant until another extractable platform chunk
  needs the same pattern.
- **Extract still unpaid** — local path until a non-homelab consumer
  appears; do not pretend registry publishing is done.
- **`enabled` vs secrets** — operators must understand both; enabled
  alone does not deploy.
- **Tradeoffs vs simpler paths** — heavier than laptop My Machines; you
  own DinD/nodes/secrets unlike managed Cloud Agents; not a Team Pool.

### Authentication / edition

| Item | Value |
| --- | --- |
| Cursor edition | Non-Enterprise OK (My Machines) |
| Credential | Operator **personal user** API key → object `api_key` |
| Secret delivery | Offline SOPS tfvars → TF `kubernetes_secret` (not `SopsSecret` v1) |
| Private git | **GitHub PAT** (HTTPS) for **k8s-homelab + dotfiles** → object `github_pat` |
| Root variable | `cursor_self_hosted_agents` object (`mode = "my_machines"`) |
| Gate | `enabled && api_key != "" && github_pat != ""` |
| Replicas | object `replicas_min` / `replicas_max` (default 1/1) |
| Dotfiles user | `node` (`HOME=/home/node`) |
| Lab OIDC / Pocket ID | **Not required** (evaluated) |
| Team Pools | Deferred until Enterprise |
| GitOps | **None** — Terraform only |
| Module path | `terraform/modules/cursor-self-hosted-agents` (local `source`) |
| Wrappers | `terraform/` + `terraform-dev/` + `terraform-dr/` |
| Extract trigger | Non-homelab consumer needs private Git `source` |

## Implementation notes

ADR-only until implement PR. Implement:

1. **`terraform/modules/cursor-self-hosted-agents/`** — Secret, namespace
   (as needed), privileged **StatefulSet**, per-ordinal `local-path` PVC
   templates, start wrapper ConfigMap/script, HPA when `max > min`,
   internal deploy gate on `enabled` + both secrets; validate
   `max >= min >= 1` when gate passes; validate `mode == "my_machines"`.
2. **Root** — `variable "cursor_self_hosted_agents"` object (fatter field
   set above); thin `module` block always present with
   `source = "./modules/cursor-self-hosted-agents"`.
3. **Start wrapper:** (1) `dockerd --data-root` → PVC `docker/`,
   (2) clone/fetch workspace + dotfiles, (3) dotfiles setup as `node`,
   (4) `agent worker start`; `preStop` unregister;
   machine name `homelab-${HOSTNAME}`.
4. Wire object through **`terraform-dev/main.tf`** and
   **`terraform-dr/main.tf`**; DR tfvars leave workers disabled.
5. Document PVC GC / retention on scale-down; `terraform fmt` /
   `validate`.
6. **No** new worker image; **no** Git module `source` until extract
   trigger.
