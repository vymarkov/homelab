# ADR-033: Prefer committed Git state over runtime scripts for GitOps

- Status: Accepted (2026-11-14)
- Date: 2026-11-14
- Deciders: repository owner
- Related:
  - [ADR-002](ADR-002-argocd-gitops-minimal-terraform.md) (Argo CD GitOps,
    minimal Terraform)
  - [ADR-003](ADR-003-two-command-platform-bootstrap.md) (bootstrap; the
    `root` Application / field-manager note)
  - `argocd/root-app.yaml`, `argocd/bootstrap/applicationset.yaml`,
    `argocd/profiles/disaster-recovery-test/kustomization.yaml`
  - `examples/disaster-recovery/README.md`,
    `examples/disaster-recovery/tests/isolation.sh`

## Context

The local k3d disaster-recovery harness used to _repin_ its branch at run time.
A `pin_git_revision` helper read the current branch, then rewrote the live
GitOps objects with `yq` + server-side `kubectl`:

- `Application/root` `.spec.source.targetRevision`, and
- the generated apps' `targetRevision` inside the `ApplicationSet`
  (`spec.templatePatch`, whose `bootstrap/applicationset.yaml` source hardcodes
  `targetRevision: HEAD`).

That is the same mutation pattern AGENTS.md already warns about: it registered
the field manager `kubectl-patch` on `.spec.source.targetRevision`, so the next
`terraform apply` / `just provision` failed with:

```text
Apply failed with 1 conflict: conflict with "kubectl-patch" using
argoproj.io/v1alpha1: .spec.source.targetRevision
```

The pin was also invisible in Git: what the cluster actually synced depended on
which branch happened to be checked out (or on `ARGOCD_TARGET_REVISION`) at run
time, and it disappeared on a detached-HEAD CI checkout.

## Decision

**A cluster-side GitOps value belongs in Git.** If an Argo
Application/ApplicationSet `revision`/`targetRevision`, a feature flag, or a
manifest field can be set by editing a committed file and letting
Terraform/Argo apply it, set it there. Terraform (or Argo) stays the single
field manager; no mutator rewrites the live object.

Runtime mutation with `kubectl`/`yq`/`patch` is a **last resort**, only when Git
genuinely cannot express the value (e.g. testing an unmerged branch that is not
reachable as a committed pin), and then it must be **temporary and documented**
with a known revert.

## Consequences

- **Deterministic.** The synced revision is a reviewed, committed value — the
  same on every machine and in CI. `git log` explains what the cluster ran.
- **No field-manager conflicts.** Terraform keeps ownership of
  `.spec.source.targetRevision`; the `kubectl-patch` conflict cannot arise.
- **A committed pin can be forgotten.** Because a branch pin is a real edit
  (not runtime-detected), it needs a guard that fails loudly on a stale or
  half-reverted value. In this repo `examples/disaster-recovery/tests/isolation.sh`
  is that guard: it requires `argocd/root-app.yaml` to track `HEAD` and the DR
  profile to pin no branch revision.
- **Single-branch vs arbitrary-PR-branch tradeoff.** A committed pin supports
  one branch per checkout: to test branch X you commit X as the pin and push.
  The runtime repin could follow whatever branch the working tree was on.
  Accepted — Argo fetches the **named branch** from the remote, so the synced
  revision is that branch, not the local checkout or CI's merge commit. The
  merge PR reverts the pin to `HEAD`; arbitrary one-off PR-branch testing is the
  documented last-resort exception.

## Worked example: the DR harness

The same change that deleted `examples/disaster-recovery/scripts/` (marker,
backup, restore-check and provision logic) replaced `pin_git_revision` with a
committed pin:

1. `argocd/root-app.yaml` `.spec.source.targetRevision` named the working branch
   pre-merge (e.g. `refactor/examples-dr`); Terraform applies it, so Terraform
   remains the field manager.
2. `argocd/profiles/disaster-recovery-test/kustomization.yaml` pinned the
   ApplicationSet generator `revision` to the same branch, so the profile was
   fetched from it. The generated apps' source `targetRevision` stays `HEAD`
   (`bootstrap/applicationset.yaml` hardcodes it) — the overlay guard allows
   only the overlay path plus the generator revision pin.
3. `tests/isolation.sh` guards a stale/forgotten revert.

The pre-merge pin was reverted when `refactor/examples-dr` merged to `master`:
the steady state is `root-app.yaml` = `HEAD` with the DR profile differing from
prod only in the overlay path and pinning no revision. `tests/isolation.sh`
enforces that steady state.

See `examples/disaster-recovery/README.md` §"No runtime repin".
