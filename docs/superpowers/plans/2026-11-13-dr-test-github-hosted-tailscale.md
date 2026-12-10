# DR CI GitHub-hosted + kernel Tailscale Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Move `dr-test` to `ubuntu-24.04` with kernel Tailscale so CI reaches Pocket ID MagicDNS and runs Layer-3 OIDC (no `DR_SKIP_LAYER3_OIDC`).

**Architecture:** One job on GitHub-hosted Ubuntu installs pinned CLI tools (matching `devbox.json`), joins the tailnet like `verdaccio-npm.yml`, then runs the existing `just ci-e2e` / destroy path. Isolation asserts enforce hosted + Tailscale and forbid ARC-era skip/userspace.

**Tech Stack:** GitHub Actions `ubuntu-24.04`, `tailscale/github-action@v4`, Docker, k3d 5.9.0, Terraform 1.15.0, Helm 3.19.1, kubectl 1.33.3, just, sops 3.11.0, age 1.3.1, yq.

**Spec:** `docs/superpowers/specs/2026-11-13-dr-test-github-hosted-tailscale-design.md`

## Global Constraints

- `runs-on: ubuntu-24.04` only for this workflow (ADR-027 exception: MagicDNS/TUN).
- Tailscale: OAuth `TS_OAUTH_CLIENT_ID` / `TS_OAUTH_SECRET`, `tags: tag:ci`; no userspace, no SOCKS/`ALL_PROXY`.
- Do not set `DR_SKIP_LAYER3_OIDC` in the workflow.
- Tool versions match `devbox.json` pins listed in the spec; no full Nix/Devbox bake in the job.
- Keep same-repo `if`, unique `DR_TF_ENV_*`, destroy-before-k3d-delete, `timeout-minutes: 90`.
- Do not commit `.env`, decrypted secrets, or age private keys.

---

## File map

| File | Responsibility |
| --- | --- |
| `.github/workflows/dr-test.yaml` | Hosted runner, toolchain, Tailscale, drop Layer-3 skip |
| `examples/disaster-recovery/tests/isolation.sh` | Assert hosted + Tailscale; forbid skip/userspace |
| `examples/disaster-recovery/README.md` | CI notes for hosted + Layer-3 |
| `docs/decisions/ADR-027-github-self-hosted-runners.md` | F9 / table note: `dr-test` → `ubuntu-24.04` exception |
| `examples/disaster-recovery/scripts/provision.sh` | Keep `DR_SKIP_LAYER3_OIDC` opt-out for local only; trim ARC-only comment if stale |

---

### Task 1: Isolation asserts for hosted + Tailscale

**Files:**
- Modify: `examples/disaster-recovery/tests/isolation.sh` (workflow assert block ~175–200)
- Test: same file via `just --justfile examples/disaster-recovery/justfile test-isolation`

**Interfaces:**
- Consumes: path `$wf` = `.github/workflows/dr-test.yaml`, `$prov` = `scripts/provision.sh`
- Produces: fail-fast asserts that Task 2’s workflow must satisfy

- [ ] **Step 1: Replace ARC-era Tailscale/skip asserts with hosted asserts**

In `examples/disaster-recovery/tests/isolation.sh`, replace the block that currently requires `DR_SKIP_LAYER3_OIDC: "1"` and forbids `tailscale/github-action` with:

```bash
grep -Fq 'runs-on: ubuntu-24.04' "$wf" \
  || fail "dr-test must run on ubuntu-24.04 (kernel Tailscale / MagicDNS)"
grep -Fq 'tailscale/github-action@v4' "$wf" \
  || fail "dr-test must connect Tailscale (MagicDNS / Layer-3)"
grep -Fq 'TS_OAUTH_CLIENT_ID' "$wf" \
  || fail "dr-test must use TS_OAUTH_CLIENT_ID secret"
grep -Fq 'tag:ci' "$wf" || fail "dr-test Tailscale step must use tag:ci"
if grep -Fq 'DR_SKIP_LAYER3_OIDC: "1"' "$wf"; then
  fail "dr-test must not skip Layer-3 on GitHub-hosted (MagicDNS via TUN)"
fi
if grep -Fq 'userspace-networking' "$wf"; then
  fail "dr-test must use kernel Tailscale (no userspace-networking)"
fi
if grep -Eq 'ALL_PROXY=|socks5h://' "$wf"; then
  fail "dr-test must not export Tailscale SOCKS proxy on hosted TUN"
fi
grep -Fq 'DR_SKIP_LAYER3_OIDC' "$prov" \
  || fail "provision.sh must honor DR_SKIP_LAYER3_OIDC (local/opt-out)"
```

