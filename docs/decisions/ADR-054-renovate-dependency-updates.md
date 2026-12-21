# ADR-054: Dependency updates via Renovate, reviewed by the owner

- Status: Proposed
- Date: 2026-12-21
- Deciders: owner
- Related:
  - [ADR-002](ADR-002-argocd-gitops-minimal-terraform.md) (Argo CD owns day-2 charts; Terraform owns `helm_release` pins)
  - [ADR-003](ADR-003-two-command-platform-bootstrap.md) (platform Helm rows in `features.yaml` are reference-only while Terraform owns the release)
  - [ADR-005](ADR-005-sops-in-cluster.md) (a Renovate token is a secret; it does not go in Git)
  - [ADR-033](ADR-033-prefer-git-over-runtime-scripts.md) (version bumps land as Git commits, not runtime writes)
  - [ADR-034](ADR-034-public-homelab-repo.md) (this repo is the public module; no secrets go into `renovate.json5`)
  - [ADR-046](ADR-046-bootstrap-cli.md) (Accepted; Phase 1 still names a future `renovate.json` and a hosted GitHub App for `cli/atlas`)
  - [ADR-052](ADR-052-eso-sops-provider.md) (ESO cutover; this number is taken — Renovate is **not** ADR-052)
  - Source proposal: [k8s-homelab PR 198](https://github.com/vymarkov/k8s-homelab/pull/198) (unmerged; that tree numbered the same text ADR-052)

## Context

Chart, provider and tool versions are pinned by hand in `terraform/*.tf`
(`helm_release` versions and `required_providers`), `argocd/config/features.yaml`
(`chartVersion`), `.devcontainer/`, `mise.toml` / `mise.lock`, and one image
`mise.toml` under `images/hermes-vaultwarden-source/`. Nothing reports drift.

The earlier proposal assumed a hosted Renovate GitHub App on
`vymarkov/k8s-homelab`. Canonical Git for this tree is Forgejo
(`origin` → `https://forgejo.tailc64409.ts.net/vymarkov/homelab.git`). GitHub
`vymarkov/homelab` is a separate public remote. ADR-051 (mise replaces Devbox)
is **not** on this `master`; the live pins are read from `mise.toml` itself.

The owner wants a bot that opens weekly pull requests for those pins. Merging
stays with the owner ([`.agents/coder.md`](../../.agents/coder.md): merge only
on explicit owner approval).

### Findings (checked 2026-12-21)

- **Repo and remotes.** `origin/master` is `dcd758d`. Highest ADR on `master`
  is ADR-053. Open Forgejo PR
  [#2](https://forgejo.tailc64409.ts.net/vymarkov/homelab/pulls/2) holds
  ADR-037 and does not raise the max. Next free number is **ADR-054**.
  GitHub `vymarkov/homelab` `master` is `d6b5834` (`chore(release): 0.5.1`),
  **ahead of** Forgejo `master`. `gh api repos/vymarkov/homelab` reports
  `mirror_url: null` (not a GitHub mirror object). Argo CD
  (`argocd/root-app.yaml`) still clones
  `https://github.com/vymarkov/homelab.git`.
- **Hosted Mend / edition.** [Mend Renovate Cloud-hosted](https://docs.renovatebot.com/mend-hosted/overview/)
  (docs 45.47.1) lists GitHub, GitLab, Bitbucket Cloud and Azure DevOps.
  Forgejo is absent. [Running Renovate](https://docs.renovatebot.com/getting-started/running/)
  lists Mend Community Cloud as GitHub.com and Bitbucket Cloud; Mend
  self-hosted CE/EE as GitHub, GitLab and Bitbucket Data Center. Community
  Cloud is free for public and private GitHub repos
  ([Marketplace](https://github.com/marketplace/renovate)). The GitHub App
  **cannot** open pull requests on Forgejo `vymarkov/homelab`. A GitHub-only
  install would open PRs on the GitHub remote, which is not `origin` and is
  currently on a different commit.
- **Forgejo platform (OSS CLI).** [Forgejo platform docs](https://docs.renovatebot.com/modules/platform/forgejo/)
  (45.47.1): Renovate OSS supports `platform=forgejo` with a PAT
  (`repo` read/write, `user` read, `issue` read/write on Forgejo ≥ 1.20).
  The PAT is administrator config, not repo config. Forgejo here is on the
  tailnet (`forgejo.tailc64409.ts.net`); the unauthenticated
  `/api/v1/version` call returned `Only signed in user is allowed to call APIs`.
  Mend-hosted runners are not on this tailnet.
- **CLI used for this check.** `ghcr.io/renovatebot/renovate:latest` =
  **45.47.1**. `renovate-config-validator --strict` passed.
  `--dry-run=extract` on this tree with the updated `renovate.json5`:
  dockerfile 1 file, mise 2 files / 16 deps, terraform 14 files / 42 deps,
  regex 3 files / 15 deps (14 `chartVersion` rows + the `0.1.2` local).
  Lookup without a GitHub token skipped mise tools (`github-token-required`).
- **Native Terraform `helm_release`.** The
  [terraform manager](https://docs.renovatebot.com/modules/manager/terraform/)
  now extracts `helm_release` versions, including OCI charts. Extract of the
  old k8s-homelab regex config on this tree **duplicated** those pins
  (native + regex). `renovate.json5` in this PR drops the Terraform Helm
  regexes and keeps regex only for `features.yaml` and the local chart pin
  below.
- **Terraform `helm_release` on this tree.** Literal versions: `argo-cd`
  9.3.7, `sops-secrets-operator` 0.22.0, `cluster` 0.8.1, `app-template`
  4.6.2 (OCI), `external-secrets` 3.0.0. `eso-sops-provider` uses
  `version = local.eso_sops_provider_chart_version`; extract records
  `currentValue` `${local.eso_sops_provider_chart_version}` against
  `ghcr.io/vymarkov/charts/eso-sops-provider`. The literal is
  `eso_sops_provider_chart_version = "0.1.2"`; the image tag local is
  `v0.1.2`. `tailscale-operator` has no `version`. `garage` is a local
  chart path.
- **`required_providers`.** Eleven providers in `terraform/providers.tf`,
  most with `~>` ranges; `helm` is exact `3.1.1`. Lock file
  `terraform/.terraform.lock.hcl` is present. Terraform manager can update
  that lock file ([terraform manager](https://docs.renovatebot.com/modules/manager/terraform/)).
  Default `rangeStrategy: auto` updates the lock file inside a `~>` range
  and rewrites the constraint when a new major appears. The same manager
  also extracts Kubernetes images, Coder template modules and
  `required_version`; those depTypes are disabled in `renovate.json5` so
  the first PRs stay on providers and Helm charts.
- **`features.yaml`.** 14 `chartVersion` rows: 11 HTTPS `chartRepo`, 3
  host-only OCI (`code.forgejo.org`, `ghcr.io` ×2). Overlay files
  `features.k3d.yaml` and `features.prod.yaml` have no `chartVersion`.
- **`.devcontainer`.** Runtime image is
  `ghcr.io/vymarkov/homelab/devcontainer:master` (mutable tag). Features
  live in `devcontainer.build.json`. Dockerfile base
  `mcr.microsoft.com/devcontainers/typescript-node:26-bookworm`. Default
  dockerfile patterns also match `backstage/Dockerfile` and
  `images/*/Dockerfile`. `managerFilePatterns` only adds to defaults, so
  this config sets dockerfile `ignorePaths` for `backstage/Dockerfile` and
  `images/**/Dockerfile`.
- **mise.** Root `mise.toml` pins 15 tools; extract reads `lockedVersion`
  from `mise.lock`. A second file
  `images/hermes-vaultwarden-source/mise.toml` pins
  `github:bitwarden/clients` `cli-v2026.6.0`. Lookup without a GitHub token
  skips those deps (`github-token-required`). The
  [mise manager](https://docs.renovatebot.com/modules/manager/mise/)
  updates `mise.lock` by running `mise lock`. Safe mode (`MISE_SAFE=1`)
  needs mise ≥ 2026.7.12; this repo sets `min_version = "2026.12.0"`. If
  the Renovate runtime cannot use safe mode, a self-hosted admin must allow
  `mise` in `allowedUnsafeExecutions` or the lock file stays stale.
- **OSV.** [`osvVulnerabilityAlerts`](https://docs.renovatebot.com/configuration-options/#osvvulnerabilityalerts)
  is experimental and queries OSV only for datasources such as `npm`,
  `pypi`, `go`, `maven`. Helm, Docker, `terraform-provider` and
  `github-releases` in this scope are outside that list.
- **Forgejo labels.** [`labels`](https://docs.renovatebot.com/configuration-options/#labels)
  on Forgejo attach only labels that already exist. This PR does not create
  Forgejo labels, so `renovate.json5` sets none.
- **CI pins of the same tools.** `.github/workflows/runner-probe.yaml`
  hard-codes Terraform `1.15.0`, kubectl `1.33.3`, Helm `3.19.1`, k3d
  `5.9.0`. `.github/workflows/examples-minimal.yaml` sets
  `terraform_version: 1.15.0`. A mise Terraform bump fails those jobs until
  the workflows change in the same PR. Forgejo `fj actions tasks` on this
  repo returned **0 tasks** (no Actions runs recorded).
- **ADR-046.** `cli/atlas/` is **not** on this `master`. ADR-046 still says
  Phase 1 adds `renovate.json` and that the owner installs the Renovate
  GitHub App. ADR-046 decision 18 already noted Renovate can run on
  Forgejo/Gitea if the repo leaves GitHub. This ADR does not create
  `cli/atlas` and does not add a second Renovate config file. When
  `cli/atlas` lands, its managers (`gomod`, `pins.go` regex) extend **this**
  `renovate.json5`.
- **ADR-051.** Not on homelab `master`. mise pins are described from
  `mise.toml` / `mise.lock`; this PR does not copy ADR-051.

## Options

### A. Mend-hosted Renovate GitHub App on GitHub `vymarkov/homelab`

- Benefit: no PAT to operate, no scheduler in the lab.
- Cost: PRs open on GitHub, not on Forgejo `origin`. GitHub `master` is
  currently a different commit. The App cannot write Forgejo. Rules out
  "canonical Git is Forgejo".

### B. Renovate OSS with `platform=forgejo` (recommended once the owner picks a host)

- Benefit: PRs open on the canonical repo. Official Forgejo support.
- Cost: a Forgejo PAT (ADR-005 if stored for automation), a GitHub.com
  token for changelog/API rate limits
  ([Running Renovate](https://docs.renovatebot.com/getting-started/running/)),
  and a scheduler the lab operates. Mend-hosted does not offer this path.
  The runner must reach `forgejo.tailc64409.ts.net`.

### C. Dependabot

- Benefit: built into GitHub.
- Cost: GitHub-only; no `features.yaml` `chartVersion` support; same
  canonical-Git problem as A.

### D. Do nothing

- Benefit: no new token, no new PRs.
- Cost: pins keep drifting.

## Decision

Use **Renovate** (not Dependabot) to propose the pin updates below.
**Where the bot runs is open question 1.** This draft does **not** choose
the hosted GitHub App: that App cannot open PRs on Forgejo.

Until the owner answers question 1, nobody installs an App, stores a PAT,
or starts a scheduler. `renovate.json5` is the proposed repo config only.

Repo rules in `renovate.json5`:

1. **Schedule:** weekly, `before 6am on monday`. At most 3 open PRs.
2. **Grouping:** Terraform providers; Terraform Helm charts (native
   `helm_release` plus the eso-sops-provider local pin); Argo CD
   `features.yaml` rows; `.devcontainer`; mise pins (root and the Hermes
   image file).
3. **Automerge:** none. Every Renovate PR waits for the owner.
4. **Major updates:** dashboard approval, never automerged.
5. **Scope:** managers `terraform`, `devcontainer`, `dockerfile` (other
   Dockerfiles ignored), `mise`, `custom.regex` (`features.yaml` and the
   eso-sops-provider local). GitHub Actions, Coder templates and Kubernetes
   images in Terraform stay out (open questions).
6. **Argo CD chart:** every `argo-cd` chart update waits for dashboard
   approval.
7. **`osvVulnerabilityAlerts`:** left on; Findings record that it does not
   cover the datasources in this scope.

Renovate does not change the `:master` devcontainer tag (open question 3).

[ADR-046](ADR-046-bootstrap-cli.md) stays Accepted. Its Phase 1 line that
"the owner installs the Renovate GitHub App" is **deferred** to question 1
and to the later `cli/atlas` implementation. This ADR does not rewrite
ADR-046.

## Consequences

- After hosting is chosen and the config is on `master`, bumps arrive as
  branches and PRs on **that** Git host. Merging always needs the owner.
- Helm bumps from `features.yaml` touch rows Argo CD reads; review
  `argocd app diff` before merge (`testing-app-changes`). Terraform
  `helm_release` bumps change live releases; run `terraform plan` from the
  consumer root module, not from `terraform/`.
- A mise Terraform / kubectl / Helm / k3d bump must update
  `runner-probe.yaml` and `examples-minimal.yaml` in the same PR.
  `kubectl` should stay within one minor of the cluster version.
- An `eso-sops-provider` chart bump must keep
  `eso_sops_provider_image_tag` in step (`v` + chart version today).
- If the first mise PR leaves `mise.lock` stale, run `mise lock` on the
  branch before merge.
- No cluster resource changes in this PR, so no k3d sandbox proof is
  required for the ADR text. Evidence is the validator and extract below.
- Auth and OIDC: none for the bot. A PAT, if question 1 needs one, is an
  owner-held secret.

## Open questions for the owner

1. **Where Renovate runs, and on which Git host it opens PRs.**
   - A: Mend-hosted GitHub App on GitHub `vymarkov/homelab` — no lab
     scheduler; PRs land on GitHub, not Forgejo `origin`; GitHub `master`
     is currently `d6b5834` vs Forgejo `dcd758d`. Rules out Forgejo as
     the PR target.
   - B: Renovate OSS, `platform=forgejo`, against
     `forgejo.tailc64409.ts.net` — PRs on the canonical repo; needs a PAT,
     a GitHub.com token for API limits, a host that can reach the tailnet,
     and a schedule. Where that process runs (owner machine, CI, cluster)
     is part of this answer.
   - C: defer Renovate until Git remotes and Argo CD `repoURL` agree —
     no bot until then.
   - Something else: owner's answer
   - Recommendation: **B**, because canonical Git is Forgejo and Mend
     hosted does not support Forgejo. Do not pick A silently.

2. **Devcontainer patch automerge.** Config keeps `automerge: false`.
   - A: automerge devcontainer patches after checks — no owner step;
     rules out "owner merges every change".
   - B: owner merges every Renovate PR.
   - Something else: owner's answer
   - Recommendation: **B** (matches `.agents/coder.md`).

3. **`devcontainer.json` image tag.**
   `ghcr.io/vymarkov/homelab/devcontainer:master` is mutable.
   - A: leave `:master`.
   - B: pin a digest or version so Renovate can bump it; prebuild must
     publish that tag.
   - Something else: owner's answer
   - Recommendation: **A** for now; **B** in a later PR.

4. **Pins Renovate still does not edit.** Feature option versions in
   `devcontainer.build.json`, `EGET_VERSION` / `STARSHIP_VERSION` in
   `.devcontainer/Dockerfile`, `eso_sops_provider_image_tag`.
   - A: add regex managers for the semver-shaped ones.
   - B: leave manual.
   - Something else: owner's answer
   - Recommendation: **B** now; add **A** later for the `*_VERSION` args
     and the provider image tag.

5. **Tailscale operator chart.** `terraform/tailscale.tf` has no `version`.
   - A: pin a version, then Renovate can track it.
   - B: leave floating.
   - Something else: owner's answer
   - Recommendation: **A**.

6. **Widen scope later.** GitHub Actions, other Dockerfiles, Coder
   template modules, Kubernetes images in Terraform.
   - A: enable those managers/depTypes, extra groups.
   - B: keep the first-month scope in `renovate.json5`.
   - Something else: owner's answer
   - Recommendation: **B**; revisit after the first weekly batch.

## Test plan

No cluster change. Evidence for this ADR:

- `renovate-config-validator` on `renovate.json5`.
- Renovate 45.47.1 `--dry-run=extract` on this tree: native
  `helm_release` pins, 14 `features.yaml` rows, both mise files, no
  duplicate Terraform Helm regex hits.
- Lookup without a GitHub token is incomplete (`github-token-required`);
  a later run with a token records proposed bumps.
- After the owner answers question 1 and the bot is allowed to run: the
  dependency dashboard lists the groups above, and the first weekly run
  opens PRs on the chosen Git host. Attach that link to the implementation
  PR.
- k3d: not required for this docs+config proposal. Required later if a
  merged chart bump changes a live Helm release.
