# Custom ARC runner image (Devbox + DevPod + eget) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Ship a custom amd64 ARC runner image with full root `devbox.json` toolchain plus DevPod/eget, publish it to GHCR, pin it in the scale-set, and drop per-job DevPod installs.

**Architecture:** `Dockerfile` on `ghcr.io/actions/actions-runner` under `images/gha-runner/` (build context = repo root). Local `docker build` + smoke gate before CI. Hosted workflow `build-gha-runner-image.yml` publishes `ghcr.io/vymarkov/k8s-homelab/actions-runner:sha-<7>`. Scale-set values pin the same digest on `init-dind-externals` and `runner`. `env_from` leaves `devbox.json`; `.envrc` keeps loading `.env`.

**Tech Stack:** Docker, Nix + Jetify Devbox, eget, DevPod v0.6.15, GitHub Actions (`docker/build-push-action`), ARC Helm values, Argo CD.

**Spec:** `docs/superpowers/specs/2026-11-07-gha-runner-image-design.md`

## Global Constraints

- Base image pin (until first custom digest): `ghcr.io/actions/actions-runner:2.338.2@sha256:759a1d94a15b05941aba5196974ff43fe15b4cbba29b694b35cbc32a1166b232`
- DevPod: `v0.6.15` (`devpod-linux-amd64`)
- GHCR image: `ghcr.io/vymarkov/k8s-homelab/actions-runner` — tags `sha-<7>` (+ optional `master`); never `latest`
- Scale-set pins **`@sha256:…`** on both runner-related containers (same digest)
- Publish workflow runs on **`ubuntu-24.04`** + `jlumbroso/free-disk-space` (not `gha-runners`)
- Full root `devbox.json` / `devbox.lock` package set (no CI subset)
- Do not bake `.env` into the image
- Do not alter `/home/runner/run.sh` or `/home/runner/externals`
- DinD sidecar stays `docker:27.4.1-dind@sha256:3c8fb358b82767a38189e54a89a2ba8d71109f0a17efa87fd009ef8283c46df6`
- Commit only when the user asks (treat commit steps as optional)

## File map

| Path | Responsibility |
| --- | --- |
| `devbox.json` | Drop `env_from` |
| `images/gha-runner/Dockerfile` | Custom ARC runner image |
| `images/gha-runner/README.md` | Build, smoke, bump base pin |
| `images/gha-runner/smoke.sh` | Local/CI PATH smoke checks |
| `.github/workflows/build-gha-runner-image.yml` | Build/push to GHCR |
| `argocd/platform/gha-runner-scale-set/values.yaml` | Pin custom image digest |
| `.github/workflows/devcontainer-build-and-push.yml` | Remove Install Eget / Install DevPod |
| `docs/decisions/ADR-027-github-self-hosted-runners.md` | Short pointer to custom image |
| `docs/superpowers/specs/2026-11-07-gha-runner-image-design.md` | Spec (already approved) |

---

### Task 1: Remove `env_from` from `devbox.json`

**Files:**
- Modify: `devbox.json`
- Keep: `.envrc` (already uses `--env-file .env`)

**Interfaces:**
- Consumes: none
- Produces: `devbox.json` without `env_from`; direnv remains sole `.env` loader

- [ ] **Step 1: Write failing assert**

Run:

```bash
python3 - <<'PY'
import json
from pathlib import Path
d = json.loads(Path("devbox.json").read_text())
assert "env_from" not in d, f"env_from still present: {d.get('env_from')!r}"
print("ok: no env_from")
PY
```

Expected: `AssertionError` mentioning `env_from` still present.

- [ ] **Step 2: Remove `env_from`**

In `devbox.json`, delete the line:

```json
  "env_from": ".env",
```

Keep `"$schema"`, `"packages"`, and `"shell"` unchanged.

- [ ] **Step 3: Re-run assert**

Same Python one-liner as Step 1.

Expected: `ok: no env_from`

- [ ] **Step 4: Confirm `.envrc` still loads `.env`**

```bash
grep -F 'devbox generate direnv --env-file .env' .envrc
```

Expected: match on that line.

- [ ] **Step 5: Optional commit** (only if user asked)

```bash
git add devbox.json
git commit -m "$(cat <<'EOF'
chore(devbox): load .env via direnv only

EOF
)"
```

---

### Task 2: Dockerfile + smoke script + README

**Files:**
- Create: `images/gha-runner/Dockerfile`
- Create: `images/gha-runner/smoke.sh`
- Create: `images/gha-runner/README.md`

