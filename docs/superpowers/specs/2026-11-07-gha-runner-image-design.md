# Design: custom ARC runner image (Devbox + DevPod + eget)

- **Date:** 2026-11-07
- **Status:** approved; plan at `docs/superpowers/plans/2026-11-07-gha-runner-image-plan.md`
- **Related:** [ADR-027](../../decisions/ADR-027-github-self-hosted-runners.md),
  [ADR-011](../../decisions/ADR-011-coder-devcontainer-ghcr-prebuild.md),
  `.github/workflows/devcontainer-build-and-push.yml`

## Problem

ARC `gha-runners` pods are ephemeral and use the stock
`ghcr.io/actions/actions-runner` image. Workflows that need DevPod (and eget)
re-download them every job. Broader CI also wants the same pinned toolchain as
local `devbox.json` without installing Nix packages on every run.

## Goals (v1)

1. Custom amd64 image **based on** the pinned official ARC runner image.
2. Bake **Jetify Devbox CLI** + **full root `devbox.json` package set** (via
   `devbox.lock`), plus **eget** and **DevPod CLI v0.6.15** on `PATH`.
3. Publish to GHCR; pin by digest in the scale-set Helm values for **both**
   `init-dind-externals` and `runner` (same image).
4. Slim `devcontainer-build-and-push.yml`: remove Install Eget / Install DevPod;
   keep `devpod provider add docker` and `devpod build`.
5. Remove redundant `"env_from": ".env"` from `devbox.json`; `.envrc` remains
   the only loader for `.env` (already uses
   `devbox generate direnv --env-file .env`).

## Non-goals (v1)

- arm64 runner image / multi-arch bake
- Renovate / Dependabot for the base pin
- Pre-configuring `devpod provider add docker` inside the image
- Changing the DinD sidecar image or raising DinD ephemeral-storage for all jobs
- Replacing or retiring the DevPod DevContainer bake workflow (ADR-011 old name)
- Building this runner image by copying layers from `…/devcontainer:master`

## Decision

**Dockerfile on official ARC runner** under `images/gha-runner/`, published by a
new workflow `.github/workflows/build-gha-runner-image.yml`, consumed by
`argocd/platform/gha-runner-scale-set/values.yaml`.

Rejected alternatives:

| Approach | Why not |
| --- | --- |
| Reuse DevContainer / Nix store into runner | Fragile base/user/FHS mismatch; couples ADR-011 product to ARC |
| Devcontainer features on top of runner | Fights ARC `run.sh` / externals layout; Devbox profile still custom |
| Slim CI package subset | User chose full root `devbox.json` |
| Fat image only on `runner`, slim init | User chose same custom image for both containers |
| Image-only / values-only first PR | User chose full wire-up + workflow slim in v1 |

## Architecture

```text
devbox.json + devbox.lock ──┐
images/gha-runner/Dockerfile ├──► GHCR
                             │    ghcr.io/vymarkov/k8s-homelab/actions-runner:sha-<7>
                             │              │
build-gha-runner-image.yml (CI) ───┘              ▼
                         values.yaml (init + runner @ digest)
                                            │
                         ARC ephemeral pod (DinD sidecar unchanged)
                                            │
                         devcontainer-build-and-push.yml
                         (devpod on PATH; no per-job install)
```

Local secrets: direnv + `.envrc` → `.env`. Runner image does **not** bake `.env`.

## Image build

**Path:** `images/gha-runner/Dockerfile`  
**Context:** repository root (needs `devbox.json` / `devbox.lock`).

Steps (conceptual):

1. `FROM ghcr.io/actions/actions-runner:<ver>@sha256:…` — start from the same
   pin documented in scale-set values today (currently `2.338.2`).
2. As root: install **eget** and **devpod v0.6.15** into `/usr/local/bin`.
3. As `runner`: single-user Nix + Devbox CLI; place project files under e.g.
   `/home/runner/devbox-env`; run `devbox install` using the lockfile.
4. Set image `ENV PATH` so the resolved Nix profile binaries are on `PATH` for
   non-login Actions shells (tools usable without wrapping every step in
   `devbox run`).
