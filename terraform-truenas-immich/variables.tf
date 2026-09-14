# ---------------------------------------------------------------------------
# Proxmox connection
# ---------------------------------------------------------------------------

variable "proxmox_endpoint" {
  description = "Proxmox VE API endpoint (e.g. https://192.168.8.101:8006)"
  type        = string
}

variable "proxmox_api_token" {
  description = "Proxmox API token in the form USER@REALM!TOKENID=SECRET"
  type        = string
  sensitive   = true
}

variable "proxmox_insecure" {
  description = "Skip TLS verification for the Proxmox API (lab self-signed certs)"
  type        = bool
  default     = true
}

variable "proxmox_node_name" {
  description = "Proxmox node that hosts TrueNAS VM 101"
  type        = string
  default     = "pve"
}

# ---------------------------------------------------------------------------
# TrueNAS connection
# ---------------------------------------------------------------------------

variable "truenas_url" {
  description = "TrueNAS SCALE HTTPS base URL (e.g. https://truenas.example.com). Provider talks JSON-RPC over WebSocket."
  type        = string
}

variable "truenas_api_key" {
  description = "Read-write TrueNAS API key. truenas_ro_admin is not sufficient (see ADR-001)."
  type        = string
  sensitive   = true
}

variable "truenas_username" {
  description = "Account the API key belongs to (TRUENAS_USERNAME). Required for auth.login_ex / API_KEY_PLAIN."
  type        = string
}

variable "truenas_insecure" {
  description = "Skip TLS verification for the TrueNAS API (lab self-signed certs)"
  type        = bool
  default     = true
}

variable "truenas_read_only" {
  description = "Refuse every mutating TrueNAS JSON-RPC call. Defaults true (fail-closed) so the first plan cannot write. Set false only when you intend to apply."
  type        = bool
  default     = true
}

variable "truenas_destroy_protection" {
  description = "Refuse TrueNAS deletes (pool.export, dataset.destroy, app.delete) while still allowing create/update."
  type        = bool
  default     = true
}

variable "truenas_request_timeout" {
  description = "Per-JSON-RPC-call timeout as a Go duration (pool/app jobs can exceed 60s)"
  type        = string
  default     = "10m"
}

# ---------------------------------------------------------------------------
# TrueNAS VM 101 (imported — do not recreate)
# ---------------------------------------------------------------------------

variable "truenas_vm_id" {
  description = "Existing TrueNAS VM ID on Proxmox"
  type        = number
  default     = 101
}

variable "truenas_vm_name" {
  description = "Proxmox name of the existing TrueNAS VM (must match after import)"
  type        = string
}

variable "truenas_vm_cores" {
  description = "vCPU count already configured on VM 101. Copied into HCL so import does not rewrite CPU; ignored after import."
  type        = number
}

variable "truenas_vm_memory_mb" {
  description = "Dedicated RAM in MiB already configured on VM 101. Ignored after import."
  type        = number
}

variable "truenas_vm_cpu_type" {
  description = "CPU type already configured on VM 101"
  type        = string
  default     = "host"
}

variable "truenas_vm_bridge" {
  description = "Linux bridge already attached to VM 101"
  type        = string
  default     = "vmbr0"
}

variable "truenas_vm_vlan_id" {
  description = "Optional VLAN tag already configured on VM 101 (null = untagged)"
  type        = number
  default     = null
}

