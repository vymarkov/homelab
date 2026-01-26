variable "cloudflare_api_token" {
  description = "Cloudflare API token with Tunnel and DNS permissions"
  type        = string
  sensitive   = true
}

variable "cloudflare_account_id" {
  description = "Cloudflare account ID"
  type        = string
}

variable "cloudflare_zone_id" {
  description = "Cloudflare zone ID for the domain"
  type        = string
}

variable "linkding_hostname" {
  description = "Full hostname for linkding (e.g., linkding.example.com)"
  type        = string
}

variable "tailscale_oauth_client_id" {
  description = "Tailscale OAuth client ID for Terraform provider authentication"
  type        = string
  sensitive   = true
}

variable "tailscale_oauth_client_secret" {
  description = "Tailscale OAuth client secret for Terraform provider authentication"
  type        = string
  sensitive   = true
}

variable "plex_claim_token" {
  description = "Plex claim token from https://plex.tv/claim (valid for 4 minutes)"
  type        = string
  sensitive   = true
  default     = ""
}

variable "plex_media_storage_size" {
  description = "Size of the media PVC"
  type        = string
  default     = "100Gi"
}
