# Cursor My Machines self-hosted agents (ADR-010)
# Platform Terraform — nested module, local source

module "cursor_self_hosted_agents" {
  source = "./modules/cursor-self-hosted-agents"

  config = {
    enabled                     = var.cursor_self_hosted_agents_config.enabled
    mode                        = var.cursor_self_hosted_agents_config.mode
    replicas_min                = var.cursor_self_hosted_agents_config.replicas_min
    replicas_max                = var.cursor_self_hosted_agents_config.replicas_max
    image                       = var.cursor_self_hosted_agents_config.image
    workspace_repo_url          = var.cursor_self_hosted_agents_config.workspace_repo_url
    dotfiles_repo_url           = var.cursor_self_hosted_agents_config.dotfiles_repo_url
    pvc                         = var.cursor_self_hosted_agents_config.pvc
    namespace                   = var.cursor_self_hosted_agents_config.namespace
    extra_env                   = var.cursor_self_hosted_agents_config.extra_env
    extra_env_restart_on_change = var.cursor_self_hosted_agents_config.extra_env_restart_on_change
  }

  cursor_api_key  = var.cursor_self_hosted_agents_api_key
  github_pat      = var.cursor_self_hosted_agents_github_pat
  github_username = var.cursor_self_hosted_agents_github_username
  env             = var.env
}

output "cursor_agents_deploy" {
  description = "Whether Cursor agents deploy gate passed"
  value       = module.cursor_self_hosted_agents.deploy
}

output "cursor_agents_enabled_incomplete" {
  description = "Non-blocking signal: Cursor agents enabled but secrets incomplete"
  value       = module.cursor_self_hosted_agents.enabled_incomplete
}

output "cursor_agents_namespace" {
  description = "Cursor agents worker namespace"
  value       = module.cursor_self_hosted_agents.namespace
}

output "cursor_agents_machine_names" {
  description = "Cursor agents My Machines machine names"
  value       = module.cursor_self_hosted_agents.machine_names
}
