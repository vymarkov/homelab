# ADR-034: Public reusable `homelab` repo; private deployments consume it (Terraform module by tag + Argo CD multi-source)

- Status: Proposed (amended 2026-12-19: ADR-052 — encrypted `SopsSecret`
  files live in a dedicated private secrets repo, not in the consumer repo)
- Date: 2026-11-15 (updated 2026-11-20)
- Deciders: repository owner (owner decisions 2026-11-15 and 2026-11-20)
- Related:
  - [ADR-002](ADR-002-argocd-gitops-minimal-terraform.md) (Argo CD GitOps,
    minimal Terraform; split unchanged)
  - [ADR-003](ADR-003-two-command-platform-bootstrap.md) (bootstrap; unchanged)
  - [ADR-005](ADR-005-sops-in-cluster.md) (SOPS operator stays; key becomes
    per user)
  - [ADR-052](ADR-052-eso-sops-provider.md) (amends §4: secrets repo location)
  - [ADR-027](ADR-027-github-self-hosted-runners.md) (self-hosted runners stay
    private)
  - [ADR-032](ADR-032-semantic-release-changelog.md) (semantic-release; new repo
    starts at `v0.1.0`)
  - [ADR-033](ADR-033-prefer-git-over-runtime-scripts.md) (revisions are
    committed values)
  - [issue #111](https://github.com/vymarkov/k8s-homelab/issues/111) (age key
    from 1Password)
  - [PR #44](https://github.com/vymarkov/k8s-homelab/pull/44) (pre-public
    checklist, item "separate consumer repo")
  - [issue #112](https://github.com/vymarkov/k8s-homelab/issues/112) (tailnet
    and worker suffix in Argo values; covered by ADR-035 / #113, merged;
    re-scope or close)
  - [ADR-035](ADR-035-argo-cluster-parameters.md) (Accepted; `base_domain`,
    `ts_suffix`)
  - ADR-036 ([PR #115](https://github.com/vymarkov/k8s-homelab/pull/115),
    unmerged; adds the `cloudflare` provider)
  - [PR #79](https://github.com/vymarkov/k8s-homelab/pull/79) (merged;
    `examples/onepassword` stays an optional example, public default is SOPS)
  - [issue #124](https://github.com/vymarkov/k8s-homelab/issues/124) (closed;
    owner-only roots moved to `homelab-infra`; terraform module groundwork)

## Context

Goal (owner decision): other developers can reuse the Terraform module and the
Argo CD manifests of this repo with their own secrets and values.

Today that is not possible, and simply making `k8s-homelab` public is unsafe:

1. **One age key for everything.** All 3 `.sops.yaml` rules use the same single
   recipient. It decrypts the 14 `SopsSecret` CRs in `argocd/` **and** the prod
   `<deployment-root>/terraform.enc.tfvars` now kept in private `homelab-infra`.
   Another user cannot decrypt any of them, so CNPG, Pocket ID, Coder,
   Backstage, Atuin, Homepage and OneTimeSecret do not start.
2. **History is permanent.** 721 commits contain every encrypted blob ever
   committed. Public history stays readable forever if that key ever leaks;
   publishing cannot be undone. History also exposes author emails.
3. **Self-hosted runners.** `dr-test` runs on `k3d-runner` with
   `SOPS_AGE_KEY`; ARC `gha-runners` listens to this repo. In a public repo a
   fork PR could run code on owner hardware and reach the key.
4. **Owner values are hard-coded,** mostly in Argo values (Terraform is largely
   parameterized already):
   - repo URL 7× in `argocd/root-app.yaml`, `argocd/bootstrap/applicationset.yaml`
     and `hermes-roster-applicationset.yaml`: 4 Application sources
     (`targetRevision: HEAD`) and 3 git-generator `repoURL`s (`revision: HEAD`);
   - tailnet and worker suffix: **already parameterized** by ADR-035 (#113,
     merged); the tailnet name remains in only 2 non-doc files
     (`catalog-info.yaml`, `.github/workflows/runner-probe.yaml`);
   - still hard-coded: `ghcr.io/vymarkov/*` images (~22 files), dotfiles repo,
     LAN-IP Immich callbacks (3 files), personal-domain `FROM_EMAIL`
     (3 files), worker names in k3d values, gha `githubConfigUrl`, Backstage
     catalog URL, annotation keys `k8s-homelab.vymarkov/*` (2 files);
   - `argocd_features_profile` is a closed enum, and kustomize `test` ops are
     tied to the prod overlay path.
5. **Terraform was a root, not a module.** Resolved as Phase 5 (#121)
   groundwork (from `2acfeb93` through `3bab1d75`, #124): `terraform/` is now a backend-free
   reusable module (`backend "pg"` removed). Prod `terraform.enc.tfvars` and
   `scripts/encrypt_secrets.sh` / `decrypt_secrets.sh` moved to private
   `homelab-infra`. Docs point at `<deployment-root>/terraform.enc.tfvars`.
   Examples dropped their local backend stubs. CI workflow "Terraform module
   guard" blocks backend blocks in `terraform/`. Provider blocks remain in
   `providers.tf` (see Decision §2).
6. **Owner-only roots** (`terraform-talos`, `terraform-truenas-immich`,
   `hetzner/`, `nixos-config`, `Vagrantfile`, plus `.env.enc`) were moved to
   private `homelab-infra` in `5b637565` ([#124](https://github.com/vymarkov/k8s-homelab/issues/124),
   closed as done). The same commit removed the TrueNAS docs from this repo
   (`docs/truenas-troubleshooting.md` is in `homelab-infra`).

## Decision

### 1. Repos and roles

| Repo | Visibility | Role |
| --- | --- | --- |
| `vymarkov/homelab` (new) | public | Reusable code: Terraform module, generic Argo manifests/charts, `examples/`, secret templates. **Fresh history.** |
| `vymarkov/homelab-infra` | private, never public | Owner deployment (consumer): values, `features.*.yaml` overlays, encrypted `SopsSecret`s, Terraform root. Existing `terraform-k8s/` is **not touched**; consumer files go alongside it. |
| `vymarkov/k8s-homelab` | private | Stays working until migration completes; retirement is a separate decision. |

### 2. Terraform: module consumed by tag

```hcl
module "homelab" {
  source = "git::https://github.com/vymarkov/homelab.git//terraform?ref=vX.Y.Z"
  # owner values as inputs; no defaults that point at the owner
}
```

- The consumer root owns `backend`. The module is already backend-free
  (Context §5, #124). Remaining Phase 5 work is the consume-by-tag cutover
  (`moved {}`, 0 destroy).
- Providers configured only from variables (`tailscale`, `aws`, `helm`) move to
  the consumer root. Providers configured from module internals (`argocd` uses
  `random_password.argocd_admin`; `pocketid`, `coderd` use module locals;
  `cloudflare` (ADR-036, [#115](https://github.com/vymarkov/k8s-homelab/pull/115),
  not yet merged) is gated on `local.cloudflare_public_enabled`) stay in
  the module for now. Cost: the module cannot use `count`/`for_each`/
  `depends_on`; accepted, revisit later.
- `required_providers` stays in the module (version constraints).
- **No recreate of the live stack.** The owner root reuses the existing state
  and adds `moved {}` blocks (`helm_release.x` → `module.homelab.helm_release.x`).
  A plan with any destroy blocks the cutover.

### 3. Argo CD: multi-source Applications

Native multi-source (Argo CD ≥ 2.6). The `homelab` ApplicationSet already uses
it for `sourceKind: helm` (`ref: values`); this extends the pattern:

- **Code** (charts, generic manifests, base `features.yaml`) comes from
  `vymarkov/homelab` at a tag.
- **Deployment** (values, `features.<profile>.yaml` overlay, encrypted
  `SopsSecret`s) comes from the consumer repo: `ref: values` + `$values/...` for
  Helm, a second `path` source for `directory` apps.
- **Defaults stay public.** Helm apps list values twice: `$code/<app>/values.yaml`
  (public repo as `ref: code`) then `$values/<app>/values.yaml` (consumer), with
  `ignoreMissingValueFiles: true`. A consumer writes only what differs.
- **Consumer path only where needed.** A `directory` row gets a second source
  only when it sets `secretsPath`; Argo fails on a missing path, so it is not
  added by default.
- **Parameters, not hard-coded URLs.** `argocd/bootstrap` becomes a small Helm
  chart. Terraform renders the root Application with `helm.valuesObject` from
  module inputs (`code_repo_url`, `code_revision`, `values_repo_url`,
  `values_revision`, `profile`). This replaces the 7 hard-coded `HEAD` entries.
  The values are committed in the consumer root (ADR-033). ApplicationSet
  go-template braces must be escaped inside the chart.
- Application names stay the same, so live apps are re-pointed, not recreated.
- `argocd_features_profile` stops being a closed enum; profiles are overlay
  files in the consumer repo.

### 4. Secrets: SOPS with the user's own key

- Each user generates their own age key and `.sops.yaml`. ADR-005 is unchanged
  (sops-secrets-operator, `sops/sops-age-key-file`); only the recipient differs.
- [ADR-052](ADR-052-eso-sops-provider.md) moves encrypted `SopsSecret` files
  to a dedicated private secrets repo; this public repo still ships only
  unencrypted `*.yaml.example` templates.
- The public repo contains **only** unencrypted `*.yaml.example` `SopsSecret`
  templates with placeholders. Never `*.enc.yaml`, except the dummy files in
  `examples/complete/secrets/` (amendment 2026-12-19).
- **Examples in this repo stay as they are.** `examples/complete/secrets.enc.yaml`
  and `examples/disaster-recovery/secrets.enc.yaml` remain in `k8s-homelab`
  unchanged (owner decision). Phase 1's "no `*.enc.*` files" criterion applies
  to the new public repo copy: those two files are excluded from that copy and
  replaced there, in Phase 3, by `*.yaml.example` templates generated through
  `just secrets-init` (#119).
- **Contract:** each chart documents the Secret name and keys it expects (e.g.
  `pocket-id-db` / `DB_CONNECTION_STRING`). How the Secret appears is the
  consumer's business.
- **`just secrets-init`** generates random values for every required template
  and encrypts them with `sops -e` using the consumer's `.sops.yaml`. Today:

  | App | Files | Notes |
  | --- | --- | --- |
  | CNPG | 2 | app, superuser |
  | Pocket ID | 3 | role, DB URL, encryption key |
  | Coder | 2 | role, DB URL |
  | Backstage | 2 | role, app secrets |
  | Atuin | 2 | role, DB URL |
  | Homepage | 1 | auth |
  | OneTimeSecret | 2 | role, app secrets (optional) |

  14 files, about 8 distinct values: role password and connection string derive
  from one generated password. The recipe **never overwrites** an existing file:
  a new password would no longer match the live CNPG role (ADR-005 password
  continuity).
- **Phase 3 implementation (#119).**
  - Templates are `argocd/**/sopssecret-*.yaml.example`: Argo applies every
    `*.yaml` in a synced directory, so `*.example.yaml` would be applied with
    placeholders. Templates are gomplate files using the helpers in
    `scripts/secrets-init.lib.tmpl` (`password`, `secret`, `hexsecret`, `user`);
    every value derives from one per-run random seed, so an id is the same in
    every file. `scripts/check-secret-templates.sh` renders each template and
    rejects unknown helpers and literal values.
  - `just secrets-init` encrypts with an explicit `--age <recipient>`
    (`AGE_RECIPIENT`, else `~/.config/sops/age/keys.txt`); an existing
    `.sops.yaml` is kept. Guide and per-app contract:
    [sops-age-secrets.md](../sops-age-secrets.md).
  - **DB connections are one full URI per app** (AGENTS.md rule), so any single
    app can move to another database (AWS, Google, another cluster) by changing
    that URI; `secrets-init` accepts `<APP>_DATABASE_URI` overrides. Backstage
    moved from a bare password to `POSTGRES_URL`.
  - App secrets sync inside the app's own Application: a helm row in
    `features.yaml` may set `secretsPath` (a third source from the code repo).
    This is separate from the Phase 5 consumer-repo source described in §3.
    The five `*-secrets` Applications are gone.
  - Reloader now also watches `atuin`, `coder`, `pocket-id`; `atuin` is a
    Git-owned `Namespace` (`argocd/bootstrap/namespaces.yaml`), `coder` and
    `pocket-id` are Terraform-owned under `argocd_enabled`.
- **Bootstrap Terraform secrets** stay outside Argo and are documented: age
  private key, Tailscale OAuth client, GitHub PAT for Argo; optional Cursor,
  Coder and Verdaccio tokens.

### 5. CI in the public repo

- GitHub-hosted runners only. The job generates a throwaway age key, runs
  `just secrets-init` and boots `examples/minimal` on k3d. This also tests the
  recipe. No repository secrets are needed.
- Owner self-hosted runners (`k3d-runner`, ARC `gha-runners`) and secrets such as
  `SOPS_AGE_KEY` stay in private repos only. Private repos may test against a
  tag or branch of `vymarkov/homelab` on owner hardware.
- Owner decision: explicit exception to "k8s tests only on own hardware",
  **scoped to the public repo's CI**.

### 6. Releases

semantic-release per ADR-032 in the new repo, seeded at `v0.1.0` (existing
`k8s-homelab` tags `v0.1.0`–`v0.4.1` do not carry over). Consumers pin tags
(`?ref=`, `targetRevision`).

## Migration phases (outline)

| Phase | Work | Done when | Issue |
| --- | --- | --- | --- |
| 0 | LICENSE, README for strangers, SECURITY.md | Files reviewed. **Outcome (implemented, pending owner review):** MIT `LICENSE`, `SECURITY.md` (GitHub private vulnerability reporting, which must be enabled before the repo goes public), README rewritten for outside users | [#117](https://github.com/vymarkov/k8s-homelab/issues/117) |
| 1 | Create `vymarkov/homelab`; copy reusable parts with fresh history; `gitleaks` on the copied tree | Clean scan, no `*.enc.*` files in the public copy (examples' `secrets.enc.yaml` stay in `k8s-homelab`; templates arrive in Phase 3 / #119) | [#122](https://github.com/vymarkov/k8s-homelab/issues/122) |
| 2 | Parameterize repo URLs/revisions and owner values (Context §4); strip owner names and emails | `rg` finds owner identifiers only in repo self-references. **Outcome (implemented):** code repo URL and revision are parameters (generator `values` `codeRepoUrl`/`codeRevision`; Terraform `argocd_github_repo_url`, `argocd_code_revision`), module defaults for Immich callbacks and dotfiles removed, Application annotation prefix `homelab/` instead of `k8s-homelab.vymarkov/`. Values repo/revision stay for Phase 5 | [#123](https://github.com/vymarkov/k8s-homelab/issues/123) |
| 3 | `*.yaml.example` templates + `just secrets-init`; per-app Secret contract in `docs/sops-age-secrets.md` | Recipe produces decryptable files with a fresh key | [#119](https://github.com/vymarkov/k8s-homelab/issues/119) |
| 4 | `examples/minimal` on k3d with no owner secrets; public CI on GitHub-hosted runners | CI green from a fork | [#120](https://github.com/vymarkov/k8s-homelab/issues/120) |
| 5 | `homelab-infra` consumes `vymarkov/homelab` by tag (module + multi-source), next to `terraform-k8s/`; existing state + `moved {}`. Groundwork already done (#124): backend-free `terraform/` module, prod tfvars and secret scripts in `homelab-infra`, examples' backend stubs dropped, CI "Terraform module guard" | `terraform plan` shows 0 destroy; owner cluster synced from tag | [#121](https://github.com/vymarkov/k8s-homelab/issues/121) |
| 6 | Retire `k8s-homelab` | Separate decision | — |

**Phase 2 upgrade notes (owner roots must act before applying).**
`pocketid_immich_callback_urls` now defaults to `[]` and the Immich Pocket ID
client is created only when the list is not empty, so set it in `homelab-infra`
or the client is removed. `cursor_self_hosted_agents_config.dotfiles_repo_url`
defaults to `""` (dotfiles skipped), and the module now passes `DOTFILES_URL`
and `WORKER_DIR_URL` to the worker, which changes the pod template: workers
restart once on the next apply. Set both URLs explicitly before upgrading.

**Phase 1 gate.** A green `master` CI is a precondition for the Phase 1 copy.
[#126](https://github.com/vymarkov/k8s-homelab/issues/126) (Homepage checks
failing on `master` after the ADR-036 Cloudflare apps) is a current blocker;
#126 is not otherwise in scope for this ADR.

**Ordering (owner decision 2026-11-20).** Phase 2
([#123](https://github.com/vymarkov/k8s-homelab/issues/123) with the remaining
[#112](https://github.com/vymarkov/k8s-homelab/issues/112) scope: parameterize
repo URLs/revisions and owner values, strip owner identifiers) runs inside
`k8s-homelab` **before** the Phase 1 copy, so prod verifies the changes and the
copy starts clean. Tradeoff accepted: the public repo ships later and
`k8s-homelab` absorbs the churn first. Execution order is 0, 2, 1, 3, 4, 5;
phase numbers match the issues and are unchanged. Argo re-pointing (repo URL
and revision as parameters) is the risky part of Phase 2 and is proven on the
live cluster first.

## Alternatives considered

- **Make `k8s-homelab` public after cleanup.** Rejected: publishes 721 commits of
  encrypted blobs and author emails irreversibly; needs key and secret rotation
  first.
- **Make `k8s-homelab` public, keep owner secrets encrypted in it.** Rejected:
  every fork carries files its owner cannot decrypt; same history exposure.
- **Use `homelab-infra` as the public repo.** Rejected (owner decision): it
  holds `terraform-k8s` and will never be public.
- **Publish Helm charts to OCI (GHCR).** Rejected for now: every change needs a
  chart release; `directory` apps would need wrapper charts.
- **Vendor via git subtree.** Rejected: manual updates, drift from upstream.
- **Self-hosted runners in the public repo with approval gates.** Rejected: one
  careless approval runs foreign code on owner hardware.
- **Static checks only in public CI.** Rejected: strangers get no proof the
  stack boots.

## Consequences

### Positive

- Others reuse the stack with their own key and values; owner secrets never
  enter the public repo, now or in history.
- Owner keeps one deployment workflow; `.enc.yaml` files move to the consumer
  layer in `homelab-infra`.
- `examples/minimal` in CI proves "works for someone else" on every change.

### Negative / risks

- Two repos to change for one feature (code in public, values in private);
  public changes need a tag before the owner cluster uses them.
- The ApplicationSet template grows (two sources per row).
- Public CI does not exercise owner hardware; private CI must keep covering it.
- `k8s-homelab` and `homelab` coexist during migration; fixes may need
  porting.
- Providers kept inside the module block `count`/`for_each`/`depends_on`,
  and removing the `module` block later breaks destroy (provider config goes
  with it).
- The current single age key still guards `k8s-homelab` history (private); a
  leak still exposes prod tfvars (see open question 4).

### Mitigations

- `rg`/`gitleaks` gate in Phase 1–2 and in public CI.
- README recommends ADR-005's dedicated in-cluster recipient: separate age
  keys for Terraform secrets and cluster secrets.

## Open questions

1. License: MIT or Apache-2.0?
2. Owner-only roots (`terraform-talos`, `terraform-truenas-immich`, `hetzner/`,
   `nixos-config`, `Vagrantfile`): **answered** (2026-11-20). They live in
   private `homelab-infra` ([#124](https://github.com/vymarkov/k8s-homelab/issues/124),
   closed as done).
3. Scope of `v0.1.0`: all default-on apps, or a subset first?
4. Rotate the current age key (and the secrets it protects) after migration?
5. Does `k8s-homelab` itself ever go public? Default: no; it stays private
   until Phase 6 retires it. Publishing it would need a full history rewrite
   (encrypted blobs, author emails, owner identifiers in docs).

## Amendment (2026-12-19)

Owner confirmed: dummy `SopsSecret` files for `examples/complete` live in
`examples/complete/secrets/`. They are encrypted to a dedicated age key that
is never committed. This exception covers only those dummy files.
`argocd/` still ships only `*.yaml.example`.

## Out of scope

- Implementation PRs, repo creation, workflow changes.
- Retiring `k8s-homelab` (Phase 6).
- Any change to `homelab-infra/terraform-k8s`.

## Amendment (owner, 2026-12-19)

Accepted [ADR-052](ADR-052-eso-sops-provider.md) changes §4. Encrypted
`SopsSecret` files live in a dedicated private secrets-only repository
(ADR-052 D2), not in this public repo and not next to the consumer's
Terraform roots or non-secret overlays. The public repo still ships only
unencrypted `*.yaml.example` templates. Argo CD no longer syncs those
encrypted files; `eso-sops-provider` clones the secrets repo. The consumer
repo keeps tfvars, overlays and the clone URL plus read-only token in its
private SOPS file. Since [PR #22](https://github.com/vymarkov/homelab/pull/22) the ESO path is the module's steady state
(ADR-052 D9 release N); `sops-secrets-operator` and its age key stay only
until release N+1 sets `sops_secrets_operator_enabled = false` and removes
them.
