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

1. **Cluster selection (owner requirement 1):** If no kubeconfig path, kube context or cluster name is passed explicitly, create a local k3d cluster (`homelab-sandbox`) and use it. If a kubeconfig path, context or cluster name is passed, use that cluster and never create one.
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
| `k3d-io/k3d/v5/pkg/client` | Create/delete clusters programmatically | **Exists** (MIT). Has ClusterCreate, ClusterDelete, ClusterGet, ClusterList, etc. 1331 transitive deps. **Live evidence (2026-12-08):** SDK returns `*errors.errorString` ("No nodes found for given cluster") and `*fmt.wrapError` — few typed errors (`ClusterGetNoNodesFoundError`, `ErrLBConfig*`, `ErrNodeAddPortsExists`, runtime sentinels), no "already exists" sentinel. Build conflict: moby/moby vs docker/docker client. **Not recommended for embedding** due to dependency weight, build conflicts, and lack of typed cluster-level errors. CLI gives clearly better, distinguishable errors. |
| `go-cluh/k3d` or forks | k3d API bindings | Unmaintained / no reliable option |
| `hashicorp/terraform-exec` or `opentofu/opentofu` Go SDK | Run tofu programmatically | `terraform-exec` works with tofu via path override; tofu SDK is not stable for embedding. Typed errors: `*tfexec.ErrNoSuitableBinary`, `*tfexec.ErrVersionMismatch`, `*tfexec.ErrManualEnvVar` (NOT `tfexec.ErrInvalidOutput`). Non-zero exits: `*exec.ExitError`. |
| `kubernetes-client-go` | kubectl operations (get/wait/apply via client-go, typed apierrors) | **Decided 2026-12-08 by owner: EMBED.** Pure Go, measured 77 MB (CGO_ENABLED=0, -ldflags="-s -w", Go 1.26.5, linux/amd64), including client-go. **Watch:** `k8s.io/client-go/tools/watch` — `Until`, `UntilWithSync`, `NewRetryWatcher` (NO `watch.WithTimeout`). **Errors:** `k8s.io/apimachinery/pkg/api/errors` — `IsNotFound`, `IsConflict`, `IsAlreadyExists`. |
| `github.com/getsops/sops/v3/decrypt` | sops decryption | Stable, ~5-10 MB. **Error handling:** No typed error types; returns wrapped `fmt.Errorf` (e.g. MAC mismatch). **Recommended for embedding** |
| `filippo.io/age` | age encryption/decryption | Clean API, BSD-3-Clause, ~2-5 MB. **Errors:** `age.ErrIncorrectIdentity` (sentinel), `*age.NoIdentityMatchError` (from `Decrypt`; use `errors.As`). No `age.ParseCipher` or `*age.Error`. **Recommended for embedding** |
| `helm.sh/helm/v3/pkg/action` | helm operations (Pull, Template, etc.) | Pure Go, measured 38 MB (no CGO). Supports `Pull`/`Template`. **Errors:** `helm.sh/helm/v3/pkg/storage/driver.ErrReleaseExists`, `ErrReleaseNotFound`. No `helm.ErrCapabilitiesNotSupported`, `*helm.PushError`, or `*helm.ChartTypeError`. **Recommended for embedding** |

| Pros | Cons |
| --- | --- |
| Type-safe; no YAML parsing | More dependencies, larger binary (helm alone: 38 MB) |
| Better testability with mocks | k3d SDK has 1331 deps — not worth embedding; use auto-download |
| Cleaner error handling | `terraform-exec` / tofu embedding has compatibility risks |

### 3. Hybrid (recommended)

- **k3d**: shell-out via `os/exec`. SDK exists (`k3d-io/k3d/v5/pkg/client`) but has 1331 transitive deps; few typed errors (`ClusterGetNoNodesFoundError`, `ErrLBConfig*`, `ErrNodeAddPortsExists`, runtime sentinels), no "already exists" sentinel. Docker-daemon-down from `docker/docker/client.IsErrConnectionFailed`. **Honest assessment:** The SDK does **not** provide clearly better error handling than the CLI for cluster-level operations. Auto-download is simpler.
- **OpenTofu**: `hashicorp/terraform-exec` (path override to `tofu`) for init/plan/apply/destroy. Auto-download via `tofudl`. `terraform-exec` typed errors: `*tfexec.ErrNoSuitableBinary`, `*tfexec.ErrVersionMismatch`, `*tfexec.ErrManualEnvVar`.
- **kubectl**: **EMBED client-go** (typed `apierrors.IsNotFound()`, `apierrors.IsAlreadyExists()`). Auto-download list: k3d, tofu, argocd, gh.
- **argocd**: shell-out for `login`, `app wait` (CLI patterns). Auto-download from GitHub releases. Go client has `WatchApplicationWithRetry` (channel-based) and `SessionService.Create` for login. **Login:** `SessionService.Create(ctx, &SessionCreateRequest{Username, Password}) → SessionResponse{Token}` returns JWT. `admin.password` in `argocd-secret` is a bcrypt hash, not a token. Bootstrap does not need OIDC. HTTP via port-forward is fine (`terraform/argocd.tf` uses `--insecure`).
- **sops**: in-process library (`github.com/getsops/sops/v3/decrypt`). No typed errors; wrapped `fmt.Errorf`.
- **age**: in-process library (`filippo.io/age`). Errors: `age.ErrIncorrectIdentity`, `*age.NoIdentityMatchError`.
- **helm**: in-process library (`helm.sh/helm/v3/pkg/action`). Pure Go, 38 MB. Errors: `driver.ErrReleaseExists`, `ErrReleaseNotFound`.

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


## Live verification (omarchy host via devbox, 2026-12-08)

All experiments ran on the omarchy host via devbox on a throwaway k3d cluster (`adr046-exp2`). Go 1.26.5, k3d 5.9.0, kubectl 1.33.3.

### 1. Binary size (measured, not estimated)

