# ADR-019: shared namespaces. Always on. Never add count or for_each here,
# so no per-app flag can delete them. Only a full destroy removes them.
# App resources use kubernetes_namespace_v1.platform_*.metadata[0].name;
# scripts/check-platform-namespaces.sh fails on the literal names elsewhere.
#
# depends_on sets the destroy order: both namespaces, and everything in them,
# are deleted before these operators. The operators are still running to clear
# finalizers on objects they serve (the Tailscale operator puts one on its
# Ingresses), so a namespace does not hang in Terminating. Add any
# Terraform-managed operator whose CRs live in a shared namespace.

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
    helm_release.tailscale_operator,
  ]
}
