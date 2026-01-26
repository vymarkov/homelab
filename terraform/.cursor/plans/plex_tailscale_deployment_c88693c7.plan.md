---
name: Plex Tailscale Deployment
overview: Deploy Plex Media Server as a Helm release with persistent storage, exposed only via Tailscale for private network access (no public internet exposure).
todos:
  - id: add-variables
    content: Add plex_claim_token and plex_media_storage_size to variables.tf
    status: completed
  - id: create-plex-tf
    content: Create plex.tf with namespace, PVCs, Helm release, and Tailscale Ingress
    status: completed
  - id: update-tfvars
    content: Add plex_claim_token to terraform.tfvars (user provides value)
    status: completed
---

# Deploy Plex Server with Tailscale Access

## Architecture

```mermaid
flowchart LR
    subgraph Tailnet [Tailscale Private Network]
        Client[Your Devices]
    end
    
    subgraph K8s [Kubernetes Cluster]
        TSOperator[Tailscale Operator]
        TSIngress[Tailscale Ingress]
        PlexSvc[Plex Service]
        PlexPod[Plex Pod]
        ConfigPVC[Config PVC]
        MediaPVC[Media PVC]
    end
    
    Client -->|Private Access| TSIngress
    TSIngress --> PlexSvc
    PlexSvc --> PlexPod
    PlexPod --> ConfigPVC
    PlexPod --> MediaPVC
    TSOperator -.->|Manages| TSIngress
```

## Implementation Steps

### 1. Add Plex Variables

Add to [variables.tf](variables.tf):

```hcl
variable "plex_claim_token" {
  description = "Plex claim token from https://plex.tv/claim (valid for 3 minutes)"
  type        = string
  sensitive   = true
  default     = ""
}

variable "plex_media_storage_size" {
  description = "Size of the media PVC"
  type        = string
  default     = "100Gi"
}
```

### 2. Create Plex Terraform File

Create new file `plex.tf` with:

- **Kubernetes Namespace** - `plex` namespace for isolation
- **Config PVC** - Persistent storage for Plex configuration/database
- **Media PVC** - Persistent storage for media files  
- **Helm Release** - Deploy Plex using the `gabe565/plex` chart (actively maintained)
- **Tailscale Ingress** - Expose Plex on your Tailnet at `plex.<tailnet-name>.ts.net`

Key Helm values to configure:

- `env.TZ` - Timezone
- `env.PLEX_CLAIM` - Claim token for account linking
- `persistence.config` - Mount config PVC
- `persistence.media` - Mount media PVC
- `service.main.port` - Plex web UI on port 32400

### 3. Tailscale Ingress Resource

The Tailscale Operator (already deployed in [tailscale.tf](tailscale.tf)) supports exposing services via a Kubernetes `Ingress` resource with the `tailscale` ingress class:

```hcl
resource "kubernetes_ingress_v1" "plex" {
  metadata {
    name      = "plex"
    namespace = "plex"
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
              port { number = 32400 }
            }
          }
        }
      }
    }
  }
}
```

This creates a Tailscale machine named `plex` on your Tailnet, accessible at `https://plex.<tailnet>.ts.net`.

### 4. Update ACL (Optional Enhancement)

If you want to restrict Plex access to specific users/devices, update the ACL in [tailscale.tf](tailscale.tf) to add a `tag:plex` and access rules. For now, the existing `"*"` grant allows all Tailnet members access.

## Files to Create/Modify

| File | Action |

|------|--------|

| `plex.tf` | **Create** - Main Plex deployment |

| `variables.tf` | **Modify** - Add plex_claim_token and storage variables |

| `terraform.tfvars` | **Modify** - Add plex_claim_token value |

## Post-Deployment

1. Get your Plex claim token from https://plex.tv/claim (valid 4 min)
2. Run `terraform apply`
3. Access Plex at `https://plex.<your-tailnet>.ts.net` from any Tailscale-connected device
4. Complete initial Plex setup in the web UI

## Notes

- The claim token is only needed for initial setup; it can be removed after Plex is linked to your account
- Media files must be copied to the media PVC after deployment (via kubectl cp, or mount the PVC to a pod with access to your media source)
- No LoadBalancer or public ingress is created, ensuring Plex is only accessible via Tailscale