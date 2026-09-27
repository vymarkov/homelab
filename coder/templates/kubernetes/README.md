# Coder Kubernetes template

Workspace template for in-cluster pods in `coder-workspaces` with
`local-path` home disks (64–128 Gi). Published via Terraform
`coderd_template` — see [ADR-008](../../../docs/decisions/ADR-008-coder-templates-k8s.md)
and [ADR-009](../../../docs/decisions/ADR-009-coder-github-external-auth.md).

## Features (ADR-009)

- **External auth:** `coder_external_auth` id `primary-github` (`optional = false`) — Link GitHub before create
- **Auto-clone:** default `git_repo` = `https://github.com/vymarkov/k8s-homelab.git` (mutable; empty skips)
- **Dev Container:** privileged `docker:dind` sidecar + `devcontainers-cli` + `coder_devcontainer` on the clone path

Workspace pods need privileged (DinD sidecar). Stock k3s does not enforce PSA on
`coder-workspaces`; if you label the namespace with a restricted policy, allow
privileged or the sidecar will fail to schedule.
