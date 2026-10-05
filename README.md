# K8s Homelab Terraform

Terraform configuration for deploying applications to the k3s homelab cluster.

## Prerequisites

Before applying the Terraform configuration, ensure the following prerequisites are met:

### Development environment

CLI tools are pinned in `devbox.json`. Enter them with `devbox shell` or
`devbox run -- …`. The DevContainer runs the same file after create.

`docker` CLI is `docker-client@27.4.1` in `devbox.json`. The engine is started
by the environment you enter:

| Path | Engine |
| --- | --- |
| DevContainer | docker-outside-of-docker (host/sidecar sock) + `wait-for-docker.sh` until `docker info` |
| Cloud Agent | Image includes DinD `dockerd`; `start-docker.sh` starts it via `setsid --fork` |
| Host Linux with `dockerd` | `bash .cursor/start-docker.sh` (same helper) |
| Host Docker Desktop | Start Desktop yourself; `start-docker.sh` no-ops once `docker info` works |

GitHub Actions CI (ephemeral `ubuntu-latest` without this start hook) still
has no daemon unless a workflow installs one. That is not this repo's
documented interactive environment.

### Longhorn Storage

Longhorn has PATH compatibility issues with NixOS nodes. To exclude NixOS nodes from Longhorn:

1. **Label non-NixOS nodes** that should participate in Longhorn storage:
   ```bash
   kubectl label node <non-nixos-node-name> longhorn.io/node=true
   kubectl label node <non-nixos-node-name> node.longhorn.io/create-default-disk=true
   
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

### Backups (S3 / Hetzner Object Storage)

Longhorn, PostgreSQL (CNPG), and Argo CD back up to an S3-compatible bucket. See
[docs/hetzner-object-storage.md](docs/hetzner-object-storage.md) for creating the bucket,
generating S3 credentials, and wiring them into the encrypted tfvars.

## Usage

```bash
# Initialize Terraform
terraform init

# Plan changes
terraform plan

# Apply changes
terraform apply
```

These commands target the **homelab** (`terraform/` + Neon `pg` backend).
Local clusters:

- Kubernetes development and Argo/GitOps checks: [Local k3d cluster](#local-k3d-cluster-kubernetes-development)
- Terraform iteration: [Local Talos cluster](#local-talos-cluster-terraform-development)

## Local k3d cluster (Kubernetes development)

`k3d` is the local Kubernetes cluster. It runs k3s in Docker (same distro as
the Hetzner homelab) for short-lived `kubectl`, Helm, and Argo CD checks.
`k3d` is pinned in `devbox.json`. The recipes live in the `justfile`.

```bash
devbox shell
just k3d-up
eval "$(just k3d-env)"
kubectl get nodes

just k3d-down
```

Flags and the generated `kubeconfig-k3d`: [docs/k3d-dev-cluster.md](docs/k3d-dev-cluster.md).

## Local Talos cluster (Terraform development)

Use `talosctl` (Docker provisioner) when the work is a Terraform plan or
apply through `terraform-dev/` (local state). Day-to-day Kubernetes is the
[k3d cluster](#local-k3d-cluster-kubernetes-development) above. This path
does not use Hetzner, Tailscale, or the production Terraform backend.

```bash
devbox shell
./scripts/talos_cluster.sh up
eval "$(./scripts/talos_cluster.sh env)"

cp terraform-dev/terraform.tfvars.example terraform-dev/terraform.tfvars
terraform -chdir=terraform-dev init
terraform -chdir=terraform-dev plan   # flip components in terraform.tfvars
terraform -chdir=terraform-dev apply

terraform -chdir=terraform-dev destroy
./scripts/talos_cluster.sh down
```

Full flags, limitations (no Longhorn on Docker Talos), and kubeconfig wiring:
[docs/talos-dev-cluster.md](docs/talos-dev-cluster.md).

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

### 5. Label Node for Longhorn (Optional)

If this node should participate in Longhorn storage:

```bash
# Install open-iscsi
sudo apt install -y open-iscsi
sudo systemctl enable --now iscsid

