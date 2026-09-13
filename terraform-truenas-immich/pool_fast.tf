data "truenas_disk" "immich_pg_ssd" {
  count = var.fast_pool_enabled ? 1 : 0
  name  = var.fast_pool_disk_name
}

resource "truenas_pool" "fast" {
  count = var.fast_pool_enabled ? 1 : 0

  name       = var.fast_pool_name
  encryption = false

  # Single-disk STRIPE on the scsi5 volume (nested ZFS on Proxmox rpool).
  topology_json = jsonencode({
    data = [
      {
        type  = "STRIPE"
        disks = [var.fast_pool_disk_name]
      }
    ]
  })

  timeouts {
    create = "20m"
    delete = "20m"
  }

  lifecycle {
    prevent_destroy = true

    precondition {
      condition     = length(trimspace(var.fast_pool_disk_name)) > 0
      error_message = "fast_pool_disk_name must be set to the TrueNAS device that has serial immich-pg-ssd before enabling fast_pool_enabled."
    }

    precondition {
      condition     = data.truenas_disk.immich_pg_ssd[0].serial == var.immich_pg_ssd_serial
      error_message = "fast_pool_disk_name does not have serial ${var.immich_pg_ssd_serial}. Refusing to create pool fast on the wrong disk."
    }

    precondition {
      condition     = var.immich_pg_ssd_enabled
      error_message = "scsi5 must stay enabled (immich_pg_ssd_enabled) while pool fast exists."
    }
  }

  depends_on = [proxmox_virtual_environment_vm.truenas]
}
