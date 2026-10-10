# Cursor Self-Hosted Agents (My Machines)

Terraform module for Cursor My Machines self-hosted workers with Docker-in-Docker.

## Inputs

| Name | Description | Type | Default | Required |
|------|-------------|------|---------|----------|
| `config` | Configuration knobs (mode, replicas, image, namespace, PVC) | `object` | See below | no |
| `cursor_api_key` | Personal Cursor API key for My Machines worker authentication | `string` | `""` | yes (when enabled) |
| `env` | Environment identifier; used in the StatefulSet and pod name | `string` | — | yes |
| `github_pat` | GitHub PAT for private git clone and GHCR pull | `string` | `""` | yes (when enabled) |
| `github_username` | GitHub username for GHCR docker login | `string` | `""` | yes (when enabled) |

### `config` object

| Field | Description | Default |
|-------|-------------|---------|
| `enabled` | Deploy gate — `false` = no resources | `false` |
| `mode` | Must be `"my_machines"` (v1 only) | `"my_machines"` |
| `replicas_min` | Minimum replicas | `1` |
| `replicas_max` | Maximum replicas | `1` |
| `image` | Worker container image | `ghcr.io/vymarkov/k8s-homelab/devcontainer:master` |
| `workspace_repo_url` | k8s-homelab repo clone URL | `https://github.com/vymarkov/k8s-homelab.git` |
| `dotfiles_repo_url` | Dotfiles repo clone URL | `https://github.com/vymarkov/dotfiles.git` |
| `pvc.size` | PVC size | `"50Gi"` |
| `pvc.storage_class` | PVC storage class | `"local-path"` |
| `namespace` | Worker namespace | `"cursor-agents"` |

## Pod naming

StatefulSet name is `cursor-agent-${env}` for every `env`, including `prod`.
Pod name is `cursor-agent-${env}-<ordinal>`. The registered machine name
remains `homelab-${HOSTNAME}` (set by `start.sh` from the pod hostname).

| `env` | StatefulSet | Pod (ordinal 0) | Cursor machine name |
| --- | --- | --- | --- |
| `prod` | `cursor-agent-prod` | `cursor-agent-prod-0` | `homelab-cursor-agent-prod-0` |
| `sandbox` | `cursor-agent-sandbox` | `cursor-agent-sandbox-0` | `homelab-cursor-agent-sandbox-0` |

Replacing the set (e.g. changing `env`) creates a new PVC and leaves the
previous `workspace-cursor-agent-*` claim in the namespace. The volume claim
template stays named `workspace`.

## Deploy gate

Resources are created only when **all** of these are true:
- `config.enabled = true`
- `cursor_api_key` is non-empty
- `github_pat` is non-empty
- `github_username` is non-empty

When `enabled = true` but secrets are missing, the module produces a
non-blocking `enabled_incomplete` output so operators see the condition.

## Outputs

| Name | Description |
|------|-------------|
| `deploy` | Whether the deploy gate passed |
| `enabled_incomplete` | Non-blocking signal: enabled but secrets missing |
| `namespace` | Worker namespace name |
| `machine_names` | List of My Machines machine names |

## User / ownership

The Pod runs as `node` (uid/gid 1000), not root. Single-user Nix (`/nix`) and
the Devbox project profile (`.devbox/`) in the
`ghcr.io/vymarkov/k8s-homelab/devcontainer` image are owned by `node`; running
the whole Pod as root would create root-owned paths there that `node` (e.g. a
Coder workspace using the same image) could never write to again (EACCES).

dockerd is unaffected: the container's `command` is the docker-in-docker
Feature's `docker-init.sh`, which already supports a non-root invoker (its own
`sudo_if` / `id -u -ne 0` branches) — it `sudo`s just the dockerd/containerd
startup, then `exec`s `args` (`start.sh`, and ultimately
`cursor-agent worker start`) as the uid it was invoked with. `node` has
passwordless root sudo and is in the `docker` group, so both the bootstrap and
ongoing `docker` CLI use work without further changes. `privileged = true`
grants the container's capabilities regardless of UID.

**No `fs_group`:** `local-path` provisions hostPath-backed PVs, and kubelet's
fsGroup volume-ownership pass does not apply to hostPath volumes at all — it
would be a no-op, not just ineffective, so it's deliberately not set (avoids
implying a guarantee that doesn't hold for this StorageClass).

**Ownership fix — `fix-workspace-ownership` init container:** PVCs from Pods
that ran under the old root-default (or any content a root process writes to
`workspace/`/`dotfiles/` going forward) stay root-owned on `local-path`. The
main container's `node` user hitting `EACCES` on `git`/`stow` in `start.sh`
would crash-loop the Pod (`set -e`). A root init container (`run_as_user = 0`,
overriding the Pod default for just that container) runs
`chown -R 1000:1000` on only the `workspace/` and `dotfiles/` subPaths before
the main container starts — never `docker/`/`containerd/`, which dockerd
manages and must keep owning as root. It reuses the already-pulled worker
image, so there's no extra image pull, and it's idempotent (a no-op chown on
an already-`node`-owned tree).

## PVC Garbage Collection

StatefulSet scale-down **retains** PVCs by default. Orphan `local-path`
volumes accumulate with churn. Manual GC:

```bash
kubectl get pvc -n cursor-agents
kubectl delete pvc <name> -n cursor-agents
```

For clusters >= 1.27, consider setting `persistentVolumeClaimRetentionPolicy`
on the StatefulSet to automate cleanup.

## Extract Notes

This module uses a local `source` path. Extract to private Git when a
non-homelab consumer needs the module. Use HTTPS + token; pin strategy
(branch vs tag/SHA) is decided at extract time.
