# ADR-011: Coder Dev Container GHCR prebuild (nested template)

## Status

Proposed (Accepted in the implement PR that lands split config + CI image
path + workspace pull Secret)

## Date

2026-09-29

## Context

This repo’s `.devcontainer/` is Feature-heavy (DinD, terraform, custom
features). Cold builds inside Coder workspaces are slow. Lab runs Coder
**CE** — Coder Premium Prebuilt workspaces are out of scope. Envbuilder is
**rejected** (upstream maintenance mode; nested
`coder_devcontainer` / Dev Containers CLI remains primary per
[ADR-009](ADR-009-coder-github-external-auth.md)).

Goal: Codespaces-like **image prebuild** for the default branch, plus
**`cacheFrom`** for other refs, consumed by the **existing** kubernetes
template (DinD sidecar + `coder_devcontainer`) — not envbuilder.

| Mechanism | Fits CE? | Chosen? |
| --- | --- | --- |
| CI prebuild + `"image":` (default branch) and `cacheFrom` (other refs) | Yes | **Yes** |
| Envbuilder `ENVBUILDER_CACHE_REPO` / `envbuilder_cached_image` | Yes | **No** (maintenance mode) |
| Coder Premium `coder_workspace_preset` / `prebuilds` | No | **No** |

Existing workflow
[`.github/workflows/devcontainer-build-and-push.yml`](../../.github/workflows/devcontainer-build-and-push.yml)
already builds via DevPod into `ghcr.io/vymarkov/k8s-homelab`. This ADR
**renames/retargets** that package path and wires Coder pull + split
`devcontainer.json` so default-branch workspaces use `"image":` against
GHCR.

Upstream:

