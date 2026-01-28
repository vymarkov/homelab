# Transmission torrent client deployment
# Shares media PVC with Plex for downloaded content
# Accessible only via Tailscale private network
# All traffic routed through Tailscale exit node for privacy

# Auth key for Tailscale sidecar container
resource "tailscale_tailnet_key" "transmission" {
  reusable      = true
  ephemeral     = true
  preauthorized = true
  tags          = ["tag:k8s"]
  description   = "Transmission Tailscale sidecar"
}

# Persistent Volume Claim for Transmission configuration
resource "kubernetes_persistent_volume_claim_v1" "transmission_config" {
  metadata {
    name      = "transmission-config"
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

# Deploy Transmission using the bjw-s app-template Helm chart
# Uses linuxserver/transmission container image
resource "helm_release" "transmission" {
  name       = "transmission"
  repository = "https://bjw-s-labs.github.io/helm-charts"
  chart      = "app-template"
  version    = "4.6.2"
  namespace  = kubernetes_namespace_v1.plex.metadata[0].name

  values = [yamlencode({
    controllers = {
      transmission = {
        containers = {
          # Tailscale sidecar - routes all pod traffic through exit node
          tailscale = {
            image = {
              repository = "tailscale/tailscale"
              tag        = "v1.80.3"
            }
            env = {
              TS_AUTHKEY     = tailscale_tailnet_key.transmission.key
              TS_EXTRA_ARGS  = "--exit-node=${var.transmission_exit_node}"
              TS_USERSPACE   = "true"
              TS_KUBE_SECRET = ""
              TS_STATE_DIR   = "/var/lib/tailscale"
            }
            securityContext = {
              capabilities = {
                add = ["NET_ADMIN"]
              }
            }
          }
          # Transmission app container
          app = {
            image = {
              repository = "lscr.io/linuxserver/transmission"
              tag        = "latest"
            }
            env = {
              TZ                          = "UTC"
              PUID                        = "1000"
              PGID                        = "1000"
              TRANSMISSION_DOWNLOAD_DIR   = "/media/downloads"
              TRANSMISSION_INCOMPLETE_DIR = "/media/downloads/incomplete"
              TRANSMISSION_WATCH_DIR      = "/media/watch"
            }
            # Wait for Tailscale to be ready before starting
            dependsOn = ["tailscale"]
          }
        }
        pod = {
          # Share network namespace so Transmission uses Tailscale's network
          shareProcessNamespace = true
          affinity = {
            podAffinity = {
              requiredDuringSchedulingIgnoredDuringExecution = [{
                labelSelector = {
                  matchLabels = {
                    "app.kubernetes.io/name" = "plex"
                  }
                }
                topologyKey = "kubernetes.io/hostname"
              }]
            }
          }
        }
      }
    }

    service = {
      app = {
        controller = "transmission"
        ports = {
          http = {
            port = 9091
          }
        }
      }
    }

    persistence = {
      config = {
        existingClaim = kubernetes_persistent_volume_claim_v1.transmission_config.metadata[0].name
        globalMounts = [{
          path = "/config"
        }]
      }
      media = {
        existingClaim = kubernetes_persistent_volume_claim_v1.plex_media.metadata[0].name
        globalMounts = [{
          path = "/media"
        }]
      }
      # Tailscale state directory - ephemeral since we use ephemeral keys
      tailscale-state = {
        type = "emptyDir"
        advancedMounts = {
          transmission = {
            tailscale = [{
              path = "/var/lib/tailscale"
            }]
          }
        }
      }
    }
  })]

  depends_on = [
    kubernetes_persistent_volume_claim_v1.transmission_config,
    helm_release.plex,
    tailscale_tailnet_key.transmission
  ]
}

# Tailscale Ingress to expose Transmission on the private Tailnet
# This creates a machine named "transmission" accessible at https://transmission.<tailnet>.ts.net
resource "kubernetes_ingress_v1" "transmission_tailscale" {
  metadata {
    name      = "transmission"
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
              name = "transmission"
              port {
                number = 9091
              }
            }
          }
        }
      }
    }
  }

  depends_on = [
    helm_release.transmission,
    helm_release.tailscale_operator
  ]
}
