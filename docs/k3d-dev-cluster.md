# Local k3d cluster

`k3d` (pinned in `devbox.json`) is how this repo creates a Kubernetes cluster
on a laptop or in the devcontainer. It runs **k3s in Docker** — the same
distro as the Hetzner homelab — for short-lived work: `kubectl`, Helm, and
Argo CD / GitOps smoke tests (`argocd/root-app.yaml`, ApplicationSet,
`features.yaml`).

Create the cluster, use it, delete it. On a shared machine, do not leave it
running.

| Piece | Role |
| --- | --- |
| `k3d` | Cluster lifecycle. Version in `devbox.json` (`k3d@5.9.0`) |
| `justfile` | `just k3d-up` / `k3d-down` / `k3d-status` / `k3d-env` |
| `kubeconfig-k3d` | Generated kubeconfig (gitignored). Separate from `~/.kube/config` |

Default shape: one k3s server, no agents. The context name is `k3d-homelab-dev`.
Override the name with `K3D_CLUSTER_NAME` or the kubeconfig path with
`K3D_KUBECONFIG`.

Terraform plans against a live API use a different cluster:
[`talos-dev-cluster.md`](talos-dev-cluster.md) (`scripts/talos_cluster.sh` +
`terraform-dev/`). The homelab itself stays `hetzner-k3s`.

## Prerequisites

Docker must answer `docker info` (devcontainer, Cloud Agent `start-docker.sh`,
or a local engine). Run `just` from the repo root inside a devbox shell so
`k3d` and `kubectl` resolve:

```bash
devbox shell
```

## Up

```bash
just k3d-up
eval "$(just k3d-env)"
kubectl get nodes
```

`k3d-up` writes `kubeconfig-k3d` in the repo root and does not switch the
default kubeconfig context.

## Down

```bash
just k3d-down
```

`just k3d-status` exits non-zero when the cluster is absent.