5. Do not alter `/home/runner/run.sh` or `/home/runner/externals`.

**Tags** (never `latest`):

- `ghcr.io/vymarkov/k8s-homelab/actions-runner:sha-<7>`
- Optional tip tag `master` on default-branch publish (convenience only)
- Scale-set must pin **`image@sha256:…`** (ADR-027), same digest on both
  containers

**Publish workflow:** `.github/workflows/build-gha-runner-image.yml`

- Shape like Backstage: PR → build, no push; `push` to `master` /
  `workflow_dispatch` → push with `packages: write`
- Path filters: `images/gha-runner/**`, `devbox.json`, `devbox.lock`, the
  workflow file
- Platform: `linux/amd64` only
- **Runs on `ubuntu-24.04` + free-disk-space** for the Nix-heavy bake (avoid
  starving ARC DinD ephemeral-storage used by all other jobs). Does not need
  DevPod on the builder (`docker/build-push-action` only)
- Long `timeout-minutes` appropriate for full `devbox install`

## `devbox.json` / `.envrc`

- Remove `"env_from": ".env"` from root `devbox.json`.
- Keep existing `.envrc`:
  `eval "$(devbox generate direnv --env-file .env --print-envrc)"`.
- Document that local env loading is direnv-only; CI/ARC does not rely on
  direnv for secrets.

## Consumption + workflow slim

1. After first successful publish, set both
   `template.spec.initContainers[init-dind-externals].image` and
   `template.spec.containers[runner].image` in
   `argocd/platform/gha-runner-scale-set/values.yaml` to the new
   `@sha256` pin. Leave DinD sidecar as today.
2. In `.github/workflows/devcontainer-build-and-push.yml`, delete steps
   **Install Eget** and **Install DevPod CLI**. Keep Buildx, registry login,
   metadata, and the DevPod build step (`devpod version` /
   `provider add docker` / `devpod build`).
3. Short README under `images/gha-runner/` + pointer in ADR-027: when GitHub
   deprecates the runner version, bump `FROM`, rebuild, update values digest.

## Rollout order

1. Drop `env_from` from `devbox.json`.
2. Land `images/gha-runner/Dockerfile` (+ README stubs as needed).
3. **Local gate (before any GH workflow):** build the image on a workstation /
   DevContainer with Docker, then smoke-test. Do **not** add
   `build-gha-runner-image.yml` until this passes.

   ```bash
   docker build -f images/gha-runner/Dockerfile -t k8s-homelab/actions-runner:local .
   docker run --rm --entrypoint bash k8s-homelab/actions-runner:local -lc \
     'devpod version && eget --version && devbox version && terraform version && kubectl version --client && helm version'
   ```

4. Add `build-gha-runner-image.yml`; publish first `sha-*` to GHCR.
5. Pin digest in scale-set values; Argo sync; new ephemeral pods pick up image.
6. Slim DevPod workflow.
7. Docs (README + ADR-027 note).

## Verification

- **Local (blocks workflow PR):** image builds; smoke commands above succeed;
  versions match `devbox.json` pins on bare `PATH`.
- Image smoke (CI after publish): same checks as local (optional workflow step).
- ARC: job on `gha-runners` schedules; `docker info` via DinD still works.
- `devcontainer-build-and-push.yml` succeeds without install steps.
- Local env: after `direnv allow`, `.env` still loads; `devbox shell` works
  without `env_from`.

## Risks

| Risk | Mitigation |
| --- | --- |
| Large image / slow pulls (full profile + same image on init) | Accepted for v1 |
| Hosted bake disk pressure | `jlumbroso/free-disk-space`; long timeout |
| Stale Actions runner (auto-update off) | Bump `FROM` + rebuild on deprecation |
| Lock/flake resolve failure at build | Fail the image job; keep `devbox.lock` in sync |
| Tools missing on Actions `PATH` | Explicit Dockerfile `ENV PATH`; assert in smoke |

## Open follow-ups (not v1)

- Move image bake onto `gha-runners` after DinD storage is sized for it
- arm64 / tip-tag automation / Renovate for base runner
- Pre-bake `devpod` docker provider config
