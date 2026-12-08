# ADR-046: Go CLI to replace `just provision` for cluster bootstrap

- Status: Proposed
- Date: 2026-12-08
- Deciders: owner
- Related:
  - [ADR-003](ADR-003-two-command-platform-bootstrap.md) (two-command bootstrap: platform in Terraform, apps via Argo CD)
  - [ADR-023](ADR-023-mailpit-k3d.md) (k3d dev cluster)
  - [ADR-033](ADR-033-prefer-git-over-runtime-scripts.md) (prefer Git over runtime mutators)
  - [ADR-038](ADR-038-t3-relay-k3d.md), [ADR-039](ADR-039-t3-relay-main-module.md) (T3 relay on k3d)
  - [ADR-040](ADR-040-consumer-overlay-values.md) (consumer overlays)
  - [ADR-045](ADR-045-opentofu-primary-iac.md) (OpenTofu migration — in draft PR #162; do not depend on it)

## Context

Today the homelab cluster bootstrap is a sequence of shell commands orchestrated by `just` recipes. The entry point is `just provision` (imported from `examples/justfile.common`), which delegates to the example-specific justfile (`examples/complete/justfile`). The full flow is:

1. Validate secrets source (`.sops.yaml` + `examples/complete/secrets.enc.yaml` for age-encrypted path, or `OP_SERVICE_ACCOUNT_TOKEN` / `OP_CONNECT_HOST` for 1Password path).
2. Check that a k3d cluster exists (the `kubeconfig` file at repo root).
3. Run Terraform through its staged bootstrap: initial apply with platform-only flags, then root Application, then full apply after Pocket ID is Healthy.
4. On destroy: pre-destroy Pocket ID client cleanup, `terraform destroy`, then `just k3d-down`.

For local development, `just k3d-up` creates the cluster with k3d 5.9.0, handling:
- Docker driver detection (vfs snapshotter for nested Docker)
- `--disable=servicelb` (klipper-lb vs iptables-legacy)
- Bridge network MTU matching
- `--wait` and kubeconfig export

For disaster-recovery testing, `examples/disaster-recovery/justfile` adds two isolated k3d clusters (`k3d-up-source`, `k3d-up-recovery`), separate kubeconfigs, and a `ci-e2e` recipe that runs the full backup/restore flow.

### Versions (checked 2026-12-08)

| Item | Version | Source |
| --- | --- | --- |
| Terraform | 1.15.0 | `devbox.json` |
| k3d | 5.9.0 | `devbox.json` |
| Go | 1.24 | `devbox.json` |
| kubectl | 1.33.3 | `devbox.json` |
| Argo CD CLI | 3.1.9 | `devbox.json` |
| SOPS | 3.11.0 | `devbox.json` |
| age | 1.3.1 | `devbox.json` |

### Key files

- Root `justfile`: imports `examples/complete/justfile` and `backstage/justfile`; no provision recipe of its own.
- `examples/justfile.common`: shared `provision` recipe (line 1–160+). The staged Terraform bootstrap logic lives here.
- `examples/complete/justfile`: `k3d-up`, `k3d-down`, `k3d-status`, `k3d-env`, `provision` (delegates to common), `destroy` (line 1–155).
- `examples/disaster-recovery/justfile`: `k3d-create`, `k3d-up-source`, `k3d-up-recovery`, `provision-source`, `provision-recovery`, `ci-e2e`, `destroy-source`, `destroy-recovery`, `destroy-all` (line 1–270+).
- `examples/onepassword/justfile`: thin wrapper delegating to `justfile.common` with `examples/onepassword` as tf_dir.
- `terraform/`: reusable module (28 files: providers, main, modules, variables, etc.).
- `.sops.yaml`: age creation rules for `secrets.enc.yaml`, `argocd/*.enc.yaml`, `.env`.

## Current State: `just provision` and `cluster-create` step-by-step

### `just k3d-up` (examples/complete/justfile, line 40–70)

| Step | What happens |
| --- | --- |
| 1 | Detect Docker driver (`docker info --format '{{.Driver}}'`). If `vfs`, add `--k3s-arg '--snapshotter=native@server:*'` and `--k3s-arg '--snapshotter=native@agent:*'`. |
| 2 | Always add `--k3s-arg '--disable=servicelb@server:*'`. |
| 3 | If k3d network doesn't exist, create bridge network with MTU matching host default route NIC. |
| 4 | `k3d cluster create homelab-sandbox --wait`. |
| 5 | `k3d kubeconfig get homelab-sandbox` → `$REPO_ROOT/kubeconfig`, chmod 600. |

### `just provision` (examples/justfile.common, line 20–160+)

| Step | What happens |
| --- | --- |
| 1 | Check secrets source: if `secrets_file` is non-empty, verify `secrets.enc.yaml` exists; else verify `OP_SERVICE_ACCOUNT_TOKEN` or `OP_CONNECT_HOST + OP_CONNECT_TOKEN`. |
| 2 | Check `kubeconfig` file exists; error if not. |
| 3 | `export KUBECONFIG` and `KUBE_CONFIG_PATH`. |
| 4 | `terraform -chdir=<tf_dir> init -input=false`. |
| 5 | Snapshot current state list (`terraform state list`). |
| 6 | If `env` is set, `export TF_CLI_ARGS='-var=env=<env>'`. |
| 7 | Check if `module.k8s.pocketid_client.argocd[0]` is in state. If yes → full `apply_all`, exit. |
| 8 | If `module.k8s.helm_release.argocd[0]` NOT in state: `apply -auto-approve -var 'argocd_root_app_enabled=false' -var 'pocketid_oidc_enabled=false' -var 'coder_enabled=false'`. |
| 9 | If `module.k8s.kubernetes_manifest.argocd_root[0]` NOT in state: `apply -auto-approve -var 'argocd_root_app_enabled=true' -var 'pocketid_oidc_enabled=false' -var 'coder_enabled=false'`. |
| 10 | Check if `platform-pocket-id` is Healthy in Argo CD. If yes: `wait_pocket_id_magicdns`, `apply_all`, exit. |
| 11 | Wait for Argo CD `/healthz` (up to 60 × 10s). |
| 12 | `argocd login` with admin password from TF output. |
| 13 | Wait for `platform-pocket-id` Application to exist, then `argocd app wait --health --timeout 900`. |
| 14 | `wait_pocket_id_magicdns` (HTTP 200/302/204 to Pocket ID APP_URL). |
| 15 | Final `apply_all` (full configuration). |

### `just k3d-down` (examples/complete/justfile, line 73–80)

| Step | What happens |
| --- | --- |
| 1 | `k3d cluster delete homelab-sandbox` (soft-skip). |
| 2 | `rm -f kubeconfig`. |

### `just destroy` (examples/complete/justfile, line 83–100)

| Step | What happens |
| --- | --- |
| 1 | Verify `secrets.enc.yaml` exists. |
| 2 | `eval $(just k3d-env)`. |
| 3 | `terraform init -input=false`. |
| 4 | Pre-destroy: `terraform apply -auto-approve -var 'pocketid_oidc_enabled=false'` (or remove stale pocketid state). |
| 5 | `terraform apply -destroy -auto-approve -refresh=false`. |
| 6 | `just k3d-down`. |

### DR provisioning (examples/disaster-recovery/justfile)

| Recipe | Purpose |
| --- | --- |
| `k3d-up-source` / `k3d-up-recovery` | Create isolated k3d clusters with custom API ports (6552/6553). |
| `provision-source` / `provision-recovery` | `terraform apply -target=module.k8s_<role>` in two stages (off → on for argocd_root). |
| `ci-e2e` | Full DR flow: compose garage → provision source → marker → backup → provision recovery → restore-check. |

## Requirements

### Functional

1. **Cluster selection (owner requirement 1):** If no kubeconfig path or cluster name is passed explicitly, create a local k3d cluster (`homelab-sandbox`) and use it. If a kubeconfig path or cluster name is passed, use that cluster and never create one.
2. **Terraform execution (owner requirement 2):** Run the Terraform code via OpenTofu (`tofu`) in the same order as `just provision` does today: staged bootstrap (platform-only → root Application → full apply) with the same `-var` flags and wait conditions.
3. **Secrets source:** Support both age-encrypted (`secrets.enc.yaml` + `.sops.yaml`) and 1Password paths. For age, decrypt via `sops` CLI; for 1Password, use `op` CLI.
4. **Destroy:** `homelab down` — pre-destroy Pocket ID cleanup, `tofu destroy`, k3d cluster delete.
5. **DR support:** `homelab dr provision-source`, `homelab dr provision-recovery`, `homelab dr ci-e2e` with two isolated k3d clusters.
6. **Dry-run / plan:** `homelab plan` shows the Terraform plan without applying.

### Non-functional

7. **No cluster creation outside dev:** Never provision Hetzner/prod clusters; that remains `hetzner-k3s` or manual.
8. **Docs-only in this PR:** This ADR and the decision document only. No CLI code in this PR.
9. **Backward compatibility:** Existing `just` recipes remain as thin wrappers until CLI parity is reached.
10. **Toolchain:** Go 1.24 (pinned in `devbox.json`); CLI must work inside `devbox shell`.

### Constraints

- The CLI must not touch production state, credentials, or clusters.
- The CLI must not modify `devbox.json`, `justfile`, or Terraform code.
- The CLI must not create any clusters, state files, or sandbox leases.

## Options

### 1. Shell-out to k3d / tofu / kubectl (exec + os/exec)

Use Go's `os/exec` to run `k3d`, `tofu`, and `kubectl` as external processes.

| Pros | Cons |
| --- | --- |
| Simplest implementation; minimal dependencies | No type safety on kubectl output; must parse YAML/JSON manually |
| Exact parity with `just` recipes; low risk | Process management (stdout/stderr streaming, timeouts) is boilerplate |
| No library version conflicts | Harder to test without spinning up real clusters |

### 2. Go libraries

| Library | Purpose | Status |
| --- | --- | --- |
| `k3d` Go packages | Create/delete clusters programmatically | No official Go SDK; k3d is CLI-only |
| `go-cluh/k3d` or forks | k3d API bindings | Unmaintained / no reliable option |
| `hashicorp/terraform-exec` or `opentofu/opentofu` Go SDK | Run tofu programmatically | `terraform-exec` works with tofu via path override; tofu SDK is not stable for embedding |
| `kubernetes-client-go` | Cluster creation, kubeconfig management | Overkill; k3d CLI is simpler for cluster lifecycle |
| `kubernetes-client-go` | kubectl operations (wait, get, login) | Type-safe but heavy; most ops are simple `kubectl get/wait` commands |

| Pros | Cons |
| --- | --- |
| Type-safe; no YAML parsing | More dependencies, larger binary |
| Better testability with mocks | `k3d` has no Go SDK — forces shell-out anyway |
| Cleaner error handling | `terraform-exec` / tofu embedding has compatibility risks |

### 3. Hybrid (recommended)

- **k3d**: shell-out via `os/exec` (no Go SDK exists).
- **OpenTofu**: `hashicorp/terraform-exec` (path override to `tofu`) for init/plan/apply/destroy.
- **kubectl**: shell-out for `get`, `wait`, `apply` (simple, well-tested).
- **argocd**: shell-out for `login`, `app wait` (CLI-only tool).
- **sops**: shell-out for decryption (CLI-only tool).

### 4. CLI framework

| Framework | Pros | Cons |
| --- | --- | --- |
| **Cobra** (recommended) | Industry standard; huge ecosystem; subcommands; persistent flags; auto-generated docs | Larger dependency tree; verbose |
| Kong | Smaller; declarative struct tags; less boilerplate | Smaller ecosystem; less discoverable |
| urfave/cli v3 | Clean API; good docs; fast startup | Fewer plugins (autocomplete, docs) than Cobra |

**Recommendation: Cobra.** The homelab has Argo CD, kubectl, and other CLI-heavy tooling; Cobra is the most familiar pattern for users and contributors. Auto-generated `--help` and `--version` reduce boilerplate.

### 5. Naming

| Name | Pros | Cons |
| --- | --- | --- |
| `homelab` (recommended) | Short, memorable, matches "homelab infra" naming | Generic name; may conflict on $PATH |
| `hl` | Very short | Too generic; hard to autocomplete |
| `k8s-homelab` | Descriptive | Long; redundant with repo name |
| `hlab` | Short + distinctive | Less intuitive |

## Decision

### 1. CLI name: `homelab`

Use `homelab` as the binary name and module path (`github.com/vymarkov/k8s-homelab/cmd/homelab`). Installable via `go install` or `devbox run`.

### 2. Architecture: hybrid (shell-out for k3d/tofu/kubectl, Go for orchestration)

- **k3d**: shell-out via `os/exec`. No Go SDK exists; k3d cluster lifecycle is inherently CLI-driven (create, delete, kubeconfig export).
- **OpenTofu**: `hashicorp/terraform-exec` with `terraform-bin` override to `tofu`. This gives us init/plan/apply/destroy with proper stdout streaming, error capture, and working directory management without embedding the tofu binary.
- **kubectl**: shell-out for `get`, `wait`, `describe` commands. These are simple invocations; the output parsing is straightforward (JSONPath, `--no-headers`).
- **argocd**: shell-out for `argocd login` and `argocd app wait`. Argo CD has no Go SDK for these operations.
- **sops**: shell-out for `sops --decrypt`. The CLI is the standard interface.

**Rationale:** The hybrid approach minimizes dependencies while preserving the exact execution order and flags from the `just` recipes. k3d has no Go SDK, so shell-out is required there regardless. `terraform-exec` is battle-tested and works with `tofu` via path override. kubectl/argocd/sops are all CLI-first tools with stable, well-documented interfaces.

### 3. Framework: Cobra

Cobra for command structure, persistent flags, and auto-generated `--help`/`--version`/`--completion`. Subcommands: `up`, `provision`, `down`, `plan`, `dr`, `status`.

### 4. Cluster selection logic (owner requirement 1)

```
If --kubeconfig is set OR --cluster is set:
    Use the specified cluster; error if it doesn't exist.
    Never create a k3d cluster.
Else:
    Check if k3d cluster "homelab-sandbox" exists.
    If yes: use it.
    If no: create it (same options as just k3d-up).
```

### 5. Terraform execution order (owner requirement 2)

Mirror the staged bootstrap from `examples/justfile.common`:

```
1. tofu init -input=false
2. state_list = tofu state list
3. If pocketid_client.argocd in state → tofu apply (full) → exit
4. If helm_release.argocd NOT in state → tofu apply -var 'argocd_root_app_enabled=false' ...
5. If argocd_root NOT in state → tofu apply -var 'argocd_root_app_enabled=true' ...
6. If platform-pocket-id Healthy → wait_magicdns → tofu apply (full) → exit
7. Wait for Argo CD /healthz (60 × 10s)
8. argocd login (admin password from tofu output)
9. Wait for platform-pocket-id Application + health (900s timeout)
10. wait_magicdns
11. tofu apply (full)
```

### 6. Migration strategy: phased, with rollback

- **Phase 1:** CLI `up` + `provision` (core bootstrap for `examples/complete`).
- **Phase 2:** CLI `down` + `plan` + `status`.
- **Phase 3:** CLI `dr` subcommands (DR provisioning).
- **Phase 4:** CLI `secrets-init` (sops secret generation).
- **Phase 5:** Deprecate `just provision` → forward to CLI.
- **Phase 6:** Remove `just` wrappers after CLI parity confirmed.

During Phases 1–4, `just provision` remains the primary entry point. The CLI is opt-in. During Phase 5, `just provision` becomes a thin wrapper: `exec homelab provision`. During Phase 6, the justfile is updated to call the CLI directly.

## CLI UX with example commands

### Core commands

```bash
# Bootstrap: create k3d cluster if needed, run staged tofu bootstrap
homelab up

# Bootstrap against an existing cluster
homelab up --kubeconfig ~/.kube/homelab-prod
homelab up --cluster my-cluster

# Provision (same as up, but requires cluster to already exist)
homelab provision --kubeconfig ~/.kube/k3d --env k3d

# Plan only (show tofu plan without applying)
homelab plan --kubeconfig ~/.kube/k3d

# Destroy: pre-destroy cleanup, tofu destroy, k3d down
homelab down

# Status: show cluster and app health
homelab status
```

### DR commands

```bash
# Create DR source cluster
homelab dr up-source

# Create DR recovery cluster
homelab dr up-recovery

# Provision DR roles
homelab dr provision-source
homelab dr provision-recovery

# Run full DR e2e
homelab dr ci-e2e

# Clean up DR clusters
homelab dr down-all
```

### Secrets

```bash
# Generate age-encrypted secrets (replaces `just secrets-init`)
homelab secrets-init
```

### Flags

| Flag | Description | Default |
| --- | --- | --- |
| `--kubeconfig` | Path to kubeconfig | `$REPO_ROOT/kubeconfig` |
| `--cluster` | k3d cluster name | `homelab-sandbox` |
| `--env` | TF_VAR_env override | example default |
| `--secrets-file` | Path to secrets.enc.yaml | `examples/complete/secrets.enc.yaml` |
| `--tf-dir` | Terraform root directory | `examples/complete` |
| `--dry-run` | Print commands without executing | `false` |
| `--verbose` | Print full command output | `false` |
| `--timeout` | Wait timeout (duration string) | command-specific |
| `--tofu-bin` | Path to tofu binary | `tofu` in $PATH |
| `--k3d-bin` | Path to k3d binary | `k3d` in $PATH |
| `--kubectl-bin` | Path to kubectl binary | `kubectl` in $PATH |
| `--argocd-bin` | Path to argocd binary | `argocd` in $PATH |
| `--sops-bin` | Path to sops binary | `sops` in $PATH |
| `--op-bin` | Path to 1Password CLI | `op` in $PATH |

## Architecture

```mermaid
flowchart TD
    subgraph cli [homelab CLI]
        cmd["Commands:\nup / provision / down / plan / dr / status"]
        cfg["Config:\n--kubeconfig, --cluster, --env, --tf-dir"]
        orchestrator["Orchestrator:\nstaged bootstrap logic"]
    end

    subgraph tools [External tools (os/exec)]
        k3d["k3d\ncluster create/delete/kubeconfig"]
        tofu["tofu\ninit/plan/apply/destroy\nvia terraform-exec"]
        kubectl["kubectl\nget/wait/describe"]
        argocd["argocd\nlogin/app wait"]
        sops["sops\n--decrypt"]
    end

    subgraph targets [Targets]
        k3d_cluster["k3d cluster\nhomelab-sandbox"]
        tofu_state["Terraform state\n(pg backend / local)"]
        kube["Kubernetes cluster\n(k3d or remote)"]
        secrets["secrets.enc.yaml\n(age-encrypted)"]
    end

    cmd --> cfg
    cmd --> orchestrator
    orchestrator --> k3d
    orchestrator --> tofu
    orchestrator --> kubectl
    orchestrator --> argocd
    orchestrator --> sops

    k3d --> k3d_cluster
    tofu --> tofu_state
    tofu --> kube
    kubectl --> kube
    argocd --> kube
    sops --> secrets
```

### Package structure (proposed)

```
cmd/homelab/          # main entry point
internal/
  config/             # CLI config (flags, env, defaults)
  k3d/                # k3d cluster lifecycle (shell-out)
  tofu/               # tofu execution (terraform-exec wrapper)
  kubectl/            # kubectl operations (shell-out)
  argocd/             # argocd CLI operations (shell-out)
  secrets/            # secrets-init (sops + age)
  bootstrap/          # staged bootstrap orchestrator
  dr/                 # DR cluster/recipe management
  cmd/                # cobra commands (up, down, plan, dr, status)
```

## Phased migration with rollback

### Phase 1: Core bootstrap (`homelab up` / `homelab provision`)

- Implement `up` (k3d create if needed + staged tofu bootstrap).
- Implement `provision` (same as `up` but requires existing cluster).
- **Parity with:** `just provision` for `examples/complete`.
- **Validation:** `just provision` remains the primary entry point; CLI is opt-in.
- **Rollback:** `just provision` still works; no changes to existing recipes.

### Phase 2: Destroy, plan, status

- Implement `down` (pre-destroy cleanup → tofu destroy → k3d down).
- Implement `plan` (tofu plan output).
- Implement `status` (cluster nodes, Argo CD app health).
- **Parity with:** `just destroy`, `just k3d-status`.

### Phase 3: DR support

- Implement `homelab dr up-source`, `dr up-recovery`, `dr provision-source`, `dr provision-recovery`, `dr ci-e2e`, `dr down-all`.
- **Parity with:** `examples/disaster-recovery/justfile`.
- **Validation:** Run `just dr ci-e2e` and `homelab dr ci-e2e` side by side on k3d.

### Phase 4: Secrets

- Implement `homelab secrets-init` (replaces `just secrets-init`).
- **Parity with:** `scripts/secrets-init.sh`.

### Phase 5: Deprecation

- `just provision` → thin wrapper: `exec homelab provision`.
- `just k3d-up/down` → thin wrapper: `exec homelab up/down`.
- `just destroy` → thin wrapper: `exec homelab down`.
- Update `devbox.json` to include `homelab` binary (if installed via go install).
- Update `AGENTS.md` and `README.md` to document the CLI.

### Phase 6: Cleanup

- Remove `just` recipes that are now thin wrappers (the justfile calls the CLI directly).
- Keep `just` as a shim for `homelab` only (if needed for justfile compatibility).

### Rollback strategy

At every phase, the existing `just` recipes continue to work. If a CLI feature is buggy, users fall back to `just`. No state is shared between CLI and just (each uses its own working directory), so there is no risk of state corruption from mixed usage.

## Test plan

### Unit tests (no cluster required)

| Test | Method |
| --- | --- |
| Config parsing | Test flag/env/default precedence for `--kubeconfig`, `--cluster`, `--env`, `--tf-dir`. |
| Bootstrap logic | Mock `tofu`, `kubectl`, `k3d`, `argocd` interfaces; verify staged apply order and `-var` flags. |
| Secrets source detection | Test age path (verify `secrets.enc.yaml` exists) vs 1Password path (verify `OP_SERVICE_ACCOUNT_TOKEN`). |
| k3d cluster detection | Mock `k3d cluster get` output; test create vs reuse logic. |
| Error handling | Test missing kubeconfig, missing secrets file, tofu init failure, argocd login failure. |

### Integration tests (k3d only)

| Test | Method | Evidence |
| --- | --- | --- |
| `homelab up` on fresh k3d | Run `homelab up` on a clean k3d sandbox; verify cluster exists, all apps Synced/Healthy. | PR screenshot: `kubectl get nodes`, `argocd app list`. |
| `homelab up --kubeconfig` | Run against an existing k3d cluster; verify no new cluster created. | PR screenshot: `k3d cluster get`. |
| `homelab plan` | Run `homelab plan` after `up`; verify plan output is empty (no changes). | PR: captured plan output in PR description. |
| `homelab down` | Run `homelab down`; verify cluster deleted, kubeconfig removed. | PR: `k3d cluster get` fails, `kubeconfig` file missing. |
| `homelab dr ci-e2e` | Run full DR flow; verify backup/restore. | PR: CI log snippet showing marker survives restore. |
| Parity with `just provision` | Run `just provision` and `homelab provision` on same k3d; compare outputs. | Side-by-side diff in PR. |

### Test rules

- **Integration tests run on k3d only.** No prod, no state, no sandbox lease.
- **Evidence in PR:** screenshots of `kubectl get nodes`, Argo CD app health, `k3d cluster get`.
- **Post-merge:** sandbox resets to `master` (per `testing-app-changes` skill).

## Single-binary distribution

Goal: `homelab` as ONE self-contained Go binary so users don't install k3d, kubectl, OpenTofu/Terraform, argocd, sops, helm, age, jq/yq separately.

### Tool analysis

| Tool | Approach | Go module | License | Notes |
| --- | --- | --- | --- | --- |
| k3d | Shell-out (os/exec) | — | — | `k3d-io/k3d/v5/pkg/client` exists (MIT, v5.9.0) with 40+ functions (ClusterCreate, ClusterDelete, KubeconfigGet, etc.). However, k3d is inherently Docker-dependent: it creates containers, Docker networks, and mounts volumes. The Go SDK still requires a running Docker daemon. **Keep as external prerequisite.** |
| kubectl | Shell-out (os/exec) | — | — | `kubernetes/client-go` exists (Apache-2.0, v0.37.3, 21k+ importers) but adds ~100-150 MB to binary. All kubectl ops in the justfiles are simple: `get`, `wait`, `apply`, `describe`, `logs`, `state list`, `output -raw`. Each is a one-liner. **Keep as external prerequisite.** |
| OpenTofu (tofu) | `terraform-exec` wrapper | `github.com/hashicorp/terraform-exec/tfexec` | MPL-2.0, v0.26.0, 293 importers | `tfexec.NewTerraform(dir, execPath)` with `SetTerraformBinary("tofu")` — battle-tested, works with tofu. Provides Init, Plan, Apply, Destroy, Output, StateList with typed options. **Keep as external prerequisite.** Alternative: `opentofu/opentofu` internal packages are not stable for embedding (ADR-045 draft). `hc-install` supports terraform but not tofu. |
| argocd | Shell-out (os/exec) | — | — | `argoproj/argo-cd/v3/pkg/apiclient` exists (Apache-2.0, v3.6.4). Has gRPC client for ApplicationService, ClusterService, SessionService. However, `argocd login` (session creation via OIDC) and `app wait` (watch with retry) are CLI-only patterns. The Go client requires TLS/mTLS cert setup, not just `argocd login`. **Keep as external prerequisite.** |
| sops | In-process library | `github.com/getsops/sops/v3` | MPL-2.0, v3.13.3, 65 importers | Official Go API: `sops.Store` for loading encrypted files, `Tree.Decrypt(key, cipher)` for decryption, `EmitAsMap` for output. The README says: "This package should not be used directly. Instead use the decrypt helper at `github.com/getsops/sops/v3/decrypt`." The `decrypt` sub-package is stable and designed for embedding. **Recommend: in-process library.** Adds ~5-10 MB. |
| age | In-process library | `filippo.io/age` | BSD-3-Clause, v1.4.0, 716 importers | Clean Go API: `age.Encrypt(dst, recipients)`, `age.Decrypt(src, identities)`, `GenerateHybridIdentity()`, `ParseHybridIdentity()`. Post-quantum keys supported. Small binary impact (~2-5 MB). **Recommend: in-process library.** |
| helm | Shell-out (os/exec) | — | — | `helm.sh/helm/v3/pkg/action` exists (Apache-2.0, v3.22.2, 859 importers) with Install, Upgrade, Pull, Template, Lint, List, Status, etc. However, it requires CGO (cgo-enabled Go) for crypto operations and adds ~100-200 MB to the binary. The justfiles only use `helm pull` and `helm template`. **Keep as external prerequisite.** |
| docker | Shell-out (os/exec) | — | — | `docker/docker/client` exists (Apache-2.0, v28.5.2, 7k+ importers) with full Docker API client (ContainerList, NetworkCreate, ImageImport, etc.). Still requires Docker daemon socket. **Keep as external prerequisite.** |
| jq / yq | In-process library | `github.com/itchyny/gojq` / `github.com/mikefarah/yq/v4` | Apache-2.0 / MIT | `gojq` is a pure-Go jq implementation (~3 MB). `yq/v4` is also pure-Go (~3 MB). Both are well-maintained. **Recommend: in-process library** if the CLI needs JSON/YAML manipulation. |
| gh | Shell-out (os/exec) | — | — | No official Go library. CLI-only tool. **Keep as external prerequisite.** |
| python3 | Shell-out (os/exec) | — | — | Used in mailpit-otp for inline JSON processing. **Keep as external prerequisite.** |
| curl | Shell-out (os/exec) | — | — | Standard HTTP client. **Keep as external prerequisite.** |

### Recommendations summary

| Category | Tools | Approach |
| --- | --- | --- |
| **In-process Go libraries** | sops (decrypt), age, jq/gojq, yq | Embed directly. Small binary impact (~10-20 MB total). High-value for secrets workflow. |
| **External prerequisites** | k3d, kubectl, tofu, argocd, helm, docker, gh, python3, curl | Shell-out via os/exec. These tools are already required by the existing justfile; the CLI reuses them. |

### Binary size estimate

| Component | Estimated size |
| --- | --- |
| Go stdlib + Cobra | ~8 MB |
| sops + age libraries | ~10 MB |
| gojq + yq libraries | ~6 MB |
| Other Go deps (context, etc.) | ~5 MB |
| **Total (pure Go, CGO=0)** | **~30 MB** |
| If helm embedded (CGO=1) | +100-200 MB |
| If client-go embedded | +100-150 MB |

### Cross-compile concerns

- **darwin/arm64 → linux/amd64**: Use `CGO_ENABLED=0 GOOS=linux GOARCH=amd64 go build`. Works for all pure-Go libraries (sops, age, gojq, yq, Cobra).
- **CGO requirement**: Only helm and docker-client need CGO. Since we keep them as external prerequisites, CGO is not needed for the final binary.
- **Docker dependency**: k3d still requires Docker daemon regardless. The CLI cannot eliminate this requirement.
- **Static linking**: With `CGO_ENABLED=0`, the binary is statically linked and portable.

### Version pinning and updates

- **Go libraries**: Managed by `go.mod` + `go.sum`. Renovate handles minor/patch updates automatically.
- **External binaries**: Use `hc-install` for pinned tofu binary download (if needed for CI). For dev, rely on `devbox.json` tool versions.
- **Renovate config**: Add separate PRs for Go library updates vs. devbox.json tool version updates.
- **Sops version**: If we embed sops, pin `github.com/getsops/sops/v3` to a specific version. sops CLI version is irrelevant for embedded usage.

## Findings (checked 2026-12-08)

| Item | Finding | Source |
| --- | --- | --- |
| k3d Go SDK | No official Go SDK exists; k3d is CLI-only | k3d GitHub (k3d-io/k3d) |
| terraform-exec + tofu | `terraform-exec` works with `tofu` via `TerraformBinary` override | hashicorp/terraform-exec docs |
| OpenTofu Go SDK | `opentofu/opentofu` Go API is not stable for embedding; use `terraform-exec` instead | ADR-045 draft PR #162 |
| argocd Go client | `argoproj/argo-cd` has a `appclientset` but `argocd login`/`app wait` are CLI-only ops | argocd API docs |
| sops CLI | `sops --decrypt` is the standard interface; no Go SDK needed | Mozilla/sops docs |
| 1Password CLI | `op` CLI for `OP_SERVICE_ACCOUNT_TOKEN` path; no Go SDK needed | 1Password developer docs |
| kubectl Go client | `kubernetes/client-go` exists but `kubectl get/wait` is simpler via shell-out | kubernetes/client-go |
| ADR-045 status | In draft PR #162, branch `docs/adr-opentofu`; not merged. Reference only, do not depend. | `gh pr view 162` |
| devbox toolchain | Go 1.24, terraform 1.15.0, k3d 5.9.0 pinned | `devbox.json` |
| sops provider | `carlpett/sops` TF provider exists but `sops` CLI is the standard; CLI path is simpler | terraform registry |

## Open questions for the owner

1. **CLI name: `homelab` vs `hlab` vs `k8s-homelab`?**
   - A: `homelab` — short, memorable, matches repo name. May conflict on `$PATH`. (Recommended)
   - B: `hlab` — shorter, less collision risk. Less intuitive.
   - C: `k8s-homelab` — fully descriptive. Long, redundant.
   - Something else: <owner's answer>

2. **Default k3d cluster name: `homelab-sandbox` vs configurable?**
   - A: Keep `homelab-sandbox` as default (current `just` behavior). (Recommended)
   - B: Make it always configurable via `--cluster` with no default.
   - Something else: <owner's answer>

3. **DR support: include in Phase 1 or Phase 3?**
   - A: Phase 3 (after core bootstrap parity). Less risk per phase. (Recommended)
   - B: Phase 1 (all-in-one). More work per PR, harder to review.
   - Something else: <owner's answer>

4. **State management: CLI-local vs shared kubeconfig?**
   - A: CLI writes kubeconfig to `$REPO_ROOT/kubeconfig` (same as `just`). (Recommended)
   - B: CLI uses a temp directory for kubeconfig; user must set `--kubeconfig` for prod.
   - Something else: <owner's answer>

5. **Error on missing secrets file: hard error vs auto-generate?**
   - A: Hard error if `secrets.enc.yaml` missing (current `just` behavior). (Recommended)
   - B: Offer `secrets-init` as a suggestion in the error message.
   - Something else: <owner's answer>

6. **Single-binary distribution: how far to go?**
   - A: Embed only sops + age (secrets workflow). Keep kubectl, helm, argocd as external. (~30 MB binary) (Recommended)
   - B: Embed sops + age + gojq + yq + helm (+100 MB). Reduces external deps but increases binary size and CGO complexity.
   - C: Embed everything possible including client-go for kubectl ops. (~250 MB binary, CGO required).
   - Something else: <owner's answer>
