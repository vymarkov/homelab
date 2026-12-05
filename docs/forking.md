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

## Consumer overlay values (ADR-040)

A deployment that consumes this repo as a Terraform module can add its own
Helm values to named helm apps without forking:
`argocd_overlay_repo_url`, `argocd_overlay_revision`, `argocd_overlay_path`
and `argocd_overlay_apps` (see `examples/complete/README.md`). The module never
names a consumer repo; everything comes from your root module.

- **Order:** your file `$overlay/<path>/<name>.yaml` applies after the
  module's values and before the cluster parameters (`global.baseDomain`,
  `global.tsSuffix`), which an overlay cannot change.
- **Maps merge, lists replace.** Overriding one element of a list means
  copying the whole list, which you then own.
- **Upgrade coupling.** Your overlay revision and the module pin move
  independently. Read `CHANGELOG.md` before a module bump: renaming an
  Application or a value key is a breaking change, and an overlay that still
  uses the old name stops applying without an error.
- **Credentials:** with `argocd_github_token` set, the module creates
  `repo-overlay` only for a `https://github.com/` overlay URL. For any other
  host, an SSH URL or a GitHub App, create your own Argo CD `repository` Secret
  for the URL.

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
