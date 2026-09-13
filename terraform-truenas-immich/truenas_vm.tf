# Import the existing TrueNAS VM. Do not recreate it.
# Import id format for bpg/proxmox: <node_name>/<vm_id>
import {
  to = proxmox_virtual_environment_vm.truenas
  id = "${var.proxmox_node_name}/${var.truenas_vm_id}"
}

locals {
  immich_pg_ssd_disks = var.immich_pg_ssd_enabled ? [{
    interface         = "scsi5"
    datastore_id      = var.immich_pg_ssd_datastore
    path_in_datastore = null
    size              = var.immich_pg_ssd_size_gb
    file_format       = "raw"
    backup            = true
    iothread          = true
    discard           = "on"
    ssd               = true
    cache             = "none"
    serial            = var.immich_pg_ssd_serial
    aio               = "io_uring"
  }] : []

  truenas_vm_disks = concat(var.truenas_vm_existing_disks, local.immich_pg_ssd_disks)
}

resource "proxmox_virtual_environment_vm" "truenas" {
  name      = var.truenas_vm_name
  node_name = var.proxmox_node_name
  vm_id     = var.truenas_vm_id

  description = "TrueNAS SCALE — imported; scsi5 Immich Postgres SSD managed by terraform-truenas-immich"

  on_boot             = true
  started             = true
  stop_on_destroy     = false
  protection          = true
  reboot_after_update = false

  cpu {
    cores = var.truenas_vm_cores
    type  = var.truenas_vm_cpu_type
  }

  memory {
    dedicated = var.truenas_vm_memory_mb
  }

  network_device {
    bridge  = var.truenas_vm_bridge
    model   = "virtio"
    vlan_id = var.truenas_vm_vlan_id
  }

  dynamic "disk" {
    for_each = { for d in local.truenas_vm_disks : d.interface => d }
    content {
      interface         = disk.value.interface
      datastore_id      = disk.value.datastore_id
      path_in_datastore = disk.value.path_in_datastore
      size              = disk.value.size
      file_format       = disk.value.file_format
      backup            = disk.value.backup
      iothread          = disk.value.iothread
      discard           = disk.value.discard
      ssd               = disk.value.ssd
      cache             = disk.value.cache
      serial            = disk.value.serial
      aio               = disk.value.aio
    }
  }

  operating_system {
    type = "l26"
  }

  lifecycle {
    prevent_destroy = true

    # First plan after import must only add scsi5 (ADR-001). CPU, memory,
    # and NICs stay under ignore_changes so a slightly stale HCL copy cannot
    # rewrite the live TrueNAS VM.
    ignore_changes = [
      agent,
      audio_device,
      bios,
      boot_order,
      cdrom,
      cpu,
      description,
      efi_disk,
      hostpci,
      initialization,
      keyboard_layout,
      machine,
      memory,
      network_device,
      numa,
      operating_system,
      reboot,
      scsi_hardware,
      serial_device,
      startup,
      tags,
      tablet_device,
      tpm_state,
      usb,
      vga,
      virtiofs,
      watchdog,
    ]

    precondition {
      condition     = var.truenas_vm_id == 101
      error_message = "This module imports the existing TrueNAS VM 101. Refusing any other vm_id to avoid managing the wrong guest."
    }
  }
}
