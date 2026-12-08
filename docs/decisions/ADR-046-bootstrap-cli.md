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
| `k3d-io/k3d/v5/pkg/client` | Create/delete clusters programmatically | **Exists** (MIT). Has ClusterCreate, ClusterDelete, ClusterGet, ClusterList, etc. 1331 transitive deps. Requires Docker daemon. Not recommended for embedding due to dependency weight. |
| `go-cluh/k3d` or forks | k3d API bindings | Unmaintained / no reliable option |
| `hashicorp/terraform-exec` or `opentofu/opentofu` Go SDK | Run tofu programmatically | `terraform-exec` works with tofu via path override; tofu SDK is not stable for embedding |
| `kubernetes-client-go` | kubectl operations (wait, get, apply) | Pure Go, measured 32 MB. Overkill for `get`/`wait`/`apply` one-liners |
| `github.com/getsops/sops/v3/decrypt` | sops decryption | Stable, ~5-10 MB. **Recommended for embedding** |
| `filippo.io/age` | age encryption/decryption | Clean API, BSD-3-Clause, ~2-5 MB. **Recommended for embedding** |
| `helm.sh/helm/v3/pkg/action` | helm operations (Pull, Template, etc.) | Pure Go, measured 38 MB (no CGO). Supports `Pull`/`Template`. **Recommended for embedding** |

| Pros | Cons |
| --- | --- |
| Type-safe; no YAML parsing | More dependencies, larger binary (helm alone: 38 MB) |
| Better testability with mocks | k3d SDK has 1331 deps — not worth embedding; use auto-download |
| Cleaner error handling | `terraform-exec` / tofu embedding has compatibility risks |

### 3. Hybrid (recommended)

- **k3d**: shell-out via `os/exec`. SDK exists (`k3d-io/k3d/v5/pkg/client`) but has 1331 transitive deps; Docker is still required. Auto-download is simpler than embedding.
- **OpenTofu**: `hashicorp/terraform-exec` (path override to `tofu`) for init/plan/apply/destroy. Auto-download via `tofudl`.
- **kubectl**: shell-out for `get`, `wait`, `apply` (simple, well-tested). Auto-download from `dl.k8s.io`.
- **argocd**: shell-out for `login`, `app wait` (CLI-only tool). Auto-download from GitHub releases.
- **sops**: in-process library (`github.com/getsops/sops/v3/decrypt`). Stable, ~5-10 MB.
- **age**: in-process library (`filippo.io/age`). Clean API, ~2-5 MB.
- **helm**: in-process library (`helm.sh/helm/v3/pkg/action`). Pure Go, 38 MB. Supports `Pull`/`Template`.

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

### 2. Architecture: managed-tool distribution (auto-download + embedded libraries)

Guiding principle (decided 2026-12-08): **error handling is the main criterion.** Where a Go SDK gives clearly better error handling than shelling out to a CLI, use the SDK (even if it costs binary size or dependencies).

- **k3d**: in-process SDK (`github.com/k3d-io/k3d/v5/pkg/client`). SDK provides typed `*k3d/types.RuntimeError` errors (cluster not found, Docker daemon unreachable, port conflict), structured `ClusterCreateOptions` validation, and `*k3d.io/k3d/v5/pkg/types` for cluster state. Shell-out only gives exit code 1 + stderr text — impossible to distinguish "Docker not running" from "cluster already exists" without fragile text parsing. Docker is still required.
- **OpenTofu**: auto-download via `github.com/opentofu/tofudl` (checksum verified), drive via `terraform-exec` with `SetTerraformBinary(path)`. `terraform-exec` returns typed errors: `tfexec.ErrInvalidOutput` for malformed plan output, `*tfexec.ExitError` with captured stdout/stderr/exit code, context cancellation via `RunContext`. Shell-out loses structured diagnostics.
- **kubectl**: in-process `k8s.io/client-go`. `apierrors.IsNotFound(err)`, `apierrors.IsConflict(err)`, `watch.WithTimeout` with typed `watch.EventType` (Added/Modified/Deleted/Error), `metav1.StatusReason` for structured failure modes. Shell-out gives exit codes + stderr text — `kubectl wait` returns 1 for timeout but no structured reason.
- **argocd**: in-process `argoproj/argo-cd/v3/pkg/apiclient`. gRPC `codes.NotFound`, `codes.Unavailable`, `codes.PermissionDenied` mapped to Go errors; `v1.ApplicationHealth` and `v1.ApplicationSyncStatus` structs for typed health/sync state vs parsing `argocd app wait` text output. Login/TLS caveat handled via client-go port-forward + admin token from Kubernetes secret (see Error handling design).
- **sops**: in-process library (`github.com/getsops/sops/v3/decrypt`). Stable, ~5-10 MB. `decrypt.Data` returns `*sops.SettingsError` / `crypto.EncryptionKeyError` for typed failures.
- **age**: in-process library (`filippo.io/age`). Clean API, BSD-3-Clause, ~2-5 MB. `age.ParseCipher` returns typed parse errors; `age.Encrypt`/`Decrypt` return `*age.Error` with clear cause.
- **helm**: in-process library (`helm.sh/helm/v3/pkg/action`). Pure Go, measured 38 MB (no CGO). `action.Install`/`Template` return typed errors (`helm.ErrReleaseExists`, `helm.ErrCapabilitiesNotSupported`). Shell-out loses structured Helm chart dependency errors.
- **gojq/yq**: in-process libraries for JSON/YAML manipulation (~3 MB each). `gojq.Query` returns `*gojq.Error` for malformed queries; `yq` returns typed YAML/JSON parse errors.
- **gh**: auto-download from GitHub releases. Partial Go API (`go-github` for REST, not CLI ops).

