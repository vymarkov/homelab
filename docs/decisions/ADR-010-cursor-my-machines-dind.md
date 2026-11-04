# ADR-010: Cursor My Machines worker on Kubernetes (platform Terraform + DinD)

## Status

Proposed (amended 2026-10-01: My Machines via Terraform platform; min/max
STS; one PVC/ordinal; homelab + dotfiles bootstrap; DinD data-root /
HOME / PVC-GC clarifications; nested module `cursor-self-hosted-agents`,
object tfvars API, wire `examples/disaster-recovery`, extract trigger; typed
`optional()` object, module layout, gate observability; GHCR
dockerconfig Secret in worker namespace from GitHub PAT + username;
default namespace `cursor-agents`; amended 2026-10-02: start DinD via
Feature `/usr/local/share/docker-init.sh` (no Dev Container CLI); persist
`/var/lib/docker` (+ `/var/lib/containerd`); namespace PSA `privileged`;
reject bare `dockerd --data-root` / `.cursor/start-docker.sh`)

Decision 4 (replica bounds / HPA) is superseded by [ADR-014](ADR-014-cursor-agents-remove-hpa.md) once accepted.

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
  The bake includes the `docker-in-docker` Feature
  (`/usr/local/share/docker-init.sh`), but My Machines does **not** use the
  Dev Container CLI — K8s must invoke that Feature entrypoint explicitly or
  `dockerd` never starts (overriding `command` replaces the image ENTRYPOINT).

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
     **`examples/complete/`**, and **`examples/disaster-recovery/`** (DR tfvars keep workers
     off via `enabled = false` and/or empty secrets).
   - **Extract later:** flip to private Git `source` (HTTPS + token) only
     when a **non-homelab** consumer needs the module without vendoring
     this path; until then stay on local `source`. Pin strategy at extract
     time is a follow-up (branch OK only while iterating; prefer tag/SHA
     for external consumers).

3. **Root API — single object** `var.cursor_self_hosted_agents` (default
   suitable for “off”, e.g. `enabled = false` and empty secrets). Hybrid
   naming: object matches the module; product mode is explicit.
   **Typed** `object({…})` with `optional(…, default)` (Terraform 1.3+) —
   **not** `any` / `map(any)`. First-class fields:

   | Field | Role |
   | --- | --- |
   | `enabled` | Hard off when `false` even if secrets are set |
   | `mode` | Default `"my_machines"`; **only** that value in v1 (`validation`) |
   | `api_key` | Operator **personal** Cursor user API key (sensitive) |
   | `github_pat` | HTTPS clone/fetch for **k8s-homelab + dotfiles**, and password for GHCR pull (sensitive). Needs Contents on those repos **and** `read:packages` (GHCR) |
   | `github_username` | GitHub username used as docker login user for `ghcr.io` (with `github_pat`) |
   | `replicas_min` / `replicas_max` | Bounds (defaults **1** / **1**) |
   | `image` | Default `:master` bake above |
   | `workspace_repo_url` / `dotfiles_repo_url` | Clone URLs (overridable) |
   | `pvc` | Nested optional object: `size`, `storage_class` (default `local-path`) |
   | `namespace` | Worker namespace; default **`cursor-agents`** (module creates it when deploying) |

   **GHCR pull Secret (in that namespace):** when `local.deploy`, the module
   creates a `kubernetes.io/dockerconfigjson` Secret in `namespace` from
   `github_username` + `github_pat` (registry `ghcr.io`). StatefulSet sets
   `imagePullSecrets` to that Secret. **Do not** put raw dockerconfig
   JSON in tfvars — synthesize in TF from the PAT already in the object.
   Optional later: override via an existing secret name if needed; v1 =
   module-owned Secret only.

   Sensitivity: mark the root variable `sensitive = true`, **or** split
   `api_key` / `github_pat` into dedicated sensitive variables and keep
   the knobs object non-sensitive — pick one in the implement PR and
   document it. Secrets still land in Neon state via `kubernetes_secret`
   (ADR-005 skip); TF 1.11 `write_only` does not remove K8s Secret data
   from state.

   **Deploy gate (inside module):**
   `local.deploy = enabled && api_key != "" && github_pat != "" && github_username != ""`,
   then `count` on resources (never `count` on the root `module` block).
   - `enabled = false` → **no** worker resources (secrets may remain in
     tfvars for later).
   - `enabled = true` but any of api_key / github_pat / github_username
     empty → **no-op** (do not fail plan). Emit a **non-blocking**
     signal: module output and/or `check` block / README so operators
     see “enabled but incomplete” instead of a silent empty plan.
   - Offline SOPS `terraform.enc.tfvars` only. Never service-account
     Cursor key; never plaintext in Git.
   - Replica validation `max >= min >= 1` applies **only when**
     `local.deploy` is true; when off, defaults must not fail validate.

