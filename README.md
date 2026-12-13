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

Paste the prompt into your AI agent on the machine that will run the cluster
(~30-45 min). The agent clones this repo, forks it to your GitHub account (the
setup pushes your encrypted secrets there) and installs the cluster through the
setup-cluster skill. On macOS the skill asks you to reopen the clone in the Dev
Container below, where the pinned tools already exist.

You get a local k3d cluster reachable from your tailnet with Argo CD, single
sign-on through Pocket ID, PostgreSQL and Homepage, plus the apps you pick:
Vaultwarden and Forgejo are suggested; OneTimeSecret, Verdaccio, Hermes, Coder
and Backstage are optional (the app choice needs the SOPS + age path; with
1Password you get the core only). You need a Tailscale account and one secret
store: 1Password (offered first) or SOPS + age.

```text
Clone https://github.com/vymarkov/homelab into ~/homelab on this machine (if
it is already there, use it) and work from that directory. Then set up my
homelab on a local k3d cluster: follow .agents/skills/setup-cluster/SKILL.md
step by step. Install what is missing, fork the repo to my GitHub account when
the skill needs the fork, ask me where to keep the secrets and which apps to
run, and hand me anything that needs sudo, a browser or a secret. You may
commit and push the generated encrypted files to my fork.
```

The setup stops at a local k3d cluster. For a cluster you already run - k3s on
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
- A Tailscale account, and a secret store: 1Password or an age key for SOPS.
  Secrets are not included; you create your own.
- For the production-style setup: a Kubernetes cluster (k3s), Tailscale, and
  S3-compatible storage for backups. See
  [docs/k3s-node-setup.md](docs/k3s-node-setup.md) and
  [docs/object-storage.md](docs/object-storage.md).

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
