# Replace Devbox with mise (ADR-051) — design

Date: 2026-12-11. Status: **planned** (standing owner go for Accepted ADRs
merged into `master`; ADR-051 Accepted by the owner 2026-12-11, merged in
`ebd0f59`). Implements the Decision, "How each environment uses it",
Consequences and Rollout of
[ADR-051](../../decisions/ADR-051-mise-replaces-devbox.md) for
[issue #195](https://github.com/vymarkov/k8s-homelab/issues/195). Plan:
[2026-12-11-adr-051-mise-replaces-devbox.md](../plans/2026-12-11-adr-051-mise-replaces-devbox.md).

## Intent

One committed `mise.toml` plus `mise.lock` becomes the only source of tool
versions for laptops, the devcontainer, the ARC runner image, Cursor agents and
the CI check workflows. Nix and Devbox leave the repo. Tool versions stay as
they are today; nothing is bumped.

## Goals

- `mise.toml` at the repo root, **exactly** the ADR's block: `min_version =
  "2026.12.0"`, 15 tools, `[settings] lockfile = true`, `[env] _.file =
  ".env"`. `mise.lock` generated with `mise lock --platform
  linux-x64,linux-arm64,macos-arm64` and committed.
- Every live `devbox run -- <cmd>` becomes `mise exec -- <cmd>`; every
  `devbox shell` becomes "an activated shell" (`eval "$(mise activate bash)"`
  or `zsh`).
- The check workflows install tools with `jdx/mise-action` pinned by SHA, so
  CI reads the same `mise.toml` as laptops.
- The devcontainer and the ARC runner image carry no Nix and no Devbox; both
  get their tools from mise.
- `devbox.json`, `devbox.lock` and `.envrc` are deleted. `git grep -il devbox`
  returns only history paths (see "Leftovers allowlist").
- A consumer rollout note `docs/rollouts/ADR-051-mise-replaces-devbox.md`
  (four numbered parts, ADR "Consumer upgrade note") in the same PR.
- Proof on the owner's reused k3d sandbox (`homelab-sandbox-105`) for ADR
  test plan items 2–8.

## Non-goals

- Any tool version change. Floating Devbox pins take today's locked values
  (owner decision 2): yq 4.52.2, just 1.58.0, go 1.24.13.
- Installing the 11 personal tools anywhere in this repo (owner decisions 1
  and 7): nvim flake, zellij, lazygit, github-copilot-cli, cursor-cli,
  opencode, httpie, git-open, bat, k9s, kubectx. The PR description lists
  what the owner adds to the dotfiles repo.
- `postgresql` and `util-linux`: dropped (ADR "unused here"), unless the
  re-run greps in the plan find a local use.
- The `ghcr.io/devcontainers/features/terraform:1` Feature (also 1.15.0) in
  `devcontainer.build.json`: not named by the ADR; left as is. Follow-up only
  if the owner asks.
- `free-disk-space` steps: stay until the new bakes prove they are not needed
  (ADR Consequences).
- Bumping the runner image digest in
  `argocd/platform/gha-runner-scale-set/values.yaml` (deviation D2).
- Changing the ADR, its status, or any `docs/decisions/` and
  `docs/superpowers/` history file. `CHANGELOG.md` is release-owned.
- Production: no Terraform apply, image push or Argo change outside the k3d
  sandbox.

## Interface (what consumers and contributors see)

| Item | Before | After | Change = |
| --- | --- | --- | --- |
| Tool pins | `devbox.json` + `devbox.lock` | `mise.toml` + `mise.lock` | breaking for scripts that call `devbox` |
| Run one command | `devbox run -- <cmd>` | `mise exec -- <cmd>` | docs |
| Interactive shell | `devbox shell` / direnv `.envrc` | `mise activate` (shell hook) | docs |
| `.env` loading | direnv (`devbox generate direnv --env-file .env`) | `[env] _.file = ".env"` on every `mise exec` / activated prompt | behaviour (R1) |
| `cursor-self-hosted-agents` `start.sh` | `devbox install` | `mise trust` + `mise install --locked` | consumer-visible (module) |
| ARC runner image | Nix + Devbox profile on `PATH` | mise shims on `PATH` | new digest (post-merge) |
| Devcontainer image | Nix, Devbox Feature, direnv | mise Feature (pinned), shims on `PATH` | rebuilt image |

## Design

### Pins

| Pin | Value | Where |
| --- | --- | --- |
| `mise.toml` | the ADR block verbatim | repo root |
| `mise.lock` | `mise lock --platform linux-x64,linux-arm64,macos-arm64` | repo root |
| mise itself | `2026.12.6` (latest release at ADR date, 2026-12-09; ≥ `min_version`) | `jdx/mise-action` `version:`, devcontainer mise Feature `version`, runner image `ARG MISE_VERSION` |
| `jdx/mise-action` | `v5.6.0` = `138657d3802327733c2c415677eb495ff96a46ca` (tag → commit, `gh api repos/jdx/mise-action/git/ref/tags/v5.6.0`, 2026-12-11) | every moved workflow |

Pinning mise itself is a new pin, not a bump. One value everywhere keeps
`min_version` honest.

### CI check workflows

Moved to `jdx/mise-action@<SHA> # v5.6.0` with `version: 2026.12.6`; the
action runs `mise install --locked` because `mise.lock` exists. All 15 tools
install (no `install_args`): simplest, identical to a laptop; `install_args`
is a later optimisation only if job time hurts.

| Workflow | Removed | Kept |
| --- | --- | --- |
| `homepage-checks.yaml` | `setup-go`, `setup-terraform`, `setup-helm`, `go install` yq and kustomize, "Does not use devbox" comment | `git fetch`, all script steps |
| `helm-charts.yaml` | `setup-helm`, `setup-go`, `go install` yq | lint/template/version steps |
| `sops-config.yaml` | `setup-go`, `go install` sops, "matches devbox.json" comment | encrypt smoke |
| `secrets-checks.yaml` | `go install` gomplate, "matches gomplate in devbox.json" comment | six script steps |
| `terraform-module.yaml` | nothing installed today | add mise-action (see below) |

`terraform-module`: the ADR says to check whether its scripts need mise. They
do: `scripts/check-fork-safe-workflows.sh` calls `yq`, which today comes from
whatever the runner image has (hosted Ubuntu preinstall, or the Devbox layer
on ARC). Commit 2 removes that layer, so this workflow gets mise-action too.

`homepage-checks`, `helm-charts` and `sops-config` add `mise.toml` and
`mise.lock` to their `push`/`pull_request` path filters so a pin change
re-runs them (`secrets-checks` and `terraform-module` have no filter).

`release.yaml` does not use mise-action (it uses `setup-node` only), so the
ADR's `cache: false` rule does not apply and the file is untouched.

**Version drift CI absorbs (ADR callout, stated in the PR body):** CI moves
from yq 4.45.4 (two workflows) to **yq 4.52.2**, and `homepage-checks` moves
from Go `go.mod` `1.24.4` (setup-go) / `"1.24"` (two workflows) to **Go
1.24.13**. The check scripts must pass on them; that is the proof.

### Devcontainer (`.devcontainer/`)

- `Dockerfile`: drop `/etc/nix/nix.conf`, the single-user Nix install,
  `ENV PATH=…nix-profile…`, `DEVBOX_NO_PROMPT`, the `.devbox` `ENV PATH`, the
  direnv download and its rc hooks, `DIRENV_VERSION`, `JUST_VERSION`,
  `GH_VERSION`, and the `just`/`gh` `eget` lines. Add
  `ENV PATH="/home/node/.local/share/mise/shims:${PATH}"` so non-interactive
  shells (agents, `postCreateCommand`) see the tools.
  **Deviation D3:** the `eget` binary install stays, because `starship` (not a
  mise tool) is still installed through it at bake time.
- `devcontainer.build.json`: remove the Devbox Feature; pin
  `ghcr.io/devcontainers-extra/features/mise:1` with `"version": "2026.12.6"`
  (the Feature has a `version` option, default `latest`).
- `devcontainer.json` (thin): drop `pinage404.nix-extension-pack` and the
  `DIRENV_*` `containerEnv` entries.
- `post-create.sh`: drop `repair-nix-profile.sh`, the direnv config block and
  the `DEVBOX_ENABLED` branch. After the `~/.local` chown and the `.env` seed:
  `mise trust --yes "$PWD/mise.toml"` then `mise install --locked`. mise's data
  dir `~/.local/share/mise` sits on the persistent `~/.local` volume, so the
  install must run here, after the mount, not at bake time (ADR
  Consequences).
- Delete `repair-nix-profile.sh`.
- `devcontainer-lock.json`: remove the Devbox Feature entry by hand.
  **Deviation D4:** not a full `devcontainer upgrade`, which would re-resolve
  every floating Feature (`mise:1`, `claude-code:1`, …) to newer digests,
  i.e. bump tools. The mise Feature's own lock entry does not change when its
  `version` option changes. A `devcontainer build` with the frozen lockfile
  proves consistency.
- `README.md`: Devbox sections become a short mise section (what installs it,
  where tools land, how to bump a pin: edit `mise.toml`, `mise lock …`).

### ARC runner image (`images/gha-runner/`)

```dockerfile
ARG MISE_VERSION=2026.12.6
# as root
RUN curl -fsSL https://mise.run | MISE_VERSION="v${MISE_VERSION}" \
      MISE_INSTALL_PATH=/usr/local/bin/mise sh && mise --version
USER runner
ENV MISE_DATA_DIR=/home/runner/.local/share/mise \
    MISE_GLOBAL_CONFIG_FILE=/home/runner/mise-env/mise.toml
COPY --chown=runner:runner mise.toml mise.lock /home/runner/mise-env/
WORKDIR /home/runner/mise-env
RUN mise trust --yes mise.toml && mise install --locked
ENV PATH="/home/runner/.local/share/mise/shims:/home/runner/.local/bin:/usr/local/bin:${PATH}"
WORKDIR /home/runner
```

`MISE_GLOBAL_CONFIG_FILE` makes the shims resolve the pinned versions from any
directory, not only inside a checkout. The install runs in the directory that
holds `mise.lock`, so `--locked` reads it. All Nix `ENV` (`NIX_*`) and
`DEVBOX_PROJECT_ROOT` go. `xz-utils`, `eget`, DevPod stay.
`smoke.sh`: `devbox version` → `mise --version`; the three pin greps stay;
comment "must match root mise.toml"; add one `cd /tmp && terraform version`
line to prove the global resolution. `.dockerignore` re-includes `mise.toml`
and `mise.lock` instead of the Devbox files.

### Cursor (`.cursor/`, module `start.sh`)

- `.cursor/install.sh`: drop the Nix profile checks, the
  `/etc/profile.d/nix-single-user.sh` snippet and `devbox install`; require
  `mise`; run `mise trust --yes mise.toml && mise install --locked`; keep the
  `.env` seed (comment: mise `[env]` loads it) and the dotfiles block; final
  line names `mise exec -- <cmd>`.
- `.cursor/start-docker.sh`: comment `devbox run -- docker` → `mise exec --
  docker`.
- `terraform/modules/cursor-self-hosted-agents/start.sh`: the Devbox block
  becomes "if `mise.toml` exists and `mise` is on `PATH`: seed `.env`, `mise
  trust`, `mise install --locked`, else warn". The default worker image
  (`devcontainer:master`) already ships the mise Feature, so commit 1 works on
  today's image. `main.tf` reads it with `filebase64`, so consumers get a
  changed ConfigMap on their next apply (rollout part 1). No `*.tf` changes,
  so the `terraform-skill` double run (`coder.md` step 4) does not apply.

### Agent docs and the shell check

`DEVBOX_SHELL_ENABLED` has no mise equivalent (ADR Findings). The rule written
into `docs/agents/environment.md` (and pointed to from `AGENTS.md`): use
`mise exec -- <cmd>` unless `command -v <tool>` resolves to a non-shim path
that `mise which <tool>` also prints (an activated shell). The key-tools list
in `docs/agents/environment.md` (moved out of `AGENTS.md`) loses `k9s` and
`kubectx`; `AGENTS.md`'s Toolchain paragraph names `mise.toml`.

### Risks found while planning

- **R1 — `.env` now overrides exported variables (not in the ADR).** Verified
  locally (mise 2026.10.17): with `FOO=from-dotenv` in `.env`,
  `FOO=from-shell mise exec -- sh -c 'echo $FOO'` prints `from-dotenv`.
  `.env.example` sets `KUBECONFIG=./kubeconfig` and
  `KUBE_CONFIG_PATH=./kubeconfig`. Under `devbox run`, `.env` was not loaded
  (only direnv loaded it on `cd`), so `eval "$(just k3d-env)"` won. Under
  `mise exec`, the relative `./kubeconfig` wins, and `terraform
  -chdir=examples/complete` resolves it inside `examples/complete/`. Handling
  in this PR, without changing the ADR's `mise.toml`: `testing-app-changes`
  and `docs/agents/environment.md` gain a STOP check (`mise exec -- printenv
  KUBECONFIG KUBE_CONFIG_PATH` must print the k3d kubeconfig before any
  Terraform). The PR description lists it as a new owner question
  (recommended: comment out both keys in `.env.example`; alternatives: absolute
  paths in `.env`, or drop `_.file`). The implementation does not change
  `.env.example` until the owner answers.
- **R2 — `env -i` in `check-secret-templates.sh`.** It runs gomplate under
  `env -i PATH="$PATH" HOME=…`. With shims on `PATH`, the shim needs `HOME`
  to find mise's data dir; `HOME` is kept, so it should work. The green
  `secrets-checks` run is the proof; if it fails, set `MISE_DATA_DIR` in the
  `env -i` list.
- **R3 — mise trust in CI.** If `mise-action` reports the config as not
  trusted, add `MISE_TRUSTED_CONFIG_PATHS: ${{ github.workspace }}` to the
  step `env`.
- **R4 — missing `.env`.** CI and fresh clones have no `.env`. Verified locally
  that `_.file = ".env"` with no file does not fail `mise exec`; re-check on
  mise 2026.12.6.

### Deviations from the ADR (recorded, not silent)

| # | ADR says | Plan does | Why |
| --- | --- | --- | --- |
| D1 | Test plan 9: leftovers only in `docs/decisions/`, `docs/superpowers/`, `CHANGELOG.md` | Allowlist adds `docs/rollouts/ADR-051-mise-replaces-devbox.md` | The ADR requires that rollout note, and it must say "replace `devbox shell` with …" |
| D2 | Rollout commit 2: "rebuild images; bump the runner digest" | `values.yaml` gets only the comment change; the digest bump is a follow-up PR after merge | `build-gha-runner-image.yml` publishes only on `master` push or `workflow_dispatch`; a branch publish pushes to GHCR and rolling `gha-runners` is a production change outside the standing go |
| D3 | Devcontainer: "`eget`, `just` and `gh` lines go" | `just` and `gh` go; `eget` stays | `starship` is installed through `eget` at bake time and is not a mise tool |
| D4 | "`devcontainer-lock.json` … must be regenerated" | Devbox entry removed by hand; frozen-lockfile build proves it | A full regenerate re-resolves floating Features (a version bump) |
| D5 | Test plan 4: plan shows "no changes beyond the Argo root revision" | Also allows the `cursor-self-hosted-agents` `start.sh` ConfigMap change if that module is enabled on the sandbox | `start.sh` is read with `filebase64` |
| D6 | Test plan 4 runs `mise exec -- terraform …` in the state checkout | In a state checkout on `master` (no `mise.toml` yet): `mise exec terraform@1.15.0 … -- …` | Do not switch the state checkout (`testing-app-changes` step 2); same pinned versions, and no `.env` override (R1) |
| D7 | Test plan 6: "one job on `gha-runners` runs `terraform version`" | Not verifiable before merge; PR CI builds the image and runs `gha-runner-smoke` | Follows from D2 |
| D8 | `.envrc` deletion "commit 1" (brief) vs Rollout commit 3 "Devbox hooks" | Deleted in commit 3 | Issue #195 calls `.envrc` "the Devbox hooks"; the ADR's Rollout puts them in commit 3 |

### Leftovers allowlist

After commit 3, `git grep -il devbox` prints only paths under
`docs/decisions/`, `docs/superpowers/`, plus `CHANGELOG.md` and
`docs/rollouts/ADR-051-mise-replaces-devbox.md` (D1).

## Commits (one PR, branch `feat/adr-051-mise-replaces-devbox`)

0. `docs(adr-051): add implementation spec and plan [skip ci]` (this spec and
   the plan).
1. `feat(tooling)!: pin tools in mise.toml and run CI checks through mise (ADR-051)`
   — `mise.toml`, `mise.lock`, docs, skills, `AGENTS.md`, `justfile`,
   scripts' messages, `.cursor/`, module `start.sh`, five check workflows.
   Footer `BREAKING CHANGE:` for the module `start.sh` (0.x cap → minor).
2. `build(images): drop Nix and Devbox from devcontainer and runner images (ADR-051)`
   — `.devcontainer/`, `images/gha-runner/`, three image workflows,
   `.dockerignore`, `values.yaml` comment.
3. `chore(tooling): remove devbox.json, devbox.lock and .envrc (ADR-051)` —
   plus `.gitignore` `.devbox/` and the `.devbox` exclude in
   `scripts/check-terraform-module.sh`; leftovers grep.
4. `docs(rollouts): ADR-051 mise replaces Devbox consumer rollout` — written
   after the sandbox proof; it is the head, so no `[skip ci]`.

## Acceptance (whole PR)

- CI green on the head commit: `homepage-checks`, `helm-charts`,
  `sops-config`, `secrets-checks`, `terraform-module`, `conventional-commits`;
  plus the image workflows the PR triggers (`build-gha-runner-image`,
  `devcontainer-build-and-push`, `devcontainer-prebuild`).
- No `[skip ci]` on the head commit; PR opened as draft, marked ready only
  when green.
- Sandbox evidence for ADR test plan items 2–8 in a PR comment (or "Not
  verified: <item> — <reason>" for D7 and any infeasible item).
- PR description: owner questions (R1), deviations D1–D8, the dotfiles list,
  the yq/Go drift callout, the post-merge follow-ups (digest bump, sandbox
  reset, owner's agent-memory rule).