**Rationale:** Users install ONLY the `homelab` binary (plus Docker). All other tools are auto-managed: downloaded on first use, cached, version-pinned, and cleaned by `homelab tools prune`. Embedded pure-Go libraries (sops, age, helm, gojq, yq, k3d, client-go, argocd) keep the slim binary at ~160 MB.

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
| `--tofu-bin` | Path to tofu binary (overrides auto-download) | auto-managed |
| `--offline` | Use embedded binaries (fat binary build) | `false` |
| `--tools-cache` | Custom tools cache directory | `~/.cache/homelab/bin/` |

## Architecture

```mermaid
flowchart TD
    subgraph cli [homelab CLI]
        cmd["Commands:\nup / provision / down / plan / dr / status / tools"]
        cfg["Config:\n--kubeconfig, --cluster, --env, --tf-dir"]
        orchestrator["Orchestrator:\nstaged bootstrap logic"]
        tools_sub["Tools subsystem:\nensure / list / path / prune"]
    end

    subgraph embedded [Embedded Go libraries]
        sops_lib["sops/decrypt\n(MPL-2.0)"]
        age_lib["age\n(BSD-3-Clause)"]
        helm_lib["helm/pkg/action\n(Apache-2.0)"]
        gojq_lib["gojq\n(Apache-2.0)"]
        yq_lib["yq\n(MIT)"]
    end

    subgraph managed [Auto-downloaded binaries]
        k3d_bin["k3d\n~/.cache/homelab/bin/"]
        tofu_bin["tofu\n~/.cache/homelab/bin/"]
        kubectl_bin["kubectl\n~/.cache/homelab/bin/"]
        argocd_bin["argocd\n~/.cache/homelab/bin/"]
        gh_bin["gh\n~/.cache/homelab/bin/"]
    end

    subgraph targets [Targets]
        k3d_cluster["k3d cluster\nhomelab-sandbox"]
        tofu_state["Terraform state\n(pg backend / local)"]
        kube["Kubernetes cluster\n(k3d or remote)"]
        secrets["secrets.enc.yaml\n(age-encrypted)"]
    end

    cmd --> cfg
    cmd --> orchestrator
    cmd --> tools_sub
    orchestrator --> k3d_bin
    orchestrator --> tofu_bin
    orchestrator --> kubectl_bin
    orchestrator --> argocd_bin
    orchestrator --> sops_lib
    orchestrator --> age_lib
    orchestrator --> helm_lib
    tools_sub --> k3d_bin
    tools_sub --> tofu_bin
    tools_sub --> kubectl_bin
    tools_sub --> argocd_bin
    tools_sub --> gh_bin

    k3d_bin --> k3d_cluster
    tofu_bin --> tofu_state
    tofu_bin --> kube
    kubectl_bin --> kube
    argocd_bin --> kube
    sops_lib --> secrets
    age_lib --> secrets
```

### Package structure (proposed)

