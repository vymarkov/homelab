# Plex Media Server deployment with Tailscale-only access
# No public internet exposure - accessible only via Tailscale private network

# Deploy Plex using the gabe565 Helm chart
resource "helm_release" "plex" {
  count = var.plex_enabled ? 1 : 0

  name             = "plex"
  repository       = "https://charts.gabe565.com"
  chart            = "plex"
  namespace        = "plex"
  create_namespace = true

  # Configuration values
  set = [
    # Timezone
    {
      name  = "env.TZ"
      value = "UTC"
    },
    # Persistence - let Helm manage the PVCs
    {
      name  = "persistence.config.enabled"
      value = "true"
    },
    {
      name  = "persistence.config.size"
      value = "10Gi"
    },
    {
      name  = "persistence.media.enabled"
      value = "true"
    },
    {
      name  = "persistence.media.size"
      value = var.plex_media_storage_size
    },
    {
      name  = "persistence.media.mountPath"
      value = "/media"
    },
    # Service configuration - ClusterIP since we're using Tailscale Ingress
    {
      name  = "service.main.type"
      value = "ClusterIP"
    },
    {
      name  = "service.main.ports.http.port"
      value = "32400"
    },
    # Schedule on Longhorn nodes for PVC access
    {
      name  = "nodeSelector.node\\.longhorn\\.io/create-default-disk"
      value = "true"
    }
  ]

  # Plex claim token for linking to account (only needed on first run)
  set_sensitive = var.plex_claim_token != "" ? [
    {
      name  = "env.PLEX_CLAIM"
      value = var.plex_claim_token
    }
  ] : []
}

# Tailscale Ingress to expose Plex on the private Tailnet
# This creates a machine named "plex" accessible at https://plex.<tailnet>.ts.net
resource "kubernetes_ingress_v1" "plex_tailscale" {
  count = var.plex_enabled ? 1 : 0

  metadata {
    name        = "plex"
    namespace   = "plex"
    annotations = local.tailscale_ingress_annotations
  }

  spec {
    ingress_class_name = "tailscale"

    rule {
      http {
        path {
          path      = "/"
          path_type = "Prefix"
          backend {
            service {
              name = "plex"
              port {
                number = 32400
              }
            }
          }
        }
      }
    }
  }

  depends_on = [helm_release.plex]
}
