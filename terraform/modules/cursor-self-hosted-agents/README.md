# Cursor Self-Hosted Agents (My Machines)

Terraform module for Cursor My Machines self-hosted workers with Docker-in-Docker.

## Inputs

| Name | Description | Type | Default | Required |
|------|-------------|------|---------|----------|
| `config` | Configuration knobs (mode, replicas, image, namespace, PVC) | `object` | See below | no |
| `cursor_api_key` | Personal Cursor API key for My Machines worker authentication | `string` | `""` | yes (when enabled) |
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
