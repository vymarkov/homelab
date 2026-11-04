Repository guide for GitHub Copilot sessions

Build, test, and lint commands

- Dev environment: use devbox for consistent tools and versions (see devbox.json).
  - Start a devbox shell: devbox shell
  - Run a command inside devbox: devbox run -- <command>
  - `docker` CLI is `docker-client` in `devbox.json`. The engine is started
    by DevContainer DOOD (`wait-for-docker.sh`) or Cloud Agent
    `.cursor/start-docker.sh`. `docker info` must succeed after entering
    the environment.

- Terraform (project infra):
  - Initialize: terraform -chdir=terraform init
  - Plan: terraform -chdir=terraform plan
  - Apply: terraform -chdir=terraform apply
  - For the DR/test infra: use examples/disaster-recovery directory: terraform -chdir=examples/disaster-recovery init|plan|apply
  - Local Kubernetes (k3d, k3s in Docker): just k3d-up, then eval "$(just k3d-env)" (see docs/k3d-dev-cluster.md)
  - Terraform against that cluster: terraform -chdir=examples/complete init|plan|apply (local backend; same k3d kubeconfig)
  - Format & validate: terraform -chdir=terraform fmt && terraform -chdir=terraform validate
    (`fmt` without a file list also parses SOPS `terraform.enc.tfvars` and fails;
    that is pre-existing. Use `terraform fmt path/to/file.tf` or decrypt first.)
  - Run a single-target plan/apply: terraform -chdir=terraform plan -target=<resource_or_module>

- Secrets (SOPS + age):
  - Decrypt terraform variables for examples/disaster-recovery (used by CI):
    SOPS_AGE_KEY=<private-key> sops -d examples/disaster-recovery/terraform.enc.tfvars > examples/disaster-recovery/terraform.tfvars
  - Helper scripts: ./scripts/decrypt_secrets.sh and ./scripts/encrypt_secrets.sh
  - Do NOT commit decrypted terraform.tfvars; terraform/terraform.tfvars is gitignored.

- CI/Integration test workflow:
  - A GitHub Actions workflow (.github/workflows/dr-test.yaml) runs a full DR/integration test by creating an ephemeral Hetzner k3s cluster, applying examples/disaster-recovery, validating resources, and destroying the cluster. Trigger manually via Actions -> DR Test -> Run workflow.

- Linting: no central linter configured in repo; run terraform fmt/validate as above. Use helm/argocd validation manually as needed (helm lint, argocd CLI).

High-level architecture (big picture)

- Purpose: Terraform configurations and tooling to provision a k3s "homelab" cluster and deploy apps/backup/DR resources.
- Terraform layout:
  - terraform/: primary infrastructure and application provisioning (Argocd, Tailscale, Postgres, etc.)
  - examples/disaster-recovery/: disposable DR/test infrastructure used by the DR Test GitHub Action to validate restores from backups
  - examples/complete/: local wrapper around terraform/ for the k3d cluster (local state, no Neon; secrets via carlpett/sops + secrets.enc.yaml)
  - justfile: local Kubernetes via `just k3d-up` / `k3d-down` / `k3d-status` / `k3d-env` (see docs/k3d-dev-cluster.md)
- Networking & access:
  - Tailscale used for private networking between nodes and to set node IPs for k3s
  - Persistent volumes use the cluster StorageClass (local-path on k3s)
- Secrets: SOPS + age encrypt terraform.tfvars files (terraform/terraform.enc.tfvars and examples/disaster-recovery/terraform.enc.tfvars); examples/complete uses secrets.enc.yaml via the SOPS Terraform provider
- GitOps: argocd/ contains ArgoCD application manifests and scheduled backup manifests
- Dev environment: devbox.json and .devcontainer describe reproducible developer environments and the devcontainer image build

Key conventions and repository-specific notes

- Use devbox for CLI tools and versions. Prefer devbox run -- <tool> when scripting CI or local steps to ensure consistent behavior.
- Secrets handling:
  - Store public age key in .sops.yaml
  - Store private age key in GitHub Secrets (SOPS_AGE_KEY) for CI
  - Use provided helper scripts in scripts/ to encrypt/decrypt
- Cursor / AI artifacts:
  - .cursor/ holds environment and MCP config
- Agents and checks:
  - .github/agents/ contains a justfile-compat-checker agent. Copilot sessions can consult these agent definitions when relevant.
- Sensitive local files:
  - A .kube/config file exists in the repo root in this workspace snapshot; treat kubeconfigs and any private keys as secrets and avoid committing or leaking them.
- Running the DR Test locally:
  - Install hetzner-k3s (used by CI) or run the workflow via GitHub Actions. The workflow requires HETZNER_TOKEN, SOPS_AGE_KEY, and TF_DR_PG_CONN_STR secrets.

AI assistant integration notes

- Recognize and respect existing AI configs: .cursor/ and .github/agents/
- Use devbox.json to determine exact tool versions when running commands in sessions (devbox run -- ...)

Summary

- Created a concise Copilot instructions file describing how to build, run CI/integration tests, secrets handling, high-level architecture, and repo-specific conventions. Ask if any area should be expanded (examples: ArgoCD deployment patterns, Helm practices, or terraform module mapping).

