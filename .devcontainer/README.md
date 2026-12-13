# Development Container Setup

This project supports [VS Code Dev Containers](https://code.visualstudio.com/docs/devcontainers/containers), providing a consistent development environment with all necessary infrastructure tools pre-installed.

See [ADR-011](../docs/decisions/ADR-011-coder-devcontainer-ghcr-prebuild.md) for the GHCR prebuild / `cacheFrom` design.

## Config split (thin vs build)

| File | Role |
| --- | --- |
| [`devcontainer.json`](devcontainer.json) | **Thin** day-to-day config: `"image": "ghcr.io/vymarkov/homelab/devcontainer:master"` plus mounts, VS Code customizations, `postCreate` / `postAttach`. Prefer runtime hooks here. |
| [`devcontainer.build.json`](devcontainer.build.json) | **Bake** source of truth: Dockerfile + Features + `build.cacheFrom`. CI and Coder rebuilds use this file. |

Until the first successful **prebuild** workflow push (and GHCR auth for the **private** package), “Reopen in Container” on the thin file will fail to pull. Use the build config instead, or wait for CI + `docker login ghcr.io`.

**Architectures:** the Coder prebuild publishes a **multi-arch** manifest
(`linux/amd64` + `linux/arm64`). Nested DinD (ADR-010 My Machines workers,
Coder DinD) needs a **native** image for the node arch — amd64-only pulls on
arm64 hosts run under qemu and dockerd fails.

**Local smoke (arm64 host):** before merging bake changes, build and check
ELF arches (this machine may run amd64 binaries via qemu-user — `file` is
the source of truth, not exit code 0 alone):

```bash
devcontainer build \
  --workspace-folder . \
  --config .devcontainer/devcontainer.build.json \
  --image-name ghcr.io/vymarkov/homelab/devcontainer:local-arm64-test
docker run --rm --entrypoint bash \
  ghcr.io/vymarkov/homelab/devcontainer:local-arm64-test -lc \
  'file $(which mise) $(which dockerd) | tee /dev/stderr | grep -qv x86-64'
```

**Coder rebuild / Feature iteration:** set template parameter `devcontainer_config` to `.devcontainer/devcontainer.build.json`.

**Local build from bake config:**

```bash
devcontainer build \
  --workspace-folder . \
  --config .devcontainer/devcontainer.build.json \
  --image-name ghcr.io/vymarkov/homelab/devcontainer:local-test
```

### Docker daemon

The Dev Container always runs **Docker-in-Docker**: a nested `dockerd` inside
the container, so k3d clusters, their networks and their images live and die
with the container. A GitHub Codespace and a DevPod workspace use the same
config. There is no host-Docker variant; see
[Why there is no host-Docker config](#why-there-is-no-host-docker-config).

### Colima on macOS

Without Docker Desktop, run colima on the host before opening the container:
inside it there is no `brew` and no way to start or resize the VM. k3d, Helm
and Terraform all pull images, so colima's 2 GB default runs out of memory
during provision:

```bash
brew install colima docker
colima start --cpu 4 --memory 8 --disk 100
docker info >/dev/null && echo ok
```

Docker-in-Docker on top of colima is a daemon inside a VM inside a container:
slower than on Linux, but it works, and it needs nothing set on the host beyond
`colima start`.

### Why there is no host-Docker config

A `host-docker/devcontainer.json` (the published image plus the
`docker-outside-of-docker` Feature, so k3d runs on the host's daemon) existed
in 2026-12 and was removed after a spike on 2026-12-13 (Linux, Docker 29.9.2,
k3d 5.9.0, DevPod `docker` provider). Do not bring it back without solving
these:

1. **kubectl cannot reach the cluster.** `k3d kubeconfig get` writes
   `server: https://0.0.0.0:<port>`. Inside a container that shares the host's
   daemon, that address is the container itself: `dial tcp 0.0.0.0:42751:
   connect: connection refused`. What worked: `docker network connect
   k3d-<name> <container>` and `server: https://k3d-<name>-serverlb:6443`
   (TLS verified, the certificate has that SAN). The network join is lost when
   the container restarts, and `k3d-up` has no such step.
2. **Clusters outlive the workspace.** They and their networks belong to the
   host daemon, so deleting or rebuilding the container leaves them running,
   and a cluster the host already has under the recipe's default name
   (`homelab-sandbox`) makes `k3d-up` fail.
3. **`-v` paths are host paths.** A bind mount started from inside the
   container must name the path as the host sees it, and the checkout is not
   at that path on the host. Not hit in the spike; check it before relying on
   any recipe that mounts the checkout.
4. **The socket is root on the host.** Anything in the container can start
   privileged containers or read every volume of the host's Docker.
5. **Image workaround.** The published image ships Docker-in-Docker's
   `docker-init.sh`, which makes the Feature skip its own setup, so the config
   needed a Dockerfile that deletes it. The image metadata still merges DinD's
   `privileged: true` and two empty `/var/lib/docker` volumes.
6. **The socket path differs per host.** It needs `HOST_DOCKER_SOCK` exported
   in the process that starts the container (colima's socket is not
   `/var/run/docker.sock`), and a Codespace has no host socket at all.

One limit is not specific to it: every k3d cluster on a machine shares the
host's `fs.inotify.max_user_instances` (1024 by default), and a third cluster
failed with `too many open files` in both variants. The setup-cluster skill
tells the human how to raise it.

## Prerequisites

- [Docker Desktop](https://www.docker.com/products/docker-desktop) or Docker Engine
- [Visual Studio Code](https://code.visualstudio.com/) or [Cursor](https://cursor.com/)
- [Dev Containers extension](https://marketplace.visualstudio.com/items?itemName=ms-vscode-remote.remote-containers)
- For thin `"image":` pulls: `docker login ghcr.io` with Packages read on `ghcr.io/vymarkov/homelab/devcontainer`

## Quick Start

1. **Open the project in your editor**

   ```bash
   code /path/to/k8s-homelab
   ```

2. **Reopen in Container**
   - Press `F1` or `Cmd/Ctrl+Shift+P`
   - Select "Dev Containers: Reopen in Container" (uses thin `devcontainer.json` after the image exists)
   - Or open with the build config if you need a from-scratch Feature build
   - First bake may take several minutes; later builds should hit `cacheFrom` when `:master` is on GHCR

3. **Configure your environment**
   - Update `.env` file with your credentials:
     - `GH_TOKEN` - GitHub token
     - `SOPS_AGE_KEY` - (optional) Age secret key for decrypting SOPS files

4. **Initialize Terraform**

   ```bash
   terraform -chdir=examples/complete init
   terraform -chdir=examples/complete plan
   ```

## What's Included

The baked image (from `devcontainer.build.json` + Dockerfile) provides:

- **mise** - Tool version manager (pinned Feature); installs the toolchain below
- **starship** - Prompt (via `eget`)

And these tools via **mise** (from `mise.toml` / `mise.lock`, installed by `post-create.sh`):

- **Terraform** - Infrastructure as code
- **Helm** - Kubernetes package manager
- **kubectl** - Kubernetes CLI
- **sops** + **age** - Secret encryption/decryption
- **Argo CD CLI** - GitOps continuous delivery
- **yq** - YAML processor
- **k3d** - Local Kubernetes cluster (`just k3d-up`)
- **docker-cli** - Docker CLI (talks to the DinD daemon below)
- **just**, **gh**, **go**, **kustomize**, **gomplate**, **coder**

Additional Features (baked into the image):

- **Git** with pinned version
- **Docker-in-Docker** - The feature's `/usr/local/share/docker-init.sh`
  entrypoint starts `dockerd`. Privileged / sidecar wiring depends on host
  (local VS Code vs Coder). See ADR-011 for Coder `DOCKER_HOST` mitigation.
- **tmux** - Terminal multiplexer
- **sshd** - SSH server
- **eget** (`zyedidia-eget`) - GitHub release binary installer
- **pmx** (`pmx-cli` v0.6.1) - Proxmox CLI (`pve` / `pbs` / `pdm` personas)
- **cursor-agent** — Cursor Agent CLI (pinned lab version); persists `~/.cursor` across rebuilds via a named volume
- **claude** — Claude Code CLI via Anthropic's official
  `ghcr.io/anthropics/devcontainer-features/claude-code` (installs the latest
  release; Claude Code auto-updates itself)
- **opencode** — OpenCode CLI (pinned 2.4.4) via
  `ghcr.io/devcontainer-community/devcontainer-features/opencode.ai`; OpenCode
  publishes no official Feature, this one installs the upstream
  `anomalyco/opencode` release binary
- **codex** — OpenAI Codex CLI (pinned 0.174.0): the official `@openai/codex`
  npm package via `ghcr.io/devcontainers-extra/features/npm-package`; OpenAI
  publishes no official Feature
- **agy** (Antigravity CLI) — Google's Antigravity CLI via
  `ghcr.io/aqua/devcontainer-antigravity-cli/antigravity-cli` (community
  Feature on containers.dev; Google publishes no official Feature or npm
  package). Installs to `/usr/bin/agy`.

## mise

mise is installed by the community Feature
`ghcr.io/devcontainers-extra/features/mise:1`, pinned in
`devcontainer.build.json` (`"version": "2026.12.6"`). `post-create.sh` runs
`mise trust` and `mise install --locked` from the root `mise.toml` / `mise.lock`
after the `~/.local` volume mounts, so tools land in `~/.local/share/mise`
(persistent volume) and the shims directory is on `PATH` (Dockerfile `ENV`).
Nothing is baked at image build time.

To bump a tool, edit `mise.toml`, then
`mise lock --platform linux-x64,linux-arm64,macos-arm64` and commit both files.
Verify inside the container: `mise exec -- terraform version`.

## VS Code Extensions

Installed via the thin `devcontainer.json` customizations:

- HashiCorp Terraform
- Azure Terraform
- YAML
- EditorConfig
- Claude Code

## Secrets Management

Prod tfvars live in the private `homelab-infra` repo. In this repo, SOPS files are
`examples/complete/secrets.enc.yaml`, `argocd/**/*.enc.yaml` and `.env`; edit them
with `sops <file>` when `SOPS_AGE_KEY` (or an age key file) is available.

## Cursor Cloud Agents

`.cursor/environment.json` uses the same registry image as the thin Dev
Container: `ghcr.io/vymarkov/homelab/devcontainer:master`, as user `node`.
`install` still runs `.cursor/install.sh` (mise install + dotfiles). `start`
runs `.cursor/start-docker.sh` because a Build does not keep `dockerd` running.

The package is private. The Cloud Agent builder needs pull access to
`ghcr.io/vymarkov/homelab/devcontainer` (same Packages read as a local
`docker login ghcr.io`).

The Cursor Agent CLI is installed in that image by
`ghcr.io/vymarkov/devcontainer-features/cursor-agent` (requires `zyedidia-eget`).
Config/auth under `~/.cursor` is persisted across Dev Container rebuilds via a
named volume; Cloud Agent Builds snapshot disk instead.

DevPod / Copilot still consume `ghcr.io/vymarkov/homelab` (separate
workflow). Coder uses `ghcr.io/vymarkov/homelab/devcontainer:*`.

## Troubleshooting

### Thin image pull fails

- Run the **Build DevContainer prebuild (Coder)** workflow once, or build/push locally.
- `docker login ghcr.io` with a token that can read the private package.
- Until then, build with `--config .devcontainer/devcontainer.build.json`.

### Container won't start

- Ensure Docker Engine is running
- Check Docker has enough resources allocated (recommended: 8GB+ RAM)
- Try rebuilding: "Dev Containers: Rebuild Container" (or bake via `devcontainer.build.json`)

### Permission issues

- The container runs as the `node` user
- If you need root access, use `sudo` inside the container

### mise tools not available

- Run `mise install` (the `~/.local` volume may be new or empty), then `mise doctor`.
- Use `mise exec -- <cmd>` or `eval "$(mise activate bash)"`.

### `docker info` fails inside the container

- Local: rebuild with privileged DinD Feature behavior, then run
  `bash .cursor/start-docker.sh` (idempotent; starts `dockerd` when it is
  installed but not running).
- Confirm `/usr/local/share/docker-init.sh` exists (DinD feature install).
- Cloud Agent VMs use `.cursor/start-docker.sh` instead of DinD.
- Coder: nested container should use sidecar via `DOCKER_HOST` (ADR-011).

### Terraform init fails

- `terraform/` is a module with no backend; run `init` from a root that consumes it (for example `examples/complete/`)
- After upgrading from before #124, run `terraform init -migrate-state` once in `examples/complete/`

## Alternative to Devcontainers

If you prefer not to use devcontainers, you can use:

- [mise](https://mise.jdx.dev) on the host (`mise install`, then `mise exec -- <cmd>`), plus
  a running engine (Docker Desktop, or `bash .cursor/start-docker.sh` on Linux)
