locals {
  talos_version_tag = "v${var.talos_version}"

  controlplane_ips = [for _, n in var.controlplane_nodes : n.ip]
  worker_ips       = [for _, n in var.worker_nodes : n.ip]
  all_node_ips     = concat(local.controlplane_ips, local.worker_ips)

  # Single CP in v1 — API endpoint is the first control-plane IP.
  first_controlplane_ip = local.controlplane_ips[0]
  cluster_endpoint      = "https://${local.first_controlplane_ip}:6443"

  install_image = data.talos_image_factory_urls.this.urls.installer

  nodes = merge(
    {
      for name, node in var.controlplane_nodes : name => {
        role      = "controlplane"
        vm_id     = node.vm_id
        ip        = node.ip
        cores     = node.cores
        memory_mb = node.memory_mb
        disk_gb   = node.disk_gb
      }
    },
    {
      for name, node in var.worker_nodes : name => {
        role      = "worker"
        vm_id     = node.vm_id
        ip        = node.ip
        cores     = node.cores
        memory_mb = node.memory_mb
        disk_gb   = node.disk_gb
      }
    }
  )
}

data "talos_image_factory_urls" "this" {
  talos_version = local.talos_version_tag
  schematic_id  = var.talos_schematic_id
  platform      = "nocloud"
  architecture  = "amd64"
}
