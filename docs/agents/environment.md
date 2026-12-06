# Agent notes: environment and toolchain

Moved verbatim from `AGENTS.md` (loaded lazily; `AGENTS.md` links here).

## Toolchain

All tools are pinned in `devbox.json`. Always run commands inside `devbox shell`
or prefix with `devbox run --`.

Key tools: `terraform 1.15.0`, `kubectl 1.33.3`, `helm 3.19.1`, `sops 3.11.0`,
`age 1.3.1`, `argocd 3.1.9`, `k3d 5.9.0`, `k9s`, `kubectx`,
`yq`, `docker-client 27.4.1`.

`docker-client` is the CLI (talks to `/var/run/docker.sock`); `devbox` does not
start the engine. Which engine starts, per environment (DevContainer, Cloud
Agent, host), is the table in
[docs/development-environment.md](../development-environment.md).

`k3d` is the local Kubernetes cluster (`just k3d-up`). It runs
k3s in Docker, same distro as the homelab, and is the target for
`examples/complete/`.


## Proxmox (`pmx`)

The DevContainer image installs the community Proxmox CLI (`pmx`); source and
pin are in [.devcontainer/README.md](../../.devcontainer/README.md). Persona
symlinks `pve`, `pbs`, and `pdm` are also on `PATH`.

```bash
pmx --help
pve --help
```

Credentials live in `.env` (gitignored): `PMX_TOKEN_ID`, `PMX_TOKEN`. Contexts are
typically under `~/.config/pmx/config.yml`. Lab TLS often needs `--insecure`.

## Cursor Agent CLI

The DevContainer image installs the Cursor Agent CLI; source and pin are in
[.devcontainer/README.md](../../.devcontainer/README.md). The binary is
reinstalled on each rebuild; `~/.cursor` is persisted with a named volume.

```bash
agent --version
cursor-agent --version
```

## Claude Code, OpenCode and Codex CLIs

The baked image installs `claude`, `opencode` and `codex` on the system
`PATH`, so T3 Code finds them without a per-user install. Feature sources and
current pins are in [.devcontainer/README.md](../../.devcontainer/README.md)
("What's Included"). They reach thin `devcontainer.json` users (DevPod, Coder)
once the GHCR prebuild image is rebuilt.

```bash
claude --version
opencode --version
codex --version
```

