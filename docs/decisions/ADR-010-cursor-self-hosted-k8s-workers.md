# ADR-010: Cursor Self-Hosted Machines on Kubernetes (`k8s-workers` + custom DinD image)

## Status

Proposed

## Date

2026-09-30

## Context

Lab agents (and humans) want **Cursor Cloud Agents** whose tool execution
runs on **our** Kubernetes nodes — outbound HTTPS only; repos, Docker, and
build caches stay in-cluster.

Product facts (edition gate — [AGENTS.md](../../AGENTS.md)):

- **Team Pools / self-hosted fleet** require a **Cursor Enterprise** plan,
  dashboard Self-Hosted Machines enabled, and a **service-account** API key
  (`CURSOR_API_KEY`). Personal / user API keys cannot start pool workers.
- Canonical k8s path today: **[anysphere/k8s-workers](https://github.com/anysphere/k8s-workers)**
  Helm sample — in-cluster `agent worker controller --spawn` creates one
  worker Pod per claim (or keeps warm idle Pods with `--warm-idle`). **No
  CRD.** Docs: [Self-Hosted](https://cursor.com/docs/cloud-agent/self-hosted),
  [Team Pools](https://cursor.com/docs/cloud-agent/self-hosted/pool),
  [Integrations](https://cursor.com/docs/cloud-agent/self-hosted/integrations).
- The Cursor Kubernetes **operator** / `WorkerDeployment` chart is
  **deprecated** — do not start new deployments on it.
- Workers need outbound HTTPS to `api2.cursor.sh`, `api2direct.cursor.sh`,
  and (for artifacts) `cloud-agent-artifacts.s3.us-east-1.amazonaws.com`.
  No inbound ports.

Homelab facts:

- **Orthogonal to Coder platform** ([ADR-007](ADR-007-coder-platform-k8s.md)).
  This ADR does **not** use Coder Agent Relay. Relay remains a later option
  only via a separate ADR amendment.
- We already proved a **Dev Container + Docker-in-Docker Feature build**
  (`base: jammy`, `moby: false`) — build PASS. Nested Docker on **vfs**
  (no overlay) cannot prove runtime; Acceptance needs a node with normal
  overlay storage. Image lineage for Coder GHCR prebuild is
  [ADR-011](ADR-011-coder-devcontainer-ghcr-prebuild.md); this ADR may
  **reuse that bake as a base**, then add worker-specific layers.
- A Dev Container Feature set is a **base**, not a ready worker image: the
  worker image must also include the Cursor `agent` CLI, `git`, and a
  workspace dir (default `/workspace`). The **controller** container also
  needs `kubectl` on `PATH` (override `controller.image` if the worker
  image lacks it).

Goal: run pool workers from **our custom Docker image** (DinD-capable) via
`k8s-workers` Helm `image.repository` / `image.tag`.

## Decision

1. **Deploy Team Pool workers with [anysphere/k8s-workers](https://github.com/anysphere/k8s-workers)**
   (controller + `--spawn` Pods). **Reject** new installs of the deprecated
   `WorkerDeployment` operator.
2. **Custom worker image** (not upstream sample alone):
   - Base: lab DinD-capable image (`jammy` + Docker Feature with
     `moby: false`), preferably aligned with ADR-011 build source of truth.
   - Required on worker: `agent` / `cursor-agent` CLI, `git`, writable
     `workerDir` (default `/workspace`).
   - Controller: same image **or** distinct `controller.image` that has
     `agent` + `kubectl` + POSIX shell tools the spawn hook needs.
   - Helm: set `image.repository` / `image.tag` (and pull secrets if the
     registry is private, e.g. GHCR).
3. **Pool shape (v1):** named **any-repo** pool (Helm `pool` ≠ bare product
   default unless we deliberately use `default`). Register the pool name
   with `POST /v0/private-workers/pools` (omit repo fields) before relying
   on the dashboard picker. Keep `/workspace` **without** a baked git remote
   so workers stay any-repo; agents/scripts clone as needed. Repo-bound mode
   is a later opt-in (bake remote + credentials).
4. **Controller mode (v1):** `controller.warmIdle=0` (claim-then-spawn).
   Warm idle is a later ops knob once smoke is green.
5. **Secrets:** `CURSOR_API_KEY` (service account) via **encrypted
   `SopsSecret`** → materialized Secret referenced as
   `auth.existingSecret` (ADR-005). Never plaintext Helm values in Git.
   Enterprise enablement is a **human prereq** outside Git.
6. **GitOps:** Argo Application (ApplicationSet / `features.yaml` entry,
   e.g. `platform-cursor-workers`) owns the chart; **no** long-lived
   Terraform `helm_release`. Start **`enabled: "false"`** until Enterprise
   key + image + overlay-capable nodes exist. Sync wave: **≥ 10** (platform
   peers); not blocked on Pocket ID (Cursor worker auth ≠ lab OIDC).
7. **DinD security (must be explicit in implement PR + this ADR):**
   Running Docker inside a worker Pod needs a documented isolation choice:

   | Option | Pros | Cons | v1 |
   | --- | --- | --- | --- |
   | **privileged** + host overlay | Works on normal nodes; matches many DinD samples | Large blast radius | **Lab default** (document risk) |
   | **Sysbox** / similar | Stronger isolation | Extra node runtime | Preferred if/when nodes support it |
   | **fuse-overlayfs** / rootless | Fewer privileges | Fragile; may fail Acceptance | Spike only |

   Nested vfs / overlay-less hosts are **out of Acceptance** (known fail).
8. **Out of scope:** Coder Agent Relay; coupling to `platform-coder`;
   hibernation PVCs (chart opt-in later); My Machines as the fleet path
   (personal workers remain fine for ad-hoc smoke, not this ADR’s target).

### Acceptance («мій Docker + DinD»)

| # | Check | Pass when |
| --- | --- | --- |
| 1 | Build | Image builds with jammy + `moby: false` (already PASS) |
| 2 | Runtime host | `docker run` on a **normal** node (overlay), not nested vfs |
| 3 | Security | Worker Pod securityContext / DinD mode recorded (privileged vs Sysbox vs FUSE) |
| 4 | Smoke | Pool claim → worker Pod → `docker info` + `docker run hello-world` |
| 5 | Prereq | Enterprise + service-account `CURSOR_API_KEY` as SopsSecret |

### Deploy sketch

```mermaid
flowchart LR
  dash[cursor.com agents / pool] --> ctrl[controller Deployment]
  ctrl -->|spawn kubectl create| pod[worker Pod custom image]
  pod -->|outbound HTTPS| api[api2.cursor.sh]
  key[SopsSecret CURSOR_API_KEY] --> ctrl
  key --> pod
```

## Alternatives Considered

### My Machines only (`agent worker start` on a host)

Fine for personal smoke (`k8s-homelab` worker). **Rejected** as the durable
lab fleet — no shared pool, no Argo-owned capacity.

### Coder Agent Relay

Maps Cursor pools to Coder workspaces. **Rejected for this ADR** (product
choice: clean `k8s-workers`). Revisit only via amendment after ADR-007
platform is Healthy.

### Deprecated Kubernetes operator / `WorkerDeployment`

**Rejected** for new work. Existing clusters may keep it; we do not.

### Treat nested vfs `docker run` failure as a product blocker

**Rejected** — host storage limitation, not worker/image config.

### Terraform `helm_release` for workers

**Rejected** — day-2 Argo (ADR-002 / ADR-003). TF may only seed bootstrap
secrets if SOPS operator path is not yet Healthy (temporary; prefer
`SopsSecret`).

## Consequences

**Positive:** Matches current Cursor k8s template; reuses lab DinD image
investment; GitOps toggle; secrets via ADR-005; clear split from Coder
platform and Relay.

**Risks:** Enterprise license dependency; privileged DinD blast radius;
private GHCR pull for the worker image; controller/worker image split
complexity; any-repo clone credentials still needed for private repos;
Acceptance blocked until an overlay-capable node (e.g. online
`k8s-homelab` / production-like node) is available.

### Authentication / edition

| Item | Value |
| --- | --- |
| Cursor edition | **Enterprise** (Team Pools / Self-Hosted Machines) |
| API key | Service-account `CURSOR_API_KEY` (not personal / user key) |
| Secret delivery | Encrypted `SopsSecret` → Secret; Helm `auth.existingSecret` |
| Lab OIDC / Pocket ID | **Not required** for worker auth |
| Dashboard | Self-Hosted Machines enabled; pool registered before use |

## Implementation notes

ADR-only this PR. Follow-up implement PR owns image Dockerfile, Helm values,
`features.yaml` toggle, and SopsSecret scaffold. Do **not** implement Helm or
image in this ADR PR.

| Phase | Work | Done when |
| --- | --- | --- |
| A | This ADR merged | Decision recorded |
| B | Worker image (DinD base + `agent` CLI + `git` + `/workspace`); controller image or `kubectl` on same | Image pushable (GHCR) |
| C | Argo path + `platform-cursor-workers` wave ≥ 10, `enabled: "false"` | App exists, disabled |
| D | SopsSecret for `CURSOR_API_KEY` + Helm `auth.existingSecret` | Secret path ready |
| E | Enterprise human prereq + overlay-capable node; enable + smoke Acceptance #2–#4 | Pool claim DinD PASS |
