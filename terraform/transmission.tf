# Transmission torrent client deployment
# Shares media namespace with Plex for downloaded content
# Accessible only via Tailscale private network
# All traffic routed through Tailscale exit node for privacy

# Auth key for Tailscale sidecar container
resource "tailscale_tailnet_key" "transmission" {
  count = var.transmission_enabled ? 1 : 0

  reusable      = true
  ephemeral     = true
  preauthorized = true
  tags          = ["tag:k8s"]
  description   = "Transmission Tailscale sidecar"
}

# Deploy Transmission using the bjw-s app-template Helm chart
# Uses linuxserver/transmission container image
resource "helm_release" "transmission" {
  count = var.transmission_enabled ? 1 : 0

  name             = "transmission"
  repository       = "https://bjw-s-labs.github.io/helm-charts"
  chart            = "app-template"
  version          = "4.6.2"
  namespace        = "media"
  create_namespace = true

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
              TS_AUTHKEY     = tailscale_tailnet_key.transmission[0].key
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
          # Schedule on Longhorn nodes for PVC access
          nodeSelector = {
            "node.longhorn.io/create-default-disk" = "true"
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
      # Config volume - Helm managed PVC
      config = {
        enabled    = true
        type       = "persistentVolumeClaim"
        accessMode = "ReadWriteOnce"
        size       = "10Gi"
        globalMounts = [{
          path = "/config"
        }]
      }
      # Media volume - Helm managed PVC
      media = {
        enabled    = true
        type       = "persistentVolumeClaim"
        accessMode = "ReadWriteOnce"
        size       = var.plex_media_storage_size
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
    tailscale_tailnet_key.transmission
  ]
}

# Tailscale Ingress to expose Transmission on the private Tailnet
# This creates a machine named "transmission" accessible at https://transmission.<tailnet>.ts.net
resource "kubernetes_ingress_v1" "transmission_tailscale" {
  count = var.transmission_enabled ? 1 : 0

  metadata {
    name        = "transmission"
    namespace   = "media"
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

  depends_on = [helm_release.transmission]
}
