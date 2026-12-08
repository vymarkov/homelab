# ADR-046: `atlas` — native Go bootstrap for the homelab cluster

- Status: Proposed
- Date: 2026-12-08
- Deciders: owner
- Related:
  - [ADR-003](ADR-003-two-command-platform-bootstrap.md) (two-command bootstrap: platform in Terraform, apps via Argo CD)
  - [ADR-023](ADR-023-mailpit-k3d.md) (k3d dev cluster)
  - [ADR-033](ADR-033-prefer-git-over-runtime-scripts.md) (prefer Git over runtime mutators)
  - [ADR-038](ADR-038-t3-relay-k3d.md), [ADR-039](ADR-039-t3-relay-main-module.md) (T3 relay on k3d)
  - [ADR-040](ADR-040-consumer-overlay-values.md) (consumer overlays)
  - ADR-045 (OpenTofu migration; draft PR #162, not merged, so no link yet; this ADR does not depend on it)

## Context

Today the homelab cluster bootstrap is a sequence of shell commands orchestrated by `just` recipes. The entry point is `just provision` (imported from `examples/justfile.common`), which delegates to the example-specific justfile (`examples/complete/justfile`). The full flow is:

1. Validate the secrets source (`.sops.yaml` + `examples/complete/secrets.enc.yaml` for the age path, or `OP_SERVICE_ACCOUNT_TOKEN` / `OP_CONNECT_HOST` + `OP_CONNECT_TOKEN` for the 1Password path).
2. Check that a k3d cluster exists (the `kubeconfig` file at repo root).
3. Run Terraform through its staged bootstrap: initial apply with platform-only flags, then the root Application, then a full apply after Pocket ID is Healthy.
4. On destroy: pre-destroy Pocket ID client cleanup, `terraform destroy`, then `just k3d-down`.

For local development, `just k3d-up` creates the cluster with k3d 5.9.0, handling:

- Docker driver detection (vfs snapshotter for nested Docker)
- `--disable=servicelb` (klipper-lb vs iptables-legacy)
- Bridge network MTU matching the host default-route NIC
- `--wait` and kubeconfig export

For disaster-recovery testing, `examples/disaster-recovery/justfile` adds two isolated k3d clusters (`k3d-up-source`, `k3d-up-recovery`), separate kubeconfigs, and a `ci-e2e` recipe that runs the full backup/restore flow. DR is out of scope here (see "Out of scope").

### Versions (checked 2026-12-08)

| Item | Version | Source |
| --- | --- | --- |
| Terraform | 1.15.0 | `devbox.json` (old `just` flow; not used by `atlas`) |
| OpenTofu | managed, pinned by `atlas` | Not in `devbox.json` yet; ADR-045 draft proposes it |
| k3d | 5.9.0 | `devbox.json` |
| Go | 1.24 | `devbox.json` |
| kubectl | 1.33.3 | `devbox.json` (old `just` flow; replaced by client-go in `atlas`) |
| Argo CD CLI | 3.1.9 | `devbox.json` (old `just` flow; not used by `atlas`) |
| SOPS | 3.11.0 | `devbox.json` |
| age | 1.3.1 | `devbox.json` |

The 2026-12-08 prototype measurements in "Live verification" ran with Go 1.26.5 on the test host. Sizes there are historical evidence, not the final artifact contract.

### Key files

- Root `justfile`: imports `examples/complete/justfile` and `backstage/justfile`; no provision recipe of its own.
- `examples/justfile.common`: shared `provision` recipe. The staged Terraform bootstrap logic lives here.
- `examples/complete/justfile`: `k3d-up`, `k3d-down`, `k3d-status`, `k3d-env`, `provision` (delegates to common), `destroy`.
- `examples/disaster-recovery/justfile`: DR-specific clusters and recipes (out of scope).
- `examples/onepassword/justfile`: thin wrapper delegating to `justfile.common` with the 1Password secrets path.
- `terraform/`: reusable module the generated root calls.
- `.sops.yaml`: age creation rules for `secrets.enc.yaml`, `argocd/*.enc.yaml`, `.env`.

## Current state: `just provision` and `k3d-up` step by step

This is the behaviour `atlas` must reproduce exactly.

### `just k3d-up` (`examples/complete/justfile`)

| Step | What happens |
| --- | --- |
| 1 | Detect the Docker driver (`docker info --format '{{.Driver}}'`). On `vfs`, add `--k3s-arg '--snapshotter=native@server:*'` and `--k3s-arg '--snapshotter=native@agent:*'`. |
| 2 | Always add `--k3s-arg '--disable=servicelb@server:*'`. |
| 3 | If the k3d network does not exist, create a bridge network named `k3d-<cluster>` with MTU matching the host default-route NIC (`ip -4 route show default`, `/sys/class/net/<if>/mtu`). |
| 4 | `k3d cluster create <cluster> --kubeconfig-update-default=false --kubeconfig-switch-context=false [--network k3d-<cluster>] --wait`. |
| 5 | `k3d kubeconfig get <cluster>` → the kubeconfig path (old flow: `$REPO_ROOT/kubeconfig`), `chmod 600`. |

### `just provision` (`examples/justfile.common`)

| Step | What happens |
| --- | --- |
| 1 | Check the secrets source: for age, `secrets_file` must exist; otherwise require `OP_SERVICE_ACCOUNT_TOKEN` or `OP_CONNECT_HOST` + `OP_CONNECT_TOKEN`. |
| 2 | Check that the kubeconfig file exists; error if not. |
| 3 | Export `KUBECONFIG` and `KUBE_CONFIG_PATH`. |
| 4 | `terraform -chdir=<tf_dir> init -input=false`. |
| 5 | Snapshot the state (`TF_CLI_ARGS= terraform state list`, because `state list` rejects `-var`). |
| 6 | If `env` is set, set `TF_CLI_ARGS='-var=env=<env>'`; otherwise clear it. |
| 7 | If `module.k8s.pocketid_client.argocd[0]` is in state → full apply, exit. |
| 8 | If `module.k8s.helm_release.argocd[0]` is NOT in state → apply with `argocd_root_app_enabled=false`, `pocketid_oidc_enabled=false`, `coder_enabled=false`. |
| 9 | If `module.k8s.kubernetes_manifest.argocd_root[0]` is NOT in state → apply with `argocd_root_app_enabled=true`, `pocketid_oidc_enabled=false`, `coder_enabled=false`. |
| 10 | If `platform-pocket-id` is Healthy in Argo CD → wait for MagicDNS, full apply, exit. |
| 11 | Read `tofu output -raw argocd_admin_password` and `argocd_url`. Wait for `<argocd_url>/healthz` (60 × 10 s), re-checking Pocket ID health each loop. |
| 12 | `argocd login <host> --grpc-web --insecure --username admin --password <password>`. |
| 13 | Wait for the `platform-pocket-id` Application to exist (60 × 10 s), then `argocd app wait platform-pocket-id --health --timeout 900`. |
| 14 | Wait for Pocket ID MagicDNS: read `pocket-id-public/APP_URL` from the cluster and poll it (60 × 5 s, accept HTTP 200/302/204). Argo CD Healthy is not sufficient for Layer 3. |
| 15 | Final full `apply`. |

### `just k3d-down` and `just destroy`

| Recipe | What happens |
| --- | --- |
| `k3d-down` | `k3d cluster delete <cluster>` (soft-skip) then `rm -f <kubeconfig>`. |
| `destroy` | Require the secrets file; export the kubeconfig; `terraform init`; pre-destroy apply with `pocketid_oidc_enabled=false`; on failure remove stale `pocketid_client`/`pocketid_group` addresses from state; `terraform apply -destroy -auto-approve -refresh=false`; `k3d-down`. |

### DR provisioning (`examples/disaster-recovery/justfile`)

DR uses isolated clusters and `terraform apply -target=module.k8s_<role>` in stages. It is a separate flow and a separate ADR; this ADR only ensures the design does not block it.

## Requirements

### Functional

1. **One bootstrap entry point.** `atlas up` reproduces the `just k3d-up` + `just provision` sequence: resolve a target, create a local k3d cluster when asked, generate a Terraform root, and run the staged bootstrap in the same order with the same `-var` flags and wait conditions.
2. **Exact parity, no runtime dependency on `examples/`.** The CLI must not read `examples/complete` (or any other example) at runtime. `examples/` is a behavioural reference and test fixture only; the CLI reproduces the module wiring and the root-level `coredns_custom` resource itself, from `atlas.yaml` + the `terraform/` module.
3. **Existing clusters.** The operator can point `atlas` at an existing cluster with `--kubeconfig`, `--context`, or an existing `KUBECONFIG`, and supply their own config with `--config`.
4. **Local k3d is explicit.** Creating or deleting a k3d cluster happens only with `--local`. A bare `atlas up` never creates a cluster.
5. **Secrets.** Support age-encrypted YAML (`sops`) and both 1Password paths: a service-account token through the Go SDK, or a Connect server (`OP_CONNECT_HOST` + `OP_CONNECT_TOKEN`) through its REST API. The CLI reads them in-process and passes values to Terraform as sensitive inputs; it never shells out to `sops` or `op`. When the age file is missing, offer `atlas secrets-init`; non-interactive runs exit with the hint.
6. **Lifecycle commands.** `provision`, `plan`, `status`, `down`, and `secrets-init` cover the current operational needs. `down` destroys Terraform-managed resources and deletes the k3d cluster only in `--local` mode.
7. **Tool management.** `atlas tools ensure|list|path|prune` manages the only external binaries: `k3d` and `tofu`. Everything else is compiled in.

DR subcommands (`atlas dr ...`) are out of scope for this ADR; a separate ADR will cover them.

### Non-functional

8. **Native implementation.** Prefer Go libraries and APIs over shelling out. Shell-out is allowed only where embedding is impossible or unsafe; in v1 that is exactly two tools: k3d and OpenTofu.
9. **No prod cluster creation.** `atlas` never creates Hetzner/prod clusters. Provisioning an existing cluster is allowed; creating a cluster is local-only.
10. **Docs-only in this PR.** This ADR only; no CLI code in this PR.
11. **Backward compatibility.** `just` recipes keep working unchanged until the Phase 4 cutover; after that, operators use `atlas` for the new targets (see Rollback for the state caveat).
12. **Toolchain.** The CLI must build and run inside `devbox shell`. `devbox.json` pins Go 1.24 today, but the prototype built with Go 1.26.5 and current client-go/sops releases may require a newer `go` directive than 1.24. Phase 1 sets the `go.mod` version to whatever the pinned dependencies need and updates the `devbox.json` Go pin in the same PR.

### Constraints

- The CLI must never delete or recreate a remote cluster; only `--local` owns the k3d lifecycle.
- The CLI must not modify `devbox.json`, `justfile`, or Terraform module code at runtime. Migration edits those files in Phase 4 as ordinary commits.
- Generated files and state live under `.atlas/`, which is gitignored; the CLI never reads or writes `examples/`.
- No secrets in argv or logs; decrypted values are passed through the process environment (`TF_VAR_*`) and never written to `main.tf.json`.
- Terraform state still contains sensitive values by design; `.atlas/` is mode `0700` and documented as secret material.

## Options

### 1. Shell out to existing CLIs

Use `os/exec` for `k3d`, `tofu`, `kubectl`, `argocd`, `sops`, `op`, and `curl`.

| Pros | Cons |
| --- | --- |
| Smallest implementation; exact parity by construction | The CLI becomes a wrapper around the current recipes, which the owner explicitly rejected |
| No dependency churn | Errors are exit codes and text; no typed handling; secrets cross argv |
| Easy to debug against the old flow | Requires a toolchain on every host; no single artifact |

**Rejected** as the general architecture. It remains the fallback only for tools that cannot be embedded.

### 2. In-process Go libraries and APIs

| Need | Library / API | Verdict |
| --- | --- | --- |
| Kubernetes reads/writes/waits | `k8s.io/client-go` + `apimachinery` typed errors | **Embed** |
| HTTP waits (`/healthz`, MagicDNS) | `net/http` | **Embed** (standard library) |
| SOPS decryption | `github.com/getsops/sops/v3/decrypt` | **Embed** |
| age keys | `filippo.io/age` | **Embed** |
| 1Password | `github.com/1password/onepassword-sdk-go` for service accounts; Connect REST for `OP_CONNECT_*` | **Embed** |
| Argo CD login/health | Argo CD REST API (`/api/v1/session`, `/api/v1/applications/{name}`) over client-go port-forward | **Embed** (no SDK) |
| Docker driver/network/MTU | `github.com/docker/docker/client` | **Embed** (daemon remains external) |
| Kubernetes cluster creation | k3d SDK `k3d-io/k3d/v5/pkg/client` | **Not embedded** — v5.9.0 build conflict (moby/moby vs docker/docker client types) with the helm/client-go tree; managed CLI instead |
| Terraform engine | OpenTofu internals | **Cannot embed** — `internal/` packages, no stable API |

The Argo CD Go SDK (`argoproj/argo-cd/v3/pkg/apiclient`) is not used: it pulls `k8s.io/kubernetes` and 15+ `k8s.io/*` modules at `v0.0.0` (see Live verification). The REST API covers the two calls bootstrap needs and has no such dependency.

### 3. Hybrid (chosen)

Native Go for everything that can be embedded; managed binaries for k3d and OpenTofu only, downloaded on first use and driven through a narrow interface (`os/exec` + `terraform-exec`). This is the only option that satisfies both "native implementation" and "one installable artifact" without forking a container runtime or an IaC engine.

### 4. CLI framework

| Framework | Pros | Cons |
| --- | --- | --- |
| **Cobra** (chosen) | Standard subcommands, persistent flags, generated help/completion | Larger dependency tree |
| Kong | Declarative, small | Smaller ecosystem |
| urfave/cli v3 | Clean API, fast startup | Fewer plugins |

### 5. Naming

**Chosen: `atlas`.** Distinctive, short, no conflict with the repo name. The command lives in `cmd/atlas` of the repository's Go module (`github.com/<owner>/k8s-homelab`, the repository path of the fork that builds it).

## Live verification (omarchy host via devbox, 2026-12-08)

The experiments ran directly on the omarchy host inside `devbox shell`, against a throwaway k3d cluster (`adr046-exp2`, k3s v1.32.5), with k3d 5.9.0, kubectl 1.33.3 and Go 1.26.5. They did **not** run inside a devpod or a sandbox: `devpod ssh`/`devpod up` failed, so the host was used instead. They justify the embedding decisions; they are not a benchmark of the final binary.

Only scenarios with recorded output appear in the tables. Anything not exercised is listed under "Not tested" below.

### 1. Binary size (historical prototype)

| Variant | Components | Result |
| --- | --- | --- |
| (a) Prototype | sops + age + gojq + yq + helm + cobra, `CGO_ENABLED=0 -ldflags="-s -w"` | **77 MB**, 549 modules |
| (b) (a) + client-go | client-go kubernetes + clientcmd | **77 MB** — client-go was already transitive via helm |
| (c) (b) + k3d SDK v5.9.0 | k3d client + docker runtime | **Build failed** — `moby/moby` vs `docker/docker` client types (`DeviceRequest`, `APIClient.BuildCachePrune`) mismatch; not fixable with `replace` |
| (d) (b) + argo-cd SDK v3.6.4 | apiclient + session | **105 MB, broken** — 15+ `k8s.io/*` modules at `v0.0.0`; `go mod tidy` fails |

The 77 MB (CGO_ENABLED=0, `-ldflags="-s -w"`, Go 1.26.5, linux/amd64) includes client-go. It also includes helm, gojq, and yq, which are **not needed for bootstrap** and are removed in this decision. Variant (c) was built **with helm in the dependency tree**; it was not re-run without helm, so the conflict is established for that combination only. The final size must be re-measured in Phase 1; this ADR does not promise 77 MB.

### 2. k3d SDK vs CLI errors

| Scenario | SDK result | CLI exit / stderr |
| --- | --- | --- |
| Cluster not found (get) | `No nodes found for given cluster` (`*errors.errorString`; this is the exported sentinel `ClusterGetNoNodesFoundError`, so `errors.Is` matches) | 1 / `FATA No nodes found for given cluster` |
| Cluster not found (delete) | `failed to get cluster: No nodes found for given cluster` (`*fmt.wrapError`) | not recorded |
| Cluster already exists | **not valid**: the harness called `ClusterCreate` with nil `ClusterCreateOpts`, which dereferences `Timeout` (`pkg/client/cluster.go:391`) | 1 / `FATA Failed to create cluster 'X' because a cluster with that name already exists` |

Two harness bugs produced nil-pointer crashes: the first `ClusterGet` call passed a nil runtime, and `ClusterCreate` got nil options. Neither is k3d behaviour and neither says anything about how the SDK handles an existing cluster. The k3d CLI itself detects an existing cluster by calling `ClusterGet` first (`cmd/cluster/clusterCreate.go:146`).

Typed errors in the SDK are few: `ClusterGetNoNodesFoundError`, `ErrLBConfig*`, `ErrNodeAddPortsExists`, and runtime sentinels. There is no "already exists" sentinel; callers check with `ClusterGet`. k3d is a managed CLI binary because the v5.9.0 SDK did not build next to the helm/client-go dependencies (see the build table above), not because of its error handling.

### 3. client-go vs kubectl

| Scenario | client-go | Typed match | kubectl |
| --- | --- | --- | --- |
| Get missing resource | `*errors.StatusError` | `apierrors.IsNotFound` ✓ | exit 1 |
| Create duplicate | `*errors.StatusError` | `apierrors.IsAlreadyExists` ✓ | exit 1 |

client-go gives the typed errors the bootstrap needs; it is embedded.

### 4. Not tested

These had no live run, so nothing here is evidence:

- k3d "port already in use" and "Docker unreachable": the CLI messages were not captured. The hints in "Error handling" are design intent, to be confirmed in Phase 1.
- client-go watch/wait timeout: not run. `Until`, `UntilWithSync` and `NewRetryWatcher` are known from the library source only.
- `terraform-exec` + `tofu`: not tested (no tofu install on the host). The typed-error assessment (`*tfexec.ErrNoSuitableBinary`, `*tfexec.ErrVersionMismatch`, `*tfexec.ErrManualEnvVar`; non-zero exits are `*exec.ExitError`) comes from the library source.
- Argo CD (server and REST API): not installed; an install would take more than 10 minutes on k3d. The endpoints used are documented (`POST /api/v1/session`, `GET /api/v1/applications/{name}`); Phase 1 must verify them on a real bootstrap.
- 1Password SDK and Connect REST: not exercised; Phase 1 adds mocked unit tests and one manual run.
## Decision

### 1. Name and shape

The binary is `atlas` (`cmd/atlas` in the repository's Go module), built with Cobra. Commands: `up`, `provision`, `plan`, `status`, `down`, `secrets-init`, `tools`.

### 2. Native Go, with two managed binaries

Everything in the bootstrap path is Go:

| Old dependency | Replacement |
| --- | --- |
| `kubectl` | `client-go` (typed `apierrors`) |
| `curl` | `net/http` |
| `sops` CLI | `getsops/sops/v3/decrypt` |
| `op` CLI | `1password-sdk-go` for service accounts; Connect REST for `OP_CONNECT_HOST` + `OP_CONNECT_TOKEN` |
| `argocd` CLI | Argo CD REST API over a client-go port-forward |
| Docker CLI (`docker info`, `docker network`) | `github.com/docker/docker/client` for driver detection, network inspect/create, and MTU |
| `helm` | not needed — the Terraform helm provider runs inside the engine |
| `jq`, `yq`, `gh` | not needed for bootstrap → not in v1 |

Managed binaries (downloaded, checksum-verified, cached, pinned):

- `k3d` — the v5.9.0 SDK did not build alongside helm/client-go (moby/moby vs docker/docker client types), and the owner prefers a downloaded CLI where embedding is not practical. The CLI is the supported path. Phase 1 may re-check the SDK without helm in the tree; the decision stands unless that is clearly cheaper and keeps the binary small.
- `tofu` — OpenTofu internals are `internal/`; drive the binary with `terraform-exec`.

### 3. Targets and precedence

Target resolution:

```
--local:
    select the local k3d cluster named by --cluster (default: atlas)
    only `atlas up` may create it when missing; provision/plan/status require it to exist
    only --local owns cluster deletion (`down`), which also cleans up a missing cluster

--kubeconfig <path> | --context <name> | existing KUBECONFIG:
    use that cluster; never create or delete one; error if the file/context does not exist

none of the above:
    error: "no cluster target: pass --local, --kubeconfig, --context, or set KUBECONFIG"
```

`--cluster` is the k3d name and is valid only with `--local`; combining it with `--kubeconfig`/`--context` is an error, and so is `--local` with `--kubeconfig`/`--context`. An ambient `KUBECONFIG` never overrides an explicit `--local`: `--local` ignores it.

Config precedence: **flags → environment → config file → built-in defaults**. Environment means `ATLAS_<FLAG>` variables plus the standard `KUBECONFIG`, `SOPS_AGE_KEY*` and `OP_*` variables. The repository `atlas.yaml` is the **prod profile used by default**. `--config <path>` **replaces** it entirely; there is no merge, and missing required keys are an error. Built-in defaults cover only values absent from the file (for example the cache directory and the local cluster name `atlas`).

### 4. Config file: `atlas.yaml`

The config is the source of module wiring; the CLI renders it into Terraform JSON. It is not a second copy of `examples/`: `examples/` is never read at runtime.

```yaml
version: 1
target:
  k3d_name: atlas          # used only with --local; does not enable local mode
secrets:
  provider: sops           # sops | onepassword-sdk | onepassword-connect
  file: secrets.enc.yaml   # sops only, relative to the repo root
  # vault: homelab         # 1Password only
  # item: homelab
  map:                     # module input -> dotted key in the decoded secrets map
    argocd_github_token: argocd.github_token
    sops_age_private_key: sops_operator.age_private_key
    pocketid_api_token: pocket_id.api_token
    # ... every sensitive module input
coredns:
  enabled: false           # true for k3d (ADR-021 ts.net stub)
  nameserver_ip: 10.96.0.20 # prod module default; k3d uses 10.43.0.20
module:
  env: prod
  argocd_features_profile: prod
  argocd_code_revision: master
  argocd_enabled: true
  # ... every non-secret module input this profile needs
```

The repo root is the nearest ancestor containing `.git` or `atlas.yaml`; `atlas` must run inside the repository, and `.atlas/` plus relative secret paths resolve from there. The `module:` map is passed to `module "k8s"` after validation against a generated schema derived from `terraform/variables.tf` (checked in; a drift test fails when the module gains a variable). Unknown keys are an error, not silently ignored. The `secrets.map` is the explicit bridge between decoded keys and sensitive module inputs; a map entry may declare a default for keys the old flow read with `try(..., "")`. Values are never in `atlas.yaml`.

The checked-in `atlas.yaml` is the prod profile. Its wiring is new and must be validated with `tofu plan` against the prod cluster before first use; Phase 1 starts from a `dev.yaml` derived from `examples/complete` and adds the prod profile after that plan is clean.

### 5. Generated Terraform root

`atlas` does not use an example directory. For each target it owns a root under `.atlas/clusters/<target>/`:

| Target | Directory |
| --- | --- |
| `--local` with name `atlas` | `.atlas/clusters/local-atlas/` |
| existing kubeconfig/context | `.atlas/clusters/existing-<context>/` or `existing-<sha256(path)[:8]>` |

The root contains a generated `main.tf.json` and its own local state. `.atlas/` is gitignored and created with mode `0700`; state contains secrets and is treated as secret material. The directory is regenerated on every run, so it must not be hand-edited.

What the generated root contains:

- `terraform.required_version` and a `kubernetes` provider block (needed for the root-level ConfigMap). The module declares and configures its own providers.
- `module "k8s" { source = "../../../terraform" }` with the `module:` map from `atlas.yaml` as inputs; the staged toggles and every secret input are passed as `var.<name>`, the rest are literals.
- A root-level `kubernetes_config_map_v1.coredns_custom`, equivalent to the resource in `examples/complete/main.tf` (reference only): emitted when `coredns.enabled` is true, with `count` computed by the renderer as `1` when `tailscale_dnsconfig_enabled` or `t3_relay_enabled` is true (otherwise `0`), namespace `kube-system`, and `ts.server` forwarding `ts.net` to `coredns.nameserver_ip`. The k3d profile sets `enabled: true` and `10.43.0.20`; the prod profile leaves it off unless the cluster needs it.
- `variable` blocks for `env` and the three staged toggles (`argocd_root_app_enabled`, `pocketid_oidc_enabled`, `coder_enabled`) with defaults from config, so the orchestrator's `-var` overrides apply. Every secret input is also a root variable, marked `"sensitive": true`; the CLI passes its value through `TF_VAR_<name>` in the child process environment, so no secret is written to `main.tf.json`. Other module inputs are literals in the `module` block.
- No `data "sops_file"` and no `sops` provider. Secret decoding happens in Go before Terraform starts.

### 6. Secrets

| Provider | How `atlas` reads it |
| --- | --- |
| `sops` (default) | `decrypt.File` with the age identity from `SOPS_AGE_KEY`/`SOPS_AGE_KEY_FILE`, then YAML decode. |
| `onepassword-sdk` | `onepassword-sdk-go`: vault by name, item by title, flatten section fields into the decoded key map. Authenticates with `OP_SERVICE_ACCOUNT_TOKEN`. |
| `onepassword-connect` | Connect REST with `OP_CONNECT_HOST` + `OP_CONNECT_TOKEN`: `GET /v1/vaults`, `GET /v1/vaults/{id}/items`, same field flattening. |

The decoded map is the single source for the module's sensitive inputs, wired through `secrets.map`. Missing age file: interactive runs offer `atlas secrets-init`; non-interactive runs exit with the hint. `atlas secrets-init` replaces `scripts/secrets-init.sh` and writes an age-encrypted `secrets.enc.yaml` using `.sops.yaml` rules. Phase 1 adds a `.sops.yaml` rule for the root `secrets.enc.yaml` (the current rules only cover `examples/complete/` and `argocd/`).

### 7. No migration, no adoption

`.atlas` starts empty and provisions a new cluster/resources from scratch. `examples/complete` and its state are left alone. This is deliberate: the default local cluster is new (`atlas`), so there is nothing to migrate.

Adopting a cluster whose resources were created by another state is **not** supported in v1: Terraform will report `already exists`. A future `atlas adopt` (state import) is out of scope. This limitation is shown in `atlas up --help`.

### 8. Bootstrap order (exact parity)

`atlas up` and `atlas provision` share the same orchestrator. `up --local` may create the cluster; `provision` requires a resolvable target and never creates one.

1. **Preflight.** Load config, decrypt secrets, resolve the target, take `.atlas/clusters/<target>/.apply.lock`. In `--local` mode, check the Docker daemon and the k3d binary.
2. **Cluster (local only).** If `k3d cluster get <name>` fails, create it exactly like `just k3d-up`: detect the Docker driver, add `--snapshotter=native` on vfs, always `--disable=servicelb`, create the `k3d-<name>` bridge with the host MTU when missing (Docker client for the network; default-route NIC and MTU read from `/proc/net/route` and `net.InterfaceByName`, replacing `ip` and `/sys`), then `k3d cluster create <name> --kubeconfig-update-default=false --kubeconfig-switch-context=false [--network k3d-<name>] --wait`. Write the kubeconfig with mode `0600`. If the cluster exists, reuse it.
3. **Render and init.** Write `.atlas/clusters/<target>/main.tf.json`; run `tofu init -input=false`.
4. **State gates.** `tofu state list` (without `-var`). If `module.k8s.pocketid_client.argocd[0]` is present → full `tofu apply`, done.
5. If `module.k8s.helm_release.argocd[0]` is absent → `tofu apply -auto-approve -var 'argocd_root_app_enabled=false' -var 'pocketid_oidc_enabled=false' -var 'coder_enabled=false'`.
6. If `module.k8s.kubernetes_manifest.argocd_root[0]` is absent → `tofu apply -auto-approve -var 'argocd_root_app_enabled=true' -var 'pocketid_oidc_enabled=false' -var 'coder_enabled=false'`.
7. Read `tofu output -raw argocd_admin_password`. If the `platform-pocket-id` Application (read via client-go from the `argocd` namespace) is already Healthy → MagicDNS wait → full apply, done.
8. **Argo CD wait.** Open a client-go port-forward to `svc/argocd-server` in the `argocd` namespace and poll `http://127.0.0.1:<port>/healthz` with `net/http` (60 × 10 s), re-checking the Application health via client-go each loop. On Healthy, skip ahead to the MagicDNS wait. The `argocd_url` output is used for logging only; the wait and login use the port-forward so a broken ingress does not block bootstrap.
9. **Login.** `POST /api/v1/session` on the same port with `{"username":"admin","password":"<output>"}`; keep the JWT in memory. `admin.password` in `argocd-secret` is a bcrypt hash and is never used as a token.
10. **Application health.** Poll `GET /api/v1/applications/platform-pocket-id` until it exists (60 × 10 s), then until `.status.health.status == "Healthy"` (900 s).
11. **MagicDNS.** Read ConfigMap `pocket-id-public` (namespace `pocket-id`) key `APP_URL` via client-go; poll the URL (60 × 5 s, 10 s per request, accept 200/302/204, TLS verification skipped as `curl -k` did). If the ConfigMap key is missing, fail with the Layer-3 hint.
12. **Full apply.** `tofu apply -auto-approve` against the same root.

The `-var` flags are passed on the command line (not exported through `TF_CLI_ARGS`); `state list` and `output` never receive `-var`.

### 9. Other commands

| Command | Behaviour |
| --- | --- |
| `plan` | Resolve target, render root, `tofu init`, `tofu plan`. Never creates a cluster. |
| `status` | Read-only: nodes via client-go, Argo CD `Application` CRs via client-go (no login), local state presence. Never creates a cluster. |
| `down` | Pre-destroy `tofu apply -var 'pocketid_oidc_enabled=false'`; if it fails, remove stale `pocketid_client`/`pocketid_group` addresses; `tofu apply -destroy -auto-approve -refresh=false`. Deletes the k3d cluster **only** when the target is local; an existing cluster is never deleted. If a local cluster is already gone, cleans up the generated kubeconfig and warns instead of failing. Requires `--yes` in non-interactive runs. |
| `secrets-init` | Generate an age identity (if absent) and a SOPS-encrypted `secrets.enc.yaml` matching `.sops.yaml`; never overwrite without `--force`. |
| `tools ensure/list/path/prune` | Manage only `k3d` and `tofu` in `~/.cache/atlas/bin/<tool>-<version>` (override with `--tools-cache` or `ATLAS_TOOLS_DIR`). |

## CLI UX

```bash
# Local dev cluster: create/use k3d "atlas" with a dev wiring file
atlas up --local --config dev.yaml

# Existing cluster: repo atlas.yaml (prod profile) is used by default
atlas up --kubeconfig ~/.kube/homelab-prod
atlas up --context homelab-prod
atlas provision --kubeconfig ~/.kube/prod --config prod.yaml

# No target is an error with a hint; nothing is created
atlas up

# Read-only and lifecycle
atlas plan --context homelab-prod
atlas status --local
atlas down --local --yes

# Secrets and tools
atlas secrets-init
atlas tools ensure
atlas tools list
atlas tools path k3d
atlas tools prune
```

### Flags

| Flag | Description | Default |
| --- | --- | --- |
| `--config` | Config file; replaces the repository `atlas.yaml` entirely | `atlas.yaml` |
| `--local` | Select local k3d mode; only `up` creates the cluster, `down` deletes it | `false` |
| `--cluster` | k3d cluster name; valid only with `--local` | `atlas` |
| `--kubeconfig` | Path to an existing kubeconfig; never creates a cluster | `$KUBECONFIG` if it exists |
| `--context` | kubeconfig context; never creates a cluster | current context when a kubeconfig is given |
| `--env` | Override `module.env` | config value |
| `--yes` | Skip the destructive-action confirmation (`down`) | `false` |
| `--dry-run` | Print the resolved plan and commands without executing | `false` |
| `--verbose` / `--quiet` | Debug output / errors only | `false` |
| `--timeout` | Wait timeout (duration) | command-specific |
| `--tofu-bin` | Use this binary (a compatible `tofu` or `terraform`) instead of the managed one | auto-managed |
| `--tools-cache` | Tool cache directory | `~/.cache/atlas/bin` |
| `--log-format` / `--log-file` | `text` (TTY) or `json`; append logs to a file | `text` / none |

There is no `--tf-dir`, `--secrets-file`, or `--offline` flag: the root is generated, secrets come from config, and there is no fat build. `--env` is applied as an explicit `-var env=<value>` on `plan`/`apply` (not via `TF_CLI_ARGS`), and `state list`/`output` never receive it.

### Configuration precedence and errors

Flags override environment, environment overrides the config file, and the config file overrides built-in defaults. `--config` is a full replacement, not a patch. Unknown YAML keys, an unknown `module:` key (not in `terraform/variables.tf`), a missing required key, or an invalid target combination fail before any Terraform command runs.
## Architecture

```mermaid
flowchart TD
    subgraph cli [atlas CLI]
        cmd["Commands: up / provision / plan / status / down / secrets-init / tools"]
        cfg["Config: flags, env, atlas.yaml"]
        orch["Orchestrator: staged bootstrap"]
        render["Root renderer: main.tf.json"]
        tools["Tools: k3d + tofu only"]
    end

    subgraph embedded [Compiled in]
        clientgo["client-go"]
        http["net/http"]
        sops["sops/decrypt"]
        age["filippo.io/age"]
        onepassword["1Password SDK"]
        rest["Argo CD REST client"]
    end

    subgraph managed [Managed binaries]
        k3d["k3d (CLI)"]
        tofu["tofu (terraform-exec)"]
    end

    subgraph targets [Targets]
        cluster["k3d cluster (local) or existing cluster"]
        state[".atlas/clusters/&lt;target&gt;/ state"]
        secrets["SOPS/1Password source"]
        argocd["Argo CD API"]
    end

    cmd --> cfg
    cmd --> orch
    cmd --> tools
    orch --> render
    render --> tofu
    orch --> k3d
    orch --> tofu
    orch --> clientgo
    orch --> rest
    orch --> sops
    orch --> age
    orch --> onepassword
    k3d --> cluster
    tofu --> state
    clientgo --> cluster
    rest --> argocd
    sops --> secrets
    age --> secrets
    onepassword --> secrets
```

### Package structure (proposed)

```
cmd/atlas/              # main entry point
internal/
  config/               # atlas.yaml schema, flags, precedence, validation
  render/               # atlas.yaml -> .atlas/clusters/<target>/main.tf.json
  bootstrap/            # staged orchestrator (state gates, waits, full apply)
  cluster/
    k3d/                # managed k3d binary: create/get/delete/kubeconfig
    target/             # target resolution and IDs
  tofu/                 # terraform-exec wrapper (init/plan/apply/state/output)
  kube/                 # client-go: ConfigMap reads, port-forward, nodes
  argocd/               # REST: session login, application health
  secrets/              # sops, age, 1Password; secrets-init
  tools/                # ensure/list/path/prune for k3d + tofu
  lock/                 # per-target advisory lock
  cmd/                  # Cobra commands and wiring
```

The orchestrator depends on narrow interfaces (`Cluster`, `Engine`, `Kube`, `ArgoCD`, `Secrets`) so unit tests can run the exact order without a cluster.
## Resume, concurrency, and logging

**Resume is state-driven, not checkpoint-driven.** Every run re-reads `.atlas/clusters/<target>/` state and asks Argo CD for health, then continues from the furthest completed gate. This is the existing `just provision` behaviour; no `--resume` flag and no checkpoint file.

| Failure point | Re-run behaviour |
| --- | --- |
| Config, secrets, target, Docker preflight | Fails before any write; fix and re-run. |
| k3d create interrupted | `k3d cluster get` decides reuse or create; a half-created cluster is reported with `atlas down --local` as the recovery path. |
| `tofu init` | Idempotent; re-runs. |
| Any staged apply | State records what exists; the next run skips completed gates and re-plans the rest. |
| Argo CD or MagicDNS wait timeout | The cluster stays up; re-run continues at the wait stage. |
| `down` interrupted | Pre-destroy apply and `destroy` are safe to repeat; k3d delete uses `|| true` semantics. |

**Concurrency:**

- **One writer per state.** The CLI takes an advisory lock at `.atlas/clusters/<target>/.apply.lock` and exits with instructions if another process holds it. Two applies against the same target must never overlap.
- **Terraform parallelism stays at the default** (`-parallelism=10`); the CLI does not expose it in v1.
- **Read-only fan-out is allowed:** `status` and first-run tool downloads may run concurrently with a bounded `errgroup` (limit 4). Downloads are checksum-verified before use.
- Different targets have different state directories; they can run concurrently except for shared Docker/k3d resources.

**Logging:** `log/slog`. Human-readable text on a TTY; `--log-format=json` for CI. `--verbose` enables debug and echoes command output; `--quiet` shows errors only; `--log-file` appends for post-mortem.

**Redaction:** the logger and `--dry-run` never print values from the secrets map, `SOPS_AGE_KEY`, `SOPS_AGE_KEY_FILE`, `OP_SERVICE_ACCOUNT_TOKEN`, `OP_CONNECT_TOKEN`, or any `TF_VAR_*` derived from secrets. Terraform output that carries a password (for example `argocd_admin_password`) is read into memory and never logged. Decrypted values are passed only through the child process environment.

## Phased migration with rollback

### Phase 1: Native `up` / `provision`

- Config schema, renderer, target resolution, local k3d lifecycle, secrets, staged orchestrator, `up`/`provision`; add `.atlas/` to `.gitignore`. Until Phase 3 ships `secrets-init`, a missing age file only prints the manual steps from `scripts/secrets-init.sh`.
- Add a `dev.yaml` derived from `examples/complete` and the repo-root `atlas.yaml` prod profile. Validate the prod profile with `tofu plan` against the prod cluster before it becomes the default.
- **Parity target:** the behaviour of `just k3d-up` + `just provision` for `examples/complete`; the example is the test fixture, not a runtime input.
- **Validation:** run the CLI on a fresh local k3d cluster and compare the staged order and final app health with `just`.
- **Rollback:** `just` remains untouched and works against its own `examples/complete` root and state.

### Phase 2: `down`, `plan`, `status`

- `down` (pre-destroy cleanup → destroy → local k3d delete), `plan`, `status`.
- **Parity with:** `just destroy`, `terraform plan`, `just k3d-status`.

### Phase 3: `secrets-init`

- Age identity + `secrets.enc.yaml` generation from `.sops.yaml`.
- **Parity with:** `scripts/secrets-init.sh`.

### Phase 4: Cutover

- Add `atlas` to `devbox.json`; update `AGENTS.md` and `README.md`.
- Redirect `just provision` / `just k3d-up` / `just destroy` only **after** operators have moved to `atlas` targets and the old `examples/complete` cluster/state is retired (or explicitly abandoned).
- Do **not** redirect the recipes while the old state is still operational: a wrapper cannot import that state, so it would either recreate resources or fail with `already exists`.
- This is the first phase that edits justfiles and devbox config; it is a normal reviewed commit, not a runtime mutation.

### Phase 5: Cleanup

- Remove recipes that only forward to `atlas`; keep `just` only if a compatibility shim is still useful.

### Rollback reality

The CLI and `just` use **different roots and different state**: `.atlas/clusters/<target>/` versus `examples/complete/terraform.tfstate`. That prevents state corruption, but it does **not** make them interchangeable on the same cluster: resources created by the CLI are absent from the `just` state, so `just provision` would try to create them and fail with `already exists`.

Therefore:

- During Phases 1–3 the CLI is opt-in **per cluster**; do not alternate tools against the same cluster.
- To roll back a cluster bootstrapped by `atlas`, run `atlas down` (local: deletes the cluster; existing: destroys Terraform resources), then bootstrap it with `just`, or start from a fresh local cluster.
- The unchanged old flow uses its own default cluster (`homelab-sandbox`), so it remains a safe fallback during migration.

## Test plan

### Unit tests (no cluster)

| Test | Method |
| --- | --- |
| Config precedence | flags → env → file → defaults; `--config` replaces, never merges; unknown keys fail. |
| Renderer | Golden `main.tf.json`: module source, `coredns_custom`, sensitive variable blocks, no `sops_file`, secrets absent from the file. |
| Target resolution | Only `up --local` creates; `provision`/`plan`/`status`/`down --local` require an existing cluster; `--kubeconfig`/`--context`/existing `KUBECONFIG` never create; no target errors; `--cluster` without `--local` errors. |
| Stage order | Mocks for Engine/Kube/ArgoCD; assert the exact gate order, `-var` flags, and early exits. |
| Coredns resource | Emitted only when `coredns.enabled`; uses the configured nameserver IP; absent from the prod profile. |
| Secrets | SOPS/age fixture; 1Password SDK and Connect REST mocked; missing file prompts vs non-interactive hint; values never appear in rendered files or logs. |
| Error mapping | k3d stderr → hints; tofu `*exec.ExitError`; Argo CD HTTP 401/404/503; Docker unreachable. |
| No `examples/` dependency | Run unit/integration tests from a copy without `examples/`; bootstrap still renders and initialises. |

### Integration tests (local k3d only)

| Test | Method | Evidence |
| --- | --- | --- |
| Fresh local bootstrap | `atlas up --local --config dev.yaml` on a clean host; verify cluster, nodes, all expected apps Synced/Healthy. | `atlas status --local` output (nodes, Applications) in PR. |
| Existing cluster | `atlas up --kubeconfig <k3d kubeconfig>`; verify no cluster is created and the kubeconfig is untouched. | `k3d cluster list` before/after. |
| No target | `atlas up` with no kubeconfig/context/`--local`; verify the hint and no state directory created. | CLI output. |
| Re-run / resume | Interrupt after the platform apply; re-run; verify it skips completed gates and finishes. | Log excerpt. |
| `down` local | `atlas down --local --yes`; cluster and generated kubeconfig removed. | `k3d cluster list`. |
| `down` existing | `atlas down --kubeconfig <path> --yes`; Terraform resources destroyed, cluster still exists. | `k3d cluster list`. |
| Renderer against module | `tofu init` + `tofu validate` from a generated root; `tofu plan` after a successful apply is empty. | Captured plan. |

### Rules

- Integration runs on throwaway local k3d clusters only; no prod, no shared state.
- Parity is checked by running old and new flows on **separate** clusters and comparing the stage sequence and final health, not by sharing a state.
## Distribution and tool management

### One artifact

`atlas` is a single static Go binary (`CGO_ENABLED=0`). It embeds client-go, `net/http`, sops, age, and the 1Password SDK. Users install `atlas` and Docker; the CLI downloads `k3d` and `tofu` on first use. No kubectl, argocd, helm, sops, age, gh, jq, or yq install is required.

There is **no fat/offline build** in v1: embedding k3d and tofu would re-introduce the binaries this decision removes and add 500+ MB. Air-gapped use is supported by pre-seeding the cache (`ATLAS_TOOLS_DIR` or `--tools-cache`), not by a second build artifact.

### Managed tools

| Tool | Why it is not embedded | Pinning |
| --- | --- | --- |
| `k3d` | v5.9.0 SDK hit a Docker client type conflict in the prototype build; CLI is supported | GitHub release + checksum |
| `tofu` | OpenTofu internals are `internal/`; `terraform-exec` needs the binary | `tofudl` + checksum |

- Cache: `~/.cache/atlas/bin/<tool>-<version>`; `atlas tools prune` removes versions older than the two current pins.
- Pins live in one Go file (`internal/tools/pins/pins.go`) managed by Renovate, aligned with `devbox.json` where the same tool is pinned there.
- `atlas tools path <tool>` prints the resolved path; `--tofu-bin` overrides tofu only.
- Every download is checksum-verified before execution; failures name the tool, version, and expected checksum.

### Build, release, and size

| Concern | Decision |
| --- | --- |
| Toolchain | `go.mod` language version, set by the dependency floor (see Requirement 12); `devbox.json` Go pin is kept equal to it for humans and CI. |
| Build | `CGO_ENABLED=0 go build -trimpath -ldflags="-s -w -X main.version=<tag>" ./cmd/atlas` |
| Size | Not promised in this ADR. The 77 MB prototype included helm/gojq/yq, now removed; Phase 1 records the measured size in the PR. |
| Release | Existing semantic-release workflow owns tags and the GitHub Release; GoReleaser attaches archives from that release. No second versioning scheme. |
| Artifacts | `linux/amd64`, `linux/arm64`, `darwin/amd64`, `darwin/arm64`, `checksums.txt`, SBOM. |
| Install | Release archive, `go install github.com/<owner>/k8s-homelab/cmd/atlas@<tag>`, and a `devbox.json` entry in Phase 4. No Homebrew tap in v1. |
| Fork safety | No hard-coded runner labels or owner names; `scripts/check-fork-safe-workflows.sh` enforces it. |
| Reproducibility | `-trimpath`, no build-time network access; libraries come from `go.sum`. |
## Error handling

All failures are wrapped in one type so every command reports the same shape:

```go
type ToolError struct {
    Tool      string // "k3d", "tofu", "kube", "argocd", "secrets"
    Operation string // "cluster.create", "apply", "app.wait", "session"
    Cause     error
    Hint      string
}

func (e *ToolError) Error() string { return fmt.Sprintf("%s %s: %s", e.Tool, e.Operation, e.Cause) }
func (e *ToolError) Unwrap() error { return e.Cause }
```

| Component | Typed handling | Hint examples |
| --- | --- | --- |
| k3d (managed CLI) | `*exec.ExitError` + stderr classification | Docker unreachable → "Start Docker"; `already exists` → "Use the existing cluster or delete it with `atlas down --local`"; `port ... in use` → "Free the API port". |
| tofu (`terraform-exec`) | `*tfexec.ErrNoSuitableBinary`, `*tfexec.ErrVersionMismatch`, `*tfexec.ErrManualEnvVar`; non-zero exits are `*exec.ExitError` | Provider download, state lock, invalid config. |
| Kubernetes (`client-go`) | `apierrors.IsNotFound`, `IsAlreadyExists`, `IsConflict`, `IsForbidden` | "Resource exists but is not in this target's state; `atlas adopt` is not supported"; "Check RBAC/context". |
| Argo CD (REST) | HTTP status + JSON message | 401 → "Admin password mismatch (check `tofu output argocd_admin_password`)"; 404 → "Application not created yet"; 503 → "Argo CD server not ready". |
| sops | wrapped errors; MAC mismatch is the common one | "Wrong age identity or corrupted file". |
| age | `age.ErrIncorrectIdentity`, `*age.NoIdentityMatchError` via `errors.As` | "The configured age key does not match the recipients". |
| 1Password | SDK error for service accounts; Connect HTTP status (401/403/404) for Connect | "Check `OP_SERVICE_ACCOUNT_TOKEN` or `OP_CONNECT_TOKEN`, vault, and item name". |
| `net/http` waits | timeout/connection errors | "MagicDNS still not answering; Layer 3 would 502". |

Exit codes: `0` success; `1` operational failure; `2` usage/config error (unknown flag or key, invalid target combination). Signals are propagated to the child only after the advisory lock is released.
## Consequences

### Positive

- One native entry point replaces `just` → `examples/complete/justfile` → `examples/justfile.common`; the staged bootstrap becomes testable Go code.
- `examples/` leaves the operational path. The CLI generates its root from `atlas.yaml` and the `terraform/` module, so demo files can change without breaking bootstrap.
- Targets are explicit: local creation only with `--local`, existing clusters via kubeconfig/context/`--config`.
- Per-target state removes the "two clusters, one state" problem and makes concurrent work on different targets safe.
- The runtime surface is small: two managed binaries, no kubectl/argocd/helm/sops/op/gh/jq/yq. Fewer supply-chain inputs and CVEs.
- Tool pins live in one file instead of `devbox.json` + CI + README drift.

### Negative

- A new Go project to own: dependencies, releases, CVE updates, and a binary that must be measured.
- `tofu` remains an external engine and `k3d` an external binary; the "single binary" goal is one installed artifact, not zero downloads.
- No adoption of existing state: bootstrapping a cluster that already has these resources fails with `already exists` until `atlas adopt` exists.
- Terraform state under `.atlas/` contains secrets and must be protected; this is inherent to Terraform, not removed by the CLI.
- Two flows exist during Phases 1–3, and they cannot be alternated on the same cluster (see Rollback).
- The `module:` map is validated against `terraform/variables.tf` at runtime; new module inputs still need a config update.

### Risks

| Risk | Likelihood | Impact | Mitigation |
| --- | --- | --- | --- |
| Staged logic drifts from `just provision` | Medium | High | The exact gates and flags are specified in §8; parity integration runs old and new flows on separate clusters in the same PR. |
| The `terraform/` module and its providers are not yet proven on OpenTofu (the repo runs Terraform 1.15.0 today) | Medium | Medium | Phase 1 integration test runs `tofu init`, `validate`, and a full `up --local`; `--tofu-bin` accepts `terraform` as a fallback. |
| `terraform-exec` breaks with a future tofu release | Low | Medium | Pin tofu via `tofudl`; keep the engine behind one interface; `--tofu-bin` as an escape hatch. |
| Secret leaked in logs or generated files | Low | High | Secrets only via `TF_VAR_*`; redaction rules; golden test asserts `main.tf.json` contains no secret values. |
| k3d CLI arguments drift from `just k3d-up` | Medium | Medium | Pin k3d 5.9.x; integration test asserts snapshotter, `--disable=servicelb`, and MTU behavior. |
| Air-gapped host cannot download tools | Medium | Medium | Pre-seed `ATLAS_TOOLS_DIR`; `atlas tools path` verifies the cache; no fat build in v1. |
| Argo CD REST response shape changes | Low | Medium | Only stable v1 endpoints; parse health/sync as strings with a clear error on unexpected JSON. |
| Owner cost outweighs the justfile benefit | Medium | Medium | Phases are opt-in; stop after Phase 1 if parity is not worth it. |
## Findings (checked 2026-12-08)

| Item | Finding | Source |
| --- | --- | --- |
| k3d Go SDK | `github.com/k3d-io/k3d/v5/pkg/client` exists (MIT) with `ClusterCreate/Delete/Get/List`, `KubeconfigWrite`. Not embedded: the prototype build (with helm in the tree) failed on a moby/moby vs docker/docker `DeviceRequest` and `BuildCachePrune` mismatch that `replace` did not fix; not re-tested without helm. Few typed errors (`ClusterGetNoNodesFoundError` at `pkg/client/cluster.go:834`, `ErrLBConfig*`, `ErrNodeAddPortsExists`, runtime sentinels); no "already exists" sentinel, the CLI calls `ClusterGet` first (`cmd/cluster/clusterCreate.go:146`). | k3d v5.9.0 source; live build |
| client-go | Pure Go; `*errors.StatusError` with working `apierrors.IsNotFound`/`IsAlreadyExists` on a real k3d cluster. Watch: `Until`, `UntilWithSync`, `NewRetryWatcher` (no `watch.WithTimeout`). | client-go live test |
| terraform-exec + tofu | Works with `tofu` via `SetTerraformBinary`. Typed errors: `*tfexec.ErrNoSuitableBinary`, `*tfexec.ErrVersionMismatch`, `*tfexec.ErrManualEnvVar`. Non-zero exits: `*exec.ExitError` with stderr. | terraform-exec tfexec/errors.go |
| OpenTofu internals | `internal/` packages; no stable embedding API. Use the binary. | ADR-045 draft PR #162 |
| `tofudl` | Go library for pinned, checksum-verified OpenTofu downloads. | opentofu/tofudl |
| Argo CD REST | Bootstrap needs `POST /api/v1/session` (returns JWT) and `GET /api/v1/applications/{name}` (health/sync). `admin.password` in `argocd-secret` is a bcrypt hash, not a token. Server runs with `--insecure` (`terraform/argocd.tf`), so plain HTTP through a port-forward works. | Argo CD API; terraform/argocd.tf |
| Argo CD Go SDK | `apiclient` pulls `k8s.io/kubernetes` and 15+ `k8s.io/*` modules at `v0.0.0`; `go mod tidy` fails. Not embeddable. | live build |
| sops library | `github.com/getsops/sops/v3/decrypt` is stable; no typed errors (wrapped `fmt.Errorf`, e.g. MAC mismatch). | sops source |
| age library | `filippo.io/age`; `age.ErrIncorrectIdentity` sentinel and `*age.NoIdentityMatchError` via `errors.As`. | age docs |
| 1Password Go SDK | `github.com/1password/onepassword-sdk-go` supports service-account tokens (and desktop auth); no `op` CLI required. The SDK does not document Connect support, so `OP_CONNECT_HOST`/`OP_CONNECT_TOKEN` use the Connect REST API directly. | 1Password developer docs |
| helm/gojq/yq/gh | Not used by the bootstrap path: the helm provider runs inside Terraform, and JSON/YAML handling is standard-library or typed. Removed from v1. | examples/justfile.common, examples/complete/justfile |
| ADR-045 status | Draft PR #162, branch `docs/adr-opentofu`; not merged. This ADR treats `tofu` as the engine name and does not depend on it. | `gh pr view 162` |
| devbox toolchain | Go 1.24, terraform 1.15.0, k3d 5.9.0, kubectl 1.33.3, sops 3.11.0, age 1.3.1. | `devbox.json` |

## Decisions (owner, 2026-12-08)

| # | Question | Decision |
| --- | --- | --- |
| 1 | CLI name | **`atlas`** |
| 2 | Implementation style | **Native Go**, not a wrapper around the recipes. Shell-out only where embedding is impossible. |
| 3 | External binaries | **`k3d` and `tofu` only**; downloaded, pinned, checksum-verified, cached. |
| 4 | Config | **Repository `atlas.yaml` is the prod profile used by default**; `--config <path>` replaces it entirely (no merge). |
| 5 | Runtime dependency on `examples/` | **None.** The CLI generates `.atlas/clusters/<target>/main.tf.json` from config + the `terraform/` module; the root-level `coredns_custom` resource is emitted from config (`coredns.enabled`), not copied. |
| 6 | Targets | Existing cluster via `--kubeconfig`/`--context`/existing `KUBECONFIG`; local k3d only with `--local`; only `up` may create a local cluster; no target is an error with a hint. |
| 7 | Default local cluster | **`atlas`**; `--cluster` overrides and requires `--local`. |
| 8 | State | **Per-target local state** under `.atlas/`; no migration, no adoption in v1. |
| 9 | Secrets | Decrypted in-process (SOPS+age; 1Password SDK or Connect REST), mapped to sensitive `TF_VAR_*`; missing age file offers `atlas secrets-init`. |
| 10 | Argo CD access | **REST API** (`/api/v1/session`, `/api/v1/applications`) over a client-go port-forward; pre-login health via client-go; no `argocd` CLI. |
| 11 | Distribution | **One binary + two managed tools**; no fat/offline build in v1. |
| 12 | DR | **Out of scope**; separate ADR for `atlas dr ...`. |
| 13 | Migration | **Cutover, not a shared-state wrapper.** `just` keeps its own root/state; recipes are redirected only after the old cluster/state is retired. |

### Out of scope / deferred

- `atlas dr ...` (disaster recovery) — separate ADR.
- `atlas adopt` (import existing resources into a target's state).
- Remote Terraform backends; v1 uses local state per target.
- A fat/air-gapped binary variant; pre-seeded tool caches cover air-gapped hosts.
- Prod cluster creation (remains `hetzner-k3s` or manual).
