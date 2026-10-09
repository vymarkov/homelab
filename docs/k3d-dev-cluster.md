# Local k3d cluster

`k3d` (pinned in `devbox.json`) runs **k3s in Docker** for local `kubectl`,
Helm, Argo CD smoke tests, and Terraform iteration through `terraform-dev/`.
Recipes live in `justfile`. Override the cluster name with `K3D_CLUSTER_NAME`
or the kubeconfig path with `K3D_KUBECONFIG` (default `./kubeconfig`).

The homelab stays **k3s via hetzner-k3s**. This cluster is create-and-tear-down.
`terraform-dev/` stores state in a local file and does not use the production
or `terraform-dr/` Neon `pg` backends.

Longhorn needs iSCSI, which Docker does not provide. Keep
`longhorn_enabled = false`. k3s ships the local-path StorageClass. Charts
that set `node.longhorn.io/create-default-disk` also need that label on a
node before their pods schedule.

## Order of operations

1. **Docker is available** — `docker info` succeeds.
2. **`just k3d-up` finishes** — it writes the kubeconfig and exits 0.
3. **Point the shell at the cluster:** `eval "$(just k3d-env)"`, then
   `kubectl get nodes`. Helm and Kubernetes providers read `KUBE_CONFIG_PATH`,
   which `k3d-env` exports alongside `KUBECONFIG`.
4. **Then** run `terraform-dev` (`init` / `plan` / `apply`). Greenfield
   sequence: [terraform-dev-bootstrap.md](terraform-dev-bootstrap.md).
5. **Tear down in reverse:** `just destroy`. That applies
   `pocketid_oidc_enabled=false` first so Pocket ID clients are deleted
   while the IdP is still up, then `terraform destroy`, then `just k3d-down`.

`terraform/` (production Neon `pg` backend) must not target this cluster.
Only `terraform-dev/` is safe here.

## Terraform

```bash
just k3d-up
eval "$(just k3d-env)"
kubectl get nodes

cp terraform-dev/terraform.tfvars.example terraform-dev/terraform.tfvars
terraform -chdir=terraform-dev init
terraform -chdir=terraform-dev plan -var-file=step1.tfvars
```

`k3d-env` prints:

```bash
export KUBECONFIG=…/kubeconfig
export KUBE_CONFIG_PATH=…/kubeconfig
```

## Commands

```bash
just k3d-up
just provision
just k3d-status
just k3d-env
just destroy
just k3d-down
```

`just k3d-up` creates the cluster. `just provision` does not. The first run
applies step 1, then step 2, waits until the Argo CD URL `/healthz` succeeds,
waits until `platform-pocket-id` is Healthy, then applies step 3. A later run
does not apply step 1 by itself, because that turns the root app and Pocket ID
clients off. If that client is already in state, or `platform-pocket-id` is
already Healthy, it applies all three var files and stops.
`terraform-dev/terraform.tfvars` must already exist.
