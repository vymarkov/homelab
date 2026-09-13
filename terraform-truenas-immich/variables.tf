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
    Omitting a passthrough HDD here will detach it from the VM and
    jeopardize pool main (ADR-001). scsi5 is managed separately.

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
    so leaving it unset there is also safe. Only the new scsi5 disk (in
    locals.immich_pg_ssd_disks) needs an explicit file_format = "raw".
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
    error_message = "scsi5 is the Immich Postgres SSD and is managed by immich_pg_ssd_enabled, not truenas_vm_existing_disks."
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
# import VM → plan gate (scsi5 only) → apply disk → pool + datasets → Immich app
# ---------------------------------------------------------------------------

variable "immich_pg_ssd_enabled" {
  description = "Attach the 100 GiB local-zfs scsi5 disk (serial immich-pg-ssd) to VM 101"
  type        = bool
  default     = true
}

variable "fast_pool_enabled" {
  description = "Create pool fast (STRIPE on the scsi5 volume) plus Immich datasets. Keep false until scsi5 is attached and fast_pool_disk_name is known."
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

variable "immich_pg_ssd_size_gb" {
  description = "Size of the NVMe-backed Immich Postgres volume on local-zfs"
  type        = number
  default     = 100
}

variable "immich_pg_ssd_datastore" {
  description = "Proxmox datastore for the Immich Postgres volume"
  type        = string
  default     = "local-zfs"
}

variable "immich_pg_ssd_serial" {
  description = "Guest-visible disk serial used to select the volume on TrueNAS (max 20 bytes)"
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
