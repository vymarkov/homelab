variable "env" {
  description = "Deployment environment; suffixes Tailscale MagicDNS names when not prod"
  type        = string
  default     = "sandbox"
}

variable "onepassword_vault" {
  description = "Name of the dedicated 1Password vault (create this vault; do not use a personal vault)"
  type        = string
  default     = "k8s-homelab-example"
}

variable "onepassword_item" {
  description = "Title of the 1Password item that holds module inputs as labeled fields"
  type        = string
  default     = "terraform"
}
