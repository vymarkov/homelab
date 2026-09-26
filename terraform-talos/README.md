# Talos on Proxmox — parallel homelab cluster (1 control plane + 3 workers)
#
# This root module is independent of terraform/ (Hetzner k3s in-cluster apps).
# State uses the same Neon pg backend with schema_name = "talos".

## Prerequisites

1. **Least-privilege Proxmox API token** `talos-tf@pve!terraform`
   - Created for Terraform only. Built-in roles: `PVEVMAdmin`, `PVEDatastoreAdmin`,
     `PVESDNUser`, `PVEAuditor` — still no `Permissions.Modify` / `Sys.Modify`.
   - Plus custom role **`HomelabDownloadURL`** (`Sys.AccessNetwork` only) on `/`.
     Required by `proxmox_download_file` → PVE `query-url-metadata` / `download-url`
     (without it: HTTP 403 `Permission check failed`). Role IDs cannot start with `PVE`.
     ```bash
     pve -c homelab --insecure api post /access/roles \
       -d roleid=HomelabDownloadURL -d privs=Sys.AccessNetwork
     pve -c homelab --insecure api put /access/acl \
       -d path=/ -d roles=HomelabDownloadURL -d users=talos-tf@pve -d propagate=1
     ```
   - Secrets live in `.env` as `PMX_TALOS_TOKEN_ID` / `PMX_TALOS_TOKEN`.
   - Verify:
     ```bash
     pve -c talos-tf --insecure access permissions
     pve -c talos-tf --insecure storage list
     pve -c talos-tf --insecure node network list --node pve
     ```
   - Keep the admin CLI token (`PMX_TOKEN` / context `homelab`) separate for host admin work.

2. Confirmed placement on this lab host:
   - node: `pve`
   - bridge: `vmbr0` (`192.168.8.101/24`, gateway `192.168.8.1`)
   - ISO datastore: `local`
   - disk datastore: `local-zfs` (not `local-lvm`)
   - four free static IPs (defaults: `.110`–`.113`)
   - sizing defaults: CP **4 GiB / 4 cores / 100 GiB**; workers **8 GiB / 2 cores / 300 GiB**
     (check headroom: `pve -c talos-tf --insecure storage status local-zfs`)

3. Terraform host must reach node IPs on **:50000** (Talos) and **:6443** (Kubernetes)
   after VMs boot. Proxmox itself is driven over the HTTPS API only — this module does
   **not** require SSH to the Proxmox host (no snippets / local file disk imports).

4. `PG_CONN_STR` set in `.env` (Neon). This module uses schema `talos`.

## Configure

```bash
cp terraform-talos/terraform.tfvars.example terraform-talos/terraform.tfvars
# set proxmox_api_token = "talos-tf@pve!terraform=${PMX_TALOS_TOKEN}"
# (or paste the composed value; terraform.tfvars is gitignored)

# optional: encrypt for the repo
sops encrypt terraform-talos/terraform.tfvars > terraform-talos/terraform.enc.tfvars
```

Or decrypt if you already have an encrypted file:

```bash
./scripts/decrypt_secrets.sh
```

`.env` (see `.env.example`):

```bash
PMX_TALOS_TOKEN_ID=terraform
PMX_TALOS_TOKEN=<secret>
# Terraform api_token value:
# talos-tf@pve!terraform=<secret>
```

## Apply

Always use **devbox** for pinned tools:

```bash
devbox run -- terraform -chdir=terraform-talos init
devbox run -- terraform -chdir=terraform-talos fmt *.tf
devbox run -- terraform -chdir=terraform-talos validate
devbox run -- terraform -chdir=terraform-talos plan
devbox run -- terraform -chdir=terraform-talos apply
```

Note: `terraform fmt` without a file list also tries to parse `terraform.enc.tfvars`
(JSON from SOPS) and fails — format `*.tf` only.

On success this writes (gitignored):

- `./kubeconfig-talos`
- `./talosconfig`

## Terraform-only bring-up

A single `terraform apply` is intended to create VMs, apply Talos config, bootstrap
etcd, and write `kubeconfig-talos` / `talosconfig`. You should not need manual
`talosctl apply-config`, `bootstrap`, or `kubeconfig`.

