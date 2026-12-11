# ADR-051: Replace Devbox with mise for pinned tools

- Status: Proposed
- Date: 2026-12-11
- Deciders: owner
- Related:
  - [issue #195](https://github.com/vymarkov/k8s-homelab/issues/195) (this
    work item)
  - [issue #117](https://github.com/vymarkov/k8s-homelab/issues/117) and
    [ADR-034](ADR-034-public-homelab-repo.md) (public reusable repo: a newcomer
    should not need Nix)
  - [ADR-011](ADR-011-coder-devcontainer-ghcr-prebuild.md) (devcontainer GHCR
    prebuild; its bake changes here)
  - [ADR-010](ADR-010-cursor-my-machines-dind.md) (Cursor agents on owner
    machines; `start.sh` and `.cursor/` change here)
  - [ADR-027](ADR-027-github-self-hosted-runners.md) (ARC runner image; it
    bakes Devbox today)
  - [ADR-033](ADR-033-prefer-git-over-runtime-scripts.md) (pins are committed
    values; `mise.toml` and `mise.lock` are that)
  - [ADR-045](ADR-045-opentofu-primary-iac.md) (Proposed; may swap the
    `terraform` pin for `opentofu`, same file)
  - [ADR-046](ADR-046-bootstrap-cli.md) (Proposed; a Go bootstrap binary
    removes the need for some tools in the pinned set)

## Context

`devbox.json` pins 28 packages. Devbox resolves them through Nix, so every
environment that wants the toolchain also installs Nix: the devcontainer image
(single-user Nix in `.devcontainer/Dockerfile`), the ARC runner image
(`images/gha-runner/Dockerfile`), Cursor cloud agents (`.cursor/install.sh`) and
every contributor's laptop. ADR-034 makes the repo public and reusable; asking a
newcomer to install Nix to run `terraform` is the cost this ADR removes.

The owner's scope for [issue #195](https://github.com/vymarkov/k8s-homelab/issues/195)
is to move to mise with the same versions and no bumps. This ADR records the
options, the tool-by-tool split, and what has to change. It does not decide the
items under "Open questions for the owner".

### Findings (checked 2026-12-11)

**Devbox pins today** (`devbox.json` at `origin/master` `1ceaa62`; resolved
versions from `devbox.lock`). Devbox 0.14.2 schema; the devcontainer Feature
pins Devbox `0.23.0`, and two workflows probe a `0.13.6` download, so three
Devbox versions are referenced.

| # | `devbox.json` pin | Locked version | Floating? |
|---|---|---|---|
| 1 | `terraform@1.15.0` | 1.15.0 | no |
| 2 | `kubernetes-helm@3.19.1` | 3.19.1 | no |
| 3 | `kubectl@1.33.3` | 1.33.3 | no |
| 4 | `k9s@0.50.18` | 0.50.18 | no |
| 5 | `kubectx@0.9.5` | 0.9.5 | no |
| 6 | `postgresql@16` | 16.5 | major only |
| 7 | `sops@3.11.0` | 3.11.0 | no |
| 8 | `age@1.3.1` | 1.3.1 | no |
| 9 | `argocd@3.1.9` | 3.1.9 | no |
| 10 | `yq-go@4` | 4.52.2 | major only |
| 11 | `docker-client@27.4.1` | 27.4.1 | no |
| 12 | `github:vymarkov/nvim/de6eed8…` | flake (no version) | pinned by commit |
| 13 | `zellij@0.44.1` | 0.44.1 | no |
| 14 | `github-copilot-cli@1.0.40` | 1.0.40 | no |
| 15 | `gh@2.92.0` | 2.92.0 | no |
| 16 | `git-open@3.1.0` | 3.1.0 | no |
| 17 | `cursor-cli@0-unstable-2026-04-08` | Nix snapshot | no |
| 18 | `k3d@5.9.0` | 5.9.0 | no |
| 19 | `httpie@3.2.4` | 3.2.4 | no |
| 20 | `coder@2.34.7` | 2.34.7 | no |
| 21 | `opencode@1.18.21` | 1.18.21 | no |
| 22 | `bat@0.26.1` | 0.26.1 | no |
| 23 | `util-linux@2.42.2` | 2.42.2 | no |
| 24 | `lazygit@latest` | 0.64.1 | **latest** |
| 25 | `just@latest` | 1.58.0 | **latest** |
| 26 | `go@1.24` | 1.24.13 | minor only |
| 27 | `kustomize@5.7.0` | 5.7.0 | no |
| 28 | `gomplate@4.3.3` | 4.3.3 | no |

Five pins float (`postgresql@16`, `yq-go@4`, `lazygit@latest`, `just@latest`,
`go@1.24`), so "same versions as today" needs a choice of version for them
(open question 2).

**Where Devbox is used** (`git grep -il devbox` on `origin/master`: 95 files).
By area; the hit counts include comments:

| Area | Files | What they do with Devbox |
|---|---|---|
| Root | `devbox.json`, `devbox.lock`, `.envrc`, `.gitignore`, `.dockerignore`, `README.md`, `AGENTS.md`, `justfile` (+3 more) | `.envrc` runs `devbox generate direnv --env-file .env`; `.dockerignore` re-includes both files for the image bake; `justfile` tells you to bump `gh` in `devbox.json`; `scripts/secrets-init.sh`, `scripts/check-terraform-module.sh` name `devbox`/`.devbox` |
| Devcontainer (`.devcontainer/`) | 5 files | Dockerfile installs single-user Nix, sets `PATH` to `.devbox/nix/profile`; `devcontainer.build.json` uses the `vymarkov/devcontainer-features/devbox:1` Feature (Devbox 0.23.0); `post-create.sh` runs `devbox install` when `DEVBOX_ENABLED` is set; `repair-nix-profile.sh`; README documents it |
| Cursor (`.cursor/`, `terraform/modules/cursor-self-hosted-agents/start.sh`) | 3 files | `install.sh` sources the Nix profile and runs `devbox install`; `start.sh` runs `devbox install` in the worker dir; `start-docker.sh` comment |
| ARC runner image (`images/gha-runner/`, `argocd/platform/gha-runner-scale-set/values.yaml`) | 4 files | Dockerfile installs Nix + Devbox and runs `devbox install` from the root lock; `smoke.sh` checks terraform, kubectl, helm pins and runs `devbox version`; values comment says "Devbox/DevPod/eget" |
| GitHub workflows (`.github/workflows/`) | 6 files: 3 real, 3 comment-only | Real: `build-gha-runner-image.yml` (path filter on `devbox.json`/`devbox.lock`), `devcontainer-build-and-push.yml`, `devcontainer-prebuild.yml` (both probe a Devbox 0.13.6 release download). Comment only: `homepage-checks.yaml`, `secrets-checks.yaml`, `sops-config.yaml` ("version matches devbox.json") |
| Agent instructions | `.agents/skills/` (4 skills), `.github/copilot-instructions.md`, `docs/agents/` (4 files) | `devbox run --` and `devbox shell` instructions |
| Docs and examples | 13 other `docs/` files, `examples/complete/README.md`, `examples/onepassword/README.md` | `devbox run -- <cmd>` in commands to copy |
| History (do not rewrite) | `docs/superpowers/` 36 plans and specs, 10 ADRs, `CHANGELOG.md` | Left as is; the acceptance check excludes them |

`devbox run` appears on 238 lines: 77 in live files, 156 in `docs/superpowers/`
and 5 in ADRs and `CHANGELOG.md` (`git grep -c`, lines not files).
`DEVBOX_SHELL_ENABLED` appears nowhere in the repo: the check lives in the
owner's agent memory outside it, and it needs a replacement (consequences).

**Important: CI does not use Devbox to run checks.** The check workflows
(`homepage-checks`, `secrets-checks`, `sops-config`, `helm-charts`,
`terraform-module`) install tools with `actions/setup-go`,
`hashicorp/setup-terraform`, `azure/setup-helm` and `go install`, and copy the
version by hand ("version matches devbox.json"). Only three workflows touch
Devbox, and all three build images. So "every workflow that installs Devbox"
is three files, and the check workflows are a duplicate-pin problem, not a
Devbox problem.

**The Nix disk cost is visible in this repo.** `devcontainer-build-and-push.yml`
says the job "needs enough DinD ephemeral storage for a Nix/devbox bake (tens
of GB)". Three workflows (`build-gha-runner-image.yml`, twice,
`devcontainer-prebuild.yml` and `devcontainer-build-and-push.yml`) run
`jlumbroso/free-disk-space` for it. The owner reported that Devbox filled the
GitHub-hosted runner disk in
[homelab PR #2](https://github.com/vymarkov/homelab/pull/2) (merged). **I could
not verify that from the PR:** its body, reviews, inline comments and checks
(all green) do not mention disk. I did not read the run logs.

**mise facts** (official docs, fetched 2026-12-11; latest release
[v2026.12.6](https://github.com/jdx/mise/releases), 2026-12-09):

- Config: `mise.toml` is the shared file, `mise.local.toml` a personal one kept
  out of git; `[tools]`, `[env]`, `[tasks]` and `min_version` are supported;
  per tool the nearest file replaces the whole entry
  ([configuration](https://mise.jdx.dev/configuration.html)).
- `mise.toml` must be trusted before mise loads one that has `[env]`, hooks or
  templates; `mise install`, `mise exec`, `mise run` in a project trust it
  ([getting started](https://mise.jdx.dev/getting-started.html)). The full trust
  rules are on `security.html`, which I did not read.
- Backends: `aqua:` is preferred when the aqua registry has a recipe, then
  `github:`/`gitlab:`/`forgejo:`, `http:`, language backends, and `vfox:`/
  `asdf:` plugins only "when installing the tool needs custom logic". **`ubi:`
  has been removed**, so issue #195's `ubi` hint is out of date; use `github:`
  or `http:`. Verification "differs by backend and by tool"
  ([backends](https://mise.jdx.dev/dev-tools/backends/)).
- `mise exec` (`mise x`) runs one command with the tools and `[env]` loaded and
  does not change the current shell: `mise x -- terraform plan`
  ([exec](https://mise.jdx.dev/cli/exec.html)). The shims page names
  `mise exec`/`mise run` for scripts and CI and `mise activate` for interactive
  shells ([shims](https://mise.jdx.dev/dev-tools/shims.html)).
- **No documented "am I in an activated shell" variable.** I did not find
  `MISE_SHELL`, `__MISE_DIFF` or `MISE_ACTIVE` in the docs. The shims page gives a
  `command -v` + `mise which` function instead. So there is no drop-in for the
  `DEVBOX_SHELL_ENABLED` check.
- direnv: "Running direnv and mise together is unsupported", `use mise` is
  deprecated, and `[env] _.file = ".env"` replaces `dotenv`
  ([direnv](https://mise.jdx.dev/direnv.html)).
- `mise.lock` records the resolved version, URL and checksum per platform, and
  provenance (`minisign`, `cosign`, `slsa`, `github-attestations`) where the
  backend supports it. `mise lock` writes it, `mise install --locked` uses it,
  `mise lock --check` fails when it is behind `mise.toml`
  ([lockfile](https://mise.jdx.dev/dev-tools/mise-lock.html)). **I could not
  verify from the docs whether the lockfile is stable or experimental.**
- CI action `jdx/mise-action` (v5.6.0, 2026-12-07): inputs `version`, `install`,
  `cache`, `cache_key_prefix`, `working_directory`, `experimental`,
  `github_token`; caches `~/.local/share/mise`; when a `mise.lock` exists it
  runs `mise install --locked`; defaults to the newest mise release at least
  24 h old ([mise-action](https://github.com/jdx/mise-action)). I did not
  run it on a GitHub runner.
- Install methods: `curl https://mise.run | sh` (pin with `MISE_VERSION`), apt,
  Docker images `ghcr.io/jdx/mise` and `jdxcode/mise`
  ([installing](https://mise.jdx.dev/installing-mise.html)).
- Devcontainer: `mise generate devcontainer` exists; its `postCreateCommand` is
  `mise install` ([IDE integration](https://mise.jdx.dev/ide-integration.html)).
  This repo already installs mise through
  `ghcr.io/devcontainers-extra/features/mise:1` in `devcontainer.build.json`
  (a community Feature, no version pinned; I did not check whether it is the
  Feature `mise generate devcontainer` adds).

**Tool availability in mise** (`mise registry` and `mise ls-remote`, local mise
2026.10.17, 2026-12-11; the registry of the current release may differ):

| Result | Tools |
|---|---|
| In registry, **exact pin exists** (`aqua:`) | terraform 1.15.0, helm 3.19.1, kubectl 1.33.3, k9s 0.50.18, kubectx 0.9.5, sops 3.11.0, age 1.3.1, argocd 3.1.9, yq 4.52.2, docker-cli 27.4.1, gh 2.92.0, k3d 5.9.0, coder 2.34.7, kustomize 5.7.0, gomplate 4.3.3, just 1.58.0, zellij 0.44.1, bat 0.26.1, lazygit 0.64.1 |
| In registry, via core | go 1.24.13 (`core:go`) |
| In registry under another name | `github-copilot-cli` is `copilot` (`aqua:github/copilot-cli`, 1.0.40 exists); `opencode` resolves to `npm:@opencode/cli` first, `aqua:anomalyco/opencode` second (1.18.21 exists under both names; which backend a bare `opencode` picks was not verified); `cursor-cli`/`cursor-agent` is an `http:` entry (what it verifies depends on the publisher, not checked), and the Nix snapshot `0-unstable-2026-04-08` has no mise equivalent |
| Only built from source or heavy | `postgresql`: the name `postgres` maps to `conda:`, `vfox:` or `asdf:` (the asdf plugin compiles) |
| **Not in registry** | `git-open`, `httpie`, `util-linux`, `postgresql` (name), and the **personal nvim flake** `github:vymarkov/nvim/…` (a Nix flake; no equivalent) |

I verified the install itself: a scratch `mise.toml` with the 18 tools
(terraform, helm, kubectl, k9s, kubectx, sops, age, argocd, yq, docker-cli, gh,
k3d, coder, kustomize, gomplate, just, go, bat) at today's pins installed on
this machine in **23.5 s** cold (one sample, Linux x64, home broadband), took
1.7 GB under `data/` plus an 875 MB download cache, and
`terraform`, `kubectl`, `helm`, `sops`, `go`, `yq`, `docker`, `coder` printed the
pinned versions under `mise exec`. Largest installs: coder 388 MB, go 281 MB,
argocd 206 MB, docker-cli 195 MB. **I did not measure Devbox on the same
machine, a GitHub runner, or an arm64 host**, so there is no speed or size
comparison, only the mise figure.

**Not verified:** `mise-action` and `mise.lock` on a GitHub runner; mise on the
ARC runner (the base image `ghcr.io/actions/actions-runner` is Ubuntu; Debian
Bookworm for the devcontainer); arm64 (a Dockerfile comment says CI arm runners exist); the `security.html` trust rules;
aqua registry verification per tool; `just` 1.58.0 vs 1.40.0 in the
devcontainer `eget` pin (they differ today).

## Options

### A. Move to mise everywhere (local, devcontainer, runner image, agents)

One `mise.toml` (and `mise.lock`) replaces `devbox.json` and `devbox.lock`;
Nix leaves the devcontainer and runner images.

- **Cost:** about 48 live files to touch (95 minus 36 plans and specs, 10 ADRs
  and `CHANGELOG.md`), four environments to re-prove, an ARC image rebuild and
  digest bump, and a breaking change for anyone who calls the
  `cursor-self-hosted-agents` module or reads the old docs. No Nix means the
  personal nvim flake, `git-open`, `httpie` and `util-linux` need another home
  or are dropped.
- **Rules out:** hermetic, source-built environments; the same Nix store being
  shared with the owner's other flakes. I found no repo script that depends on
  either.

### B. Stay on Devbox

- **Cost:** every public contributor installs Nix (a daemon or single-user
  install, `/nix`, flakes enabled); runner and devcontainer images keep a
  "tens of GB" bake and `free-disk-space`; three Devbox versions already drift
  (0.13.6, 0.14.2 schema, 0.23.0). Pins still need a hand-copy into setup
  actions in CI.
- **Rules out:** issue #195 and the ADR-034 goal of a toolchain a newcomer can
  install without Nix.

### C. mise for CI and public contributors; Devbox stays in the owner's devcontainer

Ship `mise.toml` for everyone else; keep `devbox.json` for the owner's own
environments.

- **Cost:** two sources of truth for versions that must be kept equal by hand
  (this is exactly the drift the workflow comments show today); the repo still
  carries `devbox.json`, Nix in the image, and Devbox docs. A public repo that
  still documents Devbox does not meet issue #195's acceptance check
  (`git grep -i devbox` finds nothing outside history).
- **Rules out:** deleting Nix from the images; the acceptance criteria as
  written.

### D. No version manager: `setup-*` actions in CI, `eget` in images, docs list the tools

- **Cost:** no lockfile or checksum story, no `mise exec`, version duplicated in
  every workflow and image (already happening: `just` 1.40.0 in the devcontainer
  Dockerfile vs 1.58.0 under Devbox).
- **Rules out:** one command that makes a laptop match CI.

### Comparison

| | A mise everywhere | B stay | C split | D none |
|---|---|---|---|---|
| Newcomer installs | mise only | Nix + Devbox | mise only | each tool |
| Single source of versions | yes | yes | **no** | **no** |
| Images lose Nix and the "tens of GB" bake | yes | no | no | yes |
| Meets issue #195 acceptance | yes | no | no | partly |
| Lockfile with checksums | yes (`mise.lock`, stability unverified) | yes (`devbox.lock`) | both | no |
| Live files to change | ~48 | 0 | fewer, but both toolchains stay | ~48 |

## Decision

**Proposed: Option A.** Replace Devbox with mise in every environment, keep
tool versions equal to today's pins, and stop treating personal editor and
agent tooling as part of the repo toolchain. Status stays Proposed until the
owner accepts it; the owner answers below decide the details.

This follows issue #195's scope; the owner chose mise there. The alternatives
are recorded so the cost of B, C and D is on paper.

### Tool-by-tool

| Category | Tools (rows from the table above) | Decision |
|---|---|---|
| **Keep in `mise.toml`** (17) | terraform, helm, kubectl, k3d, sops, age, argocd, yq, kustomize, gomplate, just, gh, go, docker-cli, coder, k9s, kubectx | Pin through `aqua:` (go through `core:`). Same versions as the table above. The owner decides how floating pins resolve (question 2) and whether k9s and kubectx, which are interactive, stay (question 1) |
| **Drop: personal tooling** (9) | nvim flake, zellij, lazygit, github-copilot-cli, cursor-cli, opencode, httpie, git-open, bat | Not in `mise.toml`. Nothing in `scripts/`, `justfile`, `.github/` or `docs/agents/` runs `http`, `bat` or `git open` (grep: 0 files each). The devcontainer already installs `cursor-agent`, `claude-code`, `opencode` and `codex` through Features, and the owner's dotfiles repo is cloned by `.cursor/install.sh`. Personal tools go to `mise.local.toml` (git-ignored) or the owner's dotfiles (question 1) |
| **Drop: unused here** (2) | postgresql, util-linux | `psql` and `pg_dump` appear only in two in-cluster Job manifests under `examples/disaster-recovery/manifests/` (they run in cluster images); `flock`/`script`/`getopt`/`column` do not appear in `scripts/` or `justfile`. Nothing local needs them. Re-run both greps in the implementation PR and keep the tool if a hit appears |

The `mise.toml` the implementation PR starts from (versions are today's;
`yq`, `just` and `go` use the locked values, which is question 2's
recommendation):

```toml
min_version = "2026.12.0"

[tools]
terraform = "1.15.0"          # ADR-045 may swap this for opentofu
helm = "3.19.1"
kubectl = "1.33.3"
k3d = "5.9.0"
sops = "3.11.0"
age = "1.3.1"
argocd = "3.1.9"
yq = "4.52.2"
kustomize = "5.7.0"
gomplate = "4.3.3"
just = "1.58.0"
gh = "2.92.0"
go = "1.24.13"
docker-cli = "27.4.1"
coder = "2.34.7"
k9s = "0.50.18"
kubectx = "0.9.5"

[env]
_.file = ".env"
```

### How each environment uses it

- **Laptop and contributors:** install mise (`curl https://mise.run | sh`,
  pinned with `MISE_VERSION`), `mise trust`, `mise install`. Run commands as
  `mise exec -- <cmd>` or in a shell with `eval "$(mise activate bash)"`.
- **Devcontainer:** remove single-user Nix, the Devbox Feature,
  `repair-nix-profile.sh` and the Nix VS Code extension pack; keep the existing
  mise Feature (pin its version) and run `mise install` in `post-create.sh`.
  The Dockerfile also installs `eget`, `just` and `gh` by hand; those lines go
  once mise owns them.
- **ARC runner image:** replace the Nix and Devbox layers with
  `mise install --locked` from the root `mise.lock`, `MISE_DATA_DIR` on a
  fixed path on `PATH`, and fix `smoke.sh` (it greps today's `terraform`,
  `kubectl`, `helm` pins and calls `devbox version`). Question 5 decides whether
  this image stays.
- **CI check workflows:** unchanged by this ADR (question 4).
- **Agent docs:** `devbox run -- <cmd>` becomes `mise exec -- <cmd>`, `devbox
  shell` becomes an activated shell. See Consequences for the shell check.

### Reloader, database, OIDC

Not applicable: no workload, Secret, ConfigMap, database or login is added.
Nothing here runs in the cluster; the only Argo CD change is the ARC runner
image digest in `argocd/platform/gha-runner-scale-set/values.yaml`
(consequences).

## Consequences

- **Version drift becomes visible.** One `mise.toml` plus `mise.lock` is the
  source; `mise lock --check` can gate it in CI. Today the workflows copy
  versions by hand, and `just` already differs (1.40.0 in the Dockerfile,
  1.58.0 under Devbox).
- **Devcontainer.** Nix leaves the image. Persisted `~/.local` volumes stop
  hiding image-baked Nix profile links (the reason `repair-nix-profile.sh`
  exists), but mise's default data dir, `~/.local/share/mise`, is on the same volume,
  so `post-create.sh` must run `mise install` after the volume mounts, not at
  bake time. `devcontainer-lock.json` loses the Devbox Feature and must be
  regenerated. The thin `devcontainer.json` and the GHCR prebuild
  ([ADR-011](ADR-011-coder-devcontainer-ghcr-prebuild.md)) need a rebuilt image
  before Coder and DevPod users see the change.
- **ARC runner image.** `images/gha-runner/` loses Nix; the image shrinks and
  the bake needs no `free-disk-space` workaround (size not measured). A new
  image digest goes into `values.yaml`; the runner scale set rolls its pods.
  Path filters in `build-gha-runner-image.yml` change from `devbox.*` to
  `mise.toml`/`mise.lock`.
- **Workflows.** Three real files change (the image builds and the
  `devbox` download probes in the two devcontainer workflows go). The
  `free-disk-space` steps stay until the new bakes prove they are not needed.
  The three comment-only mentions are reworded. `jdx/mise-action` is optional
  (question 4); if used, pin it by SHA like the other actions and set
  `cache: false` in release jobs per its README.
- **`.cursor/` and the Terraform module.** `.cursor/install.sh` loses the Nix
  and Devbox sourcing and runs `mise install`. `cursor-self-hosted-agents/start.sh`
  is part of the **reusable `terraform/` module**: consumers who run it get a
  changed worker bootstrap on their next apply. This is a consumer-visible
  change (upgrade note below).
- **`.envrc`.** mise and direnv "together is unsupported" per the docs, so the
  Devbox line is removed and `[env] _.file = ".env"` plus `mise activate`
  replaces it (question 6). The devcontainer sets `DIRENV_*` variables and
  installs direnv; those go if direnv goes.
- **AGENTS.md, skills, docs.** About 77 live `devbox run` lines and the
  `AGENTS.md` toolchain section change. `.agents/skills/` (4 skills),
  `.github/copilot-instructions.md`, `docs/agents/environment.md`,
  `docs/development-environment.md` and the READMEs get the mise wording.
  `docs/superpowers/` (36 files) and ADRs are history and are not edited.
- **The shell check.** `DEVBOX_SHELL_ENABLED` is not in the repo (only in the
  owner's agent memory). Because the docs give no activation variable, the
  rule agents get is: use `mise exec -- <cmd>` unless
  `command -v <tool>` resolves to a non-shim path that `mise which <tool>`
  accepts (the documented shims-page pattern). The owner's personal memory file
  `devbox-shell-enabled-check` needs the same change; it is outside this repo.
- **Speed and disk.** Cold install of 18 tools was 23.5 s and 1.7 GB on one
  Linux machine (above). `mise-action` caches `~/.local/share/mise`, keyed
  by period and (with a lockfile) the lock content, and rebuilds at least every
  30 days. The Nix-on-runner disk problem in
  [homelab PR #2](https://github.com/vymarkov/homelab/pull/2) is unverified
  (Findings); what the repo shows is Devbox bakes needing `free-disk-space`
  on every image workflow.
- **Supply chain.** `aqua:` verifies what the publisher provides (checksums,
  cosign, SLSA, GitHub attestations); `http:` depends on what the publisher offers, which is
  another reason to keep it out (not verified for that entry). `mise.lock` pins checksums per platform, but
  "verifies what mise downloads, not what is already on disk".
- **ADR-045 and ADR-046 interplay.** If OpenTofu is accepted, the `terraform`
  line becomes `opentofu` in the same file. If the bootstrap CLI is accepted,
  `helm` and `yq` may leave the pinned set; this ADR does not wait for them.
- **Rollback.** Keep `devbox.json` and `devbox.lock` reachable in git history;
  reverting the implementation PR restores Devbox, but images already rebuilt
  keep the new layout until rebuilt again.

### Consumer upgrade note (owner deployment and other consumers)

Documented fully in `docs/rollouts/ADR-051-mise-replaces-devbox.md`, written
with the implementation PR (not in this ADR PR). The consumer-visible parts:

1. **Terraform module `cursor-self-hosted-agents`:** the worker bootstrap no
   longer calls Devbox; a consumer deployment re-applies the module, then
   restarts the Cursor worker so `start.sh` runs `mise install`. Run Terraform
   from the consumer root module, never `terraform/`.
2. **ARC runner image:** the owner deployment (private `homelab-infra`) takes the
   new `images/gha-runner` digest in its runner values file and lets Argo CD
   sync; check that a job on `gha-runners` runs `terraform version`.
3. **Contributors:** replace `devbox shell` with `mise install` and an
   activated shell; `.env` is loaded by `[env] _.file`.
4. **Pins the owner's deployment keeps outside this repo** (for example a
   private `devbox.json`) need the same move. I have no access to
   `homelab-infra`; that is unverified.

## Open questions for the owner

1. Personal and interactive tools: what happens to nvim flake, zellij,
   lazygit, copilot/cursor/opencode CLIs, `git-open`, `httpie`, `bat`, and the
   interactive k9s and kubectx?
   - A: drop all nine personal tools from the repo and keep k9s and kubectx
     in `mise.toml` — no personal tools in a public repo; the owner moves them to
     `mise.local.toml` or the dotfiles repo. Rules out nvim-flake parity
     (`github:vymarkov/nvim` has no mise equivalent).
   - B: also drop k9s and kubectx — smallest set (15); AGENTS.md "key tools"
     list loses two.
   - C: keep some personal ones in `mise.toml` — public contributors install
     them too; `git-open`, `httpie` and the nvim flake cannot (not in the
     registry).
   - Something else: <owner's answer>
   - Recommendation: A, because the repo never calls them and the registry
     lacks three of them.
2. Floating pins (`yq@4`, `just@latest`, `lazygit@latest`, `go@1.24`,
   `postgresql@16`): how are they written in `mise.toml`?
   - A: pin the version `devbox.lock` resolved today (yq 4.52.2, just 1.58.0,
     go 1.24.13) — matches "no version bumps"; later bumps are explicit.
     Costs: a pin that was `latest` now needs a manual bump.
   - B: keep prefixes (`yq = "4"`, `go = "1.24"`, `just = "latest"`) — less
     maintenance; versions drift between machines unless `mise.lock` is
     enforced everywhere.
   - Something else: <owner's answer>
   - Recommendation: A, because the issue says no bumps and ADR-033 prefers
     committed values.
3. Lockfile: commit `mise.lock` and install with `--locked`?
   - A: yes, `lockfile = true`, CI and images run `mise install --locked` —
     checksums per platform, replaces `devbox.lock`. Cost: the docs do not say
     whether the lockfile is stable (unverified); each bump regenerates it for
     linux-x64, linux-arm64, macos-arm64.
   - B: no lockfile — exact versions in `mise.toml` only; no checksum pin, one
     less moving part.
   - Something else: <owner's answer>
   - Recommendation: A, because Devbox already had a lockfile and the registry
     recipes for these tools provide checksums.
4. CI check workflows (`homepage-checks`, `secrets-checks`, `sops-config`,
   `helm-charts`, `terraform-module`): they do not use Devbox today. Change
   them?
   - A: leave out of this work; open a follow-up issue to move them to
     `jdx/mise-action` — smallest blast radius, keeps "no version bumps"
     simple; the hand-copied versions stay until then (only the comments are
     reworded).
   - B: move them to `jdx/mise-action` in the same PR chain — one source of
     versions at once; costs a CI change in six workflows, an unproven action
     on the ARC runner, and a new third-party action to pin by SHA.
   - Something else: <owner's answer>
   - Recommendation: A, because the acceptance criteria only ask for what
     installs Devbox.
5. ARC runner image: keep `images/gha-runner/` or drop it?
   - A: keep, bake tools with `mise install --locked` — jobs start with tools
     present; costs an image build and a digest bump in the runner values.
   - B: drop the custom image and install at job time with `mise-action` —
     no image to maintain; every ephemeral pod restores or downloads about
     1.7 GB per job (one measurement above); costs job start time.
   - Something else: <owner's answer>
   - Recommendation: A, because the ARC pods are ephemeral and the image already
     carries DevPod and `eget`.
6. direnv: mise and direnv together are unsupported.
   - A: remove the Devbox line from `.envrc`, delete `.envrc`, and load `.env`
     with `[env] _.file` and `mise activate` — one tool; costs anyone using
     direnv for other things a personal `.envrc` or a `mise activate` hook.
   - B: keep direnv and call `mise exec`/`mise env` from `.envrc` — keeps direnv
     habits; goes against the docs' "unsupported" and I have not tested it.
   - Something else: <owner's answer>
   - Recommendation: A, because it is the documented path.

## Test plan

Per [`testing-app-changes`](../../.agents/skills/testing-app-changes/SKILL.md),
on the owner's reused k3d sandbox, with evidence in the implementation PR:

1. **Static (docs-only ADR PR):** this PR changes only Markdown, so it carries
   `[skip ci]`; no k3d run is needed for the ADR itself.
2. **Toolchain parity:** from a clean checkout, `mise install --locked`, then
   `mise exec -- bash -c '<each of terraform, kubectl, helm, k3d, sops, age,
   argocd, yq, kustomize, gomplate, just, gh, go, docker, coder> --version'`
   matches the versions in the Decision table; `mise lock --check` passes.
3. **Repo scripts:** the `scripts/check-*.sh` and `scripts/test-*.sh` loop and
   the `kustomize build` loop from `testing-app-changes` step 1 pass through
   `mise exec --` with the same output as through `devbox run --` on
   `origin/master` (diff the two outputs).
4. **k3d sandbox:** `mise exec -- just k3d-up` (or reuse the sandbox),
   `mise exec -- terraform -chdir=examples/complete plan` with no changes beyond
   the Argo root revision, `apply`, then `kubectl get applications -n argocd`
   shows apps Synced and Healthy. This proves the toolchain, not an app.
5. **Devcontainer:** `devpod build` with `.devcontainer/devcontainer.build.json`,
   then `devpod ssh … 'mise exec -- terraform version'`. Image size before and
   after is reported (not measured today).
6. **Runner image:** `docker build -f images/gha-runner/Dockerfile .` and
   `gha-runner-smoke`; then one job on `gha-runners` runs `terraform version`.
7. **Cursor bootstrap:** `bash .cursor/install.sh` on a clean home, and
   `start.sh` on a worker, both print "mise install" and exit 0.
8. **No leftovers:** `git grep -il devbox` returns only `docs/decisions/`,
   `docs/superpowers/` and `CHANGELOG.md`.
9. **Post-merge:** point the sandbox Argo root back at `master`
   (`testing-app-changes` step 8).

## Rollout (summary; the plan file comes with the implementation)

1. ADR PR (this one): owner answers the questions; status `Accepted (owner,
   date)` only on the owner's word.
2. Commit 1: `mise.toml`, `mise.lock`, docs, skills, `AGENTS.md`, `justfile`,
   `.cursor/`; Devbox files stay until PR 2 proves the images.
3. Commit 2: devcontainer, `images/gha-runner/`, three workflows; rebuild images;
   bump the runner digest.
4. Commit 3: delete `devbox.json`, `devbox.lock`, Devbox hooks; run the leftovers
   grep.
5. Consumers: follow `docs/rollouts/ADR-051-mise-replaces-devbox.md`.

AGENTS.md says one task is one PR with ordered commits, so this is a
commit order inside one PR; separate PRs only if the owner asks.