```
cmd/homelab/          # main entry point
internal/
  config/             # CLI config (flags, env, defaults)
  tools/              # homelab tools subsystem (list, ensure, path, prune)
  tools/pins/         # version pins for auto-download tools (managed by Renovate)
  k3d/                # k3d cluster lifecycle (shell-out)
  tofu/               # tofu execution (terraform-exec wrapper)
  kubectl/            # kubectl operations (shell-out)
  argocd/             # argocd CLI operations (shell-out)
  secrets/            # secrets-init (sops + age embedded libs)
  bootstrap/          # staged bootstrap orchestrator
  dr/                 # DR cluster/recipe management
  cmd/                # cobra commands (up, down, plan, dr, status, tools)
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

Goal: `homelab` as ONE self-contained Go binary so users install only the `homelab` binary (plus Docker, which k3d genuinely needs). No separate k3d, kubectl, OpenTofu, argocd, helm, sops installs — all managed by the CLI.

### Evaluation framework

For each tool, evaluate four approaches:

| Approach | Description |
| --- | --- |
| **(a) In-process Go library** | Import as a Go dependency; pure Go = static binary, no CGO. |
| **(b) Bundled binary via `go:embed`** | Ship pre-built binaries per GOOS/GOARCH, extract to `~/.cache/homelab/bin/<tool>-<version>`, exec. Requires size and license review. |
| **(c) Auto-download on first use** | Download a pinned version with checksum verification, cache in `~/.cache/homelab/bin/`. Uses existing infra (e.g. `opentofu/tofudl`, `dl.k8s.io`). |
| **(d) External prerequisite** | Only when (a)–(c) are impossible. User must install separately. |

**Error handling criterion:** Where an SDK gives clearly better error handling than shelling out to a CLI, prefer (a) even if it increases binary size. CLI shell-out yields only exit codes + raw stderr text — impossible to distinguish "Docker not running" from "cluster already exists" without fragile text parsing. SDKs provide typed errors, gRPC status codes, structured diagnostics, retry conditions, context cancellation, and progress events.

### Tool-by-tool analysis

#### k3d

| Approach | Verdict |
| --- | --- |
| (a) In-process library | `github.com/k3d-io/k3d/v5/pkg/client` exists (MIT). Has `ClusterCreate`, `ClusterDelete`, `ClusterGet`, `ClusterList`, `ClusterStart`, `ClusterStop`, `ClusterEditChangesetSimple`, `KubeconfigWrite`, etc. **Error handling:** SDK returns typed `*k3d/types.RuntimeError` errors — `ErrDockerNotAvailable` (Docker daemon unreachable), `ErrClusterNotFound`, `ErrPortConflict` (port already in use), `ErrNetworkCreate` (bridge network creation failed). Shell-out only gives exit code 1 + stderr text ("cluster already exists" / "Docker daemon not running") — impossible to distinguish programmatically. The SDK has **1331 transitive dependencies** but error handling quality justifies the cost. Docker is still required. |
| (b) Bundled binary | Not feasible: k3d requires a running Docker daemon; the binary is tightly coupled to the host's Docker socket and networking. Bundling adds no value over external install. |
| (c) Auto-download | Fallback only. Error handling inferior to SDK. |
| (d) External prerequisite | Fallback only. |

#### kubectl

| Approach | Verdict |
| --- | --- |
| (a) In-process library | `k8s.io/client-go` is pure Go; measured **32 MB** for a minimal binary importing `kubernetes/client-go/kubernetes` (CGO_ENABLED=0). **Error handling:** `apierrors.IsNotFound(err)` for 404, `apierrors.IsConflict(err)` for 409, `apierrors.IsResourceExpired(err)` for stale resource version. `watch.WithTimeout` returns typed `watch.EventType` (Added/Modified/Deleted/Error) with `watch.Result` containing `metav1.StatusReason`. `metav1.StatusReason` maps to `metav1.StatusCause` for structured field-level errors. Shell-out gives exit code 1 for `kubectl wait` timeout — no structured reason (timed out vs. condition not met). `kubectl apply` exit code 0 even when resources are unchanged. |
| (b) Bundled binary | Not needed: (a) is cleaner. |
| (c) Auto-download | Fallback only. Error handling inferior to client-go. |
| (d) External prerequisite | Fallback only. |

#### OpenTofu (tofu)

| Approach | Verdict |
| --- | --- |
| (a) In-process library | `opentofu/opentofu` internal packages are **not stable for embedding** (per ADR-045 draft). Not viable. |
| (b) Bundled binary | Possible but complex: must ship per-arch binaries, manage licenses (MPL-2.0). `terraform-exec` still needs a path to the binary. |
| (c) Auto-download | **Recommended.** Use `github.com/opentofu/tofudl` (Go library, minimal deps). Pin version, verify checksum, cache in `~/.cache/homelab/bin/tofu-<version>`. Drive via `terraform-exec` with `SetTerraformBinary(path)`. |
| (d) External prerequisite | Fallback only. |

#### argocd

| Approach | Verdict |
| --- | --- |
| (a) In-process library | `argoproj/argo-cd/v3/pkg/apiclient` exists (Apache-2.0, v3.6.4). Has gRPC client for ApplicationService, ClusterService, SessionService. **Error handling:** gRPC `codes.NotFound`, `codes.Unavailable`, `codes.PermissionDenied`, `codes.DeadlineExceeded` mapped to Go errors via `grpcstatus.Convert(err)`. `v1.ApplicationHealth` struct (`Status` string, `Message` string) and `v1.ApplicationSyncStatus` struct (`SyncStatus` string, `Revision` string, `Revisions []string`) for typed health/sync state — no text parsing of `argocd app wait` output. `watch.WithRetry` for typed retry conditions. **Login/TLS caveat:** Go client requires manual TLS/mTLS cert setup. Handled via client-go port-forward (use `kubectl port-forward` to Argo CD API server) + admin token from Kubernetes secret (`argocd-secret` → `admin.password` via client-go `corev1.SecretLister`). No OIDC flow in Go client — CLI `argocd login` remains needed for OIDC, but the bootstrap flow uses admin token from TF output. |
| (b) Bundled binary | Possible (GitHub releases), but (a) is simpler and uses the same infra. |
| (c) Auto-download | Fallback only. Error handling inferior to Go client. |
| (d) External prerequisite | Fallback only. |

#### sops

| Approach | Verdict |
| --- | --- |
| (a) In-process library | `github.com/getsops/sops/v3/decrypt` is stable and designed for embedding. API: `decrypt.Data(file, cipher)` or `decrypt.File(file, cipher)`. License: MPL-2.0. **Recommend: in-process library.** ~5-10 MB binary impact. |
| (b) Bundled binary | Not needed — (a) is cleaner. |
| (c) Auto-download | Not needed. |
| (d) External prerequisite | Not needed. |

#### age

| Approach | Verdict |
| --- | --- |
| (a) In-process library | `filippo.io/age` (BSD-3-Clause, v1.4.0, 716 importers). Clean API: `age.Encrypt`, `age.Decrypt`, `GenerateHybridIdentity`, `ParseHybridIdentity`. Post-quantum keys supported. ~2-5 MB. **Recommend: in-process library.** |
| (b-d) | Not needed. |

#### helm

| Approach | Verdict |
| --- | --- |
| (a) In-process library | `helm.sh/helm/v3/pkg/action` exists (Apache-2.0). **Measured: 38 MB** for a minimal binary importing `helm.sh/helm/v3/pkg/action` (CGO_ENABLED=0). It is pure Go — the claim that it "requires CGO" is incorrect. Provides `Pull`, `Template`, `Install`, `Upgrade`, `Lint`, etc. **Error handling:** `action.Install` returns `helm.ErrReleaseExists` (release already installed), `helm.ErrCapabilitiesNotSupported`, `*helm.PushError` for registry errors, `*helm.ChartTypeError` for dependency resolution failures. Shell-out loses structured Helm chart dependency errors and returns only exit code 1. The justfiles only use `helm pull` and `helm template`, both supported by the action package. |
| (b) Bundled binary | Possible (GitHub releases), but (a) is simpler if size is acceptable. |
| (c) Auto-download | Possible (GitHub releases), but (a) is cleaner. |
| (d) External prerequisite | Fallback if size is a concern. |

#### jq / yq

| Approach | Verdict |
| --- | --- |
| (a) In-process library | `github.com/itchyny/gojq` (Apache-2.0) is a pure-Go jq implementation. `github.com/mikefarah/yq/v4` (MIT) is also pure-Go. Both ~3 MB each. **Error handling:** `gojq.Query` returns `*gojq.Error` for malformed queries with line/column position; `yq` returns typed YAML/JSON parse errors (`*yaml.SyntaxError`, `*json.SyntaxError`). Shell-out loses structured parse errors (only exit code + raw text). **Recommend: in-process library** if JSON/YAML manipulation is needed in the CLI. |
| (b-d) | Not needed. |

#### gh

| Approach | Verdict |
| --- | --- |
| (a) In-process library | `github.com/cli/cli/v2/pkg/cmd/repo/edit` — partial API available but no full CLI parity. |
| (c) Auto-download | **Recommended.** Use `cli/cli` GitHub releases. Pin version, verify checksum, cache in `~/.cache/homelab/bin/gh-<version>`. |
| (d) External prerequisite | Fallback only. |

#### docker

| Approach | Verdict |
| --- | --- |
| (a) In-process library | `github.com/docker/docker/client` (Apache-2.0). Full Docker API client. Requires Docker daemon socket. |
| (d) External prerequisite | **Required.** Docker is a system dependency regardless. The CLI cannot bundle or eliminate it. |

#### python3, curl

| Approach | Verdict |
| --- | --- |
| (d) External prerequisite | **Required.** python3 used in mailpit-otp; curl is a universal HTTP client. Neither can be eliminated. |

### Recommended design

| Tool | Approach | Reason |
| --- | --- | --- |
| **k3d** | (a) In-process SDK | SDK gives typed errors (`ErrDockerNotAvailable`, `ErrClusterNotFound`, `ErrPortConflict`) vs CLI exit code 1 + stderr text — impossible to distinguish programmatically. 1331 deps justified by error handling quality. Docker still required. |
| **kubectl** | (a) In-process client-go | `apierrors.IsNotFound/IsConflict/IsResourceExpired`, typed `watch.Result` with `metav1.StatusReason`, structured field-level errors via `StatusCause`. Shell-out `kubectl wait` returns 1 for timeout with no structured reason. |
| **OpenTofu** | (c) Auto-download | No stable Go SDK; `tofudl` handles download + checksum. Drive via `terraform-exec` which returns `*tfexec.ExitError` with captured stdout/stderr/exit code — better than shell-out for plan diff parsing. |
| **argocd** | (a) In-process SDK | gRPC `codes.NotFound/Unavailable/PermissionDenied` mapped to Go errors; `ApplicationHealth`/`ApplicationSyncStatus` structs for typed health/sync state vs parsing CLI text. Login via port-forward + admin token from K8s secret (client-go). |
| **sops** | (a) In-process library | Stable `decrypt` sub-package, ~5-10 MB, typed `SettingsError`/`EncryptionKeyError`. |
| **age** | (a) In-process library | Clean API, BSD-3-Clause, ~2-5 MB, typed `*age.Error`. |
| **helm** | (a) In-process library | Pure Go, measured 38 MB (not 100-200 MB, no CGO required). Typed `helm.ErrReleaseExists`, `helm.ErrCapabilitiesNotSupported`, `*helm.ChartTypeError`. |
| **jq/gojq** | (a) In-process library | Pure-Go jq, ~3 MB. `*gojq.Error` with line/column position for malformed queries. |
| **yq** | (a) In-process library | Pure-Go YAML processor, ~3 MB. Typed `*yaml.SyntaxError`/`*json.SyntaxError`. |
| **gh** | (c) Auto-download | Partial Go API (`go-github` for REST, not CLI ops). Auto-download via GitHub releases. |
| **docker** | (d) External | System dependency; cannot be eliminated. |
| **python3, curl** | (d) External | System dependencies. |

### `homelab tools` subsystem

Proposed commands for tool management:

```bash
homelab tools list          # Show installed tools and versions
homelab tools ensure        # Download/verify all needed tools
homelab tools path <tool>   # Print path to a managed tool binary
homelab tools prune         # Remove cached binaries older than 2 versions
homelab tools offline       # Build with embedded binaries (fat binary)
```

- **Version pins**: Single file `docs/decisions/tools-pins.md` (or `cmd/homelab/tools/pins.go`) managed by Renovate. Contains pinned versions for **auto-download tools only** (tofu, gh). Embedded SDK tools (k3d, client-go, argocd, sops, age, helm, gojq, yq) are Go dependencies, not binaries.
- **Offline mode**: Build variant with `go:embed` for all tools. Use build tags: `//go:build offline`. Produces a fat binary (~500-700 MB with all embedded binaries). Useful for air-gapped environments.
- **Cache directory**: `~/.cache/homelab/bin/<tool>-<version>` — shared across projects, cleaned by `homelab tools prune`.

