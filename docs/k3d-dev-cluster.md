# Local k3d cluster

`k3d` (pinned in `devbox.json`) runs **k3s in Docker** for short-lived
`kubectl`, Helm, and Argo CD smoke tests. Recipes in `justfile`; override
the cluster name with `K3D_CLUSTER_NAME` or the kubeconfig path with
`K3D_KUBECONFIG`.

Terraform plans against a live API use a different cluster:
[`talos-dev-cluster.md`](talos-dev-cluster.md).
