# Immich on TrueNAS — dedicated Terraform root

Implements [ADR-001](../docs/decisions/ADR-001-truenas-immich-terraform.md):
Immich as a TrueNAS SCALE community app, Postgres on a 100 GiB `local-zfs`
volume (`scsi5`, serial `immich-pg-ssd`), library on pool `main`.

**`scsi5` is attached manually by the operator in the Proxmox UI, not by
Terraform.** The `talos-tf@pve!terraform` API token is not `root@pam`, and
any VM config update that resends `scsi1`-`scsi4`'s raw passthrough host
paths (`/dev/sda`-`/dev/sdd`) fails PVE's hard-coded "Only root can pass
arbitrary filesystem paths" check
([bpg/terraform-provider-proxmox#1780](https://github.com/bpg/terraform-provider-proxmox/issues/1780)).
Terraform only imports/tracks VM 101's identity, CPU, memory, and NIC — the
entire `disk` list (including `scsi0`-`scsi4`) is in `lifecycle.ignore_changes`
too, so a `scsi5` appearing live (attached in the UI) can never be read as
"detach it" on a future plan/apply. See "Attach scsi5" below.

This root is independent of `terraform/` (Hetzner k3s), `examples/disaster-recovery/`
(DR Neon + Hetzner), and `examples/complete/` (local k3d wrapper). State uses
the same `pg` backend mechanism with **`schema_name = terraform_truenas_immich`**
so it never writes the production `terraform_remote` schema.

## Assumptions

| Piece | Pin / value |
| --- | --- |
| Terraform | `>= 1.15.0` (devbox `terraform@1.15.0`) |
| Providers | `bpg/proxmox` `~> 0.112`, `PjSalty/truenas` `~> 3.0` |
| Backend | `pg` schema `terraform_truenas_immich` via `PG_CONN_STR` (no `conn_str` in HCL) |
| Apply | **No production apply from CI/cloud agents.** First live plan against the VM resource must show **0 changes**. |

## Prerequisites

1. Copy live VM 101 disk lines into tfvars. Omitting a passthrough HDD
   detaches it and can destroy pool `main`:

   ```bash
   pve --insecure qemu config 101
   # or: qm config 101
   ```

2. Attach `scsi5` manually in the Proxmox UI (Datacenter -> `pve` -> `101`
   -> Hardware -> Add: SCSI, storage `local-zfs`, 100 GiB, cache `none`,
   discard on, SSD emulation, IO thread, Async IO `io_uring`, then set the
   disk serial to `immich-pg-ssd`). Terraform does not create this disk —
   see the note at the top of this file.

3. A **read-write** TrueNAS API key (not `truenas_ro_admin`) plus the
   username the key belongs to (`truenas_admin` on current SCALE).

4. `PG_CONN_STR` in `.env` (Neon). This module uses schema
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

`terraform test` auto-loads `terraform.tfvars` from this directory just
like `plan`/`apply` do. If you have a real `terraform.tfvars` on disk with
non-default values (e.g. `fast_pool_enabled = true`), it silently
overrides the test file's own `variables {}` block for any variable the
test doesn't explicitly set, which can make otherwise-correct tests fail.
Move it aside before running `test` if that happens:
`mv terraform.tfvars /tmp/ && terraform test ...; mv /tmp/terraform.tfvars .`

### 0. Attach scsi5 in the Proxmox UI

Before touching Terraform: attach the 100 GiB `local-zfs` volume to VM 101
as `scsi5` (see Prerequisites above), with serial `immich-pg-ssd`. This is
a one-time manual step — Terraform never creates, plans, or destroys this
disk.

### 1. Import VM 101

Defaults: `immich_pg_ssd_attached = false`, `fast_pool_enabled = false`,
`immich_app_enabled = false`.

```bash
devbox run -- terraform -chdir=terraform-truenas-immich plan
```

**Plan gate:** the plan for `proxmox_virtual_environment_vm.truenas` must
show **0 changes** (only the import). `disk` (scsi0-4, and `scsi5` if
already attached), CPU, memory, NICs, `on_boot`, and `protection` are all
under `lifecycle.ignore_changes`, so none of them should ever appear in a
diff — including no "detach scsi5" when it's live but not declared in
config. If anything else appears, stop and investigate — do not apply.

```bash
devbox run -- terraform -chdir=terraform-truenas-immich apply
```

### 2. Identify the TrueNAS disk and create pool `fast` + datasets

Confirm `scsi5` is visible to TrueNAS with the right serial:

```bash
midclt -u "$TRUENAS_API_URL" -U "$TRUENAS_USERNAME" -K "$TRUENAS_API_KEY" \
  --plain --insecure \
  call disk.query '[["serial","=","immich-pg-ssd"]]' \
  '{"select":["name","serial","size"]}'
```

Set `fast_pool_disk_name` to that `name`, set `immich_pg_ssd_attached =
true`, then `fast_pool_enabled = true`. Re-plan / apply. This creates:

- pool `fast` (single-disk STRIPE)
- `main/immich/data` (`share_type = APPS`)
- `fast/immich/pgData` (`record_size = 16K`, `atime = OFF`)

The pool resource refuses to create if `immich_pg_ssd_attached` is still
`false`, or if the named disk's serial is not `immich-pg-ssd`.

### 3. Install Immich

Set `immich_app_enabled = true`. Catalog values follow
`ix-dev/community/immich/questions.yaml`: host paths to those datasets,
`db_storage_type = SSD`, `auto_permissions = true` on pgData (UID 999).

Verify `RUNNING` on port **30041**.

## Out of scope

Reverse proxy, Cloudflare, Tailscale Serve, and PCI passthrough (ADR-001).
Attaching `scsi5` itself is also out of scope for Terraform — see the note
at the top of this file.

## Safety rails

- `lifecycle.prevent_destroy` on the VM, pool `fast`, and Immich datasets
- `disk`, `on_boot`, and `protection` on VM 101 are intentionally **not**
  managed by Terraform (`disk` still has a `dynamic` block for scsi0-4,
  but all three are listed in `ignore_changes`) — changing any of them
  forces a full VM config PUT that also resends `scsi1`-`scsi4` host
  paths, which the non-root API token cannot do. This also means a live
  `scsi5` (attached manually, outside this config) is never read as "detach"
  once it shows up during a refresh. Set `on_boot`/`protection` manually in
  the Proxmox UI if desired; scsi0-4 drift is no longer auto-detected either
  — re-check `pve qemu config get 101` periodically if you suspect drift.
- TrueNAS provider `destroy_protection = true` by default
- `truenas_read_only` defaults to `true` (fail-closed). The first plan cannot mutate the NAS until you set it `false` to apply.
- Immich catalog chart is pinned to **1.14.37** (`app_version` v3.2.0). Bump `immich_app_version` from [`app.yaml`](https://github.com/truenas/apps/blob/master/ix-dev/community/immich/app.yaml); do not use `latest`.
- Existing disks must list scsi0-scsi4 with sizes; scsi1-4 need
  `path_in_datastore`. Never list `scsi5` there — it's operator-managed
  (see `var.immich_pg_ssd_attached`), and a `variables.tf` validation
  rejects it if present. Note `disk` is also in `ignore_changes` (see
  above), so this list matters for a correct initial import, not for
  ongoing drift enforcement.
- Do not set `file_format` (or other disk attributes you haven't verified
  against `pve qemu config get 101`) on `truenas_vm_existing_disks`. A
  value that doesn't match the provider's own computed read marks that
  disk "changed" and makes Terraform resend its `path_in_datastore` host
  path on apply, which a non-root API token cannot do (PVE's hard-coded
  "Only root can pass arbitrary filesystem paths" check;
  [bpg/terraform-provider-proxmox#1780](https://github.com/bpg/terraform-provider-proxmox/issues/1780)).
  Leave those attributes unset so the first plan/apply against
  `truenas_vm_existing_disks` shows 0 changes.
