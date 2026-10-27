# Local k3d cluster

`k3d` (pinned in `devbox.json`) runs **k3s in Docker** for local `kubectl`,
Helm, Argo CD smoke tests, and Terraform iteration through
`examples/complete/`. Recipes live in `examples/complete/justfile` and are
imported by the repo-root `justfile`. Override the cluster name with
`K3D_CLUSTER_NAME` or the kubeconfig path with `K3D_KUBECONFIG` (default
`./kubeconfig` at the repo root).

The homelab stays **k3s via hetzner-k3s**. This cluster is create-and-tear-down.
`examples/complete/` stores state in a local file and does not use the
production or `terraform-dr/` Neon `pg` backends.

k3s ships the local-path StorageClass. Persistent volumes use that class.

On the `vfs` storage driver (Cursor workers / nested Docker that cannot mount
overlayfs), `just k3d-up` passes `--snapshotter=native` to k3s. Native is
slower and uses more disk; overlayfs stays the default when Docker is not vfs.

`just k3d-up` also passes `--disable=servicelb`. k3s ServiceLB (klipper-lb /
`svclb-*`) decides nft vs iptables-legacy with `lsmod | grep nf_tables`. On a
Talos nested kernel nftables is built-in, `lsmod` is empty, klipper picks
legacy, and `iptables -t filter` fails with `Table does not exist`. Traefik
still runs; LoadBalancer ExternalIPs stay pending. Use k3d port mappings
(`-p "8080:80@loadbalancer"`) if you need host ingress. Use NodePort or
ClusterIP for in-cluster access.

`just k3d-up` creates the k3d docker bridge with the host NIC MTU. Docker
defaults to 1500; this Cloud Agent’s `eth0` is 1450. A 1500-byte bridge
black-holes large packets, so containerd’s TLS handshake to `ghcr.io` times
out (`ImagePullBackOff`).

## Order of operations

1. **Docker is available** — `docker info` succeeds.
2. **`just k3d-up` finishes** — it writes the kubeconfig and exits 0.
   On the `vfs` storage driver (Cursor workers) k3s gets `--snapshotter=native`.
3. **Point the shell at the cluster:** `eval "$(just k3d-env)"`, then
   `kubectl get nodes`. Helm and Kubernetes providers read `KUBE_CONFIG_PATH`.
   The Argo CD provider (ADR-022 `argocd_account_token`) reads **`KUBECONFIG`
   / current-context** and port-forwards to `argocd-server` on every plan/apply
   that Reads the token. `k3d-env` exports both. ConfigMap `backstage-argocd`
   sets `argocd.baseUrl` to the Tailscale Argo URL (sandbox:
   `https://argocd-homelab-sandbox-101.tailc64409.ts.net`); backend
   `instances[].url` stays in-cluster. plugin-argocd 3.1.3 Summary links
   still use `metadata.instance.url` (that in-cluster URL).
4. **Then** run `examples/complete` (`init` / `plan` / `apply`). Greenfield
   sequence: [examples/complete/README.md](../examples/complete/README.md).
5. **Tear down in reverse:** `just destroy`. That applies
   `pocketid_oidc_enabled=false` first so Pocket ID clients are deleted
   while the IdP is still up, then `terraform destroy`, then `just k3d-down`.

`terraform/` (production Neon `pg` backend) must not target this cluster.
Only `examples/complete/` is safe here.

## Terraform

```bash
just k3d-up
eval "$(just k3d-env)"
kubectl get nodes

# Secrets: sops examples/complete/secrets.enc.yaml  (needs age key)
terraform -chdir=examples/complete init
terraform -chdir=examples/complete plan -var='argocd_root_app_enabled=false'
```

Bare `plan` / `apply` without overrides uses the example’s ready defaults
(`argocd_root_app_enabled`, `pocketid_oidc_enabled`, and `coder_enabled` are
`true`). On a cold cluster use `just provision` or the Step-1 overrides in
[examples/complete/README.md](../examples/complete/README.md).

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
stages platform apply, then root app, waits until Argo CD `/healthz` succeeds,
waits until `platform-pocket-id` is Healthy, then applies the full
configuration. `examples/complete/secrets.enc.yaml` must exist and be
decryptable with your age key.
