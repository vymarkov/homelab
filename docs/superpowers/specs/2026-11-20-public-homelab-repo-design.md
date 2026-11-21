# Public `homelab` repo: design for implementing ADR-034

**Date:** 2026-11-20  
**Status:** Draft (approach A chosen; spec not yet approved)  
**Scope:** Turns [ADR-034](../../decisions/ADR-034-public-homelab-repo.md) into a
buildable design. Covers the code and manifest changes needed in
`k8s-homelab` so it can be copied to `vymarkov/homelab` (public) and consumed
by `homelab-infra` (private). Facts below were checked against `origin/master`
(721 commits) on 2026-11-20.

## Goal

Other developers can reuse the Terraform module and the Argo CD manifests with
their own secrets and values, and the owner cluster keeps running from the
same code with no recreate (`terraform plan` shows 0 destroy).

## Non-goals

- Retiring `k8s-homelab` (Phase 6, separate decision).
- Any change to `homelab-infra/terraform-k8s`.
- Making `k8s-homelab` itself public (ADR-034 Q5, default no).
- Changing the Argo/Terraform split (ADR-002, ADR-003) or the SOPS operator
  model (ADR-005).

## Anti-goals (a failure even if it technically works)

- Any owner `*.enc.*` file, key, or owner email in the public repo or its history.
- Any self-hosted runner reachable from a public-repo workflow.
- A consumer needing to fork the public repo just to change a hostname or image.
- A public change that silently breaks the owner cluster because the code tag
  and the values repo drifted apart (see Design 3).

## Verified baseline