- [Speed up with prebuilds](https://containers.dev/guide/prebuild)
- [devcontainers/ci](https://github.com/devcontainers/ci)

## Decision

1. **No envbuilder.** Nested DinD + `coder_devcontainer` ([ADR-009](ADR-009-coder-github-external-auth.md))
   stays primary. Do not adopt envbuilder templates or
   `envbuilder_cached_image` for this lab.
2. **Speed path:** CI **prebuilds** the Dev Container image for the
   **default branch**; other refs **build** with **`build.cacheFrom`**
   against the same private GHCR package.
3. **Split config** ([containers.dev prebuild guide](https://containers.dev/guide/prebuild)):
   - Prebuild definition under e.g. `.github/.devcontainer/` (Dockerfile +
     Features) — source of truth for what CI builds and pushes.
   - Root `.devcontainer/devcontainer.json` for day-to-day Coder/Codespaces
     use **must** set:
     ```json
     "image": "ghcr.io/<owner>/<repo>/devcontainer:<default-branch-tag>"
     ```
     so `coder_devcontainer` **pulls** the prebuilt image (no Feature
     rebuild on default-branch creates). Mounts, lifecycle hooks, and
     customizations stay on the root config as needed.
   - Feature-branch / rebuild path: build-based config with Dockerfile +
     Features + `build.cacheFrom` pointing at the same GHCR package.
4. **Image naming:** Always
   `ghcr.io/<owner>/<repo>/devcontainer:<tag>` — **owner** and **repo**
   segments required. This lab:
   `ghcr.io/vymarkov/k8s-homelab/devcontainer:<default-branch-tag>`
   (`owner` = `vymarkov`, `repo` = `k8s-homelab`). Forks substitute their
   owner/repo. Cache tags for `cacheFrom` live under the same package path.
   Package is **private**.
5. **Auth:** CI push with `GITHUB_TOKEN` (`packages: write`). Workspace
   pull: fine-grained PAT (packages read on that package) → SOPS tfvars →
   Terraform `kubernetes_secret_v1` **`Secret/coder-devcontainer-ghcr`** in
   **`coder-workspaces`** → dockerconfig available to the DinD sidecar /
   agent so `docker pull` of the §3 `"image"` (and `cacheFrom`) succeeds.
   Same ADR-005 bootstrap/seed exception family as `coder-oidc` /
   `coder-github-external-auth`. **Not** Link GitHub / external-auth tokens.
   **Done-when requires** a workspace create using root `devcontainer.json`
   to succeed via GHCR `"image"` without rebuilding Features from scratch.
6. **CI:** Prefer `devcontainers/ci` (or equivalent that honors Features +
   image metadata) on push to paths that affect the prebuild, schedule, and
   `workflow_dispatch`. Retarget/replace the current DevPod push to
   `ghcr.io/vymarkov/k8s-homelab` so artifacts land at
   `.../k8s-homelab/devcontainer:<tag>`. PR policy (`cacheFrom` /
   `push: never`) in the implement PR.
7. **Template:** Keep
   [`coder/templates/kubernetes/`](../../coder/templates/kubernetes/)
   (ADR-009). Document that private GHCR pulls need
   `Secret/coder-devcontainer-ghcr`. No Premium prebuild pools.
8. **Supersession:** This document **replaces** the prior Proposed
   “envbuilder GHCR image cache” ADR-011 text (same number, new filename).
   Status stays **Proposed** until split config + CI path + Secret ship.

## Alternatives Considered

### Envbuilder image cache

- Pros: Native `envbuilder_cached_image`; single-layer attach if template
  rewritten.
- Cons: Envbuilder maintenance mode; different template shape than ADR-009.
- **Rejected.**

### Coder Premium Prebuilt workspaces

- Pros: Warm pool; claim-on-create.
- Cons: Premium; documented friction with native Dev Containers.
- **Rejected** on CE.

### Public GHCR (no workspace pull Secret)

- Pros: Simpler DinD pull.
- Cons: Publishes the full lab toolchain image.
- **Rejected**; private package + TF PAT.

### Single `devcontainer.json` with template-only image override

- Pros: Less Git layout change.
- Cons: Weaker separation than containers.dev prebuild guide; harder for
  non-Coder consumers.
- **Rejected** in favor of split config.

### `cacheFrom` only (no `"image":` on default branch)

- Pros: Smaller root-config change.
- Cons: Still runs a build; misses the main cold-start win.
- **Rejected** as sole path; default branch must use `"image":`.

### Keep DevPod push to `ghcr.io/vymarkov/k8s-homelab` (no `/devcontainer`)

- Pros: Existing workflow unchanged.
- Cons: Violates required `ghcr.io/<owner>/<repo>/devcontainer:<tag>` name.
- **Rejected**; implement PR retargets the image path.

## Consequences

**Positive:** Default-branch Coder workspaces pull a prebuilt image; other
refs rebuild faster via `cacheFrom`; CE-legal; nested template unchanged;
forks get a clear naming rule.

**Risks:** PAT in SOPS / TF state; private package must exist before first
pull; DinD must be logged in or pulls fail; root `"image":` can drift from
`.github/.devcontainer` until CI runs; migrating away from the old
`ghcr.io/vymarkov/k8s-homelab` DevPod tags needs a cutover note; nested
Open-still-on-outer-agent UX unchanged (ADR-009).

### Authentication

| Concern | Mechanism |
| --- | --- |
| GHCR push (CI) | `GITHUB_TOKEN` / `packages: write` |
| GHCR pull (Coder workspace) | Fine-grained PAT → `Secret/coder-devcontainer-ghcr` via TF |
| Private GitHub clone | Unchanged — ADR-009 external auth |
| Coder UI | Unchanged — ADR-007 Pocket ID |

## Implementation notes

**This ADR** is documentation-first (**Proposed** until wiring ships).

**Done when** (implement PR → mark **Accepted**):

| Step | Work | Done when |
| --- | --- | --- |
| A | Split config: `.github/.devcontainer` prebuild + root `"image": "ghcr.io/vymarkov/k8s-homelab/devcontainer:<tag>"`; feature-branch `cacheFrom` | Root config pulls image; prebuild config builds Features |
| B | CI pushes to `ghcr.io/<owner>/<repo>/devcontainer:<tag>` (retarget/replace DevPod workflow as needed) | Package exists on GHCR with expected tags |
| C | SOPS + TF `Secret/coder-devcontainer-ghcr`; DinD/agent can pull | Workspace create with root `devcontainer.json` uses GHCR image (no cold Feature rebuild) |
| D | [docs/coder-platform.md](../coder-platform.md) + template README: enable PAT, naming rule, cutover from old image name | Operators can follow A–C |

Amends [ADR-007](ADR-007-coder-platform-k8s.md) TF seed list (optional
`Secret/coder-devcontainer-ghcr`) when the implement PR lands.
