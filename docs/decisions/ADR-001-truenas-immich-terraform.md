# ADR-001: Deploy Immich on TrueNAS via Terraform with NVMe-backed Postgres

> **Moved:** `terraform-truenas-immich/` was moved to the private `homelab-infra` repo.
> This ADR is retained for historical reference only.

## Status

Superseded (moved)

## Date

2026-09-13

## Context

We want Immich as a **TrueNAS SCALE community app** (not a separate Proxmox VM). TrueNAS already runs as Proxmox VM **101** with:

- OS disk on Proxmox `local-zfs` (`rpool` = mirror of two WD BLACK SN7100 4TB NVMes)
- Pool **`main`**: RAIDZ1 of four Toshiba 8TB HDDs (disk passthrough `scsi1`–`scsi4`)
- No spare NVMe available for PCI passthrough to TrueNAS

Immich needs fast storage for Postgres; photo library can stay on HDD. There is no ready-made Terraform module for Immich-on-Proxmox/TrueNAS. Lab tooling already includes `bpg/proxmox` (Talos stack), `pmx`/`midclt`, and SOPS-encrypted tfvars patterns.

Requirements:

- Attach a **100 GiB** SSD-backed volume from Proxmox `local-zfs` into TrueNAS
- Use that volume for Immich **Postgres**
- Keep Immich **library/upload** on pool `main`
- Manage the full path with **Terraform**

## Decision

1. Add a new Terraform root module **`terraform-truenas-immich/`** (separate from k3s `terraform/` and Talos).
2. Providers: **`bpg/proxmox`** (~> 0.112) + **`PjSalty/truenas`** (~> 3.0); pg backend schema `terraform_truenas_immich`.
3. **Import** existing TrueNAS VM 101 into Terraform; add **`scsi5`** 100 GiB on `local-zfs` with serial `immich-pg-ssd`. Do not recreate or detach HDD passthrough disks.
4. On TrueNAS, create pool **`fast`** (single-disk STRIPE on that volume) and datasets:
   - `main/immich/data` — library (`share_type = APPS`)
   - `fast/immich/pgData` — Postgres (`recordsize = 16K`, `atime = OFF`, UID 999 via `auto_permissions`)
5. Install catalog app **`immich`** (`train = community`) with host paths to those datasets and `db_storage_type = SSD`.
6. Accept **nested ZFS** (Proxmox `rpool` under TrueNAS `fast`) until a spare NVMe can be PCI-passthrough later.
7. Out of scope for this decision: reverse proxy, Cloudflare, Tailscale Serve, PCI passthrough.

```mermaid
flowchart LR
  subgraph proxmox [Proxmox pve]
    rpool["rpool mirror SN7100 x2"]
    disk100["100GiB zvol scsi5"]
    rpool --> disk100
  end
  subgraph truenas [TrueNAS VM 101]
    main["pool main RAIDZ1 HDD"]
    fast["pool fast stripe"]
    data["main/immich/data"]
    pg["fast/immich/pgData"]
    app["Immich community app"]
    main --> data
    fast --> pg
    data --> app
    pg --> app
  end
  disk100 --> fast
```

## Alternatives Considered

### PCI-passthrough a physical NVMe to TrueNAS

- Pros: TrueNAS owns the SSD directly; no nested ZFS; best ZFS semantics
- Cons: Both SN7100s are already the Proxmox `rpool` mirror; no spare drive
- Rejected: Would require breaking the host mirror or buying another NVMe first

### Immich as a Proxmox VM with Docker Compose

- Pros: Official Immich install path; local NVMe disk for Postgres without TrueNAS in the path
- Cons: User chose TrueNAS app; duplicates photo storage/ops outside the NAS apps model
- Rejected: Conflicts with “Immich runs as a TrueNAS app”

### Community Scripts Immich LXC on Proxmox

- Pros: One-command install
- Cons: Not Terraform; LXC/version pinning issues; not a TrueNAS app
- Rejected: Does not meet Terraform or TrueNAS-app requirements

### Put Postgres on pool `main` (HDD)

- Pros: No new disk or pool
- Cons: Sync DB I/O on RAIDZ1 HDD is a poor fit for Immich Postgres
- Rejected: Explicit goal is SSD-backed Postgres

### Manage only the new disk via `local-exec` / `pve qemu disk add`

- Pros: Avoids importing the whole TrueNAS VM into state
- Cons: Disk not first-class in Terraform; weaker drift detection
- Rejected: Prefer provider-managed resources; mitigate import risk with `prevent_destroy` and a plan gate that allows only `scsi5` add

### Ready-made Immich Terraform module

- Pros: Less custom HCL
- Cons: Registry only has Hetzner-oriented Immich module; nothing for Proxmox/TrueNAS apps
- Rejected: Does not exist for this topology

## Consequences

### Positive

- Immich is managed as code alongside the rest of the lab
- Postgres sits on NVMe-backed storage; library stays on large HDD capacity
- Clear upgrade path later: replace virtio `fast` with a PCI-passthrough NVMe and re-home `pgData`