# Label the node for Longhorn
kubectl label node <node-name> longhorn.io/node=true
```

### Troubleshooting

**Node not joining:**
- Verify Tailscale connectivity: `tailscale ping <master-tailscale-ip>`
- Check k3s agent logs: `sudo journalctl -u k3s-agent -f`
- Ensure port 6443 is accessible on the master

**Flannel networking issues:**
- Verify the `tailscale0` interface exists: `ip link show tailscale0`
- Check that IP forwarding is enabled: `sysctl net.ipv4.ip_forward`

## Secrets Management with SOPS and age

This project uses [SOPS](https://github.com/getsops/sops) with [age](https://github.com/FiloSottile/age) encryption to manage sensitive values in `terraform.tfvars`.

### Local Setup

1. **Install SOPS and age:**
   ```bash
   # Using devbox (recommended)
   devbox shell

   # Or via nix-shell
   nix-shell -p sops age

   # Or via Homebrew (macOS)
   brew install sops age
   ```

2. **Generate an age key (first-time setup):**
   ```bash
   mkdir -p ~/.config/sops/age
   age-keygen -o ~/.config/sops/age/keys.txt
   ```
   Save the public key displayed - you'll need it for `.sops.yaml`.

3. **Decrypt secrets for local development:**
   ```bash
   # Using the helper script
   ./scripts/decrypt_secrets.sh

   # Or manually
   sops -d terraform.tfvars.enc > terraform.tfvars
   ```

4. **Edit encrypted secrets:**
   ```bash
   sops terraform.tfvars.enc
   ```

### GitHub Actions Setup

To use SOPS in GitHub Actions workflows:

1. **Store the age private key as a GitHub secret:**
   - Go to your repository → Settings → Secrets and variables → Actions
   - Create a new secret named `SOPS_AGE_KEY`
   - Paste the contents of `~/.config/sops/age/keys.txt` (the full file including the comment and private key)

2. **Add SOPS decryption to your workflow:**
   ```yaml
   name: Terraform

   on:
     push:
       branches: [master]
     pull_request:
       branches: [master]

   jobs:
     terraform:
       runs-on: ubuntu-latest
       
       steps:
         - name: Checkout
           uses: actions/checkout@v4

         - name: Install devbox
           uses: jetify-com/devbox-install-action@v0.12.0
           with:
             enable-cache: true

         - name: Decrypt secrets
           env:
             SOPS_AGE_KEY: ${{ secrets.SOPS_AGE_KEY }}
           run: |
             devbox run -- sops -d terraform/terraform.tfvars.enc > terraform/terraform.tfvars

         - name: Terraform Init
           run: devbox run -- terraform -chdir=terraform init

         - name: Terraform Plan
           run: devbox run -- terraform -chdir=terraform plan
   ```

3. **Alternative: Use the SOPS GitHub Action:**
   ```yaml
   - name: Decrypt secrets
     uses: mozilla/sops-action@v1
     with:
       age-secret-key: ${{ secrets.SOPS_AGE_KEY }}
       file: terraform/terraform.tfvars.enc
       output-file: terraform/terraform.tfvars
   ```

### .sops.yaml Configuration

Create a `.sops.yaml` file in the repository root:

```yaml
creation_rules:
  - path_regex: terraform/terraform\.tfvars\.enc$
    age: >-
      age1xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx
```

Replace the `age1...` public key with your actual age public key.

### Security Notes

- **Never commit** the decrypted `terraform.tfvars` file
- Add `terraform/terraform.tfvars` to `.gitignore`
- The encrypted file `terraform.tfvars.enc` is safe to commit
- Rotate the age key periodically and update GitHub secrets accordingly

## Components

- **Tailscale** - Private network access via Tailscale operator
- **Longhorn** - Distributed block storage (non-NixOS nodes only)
