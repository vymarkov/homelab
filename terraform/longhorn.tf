# Longhorn distributed storage deployment
# Provides replicated block storage for the k3s cluster
# UI accessible via Tailscale private network

resource "helm_release" "longhorn" {
  name             = "longhorn"
  repository       = "https://charts.longhorn.io"
  chart            = "longhorn"
  namespace        = "longhorn-system"
  create_namespace = true

  set = [
    # Replica settings
    {
      name  = "persistence.defaultClassReplicaCount"
      value = "3"
    },
    # Set as default storage class
    {
      name  = "persistence.defaultClass"
      value = "true"
    },
    # Default filesystem type
    {
      name  = "persistence.defaultFsType"
      value = "ext4"
    },
    # UI service type
    {
      name  = "service.ui.type"
      value = "ClusterIP"
    },

    # Exclude NixOS nodes - Longhorn has PATH compatibility issues with NixOS
    # Label non-NixOS nodes with: kubectl label node <node-name> longhorn.io/node=true
    {
      name  = "longhornManager.nodeSelector.longhorn\\.io/node"
      value = "true"
      type  = "string"
    },
    {
      name  = "longhornDriver.nodeSelector.longhorn\\.io/node"
      value = "true"
      type  = "string"
    },
    {
      name  = "longhornUI.nodeSelector.longhorn\\.io/node"
      value = "true"
      type  = "string"
    },
    # System managed components (instance manager, engine, replica)
    {
      name  = "defaultSettings.systemManagedComponentsNodeSelector"
      value = "longhorn.io/node:true"
    },
    # Only create replicas on labeled nodes
    {
      name  = "defaultSettings.createDefaultDiskLabeledNodes"
      value = "true"
      type  = "string"
    }
  ]
}

# Tailscale Ingress for Longhorn UI
resource "kubernetes_ingress_v1" "longhorn_tailscale" {
  metadata {
    name      = "longhorn"
    namespace = "longhorn-system"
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
              name = "longhorn-frontend"
              port {
                number = 80
              }
            }
          }
        }
      }
    }
  }

  depends_on = [
    helm_release.longhorn,
    helm_release.tailscale_operator
  ]
}