### Negative / risks

- **Nested ZFS** (zvol on `rpool` + TrueNAS pool `fast`) adds write amplification and complicates performance tuning
- **Importing VM 101** is high blast radius: omitting a passthrough disk in HCL can detach HDDs and jeopardize `main`
- TrueNAS needs a **read-write** API key (current `truenas_ro_admin` is insufficient)
- Consumer SN7100s are DRAM-less; fine for homelab, not ideal for heavy sync-write ZFS DB workloads long-term

### Mitigations

- `lifecycle { prevent_destroy = true }` on the TrueNAS VM resource
- First `terraform plan` must show **only** adding `scsi5` (no changes to scsi0–4, CPU, memory, NICs)
- Disk serial `immich-pg-ssd` for stable TrueNAS disk selection
- SOPS-encrypted tfvars for Immich DB/Redis passwords and API credentials
- Validate Immich `values` JSON against catalog `questions.yaml` / `app.config` during implementation

## Implementation notes

Module layout:

```text
terraform-truenas-immich/
  backend.tf, providers.tf, variables.tf, versions.tf, outputs.tf
  truenas_vm.tf, pool_fast.tf, datasets.tf, immich_app.tf
  terraform.enc.tfvars
```

Apply order: import VM → plan gate → apply disk → pool `fast` + datasets → Immich app → verify `RUNNING` on port `30041`.

## Addendum (2026-09-13): scsi5 is attached manually, not by Terraform

The first live plan/apply against real VM 101 failed: the Proxmox API
token used by this module (`talos-tf@pve!terraform`) is not `root@pam`.
Any `proxmox_virtual_environment_vm` update — including adding `scsi5` —
causes the `bpg/proxmox` provider to resend the full disk config in a
single `PUT /config` call, which includes `scsi1`–`scsi4`'s raw
passthrough host paths (`/dev/sda`–`/dev/sdd`). PVE hard-rejects that from
any non-`root@pam` identity with "Only root can pass arbitrary filesystem
paths" (`PVE::Storage.pm`; see
[bpg/terraform-provider-proxmox#1780](https://github.com/bpg/terraform-provider-proxmox/issues/1780)).
This is not an ACL/privilege gap — the token already holds `VM.Config.Disk`
and `Datastore.AllocateSpace` — it's a hard-coded identity check the RBAC
system doesn't participate in. Attempted mitigations (fixing a `file_format`
default that caused a spurious `scsi1`–`scsi4` diff; the `on_boot`/
`protection` flags matching live values) did not fully prevent the resend,
and authenticating as literal `root@pam` was explicitly ruled out.

**Decision change:** `scsi5` is attached **manually by the operator in the
Proxmox UI** (Datacenter -> `pve` -> `101` -> Hardware -> Add: SCSI,
storage `local-zfs`, 100 GiB, cache `none`, discard on, SSD emulation, IO
thread, Async IO `io_uring`, serial `immich-pg-ssd`). Terraform:

- No longer declares a `scsi5` disk block on `proxmox_virtual_environment_vm.truenas`.
- No longer manages `on_boot` or `protection` on that resource (both left
  unset and added to `lifecycle.ignore_changes`), since changing either
  also forces the same full-config resend.
- Gates pool `fast` creation on a new variable, `immich_pg_ssd_attached`
  (bool, default `false`), which the operator sets to `true` after
  confirming (via the TrueNAS API, not Proxmox) that a disk with serial
  `immich-pg-ssd` exists — replacing the old `immich_pg_ssd_enabled`
  Proxmox-disk-creation toggle.

**Updated plan gate:** the first (and every) plan against
`proxmox_virtual_environment_vm.truenas` must show **0 changes** — not
"only adding `scsi5`" as originally stated above. `scsi0`–`scsi4` remain
imported and tracked (still `prevent_destroy = true`); `scsi5` is outside
Terraform's management boundary entirely, verified only indirectly via the
TrueNAS-side disk serial check in `pool_fast.tf`.

## Addendum (2026-09-13): `disk` also added to `ignore_changes`

After the operator attached `scsi5` in the Proxmox UI (per the addendum
above), the next `terraform plan` refreshed state from the live VM and
picked up that disk — but because the config's `dynamic "disk"` block
still only declares `scsi0`–`scsi4`, Terraform read the live `scsi5` as a
disk block to *remove* on the next apply (this provider's `disk` attribute
is a single list; a block present in state but absent from config plans
as a detach). That is exactly the change this module must never make.

Fix: add `disk` to `proxmox_virtual_environment_vm.truenas`'s
`lifecycle.ignore_changes` alongside `on_boot`/`protection`. This trades
away Terraform's drift detection on `scsi0`–`scsi4` (a manual disk change
there would no longer show in `plan`) in exchange for a hard guarantee
that no plan/apply against this resource can ever add, change, or detach
any disk, including a live `scsi5`. The `truenas_vm_existing_disks`
variable and dynamic block are kept for import-time accuracy and
documentation, but no longer drive an enforced diff.