### Pipeline

1. Download Talos ISO (`proxmox_download_file`)
2. Create VMs with nocloud static IPs (`proxmox_virtual_environment_vm`)
3. Wait (`time_sleep`) for maintenance API
4. Apply machine config to CP + workers (`talos_machine_configuration_apply`)
5. Bootstrap etcd (`talos_machine_bootstrap`)
6. Fetch kubeconfig (`talos_cluster_kubeconfig` → local files)

Proxmox is API-only (no SSH). After apply:

```bash
export KUBECONFIG=./kubeconfig-talos
kubectl get nodes
```

### Known flake risks

| Risk | Why | Mitigation |
|------|-----|------------|
| Boot order `scsi0` then `ide0` | Empty disk first may not fall through to ISO | Prefer ISO-first boot (`ide0`, `scsi0`) on first bring-up |
| Fixed `talos_config_delay` | Not a real port/readiness check | Increase delay, or re-run `apply` if apply-config times out |
| IP only via Proxmox cloud-init | Machine config patches DNS/install disk, not interfaces | Keep cloud-init disk attached; add interface patches if nocloud fails |
| Hostname via `HostnameConfig` | Talos 1.12+ rejects `machine.network.hostname` when a HostnameConfig doc exists | Patch `HostnameConfig` with `auto: off` + `hostname` (see `talos.tf`) |
| `talos_install_disk` (`/dev/sda`) | Wrong path → install fails | Confirm disk name in guest console if install stalls |
| No cluster health wait | kubeconfig may appear before all nodes Ready | `kubectl get nodes` / `talosctl health` after apply |
| `started` not explicit | VM might stay stopped depending on provider defaults | Set `started = true` on VMs |

### Outside Terraform (prerequisites only)

- Working `talos-tf` API token, placement (`pve` / `vmbr0` / `local` / `local-zfs`), free IPs/VMIDs
- `PG_CONN_STR` for state
- Reachability from the Terraform host to node IPs on **:50000** and **:6443**

## Use the cluster

```bash
export KUBECONFIG=./kubeconfig-talos
kubectl get nodes

export TALOSCONFIG=./talosconfig
talosctl -n <control-plane-ip> health
```

Keep the Hetzner cluster on `./kubeconfig` / `KUBE_CONFIG_PATH=./kubeconfig` for `terraform/`.

## Destroy

```bash
devbox run -- terraform -chdir=terraform-talos destroy
```

## Design notes

- **API-only Proxmox access**: ISO via `proxmox_download_file`, blank disks, and cdrom —
  no `ssh {}` provider block. Avoid `source_file.path` disk imports and snippet uploads
  or SSH would become required again.
- **ISO, not raw.xz**: Image Factory ships `nocloud-amd64.raw.xz`, but `bpg/proxmox`
  `download_file` cannot decompress `xz`. We download the nocloud ISO, boot it, and
  install to disk via `talos_machine_configuration_apply`.
- Schematic default includes `siderolabs/qemu-guest-agent` (required for Proxmox guest agent).
- v1 topology is **1 CP + 3 workers** with no VIP; HA can be added later.
- CNI is Talos default (Flannel). Cilium / Longhorn / Tailscale are out of scope for v1.

### CoreDNS + Tailscale MagicDNS (`ts.net`)

Talos’s bootstrap CoreDNS ConfigMap is labeled
`config.k8s.io/owning-inventory` and **overwrites** hand edits. This module
therefore:

1. Sets `cluster.coreDNS.disabled: true` on the control plane.
2. Ships a full CoreDNS stack via `cluster.inlineManifests` (`coredns.tf`), with
   a `ts.net` server block that forwards to
   `var.tailscale_nameserver_cluster_ip` (default **`10.96.0.20`**).
3. Keeps `Service/kube-dns` at **`10.96.0.10`**.

That ClusterIP **must match** `terraform/` `DNSConfig/ts-dns`
`spec.nameserver.service.clusterIP` (`var.tailscale_nameserver_cluster_ip` in
both roots). Apply order on a live cluster: create `DNSConfig` (platform TF)
first, then apply this Talos machine-config change (short DNS blip expected).
See [docs/coder-platform.md](../docs/coder-platform.md).
