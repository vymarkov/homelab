---
name: Tailscale Helm Deployment
overview: Deploy the Tailscale Kubernetes operator via Helm using Terraform, with OAuth credentials managed by the Tailscale Terraform provider.
todos:
  - id: add-provider
    content: Add Tailscale provider to providers.tf (required_providers block and provider configuration)
    status: completed
  - id: add-variables
    content: Add tailscale_oauth_client_id and tailscale_oauth_client_secret variables to variables.tf
    status: completed
  - id: create-tailscale-tf
    content: Create tailscale.tf with tailscale_acl, tailscale_oauth_client, and helm_release resources
    status: completed
  - id: update-tfvars
    content: Add Tailscale OAuth credentials to terraform.tfvars
    status: completed
---

# Tailscale Kubernetes Operator Helm Deployment

## Architecture Overview

```mermaid
flowchart LR
    subgraph terraform [Terraform]
        TP[Tailscale Provider]
        HP[Helm Provider]
    end
    
    subgraph tailscale [Tailscale Admin]
        ACL[ACL Policy]
        OC[OAuth Client]
    end
    
    subgraph k8s [Kubernetes Cluster]
        NS[tailscale-system namespace]
        OP[Tailscale Operator]
        SEC[OAuth Secret]
    end
    
    TP -->|manages| ACL
    TP -->|creates| OC
    HP -->|deploys| OP
    OC -->|credentials| SEC
    SEC -->|authenticates| OP
```

## Prerequisites

You'll need to create an **initial OAuth client** in the Tailscale admin console to authenticate the Terraform provider:

1. Go to [Tailscale Admin Console](https://login.tailscale.com/admin/settings/oauth) > Settings > OAuth clients
2. Create a new OAuth client with these scopes:

   - `all` (recommended since we're managing ACLs, or minimally: `devices:core`, `auth_keys`, `acl`)

3. Save the **Client ID** and **Client Secret** for Terraform provider authentication

## Implementation

### 1. Add Tailscale Provider to [providers.tf](providers.tf)

Add the Tailscale provider to the `required_providers` block and configure it:

```hcl
tailscale = {
  source  = "tailscale/tailscale"
  version = "~> 0.18"
}
```

Configure the provider with OAuth credentials:

```hcl
provider "tailscale" {
  oauth_client_id     = var.tailscale_oauth_client_id
  oauth_client_secret = var.tailscale_oauth_client_secret
}
```

### 2. Add Variables to [variables.tf](variables.tf)

Add variables for Tailscale provider authentication:

```hcl
variable "tailscale_oauth_client_id" {
  description = "Tailscale OAuth client ID for Terraform provider authentication"
  type        = string
  sensitive   = true
}

variable "tailscale_oauth_client_secret" {
  description = "Tailscale OAuth client secret for Terraform provider authentication"
  type        = string
  sensitive   = true
}
```

### 3. Create `tailscale.tf` with ACL, OAuth Client, and Helm Release

Create a new file with the ACL policy, OAuth client, and Helm release:

```hcl
# Manage Tailscale ACL policy
# WARNING: This replaces your entire ACL policy - safe since you're using defaults
resource "tailscale_acl" "this" {
  acl = jsonencode({
    // Define tag owners - admins can assign the k8s tag
    tagOwners = {
      "tag:k8s" = ["autogroup:admin"]
    }

    // Default ACL: allow all authenticated users to access all devices
    acls = [
      {
        action = "accept"
        src    = ["*"]
        dst    = ["*:*"]
      }
    ]

    // SSH access rules (optional, mirrors default)
    ssh = [
      {
        action = "check"
        src    = ["autogroup:member"]
        dst    = ["autogroup:self"]
        users  = ["autogroup:nonroot", "root"]
      }
    ]
  })
}

# Create OAuth client for the Kubernetes operator
resource "tailscale_oauth_client" "k8s_operator" {
  description = "Tailscale Kubernetes Operator"
  scopes      = ["devices:core", "auth_keys"]
  tags        = ["tag:k8s"]

  depends_on = [tailscale_acl.this]
}

# Deploy Tailscale operator via Helm
resource "helm_release" "tailscale_operator" {
  name             = "tailscale-operator"
  repository       = "https://pkgs.tailscale.com/helmcharts"
  chart            = "tailscale-operator"
  namespace        = "tailscale-system"
  create_namespace = true

  set_sensitive {
    name  = "oauth.clientId"
    value = tailscale_oauth_client.k8s_operator.id
  }

  set_sensitive {
    name  = "oauth.clientSecret"
    value = tailscale_oauth_client.k8s_operator.key
  }
}
```

**Note:** The `tailscale_acl` resource completely replaces your ACL policy. The configuration above mirrors Tailscale's default policy while adding the required `tag:k8s` tag owner.

### 4. Update `terraform.tfvars`

Add the OAuth credentials (obtained from step in Prerequisites):

```hcl
tailscale_oauth_client_id     = "your-client-id"
tailscale_oauth_client_secret = "your-client-secret"
```

## Files Changed

| File | Change |

|------|--------|

| `providers.tf` | Add Tailscale provider |

| `variables.tf` | Add OAuth credential variables |

| `tailscale.tf` | New file with ACL policy, OAuth client, and Helm release |

| `terraform.tfvars` | Add credential values |

## Verification

After `terraform apply`:

1. Check the operator is running:
   ```bash
   kubectl get pods -n tailscale-system
   ```

2. Verify the operator appears in your Tailscale admin console as a connected device

3. The operator is now ready to handle Tailscale Ingress, egress, or subnet router resources when needed