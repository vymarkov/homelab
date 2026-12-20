# ADR-019: shared namespaces. Always on. Never add count or for_each here,
# so no per-app flag can delete them. Only a full destroy removes them.
# App resources use kubernetes_namespace_v1.platform_*.metadata[0].name, not
# the locals (no dependency); review rejects the literal names and
# local.platform_*_namespace outside this file.
#
# depends_on sets the destroy order: both namespaces, and everything in them,
# are deleted before these operators, which live in their own namespaces
# (argocd, sops, tailscale-system). The operators are still running to clear
# finalizers on objects they serve (the Tailscale operator puts one on its
# Ingresses), so a namespace does not hang in Terminating. Argo-managed
# operators (CNPG) are covered by helm_release.argocd.
# Operators never run in a shared namespace (ADR-019 §1): their release would
# reference these namespaces while they depend on it (a cycle), and they would
# be deleted together with their CRs. A new Terraform-managed operator gets its
# own <operator>-system namespace and goes in depends_on if its CRs live here.

locals {
  platform_apps_namespace   = "platform-apps"
  platform_system_namespace = "platform-system"
}

resource "kubernetes_namespace_v1" "platform_apps" {
  metadata {
    name = local.platform_apps_namespace
  }

  depends_on = [
    helm_release.argocd,
    helm_release.sops_secrets_operator,
    helm_release.external_secrets,
    helm_release.eso_sops_provider,
    helm_release.tailscale_operator,
  ]
}

resource "kubernetes_namespace_v1" "platform_system" {
  metadata {
    name = local.platform_system_namespace
  }

  depends_on = [
    helm_release.argocd,
    helm_release.sops_secrets_operator,
    helm_release.external_secrets,
    helm_release.eso_sops_provider,
    helm_release.tailscale_operator,
  ]
}

output "platform_system_namespace" {
  description = "Shared platform-system namespace (ADR-019). examples/complete Mailpit uses this so it depends on the namespace existing."
  value       = kubernetes_namespace_v1.platform_system.metadata[0].name
}
