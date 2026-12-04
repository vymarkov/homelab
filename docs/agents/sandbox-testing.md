# Agent notes: sandbox testing (k3d)

Moved verbatim from `AGENTS.md` (loaded lazily; `AGENTS.md` links here).

## Local Kubernetes clusters

Pick the cluster by purpose:

| Purpose | Tool | Notes |
| --- | --- | --- |
| `kubectl`, Helm, Argo CD smoke tests, Terraform via `examples/complete/` | **`k3d`** via `just k3d-up` | [docs/k3d-dev-cluster.md](../k3d-dev-cluster.md), [docs/testing/ui-checks.md](../testing/ui-checks.md) |
| Production-like homelab | **k3s** (`hetzner-k3s`) | Not for disposable agent testing |

## Agent rules for local testing

- GitOps under test: `argocd/root-app.yaml` → `argocd/bootstrap/` (ApplicationSet)
  → `argocd/config/features.yaml` plus `features.<profile>.yaml` (`enabled` /
  `sourcePath`; overlays may set `name`, `enabled`, and optional
  `valueFiles`). Private GitHub
  from inside the cluster may need a git mirror or repo credentials; CNPG CRs
  stay OutOfSync until operator CRDs exist.
- **Reuse the running k3d cluster; never recreate it or its Tailscale
  Ingresses to get a clean state.** Each Tailscale Ingress hostname needs a
  Let's Encrypt certificate, and issuance is rate-limited. Read
  [docs/agents/tailscale-certificates.md](tailscale-certificates.md)
  before `just provision`, an Argo revision change, or disabling and
  re-enabling an app that owns an Ingress.
- **Required live k3d verify:** Before calling an implement PR, plan, or
  day-2 app change **done**, run a live check on the local **k3d** cluster
  (`just k3d-up` → `eval "$(just k3d-env)"` → Terraform via
  `examples/complete/` only). Helm template, `kubeconform`, unit scripts, and
  CI alone are not enough. Prove the change on the cluster: relevant Argo apps
  Synced/Healthy (or equivalent rollout Ready), plus a smoke that exercises
  the new behavior (HTTP/API, sync, or the feature's happy path). Record
  evidence in the PR (commands + outcome); do not commit secrets, OTP, or age
  keys. If Docker/k3d is unavailable, **stop** and say so — do not claim
  success offline. Owner may waive a sub-check in writing with a reason; a
  silent skip is not a pass. Wire new apps through `examples/complete/main.tf`
  **enabled by default** (literal `true`; see AGENTS.md **Examples wrappers**).
- After the sandbox is provisioned, Tailscale UI login (Pocket ID email OTP
  via Mailpit) is [docs/testing/ui-checks.md](../testing/ui-checks.md). Run
  those checks on the tailnet worker, not the cloud box. `mailpit_enabled`
  defaults true in `examples/complete/` (k3d SMTP catcher for UI OTP; set
  false to skip). Use `devbox run just mailpit-otp` (just must run inside
  devbox so k3d is on PATH; do not log its stdout).
  Playwright for those checks is pinned: `@playwright/mcp@0.0.83` and
  `playwright@1.56.1` / image `mcr.microsoft.com/playwright:v1.56.1-noble`.

## Post-merge cleanup for sandbox clusters

After merging a feature branch that was tested on a sandbox cluster (e.g.
`homelab-sandbox-*`), **always** clean up gitignored override files in
`examples/complete/` that point to the now-deleted branch:

1. **Reset `argocd_code_revision_override.auto.tfvars`** (or any `*.auto.tfvars`
   with `argocd_code_revision`) to `master` (or the next feature branch).
2. **Reset any `*_override.tf`** files (e.g. `t3_relay_override.tf`) that set
   `argocd_code_revision` to the same target.
3. **`export TF_VAR_env=<env-name>`** — without this, `tsSuffix` changes and
   every Ingress hostname changes.
4. **`terraform apply`** to let Terraform re-sync the `root` Application revision.

Without step 3, the `root` Argo app's `targetRevision` changes to a branch that
no longer exists → `root` becomes `Unknown`. Without step 4, the override files
remain stale and the cluster stays out of sync with the repo.

**When full `terraform plan` times out** (known on sandbox machines with limited
resources/network): apply only the affected resource:

```bash
# Apply only the root Application, not the full plan
terraform -chdir=examples/complete apply \
  -target='kubernetes_manifest.argocd_root' \
  -var='argocd_code_revision=<target-branch-or-commit>'
```

This is a last resort — full plan is always preferred. Record in the PR that
partial apply was used and why.
