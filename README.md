# K8s Homelab

Infrastructure-as-code for a small Kubernetes homelab: k3s, Argo CD (GitOps),
Terraform, and SOPS-encrypted secrets. It runs on Hetzner Cloud nodes joined
over Tailscale.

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

Fork this repo, clone your fork, open it in your AI agent (best inside the
Dev Container below), and paste:

```text
Set up my k8s-homelab cluster for the first time. Follow
.agents/skills/setup-cluster/SKILL.md step by step: install what
is missing, ask me where to keep the secrets, and hand me anything that needs
sudo, a browser or a secret. You may commit and push the generated encrypted
files to my fork.
```

Run the agent in a Dev Container — VS Code "Dev Containers: Reopen in
Container", the Dev Containers CLI, DevPod, or a GitHub Codespace — and the
pinned tools are already there. You need a Tailscale account and, except in a
Codespace, a Docker engine on your machine. Set the engine up on the host
before you open the container: Docker Desktop, or colima on macOS without
Desktop. [.devcontainer/README.md](.devcontainer/README.md#choosing-the-docker-daemon)
says how, and when to open `.devcontainer/host-docker/devcontainer.json`
instead of the default Docker-in-Docker config (a Codespace keeps the
default). 1Password is offered first; SOPS + age is the fallback. The agent
sets up a local k3d cluster.

## Prerequisites

- Linux or macOS with Docker, and [mise](https://mise.jdx.dev) for
  pinned tools (`mise.toml`; `curl https://mise.run | sh`, `mise trust`,
  `mise install`). See
  [docs/development-environment.md](docs/development-environment.md).
- An age key for SOPS. Secrets are not included; you create your own.
- For the production-style setup: a Kubernetes cluster (k3s), Tailscale, and
  S3-compatible storage for backups. See
  [docs/k3s-node-setup.md](docs/k3s-node-setup.md) and
  [docs/hetzner-object-storage.md](docs/hetzner-object-storage.md).

## Quick start (local k3d)

The fastest way to see it work is a local k3d cluster with
[`examples/complete/`](examples/complete/README.md).

```bash
cp .env.example .env    # mise [env] loads this file; commands fail without it
eval "$(mise activate bash)"   # pinned tools (or prefix commands with `mise exec --`)
just --justfile examples/minimal/justfile k3d-up      # local k3s-in-Docker cluster
eval "$(just --justfile examples/minimal/justfile k3d-env)"   # point kubectl at it
just --justfile examples/minimal/justfile provision
```

`examples/complete/` reads encrypted inputs from `secrets.enc.yaml`, so you
need your own age key and secrets first. Create them with your own key:
`just secrets-init` renders the `*.yaml.example` templates into encrypted
files. See [docs/sops-age-secrets.md](docs/sops-age-secrets.md).

Then run Terraform from that root module, not from `terraform/` itself:

```bash
mise exec -- terraform -chdir=examples/complete init
mise exec -- terraform -chdir=examples/complete plan
```

Details: [docs/k3d-dev-cluster.md](docs/k3d-dev-cluster.md).

## Documentation

| Topic | Page |
| --- | --- |
| Development environment | [docs/development-environment.md](docs/development-environment.md) |
| Secrets with SOPS and age | [docs/sops-age-secrets.md](docs/sops-age-secrets.md) |
| Local k3d cluster | [docs/k3d-dev-cluster.md](docs/k3d-dev-cluster.md) |
| Adding k3s server and worker nodes | [docs/k3s-node-setup.md](docs/k3s-node-setup.md) |
| Object storage for backups | [docs/hetzner-object-storage.md](docs/hetzner-object-storage.md) |
| Architecture decisions | [docs/decisions/](docs/decisions/) |
| Terraform Kubernetes best practices | [docs/best-practices/terraform-k8s.md](docs/best-practices/terraform-k8s.md) |

## Contributing and security

- Contribution workflow and commit conventions: [AGENTS.md](AGENTS.md).
- Report vulnerabilities privately, as described in [SECURITY.md](SECURITY.md).

## License

MIT. See [LICENSE](LICENSE).