| ADR claim | Result on `origin/master` |
| --- | --- |
| 3 `.sops.yaml` rules, one recipient | True (also a 4th-purpose `\.env$` rule, same key) |
| 14 `SopsSecret` CRs in `argocd/`; table by app | True; counts per app match |
| 7 hard-coded repo URLs | True: 4 are Application sources, 3 are git-generator `repoURL`s. Generators use `revision: HEAD`, Applications `targetRevision: HEAD` |
| 681 commits | **Stale: 721** |
| Author emails exposed | True: 8 distinct, including two employer-domain addresses |
| Tailnet `tailc64409` in 13 non-doc files | **Stale: 2** (`catalog-info.yaml`, `runner-probe.yaml`). ADR-035 (#113) merged; ADR-034 still lists it as open |
| Other owner values | `ghcr.io/vymarkov` ~22 files; `192.168.8.231` 3; `lazyorange.xyz` 3 (+1 test); `k8s-homelab.vymarkov/*` annotation 2; `githubConfigUrl` and Backstage catalog URL confirmed |
| `argocd_features_profile` is a closed enum | True (`prod`, `k3d`, `disaster-recovery-test`) |
| kustomize `test` ops tied to prod overlay | True (`profiles/k3d`, `profiles/disaster-recovery-test`) |
| `terraform/` backend-free, owner roots and tfvars moved, module guard | True (`terraform-module.yaml`; #124 closed) |
| `dr-test` on `k3d-runner` with `SOPS_AGE_KEY` | True |
| Multi-source `ref: values` exists for `sourceKind: helm` | True, but `ref: values` points at the same repo as the code; no `$code` ref yet |
| Existing tags `v0.1.0`-`v0.2.0` | **Stale: `v0.1.0`-`v0.4.1`** |
| `examples/minimal`, `just secrets-init` | Do not exist yet (planned, Phases 3-4) |
| #126 blocks Phase 1 | True, still open |
| "about 8 distinct values" across the 14 secrets | **Unverified** (values are encrypted; needs the key) |

### ADR-034 corrections (applied 2026-11-20, items 1-3; 4-5 pending)

1. 681 -> 721 commits; tags `v0.1.0`-`v0.4.1`.
2. Context §4: tailnet is already parameterized by ADR-035. Remaining owner
   values are the list above. Mark #112 as covered by #113 or re-scope it.
3. Decision §2: the `cloudflare` provider (ADR-036) is configured from a
   variable but gated on `local.cloudflare_public_enabled`, so it stays in the
   module with `pocketid`, `coderd`, `argocd`. Add it to the list. ADR-036
   (#115) is still unmerged, so cross-reference it as pending.
4. PR #125 body still lists "owner-only roots" as an open question; the ADR
   answers it.
5. The branch is 24 commits behind `master`; rebase before merge.

## Constraints

- Argo CD >= 2.6 for multi-source; app names must not change (re-point, not recreate).
- `terraform/` stays backend-free; AGENTS.md rules (ADR-005, ADR-015, ADR-019,
  ADR-033, no new `examples/` variables without approval) apply to every phase.
- Public CI: GitHub-hosted runners only, no repository secrets.
- Phase 1 needs green `master` (#126).

## Approaches considered

**A. Parameterize first, copy second (ADR "suggested alternative").** Do Phase 2
inside `k8s-homelab`, verify on prod, then copy with fresh history.
- Pro: copy starts clean; prod proves every change; one `gitleaks` pass.
- Con: public repo ships later; `k8s-homelab` takes the churn.

**B. Copy first, parameterize in the public repo (ADR table order).**
- Pro: skeleton is public sooner.
- Con: copies owner values, needs a second cleanup, and the owner cluster cannot
  verify changes made in the new repo until Phase 5.

**C. A, but split Phase 2 by risk.** Do the Argo parameterization (repo URL and
revision as chart values, `$code` source, open profile set) in `k8s-homelab`
first because it changes live sync. Do the cosmetic owner-value cleanup
(images, annotation keys, callbacks) as plain commits in the same window.

**Chosen: A (owner, 2026-11-20), executed as C.** Phase 2 shrank after
ADR-035, so the delay is small, and the one risky change (Argo re-pointing) is
exercised on the live cluster before anything is copied.

## Design

### 1. Repos and flow

`k8s-homelab` (private, source of truth until Phase 6) -> Phase 1 copy with
fresh history -> `vymarkov/homelab` (public, tagged) -> consumed by
`homelab-infra` (private) as module-by-tag and Argo multi-source.

### 2. Terraform

Per ADR §2. Additions from verification:
- Provider split rule: a provider configured only from root variables moves to
  the consumer; one that reads module locals or resources stays. Today that is
  `tailscale`, `aws`, `helm` (consumer) and `argocd`, `pocketid`, `coderd`,
  `cloudflare` (module). Record this list in the module README.
- The `helm` empty proxy provider stays so aliased callers keep working.
- Cutover is `moved {}` blocks only; a plan with any destroy stops it.

### 3. Argo CD

Per ADR §3, plus:
- **Mechanism (owner decision 2026-11-20, replaces the Helm-chart idea).**
  `argocd/bootstrap` stays kustomize. The ADR-035 channel carries the code
  repo: Git keeps working defaults (this repo URL, `HEAD`) in the ApplicationSet
  generator `values` (`codeRepoUrl`, `codeRevision`), `templatePatch` reads
  them as `.values.*`, and Terraform overrides them with JSON6902 patches on
  `root` and sets `root` `repoURL`/`targetRevision` (`argocd_github_repo_url`,
  `argocd_code_revision`, empty = `HEAD`). **Phase 2** does only the code repo.
  `values_repo_url`, `values_revision`, the `$code` ref, the overlay generator
  and the open profile enum belong to **Phase 5** (#121): they need the second
  source, which is not usable before a consumer repo exists. The owner-identifier
  guard is not part of Phase 2.
- **Version-skew contract (gap in the ADR).** The consumer repo pins a code
  tag but its values and overlays track their own revision. Each release states
  which Secret names, value keys and feature names it expects (CHANGELOG
  section from semantic-release). Public CI renders the example consumer
  against the tag so a breaking rename fails before release.
- The generators (`features.yaml`, `features.<profile>.yaml`) read from the
  code repo for the base file and the consumer repo for the overlay, so the
  merge generator needs two repo URLs, not one.
- Profiles become any overlay file name; drop the Terraform enum and replace
  the kustomize `test` ops with a check that does not depend on the prod path.

### 4. Secrets

Per ADR §4. `just secrets-init` must be idempotent and never overwrite (ADR-005
password continuity). Open check: confirm the "about 8 distinct values" count
by reading the 14 manifests with the owner key before sizing the recipe.

### 5. Public CI and releases

Per ADR §5-6. Additionally: a fork-PR safety check in the public repo that
fails if any workflow uses `runs-on` other than a GitHub-hosted label or
references `secrets.SOPS_AGE_KEY`.

## Phases and acceptance (unchanged numbering, reordered per Recommendation)

| Order | ADR phase | Acceptance |
| --- | --- | --- |
| 1 | 0 (#117) | LICENSE, README, SECURITY.md reviewed |
| 2 | 2 (#123, #112 re-scoped) | `rg` finds owner identifiers only in self-references; prod Argo synced after URL/revision parameterization |
| 3 | 1 (#122) | `gitleaks` clean on the copy; no `*.enc.*`; #126 closed |
| 4 | 3 (#119) | `secrets-init` output decrypts with a fresh key |
| 5 | 4 (#120) | `examples/minimal` green on GitHub-hosted CI from a fork |
| 6 | 5 (#121) | 0-destroy plan; owner cluster synced from a tag |

## Open questions (owner)

1. ~~Approach~~ decided: A (above).
2. License: MIT or Apache-2.0 (ADR Q1).
3. `v0.1.0` scope: all default-on apps or a subset (ADR Q3).
4. Rotate the age key after migration (ADR Q4).
5. Where the version-skew contract lives: CHANGELOG section, or a machine-read
   `compat.yaml` checked in CI.

## Left to the builder

Chart layout of `argocd/bootstrap`, exact escaping approach, the `secrets-init`
implementation language, and the README structure.
