provider "proxmox" {
  endpoint  = var.proxmox_endpoint
  api_token = var.proxmox_api_token
  insecure  = var.proxmox_insecure
  # API-only: no ssh {} block. Disk add uses the Proxmox API (same as terraform-talos).
}

provider "truenas" {
  url                  = var.truenas_url
  api_key              = var.truenas_api_key
  username             = var.truenas_username
  insecure_skip_verify = var.truenas_insecure
  read_only            = var.truenas_read_only
  destroy_protection   = var.truenas_destroy_protection
  request_timeout      = var.truenas_request_timeout
}
