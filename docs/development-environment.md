# Development environment

CLI tools are pinned in `mise.toml` (+ `mise.lock`). Enter them with an
activated shell or `mise exec -- …`. The DevContainer runs `mise install`
after create. `mise.toml` loads `.env` through `[env]`, so create it first:
`cp .env.example .env` — mise commands fail while the file is missing.

`docker` CLI is `docker-cli@27.4.1` in `mise.toml`. The engine is started
by the environment you enter:

| Path | Engine |
| --- | --- |
| DevContainer | the image's DinD Feature by default; for the host sock use [.devcontainer/host-docker/devcontainer.json](../.devcontainer/host-docker/devcontainer.json); on Coder the sidecar `DOCKER_HOST` (ADR-011); `bash .cursor/start-docker.sh` if `docker info` fails |
| Cloud Agent | Image includes DinD `dockerd`; `start-docker.sh` starts it via `setsid --fork` |
| Host Linux with `dockerd` | `bash .cursor/start-docker.sh` (same helper) |
| Host Docker Desktop | Start Desktop yourself; `start-docker.sh` no-ops once `docker info` works |

GitHub Actions CI (ephemeral `ubuntu-latest` without this start hook) still
has no daemon unless a workflow installs one. That is not this repo's
documented interactive environment.