### Binary size comparison

| Variant | Components | Estimated size |
| --- | --- | --- |
| **Slim** (SDKs for k3d/client-go/argocd, libraries for sops/age/gojq/yq/helm, auto-download for tofu/gh) | Go stdlib + Cobra + k3d-io/k3d/v5/pkg/client + k8s.io/client-go + argoproj/argo-cd/v3/pkg/apiclient + sops + age + gojq + yq + helm.sh/helm/v3/pkg/action | ~160 MB |
| **Fat** (offline build with all binaries embedded) | Slim + k3d + kubectl + tofu + argocd + gh embedded | ~500-700 MB |
| **Minimal** (all external, no embedded libs) | Go stdlib + Cobra only | ~30 MB |

### Cross-compile concerns

- **Pure Go libraries** (sops, age, gojq, yq, helm.sh/helm/v3/pkg/action, k3d-io/k3d/v5/pkg/client, k8s.io/client-go, argoproj/argo-cd/v3/pkg/apiclient): `CGO_ENABLED=0` works. Statically linked, portable.
- **CGO requirement**: None for the slim variant. All embedded libraries and SDKs are pure Go.
- **Docker dependency**: k3d still requires Docker daemon regardless. The CLI cannot eliminate this requirement.
- **Static linking**: With `CGO_ENABLED=0`, the slim binary is statically linked and portable across Linux/macOS.

