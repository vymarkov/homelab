# Plex public URL surface (ADR-057). Terraform owns the namespace and the Tailscale
# Ingress. The workload (Deployment/Service/PVC) is the Argo app app-plex
# (argocd/apps/plex).

locals {
  plex_namespace = "plex"
  plex_ts_host   = "plex${local.ts_suffix}"
  # app-template names the Service after the Argo Application (forceRename).
  plex_service = "app-plex"
  plex_port    = 32400
}

# Privileged for one reason: host networking, so TVs on the home LAN count as local
# to Plex. Its own namespace (ADR-019), only while Plex is on: not listed for
# Reloader, so it does not follow argocd_enabled alone. Destroying it also
# destroys the config PVC.
resource "kubernetes_namespace_v1" "plex" {
  count = var.argocd_enabled && var.plex_enabled ? 1 : 0

  metadata {
    name = local.plex_namespace
    labels = {
      "pod-security.kubernetes.io/enforce" = "privileged"
      "pod-security.kubernetes.io/audit"   = "privileged"
      "pod-security.kubernetes.io/warn"    = "privileged"
    }
  }
}

# Web UI over the tailnet. PMS treats this path as remote (X-Forwarded-For).
resource "kubernetes_ingress_v1" "plex_tailscale" {
  count = var.argocd_enabled && var.plex_enabled && var.tailscale_operator_enabled ? 1 : 0

  metadata {
    name        = "plex"
    namespace   = kubernetes_namespace_v1.plex[0].metadata[0].name
    annotations = merge(local.tailscale_ingress_annotations, local.homepage_annotations["plex"])
  }

  spec {
    ingress_class_name = "tailscale"

    tls {
      hosts = [local.plex_ts_host]
    }

    rule {
      http {
        path {
          path      = "/"
          path_type = "Prefix"
          backend {
            service {
              name = local.plex_service
              port {
                number = local.plex_port
              }
            }
          }
        }
      }
    }
  }
}
