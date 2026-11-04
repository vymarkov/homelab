# Design: `examples/complete` with SOPS Terraform provider

Date: 2026-10-18  
Status: approved for implementation planning  
Related: ADR-005 (in-cluster SopsSecret operator — complementary, not replaced)

## Goal

Move the local k3d Terraform wrapper from `terraform-dev/` to `examples/complete/`, and load sensitive inputs via the **SOPS Terraform provider** from a committed encrypted YAML file — no plaintext `terraform.tfvars` and no decrypt-to-disk step for this root.

## Decisions (from brainstorming)

| Topic | Choice |
| --- | --- |
| Purpose | Replace tfvars/decrypt flow for the real k3d wrapper (not teach-only) |
| Path | `examples/complete` |
| Secrets format | Encrypted YAML (`secrets.enc.yaml`) via `carlpett/sops` |
| Non-secrets | Literals / defaults in `main.tf` — no tfvars for non-secrets |
| Bootstrap stages | Drop `step*.tfvars`; document and use `-var` (as `just provision` already does) |
| Age key | Lab recipient already in `.sops.yaml` |
| Layout approach | Direct move + `data.sops_file` in the example root (no shim, no extra secrets module file) |
| Just recipes | Move k3d cluster + provision/destroy recipes into `examples/complete/justfile`; root `justfile` **`import`s** that file so `just k3d-up` / `provision` / `destroy` still work from the repo root |

## Architecture

```
examples/complete/          # was terraform-dev/
  backend.tf                # local state: terraform.tfstate
  providers.tf              # required_providers (incl. carlpett/sops) + any root provider blocks
  main.tf                   # module "k8s" + non-secret literals + sops data → module
  variables.tf              # slim: env + bootstrap override bools only
  outputs.tf                # re-exports (argocd_url, argocd_admin_password, …)
  secrets.enc.yaml          # committed; age-encrypted; lab recipient
  README.md                 # was docs/terraform-dev-bootstrap.md; bootstrap + SOPS usage
  justfile                  # k3d-up/down/status/env, provision, destroy
  .terraform.lock.hcl

justfile                    # repo root: dotenv/gh helpers + import 'examples/complete/justfile'
terraform/                  # unchanged module (source = "../../terraform")
```

### Just recipes

- **Own:** `examples/complete/justfile` — all `[group('k3d')]` recipes that create/tear down the local cluster and apply/destroy this Terraform root: `k3d-up`, `k3d-down`, `k3d-status`, `k3d-env`, `provision`, `destroy`.
- **Import (not `mod`):** root `justfile` uses Just’s `import 'examples/complete/justfile'` so recipe names stay flat at the repo root (`just provision`, not `just complete provision`). Root keeps non-k3d recipes (`decrypt-dotenv-file`, `check-gh-version`, etc.).
- **Paths:** Terraform `chdir` is this example directory. Kubeconfig may stay at the **repo root** (current `kubeconfig` / `K3D_KUBECONFIG` habit); the example justfile must resolve the repo root explicitly when `justfile_directory()` is the example dir (e.g. parent of `examples/complete`), or accept path vars defined in the root justfile and visible after `import`.
- **Gates:** `provision` / `destroy` require decryptable `secrets.enc.yaml` + age key (not `terraform.tfvars`).

### Secrets path

1. Operator ensures age private key is available (`SOPS_AGE_KEY` or `~/.config/sops/age/keys.txt`).
2. `data.sops_file.secrets` decrypts `secrets.enc.yaml` at plan/apply.
3. Sensitive keys map into `module.k8s` arguments.
4. Plaintext is not written to a tfvars file on disk. Values still appear in **local Terraform state** (same class as today’s decrypted tfvars → state).

### Non-secrets path

- Enable flags and non-sensitive config are hardcoded in `main.tf` with **step-1-safe** defaults matching today’s first `just provision` apply:
  - On: `tailscale_operator_enabled`, `argocd_enabled`, `argocd_ui_enabled`, `sops_secrets_operator_enabled`.
  - Off: `argocd_root_app_enabled`, `tailscale_dnsconfig_enabled`, `pocketid_oidc_enabled`, `coder_enabled` (and coder template / external-auth).
  - Other app toggles (linkding, atuin, CNPG, backups, cursor agents) default off unless already required for a clean plan.