## Error handling design

### Common error type

All tool errors flow through a single `ToolError` type that captures:

| Field | Type | Example |
| --- | --- | --- |
| `Tool` | `string` | `"k3d"`, `"kubectl"`, `"tofu"`, `"argocd"` |
| `Operation` | `string` | `"cluster.create"`, `"app.wait"`, `"plan"`, `"login"` |
| `Cause` | `error` | Wrapped SDK error or `*exec.ExitError` |
| `Hint` | `string` | User-facing guidance (e.g. "Check that Docker is running", "Run `homelab tools ensure k3d`") |

```go
type ToolError struct {
    Tool      string
    Operation string
    Cause     error      // wrapped SDK error or *exec.ExitError
    Hint      string     // user-facing guidance
}

func (e *ToolError) Error() string {
    return fmt.Sprintf("%s %s: %s", e.Tool, e.Operation, e.Cause)
}

func (e *ToolError) Unwrap() error { return e.Cause }
```

### SDK error wrapping

- **k3d SDK**: `*k3d/types.RuntimeError` wrapped with `fmt.Errorf("k3d cluster.create: %w", err)`. `Hint` set based on error type: `"Docker daemon not reachable"` for `ErrDockerNotAvailable`, `"Cluster 'homelab-sandbox' does not exist"` for `ErrClusterNotFound`.
- **client-go**: `apierrors.IsNotFound(err)` → `Hint: "Resource not found — check namespace and resource name"`. `apierrors.IsConflict(err)` → `Hint: "Resource was modified by another process — retry after resolving conflicts"`. Watch errors → `Hint` with specific condition (e.g. `"Application 'platform-pocket-id' health check timed out"`).
- **argocd SDK**: gRPC `codes` mapped via `grpcstatus.Code(err)`. `NotFound` → `Hint: "Argo CD application not found"`. `Unavailable` → `Hint: "Argo CD API server unreachable — check port-forward or service status"`. `PermissionDenied` → `Hint: "Authentication failed — verify admin token"`.
- **terraform-exec**: `*tfexec.ExitError` wrapped with `fmt.Errorf("tofu %s: exit code %d", e.Operation, e.ExitCode)`. Stderr captured in `e.Stderr` for structured diagnostics. `Hint` set based on stderr patterns (e.g. `"Provider registry.terraform.io/hashicorp/kubernetes not available"`).

