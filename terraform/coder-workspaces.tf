# Coder workspace namespace (ADR-008) — Terraform-owned.
# Template publish (coderd_template) is gated separately via coder_template_enabled.

locals {
  coder_workspaces_namespace = "coder-workspaces"
}

resource "kubernetes_namespace_v1" "coder_workspaces" {
  count = var.coder_enabled ? 1 : 0

  metadata {
    name = local.coder_workspaces_namespace
  }
}
