# Development Container Setup

This project supports [VS Code Dev Containers](https://code.visualstudio.com/docs/devcontainers/containers), providing a consistent development environment with all necessary infrastructure tools pre-installed.

See [ADR-011](../docs/decisions/ADR-011-coder-devcontainer-ghcr-prebuild.md) for the GHCR prebuild / `cacheFrom` design.

## Config split (thin vs build)

| File | Role |
| --- | --- |
| [`devcontainer.json`](devcontainer.json) | **Thin** day-to-day config: `"image": "ghcr.io/vymarkov/k8s-homelab/devcontainer:master"` plus mounts, VS Code customizations, `postCreate` / `postAttach`. Prefer runtime hooks here. |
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
  --image-name ghcr.io/vymarkov/k8s-homelab/devcontainer:local-arm64-test
docker run --rm --entrypoint bash \
  ghcr.io/vymarkov/k8s-homelab/devcontainer:local-arm64-test -lc \
  'file $(which direnv) $(which dockerd) | tee /dev/stderr | grep -qv x86-64'
```

**Coder rebuild / Feature iteration:** set template parameter `devcontainer_config` to `.devcontainer/devcontainer.build.json`.

**Local build from bake config:**

```bash
devcontainer build \
  --workspace-folder . \
  --config .devcontainer/devcontainer.build.json \
  --image-name ghcr.io/vymarkov/k8s-homelab/devcontainer:local-test
```

## Prerequisites

- [Docker Desktop](https://www.docker.com/products/docker-desktop) or Docker Engine
- [Visual Studio Code](https://code.visualstudio.com/) or [Cursor](https://cursor.com/)
- [Dev Containers extension](https://marketplace.visualstudio.com/items?itemName=ms-vscode-remote.remote-containers)
- For thin `"image":` pulls: `docker login ghcr.io` with Packages read on `ghcr.io/vymarkov/k8s-homelab/devcontainer`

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

- **Devbox** - Nix-based package manager for reproducible toolchains
- **Just** - Command runner
- **GitHub CLI** (`gh`)

And these tools via **Devbox** (from `devbox.json`):

- **Terraform** - Infrastructure as code
- **Helm** - Kubernetes package manager
- **kubectl** - Kubernetes CLI
- **k9s** - Terminal UI for Kubernetes
- **kubectx** - Switch between clusters/namespaces
- **sops** + **age** - Secret encryption/decryption
- **Argo CD CLI** - GitOps continuous delivery
- **yq** - YAML processor
- **k3d** - Local Kubernetes cluster (`just k3d-up`)
- **docker-client** - Docker CLI (talks to the DinD daemon below)
- **PostgreSQL client** - For Terraform pg backend

Additional Features (baked into the image):

- **Git** with pinned version
- **Docker-in-Docker** - The feature's `/usr/local/share/docker-init.sh`
  entrypoint starts `dockerd`. Privileged / sidecar wiring depends on host
  (local VS Code vs Coder). See ADR-011 for Coder `DOCKER_HOST` mitigation.
- **direnv** - Automatic environment loading
- **tmux** - Terminal multiplexer
- **sshd** - SSH server
- **eget** (`zyedidia-eget`) - GitHub release binary installer
- **mise** (`mise` v1.0.0) - Polyglot version manager (`mise.toml`), installed
  through the community `devcontainers-extra` Feature; coexists with Devbox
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

## Devbox

Devbox is installed by a local devcontainer feature at `.devcontainer/features/devbox/`.

### Why not `ghcr.io/dlouwers/devcontainer-features/devbox`?

The community feature runs `nix profile install nixpkgs#devbox` from nixpkgs-unstable,
so its version is **not pinned** — it drifts with whatever Nix happens to provide.
We reject that for reproducibility: builds must use the same Devbox version everywhere.
Our local feature downloads the exact GitHub release tarball and verifies its SHA-256.

### Bumping Devbox

Change **one value** and update the checksums, then rebuild:

1. **Pick the new version** (must be a GitHub release tag, without `v` prefix).
   Check <https://github.com/jetify-com/devbox/releases>.

2. **Update the version** in both places:

   ```bash
   # .devcontainer/features/devbox/devcontainer-feature.json
   #   "version": "0.13.6"          ← line 4
   #   "default": "0.13.6"          ← line 14
   #   "0.13.6" in proposals array  ← line 10

   # .devcontainer/devcontainer.build.json
   #   "devbox_version": "0.13.6"   ← feature option

   # Optional quick pin test (minimal image, no other features):
   #   devpod build . --provider docker \
   #     --devcontainer-path .devcontainer/devcontainer.devbox-feature-test.json --skip-push
   ```

3. **Update the checksums** in `devcontainer-feature.json`:

   ```bash
   # amd64
   curl -fsSL https://github.com/jetify-com/devbox/releases/download/0.X.Y/devbox_0.X.Y_linux_amd64.tar.gz \
     | sha256sum
   # arm64
   curl -fsSL https://github.com/jetify-com/devbox/releases/download/0.X.Y/devbox_0.X.Y_linux_arm64.tar.gz \
     | sha256sum
   ```

   Replace `sha256_amd64` and `sha256_arm64` defaults in
   `.devcontainer/features/devbox/devcontainer-feature.json`.

4. **Rebuild**:

   ```bash
   devcontainer build \
     --workspace-folder . \
     --config .devcontainer/devcontainer.build.json \
     --image-name ghcr.io/vymarkov/k8s-homelab/devcontainer:local-test
   ```

5. **Verify** inside the container:

   ```bash
   docker run --rm ghcr.io/vymarkov/k8s-homelab/devcontainer:local-test devbox version
   # Should print the new version (e.g. "0.14.0")
   ```

### Ordering: Dockerfile vs Feature

The Dockerfile installs **Nix only** (global config + single-user install for `node`).
Devbox is installed by the devcontainer feature **after** the Docker build completes.
The `devbox install` bake runs at the end of the local devbox feature's `install.sh`
(after the Dockerfile `COPY` of `devbox.json` / `devbox.lock` and after the devbox
binary is installed). `postInstall` is not a devcontainer.json lifecycle property.

## VS Code Extensions

Installed via the thin `devcontainer.json` customizations:

- HashiCorp Terraform
- Nix Extension Pack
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
Container: `ghcr.io/vymarkov/k8s-homelab/devcontainer:master`, as user `node`.
`install` still runs `.cursor/install.sh` (devbox refresh + dotfiles). `start`
runs `.cursor/start-docker.sh` because a Build does not keep `dockerd` running.

The package is private. The Cloud Agent builder needs pull access to
`ghcr.io/vymarkov/k8s-homelab/devcontainer` (same Packages read as a local
`docker login ghcr.io`).

The Cursor Agent CLI is installed in that image by
`ghcr.io/vymarkov/devcontainer-features/cursor-agent` (requires `zyedidia-eget`).
Config/auth under `~/.cursor` is persisted across Dev Container rebuilds via a
named volume; Cloud Agent Builds snapshot disk instead.

DevPod / Copilot still consume `ghcr.io/vymarkov/k8s-homelab` (separate
workflow). Coder uses `ghcr.io/vymarkov/k8s-homelab/devcontainer:*`.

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

### `nix: command not found` after rebuild

The `k8s-homelab-local` volume mounts over `~/.local` and can hide the
image-baked Nix profile under `~/.local/state/nix/profiles`. Heal it with:

```bash
bash .devcontainer/repair-nix-profile.sh
. "$HOME/.nix-profile/etc/profile.d/nix.sh"
nix --version
```

`post-create.sh` runs the same repair automatically.

### Devbox tools not available

- Ensure direnv is allowed: `direnv allow`
- Or enter the devbox shell manually: `devbox shell`
- If `nix` itself is missing, see **`nix: command not found` after rebuild** above.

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

- [Devbox](https://www.jetify.com/devbox) on the host with `devbox shell`, plus
  a running engine (Docker Desktop, or `bash .cursor/start-docker.sh` on Linux)
