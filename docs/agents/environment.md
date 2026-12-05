# Agent notes: environment and toolchain

Moved verbatim from `AGENTS.md` (loaded lazily; `AGENTS.md` links here).

## Toolchain

All tools are pinned in `devbox.json`. Always run commands inside `devbox shell`
or prefix with `devbox run --`.

Key tools: `terraform 1.15.0`, `kubectl 1.33.3`, `helm 3.19.1`, `sops 3.11.0`,
`age 1.3.1`, `argocd 3.1.9`, `k3d 5.9.0`, `k9s`, `kubectx`,
`yq`, `docker-client 27.4.1`.

`docker-client` is the CLI (talks to `/var/run/docker.sock`). The engine is
started by the documented environment, not by `devbox` itself:

- **DevContainer** — docker-outside-of-docker (host / Coder sidecar `docker.sock`).
  If `docker info` fails, run `bash .cursor/start-docker.sh` (idempotent).
- **Cloud Agent** — `.cursor/environment.json` uses the thin Dev Container
  image `ghcr.io/vymarkov/k8s-homelab/devcontainer:master` (user `node`).
  That image already has the devbox toolchain and DinD `dockerd`.
  `install.sh` refreshes devbox and dotfiles; `start-docker.sh`
  (environment.json `start`) launches `dockerd` with `setsid --fork` (no
  systemd) and waits for `docker info`. If `start` is skipped, run
  `bash .cursor/start-docker.sh`.
- **Host macOS/Windows** — start Docker Desktop yourself. `start-docker.sh`
  cannot launch Desktop; it no-ops if `docker info` already works.

`k3d` is the local Kubernetes cluster (`just k3d-up`). It runs
k3s in Docker, same distro as the homelab, and is the target for
`examples/complete/`.


## Proxmox (`pmx`)

The DevContainer installs the community Proxmox CLI (`pmx`) via the `pmx-cli`
feature (`ghcr.io/vymarkov/devcontainer-features/pmx-cli`), which uses `eget`
from `zyedidia-eget`. Persona symlinks `pve`, `pbs`, and `pdm` are also on
`PATH`. Pin is currently **v0.6.1**.

```bash
pmx --help
pve --help
```

Credentials live in `.env` (gitignored): `PMX_TOKEN_ID`, `PMX_TOKEN`. Contexts are
typically under `~/.config/pmx/config.yml`. Lab TLS often needs `--insecure`.

## Cursor Agent CLI

The DevContainer installs the Cursor Agent CLI via
`ghcr.io/vymarkov/devcontainer-features/cursor-agent` (also requires
`zyedidia-eget`). The binary is reinstalled on each rebuild; `~/.cursor` is
persisted with a named volume. Pin is currently **2026.09.08-6caf4ff**.

```bash
agent --version
cursor-agent --version
```

## Claude Code, OpenCode and Codex CLIs

The baked image (`.devcontainer/devcontainer.build.json`) installs these agent
CLIs on the system `PATH`, so T3 Code finds them without a per-user install:

- `claude` — Anthropic's official
  `ghcr.io/anthropics/devcontainer-features/claude-code` Feature. The Feature
  tag pins the install script, not the CLI; it installs the latest release and
  Claude Code auto-updates.
- `opencode` — `ghcr.io/devcontainer-community/devcontainer-features/opencode.ai`
  (OpenCode has no official Feature). Pin is currently **2.4.4**.
- `codex` — the official `@openai/codex` npm package via
  `ghcr.io/devcontainers-extra/features/npm-package` (OpenAI has no official
  Feature). Pin is currently **0.174.0**.

They reach thin `devcontainer.json` users (DevPod, Coder) once the prebuild
image on GHCR is rebuilt.

```bash
claude --version
opencode --version
codex --version
```

