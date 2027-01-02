# Cursor My Machines self-hosted agents (ADR-010)
# Nested module — first module under terraform/modules/

# ---------------------------------------------------------------------------
# Root config object (knobs) — mirrors the root variable shape
# ---------------------------------------------------------------------------
variable "config" {
  description = "Cursor self-hosted agents configuration (knobs: mode, fixed replica count, image, namespace, PVC, extra env secrets)"
  type = object({
    enabled            = bool
    mode               = string
    replicas           = number
    image              = string
    workspace_repo_url = string
    dotfiles_repo_url  = string
    pvc = optional(object({
      size          = string
      storage_class = string
    }), null)
    namespace                   = optional(string, "cursor-agents")
    extra_env                   = optional(map(string), {})
    extra_env_restart_on_change = optional(bool, true)
  })
  default = {
    enabled            = false
    mode               = "my_machines"
    replicas           = 1
    image              = "ghcr.io/vymarkov/homelab/devcontainer:master"
    workspace_repo_url = "" # required when enabled; no default
    dotfiles_repo_url  = "" # empty = skip dotfiles
    pvc = {
      size          = "50Gi"
      storage_class = "local-path"
    }
    namespace = "cursor-agents"
  }

  validation {
    condition     = var.config.mode == "my_machines"
    error_message = "v1 only supports mode = \"my_machines\"."
  }

  validation {
    condition     = !var.config.enabled || length(trimspace(var.config.workspace_repo_url)) > 0
    error_message = "workspace_repo_url is required when config.enabled is true."
  }
}

# ---------------------------------------------------------------------------
# Sensitive inputs — passed separately from the knobs object
# ---------------------------------------------------------------------------
variable "cursor_api_key" {
  description = "Personal Cursor API key for My Machines worker authentication"
  type        = string
  sensitive   = true
  default     = ""
}

variable "github_pat" {
  description = "GitHub PAT for private git clone (k8s-homelab + dotfiles) and GHCR pull; needs Contents + read:packages"
  type        = string
  sensitive   = true
  default     = ""
}

variable "github_username" {
  description = "GitHub username for GHCR docker login (with github_pat)"
  type        = string
  default     = ""
}

# ---------------------------------------------------------------------------
# env — environment identifier (prod, sandbox, etc.)
# ---------------------------------------------------------------------------
variable "env" {
  description = "Environment identifier. Used in the StatefulSet and pod name (cursor-agent-<env>-<ordinal>). Must be a non-empty DNS label."
  type        = string

  validation {
    condition     = var.env != "" && can(regex("^[a-z0-9]([a-z0-9-]*[a-z0-9])?$", var.env))
    error_message = "var.env must be a non-empty DNS label: lowercase letters, digits, hyphens; start/end with a letter or digit."
  }
}



variable "resource_policy_binding" {
  description = "Create the ADR-060 binding for the agent Pods. Turn on only after their requests and limits are verified."
  type        = bool
  default     = false
}
