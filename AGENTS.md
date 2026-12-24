# AGENTS.md — k8s-homelab

Agent guidance for working in this repository.

Homelab Kubernetes infrastructure managed with Terraform, ArgoCD, and k3s.
It targets any k3s cluster reachable via your kubeconfig or over Tailscale;
the owner's deployment specifics live in the private `homelab-infra` repo.
Secrets are encrypted with SOPS + age.

**Read before you work on these areas** (lazy-loaded detail, moved out of this file):

| Topic | File |
| --- | --- |
| First-time cluster setup: CLIs, Tailscale, fork, SOPS + age secrets (skill) | [.agents/skills/setup-cluster/SKILL.md](.agents/skills/setup-cluster/SKILL.md) |
| Rebuilding a `homelab-sandbox-*` from zero: `.env` secrets, stale tailnet names, provision, verify (skill) | [.agents/skills/rebuilding-sandbox/SKILL.md](.agents/skills/rebuilding-sandbox/SKILL.md) |
| Toolchain, Docker engine per environment, Proxmox `pmx`, Cursor CLI | [docs/agents/environment.md](docs/agents/environment.md) |
| Argo CD apps, `root` field-manager conflict recovery, SSO, MCP | [docs/agents/argocd.md](docs/agents/argocd.md) |
| Shared `platform-apps` / `platform-system` review checklist (ADR-019) | [docs/agents/shared-namespaces.md](docs/agents/shared-namespaces.md) |
| Day-2 secret exceptions (Backstage, Verdaccio, ARC runners, Hermes, T3 relay) | [docs/agents/secret-exceptions.md](docs/agents/secret-exceptions.md) |
| Cluster prerequisites (HPA/metrics-server, known cases table) | [docs/agents/cluster-prereqs.md](docs/agents/cluster-prereqs.md) |
| Writing or updating an ADR: number, shape, edition / Reloader / OIDC content; the rollout plan an ADR implementation PR needs before merge (skill) | [.agents/skills/writing-an-adr/SKILL.md](.agents/skills/writing-an-adr/SKILL.md) |
| Local k3d cluster and Tailscale certificate (Let's Encrypt) limits | [docs/agents/tailscale-certificates.md](docs/agents/tailscale-certificates.md) |
| Sandbox testing: cluster selection, agent rules | [docs/agents/sandbox-testing.md](docs/agents/sandbox-testing.md) |
| Changing or rotating app secrets, DB URIs, Reloader annotations (skill) | [.agents/skills/changing-app-secrets/SKILL.md](.agents/skills/changing-app-secrets/SKILL.md) |
| Adding an app, operator or Helm chart: decisions, reference to copy, easy-to-miss touchpoints (skill) | [.agents/skills/adding-an-app/SKILL.md](.agents/skills/adding-an-app/SKILL.md) |
| PostgreSQL backup work: paths to verify before calling it done | [docs/agents/postgresql-backups.md](docs/agents/postgresql-backups.md) |
| Proving an app change on k3d, PR evidence, post-merge sandbox reset (skill) | [.agents/skills/testing-app-changes/SKILL.md](.agents/skills/testing-app-changes/SKILL.md) |
| Commit subjects, `[skip ci]`, pushing and asking for review (skill) | [.agents/skills/committing-and-pushing/SKILL.md](.agents/skills/committing-and-pushing/SKILL.md) |
| Choosing a subagent's model: classes, concrete IDs, fallbacks | [docs/agents/model-choice.md](docs/agents/model-choice.md) |
| Owner process: ADR-first pipeline, owner's go, merge approval, secrets, `STATUS:` reports (`coder` agent; see invoke table in that file for Claude Code, OpenCode, Cursor, Codex) | [.agents/coder.md](.agents/coder.md) |

Skills own **procedures**; docs own **facts, inventories and public setup**.
Do not copy a skill's steps into a doc — link the skill and keep only what the
doc itself has to state.

## Toolchain

All tools are pinned in `mise.toml` (+ `mise.lock`); run commands (Terraform
included) with `mise exec --` or in an activated shell. Docker engine startup differs per
environment: [docs/agents/environment.md](docs/agents/environment.md).

## Local Kubernetes testing

A change to an app is **not done** until it is proven on the reused k3d
sandbox with evidence in the PR, and after merge the sandbox points back at
`master`. Procedure (state checkout, `env`, branch override, stop conditions,
evidence template, post-merge reset): the
[`testing-app-changes`](.agents/skills/testing-app-changes/SKILL.md) skill.
Reference (cluster selection, agent rules):
[docs/agents/sandbox-testing.md](docs/agents/sandbox-testing.md).

For cluster setup, order of operations, and commands:
[k3d-dev-cluster.md](docs/k3d-dev-cluster.md). For UI login checks:
[docs/testing/ui-checks.md](docs/testing/ui-checks.md).

## Environment setup

1. Copy `.env.example` → `.env` and fill in values (never commit `.env`).
2. `terraform/` is a reusable module and declares **no backend** (issue #124).
   State/backend config (e.g. Neon `pg`, with `PG_CONN_STR`) lives in the root
   module of each deployment, not here.
3. Prod tfvars and secrets live in the private `homelab-infra` repo, not here.
4. Run `init`/`plan`/`apply` from a root module that consumes `terraform/`
   (e.g. `examples/complete/`, or the private deployment repo), not from
   `terraform/` itself. `terraform -chdir=terraform validate` needs
   `init -backend=false`.

## Secrets

- Prod tfvars (SOPS-encrypted) live in the private `homelab-infra` repo. A
  decrypted `terraform.tfvars` is gitignored — never commit it.
- age keys live in `~/.config/sops/age/keys.txt` locally; in CI use the
  `SOPS_AGE_KEY` GitHub Actions secret.
- Exception: `examples/disaster-recovery/.env` is **committed on purpose** with
  fixed, non-production DR test keys (Garage/S3 plus its AWS aliases). It is
  the single source for Compose `env_file`, Just `dotenv-load`, and the DR
  scripts. Never put real credentials there.

### App secrets, database URIs, Reloader (hard rules)

- **ADR-005:** app secrets go only through encrypted `SopsSecret` CRs; never
  a password, key or token in Helm values, ConfigMaps or Terraform. Exceptions
  are closed ([docs/agents/secret-exceptions.md](docs/agents/secret-exceptions.md));
  ask before adding one.
- **Database:** every app gets PostgreSQL as **one full URI** in one Secret
  key; host, port, user and database appear nowhere else. Ask before an
  exception.
- **ADR-015:** a workload that reads a Secret or ConfigMap carries Reloader
  annotations on its own metadata listing **every** one it reads.

Procedure (adding a key, rotating a DB password, new SopsSecret, enumerating
the Reloader list): the
[`changing-app-secrets`](.agents/skills/changing-app-secrets/SKILL.md) skill.

## Terraform conventions

Read [docs/best-practices/terraform-k8s.md](docs/best-practices/terraform-k8s.md)
before editing `terraform/`. Hard rules:

- Every `helm_release` and its dependent resources are gated by one
  `<component>_enabled` variable (default `false`); never hardcode `count`.
- `create_namespace = true` on `helm_release`; no separate
  `kubernetes_namespace` except the
  [listed exceptions](docs/best-practices/terraform-k8s.md#exception).
- Shared namespaces (ADR-019): reference
  `kubernetes_namespace_v1.platform_apps.metadata[0].name`, never a literal,
  and run [docs/agents/shared-namespaces.md](docs/agents/shared-namespaces.md)
  for every change there.
- Any change under `helm/charts/**` bumps that chart's `Chart.yaml` `version`;
  never pin `helm_release.version` for a local chart.

### Examples wrappers (hard rule)

**`examples/complete/` always enables apps by default**: a literal
`foo_enabled = true` in `examples/complete/main.tf`, never a new wrapper
variable. **Ask the human before adding any `variable` block under
`examples/`.** Exceptions and details: the
[`adding-an-app`](.agents/skills/adding-an-app/SKILL.md) skill.

### Pocket ID per-app gate (issue #109)

Pocket ID groups and clients are `pocket-id-operator` CRs, not Terraform
resources (ADR-037). An app carries its own group and client CR in its own
values (app-template `rawResources`, the chart's extra-objects list, a local
wrapper chart that vendors the upstream one — `helm/charts/litellm`, or the
roster ApplicationSet's `templatePatch` — hermes) and its row sets
`waitForCrds: "true"`. Argo CD and Homepage are the last clients in
`helm/charts/pocket-id-clients/values.yaml` plus `local.pocketid_clients` in
`terraform/argocd.tf` — never add a new one there (owner decision,
2026-12-24); a chart that cannot carry its CRs runs on `app-template`. Pocket
ID OIDC itself is always on. Never a `pocketid_*` resource
or a Terraform-seeded `*-oidc` Secret. Details: the
[`adding-an-app`](.agents/skills/adding-an-app/SKILL.md) skill.

## Adding an app

Adding an app, operator or Helm chart (Argo row or Terraform `helm_release`,
namespace choice, secrets, database, OIDC, Homepage tile, CI allowlists):
follow the [`adding-an-app`](.agents/skills/adding-an-app/SKILL.md) skill,
then prove it with
[`testing-app-changes`](.agents/skills/testing-app-changes/SKILL.md).

## ArgoCD applications

Full detail (bootstrap, `root` SSA recovery, SSO, MCP):
[docs/agents/argocd.md](docs/agents/argocd.md). Hard rules:

- Change `root` only through Git/Terraform; a live `kubectl patch` / `edit`
  breaks the next apply (field-manager conflict; recovery in the doc).
- **Prefer Git over scripts for GitOps state** (ADR-033): edit a committed
  file and let Terraform/Argo apply it; runtime `kubectl`/`yq`/`patch`
  mutators are a last resort, temporary, with a documented revert.
- Toggle day-2 apps via `enabled` in `argocd/config/features.yaml` (or a
  profile overlay), not by deleting Application files. Keep TF-owned platform
  chart entries (`platform-sops-secrets-operator`) `enabled: "false"`.
- Do **not** reintroduce **day-2 apps** as Terraform `kubernetes_manifest`
  (CRD chicken-egg; ADR-003). The **root** Application is the only exception.

## Cluster prerequisites

Every new or newly enabled Kubernetes resource may need a cluster-side
dependency the change does not install. Check it on the live target
kubecontext; if missing, keep it off or plan an owned install. Rule and known
cases: [docs/agents/cluster-prereqs.md](docs/agents/cluster-prereqs.md).

## Cluster provisioning

The production cluster is provisioned outside this repo — tooling and cluster
config live in the private `homelab-infra` deployment repo (worker nodes join
via Tailscale:
[docs/k3s-node-setup.md](docs/k3s-node-setup.md#adding-a-k3s-worker-node-ubuntu-2404)).
Local Kubernetes is k3d (`just k3d-up`,
[docs/k3d-dev-cluster.md](docs/k3d-dev-cluster.md)), never kind; apply Terraform to it only
through `examples/complete/`, never `terraform/` directly.

## GitHub Actions

Workflows run static checks on pushes and PRs (`homepage-checks`,
`secrets-checks`, `sops-config`, `terraform-module`, `helm-charts`, and
`conventional-commits` on the PR title and commits). The only cluster job is
`dr-test.yaml`: two k3d clusters for the CNPG backup/restore test, on PRs and
`master` pushes that touch the DR paths, on the self-hosted `k3d-runner`, only
when the repository variable `ENABLE_DR_TEST` is `true`; it needs the
`SOPS_AGE_KEY` repository secret. No workflow runs your app on a cluster —
that is the [`testing-app-changes`](.agents/skills/testing-app-changes/SKILL.md)
skill.

Forks run workflows via repository Variables (`RUNNER_LABEL`, `ENABLE_*`); never
hard-code `gha-runners`, `k3d-runner` or an owner in `.github/workflows/`
(`scripts/check-fork-safe-workflows.sh` enforces it). See
[docs/forking.md](docs/forking.md).

Commits, `[skip ci]` and review readiness: the
[`committing-and-pushing`](.agents/skills/committing-and-pushing/SKILL.md)
skill. Hard rules: one task is one PR, its ordered steps are commits in it;
a PR that changes more than docs goes to review on a head commit whose CI ran
and passed; a docs-only PR carries `[skip ci]`, head included.

## What NOT to do

Beyond the hard rules above:

- Do not commit `.env`, `terraform.tfvars`, or any decrypted secrets
  (exception: the fixed test-only `examples/disaster-recovery/.env`).
- Do not add Mullvad exit node IPs to reusable Terraform modules.
- Do not recreate the k3d cluster, or delete or rename a Tailscale Ingress, to
  get a clean state ([docs/agents/tailscale-certificates.md](docs/agents/tailscale-certificates.md)).
  Exception, owner-approved: the `rebuilding-sandbox` skill's prune step
  deletes offline devices and renames online `-N` devices of a sandbox it is
  rebuilding, after a dry run the owner reads.
