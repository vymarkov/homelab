---
name: Longhorn Helm Deployment
overview: Deploy Longhorn distributed storage system to the k3s cluster using Terraform Helm release, with UI access via Tailscale Ingress.
todos:
  - id: create-longhorn-tf
    content: Create longhorn.tf with namespace, helm_release, and Tailscale ingress resources
    status: completed
  - id: update-todo
    content: Mark the Longhorn TODO item as complete in TODO.md
    status: completed
---

# Longhorn Helm Deployment via Terraform

## Overview

Deploy Longhorn as the distributed block storage solution for the k3s homelab cluster. Longhorn will provide replicated persistent volumes with 3 replicas across the cluster nodes.

## Architecture

```mermaid
flowchart TB
    subgraph TerraformResources [Terraform Resources]
        HR[helm_release.longhorn]
        ING[kubernetes_ingress_v1.longhorn_tailscale]
    end
    
    subgraph LonghornSystem [longhorn-system namespace]
        MGR[Longhorn Manager]
        UI[Longhorn UI]
        CSI[CSI Driver]
        ENG[Longhorn Engine]
    end
    
    subgraph Tailscale [Tailscale Network]
        TS[Tailscale Operator]
        TSI[longhorn.tailnet.ts.net]
    end
    
    HR -->|"create_namespace=true"| LonghornSystem
    HR --> MGR
    HR --> UI
    HR --> CSI
    HR --> ENG
    ING --> UI
    TS --> TSI
    TSI --> ING
```

## Prerequisites

Longhorn requires `open-iscsi` to be installed on all cluster nodes. This is a node-level prerequisite that must be completed before deployment.

### Ubuntu 24.04 Nodes

Run on each Ubuntu node:

```bash
sudo apt-get update
sudo apt-get install -y open-iscsi
sudo systemctl enable iscsid
sudo systemctl start iscsid
```

Verify the installation:

```bash
systemctl status iscsid
```

### NixOS 25.05 Nodes

Add the following to your NixOS configuration (`configuration.nix`):

```nix
# Enable open-iscsi for Longhorn storage
services.openiscsi = {
  enable = true;
  name = "iqn.2025-01.org.nixos:${hostname}";
};
```

This uses the `hostname` parameter already defined in your configuration. The `name` field is the iSCSI initiator name (IQN format) and must be unique per node.

Then rebuild the system:

```bash
sudo nixos-rebuild switch
```

Verify the installation:

```bash
systemctl status iscsid
```

## Implementation

### 1. Create New File: `longhorn.tf`

Create a new Terraform file following the existing patterns in the codebase:

```hcl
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
```

### 2. Key Configuration Notes

- **Namespace**: Uses `longhorn-system` (created automatically via `create_namespace = true`)
- **Helm Chart**: Official chart from `https://charts.longhorn.io`
- **Replica Count**: 3 replicas for data redundancy across nodes
- **Default Storage Class**: Set to `true` to make Longhorn the default StorageClass
- **UI Access**: Exposed via Tailscale Ingress at `https://longhorn.<tailnet>.ts.net`

### 3. Dependencies

The Tailscale Ingress depends on:

- `helm_release.longhorn` - ensures Longhorn is deployed first
- `helm_release.tailscale_operator` - defined in [tailscale.tf](tailscale.tf)

### 4. Update TODO.md

Mark the todo item as complete after deployment.

## Deployment Steps

1. Install `open-iscsi` on all cluster nodes (see Prerequisites above):

   - Ubuntu 24.04: `apt-get install open-iscsi`
   - NixOS 25.05: Enable `services.openiscsi` and rebuild

2. Verify iscsid is running on all nodes: `systemctl status iscsid`
3. Run `terraform plan` to review changes
4. Run `terraform apply` to deploy
5. Access Longhorn UI at `https://longhorn.<your-tailnet>.ts.net`

## Optional Enhancements

If needed later, you can add variables for:

- `longhorn_replica_count` - make replica count configurable
- `longhorn_default_data_path` - customize storage location on nodes
- Backup target configuration (S3/NFS for backups)