- Env-specific non-secrets that are still literals (e.g. dummy Cloudflare account/zone when linkding is off, hostnames) live in `main.tf`, not in YAML.

### Bootstrap sequence (no step files)

Same operational order as today’s `just provision`, expressed only with defaults + `-var`:

1. Apply with step-1-safe defaults (root app / dnsconfig / OIDC off).
2. After CRDs exist, apply with `-var='argocd_root_app_enabled=true'` (and dnsconfig when ready).
3. After `platform-pocket-id` is Healthy, full apply (OIDC / remaining flags).

Docs: move `docs/terraform-dev-bootstrap.md` → `examples/complete/README.md` (bootstrap + SOPS provider usage live with the example); retarget all links; describe manual `-var` flips. Just recipes encode the automated path.

## File and tooling changes

| Area | Change |
| --- | --- |
| Move | `terraform-dev/` → `examples/complete/` including local state the operator cares about |
| Module source | `../terraform` → `../../terraform` |
| `providers.tf` | New file: `required_providers` including `carlpett/sops` (example root only; not added to `terraform/`) |
| Secrets file | Add `secrets.enc.yaml`; seed with encryptable dummies that plan when integrations are off; real secrets via `sops` edit |
| `.sops.yaml` | Add `path_regex` for `examples/complete/secrets.enc.yaml` (lab age recipient) |
| Remove | `step1/2/3.tfvars`, `terraform.tfvars.example`, old `terraform-dev/` path (no shim) |
| `variables.tf` | Slim to override knobs (`env`, bootstrap bools used by just/`-var`) |
| `examples/complete/justfile` | Owns k3d-up/down/status/env, provision, destroy; Terraform against this root; gate on `secrets.enc.yaml` + age key |
| Root `justfile` | `import 'examples/complete/justfile'` so those recipes remain invocable from the repo root; drop inlined k3d/provision/destroy bodies |
| `.gitignore` | Remove `!terraform-dev/step*.tfvars` allowlist |
| Docs / AGENTS / CLAUDE / README / k3d / copilot-instructions | Path and workflow updates; move bootstrap doc to `examples/complete/README.md`; note SOPS provider example vs ADR-005 operator |

## Out of scope

- Changing `terraform/`, `examples/disaster-recovery/`, or `decrypt_secrets.sh` for production/DR roots.
- Replacing ADR-005 in-cluster `SopsSecret` / sops-secrets-operator for day-2 apps.
- Publishing `terraform/` to the Terraform Registry.
- Example-only throwaway age keypairs.

## Success criteria

1. `terraform -chdir=examples/complete init` and `plan` succeed with age key present and no `terraform.tfvars`.
2. Existing local state moved with the directory re-inits cleanly (module source update) without mass recreate.
3. From the **repo root**, `just k3d-up` / `just provision` / `just destroy` work (via `import`) against `examples/complete`; the same recipes are defined only under `examples/complete/justfile`.
4. Docs and agent guidance no longer point at `terraform-dev/` as the live path.
5. Committed `secrets.enc.yaml` decrypts with the lab age key; no plaintext secrets committed.

## Risks and mitigations

| Risk | Mitigation |
| --- | --- |
| Forgotten doc/path references | Grep for `terraform-dev` in the implement PR; update all live guidance |
| State / module source churn | Move state with the tree; `terraform init`; confirm plan is empty or expected before apply |
| Secrets still in state | Document explicitly; local backend stays gitignored; same as prior tfvars model |
| Confusion with ADR-005 | Spec and README: provider decrypt for TF inputs ≠ in-cluster SopsSecret materialization |
| `justfile_directory()` after import | Example recipes must not assume they run with cwd/dir = repo root; pin repo-root paths for kubeconfig and `cd` before terraform |
