# Coder workspace namespace + template publish (ADR-008) — Terraform-owned.
# Template publish is gated separately via coder_template_enabled.

locals {
  coder_workspaces_namespace = "coder-workspaces"
}

resource "kubernetes_namespace_v1" "coder_workspaces" {
  count = var.coder_enabled ? 1 : 0

  metadata {
    name = local.coder_workspaces_namespace
  }
}

resource "coderd_template" "kubernetes" {
  count = var.coder_template_enabled && var.coder_enabled ? 1 : 0

  name         = "kubernetes"
  display_name = "Kubernetes"
  description  = "In-cluster workspaces in coder-workspaces (local-path home disk)"

  versions = [{
    directory = "${path.module}/../coder/templates/kubernetes"
    active    = true
    tf_vars = [
      { name = "namespace", value = local.coder_workspaces_namespace },
      { name = "use_kubeconfig", value = "false" },
      { name = "storage_class_name", value = "local-path" },
    ]
  }]

  depends_on = [kubernetes_namespace_v1.coder_workspaces]
}
