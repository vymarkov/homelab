# Import the existing TrueNAS VM. Do not recreate it.
# Import id format for bpg/proxmox: <node_name>/<vm_id>
#
# scsi5 (the 100 GiB Immich Postgres SSD, serial immich-pg-ssd) is NOT
# managed here. It is attached manually by the operator in the Proxmox
# UI (Datacenter -> pve -> 101 -> Hardware -> Add: SCSI, local-zfs, 100
# GiB, cache none, discard on, SSD emulation, IO thread, Async IO
# io_uring, then set the serial to immich-pg-ssd). Reason: the
# talos-tf@pve!terraform API token is not root@pam, and any VM config
# update that resends scsi1-4's raw passthrough path_in_datastore host
# paths (/dev/sda-/dev/sdd) fails PVE's hard-coded "Only root can pass
# arbitrary filesystem paths" check (PVE::Storage.pm; see
# bpg/terraform-provider-proxmox#1780). This resource intentionally
# avoids planning any disk or on_boot/protection change that could
# trigger that resend. pool_fast.tf still verifies (via the TrueNAS API,
# not Proxmox) that a disk with serial immich-pg-ssd exists before
# creating pool fast — see var.immich_pg_ssd_attached.
import {
  to = proxmox_virtual_environment_vm.truenas
  id = "${var.proxmox_node_name}/${var.truenas_vm_id}"
}

resource "proxmox_virtual_environment_vm" "truenas" {
  name      = var.truenas_vm_name
  node_name = var.proxmox_node_name
  vm_id     = var.truenas_vm_id

  description = "TrueNAS SCALE — imported by terraform-truenas-immich. scsi5 (Immich Postgres SSD) is attached manually in the Proxmox UI, not by Terraform."

  started         = true
  stop_on_destroy = false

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
    for_each = { for d in var.truenas_vm_existing_disks : d.interface => d }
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

    # This resource must plan zero changes: it only imports/tracks VM
    # 101's identity, CPU, memory, and NIC. on_boot/protection are
    # deliberately left unmanaged (not assigned above) and ignored here
    # too, because a diff on them forces a full VM config PUT that also
    # resends scsi1-4 host paths and fails the non-root-token check
    # above. CPU, memory, and NICs stay under ignore_changes so a
    # slightly stale HCL copy cannot rewrite the live TrueNAS VM.
    #
    # `disk` is ALSO ignored, even though truenas_vm_existing_disks (and
    # the dynamic "disk" block above) still declare scsi0-4: once scsi5
    # is attached live (manually, in the Proxmox UI), a refresh pulls it
    # into state, and because this resource's config no longer declares
    # a scsi5 block, Terraform reads that as "detach scsi5" on the next
    # plan/apply — exactly the change this module must never make. There
    # is no per-disk ignore in this provider, only the whole `disk` list,
    # so this sacrifices drift detection on scsi0-4 too; the disk block
    # above still matters for the initial import's config match and for
    # `terraform show`, but the provider will no longer act on any future
    # diff for it (add, change, or detach).
    ignore_changes = [
      agent,
      audio_device,
      bios,
      boot_order,
      cdrom,
      cpu,
      description,
      disk,
      efi_disk,
      hostpci,
      initialization,
      keyboard_layout,
      machine,
      memory,
      network_device,
      numa,
      on_boot,
      operating_system,
      protection,
      reboot,
      reboot_after_update,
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
