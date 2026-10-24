# K8s Homelab Terraform

Terraform configuration for deploying applications to the k3s homelab cluster.

## Prerequisites

Before applying the Terraform configuration, ensure the following prerequisites are met:

- **Development environment** — pinned CLI tools (`devbox`) and the Docker
  engine per environment: [docs/development-environment.md](docs/development-environment.md).
- **Secrets** — SOPS + age key and decrypted tfvars:
  [docs/sops-age-secrets.md](docs/sops-age-secrets.md).
- **Backups (S3 / Hetzner Object Storage)** — PostgreSQL (CNPG) and Argo CD back up to an S3-compatible bucket. See
  [docs/hetzner-object-storage.md](docs/hetzner-object-storage.md) for creating the bucket,
  generating S3 credentials, and wiring them into the encrypted tfvars.

## Quick start

```bash
# Initialize Terraform
terraform init

# Plan changes
terraform plan

# Apply changes
terraform apply
```

These commands target the **homelab** (`terraform/` + Neon `pg` backend).
Local Kubernetes and Terraform iteration use the
[k3d cluster](docs/k3d-dev-cluster.md): `k3d` runs k3s in Docker (same distro
as the homelab) for `kubectl`, Helm, Argo CD checks, and `examples/complete/`
(local state). `terraform/` (production Neon backend) must not target that cluster.

## Documentation

Setup and how-to:

| Topic | Page |
| --- | --- |
| Development environment (devbox, Docker engine) | [docs/development-environment.md](docs/development-environment.md) |
| Secrets management with SOPS and age | [docs/sops-age-secrets.md](docs/sops-age-secrets.md) |
| Local k3d cluster | [docs/k3d-dev-cluster.md](docs/k3d-dev-cluster.md) |
| k3d bootstrap with SOPS secrets (`examples/complete/`) | [examples/complete/README.md](examples/complete/README.md) |
| Adding k3s server and worker nodes (Ubuntu 24.04, Tailscale) | [docs/k3s-node-setup.md](docs/k3s-node-setup.md) |
| Hetzner Object Storage (S3) for backups | [docs/hetzner-object-storage.md](docs/hetzner-object-storage.md) |
| Bootstrap age private key for sops-secrets-operator | [docs/sops-age-key-bootstrap.md](docs/sops-age-key-bootstrap.md) |
| Development Container | [.devcontainer/README.md](.devcontainer/README.md) |

Platform and apps:

| Topic | Page |
| --- | --- |
| Pocket ID (lab OIDC IdP) | [docs/oidc-pocket-id.md](docs/oidc-pocket-id.md) |
| Create a Pocket ID account | [docs/pocket-id-account.md](docs/pocket-id-account.md) |
| Log in to Argo CD with the CLI | [docs/argocd-cli-login.md](docs/argocd-cli-login.md) |
| Argo CD MCP for Cursor | [docs/argocd-mcp-cursor.md](docs/argocd-mcp-cursor.md) |
| Coder (self-hosted workspaces) | [docs/coder-platform.md](docs/coder-platform.md) |
| Troubleshooting TrueNAS apps with `midclt` | [docs/truenas-troubleshooting.md](docs/truenas-troubleshooting.md) |
| Talos on Proxmox (parallel cluster) | [terraform-talos/README.md](terraform-talos/README.md) |
| Immich on TrueNAS | [terraform-truenas-immich/README.md](terraform-truenas-immich/README.md) |

Conventions and decisions:

| Topic | Page |
| --- | --- |
| Agent guidance and repo conventions | [AGENTS.md](AGENTS.md) |
| Terraform Kubernetes best practices | [docs/best-practices/terraform-k8s.md](docs/best-practices/terraform-k8s.md) |
| Pod Security Admission (PSA) | [docs/rsa/pod-security-admission.md](docs/rsa/pod-security-admission.md) |
| Architecture Decision Records | [docs/decisions/](docs/decisions/) |

## Components

- **Tailscale** - Private network access via Tailscale operator
- **local-path** - k3s default StorageClass for persistent volumes
