# k3s nodes (Ubuntu 24.04, Tailscale)

How to add server and worker nodes to the k3s homelab cluster over Tailscale.
The cluster itself is provisioned by tooling outside this repo; the cluster
config lives in the private `homelab-infra` repo.

## Adding a K3s Server Node (Ubuntu 24.04) with Tailscale Enabled

### 1. Install Tailscale

```bash
# Install Tailscale using the official install script
curl -fsSL https://tailscale.com/install.sh | sh

# Start Tailscale and authenticate with auth key
sudo tailscale up --auth-key=<your-auth-key>
```


### 2. Configure Tailscale for Kubernetes

```bash
# Enable IP forwarding (required for pod networking)
echo 'net.ipv4.ip_forward = 1' | sudo tee -a /etc/sysctl.d/99-tailscale.conf
echo 'net.ipv6.conf.all.forwarding = 1' | sudo tee -a /etc/sysctl.d/99-tailscale.conf
sudo sysctl -p /etc/sysctl.d/99-tailscale.conf

# Verify Tailscale IP
tailscale ip -4
```

### 3. Install K3s Server

```bash
# 
curl -sfL https://get.k3s.io | INSTALL_K3S_EXEC="server --tls-san $(tailscale ip -4)" sh -
```

## Adding a K3s Worker Node (Ubuntu 24.04)

This guide covers setting up a new Ubuntu 24.04 machine as a k3s worker node connected via Tailscale.

### 1. Install Tailscale

```bash
# Install Tailscale using the official install script
curl -fsSL https://tailscale.com/install.sh | sh

# Start Tailscale and authenticate with auth key
sudo tailscale up --auth-key=<your-auth-key>
```

Follow the authentication link to connect the node to your Tailscale network.

### 2. Configure Tailscale for Kubernetes

```bash
# Enable IP forwarding (required for pod networking)
echo 'net.ipv4.ip_forward = 1' | sudo tee -a /etc/sysctl.d/99-tailscale.conf
echo 'net.ipv6.conf.all.forwarding = 1' | sudo tee -a /etc/sysctl.d/99-tailscale.conf
sudo sysctl -p /etc/sysctl.d/99-tailscale.conf

# Verify Tailscale IP
tailscale ip -4
```

Note the Tailscale IP address - you'll need it for k3s configuration.

### 3. Install K3s Worker Node

Get the k3s token from your master node:

```bash
# On the master node
sudo cat /var/lib/rancher/k3s/server/node-token
```

Install k3s on the worker node:

```bash
# Replace with your master's Tailscale IP and the token
export K3S_URL="https://<master-tailscale-ip>:6443"
export K3S_TOKEN="<node-token-from-master>"

# Install k3s agent with Tailscale IP as node IP
curl -sfL https://get.k3s.io | sh -s - agent \
  --node-ip $(tailscale ip -4) \
  --node-external-ip $(tailscale ip -4) \
  --flannel-iface tailscale0
```

### 4. Verify Node Joined Cluster

On the master node:

```bash
kubectl get nodes
```

The new worker should appear in the node list within a few seconds.

### Troubleshooting

**Node not joining:**
- Verify Tailscale connectivity: `tailscale ping <master-tailscale-ip>`
- Check k3s agent logs: `sudo journalctl -u k3s-agent -f`
- Ensure port 6443 is accessible on the master

**Flannel networking issues:**
- Verify the `tailscale0` interface exists: `ip link show tailscale0`
- Check that IP forwarding is enabled: `sysctl net.ipv4.ip_forward`
