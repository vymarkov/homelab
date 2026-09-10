# Talos on Proxmox — parallel homelab cluster (1 control plane + 3 workers)
#
# This root module is independent of terraform/ (Hetzner k3s in-cluster apps).
# State uses the same Neon pg backend with schema_name = "talos".

## Prerequisites

1. **Proxmox API token** that works with `pve --insecure version`.
   - Token format for Terraform: `USER@REALM!TOKENID=SECRET`
   - Example compose from `.env`: `root@pam!${PMX_TOKEN_ID}=${PMX_TOKEN}`
   - Privileges needed include VM allocate/config, datastore allocate (ISO + disks),
     and typically `Sys.Audit` + `Sys.Modify` for download-url.
   - If `pve` returns HTTP 401, regenerate the token in Datacenter → Permissions → API Tokens.

2. Record on the Proxmox host:
   - node name (`pve`, etc.)
   - bridge (often `vmbr0`)
   - ISO datastore (`local`) and disk datastore (`local-lvm`)
   - four free static IPs + gateway on the LAN

3. Terraform host must reach node IPs on **:50000** (Talos) and **:6443** (Kubernetes).

4. **SSH agent** loaded with a key that can log into the Proxmox host as `root`
   (bpg/proxmox may use SSH for some disk helpers). Proxmox login shell should be bash/sh.

5. `PG_CONN_STR` set in `.env` (Neon). This module uses schema `talos`.

## Configure

```bash
cp terraform-talos/terraform.tfvars.example terraform-talos/terraform.tfvars
# edit IPs, node name, bridge, datastores, and set proxmox_api_token

# optional: encrypt for the repo
sops encrypt terraform-talos/terraform.tfvars > terraform-talos/terraform.enc.tfvars
```

Or decrypt if you already have an encrypted file:

```bash
./scripts/decrypt_secrets.sh
```

Set in `.env` (see `.env.example`):

```bash
PMX_TOKEN_ID=terraform
PMX_TOKEN=<secret>
# Optional convenience — same value Terraform expects:
# PROXMOX_VE_API_TOKEN=root@pam!terraform=<secret>
```

Put the composed token into `terraform.tfvars` as `proxmox_api_token`, or export it into
tfvars generation. Do **not** commit plaintext tokens.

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

- **ISO, not raw.xz**: Image Factory ships `nocloud-amd64.raw.xz`, but `bpg/proxmox`
  `download_file` cannot decompress `xz`. We download the nocloud ISO, boot it, and
  install to disk via `talos_machine_configuration_apply`.
- Schematic default includes `siderolabs/qemu-guest-agent` (required for Proxmox guest agent).
- v1 topology is **1 CP + 3 workers** with no VIP; HA can be added later.
- CNI is Talos default (Flannel). Cilium / Longhorn / Tailscale are out of scope for v1.
