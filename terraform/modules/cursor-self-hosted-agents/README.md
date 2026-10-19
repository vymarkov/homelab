# Cursor Self-Hosted Agents (My Machines)

Terraform module for Cursor My Machines self-hosted workers with Docker-in-Docker.

## Inputs

| Name | Description | Type | Default | Required |
|------|-------------|------|---------|----------|
| `config` | Configuration knobs (mode, fixed replica count, image, namespace, PVC, extra env) | `object` | See below | no |
| `cursor_api_key` | Personal Cursor API key for My Machines worker authentication | `string` | `""` | yes (when enabled) |
| `env` | Environment identifier; used in the StatefulSet and pod name | `string` | — | yes |
| `github_pat` | GitHub PAT for private git clone and GHCR pull | `string` | `""` | yes (when enabled) |
| `github_username` | GitHub username for GHCR docker login | `string` | `""` | yes (when enabled) |

### `config` object

| Field | Description | Default |
|-------|-------------|---------|
| `enabled` | Deploy gate — `false` = no resources | `false` |
| `mode` | Must be `"my_machines"` (v1 only) | `"my_machines"` |
| `replicas` | Fixed number of worker pods (one My Machines registration and one PVC each). No autoscaling. | `1` |
| `image` | Worker container image | `ghcr.io/vymarkov/k8s-homelab/devcontainer:master` |
| `workspace_repo_url` | k8s-homelab repo clone URL | `https://github.com/vymarkov/k8s-homelab.git` |
| `dotfiles_repo_url` | Dotfiles repo clone URL | `https://github.com/vymarkov/dotfiles.git` |
| `pvc.size` | PVC size | `"50Gi"` |
| `pvc.storage_class` | PVC storage class | `"local-path"` |
| `namespace` | Worker namespace | `"cursor-agents"` |
| `extra_env` | Map of extra secret env vars injected via Secret `cursor-extra-env` + `envFrom` | `{}` |
| `extra_env_restart_on_change` | When true and `extra_env` non-empty, set pod annotation `cursor.homelab/extra-env-hash` so map edits roll the StatefulSet | `true` |

## Extra env

When `extra_env` is non-empty and the deploy gate passes, the module creates
Secret `cursor-extra-env` and mounts it on the worker via `envFrom`. An empty
map creates no Secret and no `envFrom`.

Because secret values live inside `config`, Terraform treats the whole `config`
object as sensitive in plans and state.

Do not set keys that collide with built-in worker env: `CURSOR_API_KEY`,
`GIT_PAT`, `HOME`, `WORKER_DIR`. Kubernetes last-wins semantics apply; the
module does not validate overrides.

With `extra_env_restart_on_change = false`, Secret updates apply in place
without changing the pod template hash annotation, so pods are not rolled.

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

PVC `workspace` subPaths:

| subPath | Mount | Owner after init |
| --- | --- | --- |
| `workspace/` | `/workspace` | `1000:1000` (`node`) |
| `dotfiles/` | `/dotfiles` | `1000:1000` (`node`) |
| `cursor/` | `/home/node/.cursor` | `1000:1000` (`node`) |
| `docker/` | `/var/lib/docker` | DinD (root) |
| `containerd/` | `/var/lib/containerd` | DinD (root) |

`/home/node/.cursor` is **not** the image rootfs. The cursor-agent feature
leaves that directory `root:root` in the image, so `cursor-agent` running as
`node` hits `EACCES` on `projects/`, `.gitignore`, and `statsig-cache.json`.
The init container `mkdir -p`s the PVC subPath and `chown`s it to `1000:1000`
(kubelet also creates missing subPaths as root). Dev Container named-volume
persistence of `~/.cursor` does not apply in this pod.

## Scaling

The worker count is fixed: set `config.replicas` (a whole number) and apply.
There is no HorizontalPodAutoscaler (ADR-014). CPU is not a useful signal for
long-lived agent sessions, and scale-in removes whichever ordinal is highest,
even mid-session.

- Scale-down removes the highest ordinals first. Their PVCs are retained, and
  a later scale-up re-attaches them (see PVC Garbage Collection).
- The pod has no `preStop` unregister hook, so a removed ordinal can stay
  listed in My Machines as offline until Cursor expires it.
- `replicas = 0` pauses the workers and keeps the namespace, Secrets and
  PVCs. `enabled = false` instead destroys the namespace, and the PVCs
  (worker checkouts and Docker graphs) go with it.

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
| `replicas` | Replica count set on the worker StatefulSet (`0` when the deploy gate is closed) |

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
