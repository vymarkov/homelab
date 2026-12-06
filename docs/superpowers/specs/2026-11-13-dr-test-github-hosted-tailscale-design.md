# DR CI on GitHub-hosted runners + kernel Tailscale (Layer-3)

**Date:** 2026-11-13  
**Status:** Approved  
**Scope:** `.github/workflows/dr-test.yaml`, `examples/disaster-recovery/tests/isolation.sh`,
`examples/disaster-recovery/README.md`, short ADR-027 note (F9 / workflow table)

## Goal

Run the full two-cluster k3d CNPG DR job on **`ubuntu-24.04`** (GitHub-hosted)
with **kernel** Tailscale (`tailscale/github-action@v4`, `tag:ci`, no userspace)
so the runner can curl Pocket ID MagicDNS and complete **Layer-3** OIDC
(`pocketid_oidc_enabled=true`). Remove `DR_SKIP_LAYER3_OIDC` from CI.

## Non-goals

- Mounting `/dev/net/tun` into ARC `gha-runners` pods
- VM/systemd self-hosted runners
- Changing `verdaccio-npm.yml` or other workflows
- Making Tailscale operator devices ephemeral
- Broad permission to run arbitrary k3d jobs on GitHub-hosted (this is a
  **documented exception** for DR MagicDNS/TUN only)

## Context

- ARC `gha-runners` bake `k3d`/`just`/terraform via the custom image +
  Devbox, but pods lack `/dev/net/tun`. Kernel Tailscale never starts;
  userspace + SOCKS still timed out to the job’s own k3d MagicDNS
  (HTTP 000 for ~10s per attempt).
- `verdaccio-npm.yml` already proves `ubuntu-24.04` + OAuth `tag:ci` reaches
  MagicDNS with kernel TUN (no Docker/k3d there).
- ADR-027 preferred k3d on owner ARC machines; DR Layer-3 needs TUN, so
  hosted is the chosen exception for this workflow only.

## Decisions

1. **`runs-on: ubuntu-24.04`** for `dr-test` (replace `gha-runners`).
2. **Tailscale:** same as Verdaccio — `tailscale/github-action@v4`,
   `oauth-client-id` / `oauth-secret` from `TS_OAUTH_*`, `tags: tag:ci`.
   **No** `--tun=userspace-networking`, **no** SOCKS/`ALL_PROXY`.
3. **Layer-3 on:** do **not** set `DR_SKIP_LAYER3_OIDC` in the workflow.
   `provision.sh` keeps the opt-out for local/offline use only.
4. **Toolchain on hosted:** ARC’s custom image is unavailable. Add an
   explicit install step that puts **pinned** tools on `PATH`, versions
   matching `devbox.json` where listed:
   - Docker: stock on `ubuntu-24.04` (engine + CLI)
   - `terraform` 1.15.0 (`hashicorp/setup-terraform`)
   - `helm` 3.19.1 (`azure/setup-helm`)
   - `kubectl` 1.33.3
   - `k3d` 5.9.0
   - `just`, `sops` 3.11.0, `age` 1.3.1, `yq` (go/yq)
   - Do **not** run a full Nix/Devbox bake on every DR job (too heavy;
     ARC image already paid that cost at image build).
5. **Fork / same-repo `if`:** keep (skip fork PRs). Hosted still must not
   run untrusted fork code with `SOPS_AGE_KEY` / Tailscale OAuth.
6. **Everything else unchanged:** unique `DR_TF_ENV_SOURCE` /
   `DR_TF_ENV_RECOVERY`, `ARGOCD_TARGET_REVISION`, AppSet pin wait,
   Garage compose, `destroy-all` before `k3d cluster delete`,
   `timeout-minutes: 90`, path filters, concurrency group.
7. **Docs:** README CI notes + ADR-027 F9 row: `dr-test` → `ubuntu-24.04`
   (exception: MagicDNS/Layer-3 needs kernel TUN). Workflow header comment
   updated (drop “ARC only / DinD MTU”).

## Isolation asserts

Flip ARC-era guards:

- Require `runs-on: ubuntu-24.04`
- Require `tailscale/github-action@v4`, `TS_OAUTH_CLIENT_ID`, `tag:ci`
- Forbid `DR_SKIP_LAYER3_OIDC: "1"` in the workflow
- Forbid `userspace-networking` / SOCKS proxy export in the workflow
- Keep unique env, destroy-before-delete, SOPS, no Hetzner/Neon

## Error handling / teardown

Unchanged: `if: always()` → `destroy-all` → `k3d cluster delete` → compose
`down`. Tailscale action post-step disconnects the ephemeral node.

## Success criteria

CI green on this branch: Tailscale Connected → Pocket ID MagicDNS
HTTP 200/302/204 → Layer-3 apply → marker/backup/restore → teardown.

## Implementation sketch (not the plan)

1. Rewrite `dr-test.yaml` runner + Tailscale + toolchain + drop skip.
2. Update `isolation.sh` and README; ADR-027 one-line table/note.
3. Push; watch `dr-test` until green.