**Interfaces:**
- Consumes: root `devbox.json`, `devbox.lock`; base ARC pin from Global Constraints
- Produces: image that exposes `devpod`, `eget`, `devbox`, and Devbox packages on `PATH`; smoke script exit 0 inside the image

- [ ] **Step 1: Add `images/gha-runner/smoke.sh`**

```bash
#!/usr/bin/env bash
set -euo pipefail
devpod version
eget --version
devbox version
terraform version
kubectl version --client
helm version
# Pin spot-checks (must match root devbox.json)
terraform version | grep -F '1.15.0'
kubectl version --client | grep -E 'v?1\.33\.3'
helm version | grep -F 'v3.19.1'
echo "smoke ok"
```

- [ ] **Step 2: Add `images/gha-runner/Dockerfile`**

```dockerfile
# Custom ARC runner: official actions-runner + Devbox (full root lock) + eget + DevPod.
# Build from repo root:
#   docker build -f images/gha-runner/Dockerfile -t k8s-homelab/actions-runner:local .
ARG RUNNER_IMAGE=ghcr.io/actions/actions-runner:2.338.2@sha256:759a1d94a15b05941aba5196974ff43fe15b4cbba29b694b35cbc32a1166b232
FROM ${RUNNER_IMAGE}

ARG DEVPOD_VERSION=v0.6.15
USER root
ENV DEBIAN_FRONTEND=noninteractive

# eget + DevPod on a PATH segment that survives non-login Actions shells
RUN curl -fsSL -o /tmp/eget.sh https://zyedidia.github.io/eget.sh \
  && bash /tmp/eget.sh \
  && mv ./eget /usr/local/bin/eget \
  && chmod 755 /usr/local/bin/eget \
  && eget "https://github.com/loft-sh/devpod/releases/download/${DEVPOD_VERSION}/devpod-linux-amd64" \
       --to /usr/local/bin/devpod \
  && chmod 755 /usr/local/bin/devpod \
  && rm -f /tmp/eget.sh \
  && eget --version \
  && devpod version

USER runner
ENV USER=runner \
    HOME=/home/runner \
    DEVBOX_PROJECT_ROOT=/home/runner/devbox-env

# Single-user Nix (no daemon) + Devbox CLI
RUN curl -fsSL https://nixos.org/nix/install | sh -s -- --no-daemon \
  && . "$HOME/.nix-profile/etc/profile.d/nix.sh" \
  && curl -fsSL https://get.jetify.com/devbox | bash -s -- -f \
  && mkdir -p "$DEVBOX_PROJECT_ROOT"

COPY --chown=runner:runner devbox.json devbox.lock ${DEVBOX_PROJECT_ROOT}/
COPY --chown=runner:runner images/gha-runner/smoke.sh /usr/local/bin/gha-runner-smoke
# smoke.sh needs execute bit; COPY alone may not set it when owned as runner
USER root
RUN chmod 755 /usr/local/bin/gha-runner-smoke
USER runner

WORKDIR ${DEVBOX_PROJECT_ROOT}
RUN . "$HOME/.nix-profile/etc/profile.d/nix.sh" \
  && export PATH="$HOME/.nix-profile/bin:$HOME/.local/bin:$PATH" \
  && devbox version \
  && devbox install \
  && test -d "$DEVBOX_PROJECT_ROOT/.devbox/nix/profile/default/bin"

# Non-login shells (GitHub Actions) must see Nix + Devbox profile bins
ENV PATH="/home/runner/devbox-env/.devbox/nix/profile/default/bin:/home/runner/.nix-profile/bin:/home/runner/.local/bin:/usr/local/bin:${PATH}" \
    NIX_PROFILES="/nix/var/nix/profiles/default /home/runner/.nix-profile" \
    NIX_SSL_CERT_FILE=/etc/ssl/certs/ca-certificates.crt \
    NIX_PATH=/nix/var/nix/profiles/per-user/runner/channels

WORKDIR /home/runner
# Keep default CMD/ENTRYPOINT from base (run.sh for ARC)
```

If `devbox install` fails because Devbox lands outside `PATH`, adjust the install `RUN` to use the absolute binary under `$HOME/.local/bin/devbox` (Jetify default) and keep that directory on `ENV PATH`.

If the Nix profile path after install is not `.devbox/nix/profile/default/bin`, fix `ENV PATH` to the directory that actually contains `terraform`/`kubectl`/`helm` (discover with `find` during the local build in Task 3).

- [ ] **Step 3: Add `images/gha-runner/README.md`**

