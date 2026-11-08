# ADR-011: Coder Dev Container GHCR prebuild (nested template)

## Status

Proposed (Accepted in the implement PR that lands split config + CI image
path + workspace pull Secret + DinD/`DOCKER_HOST` mitigation)

**Amendment (2026-11-04):** CI GHCR login uses native `GITHUB_TOKEN`
(`github.actor` + job `packages: write`). Do **not** use a long-lived
`GHCR_TOKEN` PAT in workflows. Packages first created with a user PAT must
grant `vymarkov/k8s-homelab` **Write** (Package settings → Manage Actions
access) or pushes stay denied. The `GHCR_TOKEN` repo secret is unused and
is not deleted.

## Date

2026-09-29

## Context

This repo’s `.devcontainer/` is Feature-heavy (DinD, terraform, custom
features). Cold builds inside Coder workspaces are slow. Lab runs Coder
**CE** — Coder Premium Prebuilt workspaces are out of scope. Envbuilder is
**rejected** (upstream maintenance mode; nested
`coder_devcontainer` / Dev Containers CLI remains primary per
[ADR-009](ADR-009-coder-github-external-auth.md)).

Goal: Codespaces-like **image prebuild** for day-to-day Coder creates,
plus a **build + `cacheFrom`** path for rebuilds, consumed by the
**existing** kubernetes template (DinD sidecar + `coder_devcontainer`) —
not envbuilder.

| Mechanism | Fits CE? | Chosen? |
| --- | --- | --- |
| CI prebuild + thin `"image":` default; rebuild config with `cacheFrom` | Yes | **Yes** |
| Envbuilder `ENVBUILDER_CACHE_REPO` / `envbuilder_cached_image` | Yes | **No** (maintenance mode) |
| Coder Premium `coder_workspace_preset` / `prebuilds` | No | **No** |

Existing workflow
[`.github/workflows/devcontainer-build-and-push.yml`](../../.github/workflows/devcontainer-build-and-push.yml)
builds via DevPod into `ghcr.io/vymarkov/k8s-homelab` (Cursor Cloud /
Copilot / DevPod). That workflow **stays**. A **separate**
`devcontainers/ci` workflow owns
`ghcr.io/vymarkov/k8s-homelab/devcontainer:*` for Coder.

Upstream:

