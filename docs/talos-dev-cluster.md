# Local Talos cluster for Terraform development

Bring up a disposable Kubernetes cluster with `talosctl` so you can plan and
apply `terraform/` changes without touching the Hetzner homelab or the DR
workflow.

The homelab itself is still **k3s via hetzner-k3s** (`hetzner/hetzner-cluster.yaml`).
This path is Docker-only, create-and-tear-down, and keeps Terraform state in
`terraform-dev/` (local backend). It does **not** use the production or
`terraform-dr/` Neon `pg` backends.

## What you get

| Piece | Role |
| --- | --- |
| `talos/cluster.yaml` | Cluster settings (same idea as `hetzner/hetzner-cluster.yaml`) |
| `scripts/talos_cluster.sh` | `up` / `down` / `status` / `env` |
| `terraform-dev/` | Wrapper around `terraform/` with a **local** state file |
| `talosctl` | Pinned in `devbox.json` |

Default layout: 1 control plane + 1 worker (matches the current hetzner-k3s
pool). After `up`, workers are labeled with `longhorn.io/node=true` and
`node.longhorn.io/create-default-disk=true` so existing chart nodeSelectors
match, and Rancher **local-path** is installed as the default StorageClass.

Longhorn itself is **not** supported on Docker Talos (no iSCSI / host kernel
modules). Keep `longhorn_enabled = false`. Use `terraform-dr/` + the Hetzner
DR workflow when you need real Longhorn.

## Prerequisites

- Docker Engine or Docker Desktop (the devcontainer provides Docker-in-Docker)
- [devbox](https://www.jetify.com/devbox) so `talosctl`, `kubectl`, `yq`, and
  `terraform` match `devbox.json`

```bash
devbox shell
# or prefix every command:  devbox run -- …
```

If Flannel fails with `br_netfilter: … no such file or directory`, load the
module on the **host** Linux kernel:

```bash
sudo modprobe br_netfilter
```

## 1. Create the cluster

```bash
./scripts/talos_cluster.sh up
# or:  just talos-up
```

This runs `talosctl cluster create docker` using `talos/cluster.yaml`, writes
`talos/kubeconfig` and `talos/talosconfig` (gitignored), waits for Ready
nodes, labels workers, and installs local-path.

Point your shell at the cluster (Helm/Kubernetes Terraform providers read
`KUBE_CONFIG_PATH`, not `KUBECONFIG`):

```bash
eval "$(./scripts/talos_cluster.sh env)"
kubectl get nodes
```

`env` prints:

```bash
export TALOSCONFIG=…/talos/talosconfig
export KUBECONFIG=…/talos/kubeconfig
export KUBE_CONFIG_PATH=…/talos/kubeconfig
```

You can put the same three paths in `.env` while you work locally; do not
commit that. Leave `.env.example` pointing at `./kubeconfig` (the homelab).

## 2. Point Terraform at it

Use **`terraform-dev/`**, never `terraform/` (production `pg` backend) and
never `terraform-dr/` (DR Neon backend + Hetzner secrets).

```bash
cp terraform-dev/terraform.tfvars.example terraform-dev/terraform.tfvars
# Edit terraform-dev/terraform.tfvars and enable the components you want.

terraform -chdir=terraform-dev init
terraform -chdir=terraform-dev plan
terraform -chdir=terraform-dev apply
```

Example first apply (no storage, no Tailscale):

```hcl
argocd_enabled = true
```

Example PVC-backed apply (uses local-path + the Longhorn labels, not Longhorn):

```hcl
cloudnative_pg_enabled    = true
postgresql_backup_enabled = false
```

Required dummy values (`cloudflare_*`, Tailscale OAuth, `transmission_exit_node`,
`linkding_hostname`) are in the example file so providers configure when those
resources are off. Enable Tailscale / Cloudflare / S3 only if you put real
credentials in `terraform-dev/terraform.tfvars` (still gitignored).

## 3. Tear down

```bash
terraform -chdir=terraform-dev destroy
./scripts/talos_cluster.sh down
# or:  just talos-down
```

`down` runs `talosctl cluster destroy` and deletes `talos/kubeconfig` and
`talos/talosconfig`. Cluster state lives under `talos/clusters/` (gitignored).

If you skip `terraform destroy`, `down` still removes the API server; leftover
local state in `terraform-dev/terraform.tfstate` is harmless but `apply` on a
new cluster will try to recreate everything.

## Commands

```bash
./scripts/talos_cluster.sh up
./scripts/talos_cluster.sh status
./scripts/talos_cluster.sh env
./scripts/talos_cluster.sh down

just talos-up
just talos-status
just talos-env
just talos-down
```

Tune size, subnet, and whether to install local-path in `talos/cluster.yaml`.

## What this is not

- Not a replacement for the homelab. Production stays on hetzner-k3s + Tailscale.
- Not the DR test. CI still creates an ephemeral Hetzner cluster and applies
  `terraform-dr/` (see `.github/workflows/dr-test.yaml`).
- Not a Longhorn environment. For storage/backup/DR, use Hetzner.