Keep the existing asserts for `SOPS_AGE_KEY`, `ARGOCD_TARGET_REVISION`, unique `DR_TF_ENV_*`, destroy-before-delete, no Hetzner/Neon.

- [ ] **Step 2: Run isolation (expect FAIL until Task 2 lands)**

Run:

```bash
just --justfile examples/disaster-recovery/justfile test-isolation
```

Expected: FAIL mentioning `ubuntu-24.04` and/or Tailscale (workflow still ARC + skip).

- [ ] **Step 3: Commit**

```bash
git add examples/disaster-recovery/tests/isolation.sh
git commit -m "$(cat <<'EOF'
test(dr): require hosted ubuntu-24.04 and kernel Tailscale in CI

Isolation must fail until dr-test leaves ARC skip/userspace and joins
the tailnet for Layer-3 MagicDNS.

EOF
)"
```

---

### Task 2: Rewrite `dr-test.yaml` for hosted + Tailscale + toolchain

**Files:**
- Modify: `.github/workflows/dr-test.yaml`
- Test: `just --justfile examples/disaster-recovery/justfile test-isolation`

**Interfaces:**
- Consumes: Task 1 asserts; secrets `SOPS_AGE_KEY`, `TS_OAUTH_CLIENT_ID`, `TS_OAUTH_SECRET`
- Produces: green isolation; CI job that can run `just ci-e2e` with Layer-3

- [ ] **Step 1: Rewrite workflow header, runner, env, steps**

Replace the file contents with (keep `on:` / `permissions` / `concurrency` / env cluster names as today; structure below is authoritative for changes):

