# Cursor My Machines self-hosted agents (ADR-010)
# Outputs

output "deploy" {
  description = "Whether the deploy gate passed (enabled + all secrets set)"
  value       = local.deploy
}

output "enabled_incomplete" {
  description = "Non-blocking signal: enabled is true but deploy gate is incomplete"
  value       = var.config.mode == "my_machines" && !local.deploy && var.config.enabled
}

output "namespace" {
  description = "Worker namespace name"
  value       = local.deploy ? kubernetes_namespace_v1.cursor_agents[0].metadata[0].name : null
}

output "machine_names" {
  description = "List of My Machines machine names (homelab-<sts>-<ordinal>)"
  value       = local.deploy ? [for i in range(var.config.replicas) : "homelab-${local.sts_name}-${i}"] : []
}

output "replicas" {
  description = "Replica count set on the worker StatefulSet (0 when the deploy gate is closed)"
  value       = local.deploy ? tonumber(kubernetes_stateful_set_v1.cursor_agent[0].spec[0].replicas) : 0
}

output "worker_env_names" {
  description = "Names of the env vars set on the worker container (values omitted: some are secrets)"
  sensitive   = true
  value       = local.deploy ? [for e in kubernetes_stateful_set_v1.cursor_agent[0].spec[0].template[0].spec[0].container[0].env : e.name] : []
}

output "resource_policy_binding" {
  description = "ADR-060 binding match rules for the agent Pods, or null when off"
  value       = local.deploy && var.resource_policy_binding ? local.resource_policy_binding.spec.matchResources : null
}
