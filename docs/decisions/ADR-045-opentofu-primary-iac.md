# ADR-045: OpenTofu as the primary IaC tool

- Status: Proposed
- Date: 2026-12-08
- Deciders: owner
- Related:
  - [ADR-002](ADR-002-argocd-gitops-minimal-terraform.md) (ArgoCD GitOps minimal Terraform)
  - [ADR-034](ADR-034-public-homelab-repo.md) (public homelab repo)

## Context

The homelab uses Terraform (v1.15.0 pinned in `devbox.json`) to manage Kubernetes resources, Helm releases, and infrastructure across three root modules: `examples/complete/` (k3d dev), `examples/disaster-recovery/` (DR test), and `examples/onepassword/` (1Password secrets). The reusable `terraform/` module declares **no backend** (issue #124); state lives in the consumer root module (Neon `pg` backend via `PG_CONN_STR`).

The `terraform/` module uses **10 providers**:

| Provider | Source | Locked version | OpenTofu Registry |
|---|---|---|---|
| helm | hashicorp/helm | 3.1.1 | Yes |
| kubernetes | hashicorp/kubernetes | 2.38.0 | Yes |
| random | hashicorp/random | 3.9.1 | Yes |
| aws | hashicorp/aws | 5.100.0 | Yes |
| tls | hashicorp/tls | 4.4.2 | Yes |
| cloudflare | cloudflare/cloudflare | 5.29.0 | Yes |
| argocd | argoproj-labs/argocd | 7.17.2 | No (Terraform Registry only) |
| tailscale | tailscale/tailscale | 0.29.2 | No (Terraform Registry only) |
| pocketid | trozz/pocketid | 2.4.2 | No (Terraform Registry only) |
| coderd | coder/coderd | 0.0.27 | No (Terraform Registry only) |

Two **example root modules** use additional providers:
- `examples/complete/` and `examples/disaster-recovery/`: `carlpett/sops` (SOPS-encrypted secrets, `sops_file` data source)
- `examples/onepassword/`: `1Password/onepassword` (1Password vault access)

The `carlpett/sops` provider is **critical**: every local deploy reads `secrets.enc.yaml` through it. Without it, the module cannot be used at all.

State is **unencrypted** (no `encryption` block). The module has no backend; consumers configure their own.

The repo has **native Terraform tests** (`terraform/tests/forgejo_s3.tftest.hcl`, `terraform/modules/cursor-self-hosted-agents/tests/replicas.tftest.hcl`) with `mock_provider` blocks and `command = plan`.

CI workflows (`terraform-module.yaml`, `dr-test.yaml`, `helm-charts.yaml`, `homepage-checks.yaml`) and the k3d-runner use `terraform` CLI. The `k3d-runner` is a Proxmox VM with the toolchain preinstalled (ADR-013).

OpenTofu 1.13.0 is the latest stable release. It supports:
- State and plan encryption (AES-GCM with PBKDF2, AWS KMS, GCP KMS, Azure Vault, OpenBao key providers)
- `mock_provider` in `tofu test` (compatible with `.tftest.hcl`)
- `.tofu` file extension precedence over `.tf` for dual-compatibility
- Provider resolution from the Terraform Registry as a compatibility layer

Checked 2026-12-08 against [OpenTofu docs](https://opentofu.org/docs/intro/getting-started/upgrade) and the [OpenTofu Registry](https://registry.opentofu.org).

## Options

### Option A: Stay on Terraform

**Cost:** Low immediate effort, no changes needed.

**Pros:**
- Zero migration risk; everything works today.
- All 10+ providers are proven and locked.
- CI, scripts, devcontainer, and docs are all Terraform-first.
- `carlpett/sops` and `1Password/onepassword` are Terraform-only providers with no OpenTofu alternative.

**Cons:**
- Terraform is now BUSL-licensed (paid tiers for cloud integrations).
- No access to OpenTofu-native features (state encryption, early variable evaluation, provider `for_each`).
- The lab runs on Hetzner + Tailscale + k3s; the BUSL change mainly affects cloud providers, but the license direction is a signal.

### Option B: Dual support (Terraform + OpenTofu)

**Cost:** Medium — every root module needs a `required_version` or `providers` block, every `.terraform.lock.hcl` needs a companion `.tofu` lock file, CI needs a second runner, and scripts need a `tofu` alias.

**Pros:**
- Incremental migration; no breakage risk.
- Both CLI tools can coexist in devbox and the devcontainer.
- The `.tofu` extension precedence lets each directory choose its engine.

**Cons:**
- **`carlket/sops` is the blocker**: if it does not publish for OpenTofu, the `sops_file` data source fails in `examples/complete/` and `examples/disaster-recovery/`.
- **`1Password/onepassword` is Terraform-only**: `examples/onepassword/` cannot run under OpenTofu.
- Every provider resolution goes through the Terraform Registry compatibility layer for the 4 non-OpenTofu-Registry providers (`argocd`, `tailscale`, `pocketid`, `coderd`). Compatibility is not guaranteed.
- **Two lock files** per directory (`terraform.lock.hcl` + `tofu.lock.hcl`) doubles maintenance.
- CI must validate both engines; `tflint` rules differ between Terraform and OpenTofu.
- The `.terraform` directory conflicts: both engines create it in the same working directory. The repo would need `.terraform` → `.terraform.tf` / `.terraform.tofu` or separate directories, breaking `init`/`get` conventions.

### Option C: OpenTofu primary (replace Terraform)

**Cost:** High one-time effort; phased migration.

**Pros:**
- Access to state encryption (AES-GCM with PBKDF2 or KMS) — a security win for a homelab storing S3 keys, API tokens, and database URIs in state.
- OpenTofu's provider `for_each` (provider instances via `for_each` on the provider block).
- Early variable evaluation (variables in `required_providers` are evaluated before the rest of the config).
- No BUSL license uncertainty.
- `tofu test` is compatible with `.tftest.hcl` (OpenTofu prioritizes `.tofu` extensions, but falls back to `.tftest.hcl` when no `.tofu` file exists).

**Cons:**
- **`carlpett/sops` is a showstopper today**: it is not published to the OpenTofu Registry and may not support OpenTofu's plugin protocol. The `sops_file` data source is used by both `examples/complete/` and `examples/disaster-recovery/`.
- **`1Password/onepassword` is Terraform-only**: `examples/onepassword/` must remain Terraform-only or switch to a different secrets backend.
- Migration of `.terraform.lock.hcl` → `.tofu.lock.hcl` and `.terraform` → `.terraform.tofu` in each root module.
- CI, scripts, the k3d-runner, and devcontainer must all switch to `tofu`.
- `tflint` rules may differ; `terraform test` → `tofu test` in `scripts/test-terraform-native.sh`.
- State migration: existing unencrypted state files must be read via the `unencrypted` fallback method during the transition.

## Decision

**Adopt OpenTofu as the primary IaC tool, replacing Terraform.** Terraform is removed, not kept side-by-side long term.

This decision follows the owner's direction that OpenTofu must become the primary IaC tool. Terraform is replaced entirely.

### Phased migration plan

#### Phase 1: Tooling (no code changes)

1. **devbox.json**: Replace `terraform@1.15.0` with `opentofu@latest`.
2. **devcontainer**: Update the VSCode extension from `hashicorp.terraform` to `OpenTofu.opentofu-vscode` (or keep both during transition).
3. **Justfile**: Replace all `terraform` invocations with `tofu`.
4. **CI workflows**: Update `terraform-module.yaml`, `dr-test.yaml`, and any workflow that calls `terraform` to use `tofu`.
5. **`scripts/test-terraform-native.sh`**: Rename to `scripts/test-opentofu-native.sh` (or update in place); change `terraform test` → `tofu test`.
6. **`scripts/check-terraform-module.sh`**: Update grep patterns for `tofu` CLI.
7. **`.agents/skills/` and `docs/agents/`**: Update any Terraform references in skills and agent docs.

#### Phase 2: Provider compatibility audit

1. Verify each of the 10 providers in `terraform/providers.tf` works with OpenTofu:
   - **Confirmed available on OpenTofu Registry**: `hashicorp/kubernetes`, `hashicorp/helm`, `hashicorp/random`, `hashicorp/aws`, `hashicorp/tls`, `cloudflare/cloudflare`.
   - **Needs verification (Terraform Registry only)**: `argoproj-labs/argocd`, `tailscale/tailscale`, `trozz/pocketid`, `coder/coderd`. OpenTofu can pull from the Terraform Registry as a compatibility layer, but compatibility is not guaranteed. Test each with `tofu init` on the k3d sandbox.
2. **Critical blocker**: `carlpett/sops` — check if it supports OpenTofu's plugin protocol. If not, the `sops_file` data source must be replaced (e.g., `sops` CLI + `file` data source, or a community OpenTofu provider).
3. **`1Password/onepassword`**: `examples/onepassword/` must remain Terraform-only or switch to a different secrets backend. Document this limitation.

#### Phase 3: Lock files and state

1. In each root module (`examples/complete/`, `examples/disaster-recovery/`, `examples/onepassword/`, `terraform/`):
   - Run `tofu init` to generate `.tofu.lock.hcl`.
   - Keep `.terraform.lock.hcl` as a reference during transition; it will be removed after verification.
2. **State migration**: Existing unencrypted state files must be read via the OpenTofu `encryption` block's `unencrypted` fallback method during the transition period. After verification, enable encryption.
3. **`.terraform` directory**: Both engines create this directory. Use `data_directory` in `tofu.rc` or `.terraformrc` to give OpenTofu a separate directory (e.g., `.terraform.tofu`).

#### Phase 4: Tests and CI

1. Update `scripts/test-terraform-native.sh` to call `tofu test`.
2. Verify all `.tftest.hcl` files pass with `tofu test` (the `mock_provider` syntax is compatible).
3. Update the k3d-runner image to include `tofu`.
4. Update CI workflows to run `tofu validate`, `tofu fmt -check`, and `tofu test` instead of Terraform equivalents.

#### Phase 5: State encryption (bonus)

1. Add an `encryption` block to each root module's `terraform {}` block.
2. Use PBKDF2 key provider with a long passphrase (or a KMS backend for prod).
3. Use the `unencrypted` fallback method during migration, then remove it after verification.

#### Phase 6: Cleanup

1. Remove `terraform` from `devbox.json`.
2. Remove `hashicorp.terraform` VSCode extension (keep `OpenTofu.opentofu-vscode`).
3. Remove `.terraform.lock.hcl` files from all root modules (keep `.tofu.lock.hcl`).
4. Update all documentation to reference `tofu` instead of `terraform`.
5. Remove the `carlpett/sops` provider if a replacement is found, or document the limitation if it remains Terraform-only.

## Consequences

### Positive
- **State encryption**: OpenTofu's built-in state encryption (AES-GCM with PBKDF2 or KMS) protects sensitive values in state files — a security win for a homelab storing S3 keys, API tokens, and database URIs.
- **No BUSL uncertainty**: OpenTofu remains MPL-licensed.
- **Provider `for_each`**: Allows dynamic provider instances (useful for multi-cluster setups like `examples/disaster-recovery/`).
- **Early variable evaluation**: Variables in `required_providers` are evaluated before the rest of the config.

### Negative
- **`carlpett/sops` is a showstopper**: If it does not support OpenTofu, the `sops_file` data source must be replaced. This is the single biggest risk.
- **`1Password/onepassword` is Terraform-only**: `examples/onepassword/` must remain Terraform-only or switch to a different secrets backend.
- **4 providers on Terraform Registry only**: `argocd`, `tailscale`, `pocketid`, `coderd` — OpenTofu can pull them via the compatibility layer, but compatibility is not guaranteed. Each must be tested.
- **Migration effort**: Lock files, state, CI, scripts, docs, and the k3d-runner all need updates.
- **Dual `.terraform` directories**: Both engines create `.terraform` in the same working directory. A separate directory for OpenTofu is needed.

### Neutral
- **Native tests are compatible**: `tofu test` supports `.tftest.hcl` with `mock_provider` blocks. The existing tests (`terraform/tests/forgejo_s3.tftest.hcl`, `terraform/modules/cursor-self-hosted-agents/tests/replicas.tftest.hcl`) should work with minimal changes.
- **HCL language is the same**: No HCL syntax changes are expected.

## Open questions for the owner

1. **`carlpett/sops` compatibility**
   - A: Check if `carlpett/sops` supports OpenTofu's plugin protocol and publish to the OpenTofu Registry. — cost: upstream effort, may not happen.
   - B: Replace `sops_file` data source with the `sops` CLI + `file` data source (or a community OpenTofu provider like `carlpett/sops` fork). — cost: rewrite `examples/complete/` and `examples/disaster-recovery/` secret loading.
   - C: Keep `examples/complete/` and `examples/disaster-recovery/` as Terraform-only roots. — cost: dual-engine support in the repo; `examples/onepassword/` already Terraform-only.
   - Recommendation: **B** — the `sops_file` data source is a single data source; replacing it with `sops` CLI + `file` is straightforward and removes the dependency.

2. **`1Password/onepassword` provider**
   - A: Keep `examples/onepassword/` as Terraform-only. — cost: dual-engine support.
   - B: Switch to a different secrets backend (e.g., SOPS-encrypted YAML, age-encrypted files). — cost: rewrite the example.
   - Recommendation: **A** — the onepassword example is a greenfield bootstrap tool, not a production workload.

3. **State encryption strategy**
   - A: PBKDF2 with a passphrase stored in the repo's encrypted tfvars. — cost: passphrase management.
   - B: AWS KMS (requires an AWS account). — cost: infrastructure dependency.
   - C: OpenBao Transit (requires an OpenBao instance). — cost: infrastructure dependency.
   - Recommendation: **A** for k3d/dev; **B** or **C** for prod.

4. **`.terraform` directory conflict**
   - A: Use `data_directory` in `~/.terraformrc` or `.terraformrc` to give OpenTofu a separate directory (`.terraform.tofu`). — cost: per-user config.
   - B: Use separate working directories for each engine. — cost: more disk usage, more complexity.
   - Recommendation: **A** — a single `.terraformrc` with `data_directory` is the simplest approach.

5. **Migration timeline**
   - A: All phases in a single PR stack. — cost: large PR, harder to review.
   - B: Phase 1 (tooling) in one PR, then phase-by-phase. — cost: more PRs to merge.
   - Recommendation: **B** — smaller, reviewable PRs with clear rollback points.

## Test plan

1. **Validate**: `tofu -chdir=terraform validate` with `-backend=false` (the module has no backend).
2. **Test**: `tofu -chdir=terraform test -no-color` (native tests with mocked providers).
3. **Plan on k3d sandbox**: `tofu -chdir=examples/complete plan -input=false -out=/tmp/test.plan` — expect **No changes** (infrastructure is up-to-date).
4. **DR test**: `tofu -chdir=examples/disaster-recovery plan -target=module.k8s_source -refresh=false` — expect **No changes**.
5. **State**: Verify existing unencrypted state files are read correctly (the `unencrypted` fallback method is not needed for read-only plan).

## Findings (checked 2026-12-08)

### Incompatibilities

| # | Item | Issue | Severity |
|---|---|---|---|
| 1 | `carlpett/sops` provider | Not published to OpenTofu Registry; plugin protocol compatibility unknown. Used by `examples/complete/` and `examples/disaster-recovery/`. | **Critical** |
| 2 | `1Password/onepassword` provider | Terraform Registry only. Used by `examples/onepassword/`. | Medium |
| 3 | `argoproj-labs/argocd` provider | Terraform Registry only. OpenTofu compatibility layer may work. | Medium |
| 4 | `tailscale/tailscale` provider | Terraform Registry only. OpenTofu compatibility layer may work. | Medium |
| 5 | `trozz/pocketid` provider | Terraform Registry only. OpenTofu compatibility layer may work. | Medium |
| 6 | `coder/coderd` provider | Terraform Registry only. OpenTofu compatibility layer may work. | Medium |
| 7 | `.terraform.lock.hcl` files | OpenTofu generates `.tofu.lock.hcl`. Both files can coexist during transition. | Low |
| 8 | `.terraform` directory | Both engines create this in the working directory. Use `data_directory` in `.terraformrc`. | Low |
| 9 | `required_version = ">= 1.9.0"` | OpenTofu ignores this block (it only validates OpenTofu versions). No conflict. | None |
| 10 | `terraform test` / `.tftest.hcl` | `tofu test` is compatible. OpenTofu prioritizes `.tofu` extensions but falls back to `.tftest.hcl`. | None |
| 11 | `mock_provider` blocks | Supported in `tofu test`. No changes needed. | None |
| 12 | `tflint` | Rules may differ between Terraform and OpenTofu. Verify on the k3d sandbox. | Low |
| 13 | k3d-runner CI | Proxmox VM runner (ADR-013) needs `tofu` installed. | Medium |
| 14 | devbox.json | `terraform@1.15.0` → `opentofu@latest`. | Low |
| 15 | devcontainer VSCode extensions | `hashicorp.terraform` → `OpenTofu.opentofu-vscode`. | Low |
| 16 | Justfile `terraform` invocations | Replace with `tofu` in all justfiles. | Low |
| 17 | CI workflows (`terraform-module.yaml`, `dr-test.yaml`) | Replace `terraform` CLI calls with `tofu`. | Medium |
| 18 | `scripts/test-terraform-native.sh` | Rename/update to call `tofu test`. | Low |
| 19 | `scripts/check-terraform-module.sh` | Update grep patterns. | Low |
| 20 | State migration | Existing unencrypted state files need the `unencrypted` fallback method for write operations. | Medium |

### OpenTofu-specific features worth adopting

1. **State and plan encryption** (AES-GCM with PBKDF2): Protects sensitive values in state files. The homelab stores S3 keys, API tokens, and database URIs in state — encryption is a significant security win.
2. **Provider `for_each`**: Allows dynamic provider instances. Useful for `examples/disaster-recovery/` which uses aliased `kubernetes` and `helm` providers for source and recovery clusters.
3. **Early variable evaluation**: Variables in `required_providers` are evaluated before the rest of the config. No immediate benefit for this repo but useful for future provider configuration.

### Providers confirmed available on OpenTofu Registry

| Provider | Version | OpenTofu Registry |
|---|---|---|
| hashicorp/kubernetes | 2.38.0 | Yes |
| hashicorp/helm | 3.1.1 | Yes |
| hashicorp/random | 3.9.1 | Yes |
| hashicorp/aws | 5.100.0 | Yes |
| hashicorp/tls | 4.4.2 | Yes |
| cloudflare/cloudflare | 5.29.0 | Yes |

### Providers on Terraform Registry only (compatibility layer)

| Provider | Version | Notes |
|---|---|---|
| argoproj-labs/argocd | 7.17.2 | OpenTofu can pull via compatibility layer; test on k3d sandbox |
| tailscale/tailscale | 0.29.2 | OpenTofu can pull via compatibility layer; test on k3d sandbox |
| trozz/pocketid | 2.4.2 | OpenTofu can pull via compatibility layer; test on k3d sandbox |
| coder/coderd | 0.0.27 | OpenTofu can pull via compatibility layer; test on k3d sandbox |

### Providers not on OpenTofu Registry (Terraform Registry only)

| Provider | Version | Notes |
|---|---|---|
| carlpett/sops | ~1.0 | **Critical**: `sops_file` data source is used by `examples/complete/` and `examples/disaster-recovery/` |
| 1Password/onepassword | ~3.4 | Used by `examples/onepassword/`; can remain Terraform-only |

### Sources

- [OpenTofu docs — State and Plan Encryption](https://opentofu.org/docs/language/state/encryption)
- [OpenTofu docs — Command: test](https://opentofu.org/docs/cli/commands/test)
- [OpenTofu docs — Upgrade from Terraform](https://opentofu.org/docs/intro/getting-started/upgrade)
- [OpenTofu Registry](https://registry.opentofu.org)
- [Terraform Registry](https://registry.terraform.io)
- [OpenTofu 1.13.0 release](https://opentofu.org/blog/2025-12-04-opentofu-1-13-0-released)
