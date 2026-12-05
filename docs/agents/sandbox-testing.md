# Agent notes: sandbox testing (k3d)

Reference notes for the k3d sandbox (loaded lazily; `AGENTS.md` links here).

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

## Procedure: `testing-app-changes` skill

The step-by-step procedure — static checks, locating the state checkout and
`env`, baseline, pointing the sandbox at a branch, plan/apply stop
conditions, per-change verification, the PR evidence template, and the
**post-merge reset to `master`** — lives in the
[`testing-app-changes`](../../.agents/skills/testing-app-changes/SKILL.md)
skill. Two facts it relies on, kept here because older notes got them wrong:

- The sandbox follows a branch through a gitignored
  `examples/complete/*_override.tf` with
  `module "k8s" { argocd_code_revision = "<branch>" }`, in the checkout that
  holds the cluster's `terraform.tfstate`. `argocd_code_revision` is **not** a
  variable of `examples/complete` (`main.tf` sets it to `"master"`), so an
  `.auto.tfvars` entry or `-var=argocd_code_revision=…` does not work.
- Terraform merges override files in lexical order. Every
  `*_override.tf` that sets `argocd_code_revision` (for example
  `t3_relay_override.tf`) must name the same revision, or the last one wins.
