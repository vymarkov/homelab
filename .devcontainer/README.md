# Development Container Setup

This project supports [VS Code Dev Containers](https://code.visualstudio.com/docs/devcontainers/containers), providing a consistent development environment with all necessary infrastructure tools pre-installed.

See [ADR-011](../docs/decisions/ADR-011-coder-devcontainer-ghcr-prebuild.md) for the GHCR prebuild / `cacheFrom` design.

## Config split (thin vs build)

| File | Role |
| --- | --- |
| [`devcontainer.json`](devcontainer.json) | **Thin** day-to-day config: `"image": "ghcr.io/vymarkov/homelab/devcontainer:master"` plus mounts, VS Code customizations, `postCreate` / `postAttach`. Prefer runtime hooks here. |
| [`devcontainer.build.json`](devcontainer.build.json) | **Bake** source of truth: Dockerfile + Features + `build.cacheFrom`. CI and Coder rebuilds use this file. |
| [`host-docker/devcontainer.json`](host-docker/devcontainer.json) | **Host daemon** variant: the published image plus one Feature, `docker-outside-of-docker`. See [Choosing the Docker daemon](#choosing-the-docker-daemon). |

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

### Choosing the Docker daemon

| Config | Daemon | When |
| --- | --- | --- |
| [`devcontainer.json`](devcontainer.json) (default) | **Docker-in-Docker**: a nested `dockerd` inside the container | the published image, no Feature build |
| [`host-docker/devcontainer.json`](host-docker/devcontainer.json) | the **host** daemon, over the Docker socket | k3d you also want in the host's `docker ps`, macOS with colima, hosts that cannot nest overlayfs |

The `.devcontainer/<folder>/devcontainer.json` layout is the documented way to
keep several definitions: "Dev Containers: Reopen in Container" offers both,
and the CLI takes the path as `--config`:

```bash
devcontainer up --workspace-folder . --config .devcontainer/host-docker/devcontainer.json
```

Both may run side by side — each container is labelled with its config file.
The host-Docker config starts from the same published image as the default
one, so every tool comes from the GHCR cache, and adds only the official
[`docker-outside-of-docker`](https://github.com/devcontainers/features/tree/main/src/docker-outside-of-docker)
Feature, which declares the socket bind. Its entrypoint also adds the `node`
user to the socket's group at start, so there is no `--group-add` to set.
[`host-docker/Dockerfile`](host-docker/Dockerfile) deletes the image's DinD
`docker-init.sh` first: the Feature skips its setup when that file exists, and
the DinD copy would start a nested `dockerd`. A build with no layer cache took
50 s on Linux once the image was pulled. The image metadata still merges DinD's
`privileged: true` and its two `/var/lib/docker` volumes. They stay empty and
unused.

Containers started inside run on the **host**, and any `-v` path is a host
path. A GitHub Codespace has no host socket to share: use the default config
there.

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

Then open the host-Docker config: Docker-in-Docker on top of colima is a
daemon inside a VM, the slow path. Its mount source defaults to
`/var/run/docker.sock` (Docker Desktop, Docker Engine); point it at colima's
socket:

```bash
export HOST_DOCKER_SOCK="$HOME/.colima/default/docker.sock"
```

`localEnv` is read from the process that starts the container: launch VS Code
from a shell that has the export (or pass it with `open --env`), or use the
`devcontainer up` command above, where you set it inline.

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
