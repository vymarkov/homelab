# K8s Homelab Terraform

Terraform configuration for deploying applications to the k3s homelab cluster.

## Prerequisites

Before applying the Terraform configuration, ensure the following prerequisites are met:

### Longhorn Storage

Longhorn has PATH compatibility issues with NixOS nodes. To exclude NixOS nodes from Longhorn:

1. **Label non-NixOS nodes** that should participate in Longhorn storage:
   ```bash
   kubectl label node <non-nixos-node-name> longhorn.io/node=true
   ```

2. **Verify labeled nodes:**
   ```bash
   kubectl get nodes -l longhorn.io/node=true
   ```

3. **Ensure open-iscsi is installed** on labeled nodes:
   ```bash
   # Debian/Ubuntu
   sudo apt install open-iscsi
   sudo systemctl enable --now iscsid

   # RHEL/CentOS
   sudo yum install iscsi-initiator-utils
   sudo systemctl enable --now iscsid
   ```

## Usage

```bash
# Initialize Terraform
terraform init

# Plan changes
terraform plan

# Apply changes
terraform apply
```

## Components

- **Tailscale** - Private network access via Tailscale operator
- **Longhorn** - Distributed block storage (non-NixOS nodes only)
