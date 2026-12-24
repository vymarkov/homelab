# Jellyfin public URL surface (ADR-056). Terraform owns the namespace and the
# Tailscale Ingress. The workload (Deployment/Service/PVC) and the Pocket ID
# group and client CRs are the Argo app app-jellyfin (argocd/apps/jellyfin).

locals {
  jellyfin_namespace = "jellyfin"
  jellyfin_ts_host   = "jellyfin${local.ts_suffix}"
  # app-template names the Service after the Argo Application (forceRename).
  jellyfin_service = "app-jellyfin"
  jellyfin_port    = 8096
}

# Present whenever Argo is, not only when jellyfin_enabled: the shared Reloader
# values list this namespace, and a listed namespace that does not exist fails
# the platform-reloader sync (scripts/check-reloader-namespaces.sh).
resource "kubernetes_namespace_v1" "jellyfin" {
  count = var.argocd_enabled ? 1 : 0

  metadata {
    name = local.jellyfin_namespace
  }
}

resource "kubernetes_ingress_v1" "jellyfin_tailscale" {
  count = var.argocd_enabled && var.jellyfin_enabled && var.tailscale_operator_enabled ? 1 : 0

  metadata {
    name        = "jellyfin"
    namespace   = kubernetes_namespace_v1.jellyfin[0].metadata[0].name
    annotations = merge(local.tailscale_ingress_annotations, local.homepage_annotations["jellyfin"])
  }

  spec {
    ingress_class_name = "tailscale"

    tls {
      hosts = [local.jellyfin_ts_host]
    }

    rule {
      http {
        path {
          path      = "/"
          path_type = "Prefix"
          backend {
            service {
              name = local.jellyfin_service
              port {
                number = local.jellyfin_port
              }
            }
          }
        }
      }
    }
  }
}
