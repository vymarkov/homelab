# Fork-safe GitHub Actions workflows (short design)

Status: approved 2026-11-21 (with the check-script addition below). Refs #123, ADR-034.

## Intent and why

Anyone who forks the repo (or the future public copy) must be able to enable
Actions and see green runs, with nothing hanging in a queue and nothing failing
on a missing secret or a 403 push. The owner's deployment keeps behaving as it
does today.

## Problems found (all 14 workflows read)

1. Self-hosted labels `gha-runners` and `k3d-runner` do not exist in a fork:
   jobs queue forever. Affected: `backstage-image` (publish),
   `build-verdaccio-image` (publish), `devcontainer-build-and-push`,
   `devcontainer-prebuild`, `dr-test`, `runner-probe`.
2. Hard-coded image paths `ghcr.io/vymarkov/...` (and `IMAGE_NAME:
   vymarkov/k8s-homelab`): a fork's `GITHUB_TOKEN` gets 403 on push.
3. Secrets a fork cannot have: `SOPS_AGE_KEY` (`dr-test`), tailnet and Verdaccio
   secrets (`verdaccio-npm`).
4. `runner-probe` is gated by `github.repository == 'vymarkov/k8s-homelab'`,
   which breaks after the move to a new repo.

5. `homepage-checks` runs scripts that assert owner literals:
   `scripts/check-gha-runners.sh` (image prefix `ghcr.io/vymarkov/k8s-homelab/`),
   `scripts/check-argocd-code-repo.sh` (`grep github.com/vymarkov`) and
   `scripts/check-features-overlays.sh` (placeholder repo URL, a regex on the
   `ref: values` source, annotation-key mapping). A fork that changes its repo
   URL or image turns this common check red.
6. `helm-charts` and `homepage-checks` run `git fetch origin master`; a fork
   whose default branch is not `master` fails. Documented, not changed.

Already fork-safe, no change: `conventional-commits`, `helm-charts`,
`homepage-checks`, `sops-config`, `terraform-module`, `release` (skips without
a `v*` tag).

## Approaches

- **A. Everything on hosted runners.** Simple, but the owner loses the own
  runner (caches, DinD) for image builds.
- **B. Repository Variables (chosen).** One runner switch plus per-feature
  enable flags. Owner behaviour unchanged, forks fall back to hosted.
- **C. Separate fork workflows.** Duplicated files, double upkeep. Rejected.

## Design (B)

- **Runner switch.** Image-build jobs use
  `runs-on: ${{ vars.RUNNER_LABEL || 'ubuntu-24.04' }}`. The owner sets
  `RUNNER_LABEL=gha-runners`. Existing same-repo vs fork-PR fallbacks stay,
  re-expressed on top of the variable. The multi-arch matrix in
  `devcontainer-prebuild` keeps its arm64 runner choice; only the self-hosted
  leg is variable-driven (builder to confirm the arm64 hosted fallback).
- **Enable flags (Variables, string `'true'`).** `dr-test` (`ENABLE_DR_TEST`),
  `runner-probe` (`ENABLE_RUNNER_PROBE`, replaces the repo-name literal),
  `verdaccio-npm` (`ENABLE_VERDACCIO_NPM`). Unset means the job is skipped, not
  failed. Their existing runner labels stay as they are: they only run when
  the flag is on, which implies the user has that runner.
- **Image paths.** `ghcr.io/${{ github.repository_owner }}/...` for
  backstage, verdaccio, actions-runner and devcontainer; `github.repository`
  for the `k8s-homelab/*` sub-paths. GHCR needs lowercase, so add one
  lowercasing step (or `${VAR,,}`) feeding an env var used by tags, `imageName`
  and `cacheFrom`.
- **Check scripts.** Replace owner literals with values derived from the
  checked-out files (the root-app URL, a neutral placeholder consistent on both
  sides of the zero-diff comparison, a generic regex), so a fork that edits
  its repo URL or image still passes.
- **Guard.** New offline `scripts/check-fork-safe-workflows.sh` (with fixture
  test) fails if `.github/workflows/` holds an owner literal, a bare
  `gha-runners`, or a `k3d-runner` job without a `vars.ENABLE_*` condition.
- **Owner setup.** Document the Variables (`RUNNER_LABEL`, the three
  `ENABLE_*`) in `docs/` and in a README section for forks.

## Goals / non-goals / anti-goals

- Goals: fork Actions run green or skipped; owner pipeline unchanged once
  Variables are set; no owner literal left in `.github/`.
- Non-goals: static devcontainer JSON files, Argo values images (separate
  #123 items); the `ghcr.io/vymarkov/*` runtime images consumed by Argo.
- Anti-goal: a fork that still pushes to or pulls from the owner's GHCR.

## Constraints

- Pushing `.github/workflows/**` needs a token with the `workflow` scope
  (blocked once before in #129).
- Variables must be set in the owner's repo before merge, or owner builds
  fall to hosted runners (works, just slower).
- Pinned action SHAs stay as they are.

## Left to the builder

Exact expression syntax per job, the lowercasing step, the arm64 fallback in
`devcontainer-prebuild`, and the README wording.
