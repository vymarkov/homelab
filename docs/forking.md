# Forking this repo and running its GitHub Actions

A fork with Actions enabled and **no extra setup** runs every workflow green or
skipped: nothing queues on a runner you do not have, nothing pushes to someone
else's registry. Behaviour is driven by four repository Variables
(Settings → Secrets and variables → Actions → Variables, or `gh variable set`).

| Variable | Owner value | When unset (a plain fork) |
| --- | --- | --- |
| `RUNNER_LABEL` | `k3d-runner` | Image builds (`backstage-image`, `build-verdaccio-image`, `build-t3-relay-image`, `devcontainer-*`) and the PR checks (`conventional-commits`, `helm-charts`, `homepage-checks`, `terraform-module`, `sops-config`) use `ubuntu-24.04` |
| `ENABLE_DR_TEST` | `true` | `dr-test` is skipped (needs the `k3d-runner` VM and `SOPS_AGE_KEY`) |
| `ENABLE_RUNNER_PROBE` | `true` | `runner-probe` is skipped (needs the `k3d-runner` VM and `POCKET_ID_HOST`) |
| `ENABLE_VERDACCIO_NPM` | `true` | `verdaccio-npm` is skipped (needs tailnet and Verdaccio secrets) |

`RUNNER_LABEL` names whichever self-hosted scale set is online: `gha-runners`
(ARC in the homelab cluster) or `k3d-runner` (the Proxmox DR VM). It is
`k3d-runner` while the arc-runners scale set is down or GitHub-hosted minutes
are blocked by billing — a label with no runner leaves the jobs queued, so it
must always point at something online.

Set the owner values with:

```bash
gh variable set RUNNER_LABEL --body k3d-runner
gh variable set ENABLE_DR_TEST --body true
gh variable set ENABLE_RUNNER_PROBE --body true
gh variable set ENABLE_VERDACCIO_NPM --body true
```

## Images

Workflows push to `ghcr.io/<owner>/...` (`backstage`, `verdaccio`, `t3-code-relay`) and
`ghcr.io/<owner>/<repo>/...` (`devcontainer`, `actions-runner`), lowercased,
using the run's own `GITHUB_TOKEN`. Nothing is pushed to the upstream owner.

Static files cannot read variables and still name the upstream images:
`.devcontainer/devcontainer.json`, `devcontainer.build.json`,
`devcontainer-lock.json` and `.cursor/environment.json`. Point them at your own
images after your first successful build. The Argo values (runner image,
Verdaccio, Backstage) are overridden per deployment through `valueFiles`.

## Known limits

- `helm-charts` and `homepage-checks` run `git fetch origin master`; keep the
  default branch named `master`.
- `devcontainer-prebuild` builds its arm64 leg on `ubuntu-24.04-arm`, which GitHub provides for public repositories only. A private fork has to change that matrix entry.
- `release` only runs after you seed a `v*` tag (ADR-032).
- Pushing changes under `.github/workflows/` needs a token with the `workflow`
  scope.
- `scripts/check-fork-safe-workflows.sh` (run by the Terraform module guard)
  fails a PR that puts an owner literal, a hard-coded `gha-runners` or an
  unguarded `k3d-runner` job into a workflow.