4. **Replica bounds:** object `replicas_min` / `replicas_max`. When the
   deploy gate passes: require `max >= min >= 1`. Each replica is a
   **separate** My Machines registration (`homelab-${HOSTNAME}`).
   - `min == max` → StatefulSet `replicas = min` (fixed).
   - `max > min` → StatefulSet + **HorizontalPodAutoscaler** with those
     min/max; metric = **CPU** (v1 — no My Machines pending-queue metric).

5. **Workload:** **StatefulSet** with **one** per-ordinal **`local-path`**
   PVC via `volumeClaimTemplates`. **Volumes are not shared across
   agents.** PVC layout (v1 — one claim, subdirs or bind mounts):
   `workspace/` (`--worker-dir` = k8s-homelab), `dotfiles/`, and DinD
   graph persisted by mounting PVC paths at **`/var/lib/docker`** and
   **`/var/lib/containerd`** (Feature defaults; same intent as the Feature’s
   named volumes when the CLI runs). RWO forbids one shared PVC +
   `replicas > 1`. **Image (U0):**
   `ghcr.io/vymarkov/k8s-homelab/devcontainer:master` (**multi-arch**
   amd64+arm64 via ADR-011 prebuild — native image required for nested
   DinD; amd64-on-arm64 qemu breaks dockerd). **No** separate
   worker Dockerfile. Pull via module-created dockerconfig Secret in the
   worker namespace (Decision 3).

6. **Nested DinD via Feature entrypoint (not Coder sidecar, not bare
   `dockerd`):**
   - **Namespace PSA `privileged`** on the worker namespace (same class as
     `coder-workspaces` in [ADR-008](ADR-008-coder-templates-k8s.md)) —
     `pod-security.kubernetes.io/enforce|audit|warn = privileged`. Default
     baseline forbids privileged Pods.
   - **Pod** `securityContext.privileged = true`.
   - **Start Docker with the Feature script**, not Dev Container CLI and not
     `.cursor/start-docker.sh` (that path is Cloud Agent / apt `dockerd`):
     ```text
     command: ["/usr/local/share/docker-init.sh"]
     args:    ["/path/to/cursor-my-machine-start.sh"]  # must stay foreground
     ```
     `docker-init.sh` prepares securityfs/cgroup nesting, starts `dockerd`,
     retries until `docker info`, then **`exec "$@"`**. Setting STS
     `command` to the agent alone **replaces** the image ENTRYPOINT and
     skips DinD.
   - **Persist graph** by mounting the per-ordinal PVC at `/var/lib/docker`
     and `/var/lib/containerd` (or bind PVC subdirs there). Do **not** invent
     `dockerd --data-root → PVC docker/` — the Feature script does not take
     `--data-root`; reinventing it drops Feature prep/retries.
   - Start script (args): assume Docker already up (optional re-check
     `docker info`); clone/fetch workspace + dotfiles; stow as `node`;
     `agent worker start` in the foreground. Prefer `preStop` →
     `agent worker stop`. **No SSH.**

7. **Identity:** `--name "homelab-${HOSTNAME}"` (STS hostname
    `<name>-<ordinal>`). StatefulSet name is `cursor-agent-${env}` for
    every `env`, including `prod`. Pod name is `cursor-agent-${env}-<ordinal>`.
    Same ordinal restart **reuses** name + PVC. Scale-down → unregister.
    Scale-up reuses ordinal ids / **retained** PVCs (default STS retain —
    see Risks). Replacing the set (e.g. changing `env`) creates a new PVC
    and leaves the previous `workspace-cursor-agent-*` claim in the namespace.

