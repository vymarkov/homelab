# Coder Kubernetes template

Workspace template for in-cluster pods in `coder-workspaces` with
`local-path` home disks (64–128 Gi). Published via Terraform
`coderd_template` — see [ADR-008](../../../docs/decisions/ADR-008-coder-templates-k8s.md)
and [ADR-009](../../../docs/decisions/ADR-009-coder-github-external-auth.md).

## Features (ADR-009)

- **External auth:** `coder_external_auth` id `primary-github` (`optional = false`) — Link GitHub before create
- **Auto-clone:** default `git_repo` = `https://github.com/vymarkov/k8s-homelab.git` (mutable; empty skips); optional `git_branch` (empty = repo default)
- **Dev Container config:** create-time `devcontainer_config` (default `.devcontainer/devcontainer.json`, relative to clone)
- **Dev Container:** privileged `docker:dind` sidecar + `devcontainers-cli` + `coder_devcontainer` on the clone path
- **Home PVC on DinD:** `/home/coder` is mounted on both `dev` and `docker-sidecar` so Dev Container bind mounts (`/home/coder/<repo>`) resolve inside the daemon

Workspace pods need privileged (DinD sidecar). Terraform labels
`coder-workspaces` with PSA `privileged`; without that, pod create fails with
`violates PodSecurity "baseline:latest": privileged`.

## GHCR prebuild (ADR-011)

Faster day-to-day starts via CI prebuild — **not** envbuilder.

After ADR-011 implement: default `.devcontainer/devcontainer.json` is thin
(`"image": "ghcr.io/vymarkov/k8s-homelab/devcontainer:master"`). Rebuild /
Feature iteration: set `devcontainer_config` to
`.devcontainer/devcontainer.build.json` (`cacheFrom` the same package).
Private pull needs `Secret/coder-devcontainer-ghcr` on the DinD sidecar;
nested container must use sidecar `DOCKER_HOST`.

See [ADR-011](../../../docs/decisions/ADR-011-coder-devcontainer-ghcr-prebuild.md).
