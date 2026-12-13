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

Clone this repo (path A needs no fork: it pushes nothing), or fork it first
(path B pushes the generated secrets to your fork), open it in your AI agent -
best inside the Dev Container below, where the pinned tools already exist - and
paste one of the two prompts.

**A. The stack on your machine, no accounts (~20 min).** A local k3d cluster
with Argo CD, PostgreSQL, Garage and Verdaccio. Terraform generates every
credential: no Tailscale, no age key, no 1Password.

```text
Install the minimal example on my local k3d cluster, following
examples/minimal/README.md. Start with `mise trust mise.toml` and
`mise install --locked`, then `cd examples/minimal` and run `just k3d-up`,
`just provision`, `just verify`. Do each check yourself, and stop and tell me
the fix if one fails. Run `just k3d-down` when I ask you to tear it down.
```

**B. The full platform (~30-45 min).** Adds Argo CD SSO through Pocket ID,
Tailscale ingress, Coder, Backstage, Vaultwarden and Forgejo. Needs a Tailscale
account and one secret store: 1Password (offered first) or SOPS + age.

```text
Set up the full platform on my local k3d cluster. Follow
.agents/skills/setup-cluster/SKILL.md step by step: install what is missing,
ask me where to keep the secrets, and hand me anything that needs sudo, a
browser or a secret. You may commit and push the generated encrypted files to
my fork.
```

Both paths stop at a local k3d cluster. For a cluster you already run - k3s on
your own nodes or managed Kubernetes - the same `terraform/` module installs
onto whatever your kubeconfig points at, and
[docs/k3s-node-setup.md](docs/k3s-node-setup.md) covers the nodes; no skill
walks that path yet.

Outside a Codespace you need a Docker engine on your machine. Set it up on the
host before you open the container: Docker Desktop, or colima on macOS without
Desktop. [.devcontainer/README.md](.devcontainer/README.md#choosing-the-docker-daemon)
says how, and when to open `.devcontainer/host-docker/devcontainer.json`
instead of the default Docker-in-Docker config (a Codespace keeps the default).

**Docker Engine 29 and later** turn on the containerd image store, which breaks
k3d on some hosts: `k3d cluster create` succeeds, then `kubectl get nodes` stays empty
and the node log loops on `Waiting for containerd startup`. Turn the image
store off (`"features": {"containerd-snapshotter": false}` in
`/etc/docker/daemon.json`, then restart Docker), or use the Docker Desktop
toggle.

## Prerequisites

- Linux or macOS with Docker, and [mise](https://mise.jdx.dev) for
  pinned tools (`mise.toml`; `curl https://mise.run | sh`, `mise trust`,
  `mise install`). See
  [docs/development-environment.md](docs/development-environment.md).
- Path B or `examples/complete/`: an age key for SOPS. Secrets are not
  included; you create your own.
- For the production-style setup: a Kubernetes cluster (k3s), Tailscale, and
  S3-compatible storage for backups. See
  [docs/k3s-node-setup.md](docs/k3s-node-setup.md) and
  [docs/object-storage.md](docs/object-storage.md).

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
| Object storage for backups | [docs/object-storage.md](docs/object-storage.md) |
| Architecture decisions | [docs/decisions/](docs/decisions/) |
| Terraform Kubernetes best practices | [docs/best-practices/terraform-k8s.md](docs/best-practices/terraform-k8s.md) |

## Contributing and security

- Contribution workflow and commit conventions: [AGENTS.md](AGENTS.md).
- Report vulnerabilities privately, as described in [SECURITY.md](SECURITY.md).

## License

MIT. See [LICENSE](LICENSE).