8. **Bootstrap (start script, idempotent):** same PAT for both clones.
   Mirror the dotfiles block in [`.cursor/install.sh`](../../.cursor/install.sh):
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
    only); SSH; dedicated worker image; shared PVC across
    replicas; separate workspace vs Docker PVCs; Nix/flake-only
    dotfiles path; Coder-style DinD sidecar for this Pod; **Dev Container
    CLI** to start the worker; bare `dockerd --data-root` / reinvented DinD
    wrappers; `.cursor/start-docker.sh` as the Pod Docker starter; **Git
    module `source` from day one** (local path until extract trigger); Team
    Pools-shaped module API beyond `mode = "my_machines"`.

Host-only `agent worker start` remains fine for local smoke; not what this
ADR provisions.

### Checklist (human, once)

1. Cursor account with Cloud Agents + My Machines (non-Enterprise OK).
2. Fill `cursor_self_hosted_agents` in SOPS tfvars: `mode = "my_machines"`,
   personal `api_key`, `github_username`, GitHub PAT with Contents on
   **`k8s-homelab` and `dotfiles`** plus **`read:packages`** (GHCR),
   `replicas_min` / `replicas_max`, optional image/URLs/PVC overrides
   (namespace defaults to **`cursor-agents`**).
3. Set `enabled = true` when ready to deploy.
4. Node disk for **1 × max** `local-path` PVCs (DinD graph under
   `/var/lib/docker` + `/var/lib/containerd`; size for checkout + dotfiles +
   image layers). Confirm target cluster allows **privileged** PSA on the
   worker namespace (or TF will label it).
5. `terraform apply` → Pod(s) Running → `docker info` works inside Pod →
   machine(s) in cursor.com/agents.
6. DR: keep object off in `examples/disaster-recovery` tfvars unless deliberately
   testing workers.

### Acceptance

| # | Check | Pass when |
| --- | --- | --- |
| 1 | Smoke | ≥1 Pod as `homelab-<hostname>` → claim → `docker info` + `hello-world`; Docker Root Dir (or equivalent) on the persisted `/var/lib/docker` volume |
| 1b | DinD start | Container `command` is `/usr/local/share/docker-init.sh` (or image ENTRYPOINT preserved); worker script is `args`; namespace has PSA `privileged` |
| 2 | Gate | `enabled = false` or api_key / github_pat / github_username empty → no resources (+ incomplete signal if enabled without them); gate true → STS (+ HPA if max>min) + dockerconfig Secret in namespace |
| 3 | Bounds | `min == max` → that many Pods; `max > min` → HPA respects bounds |
| 4 | Multi | If max≥2, distinct ordinals → distinct My Machines names + own PVC |
| 5 | Workspace | PVC `workspace/` is a git checkout whose remote is the configured k8s-homelab URL |
| 6 | Dotfiles | PVC `dotfiles/` clone; `setup.sh`/`install.sh` ran as `node`; stow links under `/home/node` |
| 7 | Module | Resources owned by `module.cursor_self_hosted_agents` (or equivalent); path `source` under `terraform/modules/cursor-self-hosted-agents` |
| 8 | Wrappers | Object passed through `examples/complete` and `examples/disaster-recovery` |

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
`enabled && api_key && github_pat && github_username` inside the module;
`enabled = false` is a hard off.

### Fail plan when `enabled = true` and secrets empty

**Rejected** — no-op instead (secrets remain the deploy prerequisite).
**Amended:** keep no-op, but require a **non-blocking** output/`check`
so the condition is visible in plan/UI.

### Embed GHCR dockerconfig JSON in the object / tfvars

**Rejected** — do not store raw `.dockerconfigjson` in tfvars. **Accepted
instead:** module synthesizes a `kubernetes.io/dockerconfigjson` Secret
**in the worker namespace** from `github_username` + `github_pat`, and
wires STS `imagePullSecrets` to it.

### Reference-only pre-existing GHCR pull Secret (`ghcr_pull_secret_name`)

**Deferred** — v1 always creates the Secret in-module; name override can
wait until a consumer already has a cluster-wide pull Secret.

### Skip `examples/disaster-recovery` wiring in v1

**Rejected (amended)** — pass the object through DR; keep workers disabled
in DR tfvars unless testing.

### Single Deployment + one shared PVC + replicas>1

**Rejected** — RWO `local-path` cannot attach to multiple Pods; use
StatefulSet `volumeClaimTemplates` (one PVC **per ordinal**) instead.

### Two PVCs per ordinal (workspace + Docker separate)

