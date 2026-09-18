output "cluster_name" {
  description = "Talos cluster name"
  value       = var.cluster_name
}

output "cluster_endpoint" {
  description = "Kubernetes API endpoint"
  value       = local.cluster_endpoint
}

output "controlplane_ips" {
  description = "Control-plane node IPs"
  value       = local.controlplane_ips
}

output "worker_ips" {
  description = "Worker node IPs"
  value       = local.worker_ips
}

output "talos_iso_id" {
  description = "Proxmox file id for the downloaded Talos ISO"
  value       = proxmox_download_file.talos_iso.id
}

output "talos_schematic_id" {
  description = "Image Factory schematic ID used for this cluster"
  value       = var.talos_schematic_id
}

output "kubeconfig_path" {
  description = "Path to the written kubeconfig (gitignored)"
  value       = var.write_kubeconfig_path
}

output "talosconfig_path" {
  description = "Path to the written talosconfig (gitignored)"
  value       = var.write_talosconfig_path
}

output "kubeconfig" {
  description = "Raw kubeconfig (sensitive)"
  value       = talos_cluster_kubeconfig.this.kubeconfig_raw
  sensitive   = true
}

output "talosconfig" {
  description = "Raw talosconfig (sensitive)"
  value       = data.talos_client_configuration.this.talos_config
  sensitive   = true
}
