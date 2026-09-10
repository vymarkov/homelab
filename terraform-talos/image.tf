# Image Factory nocloud ISO (not .raw.xz): bpg/proxmox download_file cannot decompress xz.
# ISO + empty disk + talos apply-config is the supported Proxmox path for this provider.

resource "proxmox_download_file" "talos_iso" {
  content_type        = "iso"
  datastore_id        = var.proxmox_iso_datastore
  node_name           = var.proxmox_node_name
  url                 = data.talos_image_factory_urls.this.urls.iso
  file_name           = "talos-${var.talos_version}-${substr(var.talos_schematic_id, 0, 8)}-nocloud-amd64.iso"
  overwrite           = false
  overwrite_unmanaged = true
  upload_timeout      = 1800
}