```yaml
# Two-cluster k3d full-GitOps CNPG backup/restore (examples/disaster-recovery).
# GitHub-hosted ubuntu-24.04 (ADR-027 exception): kernel Tailscale for Pocket ID
# MagicDNS / Layer-3. SOPS for secrets.enc.yaml; no Neon.
name: DR Test - two local k3d clusters

on:
  pull_request:
    paths:
      - examples/disaster-recovery/**
      - argocd/config/features.dr-*.yaml
      - argocd/platform/cnpg-cluster/values-dr-*.yaml
      - argocd/profiles/dr-*/**
      - terraform/postgresql.tf
      - terraform/variables.tf
      - .github/workflows/dr-test.yaml
  push:
    branches:
      - master
      - refactor/examples-dr
    paths:
      - examples/disaster-recovery/**
      - argocd/config/features.dr-*.yaml
      - argocd/platform/cnpg-cluster/values-dr-*.yaml
      - argocd/profiles/dr-*/**
      - terraform/postgresql.tf
      - terraform/variables.tf
      - .github/workflows/dr-test.yaml
  workflow_dispatch:

permissions:
  contents: read

concurrency:
  group: dr-test-${{ github.workflow }}-${{ github.ref }}
  cancel-in-progress: true

jobs:
  dr-test:
    # Same-repo only (SOPS + Tailscale OAuth). Hosted exception for TUN/MagicDNS.
    if: github.event_name != 'pull_request' || github.event.pull_request.head.repo.full_name == github.repository
    runs-on: ubuntu-24.04
    timeout-minutes: 90
    env:
      DR_SOURCE_CLUSTER: dr-ci-src-${{ github.run_id }}
      DR_RECOVERY_CLUSTER: dr-ci-rec-${{ github.run_id }}
      DR_SOURCE_KUBECONFIG: ${{ github.workspace }}/kubeconfig-dr-ci-src
      DR_RECOVERY_KUBECONFIG: ${{ github.workspace }}/kubeconfig-dr-ci-rec
      DR_SOURCE_API_PORT: "6552"
      DR_RECOVERY_API_PORT: "6553"
      DR_RECOVERY_HTTP_PORT: "18082"
      DR_RECOVERY_HTTPS_PORT: "18445"
      S3_BUCKET: cnpg
      S3_REGION: garage
      GARAGE_S3_PORT: "19091"
      DR_GARAGE_ENV: ${{ github.workspace }}/examples/disaster-recovery/.env
      COMPOSE_PROJECT_NAME: dr-ci-${{ github.run_id }}
      DR_RUN_ID_FILE: ${{ github.workspace }}/.dr-ci-run-id
      DR_EVIDENCE_DIR: ${{ github.workspace }}/.dr-ci-evidence
      DOCKER_CONFIG: /tmp/docker-public
      DR_RESTORE_CLUSTER_NAME: "postgresql"
      SOPS_AGE_KEY: ${{ secrets.SOPS_AGE_KEY }}
      DR_TF_ENV_SOURCE: k3ddrs${{ github.run_id }}
      DR_TF_ENV_RECOVERY: k3ddrr${{ github.run_id }}
      ARGOCD_TARGET_REVISION: ${{ github.head_ref || github.ref_name }}

    steps:
      - uses: actions/checkout@v7

      - name: Install DR toolchain (devbox.json pins)
        run: |
          set -euo pipefail
          # terraform
          curl -fsSL -o /tmp/terraform.zip \
            "https://releases.hashicorp.com/terraform/1.15.0/terraform_1.15.0_linux_amd64.zip"
          sudo unzip -o /tmp/terraform.zip -d /usr/local/bin
          terraform version | head -1
          # helm
          curl -fsSL -o /tmp/helm.tgz \
            "https://get.helm.sh/helm-v3.19.1-linux-amd64.tar.gz"
          tar -xzf /tmp/helm.tgz -C /tmp
          sudo mv /tmp/linux-amd64/helm /usr/local/bin/helm
          helm version --short
          # kubectl
          curl -fsSL -o /tmp/kubectl \
            "https://dl.k8s.io/release/v1.33.3/bin/linux/amd64/kubectl"
          sudo install -m 0755 /tmp/kubectl /usr/local/bin/kubectl
          kubectl version --client
          # k3d
          curl -fsSL -o /tmp/k3d \
            "https://github.com/k3d-io/k3d/releases/download/v5.9.0/k3d-linux-amd64"
          sudo install -m 0755 /tmp/k3d /usr/local/bin/k3d
          k3d version
          # just
          curl -fsSL -o /tmp/just.tar.gz \
            "https://github.com/casey/just/releases/download/1.42.4/just-1.42.4-x86_64-unknown-linux-musl.tar.gz"
          tar -xzf /tmp/just.tar.gz -C /tmp just
          sudo install -m 0755 /tmp/just /usr/local/bin/just
          just --version
          # sops
          curl -fsSL -o /tmp/sops \
            "https://github.com/getsops/sops/releases/download/v3.11.0/sops-v3.11.0.linux.amd64"
          sudo install -m 0755 /tmp/sops /usr/local/bin/sops
          sops --version
          # age
          curl -fsSL -o /tmp/age.tar.gz \
            "https://github.com/FiloSottile/age/releases/download/v1.3.1/age-v1.3.1-linux-amd64.tar.gz"
          tar -xzf /tmp/age.tar.gz -C /tmp
          sudo install -m 0755 /tmp/age/age /usr/local/bin/age
          sudo install -m 0755 /tmp/age/age-keygen /usr/local/bin/age-keygen
          age --version
          # yq
          curl -fsSL -o /tmp/yq \
            "https://github.com/mikefarah/yq/releases/download/v4.45.4/yq_linux_amd64"
          sudo install -m 0755 /tmp/yq /usr/local/bin/yq
          yq --version
          docker version

      - name: Connect to Tailscale
        uses: tailscale/github-action@v4
        with:
          oauth-client-id: ${{ secrets.TS_OAUTH_CLIENT_ID }}
          oauth-secret: ${{ secrets.TS_OAUTH_SECRET }}
          tags: tag:ci

      - name: Isolation tests
        run: just --justfile examples/disaster-recovery/justfile test-isolation

      - name: Full GitOps CNPG backup and restore on two k3d clusters
        run: just --justfile examples/disaster-recovery/justfile ci-e2e

      - name: Tear down this run's clusters
        if: always()
        run: |
          set -euo pipefail
          just --justfile examples/disaster-recovery/justfile destroy-all || true
          k3d cluster delete "$DR_SOURCE_CLUSTER" || true
          k3d cluster delete "$DR_RECOVERY_CLUSTER" || true
          docker compose -f examples/disaster-recovery/compose.yml down -v || true
          rm -f "$DR_SOURCE_KUBECONFIG" "$DR_RECOVERY_KUBECONFIG"
          echo "destroyed TF + deleted clusters=$DR_SOURCE_CLUSTER $DR_RECOVERY_CLUSTER garage compose down"
```