```markdown
# Custom ARC `actions-runner` image

Based on `ghcr.io/actions/actions-runner` with Jetify Devbox (root
`devbox.json` / `devbox.lock`), `eget`, and DevPod `v0.6.15`.

## Local build (required before CI workflow)

```bash
docker build -f images/gha-runner/Dockerfile -t k8s-homelab/actions-runner:local .
docker run --rm --entrypoint gha-runner-smoke k8s-homelab/actions-runner:local
```

## Publish

`.github/workflows/build-gha-runner-image.yml` →
`ghcr.io/vymarkov/k8s-homelab/actions-runner:sha-<7>`.

Pin digest in `argocd/platform/gha-runner-scale-set/values.yaml` on **both**
`init-dind-externals` and `runner`.

## Bump base runner

When GitHub deprecates the runner version (ARC auto-update is off):

1. Update `ARG RUNNER_IMAGE` / `FROM` digest (`docker buildx imagetools inspect`).
2. Rebuild, republish, update values digests.
```

- [ ] **Step 4: Optional commit** (only if user asked)

```bash
git add images/gha-runner/Dockerfile images/gha-runner/smoke.sh images/gha-runner/README.md
git commit -m "$(cat <<'EOF'
feat(gha-runner): add custom ARC image Dockerfile with Devbox toolchain

EOF
)"
```

---

### Task 3: Local build gate (blocks GH workflow)

**Files:**
- Test only (no new sources unless Dockerfile PATH fix from Task 2)

**Interfaces:**
- Consumes: Task 2 image definition
- Produces: proven local tag `k8s-homelab/actions-runner:local` that passes smoke

- [ ] **Step 1: Ensure Docker is up**

```bash
docker info >/dev/null
```

Expected: exit 0. If not, start Docker per `AGENTS.md` / `.cursor/start-docker.sh`.

- [ ] **Step 2: Build from repo root**

```bash
docker build -f images/gha-runner/Dockerfile -t k8s-homelab/actions-runner:local .
```

Expected: build succeeds. First build may take a long time (full Nix resolve). Disk: tens of GB possible.

- [ ] **Step 3: Smoke**

```bash
docker run --rm --entrypoint gha-runner-smoke k8s-homelab/actions-runner:local
```

Expected: ends with `smoke ok`. If `terraform`/`kubectl`/`helm` not found, fix `ENV PATH` in the Dockerfile (Task 2) and repeat Steps 2–3 — **do not start Task 4 until this passes**.

- [ ] **Step 4: Confirm ARC entrypoints still present**

```bash
docker run --rm --entrypoint bash k8s-homelab/actions-runner:local -lc \
  'test -x /home/runner/run.sh && test -d /home/runner/externals && echo arc-layout-ok'
```

Expected: `arc-layout-ok`

---

### Task 4: Add `build-gha-runner-image.yml`

**Files:**
- Create: `.github/workflows/build-gha-runner-image.yml`

**Interfaces:**
- Consumes: working Dockerfile from Tasks 2–3
- Produces: GHCR tags `sha-<7>` and `master` on push/dispatch; PR build without push

- [ ] **Step 1: Create the workflow**