- [Speed up with prebuilds](https://containers.dev/guide/prebuild)
- [devcontainers/ci](https://github.com/devcontainers/ci)

## Decision

1. **No envbuilder.** Nested DinD + `coder_devcontainer`
   ([ADR-009](ADR-009-coder-github-external-auth.md)) stays primary.
2. **Speed path:** CI prebuilds a private GHCR image for Coder. Day-to-day
   creates **pull** via thin `"image":`. Rebuilds use a separate build
   config with Dockerfile + Features + `build.cacheFrom` against the same
   package (template `devcontainer_config` param).
3. **Split config (file layout):**
   - **`.devcontainer/devcontainer.build.json`** — Features + Dockerfile
     source of truth. **CI builds from this file.** Also the Coder
     **rebuild** target (`devcontainer_config` → this path) with
     `cacheFrom` →
     `ghcr.io/vymarkov/k8s-homelab/devcontainer:master` (and/or
     `sha-*` as useful).
   - **`.devcontainer/devcontainer.json`** — **thin image config** for
     day-to-day Coder (template **default** `devcontainer_config` after
     bootstrap). Must set:
     ```json
     "image": "ghcr.io/vymarkov/k8s-homelab/devcontainer:master"
     ```
     so `coder_devcontainer` **pulls** (no Feature rebuild).
   - **Runtime hooks** (`postCreate` / `postAttach`, mounts,
     customizations): prefer the **thin** config. Build config only needs
     what is required to **bake** the image. Document the split so
     editors know which file to touch.
4. **Image naming:** Always
   `ghcr.io/<owner>/<repo>/devcontainer:<tag>` — owner and repo segments
   required. This lab:
   `ghcr.io/vymarkov/k8s-homelab/devcontainer:<tag>`
   (`owner` = `vymarkov`, `repo` = `k8s-homelab`). Forks edit the thin
   `"image"` (no template param for image override in v1). Package is
   **private**.
5. **Tags:** CI pushes **`master`** (floating tip of default branch) and
   **`sha-<short>`**. Thin config pins **`:master`**. Existing workspaces
   do **not** auto-roll; operators **recreate** or rebuild the Dev
   Container to pick up a new `:master`.
6. **Auth:** CI push with `GITHUB_TOKEN` (`packages: write`). Workspace
   pull: fine-grained PAT (packages **read**) → SOPS → Terraform
   `kubernetes_secret_v1` **`Secret/coder-devcontainer-ghcr`** in
   **`coder-workspaces`** → **dockerconfig mounted into the DinD
   sidecar** so the daemon can `docker pull`. Shared one Secret for all
   workspaces (solo-lab blast radius; rotate via tfvars). Same ADR-005
   bootstrap/seed family as `coder-oidc` /
   `coder-github-external-auth`. **Not** Link GitHub / external-auth
   tokens.
7. **Docker Feature + sidecar (mitigation required for Acceptance):**
   Prebuild **keeps** the `docker-in-docker` Feature (same as today’s
   Features set). Nested Dev Container **must** use the workspace
   sidecar via **`DOCKER_HOST`** (or equivalent); in-image dockerd must
   **not** be the active daemon for Acceptance. Implement PR owns the
   concrete wiring (env / entrypoint); document the known overlap risk.
8. **CI (two workflows):**
   - **New** `devcontainers/ci` workflow: build
     `devcontainer.build.json`, push
     `ghcr.io/vymarkov/k8s-homelab/devcontainer:master` and
     `sha-<short>` (schedule / path filters / `workflow_dispatch` in
     implement PR). **Multi-arch:** native matrix
     (`ubuntu-24.04` → `linux/amd64`, `ubuntu-24.04-arm` → `linux/arm64`)
     with `useNativeRunner: true`, then `devcontainers/ci/merge` for the
     shared tags (avoids qemu Feature installs; required for ADR-010 DinD
     on arm64 nodes).
   - **Keep** existing DevPod workflow publishing
     `ghcr.io/vymarkov/k8s-homelab` for Cursor Cloud / Copilot / DevPod
     consumers. Coder does **not** depend on that old name.
9. **Template:** Keep
   [`coder/templates/kubernetes/`](../../coder/templates/kubernetes/).
   Default `devcontainer_config` becomes the thin
   `devcontainer.json` **after** bootstrap (Decision §10). Document
   rebuild = point param at `devcontainer.build.json`.
10. **Bootstrap order:** (1) CI pushes image tags, (2) TF seeds
    `Secret/coder-devcontainer-ghcr`, (3) flip template/repo default to
    thin image config. Until (3), default may remain the build config so
    creates do not hard-fail.
11. **Supersession:** Replaces the prior Proposed “envbuilder GHCR image
    cache” ADR-011 text. Status stays **Proposed** until Decision above
    ships.

## Alternatives Considered

### Envbuilder image cache

- **Rejected** — maintenance mode; different template shape than ADR-009.

### Coder Premium Prebuilt workspaces

- **Rejected** on CE.

### Public GHCR (no workspace pull Secret)

- **Rejected** — private package + shared TF PAT.

### Always `"image":` only (no rebuild config)

- **Rejected** after grill — operators need
  `devcontainer.build.json` + `devcontainer_config` for rebuilds /
  Feature iteration.

### Retire DevPod workflow in the same PR

- **Rejected** — keep DevPod for the old image name; separate
  `devcontainers/ci` for `…/devcontainer:*`.

### Prebuild switches to docker-outside-of-docker only

- **Rejected** for v1 — keep DinD Feature in the image; mitigate with
  sidecar `DOCKER_HOST` for Coder Acceptance.

### Floating `:latest` or digest-only pins in Git

- **Rejected** — `:master` + `sha-<short>`; thin pins `:master`.

## Consequences

**Positive:** Default Coder creates pull a prebuilt image; rebuild path
with `cacheFrom` remains; CE-legal; nested template kept; DevPod
consumers of the old image name unbroken; clear owner/repo image naming.

**Risks:** Shared PAT blast radius; private package must exist before
thin default flip; DinD Feature + sidecar overlap if `DOCKER_HOST`
mitigation fails; thin vs build hook split can confuse editors; `:master`
moves without updating running workspaces; two GHCR packages/names to
operate.

### Authentication

| Concern | Mechanism |
| --- | --- |
| GHCR push (Coder prebuild CI) | Native `GITHUB_TOKEN` / `packages: write` (not `GHCR_TOKEN`) |
| GHCR pull (Coder workspace) | Fine-grained PAT → `Secret/coder-devcontainer-ghcr` → DinD sidecar dockerconfig |
| GHCR push (DevPod / old name) | Same native `GITHUB_TOKEN` / `packages: write` |
| Private GitHub clone | Unchanged — ADR-009 external auth |
| Coder UI | Unchanged — ADR-007 Pocket ID |

## Implementation notes

**This ADR** is documentation-first (**Proposed** until wiring ships).

**Done when** (implement PR → mark **Accepted**):

| Step | Work | Done when |
| --- | --- | --- |
| A | Split: thin `.devcontainer/devcontainer.json` (`"image": …:master`) + `.devcontainer/devcontainer.build.json` (Features + `cacheFrom`); document hook ownership | Both files exist; rebuild via `devcontainer_config` works |
| B | New `devcontainers/ci` pushes `…/devcontainer:master` + `sha-*` from **build** file; DevPod workflow still publishes old name | Both pipelines green |
| C | TF `Secret/coder-devcontainer-ghcr` mounted into DinD sidecar; pull of thin `"image"` succeeds | Workspace create with thin default uses GHCR image (no cold Feature rebuild) |
| D | Nested container uses sidecar `DOCKER_HOST`; in-image dockerd not active for Acceptance | Verified in done-when check |
| E | Bootstrap order followed; [coder-platform.md](../coder-platform.md) + template README updated (naming, two workflows, recreate for `:master`, rebuild param) | Operators can follow A–D |

Amends [ADR-007](ADR-007-coder-platform-k8s.md) TF seed list
(`Secret/coder-devcontainer-ghcr`) when the implement PR lands.