Notes for the implementer:
- Prefer `hashicorp/setup-terraform@v4` / `azure/setup-helm@v4` **instead of** raw curl for terraform/helm if those actions resolve cleanly; keep kubectl/k3d/just/sops/age/yq as curl installs with the pins above. Either path must leave the same versions on `PATH`.
- Pin `just` to a concrete release (1.42.4 above) even if `devbox.json` says `just@latest` — CI must be reproducible.
- Do **not** add `DR_SKIP_LAYER3_OIDC`.
- Do **not** add `tailscaled-args` userspace.

- [ ] **Step 2: Run isolation locally**

```bash
just --justfile examples/disaster-recovery/justfile test-isolation
```

Expected: PASS (all asserts green).

- [ ] **Step 3: Update provision.sh comment (optional clarity)**

In `examples/disaster-recovery/scripts/provision.sh`, replace the ARC-oriented comment above `DR_SKIP_LAYER3_OIDC` with:

```bash
  # Layer-3 needs host→MagicDNS. CI on ubuntu-24.04 + Tailscale leaves this
  # unset. Set DR_SKIP_LAYER3_OIDC=1 only for local/offline (no tailnet).
```

- [ ] **Step 4: Commit**

```bash
git add .github/workflows/dr-test.yaml examples/disaster-recovery/scripts/provision.sh
git commit -m "$(cat <<'EOF'
ci(dr): run dr-test on ubuntu-24.04 with kernel Tailscale

Hosted TUN reaches Pocket ID MagicDNS for Layer-3; install pinned CLIs
matching devbox.json instead of the ARC runner image.

EOF
)"
```

---

### Task 3: Docs (README + ADR-027)

**Files:**
- Modify: `examples/disaster-recovery/README.md` (CI notes section)
- Modify: `docs/decisions/ADR-027-github-self-hosted-runners.md` (F9 table / `dr-test` row)

**Interfaces:**
- Consumes: Task 2 workflow shape
- Produces: documented ADR-027 exception

- [ ] **Step 1: README CI notes**

Replace the CI notes paragraph with:

```markdown
## CI notes

`dr-test` runs on GitHub-hosted `ubuntu-24.04` (ADR-027 exception) so
kernel Tailscale (`tag:ci`, secrets `TS_OAUTH_CLIENT_ID` /
`TS_OAUTH_SECRET`) can reach Pocket ID MagicDNS for Layer-3 OIDC. Do not
set `DR_SKIP_LAYER3_OIDC` in the workflow; use that opt-out only for
local/offline runs without a tailnet.
```

- [ ] **Step 2: ADR-027 F9 table**

Find the `dr-test.yaml` row in the F9 workflows table (or nearest workflow inventory). Set `runs-on` to `ubuntu-24.04` and note: **exception** — k3d + kernel Tailscale for MagicDNS/Layer-3; not a general host for homelab k3d. If the stale row still says Hetzner/`ubuntu-latest`, replace it with the current path-filtered k3d harness description matching the workflow.

- [ ] **Step 3: Commit**

```bash
git add examples/disaster-recovery/README.md docs/decisions/ADR-027-github-self-hosted-runners.md
git commit -m "$(cat <<'EOF'
docs(dr): document hosted ubuntu-24.04 Tailscale exception for dr-test

EOF
)"
```

---

### Task 4: Push and prove CI green

**Files:** none (ops)

- [ ] **Step 1: Push branch**

```bash
git push -u origin HEAD
```

- [ ] **Step 2: Watch `dr-test`**

```bash
gh run list --workflow=dr-test.yaml --branch="$(git branch --show-current)" --limit 3
gh run watch <run_id> --exit-status
```

Expected success path evidence in logs:
1. `Connect to Tailscale` succeeds without userspace
2. `Waiting for Pocket ID MagicDNS` → `Pocket ID MagicDNS HTTP 200` (or 302/204)
3. Layer-3 apply (not `DR_SKIP_LAYER3_OIDC=1`)
4. `ci-e2e` completes; teardown runs `destroy-all`

If MagicDNS still HTTP 000: capture `tailscale status`, Ingress ADDRESS, and stop — do not reintroduce ARC userspace without a new spec.

- [ ] **Step 3: Record outcome in PR** (commands + pass/fail); no secrets in the body.

---

## Spec coverage checklist

| Spec decision | Task |
| --- | --- |
| `ubuntu-24.04` | 2 |
| Kernel Tailscale `tag:ci` | 2 |
| No `DR_SKIP_LAYER3_OIDC` in CI | 1, 2 |
| Pinned toolchain, no Nix bake | 2 |
| Same-repo `if`, unique env, destroy order | 2 (preserved) |
| Isolation flip | 1 |
| README + ADR-027 note | 3 |
| CI green proof | 4 |
