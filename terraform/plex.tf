# Plex Media Server deployment with Tailscale-only access
# No public internet exposure - accessible only via Tailscale private network

resource "kubernetes_namespace_v1" "plex" {
  metadata {
    name = "plex"
  }
}

# Persistent Volume Claim for Plex configuration/database
resource "kubernetes_persistent_volume_claim_v1" "plex_config" {
  metadata {
    name      = "plex-config"
    namespace = kubernetes_namespace_v1.plex.metadata[0].name
  }

  # Don't wait for binding - local-path uses WaitForFirstConsumer
  wait_until_bound = false

  spec {
    access_modes = ["ReadWriteOnce"]
    resources {
      requests = {
        storage = "10Gi"
      }
    }
  }
}

# Persistent Volume Claim for media files
resource "kubernetes_persistent_volume_claim_v1" "plex_media" {
  metadata {
    name      = "plex-media"
    namespace = kubernetes_namespace_v1.plex.metadata[0].name
  }

  # Don't wait for binding - local-path uses WaitForFirstConsumer
  wait_until_bound = false

  spec {
    access_modes = ["ReadWriteOnce"]
    resources {
      requests = {
        storage = var.plex_media_storage_size
      }
    }
  }
}

# Deploy Plex using the gabe565 Helm chart
resource "helm_release" "plex" {
  name       = "plex"
  repository = "https://charts.gabe565.com"
  chart      = "plex"
  namespace  = kubernetes_namespace_v1.plex.metadata[0].name

  # Configuration values
  set = [
    # Timezone
    {
      name  = "env.TZ"
      value = "UTC"
    },
    # Use existing PVCs for persistence
    {
      name  = "persistence.config.enabled"
      value = "true"
    },
    {
      name  = "persistence.config.existingClaim"
      value = kubernetes_persistent_volume_claim_v1.plex_config.metadata[0].name
    },
    {
      name  = "persistence.media.enabled"
      value = "true"
    },
    {
      name  = "persistence.media.existingClaim"
      value = kubernetes_persistent_volume_claim_v1.plex_media.metadata[0].name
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
  metadata {
    name      = "plex"
    namespace = kubernetes_namespace_v1.plex.metadata[0].name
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

  depends_on = [
    helm_release.plex,
    helm_release.tailscale_operator
  ]
}
