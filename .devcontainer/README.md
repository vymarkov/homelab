# Development Container Setup

This project supports [VS Code Dev Containers](https://code.visualstudio.com/docs/devcontainers/containers), providing a consistent development environment with all necessary infrastructure tools pre-installed.

## Prerequisites

- [Docker Desktop](https://www.docker.com/products/docker-desktop) or Docker Engine
- [Visual Studio Code](https://code.visualstudio.com/) or [Cursor](https://cursor.com/)
- [Dev Containers extension](https://marketplace.visualstudio.com/items?itemName=ms-vscode-remote.remote-containers)

## Quick Start

1. **Open the project in your editor**

   ```bash
   code /path/to/k8s-homelab
   ```

2. **Reopen in Container**
   - Press `F1` or `Cmd/Ctrl+Shift+P`
   - Select "Dev Containers: Reopen in Container"
   - Wait for the container to build and start (first time may take several minutes)

3. **Configure your environment**
   - Update `.env` file with your credentials:
     - `PG_CONN_STR` - Neon PostgreSQL connection string for Terraform backend
     - `GH_TOKEN` - GitHub token
     - `SOPS_AGE_KEY` - (optional) Age secret key for decrypting tfvars

4. **Initialize Terraform**

   ```bash
   cd terraform
   terraform init
   terraform plan
   ```

## What's Included

The devcontainer provides these tools via the Dockerfile:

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
- **docker-client** - Docker CLI (talks to the DinD daemon below)
- **PostgreSQL client** - For Terraform pg backend

Additional devcontainer features:

- **Git** with pinned version
- **Docker-in-Docker** - Engine the `docker` CLI talks to (`/var/run/docker.sock`).
  The CLI pin in `devbox.json` (`docker-client@27.4.1`) matches this feature
  (`27.4.1`). This is what `talosctl cluster create docker` / `just` need.
  A Cloud Agent or CI VM without this feature (or a host socket) has no daemon.
- **direnv** - Automatic environment loading
- **tmux** - Terminal multiplexer
- **sshd** - SSH server
- **eget** (`zyedidia-eget`) - GitHub release binary installer
- **pmx** (`pmx-cli` v0.6.1) - Proxmox CLI (`pve` / `pbs` / `pdm` personas)
- **cursor-agent** — Cursor Agent CLI (pinned lab version); persists `~/.cursor` across rebuilds via a named volume

## VS Code Extensions

The following extensions are automatically installed:

- HashiCorp Terraform
- Nix Extension Pack
- Azure Terraform
- YAML
- EditorConfig
- Claude Code

## Secrets Management

If `SOPS_AGE_KEY` is set in your environment, the `post-create.sh` script will automatically decrypt `terraform/terraform.enc.tfvars` and `terraform-dr/terraform.enc.tfvars`.

To decrypt manually:

```bash
scripts/decrypt_secrets.sh
```

To encrypt after changes:

```bash
scripts/encrypt_secrets.sh
```

## Cursor Cloud Agents

The Cursor Agent CLI is installed by `ghcr.io/vymarkov/devcontainer-features/cursor-agent` (requires `zyedidia-eget`). Config/auth under `~/.cursor` is persisted across rebuilds.

To use Cursor Cloud Agents with this devcontainer, set `CURSOR_API_KEY` in your environment before starting the container. The agent will start automatically via `postAttachCommand`.

## Troubleshooting

### Container won't start

- Ensure Docker Engine is running
- Check Docker has enough resources allocated (recommended: 8GB+ RAM)
- Try rebuilding the container: "Dev Containers: Rebuild Container"

### Permission issues

- The container runs as the `node` user
- If you need root access, use `sudo` inside the container

### Devbox tools not available

- Ensure direnv is allowed: `direnv allow`
- Or enter the devbox shell manually: `devbox shell`

### `docker info` fails inside the container

- DinD provides the daemon; `devbox.json` provides the CLI (`docker-client@27.4.1`)
- Confirm `/var/run/docker.sock` exists and `docker info` works **before**
  `devbox shell` (DinD feature). Inside `devbox shell` the same socket is used.
- Cloud Agent VMs and CI runners typically have no socket and no dockerd.
  That is expected — start the cluster on a host with Docker or in this
  DevContainer, not in those VMs.

### Terraform init fails

- Ensure `PG_CONN_STR` is set in `.env` with a valid Neon connection string
- Check the connection string includes `?sslmode=require&options=endpoint%3D<endpoint-id>`

## Alternative to Devcontainers

If you prefer not to use devcontainers, you can use:

- [Devbox](https://www.jetify.com/devbox) directly on your host with `devbox shell`
  (install Docker Desktop or Docker Engine; `devbox` only supplies the CLI)
- Vagrant with NixOS (see `Vagrantfile`)