**Rejected for v1** — one PVC with `workspace/` + `dotfiles/` plus binds to
`/var/lib/docker` and `/var/lib/containerd` is enough.

### Deployment + unique Pod names (no STS)

**Rejected for v1** once min/max + per-machine persistence were required.

### Coder DinD sidecar on this Pod

**Rejected for v1** — single privileged container with nested DinD via
Feature `docker-init.sh` and PVC-backed `/var/lib/docker`; sidecars add
another moving part.

### Bare `dockerd --data-root` (or `.cursor/start-docker.sh`) as Pod starter

**Rejected** — image already ships Feature `/usr/local/share/docker-init.sh`
(cgroup nesting, securityfs, retries, then `exec`). Custom `--data-root`
bypasses that; `start-docker.sh` is for Cloud Agent apt `dockerd`, not this
bake. Persist by mounting PVC at Feature default paths instead.

### Override STS `command` to agent only (skip Feature entrypoint)

**Rejected** — without `docker-init.sh` as `command` (or preserved image
ENTRYPOINT), `dockerd` never starts even though DinD is baked in.

### Cursor-managed Cloud Agents only

**Rejected as the only path** — no in-cluster DinD / lab network.

### Coder Agent Relay

**Rejected** — My Machines is the product choice.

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
- **Privileged DinD** — trusted operator surface on shared nodes; namespace
  must have PSA **`privileged`** or Pods never schedule. Graph must live on
  PVC-backed `/var/lib/docker` (+ `/var/lib/containerd`) or layers reset every
  restart. Skipping `docker-init.sh` → no Docker despite the Feature bake.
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
- **Clone credentials** — PAT must cover **homelab + dotfiles**; rotate
  with apply.
- **Fat privileged image** — full Coder `:master` float; pin `sha-*` if
  needed; headless path is Feature `docker-init.sh` → start script →
  `agent worker start` (not Dev Container CLI). In-image DinD Feature must
  keep working on that bake.
- **Private GHCR** — module-owned dockerconfig in worker namespace from
  PAT; bad/insufficient PAT scopes → ImagePullBackOff / CrashLoop.
  PAT must cover clone **and** `read:packages`.
- **First nested module** — establishes `terraform/modules/` convention;
  keep Cursor the only occupant until another extractable platform chunk
  needs the same pattern.
- **Extract still unpaid** — local path until a non-homelab consumer
  appears; do not pretend registry publishing is done.
- **`enabled` vs secrets** — operators must understand both; enabled
  alone does not deploy; compensate silent no-op with output/`check`.
- **Shared platform state blast radius** — workers live in the same Neon
  `terraform/` state as Argo and the other platform releases. First enable: review a plan
  artifact (prefer targeting
  `module.cursor_self_hosted_agents` when practical). DR tfvars must keep
  the object off so CI never provisions privileged DinD.
- **Object API vs repo convention** — other components stay flat
  `*_enabled` bools; this object is an intentional exception for an
  extractable module.
- **HPA churn** — flipping `min == max` ↔ `max > min` creates/destroys
  HPA; expect plan noise, not identity loss on the StatefulSet.
- **Future rename / Git extract** — greenfield needs no `moved` blocks;
  renaming the module address or changing resource addresses on extract
  requires `moved` before apply.
- **Tradeoffs vs simpler paths** — heavier than laptop My Machines; you
  own DinD/nodes/secrets unlike managed Cloud Agents; not a Team Pool.
- **Extra env (2026-10-18):** `config.extra_env` injects additional secrets via
  Secret `cursor-extra-env` + container `envFrom`. Default
  `extra_env_restart_on_change = true` hashes the map onto the pod template
  (`cursor.homelab/extra-env-hash`) so edits roll workers; set false to update
  the Secret without a rollout.

### Authentication / edition

