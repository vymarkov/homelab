# ---------------------------------------------------------------------------
# Proxmox connection
# ---------------------------------------------------------------------------

variable "proxmox_endpoint" {
  description = "Proxmox VE API endpoint (e.g. https://192.168.8.101:8006)"
  type        = string
}

variable "proxmox_api_token" {
  description = "Proxmox API token in the form USER@REALM!TOKENID=SECRET (compose from PMX_TOKEN_ID + PMX_TOKEN)"
  type        = string
  sensitive   = true
}

variable "proxmox_insecure" {
  description = "Skip TLS verification for the Proxmox API (lab self-signed certs)"
  type        = bool
  default     = true
}

variable "proxmox_ssh_username" {
  description = "SSH username on the Proxmox host (used by bpg/proxmox for disk import helpers)"
  type        = string
  default     = "root"
}

variable "proxmox_ssh_agent" {
  description = "Use ssh-agent for Proxmox SSH (required for some disk operations)"
  type        = bool
  default     = true
}

# ---------------------------------------------------------------------------
# Proxmox placement
# ---------------------------------------------------------------------------

variable "proxmox_node_name" {
  description = "Proxmox node name that will host the Talos VMs"
  type        = string
}

variable "proxmox_iso_datastore" {
  description = "Datastore that accepts ISO content (often local)"
  type        = string
  default     = "local"
}

variable "proxmox_disk_datastore" {
  description = "Datastore for VM disks (often local-lvm)"
  type        = string
  default     = "local-lvm"
}

variable "proxmox_bridge" {
  description = "Linux bridge for Talos VM NICs"
  type        = string
  default     = "vmbr0"
}

variable "proxmox_vlan_id" {
  description = "Optional VLAN tag for VM NICs (null = untagged)"
  type        = number
  default     = null
}

# ---------------------------------------------------------------------------
# Network
# ---------------------------------------------------------------------------

variable "network_cidr_prefix" {
  description = "IPv4 prefix length for node addresses (e.g. 24 for /24)"
  type        = number
  default     = 24
}

variable "network_gateway" {
  description = "Default IPv4 gateway for Talos nodes"
  type        = string
}

variable "dns_servers" {
  description = "DNS servers pushed into Talos machine config"
  type        = list(string)
  default     = ["1.1.1.1", "8.8.8.8"]
}

# ---------------------------------------------------------------------------
# Cluster / Talos
# ---------------------------------------------------------------------------

variable "cluster_name" {
  description = "Talos / Kubernetes cluster name"
  type        = string
  default     = "homelab-talos"
}

variable "talos_version" {
  description = "Talos Linux version without leading v (e.g. 1.14.0)"
  type        = string
  default     = "1.14.0"
}

variable "talos_schematic_id" {
  description = "Image Factory schematic ID (must include qemu-guest-agent for Proxmox)"
  type        = string
  # siderolabs/qemu-guest-agent only — content-addressable ID from factory.talos.dev
  default = "ce4c980550dd2ab1b17bbf2b08801c7eb59418eafe8f279833297925d67c7515"
}

variable "kubernetes_version" {
  description = "Optional Kubernetes version pin (empty = Talos default for the chosen talos_version)"
  type        = string
  default     = ""
}

variable "talos_install_disk" {
  description = "Install disk path inside the guest (scsi0 on Proxmox is typically /dev/sda)"
  type        = string
  default     = "/dev/sda"
}

variable "talos_config_delay" {
  description = "How long to wait after VMs start before applying Talos config (maintenance API readiness)"
  type        = string
  default     = "90s"
}

# ---------------------------------------------------------------------------
# Nodes — 1 control plane + 3 workers
# ---------------------------------------------------------------------------

variable "controlplane_nodes" {
  description = "Map of control-plane VMs keyed by hostname"
  type = map(object({
    vm_id     = number
    ip        = string
    cores     = optional(number, 4)
    memory_mb = optional(number, 8192)
    disk_gb   = optional(number, 40)
  }))

  validation {
    condition     = length(var.controlplane_nodes) >= 1
    error_message = "At least one control-plane node is required."
  }
}

variable "worker_nodes" {
  description = "Map of worker VMs keyed by hostname"
  type = map(object({
    vm_id     = number
    ip        = string
    cores     = optional(number, 4)
    memory_mb = optional(number, 8192)
    disk_gb   = optional(number, 40)
  }))

  validation {
    condition     = length(var.worker_nodes) >= 1
    error_message = "At least one worker node is required for the planned topology."
  }
}

variable "write_kubeconfig_path" {
  description = "Path (relative to terraform-talos/) for the generated kubeconfig file"
  type        = string
  default     = "../kubeconfig-talos"
}

variable "write_talosconfig_path" {
  description = "Path (relative to terraform-talos/) for the generated talosconfig file"
  type        = string
  default     = "../talosconfig"
}
