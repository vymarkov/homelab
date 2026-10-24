# Coder workspace namespace (ADR-008) — Terraform-owned.
# coderd_template stays commented out: the Coder API must be Healthy before
# a template can be published, and this root cannot wait for that.
# Push templates with the Coder CLI for now. Terragrunt (a later apply that
# runs only after platform-coder is Healthy) is the likely way to turn
# coderd_template back on. See ADR-008, which still wants coderd_template
# as the source of truth once that ordering exists.

locals {
  coder_workspaces_namespace = "coder-workspaces"
}

resource "kubernetes_namespace_v1" "coder_workspaces" {
  count = var.coder_enabled ? 1 : 0

  metadata {
    name = local.coder_workspaces_namespace
    # ADR-009: privileged DinD sidecar requires PSA privileged (baseline blocks it).
    labels = {
      "pod-security.kubernetes.io/enforce" = "privileged"
      "pod-security.kubernetes.io/audit"   = "privileged"
      "pod-security.kubernetes.io/warn"    = "privileged"
    }
  }
}

# resource "coderd_template" "kubernetes" {
#   count = var.coder_template_enabled && var.coder_enabled ? 1 : 0
#
#   name         = "kubernetes"
#   display_name = "Kubernetes"
#   description  = "In-cluster workspaces in coder-workspaces (local-path home disk)"
#
#   versions = [{
#     directory = "${path.module}/../coder/templates/kubernetes"
#     active    = true
#     tf_vars = [
#       { name = "namespace", value = local.coder_workspaces_namespace },
#       { name = "use_kubeconfig", value = "false" },
#       { name = "storage_class_name", value = "local-path" },
#     ]
#   }]
#
#   depends_on = [kubernetes_namespace_v1.coder_workspaces]
# }