| Item | Value |
| --- | --- |
| Cursor edition | Non-Enterprise OK (My Machines) |
| Credential | Operator **personal user** API key → object `api_key` |
| Secret delivery | Offline SOPS tfvars → TF `kubernetes_secret` (not `SopsSecret` v1) |
| Private git | **GitHub PAT** (HTTPS) for **k8s-homelab + dotfiles** → object `github_pat` |
| Root variable | Typed `cursor_self_hosted_agents` object (`optional()`, `mode = "my_machines"`) |
| Gate | `enabled && api_key && github_pat && github_username` (+ non-blocking incomplete signal) |
| GHCR | Module creates `dockerconfigjson` Secret **in worker namespace** from `github_username` + `github_pat`; STS `imagePullSecrets` |
| Namespace | Default **`cursor-agents`** (overridable); TF labels PSA **`privileged`** |
| DinD start | `/usr/local/share/docker-init.sh` as container `command`; worker script as `args`; PVC → `/var/lib/docker` + `/var/lib/containerd` |
| Replicas | object `replicas_min` / `replicas_max` (default 1/1) |
| Dotfiles user | `node` (`HOME=/home/node`) |
| Lab OIDC / Pocket ID | **Not required** (evaluated) |
| Team Pools | Deferred until Enterprise |
| GitOps | **None** — Terraform only |
| Module path | `terraform/modules/cursor-self-hosted-agents` (local `source`) |
| Wrappers | `terraform/` + `examples/complete/` + `examples/disaster-recovery/` |
| Extract trigger | Non-homelab consumer needs private Git `source` |
| Runtime floor | Terraform **1.15** (devbox); kubernetes provider from root |

## Implementation notes

ADR-only until implement PR. Runtime: **Terraform 1.15** via devbox;
providers configured only at composition roots (`terraform/`, wrappers).

### Module layout

`terraform/modules/cursor-self-hosted-agents/` must include:

- `versions.tf` — `required_version`, `required_providers` for
  **kubernetes** only (declare constraints; **do not** configure
  `provider` blocks — inherit from root)
- `variables.tf` / `outputs.tf` / `main.tf` (split files OK)
- `README.md` — inputs, gate semantics, PVC GC, extract notes

### Root + gate

1. Root `variable "cursor_self_hosted_agents"` — typed object with
   `optional()` defaults as in Decision 3; `validation` on `mode`;
   sensitivity choice documented.
2. Thin `module` block **always** present:
   `source = "./modules/cursor-self-hosted-agents"`.
3. Inside module: `local.deploy`; `count` on Namespace (**PSA privileged
   labels**), app Secret (Cursor key + PAT for runtime git), **GHCR
   `dockerconfigjson` Secret** (from username+PAT), STS (`imagePullSecrets`,
   privileged, DinD mounts + `command`/`args`), ConfigMap (start script),
   HPA; output e.g. `deploy` / `enabled_incomplete` for observability.
4. When `local.deploy`: validate `max >= min >= 1`; HPA only if
   `max > min`.

### Workload

5. STS container: `command = ["/usr/local/share/docker-init.sh"]`,
    `args = [<start script>]`. Volume mounts: PVC (or subPaths) at
    `/var/lib/docker` and `/var/lib/containerd`; workspace + dotfiles mounts
    for bootstrap. Start script: (1) optional `docker info` assert,
    (2) clone/fetch workspace + dotfiles, (3) dotfiles setup as `node`,
    (4) foreground `agent worker start`; `preStop` unregister;
    machine name `homelab-${HOSTNAME}` (registered name stays unchanged).
6. Document PVC GC /
   `persistentVolumeClaimRetentionPolicy` on scale-down (cluster ≥ 1.27).

### Wiring + validation

7. Pass object through **`examples/complete/main.tf`** and
   **`examples/disaster-recovery/main.tf`**; DR tfvars leave workers disabled (CI must
   not create privileged DinD).
8. Validate before merge / before prod enable:

   ```bash
   devbox run -- terraform -chdir=terraform fmt -check -recursive
   devbox run -- terraform -chdir=terraform validate
   # Gate matrix via plan (dev or reviewed prod plan artifact):
   #   enabled=false → no cursor STS/Secret creates
   #   enabled=true, empty secrets → same (+ incomplete signal)
   #   gate true, min=max=1 → STS only
   #   max>min → STS + HPA
   ```

   Prefer `terraform test` under the module (`command = plan`) for the
   gate matrix. First prod enable: reviewed `plan -out=` artifact;
   targeting `module.cursor_self_hosted_agents` is OK when isolating
   blast radius. **Do not** apply production without that review.

9. **No** new worker image; **no** Git module `source` until extract
   trigger. Rollback after apply: set `enabled = false` (or clear
   secrets) + apply; expect PVC retain orphans — manual GC; unregister
   My Machines if `preStop` skipped. Keep the plan artifact.