```yaml
# Custom ARC runner image (images/gha-runner/) — Devbox + eget + DevPod.
# Spec: docs/superpowers/specs/2026-11-07-gha-runner-image-design.md
# pull_request -> build only (no push).
# push master / workflow_dispatch -> push
#   ghcr.io/vymarkov/k8s-homelab/actions-runner:{sha-<7>,master}
# Never `latest`. amd64 only. Hosted runner + free-disk-space (Nix bake).
name: Build GHA runner image

on:
  pull_request:
    paths:
      - "images/gha-runner/**"
      - "devbox.json"
      - "devbox.lock"
      - ".github/workflows/build-gha-runner-image.yml"
  push:
    branches:
      - master
    paths:
      - "images/gha-runner/**"
      - "devbox.json"
      - "devbox.lock"
      - ".github/workflows/build-gha-runner-image.yml"
  workflow_dispatch:

permissions:
  contents: read

jobs:
  build:
    if: github.event_name == 'pull_request'
    runs-on: ubuntu-24.04
    timeout-minutes: 180
    steps:
      - name: Checkout repository
        uses: actions/checkout@v7

      - name: Free disk space
        uses: jlumbroso/free-disk-space@v1.3.1
        with:
          tool-cache: false
          docker-images: true
          large-packages: true
          swap-storage: true

      - name: Set up Docker Buildx
        uses: docker/setup-buildx-action@v4

      - name: Build image (no push)
        uses: docker/build-push-action@v7
        with:
          context: .
          file: images/gha-runner/Dockerfile
          platforms: linux/amd64
          push: false
          load: true
          tags: ghcr.io/vymarkov/k8s-homelab/actions-runner:pr-${{ github.event.pull_request.number }}
          cache-from: type=gha
          cache-to: type=gha,mode=max

      - name: Smoke
        run: docker run --rm --entrypoint gha-runner-smoke "ghcr.io/vymarkov/k8s-homelab/actions-runner:pr-${{ github.event.pull_request.number }}"

  publish:
    if: github.event_name == 'push' || github.event_name == 'workflow_dispatch'
    runs-on: ubuntu-24.04
    timeout-minutes: 180
    permissions:
      contents: read
      packages: write
    steps:
      - name: Checkout repository
        uses: actions/checkout@v7

      - name: Free disk space
        uses: jlumbroso/free-disk-space@v1.3.1
        with:
          tool-cache: false
          docker-images: true
          large-packages: true
          swap-storage: true

      - name: Set up Docker Buildx
        uses: docker/setup-buildx-action@v4

      - name: Log into ghcr.io
        uses: docker/login-action@v4
        with:
          registry: ghcr.io
          username: ${{ github.actor }}
          password: ${{ secrets.GITHUB_TOKEN }}

      - name: Image tag
        id: meta
        run: echo "tag=sha-${GITHUB_SHA::7}" >> "$GITHUB_OUTPUT"

      - name: Build and push image
        uses: docker/build-push-action@v7
        with:
          context: .
          file: images/gha-runner/Dockerfile
          platforms: linux/amd64
          push: true
          tags: |
            ghcr.io/vymarkov/k8s-homelab/actions-runner:${{ steps.meta.outputs.tag }}
            ghcr.io/vymarkov/k8s-homelab/actions-runner:master
          cache-from: type=gha
          cache-to: type=gha,mode=max
```

- [ ] **Step 2: YAML sanity**

```bash
python3 -c "import yaml; yaml.safe_load(open('.github/workflows/build-gha-runner-image.yml'))"
```

Expected: exit 0 (needs PyYAML; if missing, `python3 -c 'import pathlib; pathlib.Path(\".github/workflows/build-gha-runner-image.yml\").read_text()' && grep -q 'Build GHA runner image' .github/workflows/build-gha-runner-image.yml`).

- [ ] **Step 3: Optional commit** (only if user asked)

```bash
git add .github/workflows/build-gha-runner-image.yml
git commit -m "$(cat <<'EOF'
ci: add build-gha-runner-image workflow for custom ARC image

EOF
)"
```

- [ ] **Step 4: Publish first image**

Merge to `master` or run `workflow_dispatch` on the workflow once it exists on the default branch. Record the digest:

```bash
docker buildx imagetools inspect ghcr.io/vymarkov/k8s-homelab/actions-runner:master \
  --format '{{json .Manifest}}'
# or:
crane digest ghcr.io/vymarkov/k8s-homelab/actions-runner:master
```

Save the `sha256:…` for Task 5 (do not invent a digest).

---

### Task 5: Pin custom image in scale-set values

**Files:**
- Modify: `argocd/platform/gha-runner-scale-set/values.yaml`

**Interfaces:**
- Consumes: published digest from Task 4 Step 4
- Produces: both `init-dind-externals` and `runner` use
  `ghcr.io/vymarkov/k8s-homelab/actions-runner:<tag>@sha256:…`

- [ ] **Step 1: Update header comment**

Near the existing “Runner image pin” comment block, add that the pin is now the **custom** image (Devbox/DevPod/eget), still digest-pinned; bump by rebuilding `images/gha-runner` when the upstream ARC version is deprecated.

- [ ] **Step 2: Replace both image lines**

Replace:

```yaml
        image: ghcr.io/actions/actions-runner:2.338.2@sha256:759a1d94a15b05941aba5196974ff43fe15b4cbba29b694b35cbc32a1166b232
```

(in `init-dind-externals` and `runner`) with:

```yaml
        image: ghcr.io/vymarkov/k8s-homelab/actions-runner:master@sha256:<DIGEST_FROM_TASK_4>
```

Use the real digest from Task 4. Prefer tagging with `master@sha256:…` or `sha-<7>@sha256:…` — digest is authoritative.

- [ ] **Step 3: Assert both containers share the same image string**

```bash
yq -r '
  .template.spec.initContainers[] | select(.name=="init-dind-externals") | .image
' argocd/platform/gha-runner-scale-set/values.yaml
yq -r '
  .template.spec.containers[] | select(.name=="runner") | .image
' argocd/platform/gha-runner-scale-set/values.yaml
```

