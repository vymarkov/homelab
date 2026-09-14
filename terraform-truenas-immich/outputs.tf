output "truenas_vm_id" {
  description = "Imported TrueNAS Proxmox VM ID"
  value       = proxmox_virtual_environment_vm.truenas.vm_id
}

output "immich_pg_ssd_serial" {
  description = "Guest serial of the scsi5 volume (used to select the TrueNAS disk)"
  value       = var.immich_pg_ssd_serial
}

output "fast_pool_name" {
  description = "TrueNAS pool created for Immich Postgres (empty until fast_pool_enabled)"
  value       = try(truenas_pool.fast[0].name, null)
}

output "fast_pool_status" {
  description = "Health/status of pool fast"
  value       = try(truenas_pool.fast[0].status, null)
}

output "immich_library_mount" {
  description = "Host path for Immich library/upload (main/immich/data)"
  value       = try(truenas_dataset.main_immich_data[0].mount_point, null)
}

output "immich_pgdata_mount" {
  description = "Host path for Immich Postgres (fast/immich/pgData)"
  value       = try(truenas_dataset.fast_immich_pgdata[0].mount_point, null)
}

output "immich_app_state" {
  description = "Immich catalog app runtime state (expect RUNNING after install)"
  value       = try(truenas_app.immich[0].state, null)
}

output "immich_web_url" {
  description = "Immich WebUI bind (verify on port 30041)"
  value       = var.immich_app_enabled ? "http://<truenas-host>:${var.immich_web_port}" : null
}
