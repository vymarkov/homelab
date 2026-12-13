# K8s Homelab

Infrastructure-as-code for a small Kubernetes homelab: k3s, Argo CD (GitOps),
Terraform, and SOPS-encrypted secrets. It runs on Kubernetes: a local k3d
cluster for a quick look, or any cluster you bring.

It is a working reference, not a turnkey product. Expect to adapt names,
domains and secrets to your own setup.

## What is in the box

- **Terraform** (`terraform/`): a reusable, backend-free module that installs
  the platform and apps through Helm and Kubernetes providers.
- **Argo CD** (`argocd/`): app-of-apps GitOps; day-2 apps are toggled in
  `argocd/config/features.yaml`.
- **Helm charts** (`helm/charts/`): charts that are not published elsewhere.
- **SOPS + age** for secrets, with in-cluster decryption via
  `sops-secrets-operator`.
- **Docs and ADRs** (`docs/`, `docs/decisions/`): the reasoning behind the
  design.

## First-time setup with an AI agent

Paste the prompt into your AI agent on a machine that has only Docker and
[DevPod](https://devpod.sh) (~30-45 min). The agent creates a DevPod workspace
from this repo, with every pinned tool inside it, and builds the cluster there
through the setup-cluster skill. It forks the repo to your GitHub account from
inside the workspace, because the setup pushes your encrypted secrets there.

You get a local k3d cluster reachable from your tailnet with Argo CD, single
sign-on through Pocket ID, PostgreSQL and Homepage, plus the apps you pick:
Vaultwarden and Forgejo are suggested; OneTimeSecret, Verdaccio, Hermes, Coder
and Backstage are optional (the app choice needs the SOPS + age path; with
1Password you get the core only). You need a Tailscale account and one secret
store: 1Password (offered first) or SOPS + age.

```text
This machine has only Docker and DevPod. Create the workspace with
`devpod up github.com/vymarkov/homelab --id homelab --provider docker --ide none`
(if the workspace `homelab` exists, use it). Then read
/workspaces/homelab/.agents/skills/setup-cluster/SKILL.md through
`ssh homelab.devpod` and follow it step by step to set up my homelab on a local
k3d cluster inside that workspace. Install what is missing, fork the repo to my
GitHub account when the skill needs the fork, ask me where to keep the secrets
and which apps to run, and hand me anything that needs sudo, a browser or a
secret. You may commit and push the generated encrypted files to my fork.
```

The setup stops at a local k3d cluster in the workspace; VPS and existing
clusters come later. Get Docker with Docker Desktop, or colima on macOS without
Desktop ([how](.devcontainer/README.md#colima-on-macos)), and DevPod
from https://devpod.sh.

## Prerequisites

- Docker and [DevPod](https://devpod.sh) on a Linux or macOS host. Every other
  tool is pinned in `mise.toml` and comes with the workspace. See
  [docs/development-environment.md](docs/development-environment.md).
- A Tailscale account, and a secret store: 1Password or an age key for SOPS.
  Secrets are not included; you create your own.

## Setting up by hand

The agent prompt above runs plain commands; to run them yourself, follow
[the setup-cluster skill](.agents/skills/setup-cluster/SKILL.md) step by step.
Run Terraform from a root module (`examples/complete/` or
`examples/onepassword/`), never from `terraform/` itself. Details:
[docs/k3d-dev-cluster.md](docs/k3d-dev-cluster.md).

## Documentation

| Topic | Page |
| --- | --- |
| Development environment | [docs/development-environment.md](docs/development-environment.md) |
| Secrets with SOPS and age | [docs/sops-age-secrets.md](docs/sops-age-secrets.md) |
| Local k3d cluster | [docs/k3d-dev-cluster.md](docs/k3d-dev-cluster.md) |
| Adding k3s server and worker nodes | [docs/k3s-node-setup.md](docs/k3s-node-setup.md) |
| Object storage for backups | [docs/object-storage.md](docs/object-storage.md) |
| Architecture decisions | [docs/decisions/](docs/decisions/) |
| Terraform Kubernetes best practices | [docs/best-practices/terraform-k8s.md](docs/best-practices/terraform-k8s.md) |

## Contributing and security

- Contribution workflow and commit conventions: [AGENTS.md](AGENTS.md).
- Report vulnerabilities privately, as described in [SECURITY.md](SECURITY.md).

## License

MIT. See [LICENSE](LICENSE).
