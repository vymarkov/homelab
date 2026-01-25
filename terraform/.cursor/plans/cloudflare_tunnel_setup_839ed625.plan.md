---
name: Cloudflare Tunnel Setup
overview: Set up a Cloudflare Tunnel using Terraform to expose the linkding service via a custom domain, deploying cloudflared as a Kubernetes deployment.
todos: []
---

# Cloudflare Tunnel for Linkding

## Architecture

```mermaid
flowchart LR
    subgraph internet [Internet]
        User[User Browser]
    end
    subgraph cloudflare [Cloudflare Edge]
        DNS[DNS CNAME]
        Tunnel[Cloudflare Tunnel]
    end
    subgraph k8s [Kubernetes Cluster]
        Cloudflared[cloudflared Pod]
        Linkding[linkding Service]
    end
    User -->|linkding.yourdomain.com| DNS
    DNS --> Tunnel
    Tunnel <-->|Outbound Connection| Cloudflared
    Cloudflared -->|http://linkding.linkding.svc:9090| Linkding
```

## Prerequisites

You'll need to create a Cloudflare API Token with these permissions:

- **Account > Cloudflare Tunnel > Edit**
- **Zone > DNS > Edit**
- **Account > Access: Apps and Policies > Edit** (optional, for future Zero Trust)

## Files to Create/Modify

### 1. Update [providers.tf](providers.tf)

Add the Cloudflare provider:

- Add `cloudflare/cloudflare` to required_providers
- Configure the provider with API token from variable

### 2. Create `variables.tf`

Define input variables:

- `cloudflare_api_token` (sensitive) - API token for authentication
- `cloudflare_account_id` - Your Cloudflare account ID
- `cloudflare_zone_id` - Zone ID for your domain
- `linkding_hostname` - Full hostname (e.g., `linkding.example.com`)

### 3. Create `cloudflare-tunnel.tf`

Resources to create:

- **`random_id`** - Generate a random tunnel secret
- **`cloudflare_zero_trust_tunnel_cloudflared`** - The tunnel resource
- **`cloudflare_zero_trust_tunnel_cloudflared_config`** - Ingress rules routing to `http://linkding.linkding.svc.cluster.local:9090`
- **`cloudflare_dns_record`** - CNAME pointing hostname to tunnel

### 4. Update [linkding.tf](linkding.tf)

Add a Kubernetes deployment for cloudflared:

- Deploy `cloudflare/cloudflared:latest` image
- Use the tunnel token from Cloudflare resource
- Run with `tunnel --no-autoupdate run` command
- Deploy in the `linkding` namespace alongside the app

## Key Implementation Details

- **Tunnel Token**: The newer remotely-managed tunnel approach uses a single token (no credentials file needed)
- **Service Discovery**: cloudflared connects to `linkding.linkding.svc.cluster.local:9090` using Kubernetes DNS
- **Security**: API token stored as Terraform variable (use `TF_VAR_cloudflare_api_token` env var or tfvars file)