Expected: identical strings; both contain `k8s-homelab/actions-runner` and `@sha256:`.

- [ ] **Step 4: DinD unchanged**

```bash
yq -r '
  .template.spec.initContainers[] | select(.name=="dind") | .image
' argocd/platform/gha-runner-scale-set/values.yaml
```

Expected: still starts with `docker:27.4.1-dind@sha256:`.

- [ ] **Step 5: Sync / verify ARC**

After Argo syncs `self-hosted-github-runners`, run a trivial workflow on `gha-runners` (or wait for next job) and confirm the runner pod image matches the pin (`kubectl -n arc-runners get pod -o wide` / describe). Confirm `docker info` still works in a job that uses Docker.

- [ ] **Step 6: Optional commit** (only if user asked)

```bash
git add argocd/platform/gha-runner-scale-set/values.yaml
git commit -m "$(cat <<'EOF'
feat(runners): pin custom Devbox ARC runner image by digest

EOF
)"
```

---

### Task 6: Slim `devcontainer-build-and-push.yml`

**Files:**
- Modify: `.github/workflows/devcontainer-build-and-push.yml`

**Interfaces:**
- Consumes: Task 5 (runners already have `devpod`/`eget` on PATH)
- Produces: workflow without Install Eget / Install DevPod steps

- [ ] **Step 1: Delete install steps**

Remove the entire steps named **Install Eget** and **Install DevPod CLI** (the `run:` blocks that curl eget.sh and `eget … devpod-linux-amd64`).

Keep: Checkout, cosign, Buildx, login, metadata, and **Build DevContainer And Push To Registry** (`devpod version`, `devpod provider add docker`, `devpod build …`).

- [ ] **Step 2: Grep gate**

```bash
! grep -n 'Install Eget\|Install DevPod CLI\|eget.sh\|devpod-linux-amd64' \
  .github/workflows/devcontainer-build-and-push.yml
grep -n 'devpod provider add docker' .github/workflows/devcontainer-build-and-push.yml
```

Expected: first command finds nothing (exit 0 with `!`); second finds the build step.

- [ ] **Step 3: Optional commit** (only if user asked)

```bash
git add .github/workflows/devcontainer-build-and-push.yml
git commit -m "$(cat <<'EOF'
ci(devpod): rely on ARC image for DevPod/eget instead of per-job install

EOF
)"
```

---

### Task 7: ADR-027 pointer

**Files:**
- Modify: `docs/decisions/ADR-027-github-self-hosted-runners.md`

**Interfaces:**
- Consumes: custom image path + workflow name from earlier tasks
- Produces: documented bump procedure for the custom pin

- [ ] **Step 1: Add a short subsection** under Native vs custom / runner image pin area (or Follow-up tickets as “done” note)

Include:

- Custom image lives at `images/gha-runner/`; published by `build-gha-runner-image.yml` to `ghcr.io/vymarkov/k8s-homelab/actions-runner`.
- Values pin that digest on **both** `init-dind-externals` and `runner`.
- Bump: update Dockerfile `FROM` when upstream runner version is deprecated → rebuild → update values digests.
- Spec/plan: `docs/superpowers/specs/2026-11-07-gha-runner-image-design.md`, `docs/superpowers/plans/2026-11-07-gha-runner-image-plan.md`.

- [ ] **Step 2: Optional commit** (only if user asked)

```bash
git add docs/decisions/ADR-027-github-self-hosted-runners.md
git commit -m "$(cat <<'EOF'
docs(ADR-027): document custom Devbox ARC runner image

EOF
)"
```

---

## Spec coverage (self-review)

| Spec requirement | Task |
| --- | --- |
| Dockerfile on ARC base + Devbox full lock + eget + DevPod 0.6.15 | 2 |
| Local build gate before GH workflow | 3 |
| `build-gha-runner-image.yml` on ubuntu-24.04 + free-disk-space | 4 |
| GHCR `sha-<7>` (+ `master`), never `latest` | 4 |
| Same digest on init + runner | 5 |
| Slim DevPod workflow installs | 6 |
| Drop `env_from`; keep `.envrc` | 1 |
| ADR / README bump notes | 2, 7 |
| No DinD sidecar change | 5 Step 4 |
| amd64 only | 4 |

## Placeholder / consistency check

- No TBD digests in committed values — Task 5 uses digest recorded from Task 4 publish.
- DevPod version `v0.6.15` matches current workflow and Dockerfile `ARG`.
- Base runner pin matches values.yaml as of 2026-11-07 until replaced by custom digest.
