# ADR-051 rollout — mise replaces Devbox for pinned tools

- ADR: [ADR-051](../decisions/ADR-051-mise-replaces-devbox.md)
- Work item: [issue #195](https://github.com/vymarkov/k8s-homelab/issues/195)
  (implementation PR: branch `feat/adr-051-mise-replaces-devbox`)
- Target release: **pending (vX.Y.Z)** — the tag is assigned when the release
  containing `mise.toml` is published.

## Scope

`mise.toml` and `mise.lock` replace `devbox.json` and `devbox.lock` for
laptops, the devcontainer, the ARC runner image, Cursor agents and the CI check
workflows. Nix and Devbox leave the images. Tool versions do not change; CI
moves to yq 4.52.2 and Go 1.24.13 (it ran 4.45.4 and 1.24.4 before).

- Affected components: the reusable module `terraform/modules/cursor-self-hosted-agents`
  (`start.sh`), the `images/gha-runner` image (new digest after the post-merge
  publish), the devcontainer image, contributor shells.
- Breaking changes: `start.sh` runs `mise install` instead of `devbox install`;
  `devbox.json`, `devbox.lock` and `.envrc` are gone.
- Downtime: none. Runner pods roll on the digest bump.

## Prerequisites

- A release of this repository that contains `mise.toml` and `mise.lock`.
- Consumers only: Terraform run from `<CONSUMER_ROOT>` (the root module that
  consumes `terraform/`), never from `terraform/` itself.
- mise 2026.12.0 or newer on any machine that runs the repo toolchain
  (`curl https://mise.run | sh`, pin with `MISE_VERSION`).
- Owner deployment: write access to the private `homelab-infra` runner values.

## Upgrade

1. **`cursor-self-hosted-agents`:** re-apply from the consumer root module
   (`mise exec -- terraform -chdir=<CONSUMER_ROOT> plan`, then `apply`). Expect
   a ConfigMap change only (`start.sh` is read with `filebase64`). Restart the
   Cursor worker so `start.sh` runs `mise install`, and check its log for
   `Running mise install...`.
2. **ARC runner image:** after the post-merge publish of `images/gha-runner`,
   put the new digest in the consumer runner values (owner: `homelab-infra`) and
   let Argo CD sync. A job on the runner must run `terraform version` and print
   `1.15.0`.
3. **Contributors:** install mise, then `mise trust` and `mise install` in the
   checkout, and use `mise exec -- <cmd>` or an activated shell
   (`eval "$(mise activate bash)"`). Replace any `devbox shell`. `.env` is loaded
   through `[env] _.file` in `mise.toml`; remove a stale `.devbox/` directory.
   Warning: values in `.env` override exported variables, so `KUBECONFIG` in
   `.env` wins over `just k3d-env`; check with
   `mise exec -- printenv KUBECONFIG KUBE_CONFIG_PATH` before Terraform. Personal
   tools that came from `devbox.json` (nvim, zellij, lazygit, the AI CLIs, k9s,
   kubectx, bat, httpie, git-open) come from the owner's dotfiles.
4. **Pins kept outside this repo** (for example a private `devbox.json` in
   `homelab-infra`) need the same move. Not verified here: no access to that
   repository.

## Verification

- Step 1: the plan shows only the `start.sh` ConfigMap; after the restart the
  worker log shows `Running mise install...` and `mise exec -- terraform version`
  prints `1.15.0`. Stop on any other resource change.
- Step 2: Argo CD shows the runner scale set Synced; the job prints `1.15.0`.
- Step 3: `mise lock --check` exits 0 and `mise exec -- kubectl version --client`
  prints `v1.33.3`.
- Evidence for the repo-side checks (scripts, sandbox, images, CI) is in the PR
  comments; consumer-specific steps are untested.

## Recovery

- Revert the implementation PR to restore the Devbox files. Images that were
  already rebuilt keep the mise layout until they are rebuilt again.
- The worker ConfigMap returns to the old `start.sh` on the next re-apply of the
  reverted module.
- Runner pods: put the previous image digest back in the consumer values.
- Nothing here migrates data; there are no irreversible actions.
