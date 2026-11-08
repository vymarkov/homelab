---
name: devcontainer-setup-cache
description: >-
  Sets up Dev Container image caching for a GitHub repo that publishes to GHCR:
  bake config with cacheFrom, thin image pin, GitHub Actions prebuild push with
  native GITHUB_TOKEN (packages: write; grant repo Write on PAT-created
  packages), and a verify loop that proves remote cache hits after deleting
  local images. Use when enabling or fixing Dev Container GHCR cache/prebuild
  for a repo, wiring cacheFrom, or debugging write_package / missing packages
  scopes on GHCR.
---

# Setup Dev Container cache (GitHub + GHCR)

**Goal:** enable a GitHub repo to **cache Dev Container builds via GHCR** so
rebuilds and CI do not reinstall Features from scratch. Assumes GitHub +
**ghcr.io** packages push/pull.

## 1. Naming and configs

**Image:** `ghcr.io/<owner>/<repo>/devcontainer:<tag>` — tip
`:<default_branch>` plus `sha-<short>`.

**Bake file** (required) — `.devcontainer/devcontainer.build.json`:

```json
"build": {
  "dockerfile": "Dockerfile",
  "context": "..",
  "cacheFrom": [
    "ghcr.io/<owner>/<repo>/devcontainer:<default_branch>"
  ]
}
```

CI builds this file. Optional thin `.devcontainer/devcontainer.json` can pin
`"image": "ghcr.io/…/devcontainer:<default_branch>"` for fast day-to-day starts.

## 2. CI (push cache to GHCR)

### Prebuild workflow

- Triggers: `workflow_dispatch`, schedule, `push` to default branch filtered to
  `.devcontainer/**` and the workflow file.
- `permissions: contents: read`, `packages: write`.
- Login with **`secrets.GITHUB_TOKEN`** and username `${{ github.actor }}`
  (docker/login-action). Job `permissions: contents: read, packages: write`.
- Prefer letting **CI create the package** on first push (avoid a local probe
  push that owns the package under a user PAT).
- If the package already exists (PAT-created), grant this repository **Write**
  under GHCR Package settings → Manage Actions access. Do not add a long-lived
  PAT for CI in this lab (`GHCR_TOKEN` remains as an unused leftover secret).
- `devcontainers/ci@v0.3`:
  - `configFile` → bake file
  - `imageName` → `ghcr.io/<owner>/<repo>/devcontainer`
  - `cacheFrom` → same package (no tag, or tip)
  - `imageTag: <default_branch>,sha-<short>`
  - `push: always`

### `.dockerignore` (when `"context": ".."`)

Deny-by-default; allowlist what the bake Dockerfile `COPY`s:

```dockerignore
*
!.devcontainer
!.devcontainer/**
```

### Confirm CI

```bash
gh run list --limit 10
gh run view <id> --log-failed
# Expect GHCR tags: <default_branch>, sha-*
```

### Edge case: `write_package` / `denied: denied`

If the build succeeds but push fails, the package was likely first published
by a **user PAT**; Actions `GITHUB_TOKEN` has no Write on it until:

1. GitHub → the package → Package settings → **Manage Actions access**
2. Add repository `<owner>/<repo>` with role **Write**

This lab does **not** fall back to a long-lived `GHCR_TOKEN` PAT in
workflows. Native `GITHUB_TOKEN` is the login.

## 3. Verify (required before setup done)

Warm rebuild must use **registry `cacheFrom`**, not local layers.
**Fail if local images were not removed** before warm.

```bash
# Clear local copies (required before warm)
docker images 'ghcr.io/<owner>/<repo>/devcontainer' -q | sort -u | xargs -r docker rmi -f
docker images 'ghcr.io/<owner>/<repo>/devcontainer'   # expect empty
docker builder prune -af
```

1. **Seed `:<default_branch>`** (prefer CI tip). Local build + push only if needed:

   ```bash
   time devcontainer build \
     --workspace-folder . \
     --config .devcontainer/devcontainer.build.json \
     --image-name ghcr.io/<owner>/<repo>/devcontainer:local-test
   docker tag ghcr.io/<owner>/<repo>/devcontainer:local-test \
     ghcr.io/<owner>/<repo>/devcontainer:<default_branch>
   docker push ghcr.io/<owner>/<repo>/devcontainer:<default_branch>
   ```

2. **Clear locals** (recipe above).

3. **Warm rebuild** (same bake config, no Feature changes):

   ```bash
   time devcontainer build \
     --workspace-folder . \
     --config .devcontainer/devcontainer.build.json \
     --image-name ghcr.io/<owner>/<repo>/devcontainer:local-warm
   ```

Log must show `importing cache manifest from ghcr.io/…/devcontainer:<default_branch>`;
Feature layers largely `CACHED`; warm much faster than a cold Feature rebuild.
Fail if rmi skipped, warm ≈ cold, or full Feature reinstall.

## 4. GHCR permission pitfalls

| Symptom | Fix |
| --- | --- |
| Local: token scopes mismatch | Packages read/write PAT → `docker login ghcr.io -u <user> --password-stdin` |
| CI: `write_package` / `denied` after a successful build | Grant repo **Write** on the GHCR package (Manage Actions access); keep native `GITHUB_TOKEN` |
| Thin `"image":` / Codespaces: `No manifest found` | CI has not published `:<default_branch>`, or private package lacks pull access |

## Checklist

1. Bake has `cacheFrom` → `…/devcontainer:<default_branch>` (optional thin pins same tip).
2. Prebuild CI pushes `…/devcontainer:<default_branch>` + `sha-*` with **`GITHUB_TOKEN`** + `packages: write`.
3. `.dockerignore` allowlists bake `COPY` paths.
4. Verify: push → **delete local images** → warm → remote cache hit.
5. Only if `write_package` fails: grant the repo Write on the GHCR package.
