# Test-only root for `terraform test`. The module cannot be the test root
# itself: local.deploy depends on sensitive inputs, so its outputs are
# sensitive and Terraform rejects them as unmarked root outputs.

variable "config" {
  type = any
}

variable "env" {
  type = string
}

variable "cursor_api_key" {
  type      = string
  sensitive = true
}

variable "github_pat" {
  type      = string
  sensitive = true
}

variable "github_username" {
  type = string
}

variable "resource_policy_binding" {
  type    = bool
  default = false
}

module "agents" {
  source = "../.."

  config          = var.config
  env             = var.env
  cursor_api_key  = var.cursor_api_key
  github_pat      = var.github_pat
  github_username = var.github_username

  resource_policy_binding = var.resource_policy_binding
}

output "deploy" {
  value = nonsensitive(module.agents.deploy)
}

output "machine_names" {
  value = nonsensitive(module.agents.machine_names)
}

output "replicas" {
  value = nonsensitive(module.agents.replicas)
}

output "worker_env_names" {
  value = nonsensitive(module.agents.worker_env_names)
}

output "resource_policy_binding" {
  value = nonsensitive(module.agents.resource_policy_binding)
}
