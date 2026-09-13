# Immich on TrueNAS — dedicated Terraform root

Implements [ADR-001](../docs/decisions/ADR-001-truenas-immich-terraform.md):
Immich as a TrueNAS SCALE community app, Postgres on a 100 GiB `local-zfs`
volume (`scsi5`, serial `immich-pg-ssd`), library on pool `main`.

This root is independent of `terraform/` (Hetzner k3s), `terraform-dr/`
(DR Neon + Hetzner), and `terraform-dev/` (local Talos wrapper). State uses
the same `pg` backend mechanism with **`schema_name = terraform_truenas_immich`**
so it never writes the production `terraform_remote` schema.

## Assumptions

| Piece | Pin / value |
| --- | --- |
| Terraform | `>= 1.15.0` (devbox `terraform@1.15.0`) |
| Providers | `bpg/proxmox` `~> 0.112`, `PjSalty/truenas` `~> 3.0` |
| Backend | `pg` schema `terraform_truenas_immich` via `PG_CONN_STR` (no `conn_str` in HCL) |
| Apply | **No production apply from CI/cloud agents.** First live plan must add **only** `scsi5`. |

## Prerequisites

1. Copy live VM 101 disk lines into tfvars. Omitting a passthrough HDD
   detaches it and can destroy pool `main`:

   ```bash
   pve --insecure qemu config 101
   # or: qm config 101
   ```

2. A **read-write** TrueNAS API key (not `truenas_ro_admin`) plus the
   username the key belongs to (`truenas_admin` on current SCALE).

3. `PG_CONN_STR` in `.env` (Neon). This module uses schema
   `terraform_truenas_immich`, not `terraform_remote`.

## Configure

```bash
cp terraform-truenas-immich/terraform.tfvars.example terraform-truenas-immich/terraform.tfvars
# Fill proxmox_*, truenas_*, truenas_vm_existing_disks, passwords.

sops encrypt terraform-truenas-immich/terraform.tfvars \
  > terraform-truenas-immich/terraform.enc.tfvars
```

Decrypt (also wired in `scripts/decrypt_secrets.sh`):

```bash
./scripts/decrypt_secrets.sh
```

## Apply order (ADR-001)

Always use **devbox** for pinned tools. Format `*.tf` only —
`terraform fmt` without a file list also parses `terraform.enc.tfvars`.

```bash
devbox run -- terraform -chdir=terraform-truenas-immich init
devbox run -- terraform -chdir=terraform-truenas-immich fmt *.tf
devbox run -- terraform -chdir=terraform-truenas-immich validate
devbox run -- terraform -chdir=terraform-truenas-immich test
```

### 1. Import VM 101 and attach scsi5

Defaults: `immich_pg_ssd_enabled = true`, `fast_pool_enabled = false`,
`immich_app_enabled = false`.

```bash
devbox run -- terraform -chdir=terraform-truenas-immich plan
```

**Plan gate:** the plan must show **only** adding `scsi5` (100 GiB,
`local-zfs`, serial `immich-pg-ssd`). No changes to scsi0–4, CPU, memory,
or NICs. If anything else appears, fix `truenas_vm_existing_disks` and
re-plan. Do not apply.

```bash
devbox run -- terraform -chdir=terraform-truenas-immich apply
```

### 2. Identify the TrueNAS disk and create pool `fast` + datasets

```bash
midclt -u "$TRUENAS_API_URL" -U "$TRUENAS_USERNAME" -K "$TRUENAS_API_KEY" \
  --plain --insecure \
  call disk.query '[["serial","=","immich-pg-ssd"]]' \
  '{"select":["name","serial","size"]}'
```

Set `fast_pool_disk_name` to that `name`, then
`fast_pool_enabled = true`. Re-plan / apply. This creates:

- pool `fast` (single-disk STRIPE)
- `main/immich/data` (`share_type = APPS`)
- `fast/immich/pgData` (`record_size = 16K`, `atime = OFF`)

The pool resource refuses to create if the named disk’s serial is not
`immich-pg-ssd`.

### 3. Install Immich

Set `immich_app_enabled = true`. Catalog values follow
`ix-dev/community/immich/questions.yaml`: host paths to those datasets,
`db_storage_type = SSD`, `auto_permissions = true` on pgData (UID 999).

Verify `RUNNING` on port **30041**.

## Out of scope

Reverse proxy, Cloudflare, Tailscale Serve, and PCI passthrough (ADR-001).

## Safety rails

- `lifecycle.prevent_destroy` on the VM, pool `fast`, and Immich datasets
- Proxmox `protection = true` on VM 101
- TrueNAS provider `destroy_protection = true` by default
- `truenas_read_only` defaults to `true` (fail-closed). The first plan cannot mutate the NAS until you set it `false` to apply.
- Immich catalog chart is pinned to **1.14.37** (`app_version` v3.2.0). Bump `immich_app_version` from [`app.yaml`](https://github.com/truenas/apps/blob/master/ix-dev/community/immich/app.yaml); do not use `latest`.
- Existing disks must list scsi0–scsi4 with sizes; scsi1–4 need
  `path_in_datastore`
- Do not set `file_format` (or other disk attributes you haven't verified
  against `pve qemu config get 101`) on `truenas_vm_existing_disks`. A
  value that doesn't match the provider's own computed read marks that
  disk "changed" and makes Terraform resend its `path_in_datastore` host
  path on apply, which a non-root API token cannot do (PVE's hard-coded
  "Only root can pass arbitrary filesystem paths" check;
  [bpg/terraform-provider-proxmox#1780](https://github.com/bpg/terraform-provider-proxmox/issues/1780)).
  Leave those attributes unset so the first plan/apply touches only the
  new `scsi5` disk.