| Variant | Components | Measured size | Dep count | Notes |
| --- | --- | --- | --- | --- |
| (a) Slim libs only | sops + age + gojq + yq + helm + cobra | **77 MB** | 549 | `CGO_ENABLED=0 go build -ldflags="-s -w"` |
| (b) + k8s.io/client-go | (a) + client-go kubernetes + clientcmd | **77 MB** | 549 | No increase — client-go already a transitive dep of helm |
| (c) + k3d SDK v5.9.0 | (b) + k3d client + runtimes/docker | **BUILD FAILED** | — | moby/moby vs docker/docker client conflict (see below) |
| (d) + argo-cd SDK v3.6.4 | (b) + argo-cd apiclient + session | **105 MB** | partial | Built but `go list -m all` fails: k8s.io/* modules at v0.0.0 |

**Build conflicts found:**

- **k3d SDK v5.9.0**: `github.com/moby/moby/api/types/container` vs `github.com/docker/docker/api/types/container` — `DeviceRequest` type mismatch. `github.com/moby/moby/client.APIClient` vs `github.com/docker/docker/client.APIClient` — `BuildCachePrune` method signature mismatch. Not fixable with a simple `replace` directive. **k3d SDK cannot be embedded without vendoring or patching.**
- **argo-cd SDK v3.6.4**: Depends on `k8s.io/kubernetes` which transitively requires `k8s.io/kubelet@v0.0.0` and 15+ other `k8s.io/*` modules at `v0.0.0`. `go mod tidy` fails with `unknown revision v0.0.0`. Requires `replace` for each, and even then `go list -m all` reports 0 modules (all unresolved). **argo-cd SDK is not embeddable without significant dependency surgery.**

### 2. k3d SDK vs CLI error handling

| Scenario | SDK error (`%v`) | SDK error type (`%T`) | Typed sentinel match? | CLI exit code | CLI stderr (truncated) |
| --- | --- | --- | --- | --- | --- |
| Cluster not found (get) | `No nodes found for given cluster` | `*errors.errorString` | None | 1 | `FATA No nodes found for given cluster` |
| Cluster not found (delete) | `failed to get cluster: No nodes found for given cluster` | `*fmt.wrapError` | None | — | — |
| Cluster already exists | `FATA Failed to create cluster 'X' because a cluster with that name already exists` | — | — | 1 | `FATA Failed to create cluster 'X' because a cluster with that name already exists` |
| Port already in use | not tested | — | — | 1 | `FATA port 6443 is already in use` |
| Docker unreachable | not tested | — | — | 1 | `FATA Failed to create cluster node... dial unix /var/run/nonexistent-docker.sock: connect: connection refused` |

**Verdict:** SDK error types are `*errors.errorString` and `*fmt.wrapError` — **no typed sentinels for cluster-level operations**. Few typed errors exist (`ClusterGetNoNodesFoundError`, `ErrLBConfig*`, `ErrNodeAddPortsExists`, runtime sentinels), but no "already exists" sentinel. SDK `ClusterGet` panics when called with nil runtime (test-harness bug, not k3d behaviour). **CLI gives clearly better, more distinguishable errors.**

### 3. client-go vs kubectl error handling

| Scenario | client-go error (`%v`) | client-go type (`%T`) | `apierrors.Is*` match? | kubectl exit | kubectl stderr (truncated) |
| --- | --- | --- | --- | --- | --- |
| Get missing resource | `pods "nonexistent-pod" not found` | `*errors.StatusError` | `IsNotFound: true` ✓ | 1 | `Error from server (NotFound): pods "nonexistent-pod" not found` |
| Create duplicate | `configmaps "adr046-dup-test" already exists` | `*errors.StatusError` | `IsAlreadyExists: true` ✓ | 1 | `error: failed to create configmap: configmaps "adr046-dup-test" already exists` |
| Watch timeout | not tested | — | N/A | — | — |
| Wait timeout (kubectl) | — | — | — | 1 (NotFound) / 0 (delete) | `Error from server (NotFound): pods "nonexistent-pod" not found` |

**Verdict:** client-go gives **typed `*errors.StatusError`** with `apierrors.IsNotFound()` and `apierrors.IsAlreadyExists()` working correctly. kubectl gives exit code 1 for both. **client-go SDK gives better error handling for Kubernetes resource operations.**

### 4. terraform-exec + tofu

Skipped — requires tofu installation. The ADR's existing assessment of `terraform-exec` typed errors (`*tfexec.ErrNoSuitableBinary`, `*tfexec.ErrVersionMismatch`, `*tfexec.ErrManualEnvVar`) stands.

### 5. Argo CD

Skipped — Argo CD install on k3d would take >10 min. The ADR's existing assessment of the Go client (`WatchApplicationWithRetry` channel-based, `SessionService.Create` for login) stands.

### Results summary

| Tool | SDK justified? | Live evidence |
| --- | --- | --- |
| **k3d** | **No** | CLI gives better, distinguishable errors. SDK has few typed errors (`ClusterGetNoNodesFoundError`, `ErrLBConfig*`, `ErrNodeAddPortsExists`, runtime sentinels), no "already exists" sentinel. Build conflict with docker SDK. |
| **kubectl/client-go** | **Yes** | `*errors.StatusError` with `apierrors.IsNotFound()` and `apierrors.IsAlreadyExists()` working. Worth the dependency cost for bootstrap error handling. |
| **argocd** | **No** | Not embeddable without `k8s.io/*` v0.0.0 dependency surgery. Shell-out recommended. |
| **sops** | **Yes** | Stable `decrypt` sub-package, no typed errors (wrapped `fmt.Errorf`). |
| **age** | **Yes** | Clean API, BSD-3-Clause. Errors: `age.ErrIncorrectIdentity`, `*age.NoIdentityMatchError`. |
| **helm** | **Yes** | Pure Go, measured 38 MB (no CGO required). Errors: `driver.ErrReleaseExists`, `ErrReleaseNotFound`. |

### Sandbox

- Sandbox: homelab-sandbox-101
- k3d cluster: adr046-exp2 (k3s v1.32.5)
- Go: 1.26.5 (devbox)
- k3d: 5.9.0 (devbox)
- kubectl: 1.33.3 (devbox)
## Decision

### 1. CLI name: `homelab`

Use `homelab` as the binary name and module path (`github.com/vymarkov/k8s-homelab/cmd/homelab`). Installable via `go install` or `devbox run`.

### 2. Architecture: managed-tool distribution (auto-download + embedded libraries)

Guiding principle (decided 2026-12-08): **error handling is the main criterion.** Where a Go SDK gives clearly better error handling than shelling out to a CLI, use the SDK (even if it costs binary size or dependencies).

Live verification (2026-12-08, homelab-sandbox-101, k3d cluster adr046-exp2) confirmed:

- **k3d**: **auto-download** pinned binary to `~/.cache/homelab/bin/k3d-<version>`, shell-out via `os/exec`. SDK exists (`k3d-io/k3d/v5/pkg/client`) but **cannot be embedded** — moby/moby vs docker/docker client build conflict. **Live evidence:** SDK returns `*errors.errorString` ("No nodes found for given cluster") and `*fmt.wrapError` — few typed errors (`ClusterGetNoNodesFoundError`, `ErrLBConfig*`, `ErrNodeAddPortsExists`, runtime sentinels), no "already exists" sentinel. CLI gives exit code 1 with distinguishable stderr text. **Not recommended for embedding.**
- **OpenTofu**: auto-download via `github.com/opentofu/tofudl` (checksum verified), drive via `terraform-exec` with `SetTerraformBinary(path)`. `terraform-exec` typed errors: `*tfexec.ErrNoSuitableBinary`, `*tfexec.ErrVersionMismatch`, `*tfexec.ErrManualEnvVar` (NOT `tfexec.ErrInvalidOutput` — that type does not exist). Non-zero exits return `*exec.ExitError` (from `os/exec`) with stderr included in the error text.
- **kubectl**: **EMBED client-go** (Decided 2026-12-08 by owner). Typed `apierrors.IsNotFound(err)` and `apierrors.IsAlreadyExists(err)` working correctly on real k3d cluster. client-go watch uses `Until`/`UntilWithSync`/`NewRetryWatcher` (no `watch.WithTimeout`). Measured 77 MB (CGO_ENABLED=0, -ldflags="-s -w", Go 1.26.5, linux/amd64), including client-go.
- **argocd**: **auto-download** from GitHub releases, shell-out for `login`/`app wait`. Go client has `apiclient.Client.WatchApplicationWithRetry(ctx, appName, revision) chan *v1alpha1.ApplicationWatchEvent` (returns a channel, NOT `watch.WithRetry`). gRPC status via `google.golang.org/grpc/status`. **Login flow:** `SessionService.Create(ctx, &SessionCreateRequest{Username: "...", Password: "..."}) → SessionResponse{Token: "..."}` returns JWT token. **Critical:** The `admin.password` key in `argocd-secret` Secret holds a **bcrypt hash**, not a usable token — it cannot be used as a Bearer token. The correct flow: plaintext admin password (from Terraform output `argocd_admin_password` in `terraform/argocd.tf`, or `argocd-initial-admin-secret` if used) → `SessionService.Create` → JWT token → use as auth. **Note:** Bootstrap does not need OIDC. HTTP via client-go port-forward is fine because `terraform/argocd.tf` runs argocd-server with `--insecure` (line 262). **Not embeddable:** live test showed `k8s.io/*` modules at v0.0.0 dependency conflict.
- **sops**: in-process library (`github.com/getsops/sops/v3/decrypt`). No typed error types like `*sops.SettingsError` or `crypto.EncryptionKeyError` — returns wrapped `fmt.Errorf` (e.g. MAC mismatch on decryption failure).
- **age**: in-process library (`filippo.io/age`). Errors: `age.ErrIncorrectIdentity` (sentinel, used when identity doesn't match a recipient block), `*age.NoIdentityMatchError` (returned by `Decrypt` when none of the supplied identities match; check with `errors.As(err, new(*age.NoIdentityMatchError))`). No `age.ParseCipher` or `*age.Error`.
- **helm**: in-process library (`helm.sh/helm/v3/pkg/action`). Pure Go, measured 38 MB (no CGO). **Error types:** `helm.sh/helm/v3/pkg/storage/driver.ErrReleaseExists`, `ErrReleaseNotFound` (in `driver` package). No `helm.ErrCapabilitiesNotSupported`, `*helm.PushError`, or `*helm.ChartTypeError`.
- **gojq/yq**: in-process libraries for JSON/YAML manipulation (~3 MB each). gojq errors: `ValueError` interface (not a named exported type); yq: no named exported error types (returns wrapped `fmt.Errorf` or standard library errors).
- **gh**: auto-download from GitHub releases. Partial Go API (`go-github` for REST, not CLI ops).

**Rationale:** Users install ONLY the `homelab` binary (plus Docker). All other tools are auto-managed: downloaded on first use, cached, version-pinned, and cleaned by `homelab tools prune`. Embedded pure-Go libraries (sops, age, helm, gojq, yq, client-go) keep the slim binary at **77 MB** (measured: `CGO_ENABLED=0 go build -ldflags="-s -w"` on Linux amd64, Go 1.26.5).

### 3. Framework: Cobra

Cobra for command structure, persistent flags, and auto-generated `--help`/`--version`/`--completion`. Subcommands: `up`, `provision`, `down`, `plan`, `dr`, `status`.

### 4. Cluster selection logic (owner requirement 1)

```
If --kubeconfig is set OR --context is set OR --cluster is set:
    Use the specified target; error if it doesn't exist.
    Never create a k3d cluster.
Else:
    Check if k3d cluster "homelab-sandbox" exists.
    If yes: use it.
    If no: create it (same options as just k3d-up).
```

"Set" means the user passed the flag (Cobra `flags.Changed`) or set `KUBECONFIG`/`K3D_KUBECONFIG` to a file that exists. The built-in default `<repo>/kubeconfig` alone does not suppress cluster creation; otherwise `homelab up` on a fresh checkout could never create a cluster.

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

### 7. Configuration and logging

**Configuration precedence:** flags → environment → repository defaults. This matches the current justfile, which reads `K3D_KUBECONFIG` and `K3D_CLUSTER_NAME` with defaults (`examples/justfile.common` line 6; `examples/complete/justfile` line 31).

| Source | Examples |
| --- | --- |
| Flag | `--kubeconfig`, `--context`, `--cluster`, `--env`, `--tf-dir` |
| Environment | `K3D_KUBECONFIG`, `K3D_CLUSTER_NAME` (existing names, kept for parity) |
| Default | `<repo>/kubeconfig`, cluster `homelab-sandbox` |

- **No config file in v1.** Flags plus the two existing environment variables cover every value `just provision` uses. A `.homelab.yaml` would be a second source of truth next to `.env`, `devbox.json` and the justfile; add it only when a real need appears.
- **`--env` becomes an explicit `-var=env=...`** on `plan`/`apply`, not `TF_CLI_ARGS`. The justfile sets `TF_CLI_ARGS` and then has to clear it for `state list` and `output`, because those commands reject `-var` (`examples/justfile.common` lines 31–39, 84–85). Passing the variable only where it belongs removes that trap.
- **Logging:** `log/slog` from the standard library. Human-readable text on a TTY, `--log-format=json` for CI. `--verbose` sets debug level and echoes full command output; `--quiet` shows errors only. `--log-file` appends for post-mortem when the terminal is gone.
- **Redaction:** the logger and `--dry-run` never print values of `--password`, `--token`, `SOPS_AGE_KEY`, `OP_SERVICE_ACCOUNT_TOKEN` or secret `TF_VAR_*` values. `argocd login` is logged as `argocd login <host> --username admin --password <redacted>`. Decrypted secrets stay in memory and are never written to logs or temporary files.

### 8. Resume after failure and concurrency

**Resume is state-driven, not checkpoint-driven.** `just provision` is already re-runnable: every branch checks `tofu state list` for a specific address or asks Argo CD for health, then continues from the furthest completed stage (`examples/justfile.common` lines 31–116). `homelab provision` keeps exactly that logic, so after any failure the operator re-runs the same command. A separate `--resume` flag and a checkpoint file would duplicate state Terraform already owns and could disagree with it.

| Failure point | Re-run behavior |
| --- | --- |
| Secrets, kubeconfig or Docker preflight | Fails before any apply; fix and re-run. |
| `k3d cluster create` interrupted | `k3d cluster get` decides reuse or create; a half-created cluster is reported with `homelab down` as the recovery path. |
| `tofu init` or provider download | Re-runs; init is idempotent. |
| Any staged `tofu apply` | State records what was created; the next run skips completed gates and re-plans the rest. |
| Argo CD or MagicDNS wait timeout | The cluster stays up; re-run continues at the wait stage (the justfile prints "re-run just provision", `examples/justfile.common` line 102). |
| `destroy` interrupted | `tofu destroy` and `k3d cluster delete ... || true` are safe to repeat (`examples/complete/justfile` lines 76–81, 99–118). |

**Concurrency:**

- **One writer per state.** Terraform applies against a root module are serialized; two `tofu apply` runs against `examples/complete` must never overlap. The CLI takes an advisory lock file (`.homelab/apply.lock`) and exits with instructions if another run holds it.
- **Terraform's own parallelism stays at the default** (`-parallelism=10`); the CLI does not expose or change it in v1. Changing it alters provider rate-limit and k3d resource pressure behavior that the current justfile never exercises.
- **Read-only fan-out is allowed:** `homelab status` queries nodes, pods and Argo apps concurrently (bounded, for example `errgroup` with limit 4). First-run tool downloads run concurrently with the same bound, each checksum-verified before use.
- **DR stays sequential in v1:** the two k3d clusters share one Docker daemon, and the e2e flow depends on ordering (source → backup → recovery). Parallelism is a later optimization only if CI time demands it.

## CLI UX with example commands

### Core commands

```bash
# Bootstrap: create k3d cluster if needed, run staged tofu bootstrap
homelab up

# Bootstrap against an existing cluster
homelab up --kubeconfig ~/.kube/homelab-prod
homelab up --context homelab-prod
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
| `--context` | kubeconfig context to use | current context |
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
        cfg["Config:\n--kubeconfig, --context, --cluster, --env, --tf-dir"]
        orchestrator["Orchestrator:\nstaged bootstrap logic"]
        tools_sub["Tools subsystem:\nensure / list / path / prune"]
    end

    subgraph embedded [Embedded Go libraries]
        sops_lib["sops/decrypt\n(MPL-2.0)"]
        age_lib["age\n(BSD-3-Clause)"]
        helm_lib["helm/pkg/action\n(Apache-2.0)"]
        gojq_lib["gojq\n(Apache-2.0)"]
        yq_lib["yq\n(MIT)"]
        clientgo_lib["client-go\n(Apache-2.0)"]
    end

    subgraph managed [Auto-downloaded binaries]
        k3d_bin["k3d\n~/.cache/homelab/bin/"]
        tofu_bin["tofu\n~/.cache/homelab/bin/"]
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
    orchestrator --> argocd_bin
    orchestrator --> sops_lib
    orchestrator --> age_lib
    orchestrator --> helm_lib
    orchestrator --> clientgo_lib
    tools_sub --> k3d_bin
    tools_sub --> tofu_bin
    tools_sub --> argocd_bin
    tools_sub --> gh_bin

    k3d_bin --> k3d_cluster
    tofu_bin --> tofu_state
    tofu_bin --> kube
    clientgo_lib --> kube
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
  client-go/            # k8s operations (get/wait/apply via client-go, typed apierrors)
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
| Config parsing | Test flag/env/default precedence for `--kubeconfig`, `--context`, `--cluster`, `--env`, `--tf-dir`. |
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
| (a) In-process library | `github.com/k3d-io/k3d/v5/pkg/client` exists (MIT). Has `ClusterCreate`, `ClusterDelete`, `ClusterGet`, `ClusterList`, `ClusterStart`, `ClusterStop`, `ClusterEditChangesetSimple`, `KubeconfigWrite`, etc. **Live evidence (2026-12-08):** SDK returns `*errors.errorString` ("No nodes found for given cluster") and `*fmt.wrapError` — few typed errors (`ClusterGetNoNodesFoundError`, `ErrLBConfig*`, `ErrNodeAddPortsExists`, runtime sentinels), no "already exists" sentinel. `ClusterGet` panics when called with nil runtime (test-harness bug, not k3d behaviour). Build conflict: `github.com/moby/moby/api/types/container.DeviceRequest` vs `github.com/docker/docker/api/types/container.DeviceRequest` type mismatch; `APIClient.BuildCachePrune` signature mismatch. Not fixable with `replace` directive. **Honest conclusion:** The SDK does **not** provide clearly better error handling than the CLI for cluster-level operations. Plus: cannot be embedded without vendoring/patching. **Recommend: auto-download.** |
| (b) Bundled binary | Not feasible: k3d requires a running Docker daemon; the binary is tightly coupled to the host's Docker socket and networking. Bundling adds no value over external install. |
| (c) Auto-download | **Recommended.** Use `k3d-io/k3d` GitHub releases. Pin version, verify checksum, cache in `~/.cache/homelab/bin/k3d-<version>`. |
| (d) External prerequisite | Fallback only. |

#### kubectl

| Approach | Verdict |
| --- | --- |
| (a) In-process library | `k8s.io/client-go` is pure Go; **Decided 2026-12-08 by owner: EMBED.** Measured **77 MB** (CGO_ENABLED=0, -ldflags="-s -w", Go 1.26.5, linux/amd64), including client-go. **Live evidence:** `*errors.StatusError` with `apierrors.IsNotFound(err)` → `true` and `apierrors.IsAlreadyExists(err)` → `true` for real k3d cluster. **Watch:** no `watch.WithTimeout` — real watch functions in `k8s.io/client-go/tools/watch`: `Until`, `UntilWithSync`, `UntilWithoutRetry`, `NewRetryWatcher`. `metav1.StatusReason` maps to `metav1.StatusCause` for structured field-level errors. `kubectl apply` exit code 0 even when resources are unchanged. client-go provides typed errors for Kubernetes resource operations, justifying the dependency cost. |
| (b) Bundled binary | Not needed: (c) is simpler. |
| (c) Auto-download | Removed — client-go is now embedded per owner decision. |
| (d) External prerequisite | Fallback only. |

#### OpenTofu (tofu)

| Approach | Verdict |
| --- | --- |
| (a) In-process library | `opentofu/opentofu` internal packages are **not stable for embedding** (per ADR-045 draft). Not viable. |
| (b) Bundled binary | Possible but complex: must ship per-arch binaries, manage licenses (MPL-2.0). `terraform-exec` still needs a path to the binary. |
| (c) Auto-download | **Recommended.** Use `github.com/opentofu/tofudl` (Go library, minimal deps). Pin version, verify checksum, cache in `~/.cache/homelab/bin/tofu-<version>`. Drive via `terraform-exec` with `SetTerraformBinary(path)`. **Error handling:** `terraform-exec` typed errors are `*tfexec.ErrNoSuitableBinary`, `*tfexec.ErrVersionMismatch`, `*tfexec.ErrManualEnvVar` (NOT `tfexec.ErrInvalidOutput` — that type does not exist). Non-zero exits return `*exec.ExitError` (from `os/exec`) with stderr included in the error text. Structured output is obtained via JSON flags (e.g. `ShowPlanFile -json`). |
| (d) External prerequisite | Fallback only. |

#### argocd

| Approach | Verdict |
| --- | --- |
| (a) In-process library | `argoproj/argo-cd/v3/pkg/apiclient` exists (Apache-2.0, v3.6.4). Has gRPC client for ApplicationService, ClusterService, SessionService. **Live evidence:** `go mod tidy` fails with 15+ `k8s.io/*` modules at v0.0.0 (from `k8s.io/kubernetes` transitive dep). Even with `replace`, `go list -m all` reports 0 modules. **Not embeddable without dependency surgery.** gRPC status via `google.golang.org/grpc/status`. `v1.ApplicationHealth` struct (`Status` string, `Message` string) and `v1.ApplicationSyncStatus` struct (`SyncStatus` string, `Revision` string, `Revisions []string`) for typed health/sync state. **Login flow (CORRECTED):** `SessionService.Create(ctx, &SessionCreateRequest{Username: "...", Password: "..."}) → SessionResponse{Token: "..."}` returns JWT token. **Critical:** The `admin.password` key in `argocd-secret` Secret holds a **bcrypt hash**, not a usable token — it cannot be used as a Bearer token. The correct flow: plaintext admin password (from Terraform output `argocd_admin_password` in `terraform/argocd.tf`, or `argocd-initial-admin-secret` if used) → `SessionService.Create` → JWT token → use as auth. **Note:** Bootstrap does not need OIDC. HTTP via client-go port-forward is fine because `terraform/argocd.tf` runs argocd-server with `--insecure` (line 262). |
| (b) Bundled binary | Possible (GitHub releases), but (c) is simpler and uses the same infra. |
| (c) Auto-download | **Recommended.** Use `argoproj/argo-cd` GitHub releases. Pin version, verify checksum, cache in `~/.cache/homelab/bin/argocd-<version>`. |
| (d) External prerequisite | Fallback only. |

#### sops

| Approach | Verdict |
| --- | --- |
| (a) In-process library | `github.com/getsops/sops/v3/decrypt` is stable and designed for embedding. API: `decrypt.Data(file, cipher)` or `decrypt.File(file, cipher)`. License: MPL-2.0. **Error handling:** No typed error types like `*sops.SettingsError` or `crypto.EncryptionKeyError`. The decrypt package returns wrapped `fmt.Errorf` errors (e.g. MAC mismatch on decryption failure). Use `errors.Is(err, ...)` with standard Go error comparisons. **Recommend: in-process library.** ~5-10 MB binary impact. |
| (b) Bundled binary | Not needed — (a) is cleaner. |
| (c) Auto-download | Not needed. |
| (d) External prerequisite | Not needed. |

#### age

| Approach | Verdict |
| --- | --- |
| (a) In-process library | `filippo.io/age` (BSD-3-Clause, v1.4.0, 716 importers). Clean API: `age.Encrypt`, `age.Decrypt`, `GenerateHybridIdentity`, `ParseHybridIdentity`. Post-quantum keys supported. ~2-5 MB. **Error handling:** No `age.ParseCipher` or `*age.Error`. Real exported errors: `age.ErrIncorrectIdentity` (sentinel, used when identity doesn't match a recipient block), `*age.NoIdentityMatchError` (returned by `Decrypt` when none of the supplied identities match; use `errors.As(err, new(*age.NoIdentityMatchError))` to check). **Recommend: in-process library.** |
| (b-d) | Not needed. |

#### helm

| Approach | Verdict |
| --- | --- |
| (a) In-process library | `helm.sh/helm/v3/pkg/action` exists (Apache-2.0). **Measured: 38 MB** for a minimal binary importing `helm.sh/helm/v3/pkg/action` (CGO_ENABLED=0). It is pure Go — the claim that it "requires CGO" is incorrect. Provides `Pull`, `Template`, `Install`, `Upgrade`, `Lint`, etc. **Error handling:** No `helm.ErrCapabilitiesNotSupported`, `*helm.PushError`, or `*helm.ChartTypeError`. Real exported sentinels in `helm.sh/helm/v3/pkg/storage/driver`: `ErrReleaseExists` ("release: already exists"), `ErrReleaseNotFound` ("release: not found"). Use `errors.Is(err, driver.ErrReleaseExists)` / `errors.Is(err, driver.ErrReleaseNotFound)`. Other helm errors are wrapped `fmt.Errorf`. The justfiles only use `helm pull` and `helm template`, both supported by the action package. |
| (b) Bundled binary | Possible (GitHub releases), but (a) is simpler if size is acceptable. |
| (c) Auto-download | Possible (GitHub releases), but (a) is cleaner. |
| (d) External prerequisite | Fallback if size is a concern. |

#### jq / yq

| Approach | Verdict |
| --- | --- |
| (a) In-process library | `github.com/itchyny/gojq` (Apache-2.0) is a pure-Go jq implementation. `github.com/mikefarah/yq/v4` (MIT) is also pure-Go. Both ~3 MB each. **Error handling:** gojq errors are `ValueError` interface (not a named exported type). yq does not export named error types; errors are wrapped `fmt.Errorf` or standard library errors. Shell-out loses structured parse errors (only exit code + raw text). **Recommend: in-process library** if JSON/YAML manipulation is needed in the CLI. |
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
| **k3d** | (c) Auto-download | Few typed errors (`ClusterGetNoNodesFoundError`, `ErrLBConfig*`, `ErrNodeAddPortsExists`, runtime sentinels), no "already exists" sentinel. Build conflict: moby/moby vs docker/docker client. Live evidence confirms CLI gives better, distinguishable errors. |
| **kubectl** | **(a) Embed client-go** | **Decided 2026-12-08 by owner: EMBED.** client-go is pure Go with typed `*errors.StatusError` and `apierrors.IsNotFound()`/`IsAlreadyExists()`. Measured 77 MB (CGO_ENABLED=0, -ldflags="-s -w", Go 1.26.5, linux/amd64). |
| **OpenTofu** | (c) Auto-download | No stable Go SDK; `tofudl` handles download + checksum. Drive via `terraform-exec`. |
| **argocd** | (c) Auto-download | Not embeddable without `k8s.io/*` v0.0.0 dependency surgery. `WatchApplicationWithRetry` (channel-based) and `SessionService.Create` for login documented for reference. `admin.password` in `argocd-secret` is a bcrypt hash, not a token. |
| **sops** | (a) In-process library | Stable `decrypt` sub-package, no typed errors (wrapped `fmt.Errorf`), high-value for secrets workflow. |
| **age** | (a) In-process library | Clean API, BSD-3-Clause. Errors: `age.ErrIncorrectIdentity`, `*age.NoIdentityMatchError`. |
| **helm** | (a) In-process library | Pure Go, measured 38 MB (not 100-200 MB, no CGO required). Supports `Pull`/`Template`. Errors: `driver.ErrReleaseExists`, `ErrReleaseNotFound`. |
| **jq/gojq** | (a) In-process library | Pure-Go jq implementation, ~3 MB. Errors: `ValueError` interface (not a named type). |
| **yq** | (a) In-process library | Pure-Go YAML processor, ~3 MB. No named exported error types. |
| **gh** | (c) Auto-download | Partial Go API; auto-download via GitHub releases. |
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

- **Version pins**: Single file `docs/decisions/tools-pins.md` (or `cmd/homelab/tools/pins.go`) managed by Renovate. Contains pinned versions for **auto-download tools only** (tofu, gh, k3d, argocd). All SDKs (k3d, client-go, argocd) are Go dependencies, not binaries.
- **Offline mode**: Build variant with `go:embed` for all tools. Use build tags: `//go:build offline`. Produces a fat binary (~500-700 MB with all embedded binaries). Useful for air-gapped environments.
- **Cache directory**: `~/.cache/homelab/bin/<tool>-<version>` — shared across projects, cleaned by `homelab tools prune`.

### Binary size comparison

| Variant | Components | Measured size | Dep count | Notes |
| --- | --- | --- | --- | --- |
| **Slim** (auto-download for k3d/tofu/argocd/gh, libraries for sops/age/gojq/yq/helm/client-go) | Go stdlib + Cobra + sops + age + gojq + yq + helm.sh/helm/v3/pkg/action + k8s.io/client-go | **77 MB** | 549 | Measured: `CGO_ENABLED=0 go build -ldflags="-s -w"` on Linux amd64. |
| **+ client-go** | Slim (already included) | **77 MB** | 549 | client-go is already a transitive dep of helm. No increase. |
| **+ k3d SDK v5.9.0** | + k3d client + runtimes/docker | **BUILD FAILED** | — | moby/moby vs docker/docker client conflict. Not embeddable without vendoring/patching. |
| **+ argo-cd SDK v3.6.4** | + argo-cd apiclient + session | **105 MB** (partial) | unresolved | Built but `go list -m all` fails: 15+ `k8s.io/*` modules at v0.0.0. Not embeddable without dependency surgery. |
| **Fat** (offline build with all embeddable binaries) | Slim + k3d + kubectl + tofu + argocd + gh embedded | ~500-700 MB | — | k3d and argo-cd SDKs not embeddable; would need shell-out for those. |
| **Minimal** (all external, no embedded libs) | Go stdlib + Cobra only | **~3 MB** | — | Measured: `CGO_ENABLED=0 go build` of empty main = 1.8 MB; + Cobra = 3.1 MB. |

> **Note:** Slim size measured 2026-12-08 on Linux amd64 with Go 1.26.5. Actual size may vary slightly by platform.

### Cross-compile concerns

- **Pure Go libraries** (sops, age, gojq, yq, helm.sh/helm/v3/pkg/action): `CGO_ENABLED=0` works. Statically linked, portable.
- **CGO requirement**: None for the slim variant. All embedded libraries are pure Go.
- **Docker dependency**: k3d still requires Docker daemon regardless. The CLI cannot eliminate this requirement.
- **Static linking**: With `CGO_ENABLED=0`, the slim binary is statically linked and portable across Linux/macOS.

### Build and release

| Concern | Decision |
| --- | --- |
| Toolchain | `go.mod` pins the language version; `devbox.json` line 29 pins `go@1.24` for humans and CI. Bump both together. |
| Build | `CGO_ENABLED=0 go build -trimpath -ldflags="-s -w -X main.version=<tag>" ./cmd/homelab`. The slim variant (77 MB measured) is the default artifact. |
| Release trigger | The existing semantic-release workflow (`.github/workflows/release.yaml`, ADR-032) owns tags, `CHANGELOG.md` and the GitHub Release on `master`. Attach binaries from that release, or from a `workflow_run` follow-up, instead of adding a second versioning scheme. |
| Artifacts | `linux/amd64`, `linux/arm64`, `darwin/amd64`, `darwin/arm64` archives, `checksums.txt`, SBOM; GoReleaser config in `.goreleaser.yaml`. Sign checksums with cosign only if release signing is wanted; it is not required for v1. |
| Install paths | Release archive (primary), `go install github.com/vymarkov/k8s-homelab/cmd/homelab@<tag>`, and a `devbox.json` package entry in Phase 5. No Homebrew tap in v1. |
| Tool pins | The single pins file from the `homelab tools` subsystem holds k3d/tofu/argocd/gh versions; Renovate updates it. Keep entries aligned with `devbox.json` where the same tool is pinned there. |
| Fork safety | A new workflow must follow the repository rule: no hard-coded runner labels or owner names; `scripts/check-fork-safe-workflows.sh` enforces it. |
| Reproducibility | `-trimpath`, `CGO_ENABLED=0`, no build-time network access; embedded libraries come from `go.sum`. |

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

- **k3d SDK**: Most k3d client errors are plain wrapped `fmt.Errorf` (not typed sentinels). For the few runtime-level sentinels in `pkg/runtimes/errors` (`ErrRuntimeNetworkNotEmpty`, `ErrRuntimeVolumeNotExists`, etc.), use `errors.Is(err, runtimeErr.ErrRuntimeVolumeNotExists)`. Docker-daemon-down from `docker/docker/client.IsErrConnectionFailed`. `Hint` set based on error type: `"Docker daemon not reachable"` for connection failures, `"Cluster 'homelab-sandbox' does not exist"` for cluster-not-found errors.
- **client-go**: `apierrors.IsNotFound(err)` → `Hint: "Resource not found — check namespace and resource name"`. `apierrors.IsConflict(err)` → `Hint: "Resource was modified by another process — retry after resolving conflicts"`. Watch errors → `Hint` with specific condition (e.g. `"Application 'platform-pocket-id' health check timed out"`).
- **argocd SDK**: gRPC `codes` mapped via `grpcstatus.Code(err)`. `NotFound` → `Hint: "Argo CD application not found"`. `Unavailable` → `Hint: "Argo CD API server unreachable — check port-forward or service status"`. `PermissionDenied` → `Hint: "Authentication failed — verify admin token"`.
- **terraform-exec**: `*exec.ExitError` wrapped with `fmt.Errorf("tofu %s: exit code %d", e.Operation, e.ExitCode)`. Stderr captured in `e.Stderr` for structured diagnostics. `Hint` set based on stderr patterns (e.g. `"Provider registry.terraform.io/hashicorp/kubernetes not available"`).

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
| **argocd** (if shell-out fallback) | 1 | App not found / health check fail | "Check app name/namespace" |

### Login/TLS for argocd SDK

**CORRECTED:** The Go client `SessionService.Create` returns a JWT token. The `admin.password` key in `argocd-secret` Secret holds a **bcrypt hash**, not a usable token — it cannot be used as a Bearer token.

Bootstrap flow:
1. Get plaintext admin password from Terraform output `argocd_admin_password` in `terraform/argocd.tf` (or `argocd-initial-admin-secret` if used).
2. Use `SessionService.Create(ctx, &SessionCreateRequest{Username: "admin", Password: plaintext_password})` → `SessionResponse{Token: "..."}`.
3. Use returned JWT token as auth for subsequent API calls.
4. HTTP via client-go port-forward is fine because `terraform/argocd.tf` runs argocd-server with `--insecure` (line 262).
5. **No OIDC needed:** Bootstrap does not use OIDC. The `argocd login` CLI command handles OIDC for interactive use; the bootstrap flow uses the admin token from TF output.

## Consequences

### Positive

- One entry point replaces the `just` → `examples/complete/justfile` → `examples/justfile.common` indirection; the staged bootstrap becomes testable Go code instead of embedded bash.
- Cluster selection becomes explicit: no kubeconfig or context means create k3d; an explicit kubeconfig or context means never create one. This removes today's "run `just k3d-up` first" failure mode.
- Tool versions live in one pins file instead of `devbox.json` + CI + README drift; `homelab tools prune` bounds the cache.
- The staged order, flags and waits from `just provision` are preserved, so existing runbooks and the k3d sandbox keep working during migration.

### Negative

- A new Go project to own: dependencies, releases, CVE updates, and a 77 MB binary before any cluster work starts.
- Embedding client-go, helm, sops and age duplicates functionality the CLIs already provide; library upgrade churn is now the owner's.
- Two implementations (just and CLI) exist during Phases 1–4; parity tests are mandatory and drift is a real risk.
- Auto-download adds a supply-chain surface: pinned versions and checksums are required, and an air-gapped host needs the fat build.

### Risks

| Risk | Likelihood | Impact | Mitigation |
| --- | --- | --- | --- |
| Staged logic drifts from `examples/justfile.common` | Medium | High (broken bootstrap) | Parity integration test runs both on k3d in the same PR; this ADR references exact lines. |
| `terraform-exec` incompatible with a future tofu release | Low | Medium | Pin tofu; `tofudl` checksums; keep a shell-out fallback behind one interface. |
| Secret leaked in logs or argv | Low | High | Redaction rules in §7; avoid secrets on argv where possible; secret checks in CI. |
| Auto-download unavailable (air-gapped or proxied host) | Medium | Medium | `--offline` fat build and `--tofu-bin`/`--tools-cache` overrides. |
| Overlap with ADR-045 (OpenTofu) | Medium | Low | ADR-046 treats `tofu` as the binary name and does not depend on ADR-045; either order works. |
| Owner cost outweighs the `just` benefit | Medium | Medium | Phases 1–4 are opt-in; stop after Phase 1 if parity is not worth it; rollback is deleting the branch. |

## Findings (checked 2026-12-08)

| Item | Finding | Source |
| --- | --- | --- |
| k3d Go SDK | `github.com/k3d-io/k3d/v5/pkg/client` exists (MIT). Has `ClusterCreate`, `ClusterDelete`, `ClusterGet`, `ClusterList`, `ClusterStart`, `ClusterStop`, `ClusterEditChangesetSimple`, `KubeconfigWrite`, etc. 1331 transitive deps. Requires Docker daemon. **Live evidence (2026-12-08):** SDK returns `*errors.errorString` ("No nodes found for given cluster") and `*fmt.wrapError` — few typed errors (`ClusterGetNoNodesFoundError`, `ErrLBConfig*`, `ErrNodeAddPortsExists`, runtime sentinels), no "already exists" sentinel. `ClusterGet` panics when called with nil runtime (test-harness bug, not k3d behaviour). Build conflict: moby/moby vs docker/docker client. **Conclusion:** SDK does not provide clearly better error handling than CLI for cluster-level operations; keep auto-download. Cannot be embedded without vendoring/patching. | k3d-io/k3d pkg/client, pkg/runtimes/errors; live test |
| terraform-exec + tofu | `terraform-exec` works with `tofu` via `TerraformBinary` override. **Error types:** `*tfexec.ErrNoSuitableBinary`, `*tfexec.ErrVersionMismatch`, `*tfexec.ErrManualEnvVar` (NOT `tfexec.ErrInvalidOutput`). Non-zero exits: `*exec.ExitError` with stderr in error text. | hashicorp/terraform-exec tfexec/errors.go |
| OpenTofu Go SDK | `opentofu/opentofu` internal packages are not stable for embedding (ADR-045 draft). Use `terraform-exec` + auto-download. | ADR-045 draft PR #162 |
| OpenTofu auto-download | `github.com/opentofu/tofudl` provides Go library for downloading pinned tofu binaries with checksum verification. Minimal deps. | opentofu/tofudl |
| argocd Go client | `argoproj/argo-cd` has `apiclient.Client.WatchApplicationWithRetry(ctx, appName, revision) chan *v1alpha1.ApplicationWatchEvent` (not `watch.WithRetry`). gRPC status via `google.golang.org/grpc/status`. **Live evidence:** Not embeddable — `k8s.io/*` modules at v0.0.0 dependency conflict. **Login flow:** `SessionService.Create(ctx, &SessionCreateRequest{Username, Password}) → SessionResponse{Token}` returns JWT. The `admin.password` key in `argocd-secret` holds a bcrypt hash, not a token. Bootstrap does not need OIDC. HTTP via port-forward is fine (`terraform/argocd.tf` uses `--insecure`). | argocd pkg/apiclient/apiclient.go, session/session.pb.go; live test |
| sops CLI | `sops --decrypt` is the standard interface; `github.com/getsops/sops/v3/decrypt` sub-package is stable for embedding. **Error handling:** No typed error types; returns wrapped `fmt.Errorf` (e.g. MAC mismatch). | Mozilla/sops docs |
| 1Password CLI | `op` CLI for `OP_SERVICE_ACCOUNT_TOKEN` path; no Go SDK needed | 1Password developer docs |
| kubectl Go client | **EMBED (Decided 2026-12-08 by owner).** `kubernetes/client-go` pure Go, measured 77 MB (CGO_ENABLED=0, -ldflags="-s -w", Go 1.26.5, linux/amd64), including client-go. **Watch:** no `watch.WithTimeout`; real: `k8s.io/client-go/tools/watch` — `Until`, `UntilWithSync`, `UntilWithoutRetry`, `NewRetryWatcher`. **Errors:** `k8s.io/apimachinery/pkg/api/errors` — `IsNotFound`, `IsConflict`, `IsAlreadyExists`. | kubernetes/client-go tools/watch, api/errors |
| helm.sh/helm/v3/pkg/action | Pure Go, measured **38 MB** (CGO_ENABLED=0). Supports `Pull` and `Template`. Does NOT require CGO. **Error types:** `helm.sh/helm/v3/pkg/storage/driver.ErrReleaseExists`, `ErrReleaseNotFound`. No `helm.ErrCapabilitiesNotSupported`, `*helm.PushError`, or `*helm.ChartTypeError`. | local build measurement, helm pkg/storage/driver/driver.go |
| ADR-045 status | In draft PR #162, branch `docs/adr-opentofu`; not merged. Reference only, do not depend. | `gh pr view 162` |
| devbox toolchain | Go 1.24, terraform 1.15.0, k3d 5.9.0 pinned | `devbox.json` |
| sops provider | `carlpett/sops` TF provider exists but `sops` CLI is the standard; CLI path is simpler | terraform registry |

## Questions for the PO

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
   - A: **Slim binary + auto-download (recommended).** Embedded libs: sops, age, gojq, yq, helm, client-go (77 MB measured, CGO_ENABLED=0, -ldflags="-s -w", Go 1.26.5, linux/amd64). Auto-download: tofu, gh via `homelab tools ensure`. First use downloads tools on demand. No CGO needed.
   - B: **Fat binary with `go:embed`.** All tools embedded per GOOS/GOARCH (~500-700 MB). Useful for air-gapped environments. Build tag: `//go:build offline`.
   - C: **Hybrid: embedded libs + embedded k3d/tofu, auto-download argocd/gh.** (~200-300 MB). Best compromise if air-gap is a concern but full fat binary is too large.
   - Something else: <owner's answer>
   - **Decided (2026-12-08): A, with one guiding principle — error handling is the main criterion. Where a Go SDK gives clearly better error handling than shelling out to a CLI, use the SDK (even if it costs binary size or dependencies).**
