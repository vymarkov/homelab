# Development environment

CLI tools are pinned in `devbox.json`. Enter them with `devbox shell` or
`devbox run -- …`. The DevContainer runs the same file after create.

`docker` CLI is `docker-client@27.4.1` in `devbox.json`. The engine is started
by the environment you enter:

| Path | Engine |
| --- | --- |
| DevContainer | docker-outside-of-docker (host/sidecar sock); `bash .cursor/start-docker.sh` if `docker info` fails |
| Cloud Agent | Image includes DinD `dockerd`; `start-docker.sh` starts it via `setsid --fork` |
| Host Linux with `dockerd` | `bash .cursor/start-docker.sh` (same helper) |
| Host Docker Desktop | Start Desktop yourself; `start-docker.sh` no-ops once `docker info` works |

GitHub Actions CI (ephemeral `ubuntu-latest` without this start hook) still
has no daemon unless a workflow installs one. That is not this repo's
documented interactive environment.
