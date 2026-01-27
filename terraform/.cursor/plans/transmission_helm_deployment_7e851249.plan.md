---
name: Transmission Helm Deployment
overview: Deploy Transmission torrent client as a Helm release using Terraform, configured to share the existing Plex media PVC with node affinity to ensure both pods run on the same node.
todos:
  - id: create-tf-file
    content: Create transmission.tf with namespace reference, config PVC, Helm release, and Tailscale ingress
    status: completed
  - id: add-variables
    content: Add optional variables to variables.tf for download directory customization
    status: completed
  - id: test-apply
    content: Run terraform plan and apply to deploy Transmission
    status: in_progress
---

# Transmission Torrent Client Deployment

## Overview

Deploy Transmission torrent client in the `plex` namespace, sharing the existing `plex-media` PVC. Since the PVC uses `ReadWriteOnce`, we'll use pod affinity to ensure Transmission schedules on the same node as Plex.

## Architecture

```mermaid
flowchart LR
    subgraph plex_ns [plex namespace]
        Transmission[Transmission Pod]
        Plex[Plex Pod]
        MediaPVC[(plex-media PVC)]
        ConfigPVC[(transmission-config PVC)]
    end
    
    Transmission -->|/media/downloads| MediaPVC
    Plex -->|/media| MediaPVC
    Transmission -->|/config| ConfigPVC
    
    Tailscale[Tailscale Ingress] --> Transmission
```

## Implementation

### 1. Create Transmission Configuration PVC

Add a new PVC for Transmission's configuration data in [plex.tf](plex.tf) (or create a new `transmission.tf` file):

```hcl
resource "kubernetes_persistent_volume_claim_v1" "transmission_config" {
  metadata {
    name      = "transmission-config"
    namespace = kubernetes_namespace_v1.plex.metadata[0].name
  }
  wait_until_bound = false
  spec {
    access_modes = ["ReadWriteOnce"]
    resources {
      requests = {
        storage = "1Gi"
      }
    }
  }
}
```

### 2. Deploy Transmission Helm Release

Use the [gabe565/transmission](https://github.com/gabe565/charts/tree/main/charts/transmission) Helm chart (same repository as Plex):

```hcl
resource "helm_release" "transmission" {
  name       = "transmission"
  repository = "https://charts.gabe565.com"
  chart      = "transmission"
  namespace  = kubernetes_namespace_v1.plex.metadata[0].name

  set = [
    # Timezone
    { name = "env.TZ", value = "UTC" },
    
    # Config persistence
    { name = "persistence.config.enabled", value = "true" },
    { name = "persistence.config.existingClaim", value = "transmission-config" },
    
    # Media persistence - use existing Plex media PVC
    { name = "persistence.downloads.enabled", value = "true" },
    { name = "persistence.downloads.existingClaim", value = "plex-media" },
    { name = "persistence.downloads.mountPath", value = "/media" },
    
    # Service configuration
    { name = "service.main.type", value = "ClusterIP" },
    
    # Pod affinity - schedule on same node as Plex
    { name = "affinity.podAffinity.requiredDuringSchedulingIgnoredDuringExecution[0].labelSelector.matchLabels.app\\.kubernetes\\.io/name", value = "plex" },
    { name = "affinity.podAffinity.requiredDuringSchedulingIgnoredDuringExecution[0].topologyKey", value = "kubernetes.io/hostname" },
  ]
}
```

### 3. Add Tailscale Ingress for Private Access

Expose Transmission via Tailscale (accessible at `https://transmission.<tailnet>.ts.net`):

```hcl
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
              port { number = 9091 }
            }
          }
        }
      }
    }
  }
  depends_on = [helm_release.transmission, helm_release.tailscale_operator]
}
```

### 4. Optional Variables

Add to [variables.tf](variables.tf) for customization:

```hcl
variable "transmission_download_dir" {
  description = "Download directory within media mount"
  type        = string
  default     = "/media/downloads"
}
```

## File Organization

Two options:

- **Option A**: Add all resources to existing [plex.tf](plex.tf) since they share infrastructure
- **Option B**: Create new `transmission.tf` file for cleaner separation (recommended)

## Key Considerations

- **Pod Affinity**: Required because `plex-media` is RWO; ensures both pods run on the same node
- **Download Directory**: Transmission will download to `/media/downloads` by default, which Plex can access at the same path
- **Port 9091**: Transmission's web UI port (standard)
- **Peer Ports**: If you need external torrent peer connections, additional configuration for ports 51413 (TCP/UDP) may be needed later