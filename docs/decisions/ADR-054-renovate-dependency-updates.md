# ADR-054: Dependency updates via Renovate, reviewed by the owner

- Status: Proposed
- Date: 2026-12-21
- Deciders: owner
- Related:
  - [ADR-002](ADR-002-argocd-gitops-minimal-terraform.md) (Argo CD owns day-2 charts; Terraform owns `helm_release` pins)
  - [ADR-003](ADR-003-two-command-platform-bootstrap.md) (platform Helm rows in `features.yaml` are reference-only while Terraform owns the release)
  - [ADR-005](ADR-005-sops-in-cluster.md) (in-cluster SOPS today; a Renovate token is a secret and does not go in Git)
  - [ADR-032](ADR-032-semantic-release-changelog.md) (conventional commits; `fix:` cuts a patch release)
  - [ADR-033](ADR-033-prefer-git-over-runtime-scripts.md) (version bumps land as Git commits, not runtime writes)
  - [ADR-034](ADR-034-public-homelab-repo.md) (this repo is the public module; no secrets go into `renovate.json5`)
  - [ADR-043](ADR-043-forgejo-deploy.md) (Forgejo deploy; Actions and any runner pool are out of scope)
  - [ADR-046](ADR-046-bootstrap-cli.md) (Accepted; Phase 1 names a future `renovate.json` and a hosted GitHub App for `cli/atlas`; this decision now matches it)
  - [ADR-052](ADR-052-eso-sops-provider.md) (Accepted; supersedes ADR-005 after the N+1 cutover; in-cluster secret path if the bot later runs in the cluster)
  - [ADR-053](ADR-053-hermes-vaultwarden-secrets.md) (Hermes `bw` pin, OSS asset, and GPLv3 licence files move together)
  - Source proposal: [k8s-homelab PR 198](https://github.com/vymarkov/k8s-homelab/pull/198) (unmerged; that tree numbered the same text ADR-052)

## Context

Chart, provider and tool versions are pinned by hand in `terraform/*.tf`
(`helm_release` versions and `required_providers`), `argocd/config/features.yaml`
(`chartVersion`), `.devcontainer/`, `mise.toml` / `mise.lock`, and one image
`mise.toml` under `images/hermes-vaultwarden-source/`. Nothing reports drift.

The earlier proposal assumed a hosted Renovate GitHub App on
`vymarkov/k8s-homelab`. This repository is `vymarkov/homelab`: `origin` is
Forgejo (`https://forgejo.tailc64409.ts.net/vymarkov/homelab.git`) and GitHub
`vymarkov/homelab` is a separate public remote. Argo CD still clones GitHub
(`argocd/root-app.yaml`). ADR-051 (mise replaces Devbox) is **not** on this
`master`; the live pins are read from `mise.toml` itself.

The owner wants a bot that opens weekly pull requests for those pins. Merging
stays with the owner ([`.agents/coder.md`](../../.agents/coder.md): merge only
on explicit owner approval), except the devcontainer patch automerge the
owner chose in Q2=A. On 2026-12-24 the owner answered the intake: use the
Mend-hosted GitHub App on GitHub (Q1=A) and make Forgejo a pull mirror from
GitHub (Q7=B). GitHub is therefore the upstream for Renovate PRs and Argo CD
deploys from it; the Forgejo remote follows GitHub.

### Findings (checked 2026-12-24)

- **Repo and remotes.** Forgejo `origin/master` is `6d934a4`
  (merge of [#2](https://forgejo.tailc64409.ts.net/vymarkov/homelab/pulls/2),
  ADR-037 Accepted). GitHub `vymarkov/homelab` `master` is still
  `ade2009`. `git merge-base --is-ancestor github/master origin/master`
  succeeds, and
  `git rev-list --left-right --count origin/master...github/master` is
  `13 0`: Forgejo is 13 commits ahead. The two `master` branches matched
  at `ade2009` after
  [#7](https://forgejo.tailc64409.ts.net/vymarkov/homelab/pulls/7)
  and release 0.7.0; that gap reopened when PR #2 merged on Forgejo.
  `gh api repos/vymarkov/homelab` still reports
  `mirror_url: null`, so any match is a snapshot, not a continuous
  mirror. Highest ADR on `master` is ADR-055. The only open Forgejo PR
  on 2026-12-23 is this PR
  [#3](https://forgejo.tailc64409.ts.net/vymarkov/homelab/pulls/3) (ADR-054).
  [#2](https://forgejo.tailc64409.ts.net/vymarkov/homelab/pulls/2) (ADR-037),
  [#4](https://forgejo.tailc64409.ts.net/vymarkov/homelab/pulls/4)
  (ADR-055),
  [#5](https://forgejo.tailc64409.ts.net/vymarkov/homelab/pulls/5)
  (ADR-047),
  [#6](https://forgejo.tailc64409.ts.net/vymarkov/homelab/pulls/6)
  and
  [#7](https://forgejo.tailc64409.ts.net/vymarkov/homelab/pulls/7)
  (ADR-055 implementation) have merged. Next free number is
  **ADR-056**. Live Argo CD `root`
  on prod and on the k3d sandbox clones
  `https://github.com/vymarkov/homelab.git` (`argocd/root-app.yaml`). A merge
  on Forgejo does not deploy until GitHub `master` moves. ADR-043 (still
  Proposed) made Forgejo primary for `vymarkov/dotfiles` and said other
  repositories stay on GitHub; this tree's `origin` is Forgejo anyway.
- **Hosted Mend / edition.** [Mend Renovate Cloud-hosted](https://docs.renovatebot.com/mend-hosted/overview/)
  (docs 45.48.3) lists GitHub, GitLab, Bitbucket Cloud and Azure DevOps.
  Forgejo is absent. Community Cloud is a free tier for public and private
  repositories on those platforms. [Running Renovate](https://docs.renovatebot.com/getting-started/running/)
  lists Mend self-hosted CE/EE as GitHub.com, GitHub Enterprise Server,
  GitLab.com, GitLab Self-Managed and Bitbucket Data Center. The GitHub App
  **cannot** open pull requests on Forgejo `vymarkov/homelab`. A GitHub-only
  install would open PRs on the GitHub remote. Merging those PRs while
  Forgejo stays ahead would diverge the two `master` branches until the
  Forgejo remote follows GitHub. The owner chose that follow direction in
  Q7=B (Forgejo pull mirror from GitHub).
- **Forgejo platform (OSS CLI).** [Forgejo platform docs](https://docs.renovatebot.com/modules/platform/forgejo/)
  (45.48.3): Renovate OSS supports `platform=forgejo` with a PAT:
  `repo` read/write, `user` read, `issue` read/write, and `organization`
  read, on Forgejo ≥ 1.20. The PAT is administrator config, not repo config.
  [Forgejo 15 token scopes](https://forgejo.org/docs/v15.0/user/token-scope/):
  a "Specific repositories" token may carry only `repository` and `issue`
  scopes, so it cannot satisfy `user` read. The token must be account-wide
  on its user. A dedicated bot user with write access to this repo only
  keeps that blast radius off the owner account. `master` branch protection
  on this Forgejo repo is unchecked. Forgejo here is on the tailnet
  (`forgejo.tailc64409.ts.net`); the unauthenticated `/api/v1/version` call
  returned `Only signed in user is allowed to call APIs`. Mend-hosted
  runners are not on this tailnet. [Running Renovate](https://docs.renovatebot.com/getting-started/running/)
  also asks a non-GitHub platform to set `RENOVATE_GITHUB_COM_TOKEN`.
- **Forgejo Actions.** ADR-043 leaves Forgejo Actions and any runner pool
  out of scope. On 2026-12-22 production Forgejo queued this PR's five
  checks; `action_runner` had 0 registered runners, so the jobs stayed
  Waiting. Forgejo Actions cannot host Renovate until a runner ADR lands.
  GitHub-hosted Actions cannot reach the tailnet Forgejo API.
- **CLI used for this check.** `ghcr.io/renovatebot/renovate:45.47.1`.
  `renovate-config-validator --strict` passed on the updated config.
  `--dry-run=extract` on this tree (`6d934a4` plus this PR) with that
  config: devcontainer 2 files / 14 deps, dockerfile 1 file / 3 deps,
  mise 1 file / 15 deps (root `mise.toml`; the Hermes image file is
  ignored), terraform 14 files / 42 deps, regex fileCount 3 / 16 deps
  (`features.yaml` is counted once per regex manager, plus
  `terraform/eso-sops-provider.tf`). The extra regex dep is the LiteLLM
  `chartVersion` row from ADR-047. Lookup without a GitHub token skipped
  mise tools (`github-token-required`). The default image has no `mise`
  binary; Renovate installs tools at runtime (`binarySource=install`).
- **Pocket ID v3 on this master.** ADR-055 implementation is on `ade2009`
  / v0.7.0: `argocd/apps/pocket-id/values.yaml` pins
  `ghcr.io/pocket-id/pocket-id` `v3.3.0` with a digest, and
  `terraform/providers.tf` uses official `pocket-id/pocketid` `~> 3.1`
  (locked `3.1.0`). Extract still records terraform 14 files / 42 deps.
  `renovate.json5` regex managers still cover only `features.yaml`
  `chartVersion` and the eso-sops-provider local; the Argo values image
  pin is outside that regex. `argocd/postgresql/backup.yaml` names
  cluster `postgresql` and is not a version pin. Branch-push CI on
  `conventional-commits.yaml` is a workflow trigger, not a Renovate
  manager.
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
  chart path (`skipReason: invalid-value`). Lookup on 2026-12-22 proposed
  `argo-cd` 9.3.7 → 9.7.1, `cluster` 0.8.1 → 0.9.0 and
  `sops-secrets-operator` 0.22.0 → 0.30.2 on one
  `renovate/terraform-helm-charts` branch until `argo-cd` got its own
  `groupName`. Renovate sets branch-level dashboard approval when **any**
  upgrade on the branch asks for it (`generate.js`).
- **`required_providers`.** Eleven providers in `terraform/providers.tf`,
  most with `~>` ranges; `helm` is exact `3.1.1`. Lock file
  `terraform/.terraform.lock.hcl` is present. Terraform manager can update
  that lock file. Default `rangeStrategy: auto` rewrites a constraint when
  the allowed range no longer includes the new version: lookup on
  2026-12-22 proposed `helm` `3.1.1` → `3.3.0` and `tailscale`
  `~> 0.18` → `~> 0.30`. The Pocket ID provider on this master is now
  official `pocket-id/pocketid` `~> 3.1` (extract `lockedVersion`
  `3.1.0`); the older `trozz/pocketid` `~> 2.4.2` pin is gone.
  Renovate updates only a sibling or parent
  `.terraform.lock.hcl`. `config:recommended` adds `**/examples/**` to
  `ignorePaths`, so the three example lock files that pin `helm` 3.1.1
  (`examples/{complete,minimal,onepassword}`) and
  `examples/disaster-recovery/providers.tf` (`helm` exact `3.1.1`) stay
  untouched. A throwaway copy of `examples/minimal` with the module pin
  moved to `3.3.0` failed `terraform init`: locked provider `helm` 3.1.1
  does not match constraint `3.3.0`. The same manager also extracts
  Kubernetes images, Coder template modules and `required_version`; those
  depTypes are disabled in `renovate.json5`.
  `terraform/modules/cursor-self-hosted-agents/versions.tf` is extracted.
- **`features.yaml`.** 15 `chartVersion` rows: 11 HTTPS `chartRepo`, 4
  host-only OCI (`code.forgejo.org`, `ghcr.io` ×2, `ghcr.io/berriai`
  LiteLLM `1.110.4` from ADR-047). Overlay files
  `features.k3d.yaml` and `features.prod.yaml` have no `chartVersion`.
  `platform-sops-secrets-operator` is `enabled: "false"` and marked
  reference-only while Terraform owns the release (ADR-003). The live pin
  is `terraform/sops-secrets-operator.tf`. `cluster` and `app-template`
  also appear in both Terraform and `features.yaml`.
- **`.devcontainer`.** Runtime image is
  `ghcr.io/vymarkov/homelab/devcontainer:master` (mutable tag). Features
  live in `devcontainer.build.json`. Dockerfile base
  `mcr.microsoft.com/devcontainers/typescript-node:26-bookworm`. Default
  dockerfile patterns also match `backstage/Dockerfile` and
  `images/*/Dockerfile`. `managerFilePatterns` only adds to defaults, so
  this config sets dockerfile `ignorePaths` for `backstage/Dockerfile` and
  `images/**/Dockerfile`. `.devcontainer/devcontainer-lock.json` is
  committed; the 45.47.1 devcontainer manager documents no lock-file
  update. Current `.devcontainer` pins are the mutable `:master` tag, the
  `26-bookworm` image, and feature versions; none of those is a patch
  version today.
- **mise.** Root `mise.toml` pins 15 tools; extract reads `lockedVersion`
  from `mise.lock`. The
  [mise manager](https://docs.renovatebot.com/modules/manager/mise/)
  updates `mise.lock` by running `mise lock`. Safe mode (`MISE_SAFE=1`)
  needs mise ≥ 2026.7.12; this repo sets `min_version = "2026.12.0"`. If
  the Renovate runtime cannot use safe mode, a self-hosted admin must allow
  `mise` in `allowedUnsafeExecutions` or the lock file stays stale.
  `images/hermes-vaultwarden-source/mise.toml` pins
  `github:bitwarden/clients` `cli-v2026.6.0` **and**
  `asset_pattern = "bw-oss-linux-2026.6.0.zip"`. The Dockerfile also
  hard-codes `cli-v2026.6.0` in the GPLv3 licence URL, notice and image
  label (ADR-053). The mise manager does not edit `asset_pattern` or the
  Dockerfile, so this config ignores that `mise.toml`.
- **OSV.** [`osvVulnerabilityAlerts`](https://docs.renovatebot.com/configuration-options/#osvvulnerabilityalerts)
  is experimental and queries OSV only for datasources such as `npm`,
  `pypi`, `go`, `maven`. Helm, Docker, `terraform-provider` and
  `github-releases` in this scope are outside that list.
- **Forgejo labels.** [`labels`](https://docs.renovatebot.com/configuration-options/#labels)
  on Forgejo attach only labels that already exist. This PR does not create
  Forgejo labels, so `renovate.json5` sets none.
- **CI pins of the same tools.** `images/gha-runner/smoke.sh` greps
  Terraform `1.15.0`, kubectl `1.33.3` and Helm `v3.19.1`.
  `.github/workflows/build-gha-runner-image.yml` triggers on `mise.toml` /
  `mise.lock`. `.devcontainer/devcontainer.build.json` also pins Terraform
  `1.15.0`. `.github/workflows/runner-probe.yaml` does not trigger on
  `mise.toml`. `.github/workflows/examples-minimal.yaml` path filters
  exclude `mise.toml`. `helm-charts.yaml` and `homepage-checks.yaml` do
  trigger on `mise.toml`. This lookup resolved `semanticCommits` to
  disabled (`score=0`); `renovate.json5` now sets
  `"semanticCommits": "enabled"` and `"semanticCommitType": "chore"` so
  titles match `conventional-commits.yaml` and a `fix:` commit does not
  cut a patch release (ADR-032).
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

### A. Mend-hosted Renovate GitHub App on GitHub `vymarkov/homelab` (chosen, Q1=A)

- Benefit: no PAT to operate, no scheduler in the lab. Argo CD already
  clones GitHub, so a merged GitHub PR can deploy after that remote moves.
- Cost: PRs open on GitHub, not on Forgejo `origin`. The owner chose
  Forgejo as a pull mirror from GitHub (Q7=B), so GitHub becomes the
  upstream and Forgejo follows it. Until the mirror is enabled, Forgejo
  `master` is `6d934a4` and GitHub `master` is `ade2009` (`13 0`), and
  GitHub still has `mirror_url: null`; those commits must reach GitHub
  before the mirror pulls, or Forgejo would rewind. The App cannot write
  Forgejo, and Mend-hosted runners are not on this tailnet (they do not
  need to be for a GitHub App).

### B. Renovate OSS on a tailnet host the owner already uses (not chosen)

- Benefit: PRs open on Forgejo `origin`. Official Forgejo support. No new
  cluster workload and no in-cluster secret.
- Cost: a dedicated Forgejo bot user, an account-wide PAT (`repo` write,
  `user` read, `issue` write, `organization` read), a GitHub.com token for
  changelog/API rate limits, a weekly schedule on a machine that can reach
  `forgejo.tailc64409.ts.net`, and a separate step to copy merged Forgejo
  `master` to GitHub before Argo CD deploys. Forgejo Actions cannot run
  this job today (no runner; ADR-043). Not chosen by the owner (Q1=A).

### C. Renovate OSS as an in-cluster CronJob (not chosen)

- Benefit: same Forgejo PR target as B, with the schedule inside the lab.
- Cost: everything in B, plus a SopsSecret (ADR-005 today; ADR-052
  ExternalSecret after that cutover) or a new
  [secret-exceptions.md](../agents/secret-exceptions.md) entry, Reloader
  on every Secret the CronJob reads, and the Tailscale DNSConfig / CoreDNS
  `ts.net` path ADR-052 records for pods that call a Tailscale Ingress.
  A hosting ADR would own that workload. This ADR does not add it.

### D. Dependabot

- Benefit: built into GitHub.
- Cost: GitHub-only; no `features.yaml` `chartVersion` support; same
  GitHub-remote problem as A.

### E. Do nothing

- Benefit: no new token, no new PRs.
- Cost: pins keep drifting.

## Decision

Use **Renovate** (not Dependabot) to propose the pin updates below, hosted
as the **Mend Renovate GitHub App on GitHub `vymarkov/homelab`** (owner
Q1=A). No self-hosted runner, PAT, bot user or cluster Secret is needed.
GitHub is the upstream for Renovate; the Forgejo remote becomes a **pull
mirror from GitHub** (owner Q7=B). Argo CD already clones GitHub, so a merged
PR reaches the cluster once GitHub `master` moves and Argo CD syncs.

Before enabling the Forgejo pull mirror, push the current Forgejo `master`
(`6d934a4`, 13 commits ahead of GitHub `ade2009`) to GitHub `master` so the
mirror cannot rewind or drop those commits. After the mirror is enabled, do
not merge directly on Forgejo: changes land on GitHub and the mirror pulls
them.

Repo rules in `renovate.json5` (owner answers Q2–Q6 applied):

1. **Schedule:** weekly, `before 6am on monday`. At most 3 open PRs.
2. **Grouping:** Terraform providers; Terraform Helm charts except
   `argo-cd` (native `helm_release` plus the eso-sops-provider local pin);
   `argo-cd` on its own dashboard-approved branch; Argo CD `features.yaml`
   rows; `.devcontainer`; root mise pins; GitHub Actions; Terraform modules
   and Kubernetes images.
3. **Automerge:** only `.devcontainer` patch updates after checks (Q2=A).
   Every other Renovate PR waits for the owner. This relies on GitHub branch
   protection with required status checks on `master`; configure that before
   relying on automerge.
4. **Major updates:** dashboard approval, never automerged.
5. **Scope (Q6=A widened):** managers `terraform`, `devcontainer`,
   `dockerfile` (all Dockerfiles including `backstage/` and `images/`),
   `mise` (root file only; Hermes `mise.toml` ignored), `github-actions`,
   `custom.regex` (`features.yaml` except the reference-only
   sops-secrets-operator row, and the eso-sops-provider local). Terraform
   `module` (Coder template modules) and Kubernetes image depTypes are on;
   provider blocks without versions and `required_version` stay off.
   `examples/**` is in scope: top-level `ignorePaths` repeats
   `config:recommended`'s ignores minus `**/examples/**`. Pins listed in
   Q4 stay manual.
6. **Devcontainer image (Q3=B):** pin `ghcr.io/vymarkov/homelab/devcontainer`
   to a version or digest in a follow-up change, after the prebuild publishes
   that tag; Renovate then bumps it. `:master` is not bumped by Renovate.
7. **Tailscale operator (Q5=A):** pin the `tailscale-operator` chart version
   in `terraform/tailscale.tf`; once pinned, the terraform manager tracks it.
8. **Manual pins (Q4=B):** feature versions in `devcontainer.build.json`,
   `EGET_VERSION` / `STARSHIP_VERSION` in `.devcontainer/Dockerfile`,
   `eso_sops_provider_image_tag`, and the Hermes `bw` pin with its
   `asset_pattern` and Dockerfile licence files stay manual for now.
9. **Argo CD chart:** every `argo-cd` chart update waits for dashboard
   approval and does not share a branch with other Terraform Helm charts.
10. **`osvVulnerabilityAlerts`:** left on; Findings record that it does not
    cover the datasources in this scope.
11. **Commits:** `semanticCommits` enabled, type `chore`.

[ADR-046](ADR-046-bootstrap-cli.md) stays Accepted. Its Phase 1 line that
"the owner installs the Renovate GitHub App" now matches Q1=A; `cli/atlas`
is still not on `master`, and when it lands its managers extend this same
`renovate.json5`.

## Consequences

- Once the config is on `master` and the owner installs the Mend GitHub App
  on GitHub `vymarkov/homelab`, bumps arrive as branches and PRs on GitHub.
  Devcontainer patch PRs automerge after checks once GitHub required status
  checks are configured; every other PR waits for the owner.
- GitHub is upstream and Forgejo is a pull mirror from GitHub (Q7=B).
  Enabling the mirror before pushing `6d934a4` to GitHub would rewind
  Forgejo; merging directly on Forgejo after the mirror is on would be
  overwritten. A GitHub merge moves GitHub `master`; Argo CD syncs from
  GitHub.
- Helm bumps from `features.yaml` touch rows Argo CD reads; review
  `argocd app diff` before merge (`testing-app-changes`). Terraform
  `helm_release` bumps change live releases; run `terraform plan` from the
  consumer root module, not from `terraform/`. `cluster` and
  `app-template` pins live in both Terraform and `features.yaml`; keep
  those two rows in step by hand until a later grouping change.
- A Terraform provider PR must also refresh
  `examples/{complete,minimal,onepassword}/.terraform.lock.hcl` with
  `terraform init -upgrade` and bump `examples/disaster-recovery/providers.tf`
  when `helm` or `kubernetes` constraints change. With Q6=A Renovate can
  propose the example constraint changes, but example lock files may still
  need `terraform init -upgrade`.
- Q6=A also brings GitHub Actions pins, the other Dockerfiles, Coder template
  modules and Kubernetes images in Terraform into weekly PRs. A changed
  Dockerfile or Actions pin still needs its normal CI/review; none deploys
  without a merged PR.
- A mise Terraform / kubectl / Helm bump must update
  `images/gha-runner/smoke.sh` and `.devcontainer/devcontainer.build.json`
  in the same PR. `kubectl` should stay within one minor of the cluster
  version.
- An `eso-sops-provider` chart bump must keep
  `eso_sops_provider_image_tag` in step (`v` + chart version today).
- A Hermes `bw` bump stays manual: `mise.toml`, `asset_pattern`,
  `mise.lock`, and the Dockerfile licence URL / `BW_LICENSE_SHA256` /
  notice / label (ADR-053).
- If the first mise PR leaves `mise.lock` stale, run `mise lock` on the
  branch before merge. A devcontainer feature PR must refresh
  `devcontainer-lock.json` by hand.
- No cluster resource changes in this PR, so no k3d sandbox proof is
  required for the ADR text. Evidence is the validator, extract and lookup
  below.
- Auth and OIDC: none for the bot. Q1=A needs no PAT; the GitHub App
  credentials are owner-held and never in Git. A disabled app or a dead
  schedule looks like "no updates" until someone checks the dashboard.
- Q3=B and Q5=A are follow-up code changes after this ADR merges; this PR
  does not pin the devcontainer image or the `tailscale-operator` chart.

## Owner answers (2026-12-24)

| Q | Topic | Answer |
| --- | --- | --- |
| 1 | Where Renovate runs / which Git host gets PRs | **A** — Mend-hosted GitHub App on GitHub `vymarkov/homelab` |
| 2 | Devcontainer patch automerge | **A** — automerge after checks |
| 3 | `devcontainer.json` `:master` tag | **B** — pin a digest/version; prebuild publishes the tag |
| 4 | Pins Renovate still does not edit | **B** — manual for now |
| 5 | Tailscale operator chart unpinned | **A** — pin the chart version, then Renovate tracks it |
| 6 | Widen scope | **A** — enable GitHub Actions, other Dockerfiles, Coder template modules, Kubernetes images, `examples/**` now |
| 7 | GitHub → Forgejo sync | **B** — Forgejo is a pull mirror from GitHub |

## Merge vs implementation

This ADR is still **Proposed**. Merging this PR lands the decision text and
`renovate.json5`; it does not install the app, configure the Forgejo mirror,
or make the Q3/Q5 pin changes. Explicit owner merge approval is still
required (`.agents/coder.md`).

After merge, implementation order:

1. Push Forgejo `master` (`6d934a4`) to GitHub `master` so GitHub has all
   Forgejo commits before the pull mirror pulls; then configure Forgejo as a
   pull mirror from GitHub (Q7=B).
2. Install the Mend GitHub App on GitHub `vymarkov/homelab` (Q1=A);
   credentials stay with the owner.
3. Configure GitHub branch protection / required status checks on `master`
   so devcontainer patch automerge (Q2=A) only merges on green checks.
4. Pin the devcontainer image to a version/digest and make prebuild publish
   that tag (Q3=B); then Renovate tracks it.
5. Pin the `tailscale-operator` chart version in `terraform/tailscale.tf`
   (Q5=A).
6. Later, if wanted: regex managers for feature versions, `*_VERSION` args
   and `eso_sops_provider_image_tag`; Hermes `bw` stays manual (Q4=B).

## Test plan

No cluster change. Evidence for this ADR:

- `renovate-config-validator --strict` on `renovate.json5`.
- Renovate 45.47.1 `--dry-run=extract` on this tree: native
  `helm_release` pins, 15 `features.yaml` rows, root `mise.toml` only, no
  duplicate Terraform Helm regex hits, Hermes `mise.toml` ignored; with
  Q6=A it also extracts GitHub Actions, other Dockerfiles, Terraform
  modules/Kubernetes images and `examples/**`.
- `--dry-run=lookup` without a GitHub token: `argo-cd` is not on
  `renovate/terraform-helm-charts`; provider constraint rewrites are
  recorded; mise lookup stays incomplete (`github-token-required`).
- Throwaway `examples/minimal` init with module `helm` `3.3.0` and the
  current example lock fails until `terraform init -upgrade`.
- After the owner approves merge, configures the mirror and installs the
  app: the dependency dashboard lists the groups above; a real Renovate PR
  title passes `conventional-commits.yaml`; `argo-cd` stays on its own
  dashboard-approved branch; a devcontainer patch PR automerges only after
  required checks; a provider PR updates the example locks and the
  disaster-recovery `helm` pin; `mise.lock` is regenerated; the first weekly
  run opens PRs on GitHub and the Forgejo mirror pulls them. Attach that
  link to the implementation PR.
- k3d: not required for this docs+config proposal. Required later if a
  merged chart bump changes a live Helm release.
