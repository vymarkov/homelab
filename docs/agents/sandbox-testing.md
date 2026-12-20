# Agent notes: sandbox testing (k3d)

Reference notes for the k3d sandbox (loaded lazily; `AGENTS.md` links here).

## Local Kubernetes clusters

Pick the cluster by purpose:

| Purpose | Tool | Notes |
| --- | --- | --- |
| `kubectl`, Helm, Argo CD smoke tests, Terraform via `examples/complete/` | **`k3d`** via `just k3d-up` | [docs/k3d-dev-cluster.md](../k3d-dev-cluster.md), [docs/testing/ui-checks.md](../testing/ui-checks.md) |
| Production-like homelab | **k3s** (provisioned in the private `homelab-infra` repo) | Not for disposable agent testing |

## Agent rules for local testing

- GitOps under test: `argocd/root-app.yaml` → `argocd/bootstrap/` (ApplicationSet)
  → `argocd/config/features.yaml` plus `features.<profile>.yaml` (`enabled` /
  `sourcePath`; overlays may set `name`, `enabled`, and optional
  `valueFiles`). Private GitHub repositories need Argo CD repository
  credentials; CNPG CRs stay OutOfSync until operator CRDs exist.
- **Reuse the running k3d cluster** and prove every change live before
  calling it done; Docker/k3d down means NOT done. Both rules, the stop
  conditions and the evidence template are in the
  [`testing-app-changes`](../../.agents/skills/testing-app-changes/SKILL.md)
  skill; certificate limits behind the reuse rule:
  [tailscale-certificates.md](tailscale-certificates.md).
- After the sandbox is provisioned, Tailscale UI login (Pocket ID email OTP
  via Mailpit) is [docs/testing/ui-checks.md](../testing/ui-checks.md). Run
  those checks on the tailnet worker, not the cloud box. `mailpit_enabled`
  defaults true in `examples/complete/` (k3d SMTP catcher for UI OTP; set
  false to skip). Use `mise exec -- just mailpit-otp` (just must run through
  mise so k3d is on PATH; do not log its stdout).
  Playwright for those checks is pinned: `@playwright/mcp@0.0.83` and
  `playwright@1.56.1` / image `mcr.microsoft.com/playwright:v1.56.1-noble`.

## Driving a DevPod sandbox from outside

- `mise exec -- bash -c '…'`, not `bash -lc`: a login shell resets `PATH`
  and loses the mise tools (`k3d`, `kubectl`, `helm`).
- **SSH host alias** (not positional `devpod ssh`): DevPod writes
  `# DevPod Start <workspace>.devpod` … `# DevPod End` to
  `${SSH_CONFIG_PATH:-~/.ssh/config}` on `devpod up` (`--configure-ssh`,
  default true). Before remote work:
  `devpod status <ws>` is `Running`, the block exists, and
  `ssh -G <ws>.devpod` shows a `proxycommand`. Then run commands as
  `ssh <ws>.devpod 'bash -c "cd /workspaces/<ws> && …"'`.
  Details and lease rules: the `devpod-lease` agent skill.
- GitHub **git** / **gh** from the sandbox checkout must use that SSH path so
  the DevPod credentials server (`localhost:12049`) starts. Plain
  `docker exec` has no credential helper; avoid `devpod ssh <ws> -- cmd`
  (broken tunnel / no helper).
- A new sandbox without `examples/complete/terraform.tfstate` needs the SOPS
  age key at `~/.config/sops/age/keys.txt` before `just provision`; the owner
  decides where it comes from.

## DevPod test-checkout inventory

The sandbox's Terraform checkout — the **test-checkout**, the copy whose
`examples/complete/terraform.tfstate` has the highest serial — lives in
DevPod workspace **`homelab-sandbox-105`** at `/workspaces/homelab-sandbox-105`
(repo root). The fleet `homelab-sandbox-101`…`106` (docker provider) each
hold a homelab GitOps checkout (a workspace's recorded `devpod list` source
can lag repo renames — trust the checkout's own `git remote -v`); the ENV a
workspace serves defaults to its own name (`just provision` falls back to
`DEVPOD_WORKSPACE_ID`), which is why the sandbox Ingress host reads e.g.
`homepage-homelab-sandbox-105`. Which workspace is free: the `devpod-lease`
agent skill.

- **One live copy.** A throwaway session clone on the host (e.g. a scratch
  copy under `/tmp`) may temporarily hold the highest serial. At the
  next post-merge reset (skill step 8) migrate that state into the workspace
  checkout and delete the session clone — never keep two writable copies.
- The host cannot see inside a workspace VM; locate those copies over the
  SSH alias, as in the skill's step 2 `ssh <ws>.devpod …` probe.
- Snapshot 2026-12-20: the live state is serial 204 in the host session
  clone `/tmp/opencode/homelab` (branch `feat/eso-sops-steady-state`);
  workspace 105 still holds serial 99 on `feat/atlas-phase1` — migrate it
  at the next post-merge reset.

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