### CLI fallback error mapping

When a tool falls back to shell-out (gh, tofu auto-download), stderr is mapped into the common type:

```go
func mapCLIErr(tool string, exitErr *exec.ExitError) *ToolError {
    stderr := string(exitErr.Stderr)
    hint := ""
    switch tool {
    case "gh":
        if strings.Contains(stderr, "HTTP 401") {
            hint = "Authentication failed — run `homelab tools ensure gh` and re-login"
        }
    case "tofu":
        if strings.Contains(stderr, "no value requested") {
            hint = "No changes to apply — run `homelab plan` to verify"
        }
    }
    return &ToolError{
        Tool:      tool,
        Operation: "cli",
        Cause:     exitErr,
        Hint:      hint,
    }
}
```

### Exit codes for CLI fallbacks

| Tool | Exit code | Meaning | `Hint` |
| --- | --- | --- | --- |
| **gh** | 1 | HTTP error / auth failure | "Run `gh auth login`" |
| **tofu** (via terraform-exec) | non-zero | Provider/plan/apply error | Parsed from stderr |
| **kubectl** (if shell-out fallback) | 1 | Resource not found / conflict | "Check resource name/namespace" |
| **argocd** (if shell-out fallback) | 1 | App not found / health check fail | "Check app name/namespace" |

