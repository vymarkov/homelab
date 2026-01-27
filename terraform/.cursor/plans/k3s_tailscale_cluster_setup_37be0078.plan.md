---
name: k3s Tailscale Cluster Setup
overview: Set up a 4-node k3s Kubernetes cluster across 2 Multipass Ubuntu VMs and 2 Vagrant NixOS VMs, all connected via Tailscale for secure networking.
todos:
  - id: multipass-server
    content: Create Multipass cloud-init for k3s server (Ubuntu)
    status: pending
  - id: multipass-worker
    content: Create Multipass cloud-init for k3s worker (Ubuntu)
    status: pending
  - id: nixos-k3s-config
    content: Update NixOS configuration.nix with k3s agent settings
    status: pending
  - id: vagrantfile-update
    content: Update Vagrantfile for 2 NixOS k3s workers
    status: pending
  - id: setup-script
    content: Create automation script for cluster bootstrap
    status: pending
---

# k3s Cluster with Tailscale Networking

## Architecture Overview

```mermaid
graph TB
    subgraph tailnet [Tailscale Network]
        subgraph multipass [Multipass VMs - Ubuntu 24.04]
            server[k3s-server<br/>Server Node]
            worker1[k3s-worker1<br/>Worker Node]
        end
        subgraph vagrant [Vagrant VMs - NixOS]
            worker2[k3s-worker2<br/>Worker Node]
            worker3[k3s-worker3<br/>Worker Node]
        end
    end
    
    server --> worker1
    server --> worker2
    server --> worker3
```

## Node Configuration

| Role | Hostname | OS | Provisioner | Resources |

|------|----------|-----|-------------|-----------|

| Server | k3s-server | Ubuntu 24.04 | Multipass | 8GB RAM, 4 CPUs |

| Worker | k3s-worker1 | Ubuntu 24.04 | Multipass | 4GB RAM, 2 CPUs |

| Worker | k3s-worker2 | NixOS 25.05 | Vagrant | 4GB RAM, 8 CPUs |

| Worker | k3s-worker3 | NixOS 25.05 | Vagrant | 4GB RAM, 8 CPUs |

---

## Part 1: Tailscale Setup

### 1.1 Generate Tailscale Auth Keys

Before provisioning, create reusable auth keys in the Tailscale admin console:

1. Go to https://login.tailscale.com/admin/settings/keys
2. Generate an auth key with:

                                                                                                - Reusable: Yes
                                                                                                - Expiration: 90 days (or as needed)
                                                                                                - Tags: `tag:k8s` (optional, for ACL management)

### 1.2 Install Tailscale on Ubuntu (Multipass VMs)

```bash
# Add Tailscale repository
curl -fsSL https://tailscale.com/install.sh | sh

# Authenticate and connect
sudo tailscale up --auth-key=<YOUR_AUTH_KEY> --ssh

# Verify connection
tailscale status
tailscale ip -4
```

### 1.3 Install Tailscale on NixOS (Vagrant VMs)

The existing NixOS configuration already has Tailscale enabled. Update `nixos-config/configuration.nix` to use an auth key for automatic authentication:

```nix
services.tailscale = {
  enable = true;
  authKeyFile = "/etc/tailscale/authkey";  # Add this
  extraSetFlags = [ "--ssh" ];
};
```

Create the auth key file during provisioning or use `tailscale up --auth-key=<KEY>` after boot.

---

## Part 2: Multipass VM Setup (Ubuntu Nodes)

### 2.1 Create Server Node

```bash
# Create the k3s server VM
multipass launch 24.04 \
  --name k3s-server \
  --memory 8G \
  --cpus 4 \
  --disk 40G

# Shell into the VM
multipass shell k3s-server
```

### 2.2 Create Worker Node

```bash
# Create the k3s worker VM
multipass launch 24.04 \
  --name k3s-worker1 \
  --memory 4G \
  --cpus 2 \
  --disk 30G

# Shell into the VM
multipass shell k3s-worker1
```

### 2.3 Cloud-Init for Automated Setup (Optional)

Create a cloud-init file for automated Tailscale + k3s installation:

```yaml
# cloud-init-server.yaml
#cloud-config
package_update: true
packages:
 - curl
 - open-iscsi  # Required for Longhorn storage

runcmd:
  # Install Tailscale
 - curl -fsSL https://tailscale.com/install.sh | sh
 - tailscale up --auth-key=${TAILSCALE_AUTH_KEY} --ssh
  
  # Install k3s server
 - curl -sfL https://get.k3s.io | sh -s - server \
      --node-ip $(tailscale ip -4) \
      --advertise-address $(tailscale ip -4) \
      --flannel-iface tailscale0 \
      --tls-san $(tailscale ip -4)
```

---

## Part 3: k3s Installation

### 3.1 Install k3s Server (Ubuntu - k3s-server)

