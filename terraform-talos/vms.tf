resource "proxmox_virtual_environment_vm" "talos" {
  for_each = local.nodes

  name        = each.key
  tags        = sort(["terraform", "talos", each.value.role])
  description = "Talos ${each.value.role} — managed by terraform-talos"
  node_name   = var.proxmox_node_name
  vm_id       = each.value.vm_id

  on_boot         = true
  stop_on_destroy = true
  machine         = "q35"
  scsi_hardware   = "virtio-scsi-pci"

  agent {
    enabled = true
    timeout = "5m"
  }

  cpu {
    cores = each.value.cores
    type  = "host"
  }

  memory {
    dedicated = each.value.memory_mb
  }

  network_device {
    bridge  = var.proxmox_bridge
    model   = "virtio"
    vlan_id = var.proxmox_vlan_id
  }

  # Empty boot disk; Talos installs here from the ISO on first apply-config.
  disk {
    datastore_id = var.proxmox_disk_datastore
    interface    = "scsi0"
    iothread     = true
    discard      = "on"
    size         = each.value.disk_gb
    file_format  = "raw"
  }

  cdrom {
    file_id   = proxmox_download_file.talos_iso.id
    interface = "ide0"
  }

  boot_order = ["scsi0", "ide0"]

  # nocloud metadata: static IP so the Talos maintenance API is reachable for apply-config.
  # ide2 is reserved for the cloud-init drive (q35 only allows ide0/ide2).
  initialization {
    datastore_id = var.proxmox_disk_datastore
    interface    = "ide2"

    ip_config {
      ipv4 {
        address = "${each.value.ip}/${var.network_cidr_prefix}"
        gateway = var.network_gateway
      }
    }

    dns {
      servers = var.dns_servers
    }
  }

  operating_system {
    type = "l26"
  }

  lifecycle {
    ignore_changes = [
      # ISO is only needed until Talos is installed to disk.
      cdrom,
      initialization,
    ]
  }
}