### Login/TLS for argocd SDK

The Go client requires TLS/mTLS for the Argo CD API. Bootstrap flow handles this via:

1. **Port-forward**: Use client-go `portforward.PortForward` to forward local port to Argo CD API server Service (`argocd-server` in `argocd` namespace). No TLS cert setup needed — connects to `localhost` via `http`.
2. **Admin token**: Read from Kubernetes secret `argocd-secret` key `admin.password` via client-go `corev1.SecretLister`. Token passed as Bearer auth to the port-forwarded endpoint.
3. **No OIDC**: OIDC login (`argocd login`) remains CLI-only. The bootstrap flow uses admin token from TF output (written to K8s secret during Argo CD install).

## Findings (checked 2026-12-08)

| Item | Finding | Source |
| --- | --- | --- |
| k3d Go SDK | `github.com/k3d-io/k3d/v5/pkg/client` exists (MIT). Has `ClusterCreate`, `ClusterDelete`, `ClusterGet`, `ClusterList`, `ClusterStart`, `ClusterStop`, `ClusterEditChangesetSimple`, `KubeconfigWrite`, etc. 1331 transitive deps. Requires Docker daemon. Not recommended for embedding due to dependency weight; use auto-download instead. | k3d-io/k3d pkg/client |
| terraform-exec + tofu | `terraform-exec` works with `tofu` via `TerraformBinary` override | hashicorp/terraform-exec docs |
| OpenTofu Go SDK | `opentofu/opentofu` internal packages are not stable for embedding (ADR-045 draft). Use `terraform-exec` + auto-download. | ADR-045 draft PR #162 |
| OpenTofu auto-download | `github.com/opentofu/tofudl` provides Go library for downloading pinned tofu binaries with checksum verification. Minimal deps. | opentofu/tofudl |
| argocd Go client | `argoproj/argo-cd` has a `appclientset` but `argocd login`/`app wait` are CLI-only ops | argocd API docs |
| sops CLI | `sops --decrypt` is the standard interface; `github.com/getsops/sops/v3/decrypt` sub-package is stable for embedding | Mozilla/sops docs |
| 1Password CLI | `op` CLI for `OP_SERVICE_ACCOUNT_TOKEN` path; no Go SDK needed | 1Password developer docs |
| kubectl Go client | `kubernetes/client-go` exists (pure Go, measured 32 MB) but overkill for `get`/`wait`/`apply` one-liners | kubernetes/client-go |
| helm.sh/helm/v3/pkg/action | Pure Go, measured **38 MB** (CGO_ENABLED=0). Supports `Pull` and `Template`. Does NOT require CGO. | local build measurement |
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

6. **Single-binary distribution: which variant?**
   - A: **Slim binary + auto-download (recommended).** Embedded SDKs: k3d, client-go, argocd. Embedded libs: sops, age, gojq, yq, helm (~160 MB). Auto-download: tofu, gh via `homelab tools ensure`. First use downloads tools on demand. No CGO needed.
   - B: **Fat binary with `go:embed`.** All tools embedded per GOOS/GOARCH (~500-700 MB). Useful for air-gapped environments. Build tag: `//go:build offline`.
   - C: **Hybrid: embedded libs + embedded k3d/kubectl/tofu, auto-download argocd/gh.** (~200-300 MB). Best compromise if air-gap is a concern but full fat binary is too large.
   - Something else: <owner's answer>
   - **Decided (2026-12-08): A, with one guiding principle — error handling is the main criterion. Where a Go SDK gives clearly better error handling than shelling out to a CLI, use the SDK (even if it costs binary size or dependencies).**