```bash
# Get Tailscale IP
TAILSCALE_IP=$(tailscale ip -4)

# Install k3s server with Tailscale networking
curl -sfL https://get.k3s.io | sh -s - server \
  --node-ip $TAILSCALE_IP \
  --advertise-address $TAILSCALE_IP \
  --flannel-iface tailscale0 \
  --tls-san $TAILSCALE_IP \
  --write-kubeconfig-mode 644

# Get the node token for workers
sudo cat /var/lib/rancher/k3s/server/node-token
```

### 3.2 Install k3s Agent on Ubuntu Worker (k3s-worker1)

```bash
# Get the server's Tailscale IP and node token from k3s-server
K3S_SERVER_IP="<server-tailscale-ip>"
K3S_TOKEN="<node-token-from-server>"
TAILSCALE_IP=$(tailscale ip -4)

# Install k3s agent
curl -sfL https://get.k3s.io | K3S_URL=https://${K3S_SERVER_IP}:6443 K3S_TOKEN=${K3S_TOKEN} sh -s - agent \
  --node-ip $TAILSCALE_IP \
  --flannel-iface tailscale0
```

### 3.3 Install k3s Agent on NixOS Workers (k3s-worker2, k3s-worker3)

Add k3s configuration to NixOS. Update `nixos-config/configuration.nix`:

```nix
{ pkgs, lib, ... }:
{
  # ... existing config ...

  services.k3s = {
    enable = true;
    role = "agent";
    serverAddr = "https://<server-tailscale-ip>:6443";
    tokenFile = "/etc/k3s/token";  # Create this file with the token
    extraFlags = [
      "--node-ip" "$(tailscale ip -4)"
      "--flannel-iface" "tailscale0"
    ];
  };

  # Open required ports
  networking.firewall.allowedTCPPorts = [ 6443 10250 ];
  networking.firewall.allowedUDPPorts = [ 8472 ];  # Flannel VXLAN
}
```

For dynamic Tailscale IP, create a systemd service that sets the node IP:

```nix
systemd.services.k3s-agent-setup = {
  description = "Set k3s node IP from Tailscale";
  wantedBy = [ "k3s.service" ];
  before = [ "k3s.service" ];
  script = ''
    TAILSCALE_IP=$(${pkgs.tailscale}/bin/tailscale ip -4)
    echo "K3S_NODE_IP=$TAILSCALE_IP" > /etc/k3s/node-ip.env
  '';
  serviceConfig.Type = "oneshot";
};
```

---

## Part 4: Verify Cluster

### 4.1 Check Node Status

On the server node:

```bash
# Check all nodes are ready
sudo kubectl get nodes -o wide

# Expected output:
# NAME          STATUS   ROLES                  AGE   VERSION   INTERNAL-IP
# k3s-server    Ready    control-plane,master   5m    v1.xx.x   100.x.x.x
# k3s-worker1   Ready    <none>                 3m    v1.xx.x   100.x.x.x
# k3s-worker2   Ready    <none>                 2m    v1.xx.x   100.x.x.x
# k3s-worker3   Ready    <none>                 2m    v1.xx.x   100.x.x.x
```

### 4.2 Copy Kubeconfig to Local Machine

```bash
# From your local machine (must be on same Tailscale network)
multipass exec k3s-server -- sudo cat /etc/rancher/k3s/k3s.yaml > ~/.kube/k3s-config

# Update the server address to use Tailscale IP
sed -i '' "s/127.0.0.1/<server-tailscale-ip>/g" ~/.kube/k3s-config

# Set KUBECONFIG or merge with existing config
export KUBECONFIG=~/.kube/k3s-config
kubectl get nodes
```

---

## Part 5: Update Existing Vagrant Configuration

Modify `Vagrantfile` to configure 2 NixOS VMs as k3s workers:

```ruby
vm_configs = [
  { memory: 4096, cpus: 8, vm_disk_size: 30, hostname: "k3s-worker2" },
  { memory: 4096, cpus: 8, vm_disk_size: 30, hostname: "k3s-worker3" },
]
```

---

## Firewall Requirements

Ensure these ports are accessible between nodes via Tailscale:

| Port | Protocol | Purpose |

|------|----------|---------|

| 6443 | TCP | Kubernetes API |

| 10250 | TCP | Kubelet metrics |

| 8472 | UDP | Flannel VXLAN |

| 51820 | UDP | Flannel Wireguard (if used) |

Since all traffic goes through Tailscale, the Tailscale ACL (already configured to allow `*` to `*`) handles this automatically.

---

## Files to Create/Modify

1. **New file**: `multipass/cloud-init-server.yaml` - Server node cloud-init
2. **New file**: `multipass/cloud-init-worker.yaml` - Worker node cloud-init  
3. **Modify**: `nixos-config/configuration.nix` - Add k3s agent config
4. **Modify**: `Vagrantfile` - Update for k3s worker role
5. **New file**: `scripts/setup-k3s-cluster.sh` - Automation script