variable "truenas_vm_existing_disks" {
  description = <<-EOT
    Exact scsi0–scsi4 disks already attached to VM 101. Copy from
    `pve qemu config 101` (or `qm config 101`) BEFORE the first plan.
    scsi5 (Immich Postgres SSD) is attached manually by the operator in
    the Proxmox UI and must never be listed here — see truenas_vm.tf and
    var.immich_pg_ssd_attached.

    NOTE: `disk` is in this resource's `lifecycle.ignore_changes` (see
    truenas_vm.tf), so Terraform will not actually act on a diff here —
    omitting or editing an entry no longer detaches/changes anything on
    apply. This variable still matters for the initial import to match
    live state cleanly and for documentation/validation (below); keep it
    accurate anyway.

    Leave file_format unset (null) for these already-attached disks.
    bpg/proxmox cannot read a format for raw block-device passthrough
    (scsi1–scsi4), so it stores it as unknown; forcing "raw" here (even
    though that's the correct value) creates a config-vs-state diff that
    marks the disk changed and makes the provider resend it — including
    its path_in_datastore host path — on apply. The talos-tf@pve!terraform
    token is not root@pam, so any update that resends a passthrough path
    fails PVE's hard-coded "Only root can pass arbitrary filesystem paths"
    check (see PVE::Storage.pm; upstream bpg/proxmox issue #1780). scsi0
    (a real local-zfs volume, not passthrough) reads its own format fine,
    so leaving it unset there is also safe.
  EOT
  type = list(object({
    interface         = string
    datastore_id      = optional(string, "")
    path_in_datastore = optional(string)
    size              = optional(number)
    file_format       = optional(string)
    backup            = optional(bool)
    iothread          = optional(bool)
    discard           = optional(string)
    ssd               = optional(bool)
    cache             = optional(string)
    serial            = optional(string)
    aio               = optional(string)
  }))

  validation {
    condition = alltrue([
      for want in ["scsi0", "scsi1", "scsi2", "scsi3", "scsi4"] :
      contains([for d in var.truenas_vm_existing_disks : d.interface], want)
    ])
    error_message = "truenas_vm_existing_disks must include scsi0 (OS) and scsi1–scsi4 (HDD passthrough). Copy them from the live VM config; do not invent an empty list."
  }

  validation {
    condition     = !contains([for d in var.truenas_vm_existing_disks : d.interface], "scsi5")
    error_message = "scsi5 is the Immich Postgres SSD, attached manually by the operator in the Proxmox UI. Do not list it in truenas_vm_existing_disks — Terraform must never plan a scsi5 change on the VM resource (see var.immich_pg_ssd_attached)."
  }

  validation {
    condition = alltrue([
      for d in var.truenas_vm_existing_disks : d.size != null && d.size > 0
    ])
    error_message = "Every existing disk must set size (GiB) from the live VM config. The provider defaults omitted size to 8, which would resize a passthrough HDD."
  }

  validation {
    condition = alltrue([
      for d in var.truenas_vm_existing_disks :
      d.interface == "scsi0" || (try(d.path_in_datastore, "") != "")
    ])
    error_message = "scsi1–scsi4 must set path_in_datastore to the host block device (HDD passthrough). scsi0 is the local-zfs OS disk."
  }
}

# ---------------------------------------------------------------------------
# Component enable/disable — ADR apply order:
# operator attaches scsi5 in Proxmox UI → plan gate (0 changes) →
# set immich_pg_ssd_attached → pool + datasets → Immich app
#
# scsi5 is NOT created by Terraform (see truenas_vm.tf header comment):
# the talos-tf@pve!terraform API token cannot pass scsi1-4's raw
# passthrough host paths, which any VM disk update would resend. The
# operator attaches it manually in the Proxmox UI first.
# ---------------------------------------------------------------------------

variable "immich_pg_ssd_attached" {
  description = <<-EOT
    Set true once the 100 GiB local-zfs scsi5 disk (serial immich-pg-ssd)
    has been attached to VM 101 manually in the Proxmox UI (Datacenter
    -> pve -> 101 -> Hardware -> Add: SCSI, storage local-zfs, 100 GiB,
    cache none, discard on, SSD emulation, IO thread, Async IO io_uring,
    then set the serial to immich-pg-ssd). Terraform does not create
    this disk. Gates fast_pool_enabled: pool_fast.tf's precondition
    checks this flag before creating pool fast.
  EOT
  type        = bool
  default     = false
}

variable "fast_pool_enabled" {
  description = "Create pool fast (STRIPE on the scsi5 volume) plus Immich datasets. Keep false until scsi5 is attached (immich_pg_ssd_attached = true) and fast_pool_disk_name is known."
  type        = bool
  default     = false
}

variable "immich_app_enabled" {
  description = "Install the TrueNAS community Immich catalog app. Keep false until pool fast and datasets exist."
  type        = bool
  default     = false
}

# ---------------------------------------------------------------------------
# scsi5 / pool fast
# ---------------------------------------------------------------------------

variable "immich_pg_ssd_serial" {
  description = "Guest-visible disk serial the operator must set on the manually-attached scsi5 volume (max 20 bytes). Used to verify the correct TrueNAS disk before creating pool fast."
  type        = string
  default     = "immich-pg-ssd"

  validation {
    condition     = length(var.immich_pg_ssd_serial) > 0 && length(var.immich_pg_ssd_serial) <= 20
    error_message = "Disk serial must be 1–20 bytes (Proxmox limit)."
  }
}

variable "fast_pool_name" {
  description = "TrueNAS pool created on the scsi5 volume"
  type        = string
  default     = "fast"
}

variable "fast_pool_disk_name" {
  description = <<-EOT
    TrueNAS disk device name for pool fast (e.g. sde). Look up AFTER scsi5 is
    attached:

      midclt … call disk.query '[["serial","=","immich-pg-ssd"]]' '{"select":["name","serial","size"]}'
  EOT
  type        = string
  default     = ""
}

variable "main_pool_name" {
  description = "Existing HDD RAIDZ1 pool that holds the Immich library"
  type        = string
  default     = "main"
}

# ---------------------------------------------------------------------------
# Immich catalog app
# ---------------------------------------------------------------------------

variable "immich_app_name" {
  description = "Deployed TrueNAS app name (lowercase alphanumeric + hyphens)"
  type        = string
  default     = "immich"
}

variable "immich_app_train" {
  description = "TrueNAS apps catalog train"
  type        = string
  default     = "community"
}

variable "immich_app_version" {
  description = <<-EOT
    TrueNAS community catalog chart version (not the Immich app_version).
    Pinned to trains/community/immich 1.14.37 (app_version v3.2.0) from
    https://github.com/truenas/apps/blob/master/ix-dev/community/immich/app.yaml
    (2026-09-13). To bump: read that app.yaml version field and update this
    default plus terraform.tfvars.example. Do not use "latest".
  EOT
  type        = string
  default     = "1.14.37"

  validation {
    condition     = var.immich_app_version != "" && var.immich_app_version != "latest"
    error_message = "Pin a concrete catalog chart version (e.g. 1.14.37). Do not use latest."
  }
}

variable "immich_timezone" {
  description = "TZ value for the Immich app (catalog questions.yaml)"
  type        = string
  default     = "Etc/UTC"
}

variable "immich_web_port" {
  description = "Host port published for the Immich WebUI (catalog default 30041)"
  type        = number
  default     = 30041
}

variable "immich_db_password" {
  description = "Postgres password for the Immich catalog app"
  type        = string
  sensitive   = true
}

variable "immich_redis_password" {
  description = "Redis password for the Immich catalog app"
  type        = string
  sensitive   = true
}

variable "immich_db_storage_type" {
  description = "Catalog db_storage_type: SSD because pgData lives on pool fast"
  type        = string
  default     = "SSD"

  validation {
    condition     = contains(["SSD", "HDD"], var.immich_db_storage_type)
    error_message = "immich_db_storage_type must be SSD or HDD (catalog questions.yaml)."
  }
}

variable "immich_enable_ml" {
  description = "Enable Immich machine learning"
  type        = bool
  default     = true
}

variable "immich_run_as_user" {
  description = "UID that owns Immich library files (catalog default 568 / apps)"
  type        = number
  default     = 568
}

variable "immich_run_as_group" {
  description = "GID that owns Immich library files (catalog default 568 / apps)"
  type        = number
  default     = 568
}

variable "immich_cpu_limit" {
  description = "CPU limit for the Immich app"
  type        = number
  default     = 2
}

variable "immich_memory_mb" {
  description = "Memory limit in MiB for the Immich app"
  type        = number
  default     = 4096
}
