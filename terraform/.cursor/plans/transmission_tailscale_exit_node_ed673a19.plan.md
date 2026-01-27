---
name: Transmission Tailscale Exit Node
overview: Add a Tailscale sidecar container to the Transmission pod that routes all traffic through a configurable exit node, using an auth key generated via Terraform.
todos:
  - id: add-variable
    content: Add `transmission_exit_node` variable to variables.tf
    status: completed
  - id: add-authkey
    content: Add `tailscale_tailnet_key.transmission` resource for sidecar authentication
    status: completed
  - id: add-sidecar
    content: Modify Transmission Helm release to include Tailscale sidecar container with exit node routing
    status: completed
---

# Transmission Tailscale Exit Node Setup

## Architecture

```mermaid
flowchart LR
    subgraph TransmissionPod [Transmission Pod]
        TS[Tailscale Sidecar]
        TX[Transmission Container]
    end
    
    TX -->|"shares network namespace"| TS
    TS -->|encrypted tunnel| ExitNode[Exit Node]
    ExitNode -->|egress traffic| Internet[Internet]
```

The Tailscale sidecar will:

- Join your tailnet using a pre-authorized auth key
- Route all pod traffic through the specified exit node
- Share the network namespace with Transmission so all its traffic goes through Tailscale

## Changes Required

### 1. Add Terraform Variable for Exit Node

Add a new variable in [variables.tf](variables.tf) to specify the exit node:

```hcl
variable "transmission_exit_node" {
  description = "Tailscale exit node hostname or IP for Transmission traffic"
  type        = string
}
```

### 2. Create Tailscale Auth Key Resource

Add a `tailscale_tailnet_key` resource in [transmission.tf](transmission.tf) to generate an auth key:

```hcl
resource "tailscale_tailnet_key" "transmission" {
  reusable      = true
  ephemeral     = true
  preauthorized = true
  tags          = ["tag:k8s"]
  description   = "Transmission Tailscale sidecar"
}
```

### 3. Modify Transmission Helm Release

Update the Helm release in [transmission.tf](transmission.tf) to add a Tailscale sidecar container:

Key changes to the `helm_release.transmission` resource:

- Add `tailscale` container as a sidecar with `NET_ADMIN` capability
- Configure environment variables: `TS_AUTHKEY`, `TS_EXTRA_ARGS` (with `--exit-node`)
- Set `shareProcessNamespace = true` on the pod
- Add `initContainers` to wait for Tailscale to be ready before Transmission starts
- The sidecar uses the official `tailscale/tailscale:v1.80.3` image (pinned version)

### 4. Update ACL (if needed)

Your [tailscale.tf](tailscale.tf) already has `tag:k8s` configured with the operator as owner, so the auth key with this tag will work.

## Implementation Details

The sidecar container configuration will include:

```hcl
tailscale = {
  image = {
    repository = "tailscale/tailscale"
    tag        = "v1.80.3"  # Pin to specific stable version
  }
  env = {
    TS_AUTHKEY    = tailscale_tailnet_key.transmission.key
    TS_EXTRA_ARGS = "--exit-node=${var.transmission_exit_node}"
    TS_USERSPACE  = "true"
    TS_KUBE_SECRET = ""  # Don't store state in K8s secret
  }
  securityContext = {
    capabilities = {
      add = ["NET_ADMIN"]
    }
  }
}
```

The pod spec will need `hostNetwork: false` (default) and DNS configuration to use Tailscale's MagicDNS.

## Files to Modify

- [transmission.tf](transmission.tf) - Add auth key resource and sidecar container
- [variables.tf](variables.tf) - Add `transmission_exit_node` variable